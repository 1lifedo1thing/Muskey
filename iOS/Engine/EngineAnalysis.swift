import Accelerate
import AVFoundation
import Foundation

/// Reads the key and the tempo of a song file with Essentia, as the Mac's `KeyAnalyzer.read` does: the key from the
/// first ten minutes mixed to mono at the file's rate with the Shaath profile, and the tempo with RhythmExtractor2013 at
/// 44.1 kHz.
struct EssentiaAnalyzer: SongAnalyzer {
    static let profile = "shaath"
    static let fileLimit = 600.0
    /// Fewer seconds than this hold too few beats for a tempo.
    static let shortestTempo = 6.0
    /// Essentia's factory isn't made for two callers at once.
    private static let lock = NSLock()

    func analyze(_ url: URL) async -> (key: String?, bpm: Double?) {
        await Task.detached(priority: .utility) { Self.read(url) }.value
    }

    static func read(_ url: URL) -> (key: String?, bpm: Double?) {
        guard let (samples, rate) = mono(url, seconds: fileLimit) else { return (nil, nil) }
        return analyze(samples, rate: rate)
    }

    static func analyze(_ samples: [Float], rate: Double) -> (key: String?, bpm: Double?) {
        guard !samples.isEmpty, vDSP.maximumMagnitude(samples) >= 0.0005 else { return (nil, nil) }
        return (key(samples, rate: rate), bpm(samples, rate: rate))
    }

    /// A Muskey key name such as "F#m" or "E", or nil when Essentia found none.
    static func key(_ samples: [Float], rate: Double) -> String? {
        let result = lock.withLock { samples.withUnsafeBufferPointer { ek_key($0.baseAddress, UInt32($0.count), rate, profile) } }
        guard result.pitchClass >= 0 else { return nil }
        return MusicKey(tonic: Int(result.pitchClass), minor: result.minor != 0).shortName
    }

    static func bpm(_ samples: [Float], rate: Double) -> Double? {
        guard Double(samples.count) / rate >= shortestTempo else { return nil }
        let audio = rate == engineRate ? samples : resample(samples, from: rate, to: engineRate)
        guard !audio.isEmpty else { return nil }
        let result = lock.withLock { audio.withUnsafeBufferPointer { ek_tempo($0.baseAddress, UInt32($0.count), "multifeature") } }
        return result.bpm > 0 ? Double(result.bpm) : nil
    }

    /// Up to `seconds` of a file mixed to mono, at its rate.
    static func mono(_ url: URL, seconds: Double) -> ([Float], Double)? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        let total = Int(min(Double(file.length), seconds * rate))
        let chunk: AVAudioFrameCount = 1 << 16
        guard total > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { return nil }
        var mono = [Float]()
        mono.reserveCapacity(total)
        while mono.count < total {
            let wanted = min(chunk, AVAudioFrameCount(total - mono.count))
            guard (try? file.read(into: buffer, frameCount: wanted)) != nil, buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            let count = Int(buffer.frameLength), channelCount = Int(buffer.format.channelCount)
            var sum = [Float](repeating: 0, count: count)
            for c in 0 ..< channelCount { vDSP_vadd(sum, 1, channels[c], 1, &sum, 1, vDSP_Length(count)) }
            var scale = 1 / Float(channelCount)
            vDSP_vsmul(sum, 1, &scale, &sum, 1, vDSP_Length(count))
            mono += sum
        }
        return (mono, rate)
    }

    /// Mono Float32 from one rate to another with AVAudioConverter, which filters out what the lower rate can't hold.
    static func resample(_ samples: [Float], from source: Double, to target: Double) -> [Float] {
        guard let inFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: source, channels: 1, interleaved: false),
              let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: target, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat),
              let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(samples.count))
        else { return [] }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        let capacity = AVAudioFrameCount((Double(samples.count) * target / source).rounded(.up)) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return [] }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if fed {
                outStatus.pointee = .endOfStream
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return input
        }
        guard status != .error else { return [] }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
}

