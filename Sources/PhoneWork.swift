import Foundation
import NaturalLanguage

/// Work that the iPhone app asks the Mac for, when the Mac gives the result sooner than the iPhone would: the notes of
/// one instrument, the start of each line of lyrics in the vocals, or the lyrics of a song that no lyrics source has.
/// All of them hear the song's stems, which the Mac separates first when its cache doesn't have them.
enum PhoneWork: Sendable {
    /// The notes of one instrument, of the whole song or of a loop.
    case notes(Stem, ClosedRange<Double>?)
    /// The lines of lyrics to find in the vocals.
    case lyrics([String])
    /// The lyrics that Whisper hears in the vocals, for a song that no lyrics source has.
    case write

    /// What the job does, to tell a second ask for the same work from another one.
    var key: String {
        switch self {
        case let .notes(stem, range): "notes \(stem.name) \(range.map { "\($0.lowerBound)-\($0.upperBound)" } ?? "song")"
        case let .lyrics(lines): "lyrics \(lines.count) \(lines.joined(separator: "\n").hashValue)"
        case .write: "write"
        }
    }

    /// The step that the iPhone reads while the job runs.
    var step: String {
        switch self {
        case let .notes(stem, _): "Transcribing the \(stem.name.lowercased())"
        case .lyrics: "Timing the lyrics"
        case .write: "Transcribing the lyrics"
        }
    }

    /// The models are on the Mac, for the separation and for the work.
    var installed: Bool {
        switch self {
        case .notes: StemModel.installed && Dettato.installed
        case .lyrics: StemModel.installed && AlignerModel.installed
        case .write: StemModel.installed && Self.whisper() != nil
        }
    }

    /// The Whisper that writes lyrics for the iPhone: the server or the model that Settings > Lyrics picks, or the
    /// model when Settings picks Apple speech and the model is downloaded. Read from the defaults, since `api/hello`
    /// asks off the main thread.
    static func whisper(_ defaults: UserDefaults = .standard) -> WhisperBackend? {
        switch defaults.string(forKey: "lyricsTranscription").flatMap(LyricsTranscription.init) ?? .apple {
        case .server: WhisperServer(defaults.string(forKey: "whisperServer") ?? "")
        case .model, .apple: WhisperModel.installed ? WhisperModel.shared : nil
        }
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// The phrases that Whisper hears in the vocals of a whole song, cut where the singing pauses, as the Mac cuts them
    /// while a song plays. Whisper picks the language of each phrase until the words heard tell the song's language,
    /// and hears the rest in that one. The job fails when Whisper fails on three phrases in a row, or on every phrase.
    @MainActor static func write(_ vocals: [Float], rate: Double, backend: WhisperBackend, stop: StopFlag,
                                 progress: @escaping @MainActor (Double) -> Void) async throws -> [[LyricsAligner.Heard]] {
        let whisper = WhisperTranscriber(backend: backend, inputRate: rate, vocals: true)
        try await whisper.start()
        defer { whisper.stop() }
        await Task.detached(priority: .userInitiated) {
            let second = Int(rate)
            for start in stride(from: 0, to: vocals.count, by: second) {
                if stop.isSet { return }
                whisper.feed(Array(vocals[start ..< min(vocals.count, start + second)]))
            }
            // A second of silence ends the last phrase.
            whisper.feed([Float](repeating: 0, count: second))
        }.value
        while whisper.waiting > 0 {
            if stop.isSet { throw CancellationError() }
            try Task.checkCancellation()
            let answers = whisper.answers
            if answers.failedInARow >= 3 { throw Failure("Whisper failed on \(answers.failedInARow) phrases in a row") }
            let done = answers.answered + answers.failed
            progress(Double(done) / Double(max(1, done + whisper.waiting)))
            if whisper.language == nil, let language = settledLanguage(of: whisper.heardPhrases) { whisper.language = language }
            try await Task.sleep(for: .milliseconds(250))
        }
        let answers = whisper.answers
        if answers.answered == 0, answers.failed > 0 { throw Failure("Whisper failed on every phrase") }
        return whisper.heardPhrases
    }

    /// The language of a song once 20 words or more were heard, when most of their letters are in one language.
    /// Whisper guesses again for each phrase otherwise, and writes a chorus sung in Romanian as English that nobody sang.
    static func settledLanguage(of phrases: [[LyricsAligner.Heard]]) -> String? {
        let lines = phrases.map { $0.map(\.text).joined(separator: " ") }
        guard lines.reduce(0, { $0 + $1.split(separator: " ").count }) >= 20 else { return nil }
        var letters: [String: Int] = [:]
        for line in lines {
            let count = line.count(where: \.isLetter)
            guard count >= 8 else { continue }
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(line)
            if let language = recognizer.dominantLanguage { letters[language.rawValue, default: 0] += count }
        }
        let total = letters.values.reduce(0, +)
        guard let most = letters.max(by: { $0.value < $1.value }), total > 0, Double(most.value) >= 0.7 * Double(total) else { return nil }
        // Whisper names Chinese zh, where the recognizer says zh-Hans.
        return String(most.key.prefix { $0 != "-" })
    }
}

/// The lyrics that the Mac wrote for the iPhone, which the iPhone keeps as the song's lyrics.
struct PhoneWrittenLyrics: Encodable {
    let lines: [HeardLyrics.Line]
    /// Words heard in the whole song.
    let words: Int
    /// The language of the words, as a two-letter code, when the words tell it.
    let language: String?
}

/// The notes that the iPhone reads, in the shape of its own `Note`.
struct PhoneNotes: Encodable {
    struct Note: Encodable {
        let pitch: Int
        let start: Double
        let duration: Double
        /// Dettato hears no velocity.
        let velocity: Float = 1
    }

