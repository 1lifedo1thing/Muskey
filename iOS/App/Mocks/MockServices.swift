import Foundation
import os

/// Stand-ins for the engine, the Mac and lyrics, for UI tests (`--mock`) and previews. The engine keeps a clock and
/// every setting without making sound, so the UI and CarPlay behave as with a real song.
@MainActor
enum MockServices {
    static func model(scenario: String?) -> AppModel {
        let defaults = UserDefaults(suiteName: "mock")!
        defaults.removePersistentDomain(forName: "mock")
        // Every mock launch and every test starts with no remembered key shifts, so one test can't leave a song shifted for the next.
        let memoryFile = FileManager.default.temporaryDirectory.appendingPathComponent("mock-memory.json")
        try? FileManager.default.removeItem(at: memoryFile)
        let model = AppModel(engine: engine(), mac: MockMac(), lyrics: MockLyrics(), analyzer: nil,
                             models: MockModels(), recorder: MockRecorder(), studio: MockRecordingStudio(), notes: MockNotes(),
                             settings: AppSettings(defaults: defaults),
                             memory: SongMemoryStore(url: memoryFile), links: MockPhoneLinks.make())
        // Every mock launch starts without the keys that Analyze found in another one.
        SongAnalysisStore.shared.reset()
        model.keys.readFile = { song, _ in await foundKey(song) }
        model.library.recentIDs = []
        model.library.albumPlays = [:]
        model.library.trackHints = [:]
        model.library.queueIDs = []
        model.library.localSongs = songs.filter(\.isLocal)
        model.library.macSongs = songs.filter { !$0.isLocal }
        switch scenario {
        case "empty":
            model.library.localSongs = []
            model.library.macSongs = []
            (model.mac as? MockMac)?.songList = []
        case "library":
            library(model)
        case "playing", nil:
            // `--albums=N` adds N more Mac albums here too, for the iPad's rail of albums beside Now Playing.
            model.library.macSongs += manyAlbums()
            (model.mac as? MockMac)?.songList = model.library.macSongs
            Task { await model.player.play(songs[0], context: .album(id: songs[0].albumID)) }
        case "songs":
            Task { await model.player.play(songs[0], context: .album(id: songs[0].albumID)) }
            model.face = .songs
        case "lyrics":
            Task { await model.player.play(songs[0], context: .album(id: songs[0].albumID)) }
            model.discFace = .lyrics
        case "dock":
            Task { await model.player.play(songs[0], context: .album(id: songs[0].albumID)) }
            model.dockOpen = true
        default: break
        }
        if ProcessInfo.processInfo.arguments.contains("--synced-folder") { syncedFolder(model) }
        if ProcessInfo.processInfo.arguments.contains("--shelves") { shelves(model) }
        // `--album-order=smart|random` opens the songs face with the albums in that order, as a column of sleeves.
        if let order = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--album-order=") })
            .flatMap({ AlbumOrder(rawValue: String($0.dropFirst(14))) }) {
            model.settings.songsAlbums = order
        }
        // `--transcribe-seen=3` counts the wide Transcribe button as seen that many times, which makes it a pill.
        if let seen = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--transcribe-seen=") })
            .flatMap({ Int($0.dropFirst(18)) }) {
            model.settings.transcribeSeen = seen
        }
        // `--album-view=grid|cabinet|automatic` sets the Album view setting.
        if let view = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--album-view=") })
            .flatMap({ AlbumView(rawValue: String($0.dropFirst(13))) }) {
            model.settings.albumView = view
        }
        // `--mac-songs=stream` sets Mac songs to Stream.
        if let mode = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--mac-songs=") })
            .flatMap({ MacSongs(rawValue: String($0.dropFirst(12))) }) {
            model.settings.macSongs = mode
        }
        // Setup shows on a mock launch only with `--setup`, so other tests start on the songs face as before.
        model.settings.setupShown = !ProcessInfo.processInfo.arguments.contains("--setup")
        // No test starts with the album that another one added, unless it asks for one with `--album-kept`.
        let kept = MockLinks.keptAdd()
        AlbumAddStore.save(kept)
        if kept?.place.onIPhone == true { model.library.localSongs += (0 ..< 3).map(MockLinks.song) }
        return model
    }