/// The keys and tempos found on the iPhone, kept between launches for the songs whose tags don't carry them, and the
/// keys that Analyze found for Mac songs.
@MainActor
final class SongAnalysisStore {
    static let shared = SongAnalysisStore()

    struct Entry: Codable {
        var key: String?
        var bpm: Double?
        /// A listen found no key in the song, so Analyze doesn't read it again.
        var none: Bool?
    }

    private var entries: [String: Entry]
    /// Mock launches keep theirs in a file of their own, which each launch starts without.
    private let url = ProcessInfo.processInfo.arguments.contains("--mock")
        ? FileManager.default.temporaryDirectory.appendingPathComponent("mock-analysis.json")
        : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Analysis.json")

    private init() {
        entries = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    /// Forgets every entry, for a mock launch.
    func reset() {
        entries = [:]
        try? FileManager.default.removeItem(at: url)
    }

    /// The song's id and size, so a file replaced under the same name is read again.
    static func id(of song: Song) -> String { "\(song.id)|\(song.size)" }

    func entry(for song: Song) -> Entry? { entries[Self.id(of: song)] }

    /// The entry stored under an id of `store(_:forID:)`, such as a recording's.
    func entry(forID id: String) -> Entry? { entries[id] }

    func store(_ entry: Entry, for song: Song) {
        entries[Self.id(of: song)] = entry
        store(entry, forID: Self.id(of: song))
    }

    func store(_ entry: Entry, forID id: String) {
        entries[id] = entry
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: url, options: .atomic)
    }

    /// Songs with the keys and tempos found before filled in where their tags have none.
    func apply(to songs: [Song]) -> [Song] {
        songs.map { song in
            guard song.key == nil || song.bpm == nil, let entry = entries[Self.id(of: song)] else { return song }
            var song = song
            if song.key == nil { song.key = entry.key }
            if song.bpm == nil { song.bpm = entry.bpm }
            return song
        }
    }
}

extension AppModel {
    /// A song on the iPhone without a key: Essentia reads its key and tempo in the background, and the Library keeps them.
    func analyzeIfNeeded(_ song: Song, file: URL) {
        guard song.key == nil, let analyzer else { return }
        let store = SongAnalysisStore.shared
        if let entry = store.entry(for: song), entry.key != nil || entry.none == true {
            if entry.key != nil { update(song, key: entry.key, bpm: entry.bpm) }
            return
        }
        // Analyze leaves the song to this listen while it runs, rather than reading it twice.
        guard !analysing.contains(song.id) else { return }
        analysing.insert(song.id)
        Task { @MainActor in
            defer {
                analysing.remove(song.id)
                keys.pump()
            }
            let result = await analyzer.analyze(file)
            guard result.key != nil || result.bpm != nil else { return }
            store.store(.init(key: result.key, bpm: result.bpm), for: song)
            update(song, key: result.key, bpm: result.bpm)
        }
    }

    private func update(_ song: Song, key: String?, bpm: Double?) {
        var updated = library.localSongs.first { $0.id == song.id } ?? song
        if updated.key == nil { updated.key = key }
        if updated.bpm == nil { updated.bpm = bpm }
        if let index = library.localSongs.firstIndex(where: { $0.id == song.id }) { library.localSongs[index] = updated }
        player.songChanged(updated)
        playerChanged()
    }
}

extension LiveEngine {
    /// The lowest and highest notes sung in the song, from the vocals stem: a YIN pitch tracker over the vocals at a
    /// quarter of the rate, the notes of the frames that are sung and loud enough, without the lowest and the highest 5%.
    func melodyRange() async -> (low: Double, high: Double)? {
        if stems == nil, song != nil { separateStems() }
        while case .separating = stemsState {
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { return nil }
        }
        guard stemsState == .ready, let stems else { return nil }
        return await Task.detached(priority: .utility) {
            MelodyTracker.range(stems.mono(.vocals), rate: engineRate)
        }.value
    }
}

