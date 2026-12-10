import XCTest

/// The layout of a wide iPad window: the lyrics or the tracks beside the record, the dock open without its handle, the
/// songs in a column beside Now Playing once the window is wide enough, and the keys of the Controls menu. They run
/// only on an iPad; on an iPhone they are skipped.
final class PadLayoutTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("The wide layout is for an iPad") }
    }

    override func tearDown() {
        if XCUIDevice.shared.orientation != .portrait { XCUIDevice.shared.orientation = .portrait }
    }

    private func launch(_ orientation: UIDeviceOrientation, _ arguments: [String] = []) {
        XCUIDevice.shared.orientation = orientation
        app = XCUIApplication.mock(["--scenario=playing", "--paused"] + arguments)
        app.launch()
        XCTAssertTrue(element("record").appears(within: 8))
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func waitFor(timeout: TimeInterval = 4, _ condition: () -> Bool, _ message: String = "") {
        XCTAssertTrue(poll(timeout, condition), message)
    }

    // MARK: Now Playing

    func testLyricsShowBesideTheRecordUpright() {
        launch(.portrait)
        let record = element("record").frame
        let lyrics = element("lyrics")
        XCTAssertTrue(lyrics.appears(within: 4))
        XCTAssertGreaterThan(lyrics.frame.minX, record.maxX, "the lyrics sit to the right of the record")
        XCTAssertTrue(element("title").exists)
        // Upright, the page still turns to the songs.
        XCTAssertTrue(element("songsButton").takesTouch)
    }

    func testTracksSwitchWithThePills() {
        launch(.portrait)
        element("panelTracks").tap()
        XCTAssertTrue(element("tracks").appears(within: 4))
        XCTAssertTrue(element("panelTracks").isSelected)
        // The record stays up beside the tracks.
        XCTAssertTrue(element("record").takesTouch)
        element("panelLyrics").tap()
        waitFor({ !self.element("tracks").takesTouch && self.element("lyrics").takesTouch })
    }

    func testDockIsOpenWithoutItsHandleUpright() {
        launch(.portrait)
        XCTAssertTrue(element("tempo").appears(within: 4))
        XCTAssertTrue(element("tempo").takesTouch)
        XCTAssertFalse(element("dockHandle").takesTouch)
    }

    // MARK: Columns

    func testSongsShowBesideNowPlayingSideways() {
        launch(.landscapeLeft)
        let songs = element("folder.iPhone")
        XCTAssertTrue(songs.appears(within: 4))
        XCTAssertTrue(songs.takesTouch)
        XCTAssertTrue(element("record").takesTouch)
        XCTAssertLessThan(songs.frame.maxX, element("record").frame.minX, "the songs sit to the left of the record")
        // Nothing turns the page, so neither the Songs button nor the mini player shows.
        XCTAssertFalse(element("songsButton").exists)
        XCTAssertFalse(element("miniPlayer").exists)
    }

    func testSongsKeepTheirFolderAcrossATurn() {
        launch(.landscapeLeft)
        element("folder.iPhone").tap()
        let back = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(back.appears(within: 4))
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(element("songsButton").appears(within: 4))
        element("songsButton").tap()
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.appears(within: 4), "the folder is still open")
        XCTAssertFalse(element("folder.iPhone").takesTouch)
    }

    func testRecordingScreenStaysOpenAcrossATurn() {
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.mock(["--scenario=songs", "--studio=paused", "--recording-screen"])
        app.launch()
        let clock = element("rec-clock")
        XCTAssertTrue(clock.appears(within: 8), "the recording screen opens beside the columns' layout")
        XCUIDevice.shared.orientation = .portrait
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(clock.exists, "the recording screen stays open while the page layout comes back")
    }

    // MARK: Keys

    func testSpaceAndArrowsPlayAndSeek() {
        launch(.landscapeLeft)
        let play = element("playButton")
        XCTAssertEqual(play.label, "Play")
        app.typeKey(XCUIKeyboardKey.space.rawValue, modifierFlags: [])
        waitFor({ play.label == "Pause" }, "Space plays")
        app.typeKey(XCUIKeyboardKey.space.rawValue, modifierFlags: [])
        waitFor({ play.label == "Play" }, "Space pauses")
        let start = elapsed()
        app.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        waitFor({ self.elapsed() >= start + 4.5 }, "→ goes forward 5 seconds")
        app.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        waitFor({ self.elapsed() < start + 1 }, "← goes back 5 seconds")
    }

    /// The elapsed time, from the waveform's value, in seconds.
    private func elapsed() -> Double {
        let value = element("waveform").value as? String ?? ""
        let parts = (value.split(separator: " ").first ?? "").split(separator: ":").compactMap { Double($0) }
        return parts.count == 2 ? parts[0] * 60 + parts[1] : -1
    }

    func testLyricsKeyFillsTheScreenWithTheLyrics() {
        launch(.portrait)
        app.typeKey("l", modifierFlags: [])
        XCTAssertTrue(element("closeLyrics").appears(within: 4), "L zooms into the full screen lyrics")
        app.typeKey("l", modifierFlags: [])
        XCTAssertTrue(element("closeLyrics").disappears(within: 4), "L again zooms back out")
        XCTAssertTrue(element("lyrics").takesTouch)
    }

    func testSpaceInTheSearchBarTypesASpace() {
        launch(.landscapeLeft, ["--search-open"])
        let search = element("search")
        XCTAssertTrue(search.appears(within: 4))
        search.tap()
        for key in ["a", XCUIKeyboardKey.space.rawValue, "b"] {
            app.typeKey(key, modifierFlags: [])
        }
        waitFor({ (search.value as? String) == "a b" }, "the search bar has the space")
        XCTAssertEqual(element("playButton").label, "Play", "the song stays paused")
    }
}

