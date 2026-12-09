import Accelerate
import AVFoundation
import Foundation

/// Save's mix, and the other work on whole recordings: reading an older recording into a project, the mix that the key
/// and tempo are read from, and the waveforms.
enum StudioMixdown {
    enum Failure: LocalizedError {
        case nothingRecorded
        case unreadable

        var errorDescription: String? {
            switch self {
            case .nothingRecorded: "Nothing was recorded"
            case .unreadable: "The file couldn't be read back"
            }
        }
    }

    static let chunk = 1 << 16

    /// The lanes mixed as they play over a cut (see `forEachChunk(_:cut:rate:_:)`), into an Apple Lossless file of 24
    /// bits. A mix that goes over full scale is turned down as a whole to just under it, so the file doesn't clip where
    /// the lanes add up.
    static func write(_ lanes: [RenderLane], cut: StudioCut, rate: Double, to url: URL) throws {
        guard cut.frames > 0 else { throw Failure.nothingRecorded }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk))
        else { throw Failure.unreadable }
        var peak: Float = 0
        forEachChunk(lanes, cut: cut, rate: rate) { samples, count in
            var chunkPeak: Float = 0
            vDSP_maxmgv(samples, 1, &chunkPeak, vDSP_Length(count))
            peak = max(peak, chunkPeak)
        }
        var gain: Float = peak > 1 ? 0.99 / peak : 1
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                                       AVEncoderBitDepthHintKey: 24]
        try? FileManager.default.removeItem(at: url)
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            var failure: Error?
            forEachChunk(lanes, cut: cut, rate: rate) { samples, count in
                guard failure == nil else { return }
                let out = buffer.floatChannelData![0]
                vDSP_vsmul(samples, 1, &gain, out, 1, vDSP_Length(count))
                buffer.frameLength = AVAudioFrameCount(count)
                do { try file.write(from: buffer) } catch { failure = error }
            }
            if let failure { throw failure }
        }
        guard let check = try? AVAudioFile(forReading: url), check.length >= cut.frames - 4096 else { throw Failure.unreadable }
    }

    /// The mix over a cut in memory, for the key and tempo. At most ten minutes of it.
    static func mono(_ lanes: [RenderLane], cut: StudioCut, rate: Double) -> [Float] {
        let limit = Int(EssentiaAnalyzer.fileLimit * rate)
        var out = [Float]()
        out.reserveCapacity(min(limit, Int(cut.frames)))
        forEachChunk(lanes, cut: cut, rate: rate) { samples, count in
            guard out.count < limit else { return }
            out.append(contentsOf: UnsafeBufferPointer(start: samples, count: min(count, limit - out.count)))
        }
        return out
    }

    /// The mix over a cut, chunk by chunk, at the lanes' volumes: the cut's parts one after the other, each faded in and
    /// out over 15 ms where it meets another, as the Mac's Save Song joins the parts of a recording. Inside them, the
    /// frames that a lane leaves out are muted, with 15 ms fades inside the muted frames where the lane's audio goes on
    /// around them.
    static func forEachChunk(_ lanes: [RenderLane], cut: StudioCut, rate: Double, _ body: (UnsafePointer<Float>, Int) -> Void) {
        let fade = Int64(rate * StudioSound.fade)
        var mix = [Float](repeating: 0, count: chunk)
        var lane = [Float](repeating: 0, count: chunk)
        var gain = [Float](repeating: 0, count: chunk)
        for (index, part) in cut.parts.enumerated() {
            let joinFade = min(fade, Int64(part.count) / 2)
            var from = part.lowerBound
            while from < part.upperBound {
                let count = Int(min(Int64(chunk), part.upperBound - from))
                let upper = from + Int64(count)
                mix.withUnsafeMutableBufferPointer { mixed in
                    let out = mixed.baseAddress!
                    out.update(repeating: 0, count: count)
                    for (l, render) in lanes.enumerated() {
                        let mutes = l < cut.mutes.count ? cut.mutes[l].filter { $0.lowerBound < upper && $0.upperBound > from } : []
                        guard !mutes.isEmpty else {
                            StudioTransport.mix([render], from: from, count: count, into: out)
                            continue
                        }
                        lane.withUnsafeMutableBufferPointer { laneOut in
                            gain.withUnsafeMutableBufferPointer { gains in
                                laneOut.baseAddress!.update(repeating: 0, count: count)
                                StudioTransport.mix([render], from: from, count: count, into: laneOut.baseAddress!)
                                gains.baseAddress!.update(repeating: 1, count: count)
                                for mute in mutes {
                                    for f in max(from, mute.lowerBound) ..< min(upper, mute.upperBound) {
                                        gains[Int(f - from)] = muteGain(at: f, in: mute, part: part, fade: fade)
                                    }
                                }
                                vDSP_vma(laneOut.baseAddress!, 1, gains.baseAddress!, 1, out, 1, out, 1, vDSP_Length(count))
                            }
                        }
                    }
                    // The joins, as `StereoAudio.joining` does them on the Mac.
                    if joinFade > 0 {
                        let frames = Int64(part.count)
                        for f in from ..< upper {
                            let p = f - part.lowerBound
                            if index > 0, p < joinFade { out[Int(f - from)] *= Float(p) / Float(joinFade) }
                            if index < cut.parts.count - 1, p >= frames - joinFade {
                                out[Int(f - from)] *= Float(frames - 1 - p) / Float(joinFade)
                            }
                        }
                    }
                    body(out, count)
                }
                from = upper
            }
        }
    }

    /// The gain of a frame that a lane leaves out: 0, after a 15 ms fade from the lane's kept audio next to it.
    static func muteGain(at frame: Int64, in mute: Range<Int64>, part: Range<Int64>, fade: Int64) -> Float {
        let afterKept = mute.lowerBound > part.lowerBound ? frame - mute.lowerBound : .max
        let beforeKept = mute.upperBound < part.upperBound ? mute.upperBound - 1 - frame : .max
        let distance = min(afterKept, beforeKept)
        return distance >= fade ? 0 : 1 - Float(distance + 1) / Float(fade + 1)
    }

    /// An older recording read into a new project folder as one raw clip with its peaks. Returns the clip's file name,
    /// its frames and its rate.
    static func importFile(_ url: URL, into folder: URL) throws -> (file: String, frames: Int64, rate: Double) {
        let source = try AVAudioFile(forReading: url)
        let rate = source.processingFormat.sampleRate
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = UUID().uuidString + ".pcm"
        let clipURL = folder.appendingPathComponent(name)
        FileManager.default.createFile(atPath: clipURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: clipURL)
        defer { try? handle.close() }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: AVAudioFrameCount(chunk)) else { throw Failure.unreadable }
        let binFrames = StudioPeaks.binFrames(rate)
        var peaks: [Float] = []
        var frames: Int64 = 0
        var mono = [Float](repeating: 0, count: chunk)
        // A read at the end of the file throws instead of returning no frames, so the loop stops at the length.
        while source.framePosition < source.length {
            let want = min(Int64(chunk), source.length - source.framePosition)
            try source.read(into: buffer, frameCount: AVAudioFrameCount(want))
            let count = Int(buffer.frameLength)
            guard count > 0, let channels = buffer.floatChannelData else { break }
            let channelCount = Int(buffer.format.channelCount)
            mono.withUnsafeMutableBufferPointer { out in
                out.baseAddress!.update(from: channels[0], count: count)
                for c in 1 ..< max(1, channelCount) { vDSP_vadd(out.baseAddress!, 1, channels[c], 1, out.baseAddress!, 1, vDSP_Length(count)) }
                if channelCount > 1 {
                    var scale = 1 / Float(channelCount)
                    vDSP_vsmul(out.baseAddress!, 1, &scale, out.baseAddress!, 1, vDSP_Length(count))
                }
            }
            try mono.withUnsafeBytes { try handle.write(contentsOf: UnsafeRawBufferPointer(rebasing: $0[..<(count * 4)])) }
            mono.withUnsafeBufferPointer { samples in
                var i = 0
                while i < count {
                    let inBin = Int((frames + Int64(i)) % Int64(binFrames))
                    if inBin == 0 { peaks.append(0) }
                    let n = min(binFrames - inBin, count - i)
                    var peak: Float = 0
                    vDSP_maxmgv(samples.baseAddress! + i, 1, &peak, vDSP_Length(n))
                    peaks[peaks.count - 1] = max(peaks[peaks.count - 1], peak)
                    i += n
                }
            }
            frames += Int64(count)
        }
        guard frames > 0 else {
            try? FileManager.default.removeItem(at: clipURL)
            throw Failure.nothingRecorded
        }
        StudioPeaks.write(peaks, for: clipURL)
        return (name, frames, rate)
    }

    /// 48 levels for the row of a recording that has no project, read from its file.
    static func rowPeaks(of url: URL, columns: Int = 48) -> [Float] {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(chunk)) else { return [] }
        let perColumn = max(1, Double(file.length) / Double(columns))
        var peaks = [Float](repeating: 0, count: columns)
        var frame: Int64 = 0
        while (try? file.read(into: buffer, frameCount: AVAudioFrameCount(chunk))) != nil, buffer.frameLength > 0,
              let channels = buffer.floatChannelData {
            let count = Int(buffer.frameLength)
            for c in 0 ..< Int(buffer.format.channelCount) {
                var i = 0
                while i < count {
                    let column = min(columns - 1, Int(Double(frame + Int64(i)) / perColumn))
                    let columnEnd = column == columns - 1 ? Int64.max : Int64((Double(column + 1) * perColumn).rounded(.up))
                    let n = max(1, Int(min(Int64(count - i), columnEnd - (frame + Int64(i)))))
                    var peak: Float = 0
                    vDSP_maxmgv(channels[c] + i, 1, &peak, vDSP_Length(n))
                    peaks[column] = max(peaks[column], peak)
                    i += n
                }
            }
            frame += Int64(count)
        }
        return peaks.map(StudioPeaks.level)
    }
}