    /// `--synced-folder` stands for a Mac whose Synced folder is one of its folders too, numbered Music 2 since another
    /// one is named Music. It lists a copy of every iPhone song at the same path, as after a sync.
    static func syncedFolder(_ model: AppModel) {
        guard let mac = model.mac as? MockMac else { return }
        mac.synced = "Music 2"
        model.settings.syncedFolder = "Music"
        let copies = model.library.localSongs.map { song -> Song in
            var copy = song
            let path = "Music 2/" + (song.source.path ?? "")
            copy.id = "mac:mock:" + path
            copy.source = .mac(macID: "mock", songID: path)
            return copy
        }
        model.library.macSongs += copies
        mac.songList = model.library.macSongs
    }

    /// `--live-engine` plays the mock songs' files with the real engine, muted, to check what follows the sound (the
    /// waveform's motion) in a simulator: a song copied into the app's Documents folder under a mock song's path, such
    /// as "Ada Vale/Low Tide/1 Paper Lanterns.m4a", plays in its place.
    private static func engine() -> AudioEngine {
        guard ProcessInfo.processInfo.arguments.contains("--live-engine") else { return MockEngine() }
        let engine = LiveEngine()
        engine.setOutputVolume(0)
        return engine
    }

    /// `--keys-missing` takes the keys off the mock songs, which Analyze then finds: the keys that the songs have
    /// without the flag, one at a time, as Essentia on the iPhone and a listen on the Mac would.
    static let keysMissing = ProcessInfo.processInfo.arguments.contains("--keys-missing")

    /// The key that Analyze finds for a mock song, a little later.
    static func foundKey(_ song: Song) async -> (key: String?, bpm: Double?) {
        try? await Task.sleep(for: .milliseconds(800))
        let found = allSongs.first { $0.id == song.id }
        return (found?.key, found?.bpm)
    }

    static let songs: [Song] = keysMissing ? allSongs.map { song in
        var song = song
        song.key = nil
        song.bpm = nil
        return song
    } : allSongs

    static let allSongs: [Song] = {
        func song(_ n: Int, _ title: String, _ artist: String, _ album: String, _ key: String, _ bpm: Double, local: Bool = true) -> Song {
            Song(id: (local ? "local:" : "mac:mock:") + "\(artist)/\(album)/\(n) \(title).m4a",
                 source: local ? .local(path: "\(artist)/\(album)/\(n) \(title).m4a") : .mac(macID: "mock", songID: "Music/\(artist)/\(album)/\(n) \(title).m4a"),
                 title: title, artist: artist, album: album, trackNumber: n, discNumber: 1, duration: 180 + Double(n * 17 % 60), size: 6_400_000,
                 key: key, bpm: bpm)
        }
        // `--long-titles` gives the first song a title and an artist too long for one line, which scroll.
        let long = ProcessInfo.processInfo.arguments.contains("--long-titles")
        return [
            long
                ? song(1, "Paper Lanterns on the Water (Live at the Harbour Hall, Remastered)", "Ada Vale and the Night Ferry Orchestra", "Low Tide", "E", 96)
                : song(1, "Paper Lanterns", "Ada Vale", "Low Tide", "E", 96),
            song(2, "Salt and Cedar", "Ada Vale", "Low Tide", "C#m", 104),
            song(3, "Northbound", "Ada Vale", "Low Tide", "A", 120),
            song(4, "Glass Orchard", "Ada Vale", "Low Tide", "F#m", 88),
            song(1, "Copper Sky", "The Wending", "Field Notes", "G", 110, local: false),
            song(2, "Small Hours", "The Wending", "Field Notes", "Em", 72, local: false),
            song(3, "Wireless", "The Wending", "Field Notes", "D", 128, local: false),
            song(1, "Harbour Lights", "Mira Os", "Quiet Engines", "Bb", 92),
            song(2, "Night Ferry", "Mira Os", "Quiet Engines", "Gm", 84),
        ]
    }()

    static let lyrics: [LyricLine] = [
        "Paper lanterns on the water", "Drifting where the river bends", "Every light a little promise",
        "Every promise someone sends", "Hold the line until the morning", "Hold the line until it ends",
        "Paper lanterns on the water", "Burning down to start again",
    ].enumerated().map { LyricLine(time: 8 + Double($0.offset) * 4.5, text: $0.element) }

