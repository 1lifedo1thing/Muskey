import Accelerate
import AVFoundation
import Foundation
import os
import SoundAnalysis

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Recording")

enum MicError: LocalizedError {
    case denied
    case noInput
    case nothingRecorded

    var errorDescription: String? {
        switch self {
        case .denied: "Muskey can't use the microphone"
        case .noInput: "The microphone couldn't start"
        case .nothingRecorded: "Nothing was recorded"
        }
    }
}

/// Records the microphone into the Recordings folder of the Muskey folder, as the Mac's microphone recording does: the
/// samples go to disk as they come, raw, so a crash loses at most two seconds, and become an Apple Lossless file once
/// the recording stops. Apple's sound classifier listens along, and the key is read from the parts that it hears as
/// music, from their first two minutes.
final class LiveMicRecorder: MicRecorder {
    private var session: MicRecordingSession?

    init() {
        DispatchQueue.global(qos: .utility).async { MicRecordingSession.recover() }
    }

    var isRecording: Bool { session?.isRecording ?? false }
    var elapsed: TimeInterval { session?.elapsed ?? 0 }
    var level: Float { session?.level ?? 0 }

    func start() throws {
        guard !isRecording else { return }
        let session = MicRecordingSession()
        try session.start()
        self.session = session
    }

    func stop() async throws -> URL {
        guard let session, session.isRecording else { throw MicError.nothingRecorded }
        let url = try await session.stop()
        if let key = session.key {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int).map { Int64($0) } ?? 0
            SongAnalysisStore.shared.store(.init(key: key, bpm: nil), forID: "local:Recordings/\(url.lastPathComponent)|\(size)")
        }
        return url
    }
}

/// One recording, on a queue of its own.
final class MicRecordingSession: @unchecked Sendable {
    static let keySeconds = 120.0
    static let window = 1.5

