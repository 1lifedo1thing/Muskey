import AVFoundation
import Foundation

enum RenderError: LocalizedError {
    case nothingLoaded
    case stems(String)
    case write

    var errorDescription: String? {
        switch self {
        case .nothingLoaded: "Only a song on the iPhone can be shared"
        case let .stems(message): message
        case .write: "The song couldn't be written"
        }
    }
}

extension LiveEngine {
    /// Writes the song with its key, tempo and instrument volumes to an M4A file (AAC at 256 kbit/s), the way the Mac's
    /// Save Song does: the stems mixed by their volumes, then Rubber Band's R3 engine offline, which reads the whole
    /// song first and so has neither the real-time start-up nor any drift.
    func render(to url: URL, progress: @Sendable @escaping (Double) -> Void) async throws {
        guard let song else { throw RenderError.nothingLoaded }
        await song.waitUntilFinished()
        let volumes = volumes, semitones = semitones, speed = speed
        let useStems = volumes.contains { abs($0 - 1) > 0.001 }
        var mixedStems: StemsController?
        if useStems {
            // Every instrument of the whole song has to be there: the separation goes on, as half of the progress.
            separateStems()
            while true {
                try Task.checkCancellation()
                switch stemsState {
                case .ready: break
                case let .failed(message): throw RenderError.stems(message)
                case let .separating(done):
                    progress(done * 0.5)
                    try await Task.sleep(for: .milliseconds(200))
                    continue
                case .none: throw RenderError.stems("The instruments couldn't be separated")
                }
                break
            }
            mixedStems = stems
        }
        let base = useStems ? 0.5 : 0
        let tags = AppModel.shared?.player.song.map { RenderTags(title: $0.title, artist: $0.artist, album: $0.album) }
        try await Task.detached(priority: .userInitiated) {
            try Self.renderFile(song, stems: mixedStems, volumes: volumes, semitones: semitones, speed: speed, tags: tags, to: url) {
                progress(base + (1 - base) * $0)
            }
        }.value
    }

    struct RenderTags: Sendable {
        var title: String
        var artist: String
        var album: String
    }

    private final class RenderProgress {
        let report: (Double) -> Void
        init(_ report: @escaping (Double) -> Void) { self.report = report }
    }

    nonisolated static func renderFile(_ song: SongBuffer, stems: StemsController?, volumes: [Float], semitones: Double, speed: Double,
                                       tags: RenderTags?, to url: URL, progress: @escaping (Double) -> Void) throws {
        let frames = song.frames
        var source: (left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) = (song.left, song.right)
        var mixed: (left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>)?
        defer {
            mixed?.left.deallocate()
            mixed?.right.deallocate()
        }
        if let stems {
            let left = UnsafeMutablePointer<Float>.allocate(capacity: max(1, frames))
            let right = UnsafeMutablePointer<Float>.allocate(capacity: max(1, frames))
            mixed = (left, right)
            stems.mix(volumes: volumes, into: left, right, count: frames)
            source = (left, right)
        }
        var outLeft: UnsafeMutablePointer<Float>?, outRight: UnsafeMutablePointer<Float>?
        let context = RenderProgress { progress($0 * 0.85) }
        let count = me_render_offline(source.left, source.right, frames, engineRate, 1 / speed, pow(2, semitones / 12), &outLeft, &outRight, { context, done in
            let progress = Unmanaged<RenderProgress>.fromOpaque(context!).takeUnretainedValue()
            progress.report(done)
            return Task.isCancelled ? 0 : 1
        }, Unmanaged.passUnretained(context).toOpaque())
        withExtendedLifetime(context) {}
        defer {
            if let outLeft { me_render_free(outLeft) }
            if let outRight { me_render_free(outRight) }
        }
        try Task.checkCancellation()
        guard count > 0, let outLeft, let outRight else { throw RenderError.write }

        let manager = FileManager.default
        let plain = tags == nil ? url : manager.temporaryDirectory.appendingPathComponent("untagged \(UUID().uuidString).m4a")
        defer { if plain != url { try? manager.removeItem(at: plain) } }
        try? manager.removeItem(at: url)
        try? manager.removeItem(at: plain)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: engineRate, AVNumberOfChannelsKey: 2,
                                       AVEncoderBitRateKey: 256_000]
        do {
            let file = try AVAudioFile(forWriting: plain, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let part = 32768
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(part)) else { throw RenderError.write }
            var at = 0
            while at < count {
                try Task.checkCancellation()
                let n = min(part, count - at)
                buffer.floatChannelData![0].update(from: outLeft + at, count: n)
                buffer.floatChannelData![1].update(from: outRight + at, count: n)
                buffer.frameLength = AVAudioFrameCount(n)
                try file.write(from: buffer)
                at += n
                progress(0.85 + 0.13 * Double(at) / Double(count))
            }
        }
        if let tags { try tag(plain, to: url, tags: tags) }
        progress(1)
    }

    /// AVAudioFile writes no tags, so the shared file is a copy of its audio that a passthrough export makes.
    private nonisolated static func tag(_ source: URL, to url: URL, tags: RenderTags) throws {
        guard let export = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetPassthrough) else {
            try FileManager.default.moveItem(at: source, to: url)
            return
        }
        func item(_ key: AVMetadataKey, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.keySpace = .common
            item.key = key as NSString
            item.value = value as NSString
            return item
        }
        export.metadata = [(AVMetadataKey.commonKeyTitle, tags.title), (.commonKeyArtist, tags.artist), (.commonKeyAlbumName, tags.album)]
            .filter { !$0.1.isEmpty }
            .map { item($0.0, $0.1) }
        final class Outcome: @unchecked Sendable { var error: Error? }
        let outcome = Outcome(), done = DispatchSemaphore(value: 0)
        Task {
            do { try await export.export(to: url, as: .m4a) } catch { outcome.error = error }
            done.signal()
        }
        done.wait()
        if outcome.error != nil {
            // The audio is what matters: without tags it still shares.
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: source, to: url)
        }
    }
}
