import Accelerate
import AVFoundation
import SoundAnalysis
import os

private let micLog = Logger(subsystem: LOG_SUBSYSTEM, category: "App")

/// What a part of a recording from the microphone sounds like, which decides whether its key counts.
enum SoundKind: String, Codable, CaseIterable {
    case music, speech, noise, silence
}

/// How readily each kind is heard, from 0 to 1. A higher Silence takes louder parts as silence, a higher Noise asks
/// the classifier to be surer before a part counts as music, and a higher Speech takes more parts as speech.
struct RecordingSensitivity: Codable, Equatable {
    /// Where each bar starts, and where a double-click on it puts it back.
    static let standard = 0.5

    var silence = standard
    var noise = standard
    var speech = standard

    /// The level under which a part is silent, in dBFS.
    var silenceLevel: Float { Float(-60 + 30 * silence) }
    /// The music score that a part needs to count as music.
    var musicScore: Float { Float(0.3 + 0.5 * noise) }
    /// The speech score that a part needs to count as speech.
    var speechScore: Float { Float(0.8 - 0.6 * speech) }
}

/// A recording from the microphone, in cells of a quarter second: the level of each cell, the scores that Apple's sound
/// classifier gave the window around it, and the parts that a person added to the key or left out of it. The parts
/// used for the key are worked out from these each time, so a change of sensitivity moves them at once.
struct RecordingAnalysis: Codable, Equatable {
    static let cell = 0.25
    /// Music shorter than this is left out, and a gap in music shorter than this is filled.
    static let shortest = 2.0

    var rate: Double
    var levels: [Float] = []
    /// -1 while the classifier hasn't reached the cell yet.
    var music: [Float] = []
    var speech: [Float] = []
    var silence: [Float] = []
    var sensitivity = RecordingSensitivity()
    var edits: [Edit] = []

    /// A part that a click or a drag added to the key or left out of it, applied in order over what was heard.
    struct Edit: Codable, Equatable {
        var start: Double
        var end: Double
        var include: Bool
    }

    struct Segment: Equatable {
        let kind: SoundKind
        let start: Double
        let end: Double
    }

    var duration: Double { Double(levels.count) * Self.cell }

    mutating func addCell(level: Float) {
        levels.append(level)
        music.append(-1)
        speech.append(-1)
        silence.append(-1)
    }

    /// Scores for the cells whose middles fall between `start` and `end`, in seconds.
    mutating func score(from start: Double, to end: Double, music m: Float, speech s: Float, silence q: Float) {
        guard !levels.isEmpty else { return }
        let first = max(0, Int((start / Self.cell).rounded(.down)))
        let last = min(levels.count - 1, Int((end / Self.cell).rounded(.up)) - 1)
        guard first <= last else { return }
        for i in first ... last {
            music[i] = m
            speech[i] = s
            silence[i] = q
        }
    }

    func kind(at i: Int) -> SoundKind {
        if levels[i] < sensitivity.silenceLevel || silence[i] > 0.6 { return .silence }
        let m = music[i], s = speech[i]
        if m < 0 { return .noise }
        let speaking = s >= sensitivity.speechScore && s > m
        if m >= sensitivity.musicScore, !speaking { return .music }
        return speaking ? .speech : .noise
    }

    func kinds() -> [SoundKind] { levels.indices.map(kind(at:)) }

    /// The cells used for the key: music, with its short gaps filled and its short bits left out, then the edits.
    func included() -> [Bool] {
        let count = levels.count
        var keep = kinds().map { $0 == .music }
        let short = Int(Self.shortest / Self.cell)
        // Gaps first, so two parts of a song with a breath between them stay one part.
        var i = 0
        while i < count {
            guard !keep[i] else { i += 1; continue }
            var j = i
            while j < count, !keep[j] { j += 1 }
            if i > 0, j < count, j - i < short { for k in i ..< j { keep[k] = true } }
            i = j
        }
        i = 0
        while i < count {
            guard keep[i] else { i += 1; continue }
            var j = i
            while j < count, keep[j] { j += 1 }
            if j - i < short { for k in i ..< j { keep[k] = false } }
            i = j
        }
        for edit in edits {
            let first = max(0, Int((edit.start / Self.cell).rounded()))
            let last = min(count, Int((edit.end / Self.cell).rounded()))
            if first < last { for k in first ..< last { keep[k] = edit.include } }
        }
        return keep
    }

    /// The run of cells left out of the key around `time`, nil when that cell is used for the key.
    func leftOut(at time: Double) -> ClosedRange<Double>? {
        let keep = included()
        let i = Int(time / Self.cell)
        guard keep.indices.contains(i), !keep[i] else { return nil }
        var from = i, to = i + 1
        while from > 0, !keep[from - 1] { from -= 1 }
        while to < keep.count, !keep[to] { to += 1 }
        return Double(from) * Self.cell ... Double(to) * Self.cell
    }

