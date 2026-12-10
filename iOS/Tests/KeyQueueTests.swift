@testable import Muskey
import XCTest

/// Analyze in a list of songs: where each key comes from, the order, the song that plays first, one song at a time on
/// the iPhone and on the Mac, a stop and another Analyze that goes on, and the songs that nothing can reach.
@MainActor
final class KeyQueueTests: XCTestCase {
    private func local(_ n: Int, key: String? = nil, size: Int64 = 1000) -> Song {
        Song(id: "local:Ada Vale/Low Tide/\(n).m4a", source: .local(path: "Ada Vale/Low Tide/\(n).m4a"), title: "Song \(n)", artist: "Ada Vale",
             album: "Low Tide", trackNumber: n, discNumber: 1, duration: 180, size: size, key: key)
    }

    private func mac(_ n: Int, key: String? = nil, size: Int64 = 2000) -> Song {
        Song(id: "mac:mock:Music/Field Notes/\(n).m4a", source: .mac(macID: "mock", songID: "Music/Field Notes/\(n).m4a"), title: "Mac \(n)",
             artist: "The Wending", album: "Field Notes", trackNumber: n, discNumber: 1, duration: 200, size: size, key: key)
    }

    override func setUp() async throws {
        SongAnalysisStore.shared.reset()
    }

    override func tearDown() async throws {
        SongAnalysisStore.shared.reset()
    }

    // MARK: Planner

    func testEachSongTakesTheCheapestSource() {
        let file = URL(fileURLWithPath: "/tmp/a.m4a")
        XCTAssertNil(KeyPlanner.source(of: local(1, key: "Am"), facts: .init(file: file)))
        XCTAssertNil(KeyPlanner.source(of: local(1), facts: .init(file: file, tried: true)))
        XCTAssertEqual(KeyPlanner.source(of: local(1), facts: .init(copy: ("E", 96), file: file)), .copy(key: "E", bpm: 96))
        XCTAssertEqual(KeyPlanner.source(of: local(1), facts: .init(file: file)), .file(file))
        // A Mac song reads from its copy in the cache before the Mac is asked.
        XCTAssertEqual(KeyPlanner.source(of: mac(1), facts: .init(file: file, macAnswers: true)), .file(file))
        XCTAssertEqual(KeyPlanner.source(of: mac(1), facts: .init(macAnswers: true)), .mac)
        // A song of a Mac that doesn't answer, without a copy on the iPhone, is left alone: nothing downloads for a key.
        XCTAssertNil(KeyPlanner.source(of: mac(1), facts: .init()))
    }

    func testThePlayingSongGoesFirst() {
        XCTAssertEqual(KeyPlanner.order(["a", "b", "c", "d"], playing: "c"), ["c", "a", "b", "d"])
        XCTAssertEqual(KeyPlanner.order(["a", "b"], playing: "z"), ["a", "b"])
        XCTAssertEqual(KeyPlanner.order(["a", "b"], playing: nil), ["a", "b"])
        // A song that starts playing while the others wait goes next, when it waits for that lane.
        let lane: (String) -> Bool = { $0 != "m" }
        XCTAssertEqual(KeyPlanner.next(["a", "b", "c"], playing: "c", in: lane), "c")
        XCTAssertEqual(KeyPlanner.next(["m", "a", "b"], playing: "m", in: lane), "a")
        XCTAssertEqual(KeyPlanner.next(["a", "b"], playing: nil, in: lane), "a")
        XCTAssertNil(KeyPlanner.next(["m"], playing: nil, in: lane))
    }

    func testProgressCountsTheSongsThatCanHaveAKey() {
        let songs = [local(1, key: "Am"), local(2), local(3), mac(1), mac(2, key: "C")]
        // Song 3 was tried and has none, and the Mac songs' Mac doesn't answer.
        let progress = KeyPlanner.progress(of: songs, tried: { $0.id == songs[2].id }, open: { $0.isLocal })
        XCTAssertEqual(progress.done, 3)
        XCTAssertEqual(progress.total, 4)
    }

