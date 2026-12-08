import Foundation

/// Work that the iPhone app asks the Mac for, when the Mac gives the result sooner than the iPhone would: the notes of
/// one instrument, or the start of each line of lyrics in the vocals. Both hear the song's stems, which the Mac
/// separates first when its cache doesn't have them.
enum PhoneWork: Sendable {
    /// The notes of one instrument, of the whole song or of a loop.
    case notes(Stem, ClosedRange<Double>?)
    /// The lines of lyrics to find in the vocals.
    case lyrics([String])

    /// What the job does, to tell a second ask for the same work from another one.
    var key: String {
        switch self {
        case let .notes(stem, range): "notes \(stem.name) \(range.map { "\($0.lowerBound)-\($0.upperBound)" } ?? "song")"
        case let .lyrics(lines): "lyrics \(lines.count) \(lines.joined(separator: "\n").hashValue)"
        }
    }

    /// The step that the iPhone reads while the job runs.
    var step: String {
        switch self {
        case let .notes(stem, _): "Transcribing the \(stem.name.lowercased())"
        case .lyrics: "Timing the lyrics"
        }
    }

    /// The models are on the Mac, for the separation and for the work.
    var installed: Bool {
        switch self {
        case .notes: StemModel.installed && Dettato.installed
        case .lyrics: StemModel.installed && AlignerModel.installed
        }
    }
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

/// How fast the Mac transcribes notes and fits lyrics for the iPhone, learned from its last jobs: seconds of audio
/// heard in each second of work. The iPhone weighs them against its own speeds.
enum WorkSpeed {
    enum Kind: String {
        case notes, lyrics
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var running = false

    /// The Mac transcribes notes or fits lyrics for an iPhone now, which `api/hello` reads off the main thread.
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
