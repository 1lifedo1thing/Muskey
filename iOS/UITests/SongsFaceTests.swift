import XCTest

/// The songs face, Settings and Pair a Mac with mocks. A test reads what plays from the face's probe, a tiny element
/// that only mock launches have. With `TEST_RUNNER_SONGS_SHOTS=<folder>`, each state is saved there as a PNG.
///
/// The tests are split into classes by the part of the face that they cover, since parallel testing gives each
/// simulator a whole class at a time. The helpers live in this base class, which has no tests of its own.
class SongsFaceTestCase: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() {
        // A test that turned the simulator sideways leaves it upright for the next one.
        if XCUIDevice.shared.orientation != .portrait { XCUIDevice.shared.orientation = .portrait }
    }

    // MARK: Helpers

    func launch(_ scenario: String, _ extra: [String] = []) {
        app = XCUIApplication.mock(["--scenario=\(scenario)"] + extra)
        app.launch()
        XCTAssertTrue(controls.appears(within: 8))
        // Scenarios with nothing playing open on the player face. Right after launch the glass button can exist before
        // it takes a touch, so the Songs button is only tapped once the player face shows.
        if poll(3, { self.songsFaceUp || self.songsButtonHittable }), !songsFaceUp {
            app.buttons["Songs"].tap()
            _ = poll(3) { self.songsFaceUp }
        }
    }

    /// The glass button at the bottom right of the songs face, which opens its controls.
    var controls: XCUIElement { app.buttons["songs-controls"] }

    /// Closes the open glass controls with the glass button, which sits at the bottom right of the frame that it
    /// reports while they are open.
    func closeControls() {
        controls.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -24, dy: -24)).tap()
        XCTAssertTrue(app.buttons["songs-search"].disappears(within: 3))
    }

    func openControls() {
        guard !app.buttons["songs-search"].exists else { return }
        controls.tap()
        XCTAssertTrue(app.buttons["songs-search"].appears(within: 3))
    }

    /// Taps one of the glass controls: `songs-search`, `songs-record`, `Settings`, `albums-order` or `albums-shuffle`.
    func tapControl(_ id: String) {
        openControls()
        let button = app.buttons[id]
        XCTAssertTrue(button.appears(within: 3), "no \(id) in the glass controls")
        button.tap()
    }

    /// The search bar at the bottom, opened from the glass controls unless it shows.
    @discardableResult
    func openSearch() -> XCUIElement {
        let search = app.textFields["search"]
        if !search.exists { tapControl("songs-search") }
        XCTAssertTrue(search.appears(within: 3))
        return search
    }

    /// The songs face is up: its glass button shows, or its search bar while that is open.
    var songsFaceUp: Bool {
        [controls, app.textFields["search"]].contains(where: \.takesTouch)
    }

    var probe: String { app.staticTexts["probe"].label }

    func waitForProbe(_ text: String, timeout: TimeInterval = 6, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if app.staticTexts["probe"].exists, probe.contains(text) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail("probe never had \(text): \(app.staticTexts["probe"].exists ? probe : "no probe")", file: file, line: line)
    }

    func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let dir = ProcessInfo.processInfo.environment["SONGS_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "device"
        let look = ProcessInfo.processInfo.environment["SONGS_LOOK"] ?? "light"
        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(device)-\(look)-\(name).png".replacingOccurrences(of: " ", with: "_")))
    }

    /// Scrolls the songs list until an element shows.
    @discardableResult
    func reveal(_ element: XCUIElement, up: Bool = true, tries: Int = 8) -> XCUIElement {
        var n = 0
        while !(element.exists && element.isHittable), n < tries {
            let list = app.collectionViews.firstMatch
            up ? list.swipeUp(velocity: .slow) : list.swipeDown(velocity: .slow)
            n += 1
        }
        XCTAssertTrue(element.exists, "\(element) never showed")
        if n > 0 { settle(element) }
        return element
    }

    /// Opens an album's songs under its row with a long press on its sleeve, since a tap plays the album.
    @discardableResult
    func openAlbum(_ title: String, tries: Int = 8) -> XCUIElement {
        let tile = reveal(app.buttons["album-tile.\(title)"], tries: tries)
        // A sleeve that the swipes left at the bottom edge, under the mini player, is dragged up into full view.
        let list = app.collectionViews.firstMatch
        var drags = 0
        while tile.frame.maxY > list.frame.maxY - 140, drags < 4 {
            let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.7))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -220)), withVelocity: .slow, thenHoldForDuration: 0.2)
            settle(tile)
            drags += 1
        }
        tile.press(forDuration: 0.7)
        return tile
    }

    /// Waits until an element stays in one place. A tap that lands while the list still coasts from a swipe only
    /// stops the scroll.
    func settle(_ element: XCUIElement) {
        var last = element.frame
        for _ in 0 ..< 12 {
            Thread.sleep(forTimeInterval: 0.15)
            let now = element.frame
            if now == last { return }
            last = now
        }
    }

    /// Taps a switch until its value changes, at most three times.
    func flip(_ toggle: XCUIElement) {
        let before = toggle.value as? String ?? ""
        for _ in 0 ..< 3 {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            if poll(1.5, { toggle.value as? String ?? "" != before }) { return }
            // On a small iPhone the last row can sit over the home indicator, where the system takes the tap.
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
            settle(toggle)
        }
        XCTFail("\(toggle) never changed from \(before)")
    }

    func backToSongs() {
        let songs = app.buttons["Songs"]
        XCTAssertTrue(songs.appears(within: 5))
        songs.tap()
        // Mid-turn, the button has no point to tap and asking whether it is hittable fails the test. The tests turn
        // animations off, so the page has turned by the time the tap returns.
        XCTAssertTrue(poll(5) { !self.songsButtonHittable }, "the Songs button still shows")
        // A folder that was open stays open, so the search bar of the top level isn't always there, but the glass
        // button shows over every folder.
        _ = poll(2) { self.songsFaceUp }
    }

    /// Waits until an element's label has some text, like a red pill inside a row's button.
    func waitForLabel(_ element: XCUIElement, _ text: String, timeout: TimeInterval = 6) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, element.label.contains(text) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return false
    }

    var songsButtonHittable: Bool {
        app.buttons["Songs"].takesTouch
    }

    /// Waits for the player face: the songs face is gone and the player's Songs button takes a touch.
    func onPlayerFace() -> Bool {
        poll(4.7) { !self.songsFaceUp && self.songsButtonHittable }
    }

    func swipeAndTap(_ row: XCUIElement, right: Bool, action: String) {
        right ? row.swipeRight() : row.swipeLeft()
        let button = app.buttons[action]
        if button.appears(within: 1.5), button.isHittable { button.tap() }
    }

    func openSettings() {
        tapControl("Settings")
        XCTAssertTrue(app.navigationBars["Settings"].appears(within: 5))
    }
}

// MARK: Playing from each list

/// Playing from an album, an artist, Recents and a folder, and the orders of the albums.
final class SongsPlayTests: SongsFaceTestCase {

    func testPlayFromAlbum() {
        launch("songs")
        openAlbum("Low Tide")
        let row = reveal(app.buttons["album.Northbound"])
        shot("album-open")
        row.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Northbound|context=album:ada vale")
    }

    func testPlayFromArtist() {
        launch("songs")
        // The artist's name heads the songs of an open album, and a tap on it plays the artist.
        openAlbum("Quiet Engines")
        reveal(app.buttons["artist-play.Mira Os"]).tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Harbour Lights|context=artist:Mira Os")
    }

    func testPlayFromRecents() {
        launch("library")
        shot("library-top")
        reveal(app.buttons["recent.Harbour Lights"]).tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Harbour Lights|context=recents")
    }

    func testPlayFromFolder() {
        launch("library")
        reveal(app.buttons["folder.iPhone"]).tap()
        let row = app.buttons["folder.Night Ferry"]
        XCTAssertTrue(row.appears(within: 5))
        shot("folder-iphone")
        row.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Night Ferry|context=folder:local:Mira Os/Quiet Engines")
    }

    /// The album tiles that show, in reading order.
    private func shownAlbums() -> [String] {
        let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'album-tile.'")).allElementsBoundByIndex
        return tiles.filter { $0.isHittable }
            .sorted { ($0.frame.minY.rounded(), $0.frame.minX) < ($1.frame.minY.rounded(), $1.frame.minX) }
            .map(\.identifier)
    }

    /// The albums' order as CarPlay has it: A–Z by default, Smart and Random from the menu on the first heading, and
    /// a shuffle button in those two that draws another order.
    func testAlbumOrders() {
        launch("library", ["--albums=30"])
        let order = reveal(app.buttons["albums-order"])
        XCTAssertEqual(order.value as? String, "A–Z")
        XCTAssertFalse(app.buttons["albums-shuffle"].exists)
        shot("albums-order-az")

        order.tap()
        let random = app.buttons["Random"]
        XCTAssertTrue(random.appears(within: 3))
        shot("albums-order-menu")
        random.tap()
        // Random and Smart fill the face with the sleeves, without the list, and the glass controls carry the order and
        // the shuffle button.
        XCTAssertTrue(sleeveFlow.appears(within: 3))
        XCTAssertTrue(shownAlbums().isEmpty)
        XCTAssertFalse(app.staticTexts["Recents"].exists)
        openControls()
        XCTAssertEqual(app.buttons["albums-order"].value as? String, "Random")
        XCTAssertTrue(app.buttons["albums-shuffle"].exists)
        closeControls()
        let before = flowValue()
        XCTAssertEqual(flowPlace(before)?.index, 1, before)
        // A new draw riffles back to its first album. Three draws in a row that start with the same one of about 40 albums
        // would mean the button does nothing.
        var changed = false
        for _ in 0 ..< 3 where !changed {
            tapControl("albums-shuffle")
            let now = flowValue()
            XCTAssertEqual(flowPlace(now)?.index, 1, now)
            changed = now != before
        }
        XCTAssertTrue(changed, "the shuffle button kept \(before)")
        shot("albums-order-random")

        tapControl("albums-order")
        XCTAssertTrue(app.buttons["Smart"].appears(within: 3))
        app.buttons["Smart"].tap()
        XCTAssertTrue(sleeveFlow.appears(within: 3))
        openControls()
        XCTAssertEqual(app.buttons["albums-order"].value as? String, "Smart")
        shot("albums-order-smart")

        // A–Z from the glass controls goes back to the list, with the order on the albums' heading again.
        app.buttons["albums-order"].tap()
        XCTAssertTrue(app.buttons["A–Z"].appears(within: 3))
        app.buttons["A–Z"].tap()
        XCTAssertTrue(sleeveFlow.disappears(within: 3))
        XCTAssertFalse(shownAlbums().isEmpty)
        XCTAssertEqual(reveal(app.buttons["albums-order"]).value as? String, "A–Z")
        XCTAssertFalse(app.buttons["albums-shuffle"].exists)
    }
}