    /// The parts used for the key, in seconds.
    func regions() -> [ClosedRange<Double>] {
        runs(of: included()).filter(\.value).map { Double($0.start) * Self.cell ... Double($0.end) * Self.cell }
    }

    /// Runs of cells of one kind, for drawing.
    func segments() -> [Segment] {
        runs(of: kinds()).map { Segment(kind: $0.value, start: Double($0.start) * Self.cell, end: Double($0.end) * Self.cell) }
    }

    private func runs<T: Equatable>(of values: [T]) -> [(value: T, start: Int, end: Int)] {
        var result: [(value: T, start: Int, end: Int)] = []
        var i = 0
        while i < values.count {
            var j = i
            while j < values.count, values[j] == values[i] { j += 1 }
            result.append((values[i], i, j))
            i = j
        }
        return result
    }

    /// The pieces that a click changes, in order: each part used for the key, and each run of one kind left out of it.
    struct Piece: Equatable {
        let range: ClosedRange<Double>
        /// Music used for the key, or the kind of a part left out of it.
        let kind: SoundKind
        let included: Bool
    }

    func pieces() -> [Piece] {
        let keep = included(), kinds = kinds()
        let keys: [Int] = keep.indices.map { keep[$0] ? -1 : SoundKind.allCases.firstIndex(of: kinds[$0])! }
        return runs(of: keys).map { run in
            Piece(range: Double(run.start) * Self.cell ... Double(run.end) * Self.cell,
                  kind: run.value < 0 ? .music : SoundKind.allCases[run.value], included: run.value < 0)
        }
    }

    func piece(at time: Double) -> Piece? { pieces().first { $0.range.lowerBound <= time && time < $0.range.upperBound } }

    /// A click on the line under the waveform, or an Option-click on the waveform: a part used for the key is left
    /// out, and a run of one kind left out of it is added.
    mutating func toggle(at time: Double) {
        guard let piece = piece(at: time) else { return }
        add(Edit(start: piece.range.lowerBound, end: piece.range.upperBound, include: !piece.included))
    }

    /// Adds an edit over the ones that it covers whole, which no longer change anything. A part toggled back to what
    /// was heard leaves no edit, so a later change of sensitivity still moves it.
    mutating func add(_ edit: Edit) {
        edits.removeAll { edit.start <= $0.start && $0.end <= edit.end }
        let first = max(0, Int((edit.start / Self.cell).rounded())), last = min(levels.count, Int((edit.end / Self.cell).rounded()))
        guard first < last else { return }
        let keep = included()
        if keep[first ..< last].allSatisfy({ $0 == edit.include }) { return }
        edits.append(edit)
    }

    /// A drag of an edge of a part used for the key, from `old` to `new`.
    mutating func moveEdge(of region: ClosedRange<Double>, start: Bool, to new: Double) {
        let new = min(duration, max(0, new))
        if start {
            let edge = min(new, region.upperBound - Self.cell)
            add(edge < region.lowerBound ? Edit(start: edge, end: region.lowerBound, include: true)
                : Edit(start: region.lowerBound, end: edge, include: false))
        } else {
            let edge = max(new, region.lowerBound + Self.cell)
            add(edge > region.upperBound ? Edit(start: region.upperBound, end: edge, include: true)
                : Edit(start: edge, end: region.upperBound, include: false))
        }
    }

    /// The classifier's labels that count as music or as speech.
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

    /// The scores of one window of the classifier: the surest label of each group.
    static func scores(_ result: SNClassificationResult) -> (music: Float, speech: Float, silence: Float) {
        var music: Float = 0, speech: Float = 0, silence: Float = 0
        for item in result.classifications {
            let confidence = Float(item.confidence)
            if musicLabels.contains(item.identifier) { music = max(music, confidence) }
            else if speechLabels.contains(item.identifier) { speech = max(speech, confidence) }
            else if item.identifier == "silence" { silence = confidence }
        }
        return (music, speech, silence)
    }

    static func level(_ squares: Float, count: Int) -> Float {
        guard count > 0 else { return -100 }
        return max(-100, 10 * log10(max(squares / Float(count), 1e-10)))
    }
}

/// The classifier's results for a window, handed to a closure on the thread that analyses.
private final class ClassifierObserver: NSObject, SNResultsObserving {
    let handle: (SNClassificationResult) -> Void
    init(_ handle: @escaping (SNClassificationResult) -> Void) { self.handle = handle }

    func request(_: SNRequest, didProduce result: SNResult) {
        if let result = result as? SNClassificationResult { handle(result) }
    }
}

/// Where the recordings live, how a recording on disk becomes a song file, and how one that a crash cut short is
/// brought back. A recording is written as it comes in, as raw samples beside a small file of what was heard, so a
/// crash loses at most the last seconds; it becomes an Apple Lossless file only once it is safely on disk.
enum RecordingStore {
    static var folder: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Muskey/Recordings")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The raw samples, the file of what was heard, and the song file, for a recording named `base`.
    static func samples(_ base: String) -> URL { folder.appending(path: base + ".pcm") }
    static func analysisFile(_ base: String) -> URL { folder.appending(path: base + ".json") }
    static func song(_ base: String) -> URL { folder.appending(path: base + ".m4a") }

