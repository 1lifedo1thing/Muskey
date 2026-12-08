@testable import Muskey
import XCTest

/// Vocals off: once the stems of the moment of the tap are there, the song fades out and plays again from that moment,
/// or from its beginning after a long press.
@MainActor
final class VocalsRestartTests: XCTestCase {
    var model: AppModel!
    var engine: MockEngine!

    override func setUp() async throws {
        model = MockServices.model(scenario: "idle")
        for song in MockServices.songs { model.player.memory.save(SongMemory(), for: song) }
        let song = MockServices.songs[0]
        await model.player.play(song, context: .album(id: song.albumID))
        engine = try XCTUnwrap(model.player.engine as? MockEngine)
    }

    private func waitFor(_ what: String, timeout: TimeInterval = 6, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testArrivedStemsFadeOutAndPlayFromTheTap() async throws {
        model.player.seek(to: 40)
        model.player.toggleVocals()
        engine.stemsArrivedAt = 30
        model.player.refresh()
        XCTAssertTrue(model.player.startingOver)
        try await Task.sleep(for: .seconds(1))
        XCTAssertLessThan(engine.outputVolume, 0.6, "the song fades out")
        XCTAssertGreaterThan(model.player.time, 39)
        try await waitFor("the restart") { !model.player.startingOver }
        XCTAssertEqual(model.player.time, 30, accuracy: 0.5)
        XCTAssertTrue(model.player.isPlaying)
        XCTAssertEqual(engine.outputVolume, 1)
        XCTAssertNil(engine.stemsArrivedAt)
    }

    func testLongPressWaitsForEveryStemAndPlaysFromTheBeginning() async throws {
        model.player.seek(to: 40)
        model.player.vocalsOffFromBeginning()
        XCTAssertTrue(model.player.vocalsOff)
        XCTAssertTrue(model.player.restartsFromBeginning)
        // The first stems arrive while the rest are still separated: the song plays on with its vocals.
        engine.stemsArrivedAt = 40
        model.player.refresh()
        XCTAssertFalse(model.player.startingOver)
        try await waitFor("every stem") { model.player.stemsState == .ready }
        model.player.refresh()
        try await waitFor("the restart") { model.player.startingOver }
        try await waitFor("the start", timeout: 6) { !model.player.startingOver }
        XCTAssertLessThan(model.player.time, 1)
        XCTAssertTrue(model.player.isPlaying)
        XCTAssertFalse(model.player.restartsFromBeginning)
    }

    func testLongPressWithEveryStemThereStartsAtOnce() async throws {
        model.player.toggleVocals()
        try await waitFor("every stem") { model.player.stemsState == .ready }
        model.player.toggleVocals()
        model.player.seek(to: 50)
        model.player.vocalsOffFromBeginning()
        XCTAssertTrue(model.player.startingOver)
        try await waitFor("the start", timeout: 6) { !model.player.startingOver }
        XCTAssertLessThan(model.player.time, 1)
    }
}