// MARK: Sleeve flow

extension SongsFaceTestCase {
    var sleeveFlow: XCUIElement { app.descendants(matching: .any)["sleeve-flow"] }

    /// The flow's VoiceOver value once it stands still: the album in front, its artist and its place.
    func flowValue(timeout: TimeInterval = 5) -> String {
        var last = sleeveFlow.value as? String ?? ""
        var since = Date()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            let now = sleeveFlow.value as? String ?? ""
            if now != last {
                last = now
                since = Date()
            } else if Date().timeIntervalSince(since) > 0.6 {
                break
            }
        }
        return last
    }

    /// The place at the end of the flow's value, like 3 of 120.
    func flowPlace(_ value: String) -> (index: Int, count: Int)? {
        guard let match = value.firstMatch(of: /(\d+) of (\d+)$/), let index = Int(match.1), let count = Int(match.2) else { return nil }
        return (index, count)
    }

    /// A point of the screen, from its top left corner as 0, 0 to its bottom right corner as 1, 1.
    func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    /// The front sleeve's middle, a little above the middle of the screen in portrait.
    var frontSleeve: XCUICoordinate { point(0.5, 0.45) }
}

/// The sleeves of Smart and Random, folders, search, and playing from the Queue and the Mac's Now Playing.
final class SongsSleeveFlowTests: SongsFaceTestCase {
    /// Smart and Random fill the face with sleeves. A slow drag moves one album, the title goes to the part of the sleeve
    /// away from the finger, a fast swipe reaches the last album, and a tap on the front sleeve plays it.
    func testSleeveFlowRiffles() {
        launch("library", ["--albums=120", "--album-order=random"])
        let flow = sleeveFlow
        XCTAssertTrue(flow.appears(within: 4))
        XCTAssertFalse(app.staticTexts["Recents"].exists)
        XCTAssertFalse(app.buttons["folder.iPhone"].exists)
        XCTAssertGreaterThan(flow.frame.height, app.windows.firstMatch.frame.height * 0.9)
        let first = flowValue()
        guard let start = flowPlace(first) else { return XCTFail("no place in \(first)") }
        // The made-up albums, the library's own and two folders without tags.
        XCTAssertGreaterThan(start.count, 120)
        // Before any drag, the title sits on the left.
        waitForProbe("flow=column|caption=left")
        shot("sleeve-flow-rest")

        // A slow drag on the right half moves one album or two, and the title stays on the left.
        let right = point(0.78, 0.6)
        right.press(forDuration: 0.1, thenDragTo: right.withOffset(CGVector(dx: 0, dy: -110)), withVelocity: XCUIGestureVelocity(60),
                    thenHoldForDuration: 0.3)
        let slow = flowValue()
        guard let moved = flowPlace(slow)?.index else { return XCTFail("no place in \(slow)") }
        XCTAssertTrue((start.index + 1 ... start.index + 2).contains(moved), "a slow drag went from \(start.index) to \(moved)")
        waitForProbe("caption=left")

        // A drag on the left half puts the title on the right.
        let left = point(0.2, 0.6)
        left.press(forDuration: 0.1, thenDragTo: left.withOffset(CGVector(dx: 0, dy: -110)), withVelocity: XCUIGestureVelocity(60),
                   thenHoldForDuration: 0.3)
        waitForProbe("caption=right")
        _ = flowValue()
        shot("sleeve-flow-right")

        // One fast swipe over most of the screen reaches the last album.
        point(0.5, 0.85).press(forDuration: 0.02, thenDragTo: point(0.5, 0.15), withVelocity: XCUIGestureVelocity(3000), thenHoldForDuration: 0)
        let last = flowValue()
        XCTAssertEqual(flowPlace(last)?.index, start.count, last)
        shot("sleeve-flow-last")

        // A tap on the front sleeve plays its album.
        frontSleeve.tap()
        XCTAssertTrue(onPlayerFace())
        waitForProbe("context=album:")
    }