    /// The lyrics that the mock finds: `--long-lyrics` sings them three times over, for a song whose current line can
    /// be far below the first one.
    static let foundLyrics: [LyricLine] = {
        guard ProcessInfo.processInfo.arguments.contains("--long-lyrics") else { return lyrics }
        return (0 ..< lyrics.count * 3).map { LyricLine(time: 8 + Double($0) * 4.5, text: lyrics[$0 % lyrics.count].text) }
    }()
}

@MainActor
final class MockEngine: AudioEngine {
    private var start: Date?
    private var offset: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private var volumes: [Stem: Float] = [:]
    private(set) var stemsState: StemsState = .none
    private var loop: ClosedRange<TimeInterval>?
    private var endTimer: Timer?
    var speed: Double = 1
    var semitones: Double = 0
    var onEnd: (() -> Void)?
    var onChange: (() -> Void)?

    func load(_ url: URL) async throws -> TimeInterval {
        pause()
        offset = 0
        songFile = url
        let song = MockServices.songs.first { url.path.hasSuffix(($0.source.path ?? "")) }
        duration = song?.duration ?? 200
        bpm = song?.bpm ?? 100
        stemsState = .none
        return duration
    }

    func loadStream(_ url: URL, headers: [String: String]) async throws { _ = try await load(url) }
    func switchToFile(_ url: URL, at time: TimeInterval) async throws {}

    var isPlaying: Bool { start != nil }
    var currentTime: TimeInterval {
        guard let start else { return offset }
        var t = offset + Date().timeIntervalSince(start) * speed
        if let loop, t > loop.upperBound { t = loop.lowerBound + (t - loop.lowerBound).truncatingRemainder(dividingBy: max(0.1, loop.upperBound - loop.lowerBound)) }
        return min(t, duration)
    }

