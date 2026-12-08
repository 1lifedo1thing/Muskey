import Foundation

/// Chooses where the notes of an instrument are transcribed, or where the lines of lyrics are timed: on the iPhone, or
/// on a paired Mac.
///
/// Both hear the song's stems: the notes hear one instrument, and the lyrics timing model hears the vocals. A device
/// without the stems separates them first, at the speed that `StemsPlanner` weighs. A Mac has to receive the song when
/// it doesn't have it, and sends back a few kilobytes of results. The planner estimates for each device the seconds
/// until the result is on the iPhone, and picks the soonest one.
///
/// Lyrics are timed in one of three ways, from the least to the most reliable: by the words that Apple's speech
/// transcriber hears, by the lyrics timing model on the whole song, or by that model on the vocals. The most reliable
/// way that a device can do wins, even when another way would be faster, since the times are kept for the song and
/// shown on every play. Between devices that time them the same way, the soonest one wins.
///
/// Lyrics that no source has are written by ear the same way: Whisper on a Mac hears the vocals and picks their
/// language itself, and Apple's speech transcriber on the iPhone needs the language before it starts and knows fewer
/// of them, so a Mac with Whisper wins over the iPhone, and the soonest of those Macs wins between them.
enum WorkPlanner {
    enum Kind: String, Sendable {
        /// The notes of an instrument, the times of lyrics without times, and lyrics that no source has.
        case notes, lyrics, write
    }

    /// How the lines of lyrics are timed, or written.
    enum Method: Int, Comparable, Sendable, CustomStringConvertible {
        /// Apple's speech transcriber, by the words that it hears.
        case heard
        /// The lyrics timing model on the whole song.
        case fitSong
        /// The lyrics timing model on the vocals.
        case fitVocals
        /// Whisper on the vocals, which writes lyrics.
        case whisper

        static func < (lhs: Method, rhs: Method) -> Bool { lhs.rawValue < rhs.rawValue }

        var description: String {
            switch self {
            case .heard: "heard"
            case .fitSong: "fit on the song"
            case .fitVocals: "fit on the vocals"
            case .whisper: "Whisper on the vocals"
            }
        }
    }

    struct Job: Equatable, Sendable {
        var kind: Kind
        /// The song's length.
        var duration: TimeInterval
        /// The seconds of the song that the work hears: a loop with its context, or the whole song.
        var heard: TimeInterval
        /// The size of the song's file, which goes to a Mac that doesn't have the song.
        var bytes: Int64
        /// False for a song of a Mac's folders that plays on the Mac, or streams before its copy arrives: the iPhone
        /// can't do the work, and only a Mac that has the song can.
        var phoneHasFile = true
    }

    struct Phone: Equatable, Sendable {
        /// Seconds of audio heard in each second of work. Zero when the iPhone can't do it: its model isn't downloaded,
        /// or every way was tried.
        var speed: Double
        /// Seconds until the stems that the work hears are on the iPhone: zero when they are or the work doesn't hear
        /// them, infinity when nothing can separate them.
        var stemsWait: TimeInterval
        /// How the iPhone would time lyrics.
        var method: Method = .fitVocals
    }

    struct Mac: Equatable, Sendable {
        var id: String
        /// Seconds of audio heard in each second of work.
        var speed: Double
        /// Seconds of song separated in each second, and the seconds before a separation starts.
        var stemsSpeed: Double
        var startup: TimeInterval
        /// The Mac separates another song, which leaves no separation for this one.
        var busy: Bool
        /// The Mac transcribes notes or times lyrics for an iPhone already.
        var working: Bool
        var hasStems: Bool
        var hasSong: Bool
        /// Bytes per second from the Mac, and to it.
        var download: Double
        var upload: Double
        var latency: TimeInterval
    }

    struct Estimate: Equatable, Sendable {
        var device: StemsPlanner.Device
        /// Seconds until the result is on the iPhone.
        var total: TimeInterval
        var method: Method
        /// For a Mac, the seconds of each step, which weigh its progress.
        var upload: TimeInterval = 0
        var separation: TimeInterval = 0
        var work: TimeInterval = 0
        var download: TimeInterval = 0
    }

    struct Plan: Equatable, Sendable {
        var device: StemsPlanner.Device
        var estimates: [Estimate]

        func estimate(_ device: StemsPlanner.Device) -> Estimate? { estimates.first { $0.device == device } }
    }

    /// The notes of a whole song, or the times of its lines, as JSON.
    static let resultBytes = 64000.0
    /// The request, the job on the Mac, and loading the notes or lyrics model.
    static let workOverhead: TimeInterval = 1.5

    /// The first guesses, until a device has done the work: seconds of audio heard in each second.
    static let defaultMacNotesSpeed = 4.5
    static let defaultMacLyricsSpeed = 30.0
    /// Whisper hears the phrases one after another, so it writes lyrics much slower than the lyrics model times them.
    static let defaultMacWriteSpeed = 2.0
    static let defaultPhoneNotesSpeed = 3.0
    static let defaultPhoneFitSpeed = 8.0
    static let defaultPhoneHeardSpeed = 4.0

