import Foundation

/// Chooses where the instruments of a song are separated: on the iPhone, or on a paired Mac.
///
/// The iPhone separates from the moment heard, so its first stems play after one window when it separates faster than
/// the song plays. Slower than the song, it has to separate far enough ahead that the stems last to the end of the song
/// before the song starts again with them (`LiveEngine.stemsRestart`). A Mac separates the whole song, usually several times faster
/// than the iPhone, but it has to receive the song first when it doesn't have it, and the iPhone then downloads about
/// 1.2 MB of stems for each second of the song. The planner estimates for each device how many seconds of this play
/// are heard without the stems that were asked for, and picks the device with the fewest.
enum StemsPlanner {
    /// The song and the moment heard.
    struct Job: Equatable, Sendable {
        var duration: TimeInterval
        var position: TimeInterval
        /// How fast the song plays.
        var speed: Double
        /// The size of the song's file, which goes to a Mac that doesn't have the song.
        var bytes: Int64
    }

    struct Phone: Equatable, Sendable {
        /// Seconds of song separated in each second of work, as the iPhone can separate now: on its GPU, or on its CPU
        /// in the background. Zero when it can't separate until the app is in front again.
        var speed: Double
        /// From the ask to the first stems at the moment heard: decoding the song, loading the models, one window.
        var firstStems: TimeInterval
        /// The song's stems are on the iPhone already.
        var hasStems: Bool
    }

    struct Mac: Equatable, Sendable {
        var id: String
        /// Seconds of song separated in each second of work.
        var speed: Double
        /// The Mac separates another song now.
        var busy: Bool
        /// The Mac has the song's stems in its cache.
        var hasStems: Bool
        /// The Mac has the song, in its folders or from an earlier upload.
        var hasSong: Bool
        /// Bytes per second from the Mac, and to it.
        var download: Double
        var upload: Double
        /// Seconds before an answer starts to arrive.
        var latency: TimeInterval
        /// Seconds before the separation starts: the request and the job, and loading the models when the Mac hasn't
        /// loaded them.
        var startup: TimeInterval = StemsPlanner.macOverhead
        /// The part of the stems file's size that arrives: less than 1 from a Mac that packs the stems it sends.
        var packed: Double = 1
    }

    enum Device: Equatable, Sendable, CustomStringConvertible {
        case iPhone
        case mac(String)

        var description: String {
            switch self {
            case .iPhone: "iPhone"
            case let .mac(id): "Mac \(id)"
            }
        }
    }

    struct Estimate: Equatable, Sendable {
        var device: Device
        /// Seconds until stems play at the moment heard.
        var firstStems: TimeInterval
        /// Seconds of this play heard without the stems that were asked for.
        var missing: TimeInterval
        /// For a Mac, the seconds of each step, which weigh its progress.
        var upload: TimeInterval = 0
        var separation: TimeInterval = 0
        var download: TimeInterval = 0
    }

    struct Plan: Equatable, Sendable {
        var device: Device
        /// A Mac that separates the whole song while the iPhone separates from the moment heard, since the iPhone can't
        /// keep up with the song. Its stems take over when they arrive.
        var backup: String?
        var estimates: [Estimate]

        func estimate(_ device: Device) -> Estimate? { estimates.first { $0.device == device } }
    }

    /// The stems file holds two channels of 16-bit samples for each stem at 44.1 kHz.
    static let stemsBytesPerSecond = Double(Stem.allCases.count * 2 * 2) * 44100
    /// The part of the stems file's size that packed stems take, before the iPhone has received any: seven stems at
    /// `StemsPack.bitrate` each, against 16-bit samples. Silent stems take less than their bitrate.
    static let defaultPackedPart = 0.08
    /// The request, the job on the Mac and its first answer, beyond the separation itself.
    static let macOverhead: TimeInterval = 1.5
    /// Loading the models on a Mac that hasn't loaded them, before it learned how long that takes: Core ML prepares
    /// them for the GPU, and compiles them again when macOS removed its cache.
    static let defaultMacColdStartup: TimeInterval = 15
    /// The iPhone asks how the job goes once a second, so a finished job is seen half a second late on average.
    static let poll: TimeInterval = 1
    /// The longest that a plan waits for a Mac that answered a while ago to answer again. A Mac on the same network
    /// answers in a tenth of a second and one over Tailscale in about one, while a Mac that went away only fails once
    /// the probe's timeout of up to 8 seconds runs out, which the iPhone doesn't wait for.
    static let freshenWait: TimeInterval = 2

    /// The first guesses, until a device has separated whole songs. A Mac with Apple silicon separates about three
    /// seconds of song in a second with both models; an iPhone keeps up with the song on its GPU, and falls far
    /// behind on its CPU.
    static let defaultMacSpeed = 3.0
    static let defaultPhoneSpeed = 1.5
    static let defaultPhoneCPUSpeed = 0.3
    static let defaultFirstStems: TimeInterval = 6

