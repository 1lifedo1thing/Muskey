import CarPlay
@testable import Muskey
import XCTest

/// How a request reaches a Mac: at once to one that answered a moment ago, after a probe to one that hasn't answered
/// lately, and not at all to one that the app knows is away, unless the request asks it again.
final class MacReachTests: XCTestCase {
    private let route = MacLink.Route(base: URL(string: "http://192.168.1.20:25471")!, local: true)

    func testMacKnownAwayFailsAtOnce() {
        XCTAssertEqual(MacLink.reach(route: nil, status: .unreachable, answered: nil, probing: false, asks: false), .offline)
        XCTAssertEqual(MacLink.reach(route: nil, status: .refused, answered: nil, probing: false, asks: false), .offline)
        // A probe that runs doesn't hold up a request that doesn't ask: the probe's answer brings the songs back.
        XCTAssertEqual(MacLink.reach(route: nil, status: .unreachable, answered: nil, probing: true, asks: false), .offline)
    }

    func testRequestThatAsksProbesAMacKnownAway() {
        XCTAssertEqual(MacLink.reach(route: nil, status: .unreachable, answered: nil, probing: false, asks: true), .probe)
        XCTAssertEqual(MacLink.reach(route: nil, status: .refused, answered: nil, probing: false, asks: true), .probe)
    }

    func testRecentAnswerGoesStraightToTheRoute() {
        let now = Date()
        let answered = now.addingTimeInterval(-5)
        XCTAssertEqual(MacLink.reach(route: route, status: .connected, answered: answered, probing: false, asks: false, now: now), .route(route))
        XCTAssertEqual(MacLink.reach(route: route, status: .connected, answered: answered, probing: false, asks: true, now: now), .route(route))
    }

    func testOldAnswerProbesFirst() {
        let now = Date()
        let old = now.addingTimeInterval(-(MacLink.freshness + 1))
        XCTAssertEqual(MacLink.reach(route: route, status: .connected, answered: old, probing: false, asks: false, now: now), .probe)
        XCTAssertEqual(MacLink.reach(route: route, status: .connected, answered: nil, probing: false, asks: false, now: now), .probe)
    }

    func testProbeThatRunsIsWaitedFor() {
        XCTAssertEqual(MacLink.reach(route: route, status: .connected, answered: Date(), probing: true, asks: false), .probe)
        XCTAssertEqual(MacLink.reach(route: nil, status: .connecting, answered: nil, probing: true, asks: false), .probe)
    }

    func testFirstLaunchProbes() {
        XCTAssertEqual(MacLink.reach(route: nil, status: nil, answered: nil, probing: false, asks: false), .probe)
    }
}

/// The iPhone with a paired Mac that doesn't answer. Field Notes is the Mac's album: Copper Sky, Small Hours and
/// Wireless.
@MainActor
final class OfflineMacTests: XCTestCase {
    var model: AppModel!
    var mac: MockMac!

    override func setUp() async throws {
        model = MockServices.model(scenario: "idle")
        mac = try XCTUnwrap(model.mac as? MockMac)
        mac.kept = []
        mac.cached = []
        model.library.queueIDs = []
        for song in songs { model.player.memory.save(SongMemory(), for: song) }
    }

    private var songs: [Song] { MockServices.songs }
    private var copperSky: Song { songs[4] }
    private var smallHours: Song { songs[5] }
    private var wireless: Song { songs[6] }
    private var fieldNotes: PlaybackContext { .album(id: copperSky.albumID) }