    /// A long press on the front sleeve opens the album's songs in a sheet, with Queue and More, and a song of it plays
    /// and closes the sheet.
    func testLongPressOnTheFrontSleeveOpensItsSongs() {
        launch("songs", ["--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        let album = flowValue().components(separatedBy: ", ").first ?? ""
        frontSleeve.press(forDuration: 0.8)
        let title = app.staticTexts["album-sheet-title"]
        XCTAssertTrue(title.appears(within: 3))
        XCTAssertEqual(title.label, album)
        XCTAssertTrue(app.buttons["album-queue"].exists)
        let more = app.buttons["album-more"]
        XCTAssertTrue(more.exists)
        shot("album-sheet")
        more.tap()
        XCTAssertTrue(app.buttons["Hide Album"].appears(within: 3))
        XCTAssertTrue(app.buttons["Delete Album"].exists)
        shot("album-sheet-more")
        // On a smaller phone the menu covers the title, so the tap that closes it lands near the top left corner.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.12)).tap()
        XCTAssertTrue(app.buttons["Hide Album"].disappears(within: 3))
        let song = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'album.'")).firstMatch
        XCTAssertTrue(song.appears(within: 3))
        song.tap()
        XCTAssertTrue(onPlayerFace())
        waitForProbe("context=album:")
        backToSongs()
        XCTAssertFalse(title.exists)
        XCTAssertTrue(sleeveFlow.exists)
    }

    /// A link pasted in Random shows what it holds in the list, Add Album included, and closing the search bar brings
    /// the sleeves back.
    func testPastedLinkInRandomShowsTheLinkSection() {
        launch("songs", ["--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        paste("https://music.youtube.com/playlist?list=OLAK5uy_mock")
        XCTAssertTrue(app.buttons["link-add-album"].appears(within: 6))
        XCTAssertTrue(app.buttons["link-play-all"].exists)
        XCTAssertFalse(sleeveFlow.exists)
        shot("link-random")
        app.buttons["search-close"].tap()
        XCTAssertTrue(sleeveFlow.appears(within: 3))
        XCTAssertTrue(controls.appears(within: 3))
    }

    /// The songs face turns to landscape, where Smart and Random stand the sleeves in a row with the title under the
    /// front cover. The player stays upright, and a page turn to it stands the screen up again.
    func testRiffleTurnsToLandscapeAndThePlayerStaysUpright() {
        launch("library", ["--albums=40", "--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        XCUIDevice.shared.orientation = .landscapeLeft
        waitForProbe("flow=row|caption=below", timeout: 8)
        // The probe can change before the rotation's animation ends, while the window is still nearly square.
        let window = app.windows.firstMatch
        let wide = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in window.frame.width > window.frame.height }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [wide], timeout: 3), .completed, "\(window.frame.size)")
        _ = flowValue()
        shot("landscape-riffle")
        openControls()
        shot("landscape-controls")
        closeControls()
        let search = openSearch()
        XCTAssertTrue(app.keyboards.firstMatch.appears(within: 3))
        search.typeText("echoes")
        XCTAssertTrue(app.buttons["search.Échoes"].appears(within: 3))
        shot("landscape-search")
        app.buttons["search-close"].tap()
        XCTAssertTrue(sleeveFlow.appears(within: 3))
        openSettings()
        shot("landscape-settings")
        app.buttons["Close"].tap()
        XCTAssertTrue(controls.appears(within: 3))

        // A tap on the front cover plays its album, and the player comes up upright.
        point(0.48, 0.41).tap()
        XCTAssertTrue(onPlayerFace())
        let deadline = Date().addingTimeInterval(5)
        while window.frame.width > window.frame.height, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertLessThan(window.frame.width, window.frame.height, "the player stayed sideways")
        shot("landscape-player-upright")
        backToSongs()
        waitForProbe("flow=row", timeout: 8)
    }

    func testFolderLetterHeadings() {
        launch("library")
        reveal(app.buttons["folder.iPhone"]).tap()
        XCTAssertTrue(app.buttons["folder.Night Ferry"].appears(within: 5))
        app.collectionViews.firstMatch.swipeUp(velocity: .fast)
        XCTAssertTrue(app.staticTexts["Singles"].appears(within: 3) || app.staticTexts["B"].exists)
        shot("folder-letters")
    }

    func testMacFolder() {
        launch("library")
        reveal(app.buttons["folder.Music"]).tap()
        XCTAssertTrue(app.navigationBars["Music (Studio Mac)"].appears(within: 5))
        XCTAssertTrue(app.buttons["folder.Copper Sky"].exists)
        shot("folder-mac")
    }

    func testPlayFromSearch() {
        launch("songs")
        let search = openSearch()
        search.typeText("cedar")
        let row = app.buttons["search.Salt and Cedar"]
        XCTAssertTrue(row.appears(within: 3))
        shot("search")
        row.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Salt and Cedar|context=search")
    }

    func testSearchIgnoresCaseAndAccents() {
        launch("library")
        let search = openSearch()
        search.typeText("ECHOES")
        XCTAssertTrue(app.buttons["search.Échoes"].appears(within: 3))
        search.typeText("zzz")
        XCTAssertTrue(app.staticTexts["No songs match"].appears(within: 3))
    }

    func testPlayFromQueue() {
        launch("library")
        reveal(app.buttons["queue.Wireless"]).tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Wireless|context=queue")
    }

    func testMacNowPlayingStreams() {
        launch("library")
        let row = app.buttons["nowplaying.Midnight Radio"]
        XCTAssertTrue(row.appears(within: 8))
        row.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Midnight Radio|context=single")
    }
}

// MARK: The back of the front cover

/// Turning the riffle's front cover over to its songs and back.
final class SongsCoverBackTests: SongsFaceTestCase {
    private var coverBackTitle: XCUIElement { app.staticTexts["cover-back-title"] }
    private var albumSongs: XCUIElementQuery { app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'album.'")) }

    /// A drag from one point of the screen to another, as a finger that moves at a steady speed and lifts at once.
    private func swipe(from: XCUICoordinate, to: XCUICoordinate, velocity: XCUIGestureVelocity = .fast) {
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: velocity, thenHoldForDuration: 0)
    }

    /// A swipe across the front cover in portrait turns it over to its songs: the album's title, the artist with Queue
    /// and More, and its songs, of which one plays with the album. The cover stays turned while the record shows, and a
    /// swipe across the back's heading turns it back.
    func testSwipeOnTheFrontCoverShowsItsSongs() {
        launch("library", ["--albums=40", "--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        let album = flowValue().components(separatedBy: ", ").first ?? ""
        waitForProbe("cover=front")
        swipe(from: point(0.25, 0.45), to: point(0.85, 0.45))
        waitForProbe("cover=back")
        XCTAssertTrue(coverBackTitle.appears(within: 3))
        XCTAssertEqual(coverBackTitle.label, album)
        XCTAssertTrue(app.buttons["album-queue"].exists)
        XCTAssertTrue(app.buttons["album-more"].exists)
        let song = albumSongs.firstMatch
        XCTAssertTrue(song.appears(within: 3))
        XCTAssertTrue(song.isHittable)
        // The title and artist that float over the front hide while the back has them.
        shot("cover-back")

        // A drag up and down on the back doesn't riffle.
        let before = flowValue()
        point(0.5, 0.6).press(forDuration: 0.05, thenDragTo: point(0.5, 0.5), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertEqual(flowValue(), before)
        waitForProbe("cover=back")

        // A swipe across the heading turns it back, and another swipe across the front turns it over the other way.
        let heading = coverBackTitle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        swipe(from: heading, to: heading.withOffset(CGVector(dx: 220, dy: 0)))
        waitForProbe("cover=front")
        XCTAssertTrue(coverBackTitle.disappears(within: 3))
        swipe(from: point(0.8, 0.45), to: point(0.2, 0.45))
        waitForProbe("cover=back")

        // A song plays with its album, and the cover is still turned when the songs face comes back.
        let title = albumSongs.firstMatch.identifier.replacingOccurrences(of: "album.", with: "")
        albumSongs.firstMatch.tap()
        XCTAssertTrue(onPlayerFace())
        waitForProbe("song=\(title)|context=album:")
        backToSongs()
        waitForProbe("cover=back")
        XCTAssertTrue(coverBackTitle.appears(within: 3))
    }

    /// While the front cover shows its back, a riffle from the stacks brings another album to the front, which shows its
    /// cover. A tap on a stacked sleeve does the same.
    func testRiffleFromTheStackWhileTurnedShowsTheNewFront() {
        launch("library", ["--albums=40", "--album-order=random", "--sleeve-flow-at=6", "--cover-flipped"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        waitForProbe("cover=back")
        let first = flowValue()
        guard let start = flowPlace(first)?.index else { return XCTFail("no place in \(first)") }
        let below = point(0.5, 0.86)
        below.press(forDuration: 0.1, thenDragTo: below.withOffset(CGVector(dx: 0, dy: -90)), withVelocity: XCUIGestureVelocity(60),
                    thenHoldForDuration: 0.3)
        let moved = flowValue()
        XCTAssertNotEqual(flowPlace(moved)?.index, start, "the drag on the stack didn't riffle")
        waitForProbe("cover=front")
        XCTAssertFalse(coverBackTitle.exists)
        shot("cover-riffled-front")

        // Turned again, a tap on the stack above brings the album before it to the front, with its cover.
        swipe(from: point(0.25, 0.45), to: point(0.85, 0.45))
        waitForProbe("cover=back")
        let now = flowPlace(flowValue())?.index ?? 0
        point(0.5, 0.2).tap()
        let tapped = flowValue()
        XCTAssertLessThan(flowPlace(tapped)?.index ?? now, now, tapped)
        waitForProbe("cover=front")
    }

    /// In landscape the riffle takes drags from side to side, so a swipe up the front cover turns it over, and a swipe
    /// down its back's heading turns it back.
    func testLandscapeTurnsTheCoverWithASwipeUp() {
        launch("library", ["--albums=40", "--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        XCUIDevice.shared.orientation = .landscapeLeft
        waitForProbe("flow=row|caption=below", timeout: 8)
        let before = flowValue()
        swipe(from: point(0.48, 0.62), to: point(0.48, 0.12))
        waitForProbe("cover=back")
        XCTAssertEqual(flowValue(), before, "the swipe up riffled")
        XCTAssertTrue(coverBackTitle.appears(within: 3))
        XCTAssertTrue(albumSongs.firstMatch.appears(within: 3))
        shot("landscape-cover-back")
        let heading = coverBackTitle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        swipe(from: heading, to: heading.withOffset(CGVector(dx: 0, dy: 200)))
        waitForProbe("cover=front")
    }

    /// The front cover reaches both edges of the screen in portrait, and a swipe from the very edge still turns the page
    /// to the record rather than the cover.
    func testEdgeSwipeOverTheCoverTurnsThePage() {
        launch("library", ["--albums=40", "--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        for start in [0.003, 0.997] {
            swipe(from: point(start, 0.45), to: point(start < 0.5 ? 0.6 : 0.4, 0.45))
            XCTAssertTrue(onPlayerFace())
            backToSongs()
            waitForProbe("cover=front")
        }
    }
}

// MARK: Swipes and the Queue

/// Swipes on rows, the Queue, and what a swipe's buttons say when they fail.
final class SongsQueueTests: SongsFaceTestCase {

    func testSwipeRightQueues() {
        launch("songs")
        XCTAssertFalse(app.staticTexts["queue-heading"].exists)
        openAlbum("Low Tide")
        swipeAndTap(reveal(app.buttons["album.Salt and Cedar"]), right: true, action: "Queue")
        waitForProbe("queue=Salt and Cedar")
        app.collectionViews.firstMatch.swipeDown(velocity: .fast)
        XCTAssertTrue(reveal(app.staticTexts["queue-heading"], up: false).exists)
        shot("queue")
    }

    func testQueueRemoveBySwipe() {
        launch("library")
        swipeAndTap(reveal(app.buttons["queue.Wireless"]), right: false, action: "Remove")
        waitForProbe("queue=Northbound,Glass Orchard|")
    }

    func testQueueSelectRemovesThePickedSongs() {
        launch("library")
        reveal(app.buttons["queue-select"]).tap()
        app.buttons["queue.Northbound"].tap()
        app.buttons["queue.Glass Orchard"].tap()
        // A tap on a row while Select is on picks it instead of playing it.
        waitForProbe("queue=Northbound,Wireless,Glass Orchard|")
        XCTAssertFalse(probe.contains("song=Northbound"))
        app.buttons["queue-remove"].tap()
        waitForProbe("queue=Wireless|")
        XCTAssertTrue(app.buttons["queue-select"].appears(within: 3))
        app.buttons["Undo"].tap()
        waitForProbe("queue=Northbound,Wireless,Glass Orchard|")
    }

    func testQueueSelectDoneLeavesTheQueue() {
        launch("library")
        reveal(app.buttons["queue-select"]).tap()
        XCTAssertFalse(app.buttons["queue-remove"].isEnabled)
        app.buttons["queue-done"].tap()
        XCTAssertTrue(app.buttons["queue-clear"].appears(within: 3))
        app.buttons["queue.Wireless"].tap()
        XCTAssertTrue(onPlayerFace())
        waitForProbe("song=Wireless")
    }

    func testQueueClearWithUndo() {
        launch("library")
        reveal(app.buttons["queue-clear"]).tap()
        waitForProbe("queue=|")
        XCTAssertFalse(app.staticTexts["queue-heading"].exists)
        app.buttons["Undo"].tap()
        waitForProbe("queue=Northbound,Wireless,Glass Orchard|")
    }

    func testSwipeFromTheEdgesTurnsToTheRecord() {
        launch("songs")
        for start in [0.003, 0.997] {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.5))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: start < 0.5 ? 0.6 : 0.4, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
            XCTAssertTrue(onPlayerFace())
            backToSongs()
        }
    }

    func testQueueReorderByDrag() {
        launch("library")
        let first = reveal(app.buttons["queue.Northbound"])
        let last = app.buttons["queue.Glass Orchard"]
        // The list lifts the row a while after the long press starts, later still on a busy Mac, and the part of the
        // drag before the lift doesn't move the row. So the press is long, and the drop is near the bottom of the
        // last row, well past its middle.
        let center = CGVector(dx: 0.5, dy: 0.5)
        first.coordinate(withNormalizedOffset: center).press(forDuration: 1.5,
            thenDragTo: last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)),
            withVelocity: .slow, thenHoldForDuration: 0.4)
        waitForProbe("queue=Wireless,Glass Orchard,Northbound|")
    }

    func testSwipeLeftKeepsMacSong() {
        launch("songs")
        openAlbum("Field Notes")
        swipeAndTap(reveal(app.buttons["album.Copper Sky"]), right: false, action: "Keep on iPhone")
        XCTAssertTrue(app.images["Kept on iPhone"].appears(within: 4))
        shot("kept")
    }

    func testKeepOfAGoneSongSaysNotOnTheMac() {
        launch("songs", ["--fail=gone"])
        openAlbum("Field Notes")
        let row = reveal(app.buttons["album.Copper Sky"])
        swipeAndTap(row, right: false, action: "Keep on iPhone")
        XCTAssertTrue(waitForLabel(row, "Not on the Mac"), row.label)
        XCTAssertFalse(app.buttons["row-retry"].exists)
        shot("keep-gone")
        app.buttons["row-dismiss"].tap()
        XCTAssertTrue(app.buttons["album.Copper Sky"].disappears(within: 3))
    }

    func testKeepWithAChangedKeySaysPairAgain() {
        launch("songs", ["--fail=refused"])
        openAlbum("Field Notes")
        let row = reveal(app.buttons["album.Copper Sky"])
        swipeAndTap(row, right: false, action: "Keep on iPhone")
        XCTAssertTrue(waitForLabel(row, "Pair again"), row.label)
        // The glass button and the gear get a red dot, and Settings has the reminder with Scan.
        XCTAssertTrue(app.descendants(matching: .any)["controls-badge"].appears(within: 3))
        XCTAssertEqual(controls.value as? String, "Pair again")
        openControls()
        XCTAssertTrue(app.descendants(matching: .any)["settings-badge"].appears(within: 3))
        XCTAssertEqual(app.buttons["Settings"].value as? String, "Pair again")
        shot("pair-again")
        openSettings()
        let scan = app.buttons["mac-scan"]
        XCTAssertTrue(scan.appears(within: 3))
        shot("pair-again-settings")
        scan.tap()
        XCTAssertTrue(app.navigationBars["Pair a Mac"].appears(within: 4))
    }

    func testPlayThatDoesNotStartSaysSo() {
        launch("songs", ["--fail=play"])
        openAlbum("Field Notes")
        reveal(app.buttons["album.Copper Sky"]).tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        let row = reveal(app.buttons["album.Copper Sky"])
        XCTAssertTrue(waitForLabel(row, "Didn't start"), row.label)
        XCTAssertTrue(app.buttons["row-retry"].exists)
        shot("play-failed")
        app.buttons["row-dismiss"].tap()
        XCTAssertTrue(app.buttons["row-retry"].disappears(within: 1))
    }
}

// MARK: Hide and delete

/// Hide and Delete on rows, albums and the Mac's folders, and what a tap or a long press on a sleeve does.
final class SongsHideTests: SongsFaceTestCase {

    func testSwipeLeftHidesWithUndo() {
        launch("songs")
        openAlbum("Low Tide")
        reveal(app.buttons["album.Glass Orchard"]).swipeLeft()
        let hide = app.buttons["Hide"]
        XCTAssertTrue(hide.appears(within: 2))
        shot("swipe-actions")
        hide.tap()
        XCTAssertTrue(app.staticTexts["Hidden"].appears(within: 3))
        waitForProbe("hidden=1")
        XCTAssertFalse(app.buttons["album.Glass Orchard"].exists)
        shot("hidden-pill")
        app.buttons["Undo"].tap()
        waitForProbe("hidden=0")
        XCTAssertTrue(app.buttons["album.Glass Orchard"].appears(within: 3))
        waitForProbe("local=6")
    }

    /// An album hidden from its heading's More menu is listed in Settings > Hidden, and Show brings it back.
    func testHiddenListInSettings() {
        launch("songs")
        openAlbum("Quiet Engines")
        reveal(app.buttons["album-more"]).tap()
        XCTAssertTrue(app.buttons["Hide Album"].appears(within: 2))
        shot("album-more-menu")
        app.buttons["Hide Album"].tap()
        waitForProbe("hidden=1")
        XCTAssertTrue(app.buttons["album-tile.Quiet Engines"].disappears(within: 1))
        openSettings()
        let show = app.buttons["hidden-show.Quiet Engines"]
        var n = 0
        while !(show.exists && show.isHittable), n < 8 {
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
            n += 1
        }
        XCTAssertTrue(show.exists)
        XCTAssertTrue(app.staticTexts["Album · Mira Os"].exists)
        shot("settings-hidden")
        show.tap()
        waitForProbe("hidden=0")
        XCTAssertTrue(show.disappears(within: 1))
        app.buttons["Close"].tap()
        XCTAssertTrue(reveal(app.buttons["album-tile.Quiet Engines"]).exists)
    }

    func testDeleteAsksFirst() {
        launch("songs")
        openAlbum("Low Tide")
        swipeAndTap(reveal(app.buttons["album.Glass Orchard"]), right: false, action: "Delete")
        let delete = app.buttons["Delete Song"].firstMatch
        XCTAssertTrue(delete.appears(within: 3))
        XCTAssertTrue(app.staticTexts["Delete “Glass Orchard”?"].exists)
        XCTAssertTrue(app.staticTexts["1 song on iPhone."].exists)
        shot("delete-song-dialog")
        // The dialog is a popover here, with no Cancel button: a tap outside it cancels.
        if app.buttons["Cancel"].exists { app.buttons["Cancel"].firstMatch.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.25)).tap() }
        XCTAssertTrue(delete.disappears(within: 3))
        waitForProbe("local=6")
        XCTAssertTrue(app.buttons["album.Glass Orchard"].exists)
        swipeAndTap(reveal(app.buttons["album.Glass Orchard"]), right: false, action: "Delete")
        XCTAssertTrue(delete.appears(within: 3))
        delete.tap()
        XCTAssertTrue(app.staticTexts["1 song deleted"].appears(within: 3))
        waitForProbe("local=5")
        XCTAssertFalse(app.buttons["album.Glass Orchard"].exists)
    }

    /// With a Synced folder, the Mac's copies of the iPhone songs are a single iPhone row in Folders, and deleting an
    /// album deletes them on the Mac too.
    func testSyncedFolderIsOneRowAndDeletesOnBoth() {
        launch("songs", ["--synced-folder"])
        waitForProbe("macsongs=9|")
        XCTAssertTrue(reveal(app.buttons["folder.iPhone"]).exists)
        XCTAssertTrue(app.buttons["folder.Music"].exists)
        XCTAssertFalse(app.buttons["folder.Music 2"].exists)
        shot("folders-synced")
        reveal(app.buttons["folder.iPhone"], up: false)
        openAlbum("Low Tide")
        reveal(app.buttons["album-more"]).tap()
        app.buttons["Delete Album"].tap()
        let delete = app.buttons["Delete 4 Songs"].firstMatch
        XCTAssertTrue(delete.appears(within: 3))
        XCTAssertTrue(app.staticTexts["4 songs on iPhone and Studio Mac. Studio Mac moves its copies to the Trash."].exists)
        shot("delete-album-dialog")
        delete.tap()
        XCTAssertTrue(app.staticTexts["4 songs deleted"].appears(within: 4))
        waitForProbe("local=2|macsongs=5|")
        XCTAssertFalse(app.buttons["album-tile.Low Tide"].exists)
    }

    func testDeleteWhileTheMacIsAwaySaysNotReachable() {
        launch("songs", ["--mac-offline"])
        openAlbum("Field Notes")
        let row = reveal(app.buttons["album.Copper Sky"])
        swipeAndTap(row, right: false, action: "Delete")
        let delete = app.buttons["Delete Song"].firstMatch
        XCTAssertTrue(delete.appears(within: 3))
        XCTAssertTrue(app.staticTexts["1 song on Studio Mac. Studio Mac moves it to the Trash."].exists)
        delete.tap()
        XCTAssertTrue(waitForLabel(row, "Not reachable"), row.label)
        XCTAssertTrue(app.buttons["row-retry"].exists)
        waitForProbe("macsongs=3|")
        shot("delete-not-reachable")
    }

    func testDeleteAlbumThatTheMacRefusesShowsOnTheHeading() {
        launch("songs", ["--fail=trash"])
        openAlbum("Field Notes")
        reveal(app.buttons["album-more"]).tap()
        app.buttons["Delete Album"].tap()
        let delete = app.buttons["Delete 3 Songs"].firstMatch
        XCTAssertTrue(delete.appears(within: 3))
        delete.tap()
        let pill = app.descendants(matching: .any)["control-failure"]
        XCTAssertTrue(pill.appears(within: 4))
        XCTAssertTrue(pill.label.contains("Delete failed"), pill.label)
        XCTAssertTrue(app.buttons["control-retry"].exists)
        shot("delete-failed-heading")
        app.buttons["control-dismiss"].tap()
        XCTAssertTrue(app.buttons["album-more"].appears(within: 2))
        waitForProbe("macsongs=3|")
    }

    func testRemoveMacFolderAsksFirst() {
        launch("songs")
        let row = reveal(app.buttons["folder.Music"])
        swipeAndTap(row, right: false, action: "Remove")
        let remove = app.buttons["Remove Folder"].firstMatch
        XCTAssertTrue(remove.appears(within: 3))
        XCTAssertTrue(app.staticTexts["Remove “Music”?"].exists)
        XCTAssertTrue(app.staticTexts["Studio Mac stops sharing this folder. Its 3 songs stay on Studio Mac."].exists)
        shot("remove-folder-dialog")
        remove.tap()
        XCTAssertTrue(app.staticTexts["Folder removed"].appears(within: 4))
        waitForProbe("macsongs=0|")
        XCTAssertFalse(app.buttons["folder.Music"].exists)
        XCTAssertTrue(app.buttons["folder.iPhone"].exists)
    }

    func testHideMacFolder() {
        launch("songs")
        swipeAndTap(reveal(app.buttons["folder.Music"]), right: false, action: "Hide")
        waitForProbe("hidden=1")
        XCTAssertTrue(app.buttons["folder.Music"].disappears(within: 1))
        XCTAssertFalse(app.buttons["album-tile.Field Notes"].exists)
        app.buttons["Undo"].tap()
        waitForProbe("hidden=0")
        XCTAssertTrue(reveal(app.buttons["folder.Music"]).exists)
    }

    func testQueueButtonQueuesTheOpenAlbum() {
        launch("songs")
        openAlbum("Quiet Engines")
        reveal(app.buttons["album-queue"]).tap()
        XCTAssertTrue(app.staticTexts["Album queued"].appears(within: 3))
        waitForProbe("queue=Harbour Lights,Night Ferry|")
        shot("album-queued")
    }

    func testTapOnSleevePlaysTheAlbum() {
        launch("songs")
        waitForProbe("song=Paper Lanterns")
        reveal(app.buttons["album-tile.Quiet Engines"]).tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Harbour Lights|context=album:")
        XCTAssertFalse(app.buttons["album.Harbour Lights"].exists, "the tap opened the album too")
    }

    func testTapOnThePlayingAlbumOnlyTurnsBack() {
        launch("songs")
        waitForProbe("song=Paper Lanterns")
        reveal(app.buttons["album-tile.Low Tide"]).tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Paper Lanterns")
    }

    func testOpenAlbumScrollsItsSongsOnScreen() {
        // Without its animation, the scroll to the opened album stops short of the sleeve's row, which never happens
        // with animations on, so this test keeps them.
        launch("library", ["--albums=40", "--animations"])
        // An album open near the top closes when one further down opens, and the list must not leave the new
        // album's first songs above the top.
        openAlbum("Low Tide")
        XCTAssertTrue(app.buttons["album.Paper Lanterns"].appears(within: 3))
        let tile = openAlbum("Satellites", tries: 20)
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'album.'")).firstMatch
        XCTAssertTrue(first.appears(within: 3))
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        let list = app.collectionViews.firstMatch.frame
        XCTAssertTrue(first.isHittable, "the album's first song is on screen")
        XCTAssertGreaterThanOrEqual(tile.frame.minY, list.minY - 1, "the sleeve's row starts on screen")
        XCTAssertLessThan(first.frame.maxY, list.maxY)
        shot("album-scrolled")
    }
}

// MARK: The sleeves

/// The rows of sleeves, the page turns back to the record, and the Macs in Settings.
final class SongsPageTests: SongsFaceTestCase {

    func testSleevesFillARowAndOpenUnderIt() {
        launch("songs")
        let low = reveal(app.buttons["album-tile.Low Tide"]), quiet = app.buttons["album-tile.Quiet Engines"],
            field = app.buttons["album-tile.Field Notes"]
        // Three albums share one row.
        XCTAssertEqual(low.frame.minY, quiet.frame.minY, accuracy: 1)
        XCTAssertEqual(low.frame.minY, field.frame.minY, accuracy: 1)
        XCTAssertEqual(field.value as? String, "The Wending")
        quiet.press(forDuration: 0.7)
        let song = app.buttons["album.Harbour Lights"]
        XCTAssertTrue(song.appears(within: 3))
        XCTAssertGreaterThan(song.frame.minY, quiet.frame.maxY, "the songs open under the row of sleeves")
        XCTAssertTrue(quiet.isSelected)
        shot("sleeve-open")
        quiet.press(forDuration: 0.7)
        XCTAssertTrue(song.disappears(within: 1.5), "a second long press closes the album")
    }

    func testLargeLibraryIsSplitUnderLetters() {
        launch("library", ["--albums=40"])
        let tile = reveal(app.buttons["album-tile.Satellites"], tries: 20)
        XCTAssertEqual(tile.value as? String, "Ivory Tide")
        // The letter shows as a heading and in the index on the right edge.
        XCTAssertGreaterThanOrEqual(app.staticTexts.matching(NSPredicate(format: "label == 'I'")).count, 1)
        shot("sleeves-letters")
        // Folders of songs without tags come last, with their song counts under them.
        let folder = reveal(app.buttons["album-tile.Voice memos"], tries: 30)
        XCTAssertEqual(folder.value as? String, "4 songs")
        XCTAssertTrue(app.staticTexts["Untagged"].exists)
        // An album opens under its row in the middle of a letter too.
        folder.press(forDuration: 0.7)
        XCTAssertTrue(reveal(app.buttons["album.Take 1"]).exists)
    }

    // MARK: Turning the page

    func testPullDownPastTheTopTurnsBack() {
        launch("songs")
        waitForProbe("song=Paper Lanterns")
        let list = app.collectionViews.firstMatch
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 420)), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Paper Lanterns|context=album:")
    }

    func testMiniPlayerTurnsBackToTheRecord() {
        launch("songs")
        waitForProbe("song=Paper Lanterns")
        let mini = app.buttons["miniPlayer"]
        XCTAssertTrue(mini.appears(within: 4))
        XCTAssertEqual(mini.label, "Now Playing")
        XCTAssertEqual(mini.value as? String, "Paper Lanterns")
        shot("mini-player")
        mini.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()

        // The record floats over a folder's songs too.
        reveal(app.buttons["folder.iPhone"]).tap()
        XCTAssertTrue(app.buttons["folder.Night Ferry"].appears(within: 5))
        XCTAssertTrue(mini.appears(within: 2))
        mini.tap()
        XCTAssertTrue(onPlayerFace())
        waitForProbe("song=Paper Lanterns|context=album:")
    }

    func testNoMiniPlayerWithNothingLoaded() {
        launch("empty")
        XCTAssertTrue(app.staticTexts["Add songs to On My iPhone › Muskey in the Files app"].appears(within: 4))
        XCTAssertFalse(app.buttons["miniPlayer"].exists)
    }

    /// With no song loaded, the swipes from the edges and the pull past the top leave the songs up: the record would
    /// be empty.
    func testNothingLoadedKeepsTheSongsUp() {
        launch("idle")
        XCTAssertTrue(controls.isHittable)
        // The swipes can open the buttons of the row under them, which take the glass button away, so the check is on
        // the player face's Songs button instead.
        let back = app.buttons["Songs"]
        func turned() -> Bool {
            back.exists && !back.frame.isEmpty && app.windows.firstMatch.frame.intersects(back.frame) && back.isHittable
        }
        for start in [0.003, 0.997] {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.5))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: start < 0.5 ? 0.6 : 0.4, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            XCTAssertFalse(turned(), "a swipe from the edge at \(start) turned to the record")
        }
        let list = app.collectionViews.firstMatch
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 420)), withVelocity: .slow, thenHoldForDuration: 0.3)
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        XCTAssertFalse(turned(), "the pull past the top turned to the record")
        XCTAssertTrue(controls.appears(within: 3))
    }

    // MARK: The Mac, in Settings

    func testSettingsSwitchesMacAndOutput() {
        launch("library")
        openSettings()
        app.buttons["settings-mac.Laptop"].tap()
        let picker = app.segmentedControls["output-picker"]
        XCTAssertTrue(picker.appears(within: 3))
        picker.buttons["Mac"].tap()
        shot("settings-macs")
        app.buttons["Close"].tap()
        waitForProbe("output=mac|mac=Laptop")
        XCTAssertFalse(app.buttons["folder.Music"].exists)
        openSettings()
        app.buttons["settings-mac.Studio Mac"].tap()
        app.segmentedControls["output-picker"].buttons["iPhone"].tap()
        app.buttons["Close"].tap()
        waitForProbe("output=iPhone|mac=Studio Mac")
    }
}

