import XCTest

/// The real app reads a YouTube link and downloads its song with yt-dlp on the iPhone, without a Mac. It needs the
/// network, so it runs only with `TEST_RUNNER_MUSKEY_LIVE_LINKS=1`, on a simulator that no Mac was paired with.
final class LiveLinkTests: XCTestCase {
    private var app: XCUIApplication!

    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let dir = ProcessInfo.processInfo.environment["SONGS_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let look = ProcessInfo.processInfo.environment["SONGS_LOOK"] ?? "light"
        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("live-\(look)-\(name).png"))
    }

    func testYouTubeLinkDownloadsOnTheiPhone() throws {
        guard ProcessInfo.processInfo.environment["MUSKEY_LIVE_LINKS"] == "1" else { throw XCTSkip("set TEST_RUNNER_MUSKEY_LIVE_LINKS=1") }
        app = XCUIApplication()
        app.launch()
        let controls = app.buttons["songs-controls"]
        XCTAssertTrue(controls.waitForExistence(timeout: 10))
        if !controls.isHittable, app.buttons["Songs"].exists {
            app.buttons["Songs"].tap()
            RunLoop.current.run(until: Date().addingTimeInterval(0.7))
        }
        controls.tap()
        app.buttons["songs-search"].tap()
        let search = app.textFields["search"]
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.typeText("https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        let row = app.buttons["link-row"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Download on iPhone"), row.label)
        let song = app.buttons["link-song"]
        XCTAssertTrue(song.waitForExistence(timeout: 30), "yt-dlp read the link")
        XCTAssertTrue(song.label.contains("Never Gonna Give You Up"), song.label)
        shot("song")
        song.tap()
        // The song plays on the player face once it is downloaded and written, often within a second or two, so the
        // percent may never show.
        let deadline = Date().addingTimeInterval(90)
        var playing = false
        while Date() < deadline, !playing {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            playing = !(search.exists && search.frame.height > 1 && search.isHittable) && app.buttons["Songs"].exists
        }
        XCTAssertTrue(playing, "the downloaded song plays")
        XCTAssertTrue(app.staticTexts["Never Gonna Give You Up"].waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shot("playing")
    }
}