/// The waveforms of a recording from the peaks of its clips.
enum StudioWaveform {
    /// The clip being recorded, with its peaks so far.
    typealias Live = (lane: UUID, clip: ProjectClip, peaks: [Float])

    /// `columns` levels over `range`: of one lane or of the mix, each lane at its volume. A column with no audio is 0;
    /// a column after `end` is −1.
    static func peaks(_ state: ProjectState, rate: Double, clipPeaks: [String: [Float]], lane: UUID?, columns: Int,
                      range: ClosedRange<Double>, end: Double, live: Live? = nil) -> [Float] {
        guard columns > 0 else { return [] }
        let binFrames = Int64(StudioPeaks.binFrames(rate))
        let shown = lane.map { id in state.lanes.filter { $0.id == id } } ?? state.lanes
        let lanes = shown.map { lane in
            (volume: lane.volume, pieces: state.pieces(of: lane, live: live?.lane == lane.id ? live?.clip : nil))
        }
        let step = (range.upperBound - range.lowerBound) / Double(columns)
        var out = [Float](repeating: 0, count: columns)
        for c in 0 ..< columns {
            let t0 = range.lowerBound + Double(c) * step
            if t0 + step / 2 > end {
                out[c] = -1
                continue
            }
            let f0 = Int64((t0 * rate).rounded(.down)), f1 = max(f0 + 1, Int64(((t0 + step) * rate).rounded(.down)))
            var peak: Float = 0
            for (volume, pieces) in lanes where volume > 0 {
                for piece in pieces where piece.start < f1 && piece.end > f0 {
                    let peaks = piece.clip == live?.clip.id ? live?.peaks ?? [] : clipPeaks[piece.file] ?? []
                    let a = max(f0, piece.start) - piece.start + piece.offset, b = min(f1, piece.end) - piece.start + piece.offset
                    let first = Int(a / binFrames), last = min(peaks.count - 1, Int((b - 1) / binFrames))
                    guard first <= last else { continue }
                    for bin in first ... last { peak = max(peak, peaks[bin] * volume) }
                }
            }
            out[c] = StudioPeaks.level(peak)
        }
        return out
    }

