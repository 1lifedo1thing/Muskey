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
        // The mock search finds the mock playlist, which holds none of Open Water's songs, so it shows without an add.
        XCTAssertTrue(app.buttons["link-row"].appears(within: 8) || app.staticTexts["Night Drive"].appears(within: 8))
        shot("shelves-full-album-found")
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

    /// Full Album and Analyze fit beside Queue and More in the heading of an album.
    func testFullAlbumBesideAnalyze() {
        launch("songs", ["--shelves", "--album-view=grid", "--keys-missing"])
        openAlbum("Open Water")
        let full = reveal(app.buttons["album-full"])
        let analyze = app.buttons["analyze"]
        XCTAssertTrue(analyze.exists)
        XCTAssertTrue(full.isHittable && analyze.isHittable && app.buttons["album-queue"].isHittable)
        XCTAssertLessThan(full.frame.maxX, analyze.frame.minX)
        XCTAssertLessThan(app.buttons["album-more"].frame.maxX, app.windows.firstMatch.frame.maxX)
        shot("shelves-full-album-analyze")
    }
}