    // MARK: Queue

    private func model() -> (AppModel, MockMac) {
        let mac = MockMac()
        let model = AppModel(engine: MockEngine(), mac: mac, lyrics: nil, analyzer: nil, settings: AppSettings(defaults: UserDefaults(suiteName: "keys-tests")!),
                             memory: SongMemoryStore(url: FileManager.default.temporaryDirectory.appending(path: "keys-memory.json")))
        return (model, mac)
    }

    /// Waits until the queue is empty, for at most five seconds.
    private func drain(_ keys: KeyQueue) async {
        let deadline = Date().addingTimeInterval(5)
        while !(keys.waiting.isEmpty && keys.working.isEmpty), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(keys.waiting.isEmpty && keys.working.isEmpty, "the queue never emptied")
    }

    func testOneSongAtATimeOnEachSideAndTheKeysAreKept() async {
        let (model, _) = model()
        let locals = [local(1), local(2), local(3)], macs = [mac(1), mac(2)]
        model.library.localSongs = locals
        model.library.macSongs = macs
        var order: [String] = [], reading: [KeyQueue.Lane: Int] = [:], most: [KeyQueue.Lane: Int] = [:]
        func read(_ lane: KeyQueue.Lane, _ song: Song) async -> (key: String?, bpm: Double?) {
            order.append(song.id)
            reading[lane, default: 0] += 1
            most[lane] = max(most[lane] ?? 0, reading[lane]!)
            try? await Task.sleep(for: .milliseconds(40))
            reading[lane]! -= 1
            return ("F#m", 88)
        }
        model.keys.readFile = { song, _ in await read(.iPhone, song) }
        model.keys.askMac = { song in await read(.mac, song) }

        let list = locals + macs
        XCTAssertTrue(model.keys.canAnalyze(list))
        model.keys.analyze(list)
        XCTAssertTrue(model.keys.isRunning(list))
        await drain(model.keys)

        XCTAssertEqual(most[.iPhone], 1)
        XCTAssertEqual(most[.mac], 1)
        XCTAssertEqual(order.filter { $0.hasPrefix("local:") }, locals.map(\.id))
        XCTAssertEqual(order.filter { $0.hasPrefix("mac:") }, macs.map(\.id))
        XCTAssertEqual(model.library.localSongs.map(\.key), ["F#m", "F#m", "F#m"])
        XCTAssertEqual(model.library.macSongs.map(\.key), ["F#m", "F#m"])
        // Kept where the songs read their keys from, so a scan or the Mac's next listing keeps them.
        XCTAssertEqual(SongAnalysisStore.shared.apply(to: [mac(2)]).first?.key, "F#m")
        XCTAssertEqual(SongAnalysisStore.shared.apply(to: [local(1)]).first?.bpm, 88)
        XCTAssertFalse(model.keys.canAnalyze(model.library.allSongs))
        let progress = model.keys.progress(of: model.library.allSongs)
        XCTAssertEqual(progress.done, 5)
        XCTAssertEqual(progress.total, 5)
    }

    func testThePlayingSongIsReadFirst() async {
        let (model, _) = model()
        let songs = [local(1), local(2), local(3), local(4)]
        model.library.localSongs = songs
        await model.player.play(songs[2], context: .album(id: songs[2].albumID))
        var order: [String] = []
        model.keys.readFile = { song, _ in
            order.append(song.id)
            return ("C", nil)
        }
        model.keys.analyze(model.library.localSongs)
        await drain(model.keys)
        XCTAssertEqual(order, [songs[2].id, songs[0].id, songs[1].id, songs[3].id])
        // The song that plays shows its key too.
        XCTAssertEqual(model.player.song?.key, "C")
    }