// MARK: Glass controls

/// The glass button beside the record and the controls that it opens.
final class SongsGlassControlsTests: SongsFaceTestCase {

    /// The glass button sits beside the record on its middle line. A tap opens Search, Record and Settings to its left,
    /// a tap elsewhere closes them, and Search opens the search bar over the keyboard.
    func testGlassControlsOpenBesideTheRecordAndSearch() {
        launch("library")
        let mini = app.buttons["miniPlayer"]
        XCTAssertTrue(mini.appears(within: 3))
        XCTAssertEqual(controls.frame.midY, mini.frame.midY, accuracy: 2)
        XCTAssertLessThan(controls.frame.maxX, mini.frame.minX)
        XCTAssertFalse(app.textFields["search"].exists)
        XCTAssertFalse(app.buttons["mac-pill"].exists)
        shot("controls-closed")

        let closed = controls.frame
        controls.tap()
        let search = app.buttons["songs-search"], record = app.buttons["songs-record"], settings = app.buttons["Settings"]
        XCTAssertTrue(search.appears(within: 3))
        settle(settings)
        // Left of the glass button, in a row on its middle line.
        var right = closed.minX
        for button in [settings, record, search] {
            XCTAssertEqual(button.frame.midY, closed.midY, accuracy: 2)
            XCTAssertLessThan(button.frame.maxX, right, "\(button.label) \(button.frame) left of \(right)")
            right = button.frame.minX
        }
        XCTAssertEqual(controls.label, "Close controls")
        // A–Z keeps the album order on the albums' heading.
        XCTAssertFalse(app.buttons["albums-shuffle"].exists)
        shot("controls-open")

        point(0.3, 0.35).tap()
        XCTAssertTrue(search.disappears(within: 3))
        XCTAssertEqual(controls.label, "Controls")
        XCTAssertEqual(controls.frame, closed)

        tapControl("songs-search")
        let field = app.textFields["search"]
        XCTAssertTrue(field.appears(within: 3))
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.appears(within: 3))
        XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.frame.minY + 1)
        field.typeText("echoes")
        XCTAssertTrue(app.buttons["search.Échoes"].appears(within: 3))
        shot("search-open")
        app.buttons["search-close"].tap()
        XCTAssertTrue(field.disappears(within: 3))
        XCTAssertTrue(controls.appears(within: 3))
        XCTAssertFalse(app.buttons["search.Échoes"].exists)
    }

    /// In Random the glass controls also carry the album order and Shuffle, above the others.
    func testGlassControlsInRandomHaveTheOrderAndShuffle() {
        launch("library", ["--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        let closed = controls.frame
        openControls()
        let order = app.buttons["albums-order"], shuffle = app.buttons["albums-shuffle"]
        XCTAssertTrue(order.exists)
        XCTAssertTrue(shuffle.exists)
        settle(shuffle)
        // A row above the others, which stay on the glass button's line.
        XCTAssertLessThan(order.frame.maxY, closed.minY, "\(order.frame) above \(closed)")
        XCTAssertLessThan(shuffle.frame.maxY, closed.minY)
        XCTAssertLessThanOrEqual(shuffle.frame.maxX, closed.maxX + 1)
        XCTAssertEqual(app.buttons["Settings"].frame.midY, closed.midY, accuracy: 2)
        XCTAssertLessThan(closed.maxX, app.buttons["miniPlayer"].frame.minX)
        shot("controls-open-random")
        tapControl("songs-search")
        XCTAssertTrue(app.textFields["search"].appears(within: 3))
        XCTAssertTrue(app.keyboards.firstMatch.appears(within: 3))
        // The sleeves stay behind the empty search bar.
        XCTAssertTrue(sleeveFlow.exists)
        shot("search-open-random")
    }

    /// While a row's swipe buttons show, the record and the glass button fade out, so the record doesn't cover Delete
    /// on a row at its height. They come back once the buttons close.
    func testSwipeButtonsFadeTheRecord() {
        launch("library")
        let mini = app.buttons["miniPlayer"]
        XCTAssertTrue(mini.appears(within: 3))
        // The iPhone's folder lists every song on it, enough rows to pass under the record.
        reveal(app.buttons["folder.iPhone"]).tap()
        XCTAssertTrue(app.buttons["folder.Night Ferry"].appears(within: 5))
        let list = app.collectionViews.firstMatch
        let recordY = mini.frame.midY
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'folder.'"))
        /// The row at the record's height, found again by its name since the list's rows move.
        func rowAtRecord() -> XCUIElement? {
            let row = rows.allElementsBoundByIndex.first { $0.frame.minY + 4 < recordY && $0.frame.maxY - 4 > recordY }
            return row.map { app.buttons[$0.identifier] }
        }
        guard let row = rowAtRecord() else { return XCTFail("no row at the record's height") }
        let delete = app.buttons["Delete"]

        let recordFrame = mini.frame
        /// Waits until the record and the glass button are gone or back.
        func corner(shown: Bool) -> Bool {
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                if mini.exists == shown, controls.exists == shown { return true }
                RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            }
            return false
        }

        func open() {
            // A short swipe from the left part of the row, which a full swipe would turn into Delete.
            let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5))
            start.press(forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: -150, dy: 0)), withVelocity: .default, thenHoldForDuration: 0.1)
            XCTAssertTrue(delete.appears(within: 3), "no Delete on \(row.identifier)")
            waitForProbe("swipe=open|")
            XCTAssertTrue(corner(shown: false), "the record still shows over the row's buttons")
            XCTAssertTrue(delete.isHittable)
            XCTAssertGreaterThan(delete.frame.maxX, recordFrame.minX, "the row's buttons are not under the record")
        }
        func back(_ what: String, line: UInt = #line) {
            waitForProbe("swipe=closed|", line: line)
            XCTAssertTrue(corner(shown: true), "the record didn't come back after \(what)")
            XCTAssertTrue(mini.isHittable)
        }

        open()
        shot("swipe-record-faded")
        // A tap beside the rows closes the buttons.
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 6, dy: recordY)).tap()
        back("a tap elsewhere")

        // A scroll of the list.
        open()
        let mid = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        mid.press(forDuration: 0.05, thenDragTo: mid.withOffset(CGVector(dx: 0, dy: 40)), withVelocity: .slow, thenHoldForDuration: 0.2)
        back("a scroll")

        // Delete, which asks first.
        guard let again = rowAtRecord() else { return XCTFail("no row at the record's height after the scroll") }
        let swipe = again.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5))
        swipe.press(forDuration: 0.02, thenDragTo: swipe.withOffset(CGVector(dx: -150, dy: 0)), withVelocity: .default, thenHoldForDuration: 0.1)
        XCTAssertTrue(delete.appears(within: 3))
        delete.tap()
        let confirm = app.buttons["Delete Song"].firstMatch
        XCTAssertTrue(confirm.appears(within: 3))
        shot("swipe-delete-dialog")
        // The dialog is a popover, with no Cancel button: a tap outside it cancels.
        if app.buttons["Cancel"].exists { app.buttons["Cancel"].firstMatch.tap() } else { point(0.8, 0.25).tap() }
        XCTAssertTrue(confirm.disappears(within: 3))
        back("Delete")

        // A swipe back the other way, on a queue row of the songs: in a folder, a swipe to the right turns back a page.
        point(0.01, 0.5).press(forDuration: 0.05, thenDragTo: point(0.8, 0.5), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(app.buttons["folder.Night Ferry"].disappears(within: 3))
        let queued = reveal(app.buttons["queue.Northbound"], up: false)
        let left = queued.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5))
        left.press(forDuration: 0.02, thenDragTo: left.withOffset(CGVector(dx: -120, dy: 0)), withVelocity: .default, thenHoldForDuration: 0.1)
        XCTAssertTrue(app.buttons["Remove"].appears(within: 3))
        waitForProbe("swipe=open|")
        XCTAssertTrue(corner(shown: false))
        let right = queued.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        right.press(forDuration: 0.02, thenDragTo: right.withOffset(CGVector(dx: 140, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.1)
        back("a swipe back")
        XCTAssertFalse(app.buttons["Remove"].exists)
    }

    func testUnreachableMacPutsADotOnTheGear() {
        launch("library")
        let badge = app.descendants(matching: .any)["controls-badge"]
        XCTAssertFalse(badge.exists)
        openSettings()
        app.buttons["settings-mac.Laptop"].tap()
        let retry = app.buttons["mac-retry"]
        XCTAssertTrue(retry.appears(within: 4))
        shot("mac-unreachable-settings")
        app.buttons["Close"].tap()
        XCTAssertTrue(badge.appears(within: 3))
        XCTAssertEqual(controls.value as? String, "Not reachable")
        openControls()
        XCTAssertTrue(app.descendants(matching: .any)["settings-badge"].exists)
        XCTAssertEqual(app.buttons["Settings"].value as? String, "Not reachable")
        shot("mac-unreachable")
        openSettings()
        retry.tap()
        XCTAssertTrue(retry.appears(within: 3))
        app.buttons["Dismiss"].tap()
        XCTAssertTrue(retry.disappears(within: 1))
        app.buttons["Close"].tap()
        XCTAssertTrue(badge.disappears(within: 1))
    }
}

