import XCTest

/// Lock key under the record, and Lock tempo and Lock instruments in the dock: each turns on and off, and the next
/// song plays with the locked key, tempo and instruments.
final class PlayerKeepTests: PlayerFaceTestCase {

    /// Lock key shows only while the key is changed, and while it is on, so it can be turned off in the song's key.
    func testKeepKeyShowsWhileTheKeyIsChanged() {
        launch()
        let ring = element("ring")
        waitFor { self.value("ring") == "E major, 0" }
        XCTAssertFalse(element("keepKey").exists)
        point(on: ring, slot: 1).tap()
        waitFor { self.value("ring").hasPrefix("B major") }
        let keep = element("keepKey")
        XCTAssertTrue(keep.appears(within: 4))
        XCTAssertEqual(keep.label, "Lock key")
        waitFor { self.value("keepKey") == "Off" }
        keep.tap()
        waitFor { self.value("keepKey") == "On" }
        element("resetKey").tap()
        waitFor { self.value("ring") == "E major, 0" }
        XCTAssertEqual(value("keepKey"), "On")
        keep.tap()
        XCTAssertTrue(keep.disappears(within: 4))
    }

    func testKeptKeyMovesTheNextSong() {
        launch()
        let ring = element("ring")
        waitFor { self.value("ring") == "E major, 0" }
        point(on: ring, slot: 1).tap()
        waitFor { self.value("ring").hasPrefix("B major") }
        element("keepKey").tap()
        waitFor { self.value("keepKey") == "On" }
        // Salt and Cedar is in C♯ minor, and plays in G♯ minor, the relative of B major.
        element("title").swipeLeft()
        waitFor { self.element("title").label.contains("Salt and Cedar") }
        waitFor { self.value("ring").hasPrefix("G♯ minor") }
        XCTAssertEqual(value("keepKey"), "On")
    }

    func testKeptTempoAndInstrumentsCarryToTheNextSongs() {
        launch("--scenario=dock", "--skip-buttons=songs")
        XCTAssertTrue(element("tempo").appears(within: 3))
        waitFor { self.value("tempo") == "96 BPM, 1x" }
        element("tempo-5").tap()
        waitFor { abs(self.speed() - 0.95) < 0.001 }
        element("stem-drums").tap()
        waitFor { self.value("stem-drums") == "0%" }
        XCTAssertEqual(value("keepTempo"), "Off")
        XCTAssertEqual(value("keepInstruments"), "Off")
        element("keepTempo").tap()
        element("keepInstruments").tap()
        waitFor { self.value("keepTempo") == "On" && self.value("keepInstruments") == "On" }

        element("nextSong").tap()
        XCTAssertTrue(app.staticTexts["Salt and Cedar"].appears(within: 4))
        waitFor { self.value("tempo").hasPrefix("99 BPM") }
        XCTAssertEqual(speed(), 0.95, accuracy: 0.001)
        XCTAssertEqual(value("stem-drums"), "0%")

        // With Lock Tempo off, the next song plays at its own tempo, and still without the drums.
        element("keepTempo").tap()
        waitFor { self.value("keepTempo") == "Off" }
        element("nextSong").tap()
        XCTAssertTrue(app.staticTexts["Northbound"].appears(within: 4))
        waitFor { self.value("tempo") == "120 BPM, 1x" }
        XCTAssertEqual(value("stem-drums"), "0%")
        XCTAssertEqual(value("keepInstruments"), "On")
    }
}
