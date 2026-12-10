@testable import Muskey
import XCTest

/// Lock Key, Lock Tempo and Lock Instruments: the next songs get the kept changes, which win over a song's memory
/// without being saved as its own, and a kept key waits until the next song's key is known.
@MainActor
final class KeepTests: XCTestCase {
    var model: AppModel!
    var player: Player { model.player }
    let songs = MockServices.songs

    override func setUp() async throws {
        model = MockServices.model(scenario: "idle")
        await player.play(songs[0], context: .album(id: songs[0].albumID))
    }

    private func waitFor(_ what: String, timeout: TimeInterval = 4, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testShiftToAKeptKeyGoesToTheRelativeKeyInTheOtherMode() throws {
        let a = try XCTUnwrap(MusicKey("A")), cMinor = try XCTUnwrap(MusicKey("Cm")), cSharpMinor = try XCTUnwrap(MusicKey("C#m"))
        XCTAssertEqual(a.shift(to: cMinor), -6, "A major to E♭ major, the relative of C minor")
        XCTAssertEqual(cSharpMinor.shift(to: cMinor), -1)
        XCTAssertEqual(cMinor.shift(to: try XCTUnwrap(MusicKey("G"))), 4, "C minor to E minor, the relative of G major")
        XCTAssertEqual(cMinor.shift(to: cMinor), 0)
    }

    func testLockKeyShowsWhileTheKeyIsChangedOrLocked() {
        XCTAssertNotNil(player.shiftedKey, "the song's key is known")
        XCTAssertFalse(player.canKeepKey, "the song plays in its own key")
        player.setSemitones(2)
        XCTAssertTrue(player.canKeepKey)
        player.toggleKeepKey()
        player.resetKey()
        XCTAssertTrue(player.canKeepKey, "the lock is on, so it can be turned off")
        player.toggleKeepKey()
        XCTAssertFalse(player.canKeepKey)
    }

    func testWithoutKeepTheNextSongPlaysAsItsMemorySays() async throws {
        player.setSpeed(0.9)
        player.setVolume(0, of: .vocals)
        player.setSemitones(2)
        await player.play(songs[1], context: .album(id: songs[1].albumID))
        XCTAssertEqual(player.speed, 1)
        XCTAssertEqual(player.volumes[.vocals], 1)
        XCTAssertEqual(player.semitones, 0)
    }

    func testKeptTempoAndInstrumentsCarryToTheNextSongs() async throws {
        player.setSpeed(0.9)
        player.setVolume(0, of: .vocals)
        player.setVolume(0.6, of: .bass)
        player.toggleKeepTempo()
        player.toggleKeepInstruments()
        XCTAssertTrue(player.keepTempo)
        XCTAssertTrue(player.keepInstruments)
        for song in songs[1 ... 2] {
            await player.play(song, context: .album(id: song.albumID))
            XCTAssertEqual(player.speed, 0.9, "\(song.title) plays at the kept tempo")
            XCTAssertEqual(player.volumes[.vocals], 0, "\(song.title) plays without the vocals")
            XCTAssertEqual(player.volumes[.bass] ?? 1, 0.6, accuracy: 0.001)
            XCTAssertEqual(player.semitones, 0, "the key isn't kept")
            XCTAssertNotEqual(player.stemsState, .none, "\(song.title) is separated, so its vocals can be muted")
            let engine = try XCTUnwrap(player.engine as? MockEngine)
            XCTAssertEqual(engine.speed, 0.9, accuracy: 0.001, "the engine plays at the kept tempo")
        }
    }

    func testAChangeWhileKeptIsWhatTheNextSongsGet() async throws {
        player.toggleKeepTempo()
        player.setSpeed(0.8)
        XCTAssertEqual(player.keptSpeed, 0.8)
        player.toggleKeepInstruments()
        player.setVolume(0, of: .drums)
        XCTAssertEqual(player.keptVolumes?[.drums], 0)
        await player.play(songs[1], context: .album(id: songs[1].albumID))
        XCTAssertEqual(player.speed, 0.8)
        XCTAssertEqual(player.volumes[.drums], 0)
    }

    func testTurningKeepOffLetsTheNextSongPlayAsItsMemorySays() async throws {
        player.setSpeed(0.9)
        player.toggleKeepTempo()
        player.toggleKeepTempo()
        XCTAssertFalse(player.keepTempo)
        await player.play(songs[1], context: .album(id: songs[1].albumID))
        XCTAssertEqual(player.speed, 1)
    }

    func testKeptValuesWinOverMemoryWithoutOverwritingIt() async throws {
        let next = songs[1]
        player.memory.save(SongMemory(semitones: 2, speed: 1.1, volumes: [Stem.piano.rawValue: 0.5]), for: next)
        player.setSpeed(0.9)
        player.setVolume(0, of: .vocals)
        player.toggleKeepTempo()
        player.toggleKeepInstruments()
        await player.play(next, context: .album(id: next.albumID))
        XCTAssertEqual(player.speed, 0.9, "the kept tempo wins over the song's memory")
        XCTAssertEqual(player.volumes[.vocals], 0)
        XCTAssertEqual(player.volumes[.piano], 1, "the kept instruments replace the remembered ones")
        XCTAssertEqual(player.semitones, 2, "the key isn't kept, so it comes from the memory")
        // A change of the key on this song is saved, and the kept tempo and instruments stay out of its memory.
        player.setSemitones(3)
        try await waitFor("the memory") { player.memory[next]?.semitones == 3 }
        let saved = try XCTUnwrap(player.memory[next])
        XCTAssertEqual(saved.speed, 1.1, "the kept tempo isn't saved as the song's own")
        XCTAssertEqual(saved.volumes[Stem.piano.rawValue], 0.5)
        XCTAssertNil(saved.volumes[Stem.vocals.rawValue], "the kept instruments aren't saved as the song's own")
    }

    func testAChangeOnTheSongIsSavedWhileKept() async throws {
        let next = songs[1]
        player.setSpeed(0.9)
        player.toggleKeepTempo()
        await player.play(next, context: .album(id: next.albumID))
        player.setSpeed(0.85)
        try await waitFor("the memory") { player.memory[next] != nil }
        XCTAssertEqual(player.memory[next]?.speed, 0.85, "a tempo changed on the song is the song's own")
    }

    func testKeptKeyMovesTheNextSongs() async throws {
        // Paper Lanterns is in E, and a semitone down it plays in E♭.
        player.setSemitones(-1)
        player.toggleKeepKey()
        XCTAssertEqual(player.keptKey, MusicKey("Eb"))
        // Northbound is in A: a tritone away, it goes down 6 semitones to E♭.
        await player.play(songs[2], context: .album(id: songs[2].albumID))
        XCTAssertEqual(player.semitones, -6)
        XCTAssertEqual(player.shiftedKey, MusicKey("Eb"))
        XCTAssertFalse(player.keyPending)
        // Salt and Cedar is in C♯ minor, and goes to C minor, the relative of E♭ major.
        await player.play(songs[1], context: .album(id: songs[1].albumID))
        XCTAssertEqual(player.semitones, -1)
        let engine = try XCTUnwrap(player.engine as? MockEngine)
        XCTAssertEqual(engine.semitones, -1)
    }

    func testKeptKeyWaitsForAnUnknownKey() async throws {
        player.setSemitones(-1)
        player.toggleKeepKey()
        var unknown = songs[2]
        unknown.key = nil
        await player.play(unknown, context: .album(id: unknown.albumID))
        XCTAssertTrue(player.keyPending, "the song waits for its key")
        XCTAssertEqual(player.semitones, 0, "and plays in its own key until then")
        var found = unknown
        found.key = "A"
        player.songChanged(found)
        XCTAssertFalse(player.keyPending)
        XCTAssertEqual(player.semitones, -6, "the key that was found moves it to E♭")
        let engine = try XCTUnwrap(player.engine as? MockEngine)
        XCTAssertEqual(engine.semitones, -6)
    }

    func testAKeyChangedByHandWhileKeptBecomesTheKeptKey() async throws {
        player.toggleKeepKey()
        XCTAssertEqual(player.keptKey, MusicKey("E"))
        player.setSemitones(2)
        XCTAssertEqual(player.keptKey, MusicKey("F#"))
        await player.play(songs[2], context: .album(id: songs[2].albumID))
        XCTAssertEqual(player.shiftedKey, MusicKey("F#"), "A goes to F♯")
    }

    func testTheMacsKeyAndTempoDontReplaceKeptOnes() async throws {
        player.setSpeed(0.9)
        player.toggleKeepTempo()
        player.toggleKeepKey()
        player.adoptRemote(semitones: 4, speed: 1.2)
        XCTAssertEqual(player.speed, 0.9)
        XCTAssertEqual(player.semitones, 0)
    }
}