// MARK: A Mac that doesn't answer

/// Songs, Recents and streams of a Mac that doesn't answer.
final class SongsOfflineTests: SongsFaceTestCase {

    /// The songs of a Mac that doesn't answer and have no copy are dimmed, and a tap says Not reachable at once,
    /// without turning to the record. Retry asks the Mac again.
    func testSongOfAMacThatDoesNotAnswerSaysNotReachable() {
        launch("songs", ["--mac-offline"])
        shot("offline-songs")
        openAlbum("Field Notes")
        let row = reveal(app.buttons["album.Copper Sky"])
        XCTAssertEqual(row.value as? String, "Not reachable")
        shot("offline-album-open")
        let start = Date()
        row.tap()
        XCTAssertTrue(waitForLabel(row, "Not reachable", timeout: 2), row.label)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertTrue(songsFaceUp, "the songs face stays")
        XCTAssertTrue(app.buttons["row-retry"].exists)
        shot("offline-row-tap")
        app.buttons["row-retry"].tap()
        XCTAssertTrue(app.buttons["row-retry"].appears(within: 4), "still away after the check")
        app.buttons["row-dismiss"].tap()
        XCTAssertTrue(app.buttons["row-retry"].disappears(within: 1))
        waitForProbe("song=Paper Lanterns")
    }

