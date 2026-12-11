import XCTest

/// Singles and Live in the songs face, and Full Album on an album made of songs downloaded one at a time.
final class SongsShelvesTests: SongsFaceTestCase {
    func testSinglesLiveAndFullAlbum() {
        launch("songs", ["--shelves", "--album-view=grid"])
        XCTAssertTrue(reveal(app.buttons["album-tile.Singles"]).exists)
        XCTAssertTrue(reveal(app.buttons["album-tile.Live"]).exists)
        XCTAssertFalse(app.buttons["album-tile.Harbour Song"].exists, "a single song's album is in Singles")
        XCTAssertFalse(app.buttons["album-tile.iPhone"].exists, "songs without an album are in Singles")
        shot("shelves-grid")

        openAlbum("Singles")
        XCTAssertTrue(reveal(app.buttons["album-queue"]).exists)
        XCTAssertFalse(app.buttons["album-full"].exists, "Singles has no Full Album")
        shot("shelves-singles")
        app.collectionViews.firstMatch.swipeDown(velocity: .fast)

        openAlbum("Open Water")
        let full = reveal(app.buttons["album-full"])
        XCTAssertTrue(full.exists)
        shot("shelves-full-album")
        full.tap()
        // The search finds a playlist that holds none of Open Water's songs, and then Open Water, which the iPhone adds
        // although the Studio Mac answers, since the Mac would download the four songs again.
        let place = app.staticTexts["link-album-place"]
        XCTAssertTrue(place.appears(within: 10))
        XCTAssertTrue(place.label.hasPrefix("Downloading on this iPhone"), place.label)
        shot("shelves-full-album-found")
        // Once the add ends, the search closes and the songs face shows the added album. The songs that it added
        // have stopped moving the albums by then.
        XCTAssertTrue(place.disappears(within: 20))
        XCTAssertTrue(app.buttons["search-close"].disappears(within: 5))
        // The songs of the album take their track numbers from the album that was found, so Full Album hides.
        openAlbum("Open Water")
        XCTAssertTrue(reveal(app.buttons["album-queue"]).exists)
        XCTAssertTrue(app.staticTexts["Breakwater"].exists, "Open Water is the album that opened")
        XCTAssertFalse(app.buttons["album-full"].exists)
        shot("shelves-full-album-numbered")
    }

    func testFullAlbumThatFindsNothing() {
        launch("songs", ["--shelves", "--album-view=grid", "--fail=phone-search"])
        openAlbum("Open Water")
        reveal(app.buttons["album-full"]).tap()
        XCTAssertTrue(app.descendants(matching: .any)["control-failure"].appears(within: 5))
        XCTAssertEqual(app.descendants(matching: .any)["control-failure"].label, "Album not found")
        shot("shelves-full-album-not-found")
        app.buttons["control-dismiss"].tap()
        XCTAssertTrue(app.buttons["album-full"].appears(within: 3))
    }

    /// Full Album and Analyze fit beside More in the heading of an album, Queue moves into the More menu, and the
    /// artist's name keeps the width that it has in the heading of Singles.
    func testFullAlbumBesideAnalyze() {
        launch("songs", ["--shelves", "--album-view=grid", "--keys-missing"])
        openAlbum("Singles")
        let artist = app.buttons["artist-play.Ada Vale"].firstMatch
        XCTAssertTrue(reveal(artist).exists)
        let width = artist.frame.width

        openAlbum("Open Water")
        let full = reveal(app.buttons["album-full"])
        let analyze = app.buttons["analyze"]
        XCTAssertTrue(analyze.exists)
        XCTAssertTrue(full.isHittable && analyze.isHittable)
        XCTAssertFalse(app.buttons["album-queue"].exists)
        XCTAssertLessThan(full.frame.maxX, analyze.frame.minX)
        XCTAssertLessThan(app.buttons["album-more"].frame.maxX, app.windows.firstMatch.frame.maxX)
        XCTAssertEqual(app.buttons["artist-play.Ada Vale"].firstMatch.frame.width, width, accuracy: 1)
        shot("shelves-full-album-analyze")

        app.buttons["album-more"].tap()
        XCTAssertTrue(app.buttons["Queue Album"].appears(within: 3))
        shot("shelves-full-album-more")
    }
}
