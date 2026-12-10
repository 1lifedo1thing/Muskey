import XCTest

/// The Album view setting: the grid and the vinyl cabinet in every album order, and Automatic, which shows the grid in
/// A–Z and the vinyl cabinet in Smart and Random.
final class SongsAlbumViewTests: SongsFaceTestCase {

    /// The album tiles of the grid that show.
    private var gridShows: Bool {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'album-tile.'")).allElementsBoundByIndex.contains { $0.isHittable }
    }

    /// Picks an order from the menu of the grid's first heading, or of the glass controls over the vinyl cabinet.
    private func pickOrder(_ title: String, cabinet: Bool) {
        if cabinet { tapControl("albums-order") } else { reveal(app.buttons["albums-order"], up: false).tap() }
        let item = app.buttons[title]
        XCTAssertTrue(item.appears(within: 3), "no \(title) in the order menu")
        item.tap()
        _ = app.buttons[title].disappears(within: 2)
    }

    func testGridInEveryOrder() {
        launch("library", ["--albums=30", "--album-view=grid"])
        waitForProbe("view=grid")
        XCTAssertTrue(poll(3) { self.gridShows })
        XCTAssertFalse(sleeveFlow.exists)
        XCTAssertFalse(app.buttons["albums-shuffle"].exists)
        shot("album-view-grid-az")

        for (title, shuffle) in [("Random", "Shuffle albums"), ("Smart", "Smart shuffle")] {
            pickOrder(title, cabinet: false)
            XCTAssertEqual(reveal(app.buttons["albums-order"], up: false).value as? String, title)
            // One Albums section in the order of the draw, with its shuffle button on the heading.
            XCTAssertFalse(sleeveFlow.exists, "the vinyl cabinet showed in \(title)")
            XCTAssertTrue(poll(3) { self.gridShows }, "no grid in \(title)")
            XCTAssertTrue(app.staticTexts["Albums"].exists, "letter headings in \(title)")
            let button = app.buttons["albums-shuffle"]
            XCTAssertTrue(button.exists)
            XCTAssertEqual(button.label, shuffle)
            shot("album-view-grid-\(title.lowercased())")
        }
    }

    func testCabinetInEveryOrder() {
        launch("library", ["--albums=30", "--album-view=cabinet"])
        waitForProbe("view=cabinet")
        // A–Z riffles too, from the first artist, and has no shuffle to offer.
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        XCTAssertFalse(gridShows)
        XCTAssertEqual(flowPlace(flowValue())?.index, 1)
        openControls()
        XCTAssertEqual(app.buttons["albums-order"].value as? String, "A–Z")
        XCTAssertFalse(app.buttons["albums-shuffle"].exists)
        shot("album-view-cabinet-az")
        closeControls()

        for title in ["Random", "Smart"] {
            pickOrder(title, cabinet: true)
            XCTAssertTrue(sleeveFlow.appears(within: 3), "no vinyl cabinet in \(title)")
            XCTAssertFalse(gridShows)
            openControls()
            XCTAssertEqual(app.buttons["albums-order"].value as? String, title)
            XCTAssertTrue(app.buttons["albums-shuffle"].exists)
            closeControls()
        }
    }

    /// Automatic follows the order, and the tiles in Settings switch the view of the same order.
    func testSettingsTilesSwitchTheView() {
        launch("library", ["--albums=30", "--album-order=random"])
        waitForProbe("view=automatic")
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        openSettings()
        let grid = reveal(app.buttons["album-view-tile.grid"])
        XCTAssertTrue(app.buttons["album-view-tile.automatic"].isSelected)
        XCTAssertEqual(app.staticTexts["album-view-line"].label, "Grid in A–Z, vinyl cabinet in Smart and Random")
        shot("settings-album-view")
        grid.tap()
        XCTAssertTrue(poll(2) { grid.isSelected })
        XCTAssertEqual(app.staticTexts["album-view-line"].label, "Grid in every order")
        app.buttons["Close"].tap()
        waitForProbe("view=grid")
        XCTAssertTrue(sleeveFlow.disappears(within: 3))
        XCTAssertTrue(poll(3) { self.gridShows })
        XCTAssertEqual(reveal(app.buttons["albums-order"], up: false).value as? String, "Random")
    }
}

