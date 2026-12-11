import XCTest

/// Add Album of a pasted link: the progress of each song, a slow song, an add that stops and goes on with Resume,
/// also after a launch, where the add runs, the album that the songs face turns to once it is added, and Play all of
/// the added album.
final class SongsAlbumAddTests: SongsFaceTestCase {
    private let album = "https://music.youtube.com/playlist?list=OLAK5uy_mock"

    private func row(_ title: String) -> XCUIElement { app.buttons["link-entry.\(title)"] }

    /// A short drag on the list puts the keyboard away, so that the rows under it show in a screenshot.
    private func hideKeyboard() {
        let list = app.collectionViews.firstMatch
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -30)), withVelocity: .slow, thenHoldForDuration: 0.1)
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 2)
    }

    private func startAdd() {
        paste(album)
        let add = app.buttons["link-add-album"]
        XCTAssertTrue(add.appears(within: 8))
        add.tap()
    }

    func testEachSongShowsWhereItGotTo() {
        launch("songs", ["--album-holds"])
        startAdd()
        let progress = app.descendants(matching: .any)["link-album-progress"]
        XCTAssertTrue(waitForLabel(progress, "3 of 6", timeout: 8), progress.label)
        XCTAssertTrue(waitForLabel(row("Motorway Hymn"), "42%"), row("Motorway Hymn").label)
        XCTAssertTrue(row("Slow Signal").label.contains("Added"), row("Slow Signal").label)
        XCTAssertTrue(row("Midnight Static").label.contains("Added"), row("Midnight Static").label)
        XCTAssertTrue(row("Empty Lanes").label.contains("Waiting"), row("Empty Lanes").label)
        XCTAssertEqual(app.staticTexts["link-album-place"].label, "Downloading on Studio Mac · safe to close Muskey")
        hideKeyboard()
        shot("album-add-songs")
    }

    func testASongWithoutProgressSaysSlow() {
        launch("songs", ["--album-slow"])
        startAdd()
        XCTAssertTrue(waitForLabel(row("Motorway Hymn"), "Slow · 42%", timeout: 8), row("Motorway Hymn").label)
        hideKeyboard()
        shot("album-add-slow")
    }

    func testTheLineSaysWhereTheAddRuns() {
        launch("songs", ["--mac-offline", "--album-holds", "--album-background"])
        startAdd()
        let place = app.staticTexts["link-album-place"]
        XCTAssertTrue(place.appears(within: 8))
        XCTAssertEqual(place.label, "Downloading on this iPhone · safe to switch apps")
        XCTAssertTrue(waitForLabel(app.descendants(matching: .any)["link-album-progress"], "3 of 6", timeout: 8))
        shot("album-add-iphone-background")
    }

    func testAStoppedAddGoesOnFromWhereItStopped() {
        launch("songs", ["--mac-offline", "--album-stops-once"])
        startAdd()
        let failure = app.descendants(matching: .any)["link-album-failure"]
        XCTAssertTrue(failure.appears(within: 10))
        XCTAssertEqual(failure.label, "Stopped at 3 of 6")
        // The song that it stopped during keeps the part that downloaded.
        XCTAssertTrue(row("Motorway Hymn").label.contains("42%"), row("Motorway Hymn").label)
        XCTAssertTrue(row("Tail Lights").label.contains("Added"), row("Tail Lights").label)
        XCTAssertFalse(app.staticTexts["link-album-place"].exists)
        let resume = app.buttons["link-album-resume"]
        XCTAssertTrue(resume.exists)
        shot("album-add-stopped")
        resume.tap()
        // The songs that were added stay added, rather than the count starting again from 0.
        let progress = app.descendants(matching: .any)["link-album-progress"]
        XCTAssertTrue(progress.appears(within: 3))
        XCTAssertTrue(progress.label.contains("3 of 6") || progress.label.contains("4 of 6"), progress.label)
        waitForProbe("query=|open=Night Drive", timeout: 12)
    }

    func testAMacThatGoesAwayStopsTheAddUntilResume() {
        launch("songs", ["--album-stops-once"])
        startAdd()
        let failure = app.descendants(matching: .any)["link-album-failure"]
        XCTAssertTrue(failure.appears(within: 10))
        XCTAssertEqual(failure.label, "Stopped at 3 of 6")
        app.buttons["link-album-resume"].tap()
        waitForProbe("query=|open=Night Drive", timeout: 12)
    }

    func testAnAddThatStoppedWhenMuskeyQuitShowsOnSearch() {
        launch("songs", ["--album-kept=stopped"])
        XCTAssertTrue(app.descendants(matching: .any)["controls-badge"].appears(within: 4))
        shot("album-add-reminder-closed")
        controls.tap()
        let search = app.buttons["songs-search"]
        XCTAssertTrue(search.appears(within: 3))
        XCTAssertTrue(app.descendants(matching: .any)["search-badge"].exists)
        XCTAssertEqual(search.value as? String, "Stopped at 3 of 6")
        shot("album-add-reminder-open")
        search.tap()
        // Search brings the link back, with the add's control where it stopped.
        let failure = app.descendants(matching: .any)["link-album-failure"]
        XCTAssertTrue(failure.appears(within: 8))
        XCTAssertEqual(failure.label, "Stopped at 3 of 6")
        XCTAssertTrue(row("Motorway Hymn").label.contains("42%"), row("Motorway Hymn").label)
        shot("album-add-reminder-link")
        app.buttons["link-album-resume"].tap()
        waitForProbe("query=|open=Night Drive", timeout: 12)
    }

    func testAnAddThatTheMacRunsIsFollowedAfterALaunch() {
        launch("songs", ["--album-kept=mac"])
        // Nothing is in the search bar, so the songs face turns to the album once the Mac added it.
        waitForProbe("query=|open=Night Drive", timeout: 12)
        XCTAssertFalse(app.descendants(matching: .any)["controls-badge"].exists)
    }

    func testTheAddedAlbumComesToTheFrontOfTheCabinet() {
        launch("songs", ["--album-view=cabinet"])
        startAdd()
        waitForProbe("query=|open=|front=Night Drive", timeout: 12)
        // The front sleeve is set as the riffle starts, which then takes a moment to come to rest.
        Thread.sleep(forTimeInterval: 1.5)
        shot("album-add-cabinet")
    }

    func testTheAddedAlbumComesFirstInSmartOrder() {
        launch("songs", ["--album-view=cabinet", "--album-order=smart"])
        startAdd()
        waitForProbe("query=|open=|front=Night Drive", timeout: 12)
    }

    func testTheAddedAlbumOpensInTheGrid() {
        launch("songs", ["--album-view=grid"])
        startAdd()
        waitForProbe("query=|open=Night Drive", timeout: 12)
        shot("album-add-grid")
    }

    /// The songs of the album that was just added play from the library: Play all starts the first one at once,
    /// without downloading it again.
    func testPlayAllAfterTheAddPlaysAtOnce() {
        launch("songs")
        startAdd()
        waitForProbe("query=|open=Night Drive", timeout: 12)
        paste(album)
        let all = app.buttons["link-play-all"]
        XCTAssertTrue(all.appears(within: 8))
        XCTAssertTrue(row("Slow Signal").label.contains("Added") || row("Slow Signal").label.contains("In library"), row("Slow Signal").label)
        all.tap()
        XCTAssertFalse(app.descendants(matching: .any)["link-progress"].appears(within: 1))
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Slow Signal|context=single")
    }
}