enum MelodyTracker {
    /// The 5th and 95th percentiles of the sung MIDI notes, or nil when too little is sung.
    static func range(_ samples: [Float], rate: Double) -> (low: Double, high: Double)? {
        let notes = notes(samples, rate: rate)
        guard notes.count >= 40 else { return nil }
        let sorted = notes.sorted()
        let low = sorted[Int(Double(sorted.count - 1) * 0.05)]
        let high = sorted[Int(Double(sorted.count - 1) * 0.95)]
        return (Double(low), Double(high))
    }

    /// The MIDI note of every frame that is sung, at about 23 ms a frame.
    static func notes(_ samples: [Float], rate: Double) -> [Float] {
        let factor = 4
        let low = downsample(samples, by: factor, rate: rate)
        let fs = rate / Double(factor)
        let window = 1024, hop = 256
        let shortestLag = Int(fs / 1100), longestLag = Int(fs / 70) + 1
        guard low.count > window + longestLag else { return [] }
        let frameCount = (low.count - window - longestLag) / hop
        // Frames much quieter than the loud parts of the vocals are bleed from the other instruments.
        var levels = [Float](repeating: 0, count: frameCount)
        low.withUnsafeBufferPointer { x in
            for f in 0 ..< frameCount { vDSP_rmsqv(x.baseAddress! + f * hop, 1, &levels[f], vDSP_Length(window)) }
        }
        let loud = levels.sorted()[Int(Double(frameCount - 1) * 0.95)]
        let gate = max(loud * 0.05, 1e-3)
        var notes: [Float] = []
        var difference = [Float](repeating: 0, count: longestLag + 1)
        low.withUnsafeBufferPointer { x in
            for f in 0 ..< frameCount where levels[f] >= gate {
                let start = x.baseAddress! + f * hop
                for lag in 1 ... longestLag {
                    vDSP_distancesq(start, 1, start + lag, 1, &difference[lag], vDSP_Length(window))
                }
                // The cumulative mean normalized difference, and the first dip under the threshold.
                var running: Float = 0
                var found: Int?
                var normalized = [Float](repeating: 1, count: longestLag + 1)
                for lag in 1 ... longestLag {
                    running += difference[lag]
                    normalized[lag] = running > 0 ? difference[lag] * Float(lag) / running : 1
                }
                var lag = shortestLag
                while lag < longestLag {
                    if normalized[lag] < 0.12 {
                        while lag + 1 < longestLag, normalized[lag + 1] < normalized[lag] { lag += 1 }
                        found = lag
                        break
                    }
                    lag += 1
                }
                guard let tau = found, tau > shortestLag, tau < longestLag else { continue }
                let a = normalized[tau - 1], b = normalized[tau], c = normalized[tau + 1]
                let shift = (a - c) / (2 * (a - 2 * b + c))
                let period = Float(tau) + (shift.isFinite && abs(shift) < 1 ? shift : 0)
                let frequency = Float(fs) / period
                guard frequency >= 70, frequency <= 1100 else { continue }
                notes.append(69 + 12 * log2(frequency / 440))
            }
        }
        return notes
    }

    /// Low-passed under a quarter of the new rate with a windowed sinc, then every `factor`th sample.
    private static func downsample(_ samples: [Float], by factor: Int, rate: Double) -> [Float] {
        let taps = 64
        let cutoff = 0.45 / Double(factor)
        let filter: [Float] = (0 ..< taps).map { i in
            let x = Double(i) - Double(taps - 1) / 2
            let sinc = x == 0 ? 2 * cutoff : sin(2 * Double.pi * cutoff * x) / (Double.pi * x)
            let window = 0.54 - 0.46 * cos(2 * Double.pi * Double(i) / Double(taps - 1))
            return Float(sinc * window)
        }
        let count = (samples.count - taps) / factor
        guard count > 0 else { return [] }
        var out = [Float](repeating: 0, count: count)
        vDSP_desamp(samples, vDSP_Stride(factor), filter, &out, vDSP_Length(count), vDSP_Length(taps))
        return out
    }
}
