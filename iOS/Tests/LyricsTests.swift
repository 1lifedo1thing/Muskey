import AVFoundation
import CoreML
@testable import Muskey
import Speech
import XCTest

/// Answers the lyrics services' requests with responses recorded in the test, and counts the requests.
final class RecordedResponses: URLProtocol {
    struct Reply {
        var status: Int
        var body: String
    }

    nonisolated(unsafe) static var replies: (URL) -> Reply? = { _ in nil }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var asked: [URL] = []

    static var requests: [URL] { lock.withLock { asked } }
    static func reset(_ replies: @escaping (URL) -> Reply?) {
        lock.withLock { asked = [] }
        self.replies = replies
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordedResponses.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.lock.withLock { Self.asked.append(url) }
        let reply = Self.replies(url) ?? Reply(status: 404, body: "")
        let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class LyricsTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appending(path: "lyrics-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: LRC and TTML

    func testParseLRC() throws {
        let lrc = """
        [ar: Ada Vale]
        [ti: Paper Lanterns]
        [00:12.50] Paper lanterns on the water
        [00:17.00][01:20.25] Drifting <00:17.40>where the <00:18.00>river bends
        [00:21.9]
        [01:02:03.00] not a time
        """
        let lyrics = try XCTUnwrap(Lyrics.parse(lrc: lrc))
        XCTAssertEqual(lyrics.timing, .synced)
        XCTAssertEqual(lyrics.lines.map(\.time), [12.5, 17, 21.9, 80.25])
        XCTAssertEqual(lyrics.lines.map(\.text), ["Paper lanterns on the water", "Drifting where the river bends", "", "Drifting where the river bends"])
        XCTAssertEqual(lyrics.line(at: 18), 1)
        XCTAssertNil(lyrics.line(at: 3))
        XCTAssertNil(Lyrics.parse(lrc: "[ar: nobody]\nno times here"))
    }

    func testEstimatePlainLyrics() throws {
        let lyrics = try XCTUnwrap(Lyrics.estimate(plain: "First line here\nSecond line\n\n\nThird line after a break\n", duration: 200))
        XCTAssertEqual(lyrics.timing, .estimated)
        XCTAssertEqual(lyrics.lines.map(\.text), ["First line here", "Second line", "", "Third line after a break"])
        XCTAssertEqual(lyrics.lines[0].time, 14, accuracy: 0.01)
        XCTAssertTrue(zip(lyrics.lines, lyrics.lines.dropFirst()).allSatisfy { $0.time < $1.time })
        XCTAssertLessThan(lyrics.lines.last!.time, 200)
    }

    func testParseTTML() throws {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body><div>
        <p begin="00:10.500" end="00:14.000"><span>Paper</span> <span>lanterns</span><span ttm:role="x-translation">Lanternas</span></p>
        <p begin="00:20.000" end="00:23.000"><span>On the water</span></p>
        </div></body></tt>
        """
        let lyrics = try XCTUnwrap(TTML.lyrics(Data(ttml.utf8), duration: 200))
        XCTAssertEqual(lyrics.timing, .synced)
        XCTAssertEqual(lyrics.lines.map(\.text), ["Paper lanterns", "", "On the water", ""])
        XCTAssertEqual(lyrics.lines.map(\.time), [10.5, 14, 20, 23])
    }

    // MARK: The source picker on recorded responses

    private let song = Song(id: "local:Ada Vale/Low Tide/1 Paper Lanterns.m4a", source: .local(path: "Ada Vale/Low Tide/1 Paper Lanterns.m4a"),
                            title: "Paper Lanterns", artist: "Ada Vale", album: "Low Tide", trackNumber: 1, discNumber: 1, duration: 200, size: 0)

    private func record(title: String = "Paper Lanterns", duration: Double = 200, plain: String? = nil, synced: String? = nil,
                        instrumental: Bool = false) -> String
    {
        func json(_ text: String?) -> String {
            guard let text else { return "null" }
            return String(data: try! JSONEncoder().encode(text), encoding: .utf8)!
        }
        return """
        {"trackName":"\(title)","artistName":"Ada Vale","albumName":"Low Tide","duration":\(duration),"instrumental":\(instrumental),
        "plainLyrics":\(json(plain)),"syncedLyrics":\(json(synced))}
        """
    }

    private let synced = "[00:12.00] Paper lanterns on the water\n[00:16.50] Drifting where the river bends\n[00:21.00] Every light a little promise"
    private let neteaseSearch = #"{"result":{"songs":[{"id":123,"name":"Paper Lanterns","ar":[{"name":"Ada Vale"}],"dt":200400}]}}"#

    /// Replies like the services: `lrclib` for LRCLIB's exact song, and `search` for its search.
    private func services(lrclib: String? = nil, search: String = "[]", redSearch: String = #"{"hits":[]}"#, red: String? = nil,
                          netease: String = #"{"result":{"songs":[]}}"#, neteaseLyric: String? = nil, amll: String? = nil,
                          status: Int = 200) -> (URL) -> RecordedResponses.Reply?
    {
        { url in
            let address = url.absoluteString
            if status != 200 { return .init(status: status, body: "") }
            if address.hasPrefix("https://lrclib.net/api/get") { return lrclib.map { .init(status: 200, body: $0) } }
            if address.hasPrefix("https://lrclib.net/api/search") { return .init(status: 200, body: search) }
            if address.hasPrefix("https://lrc.red/search.json") { return .init(status: 200, body: redSearch) }
            if address.hasPrefix("https://lrc.red/s/") { return red.map { .init(status: 200, body: $0) } }
            if address.hasPrefix("https://music.163.com/api/cloudsearch") { return .init(status: 200, body: netease) }
            if address.hasPrefix("https://music.163.com/api/song/lyric") { return neteaseLyric.map { .init(status: 200, body: $0) } }
            if address.contains("amll-ttml-db") { return amll.map { .init(status: 200, body: $0) } }
            return nil
        }
    }

    private func lookup(_ replies: @escaping (URL) -> RecordedResponses.Reply?) async -> LyricsAnswer {
        RecordedResponses.reset(replies)
        let finder = LyricsFinder(configuration: RecordedResponses.configuration())
        return await finder.lookup(title: song.title, artist: song.artist, album: song.album, duration: song.duration)
    }

    func testPicksSyncedLyricsFromLRCLIB() async throws {
        let answer = await lookup(services(lrclib: record(plain: "Paper lanterns on the water", synced: synced)))
        guard case let .found(lyrics) = answer else { return XCTFail("\(answer)") }
        XCTAssertEqual(lyrics.timing, .synced)
        XCTAssertEqual(lyrics.source?.name, "LRCLIB")
        XCTAssertEqual(lyrics.lines.first?.time, 12)
    }

    func testPrefersSyncedLyricsElsewhereOverPlainLyricsOnLRCLIB() async throws {
        let lyric = #"{"lrc":{"lyric":"[00:00.00] 作词 : Someone\n[00:00.50] Composer : Someone Else\n[00:12.00] Paper lanterns on the water\n[00:16.50] Drifting where the river bends"}}"#
        let answer = await lookup(services(lrclib: record(plain: "Paper lanterns on the water\nDrifting where the river bends"), netease: neteaseSearch,
                                           neteaseLyric: lyric))
        guard case let .found(lyrics) = answer else { return XCTFail("\(answer)") }
        XCTAssertEqual(lyrics.timing, .synced)
        XCTAssertEqual(lyrics.source?.name, "NetEase Cloud Music")
        // NetEase's credits are left out.
        XCTAssertEqual(lyrics.lines.map(\.text), ["Paper lanterns on the water", "Drifting where the river bends"])
    }

    func testPrefersAMLLOverNetEase() async throws {
        let amll = #"<tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="00:12.000" end="00:15.000">Paper lanterns on the water</p></div></body></tt>"#
        let answer = await lookup(services(netease: neteaseSearch, neteaseLyric: #"{"lrc":{"lyric":"[00:13.00] Paper lanterns on the water"}}"#, amll: amll))
        guard case let .found(lyrics) = answer else { return XCTFail("\(answer)") }
        XCTAssertEqual(lyrics.source?.name, "AMLL TTML DB")
        XCTAssertEqual(lyrics.lines.first?.time, 12)
    }

    func testUsesPlainLyricsWhenNothingIsSynced() async throws {
        let answer = await lookup(services(lrclib: record(plain: "Paper lanterns on the water\nDrifting where the river bends")))
        guard case let .found(lyrics) = answer else { return XCTFail("\(answer)") }
        XCTAssertEqual(lyrics.timing, .estimated)
        XCTAssertFalse(lyrics.otherVersion)
    }

    func testOtherVersionKeepsItsSpacingAsEstimated() async throws {
        // A music video 30 seconds longer than the song: its times are off by its intro.
        let answer = await lookup(services(search: "[\(record(duration: 230, synced: synced))]"))
        guard case let .found(lyrics) = answer else { return XCTFail("\(answer)") }
        XCTAssertEqual(lyrics.timing, .estimated)
        XCTAssertTrue(lyrics.otherVersion)
    }

    func testInstrumentalNotFoundAndFailed() async {
        let instrumental = await lookup(services(lrclib: record(instrumental: true)))
        XCTAssertEqual(instrumental, .instrumental)
        let nothing = await lookup(services())
        XCTAssertEqual(nothing, .notFound)
        let failed = await lookup(services(status: 500))
        XCTAssertEqual(failed, .failed)
    }

    // MARK: The service and its cache

    private func service() -> LiveLyricsService {
        LiveLyricsService(cache: LyricsCache(url: folder.appending(path: "lyrics.json")), finder: LyricsFinder(configuration: RecordedResponses.configuration()))
    }

    func testServiceAsksTheSourcesOnce() async throws {
        RecordedResponses.reset(services(lrclib: record(synced: synced)))
        let service = service()
        let first = await service.lyrics(for: song, audio: nil)
        guard case let .ready(lines, credit, estimated) = first else { return XCTFail("\(first)") }
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(credit, "LRCLIB")
        XCTAssertFalse(estimated)
        let asked = RecordedResponses.requests.count
        XCTAssertGreaterThan(asked, 0)

        let second = await service.lyrics(for: song, audio: nil)
        XCTAssertEqual(second, first)
        XCTAssertEqual(RecordedResponses.requests.count, asked)

        // A new service reads the same file, as after a relaunch.
        let relaunched = LiveLyricsService(cache: LyricsCache(url: folder.appending(path: "lyrics.json")),
                                           finder: LyricsFinder(configuration: RecordedResponses.configuration()))
        let third = await relaunched.lyrics(for: song, audio: nil)
        XCTAssertEqual(third, first)
        XCTAssertEqual(RecordedResponses.requests.count, asked)
    }

    func testServiceKeepsAnswersButNotFailures() async {
        let service = service()
        RecordedResponses.reset(services(status: 500))
        let failed = await service.lyrics(for: song, audio: nil)
        XCTAssertEqual(failed, .unavailable)
        // Retry asks again after a failure.
        RecordedResponses.reset(services(lrclib: record(plain: "Paper lanterns on the water\nDrifting where the river bends")))
        let found = await service.lyrics(for: song, audio: nil)
        guard case let .ready(lines, _, estimated) = found else { return XCTFail("\(found)") }
        XCTAssertTrue(estimated)
        XCTAssertEqual(lines.count, 2)

        // A song that no service has is kept, and isn't asked again.
        var other = song
        other.title = "Glass Orchard"
        RecordedResponses.reset(services())
        _ = await service.lyrics(for: other, audio: nil)
        let asked = RecordedResponses.requests.count
        let again = await service.lyrics(for: other, audio: nil)
        XCTAssertEqual(again, .unavailable)
        XCTAssertEqual(RecordedResponses.requests.count, asked)
    }

    // MARK: Lyrics written by ear

    private let heardLines = [
        LyricLine(time: 12, text: "Paper lanterns on the water"), LyricLine(time: 16.5, text: "Drifting where the river bends"),
        LyricLine(time: 21, text: "Every light a little promise"),
    ]

    func testWritesLyricsOnlyForSongsThatNoSourceHas() async {
        let service = service()
        // A failed lookup waits for Retry, and an instrumental has nothing to write.
        RecordedResponses.reset(services(status: 500))
        _ = await service.lyrics(for: song, audio: nil)
        XCTAssertFalse(service.unwritten(for: song))
        RecordedResponses.reset(services(lrclib: record(instrumental: true)))
        _ = await service.lyrics(for: song, audio: nil)
        XCTAssertFalse(service.unwritten(for: song))

        // Retry forgets the instrumental, and now no source has the song.
        service.forget(song)
        RecordedResponses.reset(services())
        let missing = await service.lyrics(for: song, audio: nil)
        XCTAssertEqual(missing, .unavailable)
        XCTAssertTrue(service.unwritten(for: song))

        let written = service.written(for: song, lines: heardLines)
        XCTAssertEqual(written, .ready(lines: heardLines, credit: "Transcribed by Whisper", estimated: false))
        XCTAssertFalse(service.unwritten(for: song))
        let relaunched = LiveLyricsService(cache: LyricsCache(url: folder.appending(path: "lyrics.json")),
                                           finder: LyricsFinder(configuration: RecordedResponses.configuration()))
        let again = await relaunched.lyrics(for: song, audio: nil)
        XCTAssertEqual(again, written)

        // A week later the sources are asked again: the written lines stay while none has the song, and give way when
        // one has it.
        let key = LyricsCache.key(LiveLyricsService.query(song))
        relaunched.cache.update(key) { $0.date = Date().addingTimeInterval(-8 * 86400) }
        let stillMissing = await relaunched.lyrics(for: song, audio: nil)
        XCTAssertEqual(stillMissing, written)
        XCTAssertFalse(relaunched.unwritten(for: song))
        relaunched.cache.update(key) { $0.date = Date().addingTimeInterval(-8 * 86400) }
        RecordedResponses.reset(services(lrclib: record(synced: synced)))
        guard case let .ready(_, credit, _) = await relaunched.lyrics(for: song, audio: nil) else { return XCTFail("not found") }
        XCTAssertEqual(credit, "LRCLIB")
    }

    func testNothingSungStaysUnavailableAndIsntHeardAgain() async {
        let service = service()
        RecordedResponses.reset(services())
        _ = await service.lyrics(for: song, audio: nil)
        let state = service.written(for: song, lines: [LyricLine(time: 30, text: "Yeah"), LyricLine(time: 90, text: "Oh")])
        XCTAssertEqual(state, .unavailable)
        XCTAssertFalse(service.unwritten(for: song))
        XCTAssertEqual(service.cache[LyricsCache.key(LiveLyricsService.query(song))]?.written, [])
        // Retry hears the song again.
        service.forget(song)
        _ = await service.lyrics(for: song, audio: nil)
        XCTAssertTrue(service.unwritten(for: song))
    }

    func testShortSongsArentWritten() async {
        var jingle = song
        jingle.duration = 12
        RecordedResponses.reset(services())
        let service = service()
        _ = await service.lyrics(for: jingle, audio: nil)
        XCTAssertFalse(service.unwritten(for: jingle))
    }

    func testHeardWordsBecomeLines() {
        func words(_ text: String, from start: Double, step: Double = 0.4) -> [LyricsAligner.Heard] {
            text.split(separator: " ").enumerated().map { LyricsAligner.Heard(start: start + Double($0.offset) * step, end: start + Double($0.offset) * step + 0.3, text: String($0.element)) }
        }
        // Two sung lines in one breath, a pause, then a line after a long instrumental part.
        let heard = words("Paper lanterns on the water Drifting where the river bends", from: 10)
            + words("Every light a little promise", from: 16) + words("Hold the line until the morning", from: 40)
        let phrases = HeardLyrics.phrases(heard)
        XCTAssertEqual(phrases.count, 3)
        let lines = HeardLyrics.lines(phrases)
        XCTAssertEqual(lines.map(\.text), ["Paper lanterns on the water", "Drifting where the river bends", "Every light a little promise", "",
                                           "Hold the line until the morning"])
        XCTAssertEqual(lines[1].time, 12, accuracy: 0.001)
        XCTAssertEqual(lines[3].time, 18.9, accuracy: 0.001)
        XCTAssertTrue(HeardLyrics.sung(lines))
        // The word I doesn't start a line.
        XCTAssertEqual(HeardLyrics.lines([words("So I wait for you", from: 0)]).count, 1)
        // A word or two made out of the instruments isn't lyrics.
        XCTAssertFalse(HeardLyrics.sung([.init(time: 3, text: "Yeah"), .init(time: 50, text: "Oh oh")]))
        // A held note, as Whisper wrote it for a real song, fits on a phone.
        XCTAssertEqual(HeardLyrics.lines([words("AHHHHHHHHHHHHHHHHHHHHHHHHHHHH Ooooooooooooooa fouls! Book keeper", from: 0)]).map(\.text),
                       ["AHHH Ooooa fouls!", "Book keeper"])
    }

    func testCachedTimesReplaceTheEstimate() throws {
        let cache = LyricsCache(url: folder.appending(path: "lyrics.json"))
        var entry = LyricsCache.Entry(Lyrics.estimate(plain: "One line\nTwo lines", duration: 100)!)
        entry.credit = "LRCLIB"
        cache["song"] = entry
        guard case .ready(_, _, true) = cache["song"]!.state else { return XCTFail() }
        cache.update("song") { $0.timed = [10, 20] }
        XCTAssertEqual(LyricsCache(url: folder.appending(path: "lyrics.json"))["song"]?.state,
                       .ready(lines: [LyricLine(time: 10, text: "One line"), LyricLine(time: 20, text: "Two lines")], credit: "LRCLIB", estimated: false))
    }

    func testQueryOfUntaggedFiles() {
        var untagged = song
        untagged.title = "Daft Punk - Get Lucky"
        untagged.artist = "iPhone"
        untagged.album = "iPhone"
        let query = LiveLyricsService.query(untagged)
        XCTAssertEqual(query.title, "Get Lucky")
        XCTAssertEqual(query.artist, "Daft Punk")
        XCTAssertNil(query.album)
        XCTAssertEqual(LiveLyricsService.query(song).album, "Low Tide")
    }

    func testQueryReadsTheUntaggedFlag() {
        // A self-titled album is tagged, even though its artist and album are the same words.
        var selfTitled = song
        selfTitled.title = "Say It Ain't So"
        selfTitled.artist = "Weezer"
        selfTitled.album = "Weezer"
        selfTitled.untagged = false
        XCTAssertEqual(LiveLyricsService.query(selfTitled).album, "Weezer")
        // A Mac song without tags is named like a local one.
        var macFile = song
        macFile.source = .mac(macID: "m", songID: "Music/Downloads/Daft Punk - Get Lucky.mp3")
        macFile.title = "Daft Punk - Get Lucky"
        macFile.artist = "Downloads"
        macFile.album = "Downloads"
        macFile.untagged = true
        XCTAssertEqual(LiveLyricsService.query(macFile).artist, "Daft Punk")
    }

    // MARK: Live

    /// Asks the real services for a well-known song, as the app does.
    func testLiveLRCLIB() async throws {
        let service = LiveLyricsService(cache: LyricsCache(url: folder.appending(path: "lyrics.json")))
        let song = Song(id: "live", source: .local(path: "Queen/Bohemian Rhapsody.m4a"), title: "Bohemian Rhapsody", artist: "Queen",
                        album: "A Night at the Opera", trackNumber: 11, discNumber: 1, duration: 354, size: 0)
        let started = Date()
        let state = await service.lyrics(for: song, audio: nil)
        let took = Date().timeIntervalSince(started)
        guard case let .ready(lines, credit, estimated) = state else { return XCTFail("\(state)") }
        print(String(format: "live lyrics: %d lines from %@ in %.2f s", lines.count, credit ?? "?", took))
        XCTAssertFalse(estimated)
        XCTAssertNotNil(credit)
        XCTAssertGreaterThan(lines.count, 30)
        XCTAssertTrue(lines.contains { $0.text.lowercased().contains("galileo") })
        let cachedStart = Date()
        _ = await service.lyrics(for: song, audio: nil)
        XCTAssertLessThan(Date().timeIntervalSince(cachedStart), 0.1)
    }

    // MARK: Models

    @MainActor func testModelPathsAndRemoval() throws {
        let saved = LiveModelStore.folder
        LiveModelStore.folder = folder.appending(path: "Models")
        defer { LiveModelStore.folder = saved }
        let store = LiveModelStore(identifier: nil)
        XCTAssertEqual(LiveModelStore.location(of: .instruments).lastPathComponent, "BSRoformerSW-388.mlmodelc")
        XCTAssertEqual(LiveModelStore.location(of: .winds).lastPathComponent, "BSRoformerWinds-388.mlmodelc")
        XCTAssertEqual(LiveModelStore.location(of: .lyricsTiming), folder.appending(path: "Models/Aligner"))
        XCTAssertEqual(AlignerModel.folder, LiveModelStore.location(of: .lyricsTiming))
        XCTAssertEqual(Dettato.folder, LiveModelStore.location(of: .notes))
        for model in ModelKind.allCases { XCTAssertNil(store.url(of: model)) }

        // Half an install isn't an install.
        let notes = LiveModelStore.location(of: .notes)
        for part in 1 ... 3 { try touch(notes.appending(path: "Part\(part).mlmodelc/coremldata.bin")) }
        try touch(notes.appending(path: "gru.bin"))
        XCTAssertNil(store.url(of: .notes))
        try touch(notes.appending(path: "Part4.mlmodelc/coremldata.bin"))
        XCTAssertEqual(store.url(of: .notes), notes)
        XCTAssertTrue(Dettato.installed)

        try touch(LiveModelStore.location(of: .lyricsTiming).appending(path: "Aligner.mlmodelc/coremldata.bin"))
        XCTAssertNil(store.url(of: .lyricsTiming))
        try touch(LiveModelStore.location(of: .lyricsTiming).appending(path: "labels.json"))
        XCTAssertNotNil(store.url(of: .lyricsTiming))
        XCTAssertTrue(AlignerModel.installed)

        // An install that doesn't name the hosted file it came from was made by an earlier version, and still works.
        XCTAssertTrue(store.outdated(.lyricsTiming))
        XCTAssertTrue(AlignerModel.outdated)
        try HostedModel.aligner.mark(LiveModelStore.location(of: .lyricsTiming))
        XCTAssertFalse(store.outdated(.lyricsTiming))
        XCTAssertFalse(AlignerModel.outdated)
        XCTAssertFalse(store.outdated(.notes))

        var changes = 0
        store.onChange = { changes += 1 }
        store.remove(.notes)
        XCTAssertNil(store.url(of: .notes))
        XCTAssertFalse(FileManager.default.fileExists(atPath: notes.path))
        XCTAssertNotNil(store.url(of: .lyricsTiming))
        XCTAssertEqual(changes, 1)
    }

    func testModelSizesMatchTheHostedFiles() {
        for model in ModelKind.allCases { XCTAssertEqual(model.size, Int64(model.hosted.size), model.name) }
    }

    func testUnzipsDittoArchives() throws {
        let zip = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "model", withExtension: "zip"))
        let entries = try ZipArchive.entries(of: zip)
        XCTAssertEqual(Set(entries.map(\.path)), ["Model/", "Model/empty.txt", "Model/Sub/", "Model/Sub/b.bin", "Model/a.txt"])
        try ZipArchive.extract(zip, to: folder.appending(path: "out"))
        XCTAssertEqual(try String(contentsOf: folder.appending(path: "out/Model/a.txt"), encoding: .utf8), "hello models\n")
        let data = try Data(contentsOf: folder.appending(path: "out/Model/Sub/b.bin"))
        XCTAssertEqual(data.count, 30000)
        XCTAssertEqual(try LiveModelStore.digest(of: folder.appending(path: "out/Model/Sub/b.bin")),
                       "570857fd8fe8a0fa75ef786ceee320132cc9408826879e3a08efdc2de5c1b801")
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "out/Model/empty.txt")).count, 0)
    }

    /// Downloads the smallest model (Notes, 33 MB) through the background session, installs it, and transcribes a
    /// short clip with it: the whole clip, then one instrument of a stems file in a range.
    @MainActor func testDownloadNotesModelAndTranscribe() async throws {
        let saved = LiveModelStore.folder
        LiveModelStore.folder = folder.appending(path: "Models")
        defer { LiveModelStore.folder = saved }
        let store = Self.backgroundStore()
        var seen: [Double] = []
        store.onChange = { if let p = store.downloading[.notes] { seen.append(p) } }
        let started = Date()
        try await store.download(.notes)
        let downloaded = Date().timeIntervalSince(started)
        XCTAssertNotNil(store.url(of: .notes))
        XCTAssertTrue(Dettato.installed)
        XCTAssertTrue(store.downloading.isEmpty)
        XCTAssertTrue(seen.contains { $0 > 0 && $0 < 1 }, "\(seen.prefix(5))")
        print(String(format: "notes model: downloaded and installed in %.1f s, %d progress updates", downloaded, seen.count))

        // A C major arpeggio: C4, E4, G4 and C5, a second each.
        let pitches = [60, 64, 67, 72]
        let clip = Self.tones(pitches, seconds: 1, rate: 44100)
        let wav = folder.appending(path: "clip.wav")
        try Self.writeWAV(clip, rate: 44100, to: wav)
        let transcriber = LiveNotesTranscriber()
        let progress = ProgressLog()
        var timer = Date()
        let notes = try await transcriber.transcribe(wav, stem: nil, range: nil) { progress.add($0) }
        print(String(format: "notes: %d notes of a 4 s clip in %.2f s: %@", notes.count, Date().timeIntervalSince(timer),
                     notes.map { String(format: "%d@%.2f", $0.pitch, $0.start) }.joined(separator: " ")))
        XCTAssertEqual(progress.last, 1)
        for (index, pitch) in pitches.enumerated() {
            XCTAssertTrue(notes.contains { $0.pitch == pitch && abs($0.start - Double(index)) < 0.15 }, "\(pitch) at \(index) s")
        }

        // The piano of a stems file, from 0.9 to 2.9 seconds: E4 and G4 in the song's time.
        let stems = folder.appending(path: "clip.stems")
        try Self.writeStems(piano: clip, to: stems)
        timer = Date()
        let piano = try await transcriber.transcribe(stems, stem: .piano, range: 0.9 ... 2.9) { _ in }
        print(String(format: "notes: %d piano notes in 0.9…2.9 s in %.2f s: %@", piano.count, Date().timeIntervalSince(timer),
                     piano.map { String(format: "%d@%.2f", $0.pitch, $0.start) }.joined(separator: " ")))
        XCTAssertTrue(piano.contains { $0.pitch == 64 && abs($0.start - 1) < 0.15 })
        XCTAssertTrue(piano.contains { $0.pitch == 67 && abs($0.start - 2) < 0.15 })
        XCTAssertFalse(piano.contains { $0.pitch == 60 || $0.pitch == 72 })
        XCTAssertTrue(piano.allSatisfy { $0.start + $0.duration <= 2.9001 })
        let bass = try await transcriber.transcribe(stems, stem: .bass, range: nil) { _ in }
        XCTAssertTrue(bass.isEmpty)
        let drums = try await transcriber.transcribe(stems, stem: .drums, range: nil) { _ in }
        XCTAssertTrue(drums.isEmpty)
        do {
            _ = try await transcriber.transcribe(wav, stem: .piano, range: nil) { _ in }
            XCTFail("a song without stems can't give one instrument")
        } catch {}

        store.remove(.notes)
        XCTAssertFalse(Dettato.installed)
    }

    // MARK: Timing by ear

    /// Five lines spoken at uneven times, which the estimate spreads evenly instead.
    private static let spoken: [(text: String, start: Double)] = [
        ("Paper lanterns on the water", 3), ("Drifting where the river bends", 6), ("Every light a little promise", 15),
        ("Every promise someone sends", 18), ("Hold the line until the morning", 27),
    ]

    /// Renders the spoken lines into a song file, and keeps estimated lyrics for it in the cache, as a lookup does.
    private func spokenSong() async throws -> (service: LiveLyricsService, song: Song, audio: URL) {
        let (samples, rate) = try await Self.spokenClip(length: 33)
        let audio = folder.appending(path: "spoken.wav")
        try Self.writeWAV(samples, rate: rate, to: audio)
        let song = Song(id: "spoken", source: .local(path: "spoken.wav"), title: "Paper Lanterns", artist: "Ada Vale", album: "Low Tide",
                        trackNumber: 1, discNumber: 1, duration: 33, size: 0)
        let service = LiveLyricsService(cache: LyricsCache(url: folder.appending(path: "lyrics.json")))
        var entry = LyricsCache.Entry(Lyrics.estimate(plain: Self.spoken.map(\.text).joined(separator: "\n"), duration: 33)!)
        entry.credit = "LRCLIB"
        service.cache[LyricsCache.key(LiveLyricsService.query(song))] = entry
        return (service, song, audio)
    }

    private func checkTimed(_ state: LyricsState?, by method: String) throws {
        guard case let .ready(lines, credit, estimated)? = state else { return XCTFail("not timed: \(String(describing: state))") }
        XCTAssertFalse(estimated)
        XCTAssertEqual(credit, "LRCLIB")
        // Lines show half a second before they are sung.
        let close = zip(lines, Self.spoken).filter { abs($0.time - ($1.start - LyricsAligner.lead)) < 1 }.count
        print("timed by \(method): " + lines.map { String(format: "%.2f", $0.time) }.joined(separator: " "))
        XCTAssertGreaterThanOrEqual(close, 4, lines.map(\.time).description)
    }

    /// Apple's speech transcriber times the lines when the lyrics timing model isn't downloaded.
    @MainActor func testTimesPlainLyricsWithTheSpeechTranscriber() async throws {
        let saved = LiveModelStore.folder
        LiveModelStore.folder = folder.appending(path: "Models")
        defer { LiveModelStore.folder = saved }
        let speech = await SpeechTranscriber.supportedLocales.count, dictation = await DictationTranscriber.supportedLocales.count
        print("speech transcriber: \(speech) languages, dictation transcriber: \(dictation) languages")
        guard speech + dictation > 0 else { throw XCTSkip("no speech or dictation transcriber in this simulator") }
        // The simulators of iOS 27.2 list the dictation languages but have no model to run them.
        let probe = LyricsListener(locale: Locale(identifier: "en_US"), inputRate: 16000)
        let failure: String? = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                do { try await probe.start(); return nil } catch { return "\(error)" }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(60))
                return "it didn't start within a minute"
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        probe.stop()
        if let failure { throw XCTSkip("the speech model can't run here: \(failure)") }
        let (service, song, audio) = try await spokenSong()
        print("speech transcriber: the spoken clip is ready")
        let before = await service.lyrics(for: song, audio: audio)
        guard case .ready(_, _, true) = before else { return XCTFail("\(before)") }
        let started = Date()
        let timed = await service.timed(for: song, audio: audio)
        print(String(format: "speech transcriber: %.1f s for 33 s of audio", Date().timeIntervalSince(started)))
        try checkTimed(timed, by: "the speech transcriber")
        // The times are kept: the next play shows them at once.
        let next = await service.lyrics(for: song, audio: audio)
        XCTAssertEqual(next, timed)
        let again = await service.timed(for: song, audio: audio)
        XCTAssertNil(again)
    }

    /// Downloads the lyrics timing model (289 MB) and times the same lines with it. Runs only with
    /// `TEST_RUNNER_MUSKEY_BIG_MODELS=1`, since the download and the compile take minutes.
    @MainActor func testTimesPlainLyricsWithTheLyricsTimingModel() async throws {
        guard ProcessInfo.processInfo.environment["MUSKEY_BIG_MODELS"] == "1" else { throw XCTSkip("set TEST_RUNNER_MUSKEY_BIG_MODELS=1") }
        let saved = LiveModelStore.folder
        LiveModelStore.folder = folder.appending(path: "Models")
        defer { LiveModelStore.folder = saved }
        let store = Self.backgroundStore()
        var started = Date()
        try await store.download(.lyricsTiming)
        print(String(format: "lyrics timing model: downloaded and installed in %.1f s", Date().timeIntervalSince(started)))
        XCTAssertTrue(AlignerModel.installed)
        let (service, song, audio) = try await spokenSong()
        print("lyrics timing model: the spoken clip is ready")
        _ = await service.lyrics(for: song, audio: audio)
        started = Date()
        let timed = await service.timed(for: song, audio: audio)
        print(String(format: "lyrics timing model: %.1f s for 33 s of audio", Date().timeIntervalSince(started)))
        try checkTimed(timed, by: "the lyrics timing model")
        XCTAssertEqual(service.cache[LyricsCache.key(LiveLyricsService.query(song))]?.timedBy, "fit-song")
        store.remove(.lyricsTiming)
        XCTAssertFalse(AlignerModel.installed)
    }

    /// Downloads the Winds model (83 MB), which is zipped like the Instruments model, and loads it with Core ML. Runs
    /// only with `TEST_RUNNER_MUSKEY_BIG_MODELS=1`.
    @MainActor func testInstallsTheWindsModel() async throws {
        guard ProcessInfo.processInfo.environment["MUSKEY_BIG_MODELS"] == "1" else { throw XCTSkip("set TEST_RUNNER_MUSKEY_BIG_MODELS=1") }
        let saved = LiveModelStore.folder
        LiveModelStore.folder = folder.appending(path: "Models")
        defer { LiveModelStore.folder = saved }
        let store = Self.backgroundStore()
        let started = Date()
        try await store.download(.winds)
        print(String(format: "winds model: downloaded and installed in %.1f s", Date().timeIntervalSince(started)))
        let url = try XCTUnwrap(store.url(of: .winds))
        XCTAssertEqual(url.lastPathComponent, "BSRoformerWinds-388.mlmodelc")
        let model = try MLModel(contentsOf: url)
        XCTAssertNotNil(model.modelDescription.inputDescriptionsByName["spec"])
        XCTAssertEqual(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        store.remove(.winds)
        XCTAssertNil(store.url(of: .winds))
    }

    /// The spoken lines placed at their times in a mono clip. The speech synthesizer of the iOS 27.2 simulator blocks
    /// the main thread for minutes and gives no audio, so on a simulator the lines come from WAV files made on the Mac
    /// with `say`, in the folder named by `TEST_RUNNER_MUSKEY_SPOKEN_LINES`: `line1.wav` to `line5.wav`.
    @MainActor static func spokenClip(length: Double) async throws -> (samples: [Float], rate: Double) {
        #if targetEnvironment(simulator)
            guard let folder = ProcessInfo.processInfo.environment["MUSKEY_SPOKEN_LINES"] else {
                throw XCTSkip("set TEST_RUNNER_MUSKEY_SPOKEN_LINES to a folder of line1.wav to line5.wav")
            }
            let rate = 22050.0
            let lines = try spoken.indices.map { try SongAudio.mono(URL(filePath: folder).appending(path: "line\($0 + 1).wav"), rate: rate, range: nil) }
            return (place(lines, rate: rate, length: length), rate)
        #else
            return try await speak(spoken, length: length)
        #endif
    }

    private static func place(_ lines: [[Float]], rate: Double, length: Double) -> [Float] {
        var clip = [Float](repeating: 0, count: Int(length * rate))
        for (line, samples) in zip(spoken, lines) {
            let at = Int(line.start * rate)
            for (i, sample) in samples.enumerated() where at + i < clip.count { clip[at + i] += sample }
        }
        return clip
    }

    /// Speaks each line with the system voice and places it at its time in a mono clip.
    @MainActor static func speak(_ lines: [(text: String, start: Double)], length: Double) async throws -> (samples: [Float], rate: Double) {
        let synthesizer = AVSpeechSynthesizer()
        var clip: [Float] = []
        var rate = 0.0
        for line in lines {
            let utterance = AVSpeechUtterance(string: line.text)
            utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
            let spoken = SpokenLine()
            synthesizer.write(utterance) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                spoken.add(pcm)
            }
            // A simulator without the voice's files never calls back, so the wait is bounded.
            let deadline = Date().addingTimeInterval(30)
            while !spoken.finished, Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            let (samples, sampleRate) = spoken.result
            guard spoken.finished, !samples.isEmpty else {
                synthesizer.stopSpeaking(at: .immediate)
                throw XCTSkip("the speech synthesizer gave no audio within 30 s (\(samples.count) samples)")
            }
            let spokenLine = (samples: samples, rate: sampleRate)
            if clip.isEmpty {
                rate = spokenLine.rate
                clip = [Float](repeating: 0, count: Int(length * rate))
            }
            let at = Int(line.start * rate)
            for (i, sample) in spokenLine.samples.enumerated() where at + i < clip.count { clip[at + i] += sample }
        }
        return (clip, rate)
    }

    // MARK: Helpers

    /// A store with a background session of its own: iOS sends the events of a session to the first one made with its
    /// identifier, so a second store with the same identifier would wait forever.
    @MainActor static func backgroundStore() -> LiveModelStore {
        LiveModelStore(identifier: "com.lowtechguys.Muskey.models.tests.\(UUID().uuidString)")
    }

    private func touch(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: url)
    }

    /// Piano-like tones: a few harmonics that fade, one after another.
    static func tones(_ pitches: [Int], seconds: Double, rate: Double) -> [Float] {
        let length = Int(seconds * rate)
        var samples = [Float](repeating: 0, count: length * pitches.count)
        for (index, pitch) in pitches.enumerated() {
            let frequency = 440 * pow(2, Double(pitch - 69) / 12)
            for i in 0 ..< length {
                let t = Double(i) / rate
                let attack = min(1, t / 0.005)
                let fade = exp(-t * 3) * attack
                let tone = (1 ... 4).reduce(0.0) { $0 + sin(2 * .pi * frequency * Double($1) * t) / Double($1 * $1) }
                samples[index * length + i] = Float(0.4 * fade * tone)
            }
        }
        return samples
    }

    static func writeWAV(_ samples: [Float], rate: Double, to url: URL) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }

    /// A stems file in the Mac's format with `piano` in both channels of the piano stem and silence elsewhere.
    static func writeStems(piano: [Float], to url: URL) throws {
        let frames = piano.count, planes = Stem.allCases.count * 2
        let scale: Float = 2.0 / 32767
        var header = Data("MSKSTEMS".utf8)
        func append<T>(_ value: T) { withUnsafeBytes(of: value) { header.append(contentsOf: $0) } }
        append(UInt32(1).littleEndian)
        append(UInt32(44100).littleEndian)
        append(UInt64(frames).littleEndian)
        append(UInt32(planes).littleEndian)
        append(scale)
        header.append(Data(count: 64 - header.count))
        var body = [Int16](repeating: 0, count: planes * frames)
        for plane in [Stem.piano.rawValue * 2, Stem.piano.rawValue * 2 + 1] {
            for i in 0 ..< frames { body[plane * frames + i] = Int16(max(-32767, min(32767, piano[i] / scale))) }
        }
        try (header + body.withUnsafeBufferPointer { Data(buffer: $0) }).write(to: url)
    }
}

/// The buffers that the speech synthesizer writes for one line, until its empty last buffer.
final class SpokenLine: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var rate = 0.0
    private var done = false

    func add(_ pcm: AVAudioPCMBuffer) {
        lock.withLock {
            guard !done else { return }
            rate = pcm.format.sampleRate
            guard pcm.frameLength > 0 else { return done = true }
            let count = Int(pcm.frameLength)
            if let floats = pcm.floatChannelData {
                samples += UnsafeBufferPointer(start: floats[0], count: count)
            } else if let ints = pcm.int16ChannelData {
                samples += UnsafeBufferPointer(start: ints[0], count: count).map { Float($0) / 32768 }
            }
        }
    }

    var finished: Bool { lock.withLock { done } }
    var result: ([Float], Double) { lock.withLock { (samples, rate) } }
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func add(_ value: Double) { lock.withLock { values.append(value) } }
    var last: Double? { lock.withLock { values.last } }
}