    static func plan(_ job: Job, phone: Phone, macs: [Mac]) -> Plan {
        let local = phoneEstimate(job, phone: phone)
        let remote = macs.compactMap { macEstimate(job, mac: $0) }.sorted { $0.total < $1.total }
        let estimates = [local] + remote
        guard let best = remote.first, case let .mac(id) = best.device, best.total.isFinite else {
            return Plan(device: .iPhone, estimates: estimates)
        }
        // A Mac times lyrics on the vocals, or writes them with Whisper, which beats what the iPhone can do.
        if job.kind != .notes, local.total.isFinite, local.method < best.method {
            return Plan(device: .mac(id), estimates: estimates)
        }
        // Otherwise a Mac has to win clearly: its estimate leans on the network, which changes more than the iPhone does.
        let margin = max(1, local.total * 0.15)
        if !local.total.isFinite || best.total + margin < local.total {
            return Plan(device: .mac(id), estimates: estimates)
        }
        return Plan(device: .iPhone, estimates: estimates)
    }

    static func phoneEstimate(_ job: Job, phone: Phone) -> Estimate {
        let method = job.kind == .notes ? .fitVocals : phone.method
        guard phone.speed > 0, job.phoneHasFile else { return Estimate(device: .iPhone, total: .infinity, method: method) }
        let heard = job.kind == .notes ? job.heard : job.duration
        let wait = method == .fitVocals ? phone.stemsWait : 0
        let work = heard / phone.speed
        return Estimate(device: .iPhone, total: wait + work, method: method, separation: wait, work: work)
    }

    static func macEstimate(_ job: Job, mac: Mac) -> Estimate? {
        guard mac.speed > 0, mac.download > 0, !mac.working, !mac.busy || mac.hasStems else { return nil }
        guard mac.hasStems || mac.stemsSpeed > 0 else { return nil }
        // Without a file on the iPhone, nothing can be sent to a Mac that doesn't have the song.
        guard job.phoneHasFile || mac.hasSong || mac.hasStems else { return nil }
        let upload = mac.hasSong || mac.hasStems ? 0 : mac.latency + Double(max(0, job.bytes)) / max(1, mac.upload)
        if upload > 0, mac.upload <= 0 { return nil }
        let separation = mac.hasStems ? 0 : mac.startup + job.duration / mac.stemsSpeed
        let heard = job.kind == .notes ? job.heard : job.duration
        let work = workOverhead + heard / mac.speed + StemsPlanner.poll / 2
        let download = mac.latency + resultBytes / mac.download
        let total = mac.latency + upload + separation + work + download
        return Estimate(device: .mac(mac.id), total: total, method: job.kind == .write ? .whisper : .fitVocals, upload: upload,
                        separation: separation, work: work, download: download)
    }
}

/// How fast the iPhone transcribes notes and times lyrics, learned from its last runs and kept between launches:
/// seconds of audio heard in each second of work.
struct PhoneWorkSpeed: Codable, Equatable, Sendable {
    var notes: [Double] = []
    var fit: [Double] = []
    var heard: [Double] = []

    enum Kind: Sendable {
        case notes, fit, heard
    }

    static let key = "phoneWorkSpeed"

    static func load(_ defaults: UserDefaults = .standard) -> PhoneWorkSpeed {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(PhoneWorkSpeed.self, from: $0) } ?? PhoneWorkSpeed()
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    private static let lock = NSLock()

    /// Keeps a run, from any thread. A short loop is mostly the time that the model takes to start, so it isn't kept.
    static func record(_ kind: Kind, audio: TimeInterval, seconds: TimeInterval) {
        lock.withLock {
            var speeds = load()
            speeds.add(kind, audio: audio, seconds: seconds)
            speeds.save()
        }
    }

    mutating func add(_ kind: Kind, audio: TimeInterval, seconds: TimeInterval) {
        guard audio >= 5, seconds > 0.05 else { return }
        let speed = audio / seconds
        guard speed.isFinite, speed > 0.01, speed < 10000 else { return }
        switch kind {
        case .notes: notes = Array((notes + [speed]).suffix(8))
        case .fit: fit = Array((fit + [speed]).suffix(8))
        case .heard: heard = Array((heard + [speed]).suffix(8))
        }
    }

    var notesSpeed: Double { PhoneStemsSpeed.median(notes) ?? WorkPlanner.defaultPhoneNotesSpeed }
    var fitSpeed: Double { PhoneStemsSpeed.median(fit) ?? WorkPlanner.defaultPhoneFitSpeed }
    var heardSpeed: Double { PhoneStemsSpeed.median(heard) ?? WorkPlanner.defaultPhoneHeardSpeed }
}