    let notes: [Note]
}

/// Where the lines of lyrics start in the vocals. The iPhone times the lines between them with its own aligner, as
/// the Mac does with the fit of its own lyrics.
struct PhoneLyricsFit: Encodable {
    /// The index of each line that was found, and the second at which its first word is sung.
    let lines: [Int]
    let starts: [Double]
    /// Lines with words to sing, without the ones in brackets.
    let sung: Int
    /// Enough lines were found to time the others by.
    let usable: Bool
}

/// How fast the Mac transcribes notes, fits lyrics and writes lyrics for the iPhone, learned from its last jobs: seconds
/// of audio heard in each second of work. The iPhone weighs them against its own speeds.
enum WorkSpeed {
    enum Kind: String {
        case notes, lyrics, write
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var running = false

    /// The Mac transcribes notes, fits lyrics or writes lyrics for an iPhone now, which `api/hello` reads off the main
    /// thread.
    static var working: Bool {
        get { lock.withLock { running } }
        set { lock.withLock { running = newValue } }
    }

    private static func key(_ kind: Kind) -> String { "phoneWorkSpeeds.\(kind.rawValue)" }

    /// Keeps one job's speed. A short loop is mostly the time that the models take to start, so it isn't kept.
    static func record(_ kind: Kind, audio: Double, seconds: Double) {
        guard audio >= 5, seconds > 0.05 else { return }
        let speed = audio / seconds
        guard speed.isFinite, speed > 0.01, speed < 10000 else { return }
        lock.withLock {
            let speeds = (UserDefaults.standard.array(forKey: key(kind)) as? [Double]) ?? []
            UserDefaults.standard.set(Array((speeds + [speed]).suffix(8)), forKey: key(kind))
        }
    }

    /// The middle speed of the last jobs, the lower one of an even count, nil before the first job.
    static func learned(_ kind: Kind) -> Double? {
        let speeds = lock.withLock { (UserDefaults.standard.array(forKey: key(kind)) as? [Double]) ?? [] }
        guard !speeds.isEmpty else { return nil }
        return speeds.sorted()[(speeds.count - 1) / 2]
    }
}