/// Settings > Mac songs and Settings > Help: Setup's topics and the gestures.
final class SongsHelpTests: SongsFaceTestCase {

    func testStreamHidesTheCopySizeLimit() {
        launch("library")
        openSettings()
        let picker = app.segmentedControls["mac-songs-picker"]
        XCTAssertTrue(picker.appears(within: 3))
        XCTAssertTrue(app.buttons["size-limit"].exists || app.descendants(matching: .any)["size-limit"].exists)
        picker.buttons["Stream"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["size-limit"].disappears(within: 2))
        shot("settings-mac-songs-stream")
        app.buttons["Close"].tap()
        waitForProbe("playback=stream")
    }

    func testHelpHasSetupAndGestures() {
        launch("library")
        openSettings()
        reveal(app.descendants(matching: .any)["help-gestures-row"])
        shot("settings-help")
        app.descendants(matching: .any)["help-setup-row"].tap()
        XCTAssertTrue(app.navigationBars["Setup"].appears(within: 3))
        XCTAssertTrue(app.buttons["setup-pair"].exists)
        XCTAssertTrue(app.buttons["setup-choose-folder"].exists)
        XCTAssertEqual(app.descendants(matching: .any)["setup-paired"].label, "Paired with Studio Mac")
        shot("help-setup")
        reveal(app.segmentedControls["mac-songs-picker"])
        shot("help-setup-bottom")
        app.navigationBars["Setup"].buttons.element(boundBy: 0).tap()
        let gestures = app.descendants(matching: .any)["help-gestures-row"]
        XCTAssertTrue(gestures.appears(within: 3))
        gestures.tap()
        XCTAssertTrue(app.navigationBars["Gestures"].appears(within: 3))
        XCTAssertTrue(app.descendants(matching: .any)["Repeat song on or off"].firstMatch.exists)
        shot("help-gestures-player")
        app.segmentedControls["gestures-face"].buttons["Songs"].tap()
        // The vinyl cabinet's lines come after the grid's, below the first screen.
        let riffle = app.descendants(matching: .any)["Riffle through the albums"].firstMatch
        var swipes = 0
        while !riffle.exists, swipes < 4 { app.swipeUp(velocity: .slow); swipes += 1 }
        XCTAssertTrue(riffle.appears(within: 2))
        shot("help-gestures-songs")
    }
}

/// Setup on the first launch: Skip, and the pages for an iPhone without a Mac and with one.
final class SetupTests: SongsFaceTestCase {

    private func launchSetup(_ extra: [String] = []) {
        app = XCUIApplication.mock(["--scenario=songs", "--setup", "--no-mac"] + extra)
        app.launch()
        XCTAssertTrue(app.staticTexts["setup-title"].appears(within: 8), "Setup didn't show")
    }

    private var title: String { app.staticTexts["setup-title"].label }

    private func next() {
        app.buttons["setup-continue"].tap()
    }

    func testSkipEndsSetupForGood() {
        launchSetup()
        XCTAssertEqual(title, "Muskey on a Mac")
        XCTAssertEqual(app.buttons["setup-continue"].label, "Continue Without a Mac")
        XCTAssertEqual(app.descendants(matching: .any)["setup-dots"].label, "Step 1 of 3")
        shot("setup-mac")
        app.buttons["setup-skip"].tap()
        XCTAssertTrue(app.staticTexts["setup-title"].disappears(within: 4))
        XCTAssertTrue(controls.appears(within: 4))
        waitForProbe("setup=true")
    }

