import XCTest

/// A link from Muskey in the Share sheet: the extension opens `muskey://link?url=…`, and the songs face shows the link
/// as if it was pasted into the search bar. These tests open that address in the mock app. `ShareSheetTests` shares
/// from Safari through the real extension. With `TEST_RUNNER_SONGS_SHOTS=<folder>`, each state is saved there as a PNG.
final class ShareLinkTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ scenario: String, _ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["--mock", "--scenario=\(scenario)"] + extra
        app.launch()
        XCTAssertTrue(app.buttons["songs-controls"].waitForExistence(timeout: 8))
    }

    private func share(_ link: String) {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        app.open(URL(string: "muskey://link?url=\(link.addingPercentEncoding(withAllowedCharacters: allowed)!)")!)
    }

    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let dir = ProcessInfo.processInfo.environment["SONGS_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("share-\(name).png"))
    }

    func testSharedAlbumShowsAddAlbum() {
        launch("songs")
        let link = "https://music.youtube.com/playlist?list=OLAK5uy_mock&si=abc"
        share(link)
        XCTAssertTrue(app.buttons["link-add-album"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["link-play-all"].exists)
        XCTAssertEqual(app.textFields["search"].value as? String, link)
        shot("album")
    }

    func testSharedLinkTurnsToTheSongs() {
        launch("playing")
        XCTAssertFalse(app.buttons["songs-controls"].isHittable)
        share("https://www.youtube.com/playlist?list=PLmock")
        XCTAssertTrue(app.buttons["link-add-album"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.textFields["search"].isHittable)
    }

    func testSharedLinkClosesSettings() {
        launch("songs", ["--sheet=settings"])
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 4))
        share("https://open.spotify.com/album/mock")
        XCTAssertTrue(app.buttons["link-add-album"].waitForExistence(timeout: 8))
    }

    func testSharedSongShowsTheSong() {
        launch("songs")
        share("https://youtu.be/abc?si=x")
        let song = app.buttons["link-song"]
        XCTAssertTrue(song.waitForExistence(timeout: 6))
        XCTAssertTrue(song.label.contains("Lighthouse Keeper"), song.label)
        XCTAssertFalse(app.buttons["link-add-album"].exists)
    }

    func testOtherAddressesAreLeftAlone() {
        launch("songs")
        app.open(URL(string: "muskey://link?url=javascript%3Aalert(1)")!)
        app.open(URL(string: "muskey://pair?link=https%3A%2F%2Fmac.example.com%3A25471%2Fpair%2Fabc")!)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertFalse(app.buttons["link-row"].exists)
        XCTAssertFalse(app.buttons["link-song"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["link-list"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["paired"].exists)
    }
}