    /// The names of the recordings that record now, which no other recording takes and the recovery leaves alone.
    private static var reserved: Set<String> = []
    private static let lock = NSLock()

    /// A name for a new recording, from the time it starts, with a number after it when a recording of the same second
    /// is still on disk or records now, as after Cancel and Record pressed in the same second.
    static func reserveBase() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let stamp = "Recording " + formatter.string(from: Date())
        lock.lock()
        defer { lock.unlock() }
        var base = stamp, number = 1
        let manager = FileManager.default
        while reserved.contains(base) || [samples(base), analysisFile(base), song(base)].contains(where: { manager.fileExists(atPath: $0.path) }) {
            number += 1
            base = "\(stamp) \(number)"
        }
        reserved.insert(base)
        return base
    }

    static func release(_ base: String) {
        lock.lock()
        reserved.remove(base)
        lock.unlock()
    }

    static func isReserved(_ base: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return reserved.contains(base)
    }

    /// The file is a recording's song file, in the recordings folder.
    static func holds(_ path: String) -> Bool {
        URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path
    }

    /// The analysis of a recording's song file, for a file in the recordings folder.
    static func analysis(forSong path: String) -> RecordingAnalysis? {
        let url = URL(fileURLWithPath: path)
        guard url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path else { return nil }
        let file = analysisFile(url.deletingPathExtension().lastPathComponent)
        return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(RecordingAnalysis.self, from: $0) }
    }

    static func save(_ analysis: RecordingAnalysis, base: String) {
        guard let data = try? JSONEncoder().encode(analysis) else { return }
        try? data.write(to: analysisFile(base), options: .atomic)
    }

    static func save(_ analysis: RecordingAnalysis, forSong path: String) {
        save(analysis, base: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
    }

    /// A recording that plays counts as used for the cache cleanup, which a Mac that doesn't keep the time a file was
    /// last read wouldn't see.
    static func touch(forSong path: String) {
        let file = analysisFile(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
    }

    /// The parts of a recording used for its key, nil for a song that isn't a recording or has too little music.
    static func keyRanges(forSong path: String) -> [ClosedRange<Double>]? {
        guard let regions = analysis(forSong: path)?.regions() else { return nil }
        return regions.reduce(0) { $0 + $1.upperBound - $1.lowerBound } >= 3 ? regions : nil
    }

    /// The cache cleanup: recordings that weren't recorded, edited or played for `age` seconds, kept until then even
    /// when they were never saved elsewhere. Raw samples that a crash left wait for the next launch to recover them.
    static func sweep(olderThan age: TimeInterval, keeping kept: Set<String>) -> Int {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: folder.path) else { return 0 }
        let limit = Date().addingTimeInterval(-age)
        var deleted = 0
        // A file of what was heard with neither samples nor a song file beside it, as a quit can leave.
        for name in names where name.hasSuffix(".json") {
            let base = String(name.dropLast(5))
            guard !isReserved(base), !manager.fileExists(atPath: samples(base).path), !manager.fileExists(atPath: song(base).path) else { continue }
            try? manager.removeItem(at: analysisFile(base))
        }
        for name in names where name.hasSuffix(".m4a") {
            let song = folder.appending(path: name), base = String(name.dropLast(4))
            guard !kept.contains(song.path), !manager.fileExists(atPath: samples(base).path) else { continue }
            let dates = [song, analysisFile(base)].compactMap {
                try? $0.resourceValues(forKeys: [.contentModificationDateKey, .contentAccessDateKey])
            }.flatMap { [$0.contentModificationDate, $0.contentAccessDate].compactMap(\.self) }
            guard let last = dates.max(), last < limit else { continue }
            try? manager.removeItem(at: song)
            try? manager.removeItem(at: analysisFile(base))
            deleted += 1
        }
        return deleted
    }

    /// Turns the raw samples of `base` into an Apple Lossless song file and deletes them once the song file reads back
    /// whole. Nil, with the samples kept, when anything fails.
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
                let frames = data.count / 4
                data.withUnsafeBytes { bytes in
                    guard let floats = bytes.baseAddress?.assumingMemoryBound(to: Float.self) else { return }
                    buffer.floatChannelData![0].update(from: floats, count: frames)
                }
                buffer.frameLength = AVAudioFrameCount(frames)
                try file.write(from: buffer)
                written += AVAudioFramePosition(frames)
            }
        } catch {
            return nil
        }
        guard written > 0, let check = try? AVAudioFile(forReading: out), check.length >= written - 4096 else { return nil }
        try? FileManager.default.removeItem(at: raw)
        return out
    }

    /// Recordings that a crash or a forced quit left as raw samples, turned into song files, with what the classifier
    /// hears in them worked out again. Runs off the main thread.
    static func recover() -> [URL] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        var recovered: [URL] = []
        for name in names where name.hasSuffix(".pcm") {
            let base = String(name.dropLast(4))
            // A recording that records now, started right after the launch.
            guard !isReserved(base) else { continue }
            var analysis = (try? Data(contentsOf: analysisFile(base))).flatMap { try? JSONDecoder().decode(RecordingAnalysis.self, from: $0) }
            let rate = analysis?.rate ?? 48000
            // A recording whose microphone never started has nothing to keep.
            let size = (try? FileManager.default.attributesOfItem(atPath: samples(base).path)[.size] as? Int) ?? 0
            if size < 4 {
                try? FileManager.default.removeItem(at: samples(base))
                try? FileManager.default.removeItem(at: analysisFile(base))
                continue
            }
            guard let url = finish(base, rate: rate) else { continue }
            if let fresh = analyze(url, keeping: analysis) { analysis = fresh }
            if let analysis { save(analysis, base: base) }
            recovered.append(url)
        }
        return recovered
    }

    /// The levels and the classifier's scores of a whole song file, keeping the sensitivity and the edits of `old`.
    static func analyze(_ url: URL, keeping old: RecordingAnalysis?) -> RecordingAnalysis? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        var analysis = RecordingAnalysis(rate: rate)
        if let old {
            analysis.sensitivity = old.sensitivity
            analysis.edits = old.edits
        }
        let cellFrames = AVAudioFrameCount(rate * RecordingAnalysis.cell)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: cellFrames) else { return nil }
        while (try? file.read(into: buffer, frameCount: cellFrames)) != nil, buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] {
            var squares: Float = 0
            vDSP_svesq(channel, 1, &squares, vDSP_Length(buffer.frameLength))
            analysis.addCell(level: RecordingAnalysis.level(squares, count: Int(buffer.frameLength)))
        }
        guard let analyzer = try? SNAudioFileAnalyzer(url: url), let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return analysis }
        request.windowDuration = CMTime(seconds: MicRecorder.window, preferredTimescale: 1000)
        request.overlapFactor = 0.5
        let observer = ClassifierObserver { result in
            let scores = RecordingAnalysis.scores(result)
            let start = result.timeRange.start.seconds, length = result.timeRange.duration.seconds
            analysis.score(from: start + length / 4, to: start + length * 3 / 4, music: scores.music, speech: scores.speech, silence: scores.silence)
        }
        guard (try? analyzer.add(request, withObserver: observer)) != nil else { return analysis }
        analyzer.analyze()
        return analysis
    }
}