    /// Without a Mac: Songs has only the iPhone's folder, there's no Mac songs page, and the album view picked on the
    /// last page holds after Done.
    func testPagesWithoutAMac() {
        launchSetup()
        next()
        XCTAssertTrue(poll(3) { self.title == "Songs" })
        XCTAssertTrue(app.buttons["setup-choose-folder"].exists)
        XCTAssertTrue(app.buttons["setup-open-files"].exists)
        XCTAssertFalse(app.buttons["setup-sync"].exists)
        shot("setup-songs-phone")
        next()
        XCTAssertTrue(poll(3) { self.title == "Album view" })
        XCTAssertEqual(app.descendants(matching: .any)["setup-dots"].label, "Step 3 of 3")
        XCTAssertEqual(app.buttons["setup-continue"].label, "Done")
        app.buttons["album-view-tile.cabinet"].tap()
        XCTAssertTrue(poll(2) { self.app.staticTexts["setup-album-view-line"].label == "Vinyl cabinet in every order" })
        shot("setup-albums")
        // Back goes to the page before.
        app.buttons["setup-back"].tap()
        XCTAssertTrue(poll(3) { self.title == "Songs" })
        next()
        XCTAssertTrue(poll(3) { self.title == "Album view" })
        next()
        XCTAssertTrue(app.staticTexts["setup-title"].disappears(within: 4))
        waitForProbe("view=cabinet")
        waitForProbe("setup=true")
    }

    /// Pair a Mac opens the pairing sheet, and once a Mac is paired, Songs shows its Synced folder and the Mac songs
    /// page comes after it.
    func testPairingAddsTheMacPages() {
        launchSetup()
        app.buttons["setup-pair"].tap()
        let link = app.textFields["pairing-link"]
        XCTAssertTrue(link.appears(within: 5))
        link.tap()
        link.typeText("http://192.168.1.20:25471/pair/mock")
        app.buttons["Pair"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["paired"].appears(within: 5))
        app.buttons["Done"].tap()
        let paired = app.descendants(matching: .any)["setup-paired"]
        XCTAssertTrue(paired.appears(within: 4))
        XCTAssertEqual(paired.label, "Paired with Studio Mac")
        XCTAssertEqual(app.buttons["setup-continue"].label, "Continue")
        XCTAssertEqual(app.descendants(matching: .any)["setup-dots"].label, "Step 1 of 4")
        shot("setup-mac-paired")
        next()
        XCTAssertTrue(poll(3) { self.title == "Songs" })
        XCTAssertTrue(app.buttons["setup-sync"].exists)
        XCTAssertEqual(app.descendants(matching: .any)["setup-synced-folder"].label, "None")
        shot("setup-songs-mac")
        next()
        XCTAssertTrue(poll(3) { self.title == "Mac songs" })
        let stream = app.buttons["setup-mac-songs.stream"]
        XCTAssertFalse(stream.isSelected)
        XCTAssertTrue(app.buttons["setup-mac-songs.download"].isSelected)
        stream.tap()
        XCTAssertTrue(poll(2) { stream.isSelected })
        shot("setup-mac-songs")
        next()
        XCTAssertTrue(poll(3) { self.title == "Album view" })
        next()
        XCTAssertTrue(app.staticTexts["setup-title"].disappears(within: 4))
        waitForProbe("playback=stream")
        waitForProbe("mac=Studio Mac")
    }
}

/// The real app on an iPhone that no Mac was paired with: Setup shows, Skip ends it, and Pair a Mac in Settings opens
/// the pairing sheet. Bonjour browsing, which makes iOS ask for Local Network access, starts only with that sheet; the
/// MacLink lines of the simulator's log show it. It runs only with `TEST_RUNNER_MUSKEY_LIVE_SETUP=1`, on a new
/// simulator, and never pairs.
final class LiveSetupTests: XCTestCase {
    func testSkipThenPairFromSettings() throws {
        guard ProcessInfo.processInfo.environment["MUSKEY_LIVE_SETUP"] == "1" else { throw XCTSkip("set TEST_RUNNER_MUSKEY_LIVE_SETUP=1") }
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["setup-title"].waitForExistence(timeout: 15), "Setup didn't show")
        // Time for the log to show that browsing waits.
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        app.buttons["setup-skip"].tap()
        let controls = app.buttons["songs-controls"]
        XCTAssertTrue(controls.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        controls.tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let pair = app.buttons["Pair a Mac"]
        XCTAssertTrue(pair.waitForExistence(timeout: 3))
        pair.tap()
        XCTAssertTrue(app.navigationBars["Pair a Mac"].waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(3))
    }
}
