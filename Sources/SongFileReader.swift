import AVFoundation
import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "SongFileReader")

/// Reads an audio file a part at a time as stereo samples, at the file's own sample rate or at `rate`, which is what
/// the stems model and the renders of a song take. A mono file plays on both sides, and a file with more channels is
/// mixed down to two.
///
/// macOS's AAC decoder refuses a packet larger than 1024 bytes for each channel, which some encoders write and other
/// players decode, and AVAudioFile then fails the whole read. A part with such a packet is read again a packet at a
/// time, which the decoder takes, and a packet that it still refuses is read as silence, so that one bad packet
/// doesn't stop a separation or a save. When more than a twentieth of the song can't be decoded, the read fails.
final class SongFileReader {
    /// The sample rate of the samples that `read` gives.
    let rate: Double
    /// The length of the song at `rate`. The last part can end a few frames sooner or later.
    let frames: Int
    /// The length of the song.
    let seconds: Double

    private let url: URL
    private var file: AVAudioFile
    private let part: AVAudioFrameCount
    /// The frames that the file stores in a packet, which a part that the decoder refused is read again by.
    private let packet: AVAudioFrameCount
    private let input: AVAudioPCMBuffer
    private let single: AVAudioPCMBuffer
    private let output: AVAudioFormat
    /// Nil when the file is already stereo floats at `rate`.
    private let converter: AVAudioConverter?
    /// Frames of the file that were read as silence, and the most that can be.
    private var silenced: AVAudioFramePosition = 0
    private let silenceLimit: AVAudioFramePosition
    private var ended = false

    init(_ url: URL, rate: Double? = nil, part: AVAudioFrameCount = 65536) throws {
        self.url = url
        file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        self.rate = rate ?? format.sampleRate
        self.part = part
        frames = Int((Double(file.length) * self.rate / format.sampleRate).rounded())
        seconds = Double(file.length) / format.sampleRate
        // AAC keeps 1024 frames in a packet. A format with a packet for each frame is read again in parts of that size.
        let perPacket = file.fileFormat.streamDescription.pointee.mFramesPerPacket
        packet = min(part, perPacket > 1 ? perPacket : 1024)
        silenceLimit = max(AVAudioFramePosition(format.sampleRate), file.length / 20)
        guard let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: part),
              let single = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: packet),
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: self.rate, channels: 2, interleaved: false)
        else { throw SaveError(message: "The song can't be read as samples") }
        self.input = input
        self.single = single
        self.output = output
        if format == output {
            converter = nil
        } else {
            guard let converter = AVAudioConverter(from: format, to: output) else {
                throw SaveError(message: "The song's \(format.channelCount) channels at \(Int(format.sampleRate)) Hz can't be converted to stereo")
            }
            converter.downmix = true
            converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            self.converter = converter
        }
    }

    /// The next part of the song as [left, right], or nil at its end.
    func read() throws -> [[Float]]? {
        guard !ended else { return nil }
        guard let source = try next() else {
            ended = true
            if silenced > 0 {
                log.notice("\(String(format: "%.2f", Double(self.silenced) / self.file.processingFormat.sampleRate), privacy: .public) s of \(self.url.lastPathComponent, privacy: .public) couldn't be decoded and was read as silence")
            }
            // The rest that the sample rate converter holds.
            guard let converter else { return nil }
            let tail = convert(nil, with: converter)
            return tail[0].isEmpty ? nil : tail
        }
        guard let converter else {
            let n = Int(source.frameLength)
            return (0 ..< 2).map { Array(UnsafeBufferPointer(start: source.floatChannelData![$0], count: n)) }
        }
        return convert(source, with: converter)
    }

    /// The whole song, or what is left of it.
    func readAll() throws -> StereoAudio {
        var audio = StereoAudio(left: [], right: [], rate: rate)
        audio.left.reserveCapacity(frames + 4096)
        audio.right.reserveCapacity(frames + 4096)
        while let block = try read() {
            audio.left += block[0]
            audio.right += block[1]
        }
        return audio
    }

    /// The next part of the file at its own rate and channels, or nil at its end.
    private func next() throws -> AVAudioPCMBuffer? {
        let start = file.framePosition
        guard start < file.length else { return nil }
        do {
            try file.read(into: input, frameCount: part)
        } catch {
            try reopen(at: start)
            try salvage()
        }
        return input.frameLength > 0 ? input : nil
    }

    /// After a read that failed, the file decodes noise from wherever it is moved to, so it is opened again.
    private func reopen(at position: AVAudioFramePosition) throws {
        file = try AVAudioFile(forReading: url)
        file.framePosition = position
    }

    /// Reads the part again a packet at a time, with silence for each packet that the decoder refuses. A move past
    /// a refused packet decodes the one before it again, so the packet after it can be refused too.
    private func salvage() throws {
        input.frameLength = 0
        let channels = Int(input.format.channelCount)
        while input.frameLength < part, file.framePosition < file.length {
            let at = file.framePosition
            let want = min(packet, part - input.frameLength, AVAudioFrameCount(file.length - at))
            let filled = Int(input.frameLength)
            do {
                try file.read(into: single, frameCount: want)
                let n = Int(single.frameLength)
                guard n > 0 else { break }
                for c in 0 ..< channels { (input.floatChannelData![c] + filled).update(from: single.floatChannelData![c], count: n) }
                input.frameLength += AVAudioFrameCount(n)
            } catch {
                for c in 0 ..< channels { (input.floatChannelData![c] + filled).initialize(repeating: 0, count: Int(want)) }
                input.frameLength += want
                silenced += AVAudioFramePosition(want)
                guard silenced <= silenceLimit else {
                    log.error("\(self.url.lastPathComponent, privacy: .public) can't be decoded: \(error.localizedDescription, privacy: .public)")
                    throw SaveError(message: "Too much of the song's audio can't be decoded")
                }
                try reopen(at: at + AVAudioFramePosition(want))
            }
        }
    }

    /// Converts a part to stereo at `rate` through the one converter, which keeps the end of each part for the next.
    /// Nil drains what the converter still holds at the end of the song.
    private func convert(_ source: AVAudioPCMBuffer?, with converter: AVAudioConverter) -> [[Float]] {
        var out: [[Float]] = [[], []]
        let count = Double(source?.frameLength ?? 0)
        let capacity = AVAudioFrameCount(count * rate / input.format.sampleRate) + 4096
        var given = source == nil
        while let target = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) {
            var error: NSError?
            let status = converter.convert(to: target, error: &error) { _, state in
                guard !given, let source else {
                    state.pointee = source == nil ? .endOfStream : .noDataNow
                    return nil
                }
                given = true
                state.pointee = .haveData
                return source
            }
            let n = Int(target.frameLength)
            for c in 0 ..< 2 { out[c] += UnsafeBufferPointer(start: target.floatChannelData![c], count: n) }
            if let error { log.error("converting \(self.url.lastPathComponent, privacy: .public) failed: \(error.localizedDescription, privacy: .public)") }
            // A full buffer may leave more to take.
            guard status == .haveData, n > 0 else { break }
        }
        return out
    }
}