    private func waitFor(_ what: String, timeout: TimeInterval = 3, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testSongsThatPlayWithoutTheMac() {
        mac.kept = [smallHours.id]
        mac.cached = [wireless.id]
        mac.answer(false)
        XCTAssertEqual(model.macStatuses["mock"], .unreachable)
        XCTAssertTrue(model.canPlay(songs[0]), "a song of the iPhone")
        XCTAssertTrue(model.canPlay(smallHours), "a kept song")
        XCTAssertTrue(model.canPlay(wireless), "a cached song")
        XCTAssertFalse(model.canPlay(copperSky), "a song with no copy")
        mac.answer(true)
        XCTAssertTrue(model.canPlay(copperSky), "the Mac answers again")
    }

    func testCopyPlaysWhileTheMacIsAwayWhateverTheOutput() async {
        mac.kept = [smallHours.id]
        mac.output = .mac
        mac.answer(false)
        await model.player.play(smallHours, context: fieldNotes)
        XCTAssertEqual(model.player.song?.id, smallHours.id)
        XCTAssertNil(model.player.activity)
        XCTAssertFalse(model.player.streaming)
    }

    func testSongWithoutCopyFailsAtOnce() async {
        mac.answer(false)
        let start = Date()
        await model.player.play(copperSky, context: fieldNotes)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        XCTAssertEqual(model.player.activity?.title, "Not reachable")
        XCTAssertEqual(model.player.activity?.failed, true)
    }

    /// A Mac that went away since its last answer fails once the request's timeout runs out, and from then on every
    /// song that needs it fails at once.
    func testMacThatWentAwayIsLearnedOnce() async {
        mac.reachable = false
        await model.player.play(copperSky, context: fieldNotes)
        XCTAssertEqual(model.player.activity?.title, "Not reachable")
        XCTAssertEqual(model.macStatuses["mock"], .unreachable)
        XCTAssertFalse(model.canPlay(wireless))
    }

    func testRetryAsksTheMacFirst() async throws {
        mac.answer(false)
        await model.player.play(copperSky, context: fieldNotes)
        XCTAssertEqual(model.player.activity?.title, "Not reachable")
        mac.reachable = true
        let retry = Task { await model.player.retry() }
        try await waitFor("Connecting") { model.player.activity?.title == "Connecting" }
        await retry.value
        XCTAssertNil(model.player.activity)
        XCTAssertEqual(model.macStatuses["mock"], .connected)
    }

    func testNextAndPreviousSkipSongsThatWaitForTheMac() async {
        mac.kept = [copperSky.id]
        mac.cached = [wireless.id]
        mac.answer(false)
        await model.player.play(copperSky, context: fieldNotes)
        XCTAssertTrue(model.player.hasNext)
        await model.player.next()
        XCTAssertEqual(model.player.song?.id, wireless.id, "Small Hours has no copy")
        XCTAssertFalse(model.player.previousRestarts)
        await model.player.previous()
        XCTAssertEqual(model.player.song?.id, copperSky.id)
    }

    func testNextStopsWhereOnlySongsThatWaitForTheMacFollow() async {
        mac.kept = [copperSky.id]
        mac.answer(false)
        await model.player.play(copperSky, context: fieldNotes)
        XCTAssertFalse(model.player.hasNext)
        await model.player.next()
        XCTAssertEqual(model.player.song?.id, copperSky.id)
        mac.answer(true)
        XCTAssertTrue(model.player.hasNext)
    }

    /// The end of a song plays the first song of the Queue that can play. The ones before it that wait for the Mac
    /// stay in the Queue for when it answers.
    func testQueueKeepsSongsThatWaitForTheMac() async throws {
        mac.answer(false)
        await model.player.play(songs[0], context: .album(id: songs[0].albumID))
        model.library.queueIDs = [copperSky.id, songs[7].id]
        model.player.engine.onEnd?()
        try await waitFor("Harbour Lights") { model.player.song?.id == songs[7].id }
        XCTAssertEqual(model.player.context, .queue)
        XCTAssertEqual(model.library.queueIDs, [copperSky.id, songs[7].id])
        model.player.engine.onEnd?()
        try await waitFor("the Queue to end") { model.library.queueIDs == [copperSky.id] }
    }

    func testTapOnASongThatWaitsForTheMac() async throws {
        mac.answer(false)
        let state = SongsState(model: model)
        model.face = .songs
        state.play(copperSky, fieldNotes)
        XCTAssertEqual(state.rowFailures[copperSky.id]?.pill, .notReachable)
        XCTAssertEqual(model.face, .songs, "the songs face stays")
        XCTAssertNotEqual(model.player.song?.id, copperSky.id)

        // Retry asks the Mac, which is still away.
        state.rowFailures[copperSky.id]?.retry?()
        XCTAssertTrue(state.checking.contains(copperSky.id))
        try await waitFor("the check") { !state.checking.contains(copperSky.id) }
        XCTAssertEqual(state.rowFailures[copperSky.id]?.pill, .notReachable)

        // A second tap asks again, and the Mac answers now.
        mac.reachable = true
        state.play(copperSky, fieldNotes)
        try await waitFor("Copper Sky to play") { model.player.song?.id == copperSky.id }
        XCTAssertNil(state.rowFailures[copperSky.id])
    }

    func testNotReachableGoesAwayWhenTheMacAnswers() {
        mac.answer(false)
        let state = SongsState(model: model)
        state.play(copperSky, fieldNotes)
        XCTAssertNotNil(state.rowFailures[copperSky.id])
        mac.answer(true)
        XCTAssertNil(state.rowFailures[copperSky.id])
    }

    func testAlbumPlaysFromItsFirstSongThatCanPlay() async throws {
        mac.kept = [wireless.id]
        mac.answer(false)
        let state = SongsState(model: model)
        let album = try XCTUnwrap(model.library.album(id: copperSky.albumID))
        state.playAlbum(album)
        try await waitFor("Wireless") { model.player.song?.id == wireless.id }
    }

    func testCarPlayDimsWhatWaitsForTheMac() async throws {
        mac.answer(false)
        let navigation = OffscreenCarPlayNavigation()
        let controller = CarPlayController(model: model, navigation: navigation)
        controller.start()
        defer { controller.invalidate() }

        func tile(_ title: String) -> CPListImageRowItemImageGridElement? {
            controller.home.sections.flatMap(\.items).compactMap { $0 as? CPListImageRowItem }.flatMap(\.elements)
                .compactMap { $0 as? CPListImageRowItemImageGridElement }.first { $0.title == title }
        }
        XCTAssertEqual(tile("Field Notes")?.isEnabled, false)
        XCTAssertEqual(tile("Low Tide")?.isEnabled, true)

        controller.showArtists()
        let artists = try XCTUnwrap(navigation.topTemplate as? CPListTemplate)
        XCTAssertEqual(artists.sections[0].items.compactMap { $0 as? CPListItem }.map(\.isEnabled), [true, true, false])
        navigation.popTemplate(animated: false, completion: nil)

        let album = try XCTUnwrap(model.library.album(id: copperSky.albumID))
        controller.showAlbum(album)
        let screen = try XCTUnwrap(navigation.topTemplate as? CPListTemplate)
        func enabled() -> [Bool] { screen.sections[0].items.compactMap { $0 as? CPListItem }.map(\.isEnabled) }
        XCTAssertEqual(enabled(), [false, false, false])

        // The Mac answers again, and its songs come back without leaving the screen.
        mac.answer(true)
        try await waitFor("the songs to come back") { enabled() == [true, true, true] }
        XCTAssertEqual(tile("Field Notes")?.isEnabled, true)
    }
}
