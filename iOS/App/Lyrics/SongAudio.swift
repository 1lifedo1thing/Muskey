import Accelerate
import AVFoundation
import Foundation

/// Finds the stems of a song file, in the stems cache format of the Mac's StemsCache.swift, so that lyrics are timed
/// on the vocals and Transcribe hears one instrument. The engine sets `find` to its separator's cache; without it,
/// lyrics are timed on the whole song, and Transcribe needs the stems file passed as its audio.
enum StemsLookup {
    nonisolated(unsafe) static var find: (@Sendable (URL) -> URL?)?
    /// The stems of a song file with every stem separated between two frames, also while the rest is still separated.
    nonisolated(unsafe) static var findPart: (@Sendable (URL, Int, Int) -> URL?)?

    /// The stems of `audio`: the file itself when it is a stems file, or the one that `find` knows.
    static func file(for audio: URL) -> URL? {
        if StemsFile.isStems(audio) { return audio }
        return find?(audio).flatMap { StemsFile.isStems($0) ? $0 : nil }
    }

    /// The stems of `audio` that hold every stem in `range` (seconds): the whole file, or the one that the iPhone is
    /// still writing once that range of it is separated.
    static func file(for audio: URL, covering range: ClosedRange<TimeInterval>) -> URL? {
        if let whole = file(for: audio) { return whole }
        let from = Int(range.lowerBound * StemsFile.rate), to = Int((range.upperBound * StemsFile.rate).rounded(.up))
        return findPart?(audio, from, to).flatMap { StemsFile.isStems($0) ? $0 : nil }
    }
}

/// Reads a stems file: a header of 64 bytes, then the left and the right channel of each of the seven stems one after
/// the other, as 16-bit samples at 44.1 kHz, scaled by the float in the header (the Mac's `StemsCache`).
struct StemsFile {
    static let rate = 44100.0
    static let planes = Stem.allCases.count * 2
    private static let magic = Data("MSKSTEMS".utf8)

    let url: URL
    let frames: Int
    let scale: Float

    static func isStems(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 8)) == magic
    }

    init(url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 64), header.count == 64, header.prefix(8) == Self.magic else {
            throw TranscriptionError(message: "Not a stems file")
        }
        let frames = header.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 16, as: UInt64.self)) }
        let planes = header.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 24, as: UInt32.self)) }
        let rate = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self) }
        let length = try handle.seekToEnd()
        guard planes == Self.planes, Double(rate) == Self.rate, length == UInt64(64 + planes * frames * 2) else {
            throw TranscriptionError(message: "The stems were made by another version")
        }
        self.url = url
        self.frames = frames
        scale = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 28, as: Float.self) }
    }

    /// One stem mixed to mono at 44.1 kHz. With `range`, only those seconds of the song.
    func mono(_ stem: Stem, range: ClosedRange<Double>? = nil) throws -> [Float] {
        let start = range.map { min(frames, max(0, Int($0.lowerBound * Self.rate))) } ?? 0
        let end = range.map { min(frames, max(start, Int(($0.upperBound * Self.rate).rounded(.up)))) } ?? frames
        let count = end - start
        guard count > 0 else { return [] }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var mixed = [Float](repeating: 0, count: count)
        var channel = [Float](repeating: 0, count: count)
        var half = scale * 0.5
        for plane in [stem.rawValue * 2, stem.rawValue * 2 + 1] {
            try handle.seek(toOffset: UInt64(64 + (plane * frames + start) * 2))
            guard let data = try handle.read(upToCount: count * 2), data.count == count * 2 else { throw TranscriptionError(message: "The stems are cut short") }
            data.withUnsafeBytes { raw in
                vDSP_vflt16(raw.bindMemory(to: Int16.self).baseAddress!, 1, &channel, 1, vDSP_Length(count))
            }
            vDSP_vsma(channel, 1, &half, mixed, 1, &mixed, 1, vDSP_Length(count))
        }
        return mixed
    }
}

/// Decodes a song file to mono floats at a chosen rate, for the lyrics timing model, the speech transcriber and Dettato.
enum SongAudio {
    static func mono(_ url: URL, rate: Double, range: ClosedRange<Double>? = nil) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        guard let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: output)
        else { throw TranscriptionError(message: "The song can't be decoded") }
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        // A stereo song is mixed down evenly, rather than keeping only its left channel.
        if source.channelCount > 1 { converter.downmix = true }
        let first = range.map { AVAudioFramePosition(max(0, $0.lowerBound) * source.sampleRate) } ?? 0
        let last = range.map { min(file.length, AVAudioFramePosition($0.upperBound * source.sampleRate)) } ?? file.length
        guard last > first else { return [] }
        file.framePosition = first
        var left = AVAudioFrameCount(last - first)
        let block: AVAudioFrameCount = 65536
        guard let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: block),
              let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(Double(block) * rate / source.sampleRate) + 1024)
        else { throw TranscriptionError(message: "The song can't be decoded") }
        var samples: [Float] = []
        samples.reserveCapacity(Int(Double(left) * rate / source.sampleRate) + 1024)
        var ended = false
        while !ended {
            converted.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: converted, error: &error) { _, outcome in
                if left == 0 {
                    outcome.pointee = .endOfStream
                    return nil
                }
                do {
                    try file.read(into: input, frameCount: min(block, left))
                } catch {
                    outcome.pointee = .endOfStream
                    left = 0
                    return nil
                }
                if input.frameLength == 0 {
                    outcome.pointee = .endOfStream
                    left = 0
                    return nil
                }
                left -= min(left, input.frameLength)
                outcome.pointee = .haveData
                return input
            }
            if let error { throw error }
            if converted.frameLength > 0 {
                samples.append(contentsOf: UnsafeBufferPointer(start: converted.floatChannelData![0], count: Int(converted.frameLength)))
            }
            ended = status == .endOfStream || status == .error || (converted.frameLength == 0 && left == 0)
        }
        return samples
    }
}