    func testRetryPlaysOnceTheMacAnswers() {
        launch("songs", ["--mac-offline", "--mac-online-after=1"])
        openAlbum("Field Notes")
        let row = reveal(app.buttons["album.Copper Sky"])
        row.tap()
        XCTAssertTrue(waitForLabel(row, "Not reachable", timeout: 2), row.label)
        app.buttons["row-retry"].tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Copper Sky|context=album:the wending")
        XCTAssertNotEqual(app.buttons["album.Wireless"].value as? String, "Not reachable", "the songs of the Mac are not dimmed anymore")
    }

    /// Kept and cached songs of the Mac play from the iPhone while the Mac doesn't answer.
    func testKeptSongPlaysWhileTheMacIsAway() {
        launch("library", ["--mac-offline"])
        openAlbum("Field Notes")
        let kept = reveal(app.buttons["album.Small Hours"])
        XCTAssertNotEqual(kept.value as? String, "Not reachable")
        kept.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Small Hours")
    }

    /// The song that plays at launch needs the Mac: the record says Not reachable, with Retry, which asks the Mac.
    func testPlayerSaysNotReachable() {
        launch("library", ["--mac-offline"])
        let mini = app.buttons["miniPlayer"]
        XCTAssertTrue(mini.appears(within: 4))
        mini.tap()
        XCTAssertTrue(onPlayerFace())
        // The pill is a group, so its text is read from inside it.
        let activity = app.descendants(matching: .any)["activity"]
        XCTAssertTrue(activity.staticTexts["Not reachable"].appears(within: 3))
        shot("offline-player")
        app.buttons["activityRetry"].tap()
        XCTAssertTrue(activity.staticTexts["Connecting"].appears(within: 2))
        shot("offline-player-connecting")
        XCTAssertTrue(activity.staticTexts["Not reachable"].appears(within: 4))
    }

    func testRecentOfAMacThatDoesNotAnswer() {
        launch("library", ["--mac-offline"])
        let recent = reveal(app.buttons["recent.Copper Sky"])
        XCTAssertTrue((recent.value as? String ?? "").contains("Not reachable"))
        recent.tap()
        XCTAssertTrue(app.descendants(matching: .any)["recent-failure"].appears(within: 2))
        XCTAssertTrue(songsFaceUp, "the songs face stays")
        shot("offline-recents")
        reveal(app.buttons["folder.Music"])
        XCTAssertEqual(app.buttons["folder.Music"].value as? String, "Not reachable")
        shot("offline-folders")
    }

    /// The Mac stops answering while its song streams: the stream ends and the record says Not reachable.
    func testStreamEndsWhenTheMacStopsAnswering() {
        launch("library", ["--mac-offline-after=7"])
        let row = app.buttons["nowplaying.Midnight Radio"]
        XCTAssertTrue(row.appears(within: 8))
        row.tap()
        XCTAssertTrue(onPlayerFace())
        let activity = app.descendants(matching: .any)["activity"]
        XCTAssertTrue(activity.staticTexts["Not reachable"].appears(within: 14))
        shot("offline-stream-lost")
    }
}

// MARK: Link, microphone

extension SongsFaceTestCase {
    /// Types a link into the search bar.
    func paste(_ text: String) {
        openSearch().typeText(text)
    }
}

/// Links pasted in the search bar: a song, a playlist, and Add Album.
final class SongsLinkTests: SongsFaceTestCase {
    func testPastedSongLinkShowsItsDetailsAndPlays() {
        launch("songs")
        paste("https://www.youtube.com/watch?v=abc")
        let song = app.buttons["link-song"]
        XCTAssertTrue(song.appears(within: 5))
        XCTAssertTrue(song.label.contains("Lighthouse Keeper"), song.label)
        XCTAssertTrue(song.label.contains("Ferris Lane"), song.label)
        XCTAssertTrue(song.label.contains("3:33"), song.label)
        XCTAssertTrue(app.staticTexts["YouTube"].exists)
        shot("link-song")
        song.tap()
        XCTAssertTrue(app.descendants(matching: .any)["link-progress"].appears(within: 3))
        shot("link-song-progress")
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Lighthouse Keeper|context=single")
        // The search bar is empty once the song plays.
        XCTAssertFalse(app.buttons["link-song"].exists)
    }

    func testLinkDownloadsWhileTheMacReadsIt() {
        launch("songs", ["--link-reading"])
        paste("https://www.youtube.com/watch?v=abc")
        let row = app.buttons["link-row"]
        XCTAssertTrue(row.appears(within: 3))
        XCTAssertTrue(row.label.contains("Download on Studio Mac"), row.label)
        XCTAssertTrue(app.descendants(matching: .any)["link-reading"].appears(within: 3))
        shot("link-reading")
        row.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Lighthouse Keeper|context=single")
    }