    static var folder: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = documents.appendingPathComponent("Recordings")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "muskey.recording", qos: .userInitiated)
    private var _recording = false
    private var _elapsed: TimeInterval = 0
    private var _level: Float = 0
    private var _key: String?

    // Used on `queue` only.
    private var engine: AVAudioEngine?
    private var handle: FileHandle?
    private var base = ""
    private var rate = 48000.0
    private var frames: AVAudioFramePosition = 0
    private var lastSync = Date()
    private var analyzer: SNAudioStreamAnalyzer?
    private var observer: Observer?
    private var monoFormat: AVAudioFormat?
    private var ring: [Float] = []
    private var ringStart: AVAudioFramePosition = 0
    private var music: [Float] = []
    private var musicUntil: AVAudioFramePosition = 0

    var isRecording: Bool { lock.withLock { _recording } }
    var elapsed: TimeInterval { lock.withLock { _elapsed } }
    var level: Float { lock.withLock { _level } }
    /// The key found once the recording stopped.
    var key: String? { lock.withLock { _key } }

    func start() throws {
        guard !isRecording else { return }
        switch AVAudioApplication.shared.recordPermission {
        case .denied: throw MicError.denied
        case .undetermined: AVAudioApplication.requestRecordPermission { _ in }
        default: break
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP, .allowBluetoothHFP])
        try session.setActive(true)
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false)
        else {
            restoreSession()
            throw MicError.noInput
        }
        let base = Self.reserveBase()
        FileManager.default.createFile(atPath: Self.samples(base).path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: Self.samples(base)) else {
            restoreSession()
            throw MicError.noInput
        }
        try? JSONEncoder().encode(["rate": format.sampleRate]).write(to: Self.info(base))
        queue.sync {
            self.engine = engine
            self.handle = handle
            self.base = base
            rate = format.sampleRate
            frames = 0
            lastSync = Date()
            monoFormat = mono
            ring = []
            ringStart = 0
            music = []
            musicUntil = 0
            let analyzer = SNAudioStreamAnalyzer(format: mono)
            if let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) {
                request.windowDuration = CMTime(seconds: Self.window, preferredTimescale: 1000)
                request.overlapFactor = 0.5
                let observer = Observer { [weak self] result in
                    // Results may come on the analyzer's own queue.
                    self?.queue.async { self?.classified(result) }
                }
                if (try? analyzer.add(request, withObserver: observer)) != nil {
                    self.analyzer = analyzer
                    self.observer = observer
                }
            }
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self, let samples = Self.mono(buffer) else { return }
            queue.async { self.take(samples) }
        }
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            try? handle.close()
            try? FileManager.default.removeItem(at: Self.samples(base))
            try? FileManager.default.removeItem(at: Self.info(base))
            restoreSession()
            throw MicError.noInput
        }
        lock.withLock {
            _recording = true
            _elapsed = 0
            _level = 0
        }
    }

    func stop() async throws -> URL {
        guard isRecording else { throw MicError.nothingRecorded }
        lock.withLock { _recording = false }
        let result: (base: String, rate: Double, frames: AVAudioFramePosition, music: [Float]) = await withCheckedContinuation { continuation in
            queue.async { [self] in
                engine?.inputNode.removeTap(onBus: 0)
                engine?.stop()
                engine = nil
                analyzer?.completeAnalysis()
                analyzer = nil
                observer = nil
                try? handle?.synchronize()
                try? handle?.close()
                handle = nil
                continuation.resume(returning: (base, rate, frames, music))
            }
        }
        restoreSession()
        guard result.frames > 0 else {
            try? FileManager.default.removeItem(at: Self.samples(result.base))
            try? FileManager.default.removeItem(at: Self.info(result.base))
            throw MicError.nothingRecorded
        }
        let url = try await Task.detached(priority: .userInitiated) { () throws -> URL in
            guard let url = Self.finish(result.base, rate: result.rate) else { throw MicError.nothingRecorded }
            return url
        }.value
        // The key of the music in it, or of the whole recording when the classifier heard no music.
        let music = result.music
        let key: String? = await Task.detached(priority: .utility) {
            if Double(music.count) / result.rate >= 4 { return EssentiaAnalyzer.key(music, rate: result.rate) }
            guard let (samples, rate) = EssentiaAnalyzer.mono(url, seconds: Self.keySeconds) else { return nil }
            return EssentiaAnalyzer.analyze(samples, rate: rate).key
        }.value
        lock.withLock { _key = key }
        return url
    }

    private func restoreSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
    }

    // MARK: On the queue

    private func take(_ samples: [Float]) {
        guard let handle else { return }
        do {
            try samples.withUnsafeBytes { try handle.write(contentsOf: $0) }
        } catch {
            log.error("recording: the samples couldn't be written: \(error.localizedDescription, privacy: .public)")
            return
        }
        var squares: Float = 0
        vDSP_svesq(samples, 1, &squares, vDSP_Length(samples.count))
        let decibels = 10 * log10(max(squares / Float(max(1, samples.count)), 1e-10))
        frames += AVAudioFramePosition(samples.count)
        let seconds = Double(frames) / rate
        lock.withLock {
            // Decibels from −60 to 0 dBFS, for the meter.
            _level = max(0, min(1, (decibels + 60) / 60))
            _elapsed = seconds
        }
        ring += samples
        let keep = Int(rate * 12)
        if ring.count > keep + Int(rate) {
            ringStart += AVAudioFramePosition(ring.count - keep)
            ring.removeFirst(ring.count - keep)
        }
        if let monoFormat, let analyzer, let buffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(samples.count)) {
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            analyzer.analyze(buffer, atAudioFramePosition: frames - AVAudioFramePosition(samples.count))
        }
        if Date().timeIntervalSince(lastSync) >= 2 {
            try? handle.synchronize()
            lastSync = Date()
        }
    }

    /// The middle half of each window that the classifier hears as music goes to the key, up to two minutes of it.
    private func classified(_ result: SNClassificationResult) {
        var musicScore: Float = 0, speech: Float = 0
        for item in result.classifications {
            if Self.musicLabels.contains(item.identifier) { musicScore = max(musicScore, Float(item.confidence)) }
            if Self.speechLabels.contains(item.identifier) { speech = max(speech, Float(item.confidence)) }
        }
        guard musicScore >= 0.5, musicScore > speech, Double(music.count) / rate < Self.keySeconds else { return }
        let start = result.timeRange.start.seconds, length = result.timeRange.duration.seconds
        let lower = max(AVAudioFramePosition((start + length / 4) * rate), musicUntil, ringStart)
        let upper = min(AVAudioFramePosition((start + length * 3 / 4) * rate), ringStart + AVAudioFramePosition(ring.count))
        guard upper > lower else { return }
        music += ring[Int(lower - ringStart) ..< Int(upper - ringStart)]
        musicUntil = upper
    }

    private static func mono(_ buffer: AVAudioPCMBuffer) -> [Float]? {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return nil }
        let count = Int(buffer.frameLength), channels = Int(buffer.format.channelCount)
        var out = Array(UnsafeBufferPointer(start: data[0], count: count))
        guard channels > 1 else { return out }
        for c in 1 ..< channels { vDSP_vadd(out, 1, data[c], 1, &out, 1, vDSP_Length(count)) }
        var scale = 1 / Float(channels)
        vDSP_vsmul(out, 1, &scale, &out, 1, vDSP_Length(count))
        return out
    }

    // MARK: Files

    static func samples(_ base: String) -> URL { folder.appendingPathComponent(base + ".pcm") }
    static func info(_ base: String) -> URL { folder.appendingPathComponent(base + ".json") }
    static func song(_ base: String) -> URL { folder.appendingPathComponent(base + ".m4a") }

    /// A name from the time that the recording starts, with a number after it when that second is taken.
    static func reserveBase() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let stamp = "Recording " + formatter.string(from: Date())
        var base = stamp, number = 1
        while [samples(base), info(base), song(base)].contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            number += 1
            base = "\(stamp) \(number)"
        }
        return base
    }

    /// Turns the raw samples into an Apple Lossless file and deletes them once the file reads back whole.
    static func finish(_ base: String, rate: Double) -> URL? {
        let raw = samples(base), out = song(base)
        guard let input = try? FileHandle(forReadingFrom: raw),
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else { return nil }
        defer { try? input.close() }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                                       AVEncoderBitDepthHintKey: 24]
        try? FileManager.default.removeItem(at: out)
        var written: AVAudioFramePosition = 0
        do {
            let file = try AVAudioFile(forWriting: out, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let chunk = 1 << 16
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk)) else { return nil }
            while let data = try input.read(upToCount: chunk * 4), !data.isEmpty {
                let count = data.count / 4
                data.withUnsafeBytes { bytes in
                    for i in 0 ..< count { buffer.floatChannelData![0][i] = bytes.loadUnaligned(fromByteOffset: i * 4, as: Float.self) }
                }
                buffer.frameLength = AVAudioFrameCount(count)
                try file.write(from: buffer)
                written += AVAudioFramePosition(count)
            }
        } catch {
            return nil
        }
        guard written > 0, let check = try? AVAudioFile(forReading: out), check.length >= written - 4096 else { return nil }
        try? FileManager.default.removeItem(at: raw)
        try? FileManager.default.removeItem(at: info(base))
        return out
    }

    /// Recordings that a crash or a forced quit left as raw samples, turned into song files at launch.
    static func recover() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasSuffix(".pcm") {
            let base = String(name.dropLast(4))
            let size = (try? FileManager.default.attributesOfItem(atPath: samples(base).path)[.size] as? Int) ?? 0
            if size < 4 {
                try? FileManager.default.removeItem(at: samples(base))
                try? FileManager.default.removeItem(at: info(base))
                continue
            }
            let rate = (try? Data(contentsOf: info(base))).flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) }?["rate"] ?? 48000
            if let url = finish(base, rate: rate) { log.info("recording: recovered \(url.lastPathComponent, privacy: .public)") }
        }
    }

    /// The classifier's labels that count as music or as speech, as on the Mac.
    static let musicLabels: Set<String> = [
        "music", "singing", "choir_singing", "rapping", "humming", "whistling", "yodeling", "orchestra", "accordion", "acoustic_guitar",
        "bagpipes", "banjo", "bass_drum", "bass_guitar", "bassoon", "bowed_string_instrument", "brass_instrument", "cello", "clarinet",
        "cowbell", "cymbal", "didgeridoo", "disc_scratching", "double_bass", "drum", "drum_kit", "electric_guitar", "electric_piano",
        "electronic_organ", "flute", "french_horn", "glockenspiel", "gong", "guitar", "guitar_strum", "guitar_tapping", "hammond_organ",
        "harmonica", "harp", "harpsichord", "hi_hat", "keyboard_musical", "mallet_percussion", "mandolin", "marimba_xylophone", "oboe",
        "organ", "percussion", "piano", "plucked_string_instrument", "rattle_instrument", "saxophone", "shofar", "singing_bowl", "sitar",
        "snare_drum", "steel_guitar_slide_guitar", "steelpan", "synthesizer", "tabla", "tambourine", "theremin", "timpani", "trombone",
        "trumpet", "ukulele", "vibraphone", "violin_fiddle", "wind_instrument", "zither",
    ]
    static let speechLabels: Set<String> = [
        "speech", "whispering", "chatter", "babble", "shout", "yell", "laughter", "giggling", "chuckle_chortle", "belly_laugh", "snicker",
        "children_shouting",
    ]

    private final class Observer: NSObject, SNResultsObserving {
        let handle: (SNClassificationResult) -> Void
        init(_ handle: @escaping (SNClassificationResult) -> Void) { self.handle = handle }
        func request(_: SNRequest, didProduce result: SNResult) {
            if let result = result as? SNClassificationResult { handle(result) }
        }
    }
}