/// The search bar with each kind of keyboard on an iPad: the on-screen one, and the bar of shortcuts that shows instead
/// once a hardware keyboard types. The bar sits right above either, upright where the page turns and sideways beside
/// Now Playing. With `PAD_SHOTS` set, each case leaves a screenshot there.
final class PadKeyboardTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("The wide layout is for an iPad") }
    }

    override func tearDown() {
        if XCUIDevice.shared.orientation != .portrait { XCUIDevice.shared.orientation = .portrait }
    }

    func testSearchBarAboveTheKeyboardUpright() throws {
        try check(.portrait, name: "upright")
    }

    func testSearchBarAboveTheKeyboardSideways() throws {
        try check(.landscapeLeft, name: "sideways")
    }

    private func check(_ orientation: UIDeviceOrientation, name: String) throws {
        XCUIDevice.shared.orientation = orientation
        app = XCUIApplication.mock(["--scenario=songs", "--search-open", "--paused"])
        app.launch()
        let search = app.descendants(matching: .any)["search"].firstMatch
        XCTAssertTrue(search.appears(within: 6))
        search.tap()
        let window = app.windows.firstMatch.frame

        // The on-screen keyboard.
        let keyboard = app.keyboards.firstMatch
        if keyboard.appears(within: 3) {
            XCTAssertTrue(poll(3) { abs(search.frame.maxY - keyboard.frame.minY) < 80 }, "right above the keyboard: \(search.frame) \(keyboard.frame)")
            try shot("keyboard-\(name)")
        }

        // A hardware keyboard types. With one connected, the bar of shortcuts shows instead of the on-screen keyboard.
        app.typeKey("a", modifierFlags: [])
        XCTAssertTrue(poll(4) { (search.value as? String) == "a" })
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        try shot("hardware-\(name)")
        let frame = search.frame
        XCTAssertTrue(search.isHittable)
        XCTAssertLessThan(frame.maxY, window.height, "on the screen: \(frame)")
        if keyboard.exists {
            XCTAssertLessThan(abs(frame.maxY - keyboard.frame.minY), 80, "right above the keyboard: \(frame) \(keyboard.frame)")
        } else {
            // Only the bar of shortcuts is left, under 80 points tall.
            XCTAssertGreaterThan(frame.maxY, window.height - 160, "right above the bar of shortcuts: \(frame)")
        }
    }

    private func shot(_ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["PAD_SHOTS"] else { return }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }
}

/// Screenshots of any screen in any orientation, for comparing layouts by eye. It runs only when `PAD_SHOTS` names a
/// folder and `PAD_PLAN` lists the shots, as `name|portrait|--scenario=lyrics --paused;name2|landscape|…` (passed
/// with the `TEST_RUNNER_` prefix to `xcodebuild test-without-building`). Shots of a landscape screen come in the
/// portrait frame with an orientation tag, which some viewers ignore.
final class PadShots: XCTestCase {
    func testShots() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let dir = environment["PAD_SHOTS"], let plan = environment["PAD_PLAN"] else {
            throw XCTSkip("PAD_SHOTS and PAD_PLAN are not set")
        }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let wait = environment["PAD_WAIT"].flatMap(Double.init) ?? 3
        for entry in plan.split(separator: ";") {
            let parts = entry.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2 else { continue }
            let arguments = parts.count > 2 ? parts[2].split(separator: " ").map(String.init) : []
            XCUIDevice.shared.orientation = parts[1] == "landscape" ? .landscapeLeft : .portrait
            let app = XCUIApplication.mock(arguments)
            app.launch()
            RunLoop.current.run(until: Date().addingTimeInterval(wait))
            let png = XCUIScreen.main.screenshot().pngRepresentation
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(parts[0]).png"))
            app.terminate()
        }
        XCUIDevice.shared.orientation = .portrait
    }
}