/// Records the microphone into the recordings folder and tells what it hears as it goes: the level and the kind of each
/// quarter second, and the key of the music, from its first two minutes of music. The sound comes from a microphone of
/// the Mac, from a phone that sends what its own microphone hears through the web remote, or, with `--mic-file PATH`,
/// from a file played in at its own pace, for a Mac without a microphone.
final class MicRecorder: @unchecked Sendable {
    /// The classifier hears windows this long, half of each new.
    static let window = 1.5
    static let keySeconds = 120.0
    /// A phone that sent nothing for this long went away: the recording stops and keeps what it has.
    static let phoneTimeout = 20.0
    /// A microphone of the Mac that gave nothing for this long, even after it was started again, is gone.
    static let micTimeout = 12.0

    enum Source: Equatable {
        /// A microphone of the Mac, the one with this unique ID when it is there, or the default one.
        case microphone(uid: String?, name: String?)
        /// A file played in as if the microphone heard it, `speed` times faster than it plays, then silence.
        case file(String, speed: Double)
        /// A phone's microphone, which sends 16-bit samples at this rate.
        case phone(rate: Double, name: String)
    }

    let base: String
    let source: Source
    private(set) var rate: Double = 48000
    private let queue = DispatchQueue(label: "muskey.mic", qos: .userInitiated)
    private let engine = AVAudioEngine()
    private var fileSource: DispatchSourceTimer?
    private var watchdog: DispatchSourceTimer?
    private var configObserver: NSObjectProtocol?
    private var handle: FileHandle?
    private var analyzer: SNAudioStreamAnalyzer?
    private var observer: ClassifierObserver?
    private var monoFormat: AVAudioFormat?
    private var frames: AVAudioFramePosition = 0
    private var analysis: RecordingAnalysis
    private var cellSquares: Float = 0
    private var cellCount = 0
    /// The last seconds of samples, from frame `ringStart`, for the key of the music in them.
    private var ring: [Float] = []
    private var ringStart: AVAudioFramePosition = 0
    private var keyAnalyzer: KeyAnalyzer?
    private var keyFedUntil: AVAudioFramePosition = 0
    private var keyFed = 0.0
    private var lastSync = Date()
    private var lastSave = Date()
    private var lastPublish = Date.distantPast
    /// When the last samples came, to notice a microphone that stopped or a phone that went away.
    private var lastSamples = Date()
    private var restarts = 0
    /// Starts of the input since sound last came.
    private var restartsSinceSound = 0
    private var stalled = false
    private var stopped = false
    /// Paused: the microphone keeps running, and what it hears isn't kept until the recording resumes.
    private var paused = false
    /// How far a phone's frames run ahead of the recording, by what it sent while the recording was paused.
    private var phoneOffset: Int64 = 0