    /// From a little before the first sound to a little after the last one: −40 dBFS, or 30 dB under the loudest
    /// peak when that is higher, counts as sound.
    static func autoTrim(_ state: ProjectState, rate: Double, clipPeaks: [String: [Float]], end: Double) -> ClosedRange<Double>? {
        guard end > 0 else { return nil }
        let binSeconds = Double(StudioPeaks.binFrames(rate)) / rate
        let bins = Int((end / binSeconds).rounded(.up))
        guard bins > 0 else { return nil }
        // The mix's peak in every bin, each lane at its volume.
        var mix = [Float](repeating: 0, count: bins)
        let binFrames = Int64(StudioPeaks.binFrames(rate))
        for lane in state.lanes where lane.volume > 0 {
            for piece in state.pieces(of: lane) {
                guard let peaks = clipPeaks[piece.file] else { continue }
                var frame = piece.start
                while frame < piece.end {
                    let bin = Int(frame / binFrames)
                    let fileBin = Int((frame - piece.start + piece.offset) / binFrames)
                    if bin < bins, fileBin < peaks.count { mix[bin] = max(mix[bin], peaks[fileBin] * lane.volume) }
                    frame += binFrames
                }
            }
        }
        guard let loudest = mix.max(), loudest > 0 else { return nil }
        let threshold = max(0.01, loudest * 0.0316)
        guard let first = mix.firstIndex(where: { $0 >= threshold }), let last = mix.lastIndex(where: { $0 >= threshold }) else { return nil }
        let lower = max(0, Double(first) * binSeconds - 0.1)
        let upper = min(end, Double(last + 1) * binSeconds + 0.3)
        return upper > lower ? lower ... upper : nil
    }
}