    static func plan(_ job: Job, phone: Phone, macs: [Mac]) -> Plan {
        let playing = max(0, job.duration - job.position) / max(0.1, job.speed)
        let local = phoneEstimate(job, phone: phone, playing: playing)
        let remote = macs.compactMap { macEstimate(job, mac: $0, playing: playing) }.sorted { $0.firstStems < $1.firstStems }
        let estimates = [local] + remote
        guard !phone.hasStems, let best = remote.first, case let .mac(id) = best.device else {
            return Plan(device: .iPhone, estimates: estimates)
        }
        // A Mac has to win clearly: its estimate leans on the network, which changes more than the iPhone does.
        let margin = max(1, local.firstStems * 0.15)
        if phone.speed <= 0 || best.firstStems + margin < local.firstStems {
            return Plan(device: .mac(id), estimates: estimates)
        }
        // The iPhone falls behind the song: the Mac's stems fill what it can't, when they arrive while the song plays.
        if phone.speed < job.speed, best.firstStems < playing {
            return Plan(device: .iPhone, backup: id, estimates: estimates)
        }
        return Plan(device: .iPhone, estimates: estimates)
    }

    static func phoneEstimate(_ job: Job, phone: Phone, playing: TimeInterval) -> Estimate {
        if phone.hasStems { return Estimate(device: .iPhone, firstStems: 0, missing: 0) }
        guard phone.speed > 0 else { return Estimate(device: .iPhone, firstStems: .infinity, missing: playing) }
        let ratio = phone.speed / max(0.1, job.speed)
        guard ratio < 1 else { return Estimate(device: .iPhone, firstStems: phone.firstStems, missing: min(playing, phone.firstStems)) }
        // Slower than the song, the stems play once the part separated after the moment heard lasts to the end of the
        // song: the part that the song would catch up with, and 3 seconds more, as `LiveEngine.leadNeeded` asks.
        let remaining = max(0, job.duration - job.position)
        let ahead = min(remaining, remaining * (1 - ratio) + 3)
        let first = phone.firstStems + ahead / phone.speed
        return Estimate(device: .iPhone, firstStems: first, missing: min(playing, first))
    }

    static func macEstimate(_ job: Job, mac: Mac, playing: TimeInterval) -> Estimate? {
        guard !mac.busy || mac.hasStems, mac.speed > 0, mac.download > 0 else { return nil }
        let upload = mac.hasSong || mac.hasStems ? 0 : mac.latency + Double(max(0, job.bytes)) / max(1, mac.upload)
        if upload > 0, mac.upload <= 0 { return nil }
        let separation = mac.hasStems ? 0 : mac.startup + job.duration / mac.speed + poll / 2
        let download = mac.latency + job.duration * stemsBytesPerSecond * mac.packed / mac.download
        let total = mac.latency + upload + separation + download
        return Estimate(device: .mac(mac.id), firstStems: total, missing: min(playing, total), upload: upload, separation: separation,
                        download: download)
    }
}

/// How fast the iPhone separates, learned from its last separations and kept between launches: on the GPU while the
/// app is in front, on the CPU in the background, and the delay before the first stems play.
struct PhoneStemsSpeed: Codable, Equatable, Sendable {
    var gpu: [Double] = []
    var cpu: [Double] = []
    var firstStems: [Double] = []

    static let key = "phoneStemsSpeed"

    static func load(_ defaults: UserDefaults = .standard) -> PhoneStemsSpeed {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(PhoneStemsSpeed.self, from: $0) } ?? PhoneStemsSpeed()
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    private static let lock = NSLock()

    /// Keeps a run of the iPhone's separation, from the thread that separated it.
    static func record(speed: Double, onCPU: Bool, firstStems: TimeInterval?) {
        lock.withLock {
            var speeds = load()
            speeds.add(speed: speed, onCPU: onCPU, firstStems: firstStems)
            speeds.save()
        }
    }

    /// Keeps a run of the iPhone's separation: seconds of song in each second, and the seconds before its first stems.
    mutating func add(speed: Double, onCPU: Bool, firstStems: TimeInterval?) {
        if speed > 0.01, speed < 1000 {
            if onCPU { cpu = Array((cpu + [speed]).suffix(8)) } else { gpu = Array((gpu + [speed]).suffix(8)) }
        }
        if let firstStems, !onCPU, firstStems > 0, firstStems < 300 { self.firstStems = Array((self.firstStems + [firstStems]).suffix(8)) }
    }

    var gpuSpeed: Double { Self.median(gpu) ?? StemsPlanner.defaultPhoneSpeed }
    var cpuSpeed: Double { Self.median(cpu) ?? StemsPlanner.defaultPhoneCPUSpeed }
    var firstStemsDelay: TimeInterval { Self.median(firstStems, upper: true) ?? StemsPlanner.defaultFirstStems }

    /// The iPhone as the planner sees it now. On the CPU, the first window takes as much longer as the CPU is slower.
    func phone(inBackground: Bool, cpuFits: Bool, hasStems: Bool) -> StemsPlanner.Phone {
        guard inBackground else { return StemsPlanner.Phone(speed: gpuSpeed, firstStems: firstStemsDelay, hasStems: hasStems) }
        guard cpuFits else { return StemsPlanner.Phone(speed: 0, firstStems: .infinity, hasStems: hasStems) }
        let window = 4.5
        let first = firstStemsDelay - window / gpuSpeed + window / cpuSpeed
        return StemsPlanner.Phone(speed: cpuSpeed, firstStems: first, hasStems: hasStems)
    }

    /// The middle value, and of an even count the lower one for a speed and the higher one for a delay, so that a song
    /// with long silences, which separates much faster, doesn't make the iPhone look faster than it is.
    static func median(_ values: [Double], upper: Bool = false) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.sorted()[upper ? values.count / 2 : (values.count - 1) / 2]
    }
}