    /// The microphone that records, by its name.
    private(set) var deviceName = ""
    /// The microphone picked in Settings, when it isn't there or didn't start, and the one that records in its place.
    private(set) var fallback: (tried: String, using: String)?

    /// On the main queue, about ten times a second.
    var onUpdate: (RecordingAnalysis, Double) -> Void = { _, _ in }
    var onKey: (EKResult, Float) -> Void = { _, _ in }
    /// The level of each buffer of samples in dBFS, and the seconds recorded, on the main queue.
    var onLevel: (Float, Double) -> Void = { _, _ in }
    /// The microphone changed while it recorded, like one that was unplugged: its name, and the one that was lost.
    var onDevice: (String, String?) -> Void = { _, _ in }
    /// No sound came for too long: the reason, on the main queue, once.
    var onStall: (String) -> Void = { _ in }

    init(source: Source, sensitivity: RecordingSensitivity) {
        base = RecordingStore.reserveBase()
        self.source = source
        analysis = RecordingAnalysis(rate: 48000)
        analysis.sensitivity = sensitivity
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        RecordingStore.release(base)
    }

    var fromPhone: Bool {
        if case .phone = source { return true }
        return false
    }

    /// Starts recording on the recorder's queue, since macOS can take seconds to open a microphone. `done` gets the
    /// error on the main queue, or nil.
    func start(done: @escaping (Error?) -> Void) {
        queue.async { [self] in
            var failure: Error?
            do { try begin() } catch { failure = error }
            if failure == nil, !stopped { watch() }
            DispatchQueue.main.async { done(failure) }
        }
    }