    func testSpotifyLinkWaitsForTheRead() {
        launch("songs", ["--link-reading"])
        paste("https://open.spotify.com/track/abc")
        let row = app.buttons["link-row"]
        XCTAssertTrue(row.appears(within: 3))
        XCTAssertFalse(row.isEnabled)
    }

    func testPastedPlaylistPlaysAllAndQueuesTheRest() {
        launch("songs")
        paste("https://www.youtube.com/playlist?list=PLmock")
        let head = app.descendants(matching: .any)["link-list"]
        XCTAssertTrue(head.appears(within: 6))
        XCTAssertTrue(app.staticTexts["Night Drive"].exists)
        XCTAssertTrue(app.staticTexts["Coastal Radio"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["link-count"].label.contains("6 songs"))
        XCTAssertTrue(app.buttons["link-entry.Slow Signal"].exists)
        XCTAssertTrue(app.buttons["link-entry.Tail Lights"].label.contains("4:05"), app.buttons["link-entry.Tail Lights"].label)
        shot("link-playlist")
        app.buttons["link-play-all"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["link-progress"].appears(within: 3))
        shot("link-playlist-progress")
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Slow Signal|context=single")
        // The next two songs download while the first plays, and wait in the Queue.
        waitForProbe("queue=Tail Lights,Midnight Static", timeout: 12)
        XCTAssertFalse(probe.contains("Motorway Hymn"), probe)
    }

    func testPastedAlbumIsAddedThroughTheMac() {
        launch("songs")
        paste("https://music.youtube.com/playlist?list=OLAK5uy_mock")
        let add = app.buttons["link-add-album"]
        XCTAssertTrue(add.appears(within: 6))
        XCTAssertTrue(app.buttons["link-play-all"].exists)
        shot("link-album")
        add.tap()
        let progress = app.descendants(matching: .any)["link-album-progress"]
        XCTAssertTrue(progress.appears(within: 3))
        XCTAssertTrue(waitForLabel(progress, "2 of 6"), progress.label)
        XCTAssertEqual(app.staticTexts["link-album-place"].label, "Downloading on Studio Mac · safe to close Muskey")
        shot("link-album-progress")
        // Once it is added, the search bar closes and the album opens in the grid.
        waitForProbe("query=|open=Night Drive", timeout: 10)
        XCTAssertFalse(app.descendants(matching: .any)["link-album-downloads"].exists)
        shot("link-album-added")
    }

    func testAddAlbumFailureOffersRetry() {
        launch("songs", ["--fail=album-once"])
        paste("https://www.youtube.com/playlist?list=PLmock")
        let add = app.buttons["link-add-album"]
        XCTAssertTrue(add.appears(within: 6))
        add.tap()
        let failure = app.descendants(matching: .any)["link-album-failure"]
        XCTAssertTrue(failure.appears(within: 8))
        XCTAssertEqual(failure.label, "2 songs failed")
        XCTAssertTrue(app.buttons["link-album-retry"].exists)
        shot("link-album-failed")
        // Retry adds the songs that are still missing, and this time they download.
        app.buttons["link-album-retry"].tap()
        waitForProbe("query=|open=Night Drive", timeout: 10)
        XCTAssertFalse(failure.exists)
    }

    func testAddAlbumFailureDismisses() {
        launch("songs", ["--fail=album"])
        paste("https://www.youtube.com/playlist?list=PLmock")
        XCTAssertTrue(app.buttons["link-add-album"].appears(within: 6))
        app.buttons["link-add-album"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["link-album-failure"].appears(within: 8))
        app.buttons["Dismiss"].firstMatch.tap()
        XCTAssertTrue(app.buttons["link-add-album"].appears(within: 3))
        XCTAssertFalse(app.descendants(matching: .any)["link-album-failure"].exists)
    }

    func testAlbumOnMacWithoutSyncedFolderSaysDownloads() {
        launch("songs", ["--album-unsynced"])
        paste("https://open.spotify.com/album/mock")
        let add = app.buttons["link-add-album"]
        XCTAssertTrue(add.appears(within: 6))
        add.tap()
        XCTAssertTrue(app.descendants(matching: .any)["link-album-added"].appears(within: 10))
        let downloads = app.descendants(matching: .any)["link-album-downloads"]
        XCTAssertTrue(downloads.exists)
        XCTAssertEqual(downloads.label, "In Downloads on Studio Mac")
        shot("link-album-downloads")
    }

    func testAddAlbumOnTheIPhoneWhileTheMacIsAway() {
        launch("songs", ["--mac-offline"])
        paste("https://music.youtube.com/playlist?list=OLAK5uy_mock")
        let add = app.buttons["link-add-album"]
        XCTAssertTrue(add.appears(within: 8))
        add.tap()
        XCTAssertTrue(app.descendants(matching: .any)["link-album-progress"].appears(within: 3))
        // The Simulator has no background tasks, so the songs download while Muskey is open.
        let place = app.staticTexts["link-album-place"]
        XCTAssertEqual(place.label, "Downloading on this iPhone · keep Muskey open")
        // The count sits before the progress pill on the right, and the dim line starts where the artist starts.
        let count = app.descendants(matching: .any)["link-count"].frame
        let progress = app.descendants(matching: .any)["link-album-progress"].frame
        XCTAssertEqual(count.midY, progress.midY, accuracy: 2)
        XCTAssertLessThan(count.maxX, progress.minX)
        XCTAssertEqual(place.frame.minX, app.staticTexts["Coastal Radio"].frame.minX, accuracy: 1)
        shot("link-album-place-iphone")
        waitForProbe("query=|open=Night Drive", timeout: 12)
    }

    func testAddAlbumIsLeftOutForASpotifyPlaylist() {
        launch("songs")
        paste("https://open.spotify.com/playlist/mock")
        XCTAssertTrue(app.buttons["link-play-all"].appears(within: 6))
        XCTAssertFalse(app.buttons["link-add-album"].exists)
    }

    func testAddAlbumIsLeftOutWithoutAMacOrYTDLP() {
        launch("songs", ["--mac-offline", "--no-phone-links"])
        paste("https://music.youtube.com/playlist?list=OLAK5uy_mock")
        XCTAssertTrue(app.descendants(matching: .any)["link-list"].appears(within: 8) || app.buttons["link-row"].appears(within: 2))
        XCTAssertFalse(app.buttons["link-add-album"].exists)
    }
}

// MARK: Link rows and their failures

/// A link's rows, and the reminders on them when a read or a download fails or no Mac is paired.
final class SongsLinkRowTests: SongsFaceTestCase {
    func testPlaylistRowPlaysThatSong() {
        launch("songs")
        paste("https://www.youtube.com/playlist?list=PLmock")
        let row = app.buttons["link-entry.Motorway Hymn"]
        XCTAssertTrue(row.appears(within: 6))
        row.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Motorway Hymn|context=single")
    }

    func testLinkInsideTextIsFound() {
        launch("songs")
        paste("Listen to this: youtu.be/abc ")
        XCTAssertTrue(app.buttons["link-song"].appears(within: 6))
        XCTAssertFalse(app.staticTexts["No songs match"].exists)
    }

    func testUnreadableLinkShowsRetry() {
        launch("songs", ["--fail=details"])
        paste("https://example.com/page")
        XCTAssertTrue(app.buttons["Retry"].appears(within: 6))
        XCTAssertTrue(waitForLabel(app.buttons["link-row"], "No songs found"), app.buttons["link-row"].label)
        shot("link-unreadable")
        // The ✕ leaves the row that downloads the link as it is.
        app.buttons["Dismiss"].tap()
        XCTAssertFalse(app.buttons["Retry"].exists)
        XCTAssertTrue(app.buttons["link-row"].isEnabled)
    }

    func testLinkWithoutYtDlp() {
        launch("songs", ["--fail=yt-dlp", "--no-phone-links"])
        paste("https://www.youtube.com/watch?v=abc")
        XCTAssertTrue(waitForLabel(app.buttons["link-row"], "Needs yt-dlp"), app.buttons["link-row"].label)
        XCTAssertTrue(app.buttons["Retry"].exists)
    }

    func testFailedLinkShowsRetry() {
        launch("songs", ["--fail=download"])
        paste("https://www.youtube.com/watch?v=abc")
        let song = app.buttons["link-song"]
        XCTAssertTrue(song.appears(within: 6))
        song.tap()
        XCTAssertTrue(app.buttons["Retry"].appears(within: 6))
        XCTAssertTrue(waitForLabel(song, "Download failed"), song.label)
        shot("link-failed")
        app.buttons["Dismiss"].tap()
        XCTAssertFalse(app.buttons["Retry"].exists)
    }

    func testLinkWithoutAPairedMac() {
        launch("songs", ["--no-mac", "--no-phone-links"])
        paste("https://www.youtube.com/watch?v=abc")
        let pair = app.buttons["link-pair"]
        XCTAssertTrue(pair.appears(within: 3))
        XCTAssertTrue(app.staticTexts["www.youtube.com"].exists)
        shot("link-no-mac")
        pair.tap()
        XCTAssertTrue(app.navigationBars["Pair a Mac"].appears(within: 4))
    }

    func testSpotifyPlaylistWithoutAMac() {
        launch("songs", ["--no-mac", "--no-phone-links"])
        paste("https://open.spotify.com/playlist/abc")
        let head = app.descendants(matching: .any)["link-list"]
        XCTAssertTrue(head.appears(within: 6))
        XCTAssertTrue(app.buttons["link-pair"].exists)
        // Only the song that is in the library can play without a Mac.
        XCTAssertFalse(app.buttons["link-entry.Slow Signal"].isEnabled)
        XCTAssertTrue(app.buttons["link-play-all"].isEnabled)
        shot("link-spotify-no-mac")
        // The library's song is the last of the list, under the keyboard.
        let inLibrary = app.buttons["link-entry.Salt and Cedar"]
        for _ in 0 ..< 4 where !inLibrary.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(inLibrary.exists)
        XCTAssertTrue(inLibrary.isEnabled)
        XCTAssertTrue(inLibrary.label.contains("In library"), inLibrary.label)
        shot("link-spotify-no-mac-library")
        inLibrary.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Salt and Cedar|context=single")
    }
}

// MARK: Links on the iPhone

/// Links that yt-dlp reads and downloads on the iPhone, and the face with no songs.
final class SongsPhoneLinkTests: SongsFaceTestCase {