    func testAStopKeepsTheKeysAndAnotherAnalyzeGoesOn() async {
        let (model, _) = model()
        let songs = [local(1), local(2), local(3), local(4)]
        model.library.localSongs = songs
        var order: [String] = []
        model.keys.readFile = { song, _ in
            order.append(song.id)
            try? await Task.sleep(for: .milliseconds(60))
            return ("D", nil)
        }
        model.keys.analyze(songs)
        // Stop once the first key is in.
        let deadline = Date().addingTimeInterval(3)
        while model.library.localSongs[0].key == nil, Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        model.keys.stop(model.library.localSongs)
        XCTAssertFalse(model.keys.isRunning(model.library.localSongs))
        let after = order.count
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(order.count, after, "a song was read after the stop")
        let kept = model.library.localSongs.filter { $0.key != nil }.map(\.id)
        XCTAssertFalse(kept.isEmpty)
        XCTAssertTrue(model.keys.canAnalyze(model.library.localSongs))

        model.keys.analyze(model.library.localSongs)
        await drain(model.keys)
        XCTAssertEqual(model.library.localSongs.map(\.key), ["D", "D", "D", "D"])
        // The songs that had a key before the stop weren't read again.
        for id in kept { XCTAssertEqual(order.filter { $0 == id }.count, 1) }
    }

    func testSongsThatNothingCanReachAreSkipped() async {
        let (model, studio) = model()
        studio.statuses["mock"] = .unreachable
        model.macsChanged()
        let songs = [local(1), mac(1), mac(2)]
        model.library.localSongs = [songs[0]]
        model.library.macSongs = [songs[1], songs[2]]
        var asked = 0
        model.keys.askMac = { _ in
            asked += 1
            return ("A", nil)
        }
        model.keys.readFile = { _, _ in ("E", nil) }
        XCTAssertFalse(model.keys.canAnalyze([songs[1], songs[2]]))
        model.keys.analyze(songs)
        await drain(model.keys)
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(model.library.localSongs.first?.key, "E")
        XCTAssertNil(model.library.macSongs.first?.key)
        let progress = model.keys.progress(of: model.library.allSongs)
        XCTAssertEqual(progress.done, 1)
        XCTAssertEqual(progress.total, 1)
        XCTAssertFalse(model.keys.canAnalyze(model.library.allSongs))
    }

    func testAMacThatStopsAnsweringLeavesItsSongsForLater() async {
        let (model, _) = model()
        let songs = [mac(1), mac(2), mac(3)]
        model.library.macSongs = songs
        var asked = 0
        model.keys.askMac = { _ in
            asked += 1
            throw MacLink.Failure.unreachable("Studio Mac")
        }
        model.keys.analyze(songs)
        await drain(model.keys)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(model.library.macSongs.map(\.key), [nil, nil, nil])
        // Nothing was learned, so another Analyze asks again.
        XCTAssertTrue(model.keys.canAnalyze(model.library.macSongs))
    }

    func testASongWithoutAKeyIsReadOnce() async {
        let (model, _) = model()
        model.library.localSongs = [local(1), local(2)]
        model.keys.readFile = { song, _ in song.trackNumber == 1 ? (nil, nil) : ("G", nil) }
        model.keys.analyze(model.library.localSongs)
        await drain(model.keys)
        XCTAssertNil(model.library.localSongs[0].key)
        XCTAssertEqual(SongAnalysisStore.shared.entry(for: local(1))?.none, true)
        XCTAssertFalse(model.keys.canAnalyze(model.library.localSongs))
        let progress = model.keys.progress(of: model.library.localSongs)
        XCTAssertEqual(progress.done, 2)
        XCTAssertEqual(progress.total, 2)
    }

    func testTheKeyOfAnotherCopyIsTakenAtOnce() async {
        let (model, _) = model()
        var phone = local(1)
        phone.contentHash = "abc"
        var copy = mac(1, key: "Bb")
        copy.contentHash = "abc"
        model.library.localSongs = [phone]
        model.library.macSongs = [copy]
        var read = 0
        model.keys.readFile = { _, _ in
            read += 1
            return ("C", nil)
        }
        model.keys.analyze([phone])
        await drain(model.keys)
        XCTAssertEqual(read, 0)
        XCTAssertEqual(model.library.localSongs.first?.key, "Bb")
    }
}