    private func begin() throws {
        guard !stopped else { return }
        var inputFormat: AVAudioFormat
        var testFile: AVAudioFile?
        switch source {
        case let .file(path, _):
            let audio = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            testFile = audio
            inputFormat = audio.processingFormat
            deviceName = (path as NSString).lastPathComponent
        case let .phone(phoneRate, name):
            guard phoneRate >= 8000, phoneRate <= 192_000,
                  let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: phoneRate, channels: 1, interleaved: false)
            else { throw MicError.noInput }
            inputFormat = format
            deviceName = name
        case let .microphone(uid, picked):
            inputFormat = try pickInput(uid: uid, picked: picked)
        }
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw MicError.noInput }
        rate = inputFormat.sampleRate
        // The sensitivity that the recording started with, from the last recording.
        let sensitivity = analysis.sensitivity
        analysis = RecordingAnalysis(rate: rate)
        analysis.sensitivity = sensitivity
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else { throw MicError.noInput }
        monoFormat = mono
        FileManager.default.createFile(atPath: RecordingStore.samples(base).path, contents: nil)
        handle = try FileHandle(forWritingTo: RecordingStore.samples(base))
        RecordingStore.save(analysis, base: base)

        let stream = SNAudioStreamAnalyzer(format: mono)
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: Self.window, preferredTimescale: 1000)
        request.overlapFactor = 0.5
        let observer = ClassifierObserver { [weak self] in self?.classified($0) }
        try stream.add(request, withObserver: observer)
        analyzer = stream
        self.observer = observer
        keyAnalyzer = KeyAnalyzer(sampleRate: rate)
        lastSamples = Date()

        if let testFile {
            if case let .file(_, speed) = source { playIn(testFile, speed: speed) }
        } else if case let .microphone(uid, _) = source {
            installTap(inputFormat)
            engine.prepare()
            do {
                try engine.start()
            } catch {
                // The picked microphone didn't start: the default one records instead.
                guard fallback == nil, uid?.isEmpty == false, let standard = MicDevices.defaultInput(), use(standard.id) else { throw error }
                fallback = (deviceName, standard.name)
                deviceName = standard.name
                engine.inputNode.removeTap(onBus: 0)
                installTap(engine.inputNode.outputFormat(forBus: 0))
                engine.prepare()
                try engine.start()
            }
            // A microphone that was unplugged, or whose rate changed, stops the engine: it starts again at once.
            configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
                guard let self else { return }
                queue.async { self.restartInput(because: "the microphone changed") }
            }
        }
    }

    /// Points the input at the picked microphone, or at the default one when it isn't there or gives no audio, and
    /// returns the input's format.
    private func pickInput(uid: String?, picked: String?) throws -> AVAudioFormat {
        let standard = MicDevices.defaultInput()
        deviceName = standard?.name ?? "Microphone"
        if let uid, !uid.isEmpty, uid != standard?.uid {
            if let device = MicDevices.all().first(where: { $0.uid == uid }), use(device.id) {
                deviceName = device.name
            } else {
                fallback = (picked ?? uid, deviceName)
            }
        }
        var format = engine.inputNode.outputFormat(forBus: 0)
        // A microphone that is listed but gives no audio, like one on the network that doesn't answer.
        if fallback == nil, uid?.isEmpty == false, format.sampleRate == 0 || format.channelCount == 0, let standard, use(standard.id) {
            fallback = (deviceName, standard.name)
            deviceName = standard.name
            format = engine.inputNode.outputFormat(forBus: 0)
        }
        return format
    }

    /// Takes the input's samples in `format`, turned into mono at the recording's rate, which a microphone that was
    /// changed while it records may not have.
    private func installTap(_ format: AVAudioFormat) {
        let converter: AVAudioConverter? = format.sampleRate == rate ? nil : {
            guard let from = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false),
                  let to = monoFormat else { return nil }
            return AVAudioConverter(from: from, to: to)
        }()
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self, var mixed = Self.mono(buffer) else { return }
            if let converter {
                guard let converted = Self.convert(mixed, rate: format.sampleRate, with: converter) else { return }
                mixed = converted
            }
            queue.async { self.take(mixed) }
        }
    }

    private static func convert(_ samples: [Float], rate: Double, with converter: AVAudioConverter) -> [Float]? {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        let capacity = AVAudioFrameCount(Double(samples.count) * converter.outputFormat.sampleRate / rate + 64)
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if given {
                status.pointee = .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return input
        }
        guard error == nil else { return nil }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }

    /// Records from this device: false when the input won't take it.
    private func use(_ device: AudioObjectID) -> Bool {
        guard let unit = engine.inputNode.audioUnit else { return false }
        var id = device
        return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioObjectID>.size)) == noErr
    }

    enum MicError: LocalizedError {
        case noInput
        var errorDescription: String? { "no microphone input" }
    }

    /// Checks every second that sound still comes. A microphone of the Mac that went quiet, as after it was unplugged,
    /// after the Mac slept or when another app took it, is started again, the picked one or the default one; one that
    /// stays quiet, or a phone that stopped sending, ends the recording.
    private func watch() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in self?.check() }
        watchdog = timer
        timer.resume()
    }

    private func check() {
        guard !stopped, !stalled else { return }
        let quiet = Date().timeIntervalSince(lastSamples)
        switch source {
        case .phone:
            if quiet >= Self.phoneTimeout { stall(String(format: "nothing came from %@ for %.0f s", deviceName, quiet)) }
        case .microphone:
            guard quiet >= 2 else { return }
            // After the Mac slept, the first check sees a long silence, and the microphone gets started again before
            // the recording gives up on it.
            if restartsSinceSound * 2 >= Int(Self.micTimeout) {
                return stall(String(format: "no sound from %@ for %.0f s", deviceName, quiet))
            }
            restartsSinceSound += 1
            restartInput(because: String(format: "no sound for %.0f s", quiet))
        case .file:
            break
        }
    }

    private func stall(_ reason: String) {
        stalled = true
        DispatchQueue.main.async { [weak self] in self?.onStall(reason) }
    }

    /// On the recorder's queue: the input starts again with the microphone that is there now.
    private func restartInput(because reason: String) {
        guard !stopped, case let .microphone(uid, picked) = source else { return }
        restarts += 1
        let before = deviceName
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        engine.reset()
        fallback = nil
        guard let format = try? pickInput(uid: uid, picked: picked), format.sampleRate > 0, format.channelCount > 0 else {
            return micLog.error("microphone: \(reason, privacy: .public), and no microphone is there to start again")
        }
        installTap(format)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            return micLog.error("microphone: \(reason, privacy: .public), and \(self.deviceName, privacy: .public) didn't start again: \(error.localizedDescription, privacy: .public)")
        }
        micLog.notice("microphone: \(reason, privacy: .public), started \(self.deviceName, privacy: .public) again at \(Int(format.sampleRate)) Hz")
        let name = deviceName, lost = before == deviceName ? fallback?.tried : before
        DispatchQueue.main.async { [weak self] in self?.onDevice(name, lost) }
    }

    /// Plays a file in as if it came from the microphone, 25 ms at a time, `speed` times as fast, then silence.
    private func playIn(_ file: AVAudioFile, speed: Double) {
        let chunk = AVAudioFrameCount(file.processingFormat.sampleRate / 40)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 0.025)
        let chunks = max(1, Int(speed.rounded()))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            for _ in 0 ..< chunks {
                if (try? file.read(into: buffer, frameCount: chunk)) != nil, buffer.frameLength > 0, let mixed = Self.mono(buffer) {
                    take(mixed)
                } else {
                    // The file ended: a room that went quiet.
                    take([Float](repeating: 0, count: Int(chunk)))
                }
            }
        }
        fileSource = timer
        timer.resume()
    }

    private static func mono(_ buffer: AVAudioPCMBuffer) -> [Float]? {
        guard let channels = buffer.floatChannelData else { return nil }
        let count = Int(buffer.frameLength), channelCount = Int(buffer.format.channelCount)
        guard count > 0 else { return nil }
        if channelCount == 1 { return Array(UnsafeBufferPointer(start: channels[0], count: count)) }
        var mixed = [Float](repeating: 0, count: count)
        for channel in 0 ..< channelCount {
            vDSP_vsma(channels[channel], 1, [1 / Float(channelCount)], mixed, 1, &mixed, 1, vDSP_Length(count))
        }
        return mixed
    }

    /// Samples from a phone, 16-bit and little-endian at the phone's rate, starting at frame `frame` of the recording.
    /// A gap that a lost request left is filled with silence, up to ten seconds, and samples that came twice are
    /// dropped. False when this recording doesn't take a phone's samples or has stopped.
    @discardableResult
    func feed(_ data: Data, at frame: Int64) -> Bool {
        guard fromPhone, frame >= 0 else { return false }
        var ints = [Int16](repeating: 0, count: data.count / 2)
        _ = ints.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        var samples = [Float](repeating: 0, count: ints.count)
        vDSP_vflt16(ints, 1, &samples, 1, vDSP_Length(ints.count))
        var scale: Float = 1 / 32768
        vDSP_vsmul(samples, 1, &scale, &samples, 1, vDSP_Length(samples.count))
        return queue.sync { [self] in
            guard !stopped, handle != nil else { return false }
            if paused {
                // The phone records on while paused, and the recording goes on after the last of it when it resumes.
                lastSamples = Date()
                phoneOffset = max(phoneOffset, frame + Int64(samples.count) - frames)
                return true
            }
            let frame = frame - phoneOffset
            if frame > frames {
                take([Float](repeating: 0, count: min(Int(frame - frames), Int(rate * 10))))
            } else if frame < frames {
                let overlap = Int(frames - frame)
                guard overlap < samples.count else { return true }
                samples.removeFirst(overlap)
            }
            if !samples.isEmpty { take(samples) }
            return true
        }
    }

    /// On the recorder's queue: writes the samples, measures their level, and hands them to the classifier.
    private func take(_ samples: [Float]) {
        guard !stopped, !stalled, let handle else { return }
        lastSamples = Date()
        restartsSinceSound = 0
        if paused { return }
        do {
            try samples.withUnsafeBytes { try handle.write(contentsOf: $0) }
        } catch {
            // A full disk: the recording stops and keeps what is on disk.
            return stall("the samples couldn't be written: \(error.localizedDescription)")
        }
        var squares: Float = 0
        vDSP_svesq(samples, 1, &squares, vDSP_Length(samples.count))
        let level = RecordingAnalysis.level(squares, count: samples.count)
        let seconds = Double(frames + AVAudioFramePosition(samples.count)) / rate
        DispatchQueue.main.async { [weak self] in self?.onLevel(level, seconds) }
        let cellFrames = Int(rate * RecordingAnalysis.cell)
        for sample in samples {
            cellSquares += sample * sample
            cellCount += 1
            if cellCount == cellFrames {
                analysis.addCell(level: RecordingAnalysis.level(cellSquares, count: cellCount))
                cellSquares = 0
                cellCount = 0
            }
        }
        ring += samples
        let keep = Int(rate * 12)
        // Trimmed a second at a time, since moving twelve seconds of samples for every buffer adds up.
        if ring.count > keep + Int(rate) {
            ringStart += AVAudioFramePosition(ring.count - keep)
            ring.removeFirst(ring.count - keep)
        }
        if let monoFormat, let buffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(samples.count)) {
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            analyzer?.analyze(buffer, atAudioFramePosition: frames)
        }
        frames += AVAudioFramePosition(samples.count)
        let now = Date()
        // A crash loses at most two seconds of samples, and the file of what was heard is at most five seconds behind.
        if now.timeIntervalSince(lastSync) >= 2 {
            try? handle.synchronize()
            lastSync = now
        }
        if now.timeIntervalSince(lastSave) >= 5 {
            RecordingStore.save(analysis, base: base)
            lastSave = now
        }
        if now.timeIntervalSince(lastPublish) >= 0.1 { publish() }
    }

    private func publish() {
        lastPublish = Date()
        let analysis = analysis, seconds = Double(frames) / rate
        DispatchQueue.main.async { [weak self] in self?.onUpdate(analysis, seconds) }
    }

    /// On the recorder's queue, from inside `analyze`: the scores of a window, and its music for the key.
    private func classified(_ result: SNClassificationResult) {
        let scores = RecordingAnalysis.scores(result)
        let start = result.timeRange.start.seconds, length = result.timeRange.duration.seconds
        // The middle half of each window, since the next window starts halfway through it.
        let from = start + length / 4, to = start + length * 3 / 4
        analysis.score(from: from, to: to, music: scores.music, speech: scores.speech, silence: scores.silence)
        let first = max(0, Int((from / RecordingAnalysis.cell).rounded(.down)))
        guard first < analysis.levels.count, analysis.kind(at: first) == .music, keyFed < Self.keySeconds, let keyAnalyzer else { return }
        let lower = max(AVAudioFramePosition(from * rate), keyFedUntil, ringStart)
        let upper = min(AVAudioFramePosition(to * rate), ringStart + AVAudioFramePosition(ring.count))
        guard upper > lower else { return }
        let slice = Array(ring[Int(lower - ringStart) ..< Int(upper - ringStart)])
        keyFedUntil = upper
        keyFed += Double(slice.count) / rate
        keyAnalyzer.append(slice) { [weak self] result, peak in self?.onKey(result, peak) }
    }

    /// The sensitivity changes what counts as music from here on, and in what was recorded so far.
    func setSensitivity(_ sensitivity: RecordingSensitivity) {
        queue.async { [self] in
            analysis.sensitivity = sensitivity
            publish()
        }
    }

    /// Pauses or resumes. What was recorded is written to disk at the pause, which may last long.
    func setPaused(_ on: Bool) {
        queue.async { [self] in
            guard !stopped, paused != on else { return }
            paused = on
            guard on, let handle else { return }
            try? handle.synchronize()
            lastSync = Date()
            RecordingStore.save(analysis, base: base)
            lastSave = Date()
        }
    }

    func setEdits(_ edits: [RecordingAnalysis.Edit]) {
        queue.async { [self] in
            analysis.edits = edits
            publish()
        }
    }

    /// Stops whatever gives the samples, on the recorder's queue.
    private func halt() {
        stopped = true
        watchdog?.cancel()
        watchdog = nil
        if case .microphone = source {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        fileSource?.cancel()
        fileSource = nil
    }

    /// Stops recording, finishes the song file off the main queue, and hands its URL to `done` on the main queue, or
    /// nil when the samples couldn't be turned into a song file (they stay in the folder, for the next launch). A
    /// recording that was already stopped or cancelled answers nil.
    func stop(_ done: @escaping (URL?, RecordingAnalysis) -> Void) {
        queue.async { [self] in
            guard !stopped else {
                let analysis = analysis
                return DispatchQueue.main.async { done(nil, analysis) }
            }
            halt()
            analyzer?.completeAnalysis()
            if cellCount > Int(rate * RecordingAnalysis.cell) / 4 {
                analysis.addCell(level: RecordingAnalysis.level(cellSquares, count: cellCount))
            }
            try? handle?.synchronize()
            try? handle?.close()
            let started = handle != nil
            handle = nil
            // Nothing was recorded, so nothing is kept.
            guard started, frames > 0 else {
                try? FileManager.default.removeItem(at: RecordingStore.samples(base))
                try? FileManager.default.removeItem(at: RecordingStore.analysisFile(base))
                let analysis = analysis
                return DispatchQueue.main.async { done(nil, analysis) }
            }
            RecordingStore.save(analysis, base: base)
            let url = RecordingStore.finish(base, rate: rate)
            let analysis = analysis
            DispatchQueue.main.async { done(url, analysis) }
        }
    }

    /// Stops recording and deletes the samples and the analysis, then calls `done` on the main queue.
    func cancel(_ done: @escaping () -> Void) {
        queue.async { [self] in
            if !stopped {
                halt()
                analyzer?.completeAnalysis()
                try? handle?.close()
                handle = nil
            }
            try? FileManager.default.removeItem(at: RecordingStore.samples(base))
            try? FileManager.default.removeItem(at: RecordingStore.analysisFile(base))
            try? FileManager.default.removeItem(at: RecordingStore.song(base))
            DispatchQueue.main.async(execute: done)
        }
    }

    /// Writes what is on disk so far without stopping, for a quit that leaves no time to finish the song file.
    func flush() {
        queue.sync {
            guard !stopped else { return }
            try? handle?.synchronize()
            RecordingStore.save(analysis, base: base)
        }
    }
}

/// The Mac's audio inputs, by their unique ID, which stays the same across launches and reconnections.
enum MicDevices {
    struct Device: Hashable {
        let id: AudioObjectID
        let uid: String
        let name: String
    }

    static func all() -> [Device] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard inputChannels(id) > 0, let uid = string(id, kAudioDevicePropertyDeviceUID), let name = string(id, kAudioObjectPropertyName) else { return nil }
            // Muskey's own aggregate devices, which it makes to hear other apps, aren't microphones.
            if uid.hasPrefix("Muskey") || name.hasPrefix("Muskey") { return nil }
            return Device(id: id, uid: uid, name: name)
        }
    }

    static func defaultInput() -> Device? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return Device(id: id, uid: string(id, kAudioDevicePropertyDeviceUID) ?? "", name: string(id, kAudioObjectPropertyName) ?? "Microphone")
    }

    private static func inputChannels(_ id: AudioObjectID) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioObjectPropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let list = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { list.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, list) == noErr else { return 0 }
        let buffers = UnsafeMutableAudioBufferListPointer(list.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0) }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