    func play() {
        guard start == nil else { return }
        start = Date()
        endTimer?.invalidate()
        endTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying, self.loop == nil, self.currentTime >= self.duration - 0.05 else { return }
                self.pause()
                self.offset = self.duration
                self.onEnd?()
            }
        }
        onChange?()
    }

    func pause() {
        offset = currentTime
        start = nil
        onChange?()
    }

    func seek(to time: TimeInterval) {
        offset = max(0, min(time, duration))
        if start != nil { start = Date() }
        stemsArrivedAt = nil
        onChange?()
    }

    /// Stems that arrived after the song played on, at this moment of the song (set by tests). A seek ends the wait,
    /// as in the engine.
    var stemsArrivedAt: TimeInterval?
    /// The latest moment that the stems keep up from (set by tests); the moment asked for when nil.
    var stemsKeepUpFrom: TimeInterval?
    func stemsRestart(from asked: TimeInterval) -> TimeInterval? { stemsKeepUpFrom.map { $0 >= asked ? $0 : nil } ?? asked }
    var stemsWaitProgress: Double?

    func setSemitones(_ semitones: Double) { self.semitones = semitones; onChange?() }
    func setSpeed(_ speed: Double) { offset = currentTime; if start != nil { start = Date() }; self.speed = speed; onChange?() }
    func setStemVolumes(_ volumes: [Stem: Float]) { self.volumes = volumes; onChange?() }

    /// Makes the next separation fail halfway, for the red Vocals button and its retry.
    var failNextSeparation = false

    func separateStems() {
        switch stemsState {
        case .none, .failed: break
        case .separating, .ready: return
        }
        stemsState = .separating(progress: 0)
        let fails = failNextSeparation
        failNextSeparation = false
        Task {
            // `--slow-separation` stretches it to 15 seconds, for shots of the Vocals ring halfway.
            let step = ProcessInfo.processInfo.arguments.contains("--slow-separation") ? 1500 : 150
            for i in 1 ... 10 {
                try? await Task.sleep(for: .milliseconds(step))
                if fails, i == 5 {
                    stemsState = .failed("The separation stopped")
                    onChange?()
                    return
                }
                stemsState = i == 10 ? .ready : .separating(progress: Double(i) / 10)
                onChange?()
            }
        }
    }

    func stemLevel(_ stem: Stem) -> Float {
        guard isPlaying else { return 0 }
        let t = currentTime * (2 + Double(stem.rawValue) * 0.7)
        return Float(0.35 + 0.3 * sin(t) * sin(t * 0.37)) * (volumes[stem] ?? 1)
    }

    /// The mock plays no sound, so it stands in for one: a hit on every beat at the song's tempo, which fades as the
    /// real meter's pulse does, as loud as its made-up waveform there.
    var outputMeter: OutputMeter {
        guard isPlaying, duration > 0 else { return .silent }
        let t = currentTime
        let beat = 60 / max(40, bpm)
        let level = Self.level(at: t / duration)
        return OutputMeter(level: 0.55 + 0.35 * level, pulse: level * Float(exp(-t.truncatingRemainder(dividingBy: beat) / 0.12)))
    }

    /// The tempo of the song loaded, from the mock songs.
    private var bpm: Double = 100

    func setLoop(_ range: ClosedRange<TimeInterval>?) { loop = range; onChange?() }

    func waveform(bins: Int) async -> [Float] {
        let squares = (0 ..< bins).map { i in Self.meanSquare(of: Stem.allCases, at: (Double(i) + 0.5) / Double(bins)) }
        return WaveLevels.song(squares, rate: Double(bins) / max(1, duration)).levels
    }

    func waveform(of instruments: [Stem], bins: Int) async -> [Float] {
        let rate = Double(bins) / max(1, duration)
        let song = WaveLevels.song((0 ..< bins).map { Self.meanSquare(of: Stem.allCases, at: (Double($0) + 0.5) / Double(bins)) }, rate: rate)
        let squares = (0 ..< bins).map { i in Self.meanSquare(of: instruments, at: (Double(i) + 0.5) / Double(bins)) }
        return WaveLevels.lane(squares, rate: rate, song: song.scale)
    }

    /// How loud the made-up song is at a share of it, from 0 to 1, for the stand-in meter.
    private static func level(at x: Double) -> Float {
        Float(min(1, meanSquare(of: Stem.allCases, at: x).squareRoot() / 0.3))
    }

    /// The made-up song, so that the waveform shows parts as a real one does: a quiet intro, two verses and choruses, a
    /// breakdown without drums and bass, a last chorus and an outro. Each instrument plays at an RMS for each part, the
    /// drums on the beat and the vocals in phrases, and instruments played together add up as the powers of sounds that
    /// don't line up do.
    private static func meanSquare(of instruments: [Stem], at x: Double) -> Float {
        // Intro, verse, chorus, breakdown, outro.
        let part = switch x {
        case ..<0.06: 0
        case ..<0.25: 1
        case ..<0.38: 2
        case ..<0.55: 1
        case ..<0.68: 2
        case ..<0.78: 3
        case ..<0.93: 2
        default: 4
        }
        let seconds = x * 197
        let fade = min(1, x / 0.01) * min(1, (1 - x) / 0.02)
        return Float(instruments.reduce(0.0) { sum, stem in
            let parts: [Double] = switch stem {
            case .vocals: [0, 0.1, 0.15, 0.06, 0]
            case .drums: [0, 0.09, 0.16, 0, 0]
            case .bass: [0, 0.07, 0.12, 0, 0.02]
            case .guitar: [0.04, 0.06, 0.1, 0.03, 0.04]
            case .piano: [0.03, 0.03, 0.05, 0.08, 0.05]
            case .other: [0.02, 0.03, 0.07, 0.05, 0.02]
            case .winds: [0, 0, 0.04, 0.03, 0]
            }
            let texture = switch stem {
            case .drums: 0.55 + 0.45 * pow(max(0, cos(seconds * .pi * 2 * 100 / 60)), 6)
            case .vocals: sin(seconds * 0.9) > -0.6 ? 0.8 + 0.2 * abs(sin(seconds * 5.3)) : 0.05
            default: 0.85 + 0.15 * sin(seconds * 0.37 + Double(stem.rawValue))
            }
            let rms = parts[part] * texture * fade
            return sum + rms * rms
        })
    }

    func rewindToStart() {
        seek(to: 0)
        play()
    }

    /// The fade of From the start, read back by tests.
    private(set) var outputVolume: Float = 1
    func setOutputVolume(_ volume: Float) { outputVolume = volume }

    func useStems(at url: URL) { stemsState = .ready; onChange?() }
    func stemsOnDisk() async -> Bool { stemsState == .ready }
    private(set) var songFile: URL?
    func melodyRange() async -> (low: Double, high: Double)? { stemsState == .ready ? (52, 69) : nil }
    func render(to url: URL, progress: @Sendable @escaping (Double) -> Void) async throws {
        for i in 1 ... 10 { try await Task.sleep(for: .milliseconds(50)); progress(Double(i) / 10) }
        try Data().write(to: url)
    }
}