    /// Without a paired Mac, yt-dlp on the iPhone reads the link and downloads its song, with the same rows.
    func testLinkDownloadsOnTheiPhoneWithoutAMac() {
        launch("songs", ["--no-mac"])
        paste("https://www.youtube.com/watch?v=abc")
        let song = app.buttons["link-song"]
        XCTAssertTrue(song.appears(within: 6))
        XCTAssertTrue(song.label.contains("Lighthouse Keeper"), song.label)
        XCTAssertTrue(song.isEnabled)
        XCTAssertFalse(app.buttons["link-pair"].exists)
        shot("phone-link-song")
        song.tap()
        XCTAssertTrue(app.descendants(matching: .any)["link-progress"].appears(within: 3))
        shot("phone-link-progress")
        XCTAssertTrue(onPlayerFace(), "the song plays once it downloads")
        backToSongs()
        waitForProbe("song=Lighthouse Keeper|context=single")
    }

    /// While the iPhone reads the link, its row downloads on the iPhone.
    func testLinkRowSaysiPhoneWhileTheMacIsAway() {
        launch("songs", ["--mac-offline", "--link-reading"])
        paste("https://www.youtube.com/watch?v=abc")
        let row = app.buttons["link-row"]
        XCTAssertTrue(row.appears(within: 3))
        XCTAssertTrue(waitForLabel(row, "Download on iPhone"), row.label)
        XCTAssertTrue(app.descendants(matching: .any)["link-reading"].appears(within: 3))
        shot("phone-link-reading")
        row.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Lighthouse Keeper|context=single")
    }

    /// A read on the iPhone that can't reach the site turns the row red, with Retry and an ✕.
    func testPhoneReadFailureShowsRetry() {
        launch("songs", ["--no-mac", "--fail=phone-details"])
        paste("https://www.youtube.com/watch?v=abc")
        let row = app.buttons["link-row"]
        XCTAssertTrue(app.buttons["Retry"].appears(within: 6))
        XCTAssertTrue(waitForLabel(row, "Site not reachable"), row.label)
        shot("phone-link-unreachable")
        app.buttons["Dismiss"].tap()
        XCTAssertFalse(app.buttons["Retry"].exists)
        XCTAssertTrue(row.isEnabled)
    }

    /// A download on the iPhone that fails shows Download failed with Retry, and Retry downloads it again.
    func testPhoneDownloadFailureRetries() {
        launch("songs", ["--mac-offline", "--fail=phone-once"])
        paste("https://www.youtube.com/watch?v=abc")
        let song = app.buttons["link-song"]
        XCTAssertTrue(song.appears(within: 6))
        song.tap()
        XCTAssertTrue(app.buttons["Retry"].appears(within: 8))
        XCTAssertTrue(waitForLabel(song, "Download failed"), song.label)
        shot("phone-link-failed")
        app.buttons["Retry"].tap()
        XCTAssertTrue(onPlayerFace(), "the second download plays")
        backToSongs()
        waitForProbe("song=Lighthouse Keeper|context=single")
    }

    /// Spotify songs that aren't in the library download on the iPhone, through their YouTube search, and Play all
    /// queues the next ones.
    func testSpotifyPlaylistOnTheiPhone() {
        launch("songs", ["--no-mac"])
        paste("https://open.spotify.com/playlist/abc")
        let head = app.descendants(matching: .any)["link-list"]
        XCTAssertTrue(head.appears(within: 6))
        XCTAssertFalse(app.buttons["link-pair"].exists)
        XCTAssertTrue(app.buttons["link-entry.Slow Signal"].isEnabled, "not dimmed")
        shot("phone-link-spotify")
        app.buttons["link-play-all"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["link-progress"].appears(within: 3))
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Slow Signal|context=single")
        waitForProbe("queue=Tail Lights,Midnight Static", timeout: 16)
    }

    /// A Mac that answers stays first: the row downloads on the Mac even with yt-dlp on the iPhone.
    func testMacThatAnswersStaysFirst() {
        launch("songs", ["--link-reading"])
        paste("https://www.youtube.com/watch?v=abc")
        let row = app.buttons["link-row"]
        XCTAssertTrue(row.appears(within: 3))
        XCTAssertTrue(row.label.contains("Download on Studio Mac"), row.label)
    }

    // MARK: Empty

    func testEmptyStateSaysWhatToDo() {
        launch("empty")
        XCTAssertTrue(app.staticTexts["Add songs to On My iPhone › Muskey in the Files app"].appears(within: 4))
        shot("empty")
    }
}

// MARK: Settings

/// Settings and Pair a Mac.
final class SongsSettingsTests: SongsFaceTestCase {

    func testSettingsHasEverySection() {
        launch("library")
        openSettings()
        shot("settings-top")
        for label in ["Macs", "Synced folder", "Mac songs", "Song title", "Models", "My voice", "Lyrics in the car"] {
            let header = app.staticTexts[label]
            var n = 0
            while !header.exists, n < 6 { app.swipeUp(velocity: .slow); n += 1 }
            XCTAssertTrue(header.exists, "no \(label) section")
        }
        shot("settings-bottom")
        // Settings is longer than one fast swipe, so the Macs section can still be out of sight after one.
        var swipes = 0
        while !app.staticTexts["Connected"].exists, swipes < 4 { app.swipeDown(velocity: .fast); swipes += 1 }
        XCTAssertTrue(app.staticTexts["Connected"].exists)
        XCTAssertTrue(app.staticTexts["Not reachable"].exists)
    }

    func testSettingsModelDownloadShowsProgress() {
        launch("songs")
        openSettings()
        let row = app.descendants(matching: .any)["model.winds"]
        reveal(row)
        row.buttons["Download"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["model-progress.winds"].appears(within: 2))
        shot("model-progress")
        XCTAssertTrue(row.buttons["Remove"].appears(within: 4))
        row.buttons["Remove"].tap()
        XCTAssertTrue(row.buttons["Download"].appears(within: 2))
    }

    func testSettingsFailedModelDownloadShowsRetry() {
        launch("songs", ["--fail=models"])
        openSettings()
        let row = app.descendants(matching: .any)["model.notes"]
        reveal(row)
        row.buttons["Download"].tap()
        XCTAssertTrue(row.buttons["Retry"].appears(within: 4))
        XCTAssertTrue(row.staticTexts["Download failed"].exists)
        shot("model-failed")
    }

    func testSettingsSizeLimit() {
        launch("songs")
        openSettings()
        app.buttons["size-limit"].tap()
        app.buttons["25 MB"].tap()
        app.buttons["Close"].tap()
        waitForProbe("limit=25")
    }

    func testSettingsSongTitleTiles() {
        launch("songs")
        openSettings()
        for place in ["grooves", "top", "cover", "below"] {
            let tile = app.buttons["title-tile.\(place)"]
            reveal(tile)
            tile.tap()
            XCTAssertTrue(tile.isSelected)
        }
        app.buttons["title-tile.grooves"].tap()
        shot("title-tiles")
        app.buttons["Close"].tap()
        waitForProbe("title=grooves")
    }

    func testSettingsSkipButtons() {
        launch("songs")
        openSettings()
        let picker = app.buttons["skip-buttons"]
        reveal(picker)
        picker.tap()
        // The player face's Songs button has the same name, behind the sheet.
        let item = app.buttons.matching(identifier: "Songs").allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(item)
        item?.tap()
        shot("skip-buttons")
        app.buttons["Close"].tap()
        waitForProbe("skip=songs")
    }

    func testSettingsToggles() {
        launch("songs")
        openSettings()
        flip(reveal(app.switches["toggle.lyrics"]))
        flip(reveal(app.switches["toggle.live"]))
        app.buttons["Close"].tap()
        waitForProbe("lyrics=false|live=false")
    }

    func testSettingsMyVoiceLearns() {
        launch("library")
        openSettings()
        let range = app.staticTexts["voice-range"]
        reveal(range)
        XCTAssertTrue(range.label.hasSuffix("2 of 3 songs"), range.label)
    }

    func testSettingsForgetMac() {
        launch("songs")
        openSettings()
        let laptop = app.buttons["settings-mac.Laptop"]
        XCTAssertTrue(laptop.appears(within: 3))
        swipeAndTap(laptop, right: false, action: "Forget")
        XCTAssertTrue(app.buttons["settings-mac.Laptop"].disappears(within: 1))
    }

    func testPairingWithPastedLink() {
        launch("songs")
        openSettings()
        app.buttons["Pair a Mac"].tap()
        XCTAssertTrue(app.navigationBars["Pair a Mac"].appears(within: 4))
        XCTAssertTrue(app.staticTexts["No camera"].appears(within: 3))
        let field = app.textFields["pairing-link"]
        field.tap()
        field.typeText("muskey://pair?host=studio.local&key=abc")
        app.buttons["Pair"].tap()
        XCTAssertTrue(app.staticTexts["paired"].appears(within: 4))
        XCTAssertEqual(app.staticTexts["paired"].label, "Paired with Studio Mac")
        shot("paired")
    }

    func testFailedPairingShowsRetry() {
        launch("songs", ["--fail=pair"])
        openSettings()
        app.buttons["Pair a Mac"].tap()
        let field = app.textFields["pairing-link"]
        XCTAssertTrue(field.appears(within: 4))
        field.tap()
        field.typeText("muskey://pair?key=abc")
        app.buttons["Pair"].tap()
        XCTAssertTrue(app.buttons["pair-retry"].appears(within: 4))
        XCTAssertEqual(app.buttons["pair-failure"].label, "Not reachable")
        shot("pair-failed")
    }

    func testPairingWithAnotherCodeSaysSo() {
        launch("songs", ["--fail=code"])
        openSettings()
        app.buttons["Pair a Mac"].tap()
        let field = app.textFields["pairing-link"]
        XCTAssertTrue(field.appears(within: 4))
        field.tap()
        field.typeText("https://example.com/menu")
        app.buttons["Pair"].tap()
        let failure = app.buttons["pair-failure"]
        XCTAssertTrue(failure.appears(within: 4))
        XCTAssertEqual(failure.label, "Not a pairing code")
        XCTAssertFalse(app.buttons["pair-retry"].exists)
        shot("pair-wrong-code")
        failure.tap()
        XCTAssertTrue(field.appears(within: 2))
        XCTAssertEqual(field.value as? String, "https://example.com/menu")
    }
}