@MainActor
final class MockMac: MacService {
    var macs: [MacInfo] = [MacInfo(id: "mock", name: "Studio Mac", addresses: ["192.168.1.20"], port: 25471, key: "mock", https: false),
                           MacInfo(id: "mock-laptop", name: "Laptop", addresses: ["192.168.1.31"], port: 25471, key: "mock2", https: false)]
    var current: MacInfo?
    var onChange: (() -> Void)?
    /// The Laptop doesn't answer, so the songs face and Settings show both states.
    var statuses: [String: MacStatus] = ["mock-laptop": .unreachable]
    /// Songs of the Studio Mac's folders, when a scenario sets them.
    var songList: [Song]?
    var nowPlayingSong: Song?
    var cached: Set<String> = []

    /// Whether the Studio Mac answers. The app learns it from `statuses`, as from the Mac link's probes: a check, a
    /// request that fails, or `answer(_:)` in a test.
    var reachable = true

    /// `--no-mac` stands for an iPhone that no Mac was paired with. `--mac-offline` for a Studio Mac that doesn't answer
    /// from launch and that the app remembers as away, `--mac-offline-after=N` for one that stops answering N seconds
    /// after launch, which the app learns from its next request, and `--mac-online-after=N` for one that answers again
    /// N seconds after launch, which the app learns from its next check.
    init() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--no-mac") { macs = [] }
        current = macs.first
        func seconds(_ flag: String) -> Double? { args.first { $0.hasPrefix(flag) }.flatMap { Double($0.dropFirst(flag.count)) } }
        if args.contains("--mac-offline") {
            reachable = false
            statuses["mock"] = .unreachable
        }
        if let after = seconds("--mac-offline-after=") {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(after))
                self?.reachable = false
                // A song that streams asks the Mac what it plays every second, as the Mac link does, and so learns
                // that the Mac went away once that request's timeout runs out.
                guard AppModel.shared?.player.streaming == true else { return }
                try? await Task.sleep(for: .seconds(3))
                self?.setStatus(.unreachable)
                AppModel.shared?.macStreamLost()
            }
        }
        if let after = seconds("--mac-online-after=") {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(after))
                self?.reachable = true
            }
        }
    }

    func status(of mac: MacInfo) -> MacStatus { statuses[mac.id] ?? .connected }

    /// The Studio Mac answers or stops answering, and the app learns it at once, as from a probe of the Mac link.
    func answer(_ answers: Bool) {
        reachable = answers
        setStatus(answers ? .connected : .unreachable)
    }

    private func setStatus(_ status: MacStatus) {
        guard statuses["mock"] != status else { return }
        statuses["mock"] = status
        onChange?()
    }

    /// A request to the Studio Mac, as the Mac link makes it: one that the app knows is away fails at once, and one
    /// that went away since its last answer fails once the request's timeout runs out, shortened here to 3 seconds.
    private func request() async throws {
        if statuses["mock"] == .unreachable { throw MacLink.Failure.unreachable("Studio Mac") }
        guard !reachable else { return }
        try await Task.sleep(for: .seconds(3))
        setStatus(.unreachable)
        throw MacLink.Failure.unreachable("Studio Mac")
    }

    /// Takes about as long as a probe, long enough for a UI test to see what shows while it runs.
    func check(_ mac: MacInfo) async -> MacStatus {
        try? await Task.sleep(for: .milliseconds(1500))
        if mac.id == "mock" { setStatus(reachable ? .connected : .unreachable) }
        return status(of: mac)
    }
    func pair(with url: URL) async throws -> MacInfo {
        try await Task.sleep(for: .milliseconds(300))
        if MockServices.failing.contains("pair") { throw URLError(.cannotConnectToHost) }
        if MockServices.failing.contains("code") { throw MacPairing.Failure.notAPairingLink }
        // With `--no-mac`, the link pairs the Studio Mac, as a first pairing does.
        if !macs.contains(where: { $0.id == "mock" }) {
            macs.insert(MacInfo(id: "mock", name: "Studio Mac", addresses: ["192.168.1.20"], port: 25471, key: "mock", https: false), at: 0)
            onChange?()
        }
        return macs[0]
    }
    func forget(_ mac: MacInfo) { macs.removeAll { $0.id == mac.id } }
    func songs() async throws -> [Song] {
        guard current?.id == "mock" else { throw URLError(.cannotConnectToHost) }
        // The songs of the last answer, as the Mac link gives them while the Mac doesn't answer.
        return songList ?? MockServices.songs.filter { !$0.isLocal }
    }
    func copy(_ song: Song, progress: @Sendable @escaping (Double) -> Void) async throws -> URL {
        try await request()
        try failPlay(song)
        for i in 1 ... 5 { try await Task.sleep(for: .milliseconds(60)); progress(Double(i) / 5) }
        return URL(fileURLWithPath: "/mock/" + (song.source.path ?? song.id))
    }

    func stream(_ song: Song) async throws -> (url: URL, headers: [String: String]) {
        try await request()
        try failPlay(song)
        return (URL(fileURLWithPath: "/mock/stream"), [:])
    }

    /// `--fail=play` stands for a Mac that doesn't start the song, and `--fail=gone` for one that no longer lists it.
    private func failPlay(_ song: Song) throws {
        try failGone(song)
        if MockServices.failing.contains("play") { throw MacLink.Failure.mac("The Mac didn't start the song") }
    }

    private func failGone(_ song: Song) throws {
        guard MockServices.failing.contains("gone") else { return }
        songList = (songList ?? MockServices.songs.filter { !$0.isLocal }).filter { $0.id != song.id }
        throw MacLink.Failure.gone
    }
    func estimatedSeconds(forBytes bytes: Int64) -> Double { Double(bytes) / 5_000_000 }
    /// `--fail=details` stands for a link that the Mac finds nothing at, and `--fail=yt-dlp` for a Mac without yt-dlp.
    func linkDetails(_ link: URL) async throws -> MacWire.LinkDetails {
        try await Task.sleep(for: .milliseconds(MockLinks.holdsReading ? 600_000 : 700))
        if MockServices.failing.contains("details") { throw MacLink.Failure.mac("the link has no song") }
        if MockServices.failing.contains("yt-dlp") { throw MacLink.Failure.needsDownloader }
        return MockLinks.details(for: link)
    }

    /// The names of the downloads, for UI tests to read in the probe.
    private(set) var downloadedNames: [MacWire.LinkNames?] = []

    func download(link: URL, names: MacWire.LinkNames?, progress: @Sendable @escaping (Double) -> Void) async throws -> URL {
        downloadedNames.append(names)
        // Slow enough for a UI test to see the progress.
        for i in 1 ... 8 { try await Task.sleep(for: .milliseconds(400)); progress(Double(i) / 8) }
        if MockServices.failing.contains("download") { throw URLError(.cannotConnectToHost) }
        // `--fail=later-downloads` fails every download after the first, as a playlist whose later songs can't be found.
        if MockServices.failing.contains("later-downloads"), downloadedNames.count > 1 { throw URLError(.cannotConnectToHost) }
        return URL(fileURLWithPath: "/mock/\(names?.title ?? MockLinks.title(for: link) ?? "link").m4a")
    }
    func sync() async throws {}

    /// `--sync-stopped` stands for a sync that stopped before removing 120 files on the iPhone and 3 on the Mac.
    var syncStop: SyncStop? = ProcessInfo.processInfo.arguments.contains("--sync-stopped")
        ? SyncStop(onIPhone: (1 ... 120).map { "Album/\($0).m4a" }, onMac: ["One.m4a", "Two.m4a", "Three.m4a"]) : nil
    private(set) var syncAnswers: [Bool] = []

    func answerSyncStop(remove: Bool) async throws {
        syncAnswers.append(remove)
        try await Task.sleep(for: .milliseconds(600))
        syncStop = nil
        onChange?()
    }

    func dismissSyncStop() {
        syncStop = nil
        onChange?()
    }

    private(set) var albumsAdded = 0

    /// Adds the songs of the mock playlist one by one, slow enough for a UI test to see `3 of 6`. `--fail=album` fails
    /// two of them, `--fail=album-once` only on the first try, and `--album-unsynced` stands for a Mac without a synced
    /// folder, which adds the album to its Downloads folder. `--album-stops` stands for a Mac that goes away during the
    /// fourth song.
    func addAlbum(link: URL, progress: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus {
        try await request()
        albumsAdded += 1
        let failing = MockServices.failing.contains("album") || (MockServices.failing.contains("album-once") && albumsAdded == 1)
        let status = try await MockLinks.addAlbum(id: "mock\(albumsAdded)", link: link, from: nil,
                                                  synced: !ProcessInfo.processInfo.arguments.contains("--album-unsynced"), failing: failing,
                                                  onIPhone: false, throwing: MacLink.Failure.gone, progress: progress)
        try await Task.sleep(for: .milliseconds(300))
        return status
    }

    func key(of song: Song) async throws -> (key: String?, bpm: Double?) {
        try await request()
        return await MockServices.foundKey(song)
    }

    /// Goes on with an album that the mock Mac started before the app was quit, from the songs that it had done.
    func watchAlbum(_ started: AlbumStatus, progress: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus {
        try await MockLinks.addAlbum(id: started.id, link: URL(string: started.link)!, from: started, synced: true, failing: false,
                                     onIPhone: false, throwing: MacLink.Failure.gone, progress: progress)
    }

    var output: MacOutput = .iPhone
    private(set) var sent: [RemoteCommand] = []
    var kept: Set<String> = []
    func send(_ command: RemoteCommand) async { sent.append(command) }
    func nowPlaying() async -> Song? { statuses["mock"] == .unreachable ? nil : nowPlayingSong }
    func cover(for song: Song) async -> Data? { statuses["mock"] == .unreachable ? nil : MockServices.cover(for: song.album) }
    func stems(for song: Song) async -> URL? { nil }
    func keep(_ song: Song) async throws {
        try await request()
        try await Task.sleep(for: .milliseconds(400))
        if MockServices.failing.contains("keep") { throw URLError(.networkConnectionLost) }
        if MockServices.failing.contains("refused") { throw MacLink.Failure.refused }
        try failGone(song)
        kept.insert(song.id)
        onChange?()
    }
    func isKept(_ song: Song) -> Bool { kept.contains(song.id) }

    /// The Studio Mac's folder that is its Synced folder, set by `--synced-folder`.
    var synced: String?
    /// What Delete and Remove asked of the Studio Mac, for tests to read in the probe.
    private(set) var trashed: [String] = []
    private(set) var unshared: [String] = []

    func syncedRoot(of macID: String) -> String? { macID == "mock" ? synced ?? "" : nil }

    /// `--fail=trash` stands for a Mac that refuses to delete, and `--mac-offline` for one that doesn't answer.
    func trash(_ songs: [Song]) async throws -> [String] {
        try await request()
        try await Task.sleep(for: .milliseconds(500))
        if MockServices.failing.contains("trash") { throw MacLink.Failure.mac("The Mac refused to delete those songs") }
        // The Mac's songs go, and with a Synced folder the Mac's copies of the iPhone songs.
        var gone = Set(songs.compactMap { song -> String? in
            guard case let .mac(_, path) = song.source else { return nil }
            return path
        })
        if let synced { for song in songs where song.isLocal { gone.insert("\(synced)/\(song.source.path ?? "")") } }
        trashed += songs.map(\.title)
        songList = (songList ?? MockServices.songs.filter { !$0.isLocal }).filter { !gone.contains($0.source.path ?? "") }
        onChange?()
        return songs.compactMap(\.source.path)
    }

    /// `--fail=unshare` stands for a Mac that doesn't take the folder out of its list.
    func unshare(root: String) async throws {
        try await request()
        try await Task.sleep(for: .milliseconds(500))
        if MockServices.failing.contains("unshare") { throw MacLink.Failure.mac("No folder of that name") }
        unshared.append(root)
        songList = (songList ?? MockServices.songs.filter { !$0.isLocal }).filter { Library.macRoot(of: $0) != root }
        onChange?()
    }

    /// A kept song has its copy on the iPhone too.
    func cachedFile(for song: Song) -> URL? {
        cached.contains(song.id) || kept.contains(song.id) ? URL(fileURLWithPath: "/mock/cache/" + (song.source.path ?? song.id)) : nil
    }
}

@MainActor
final class MockModels: ModelStore {
    private var present: Set<ModelKind> = [.instruments, .lyricsTiming]
    /// `--downloading=winds:0.01,notes:0.6` holds downloads at those points for screenshots.
    private(set) var downloading: [ModelKind: Double] = {
        guard let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--downloading=") }) else { return [:] }
        var held: [ModelKind: Double] = [:]
        for pair in arg.dropFirst(14).split(separator: ",") {
            let parts = pair.split(separator: ":")
            if parts.count == 2, let kind = ModelKind(rawValue: String(parts[0])), let value = Double(parts[1]) { held[kind] = value }
        }
        return held
    }()
    /// `--outdated-models=lyricsTiming` shows those models as installed from an earlier file, for screenshots.
    private var old: Set<ModelKind> = {
        guard let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--outdated-models=") }) else { return [] }
        return Set(arg.dropFirst(18).split(separator: ",").compactMap { ModelKind(rawValue: String($0)) })
    }()
    var onChange: (() -> Void)?
    func url(of model: ModelKind) -> URL? { present.contains(model) ? URL(fileURLWithPath: "/mock/\(model.rawValue)") : nil }
    func outdated(_ model: ModelKind) -> Bool { present.contains(model) && old.contains(model) }
    func download(_ model: ModelKind) async throws {
        for i in 0 ... 10 {
            downloading[model] = Double(i) / 10
            onChange?()
            try await Task.sleep(for: .milliseconds(250))
            if i == 6, MockServices.failing.contains("models") {
                downloading[model] = nil
                onChange?()
                throw URLError(.networkConnectionLost)
            }
        }
        downloading[model] = nil
        present.insert(model)
        old.remove(model)
        onChange?()
    }

    func remove(_ model: ModelKind) { present.remove(model); onChange?() }
}

@MainActor
final class MockRecorder: MicRecorder {
    private var started: Date?
    var isRecording: Bool { started != nil }
    var elapsed: TimeInterval { started.map { Date().timeIntervalSince($0) } ?? 0 }
    var level: Float { isRecording ? Float(0.3 + 0.2 * sin(elapsed * 6)) : 0 }
    func start() throws {
        if MockServices.failing.contains("record") { throw CocoaError(.featureUnsupported) }
        started = Date()
    }
    func stop() async throws -> URL {
        started = nil
        return Library.folder.appendingPathComponent("Recordings/Recording.m4a")
    }
}

struct MockNotes: NotesTranscriber {
    func transcribe(_ audio: URL, stem: Stem?, range: ClosedRange<TimeInterval>?, progress: @Sendable @escaping (Double) -> Void) async throws -> [Note] {
        progress(1)
        return (0 ..< 32).map { Note(pitch: 60 + [0, 2, 4, 5, 7, 9, 11, 12][$0 % 8], start: Double($0) * 0.5, duration: 0.45, velocity: 0.8) }
    }
}

struct MockLyrics: LyricsService {
    /// `--mock-write`: no source has any song, and the lines are written by ear in 6 seconds; `--fail=write` makes
    /// that fail.
    private static let writes = ProcessInfo.processInfo.arguments.contains("--mock-write")
    private static let written = OSAllocatedUnfairLock(initialState: Set<String>())

    func lyrics(for song: Song, audio: URL?) async -> LyricsState {
        try? await Task.sleep(for: .milliseconds(200))
        if Self.writes {
            return Self.written.withLock { $0.contains(song.id) } ? await Self.heard() : .unavailable
        }
        return song.title == "Paper Lanterns" ? await Self.found(credit: "LRCLIB") : .unavailable
    }

    private static func heard() async -> LyricsState { await found(credit: "Transcribed by Apple speech") }

    private static func found(credit: String) async -> LyricsState {
        await MainActor.run { .ready(lines: MockServices.foundLyrics, credit: credit, estimated: false) }
    }

    func unwritten(for song: Song) -> Bool { Self.writes && !Self.written.withLock { $0.contains(song.id) } }

    func canWrite(_ song: Song) async -> Bool { Self.writes }

    func write(for song: Song, audio: URL, progress: @escaping @Sendable (Double) -> Void) async -> LyricsState? {
        // Long enough for a test to see the progress after a slow launch. A stopped write keeps nothing, as the
        // listener does.
        for step in 1 ... 60 {
            guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return nil }
            progress(Double(step) / 60 * 0.99)
        }
        if await MainActor.run(body: { MockServices.failing.contains("write") }) { return nil }
        Self.written.withLock { _ = $0.insert(song.id) }
        return await Self.heard()
    }
}
