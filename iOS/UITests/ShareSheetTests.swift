import XCTest

/// Shares an album page from Safari to Muskey through the real Share sheet and the MuskeyShare extension, and checks
/// that Muskey comes to the front with the link on the songs face. Safari loads the page over the network, so the test
/// runs only with `TEST_RUNNER_SHARE_SHEET=1`. With `TEST_RUNNER_SONGS_SHOTS=<folder>`, each step is saved there.
final class ShareSheetTests: XCTestCase {
    private let link = "https://music.youtube.com/playlist?list=OLAK5uy_mfg6NA2Q6rWf2THgxCy4kLKAu7gSy0OrA"

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHARE_SHEET"] == "1", "needs the network: TEST_RUNNER_SHARE_SHEET=1")
    }

    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let dir = ProcessInfo.processInfo.environment["SONGS_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("share-sheet-\(name).png"))
    }

    /// The first element that exists among `candidates`, waiting up to `timeout` for one.
    private func first(_ candidates: [XCUIElement], timeout: TimeInterval) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let found = candidates.first(where: { $0.exists && $0.isHittable }) { return found }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return nil
    }

    func testShareFromSafariOpensMuskeyWithTheLink() throws {
        // Muskey runs with the mocks first, so the shared link is read the same way every time.
        let muskey = XCUIApplication()
        muskey.launchArguments = ["--mock", "--scenario=playing"]
        muskey.launch()
        XCTAssertTrue(muskey.buttons["Songs"].waitForExistence(timeout: 8))

        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.open(URL(string: link)!)
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15))
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        // YouTube asks about cookies first, and goes on to the album after Reject all, at the end of its page.
        let reject = safari.webViews.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reject all'")).firstMatch
        if reject.waitForExistence(timeout: 3) {
            var swipes = 0
            while !reject.isHittable, swipes < 8 {
                safari.webViews.firstMatch.swipeUp()
                swipes += 1
            }
            reject.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(8))
        }
        // YouTube Music's own prompt to open its app.
        if let notNow = first([safari.webViews.buttons["Not now"]], timeout: 2) {
            notNow.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        shot("safari")

        // Safari's Share is in the Page Menu, the button at the start of the address bar.
        let menu = first([safari.buttons["MoreMenuButton"], safari.buttons["Page Menu"]], timeout: 6)
        guard let menu else { return XCTFail("Safari's Page Menu never showed:\n\(safari.debugDescription)") }
        menu.tap()
        let share = first([safari.buttons["Share"], safari.cells["Share"], safari.staticTexts["Share"], safari.buttons["ShareButton"]], timeout: 6)
        guard let share else { return XCTFail("Safari's Share never showed:\n\(safari.debugDescription)") }
        share.tap()

        // Muskey's extension in the row of apps, which may need a swipe to the left to show.
        let target = safari.cells.matching(NSPredicate(format: "label == 'Muskey'")).firstMatch
        guard target.waitForExistence(timeout: 8) else { return XCTFail("Muskey isn't in the Share sheet:\n\(safari.debugDescription)") }
        var swipes = 0
        while !target.isHittable, swipes < 6 {
            let row = safari.collectionViews.containing(.cell, identifier: target.identifier).firstMatch
            row.swipeLeft()
            swipes += 1
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        shot("sheet")
        target.tap()

        XCTAssertTrue(muskey.wait(for: .runningForeground, timeout: 10), "Muskey didn't come to the front")
        XCTAssertTrue(muskey.buttons["link-add-album"].waitForExistence(timeout: 10))
        XCTAssertEqual(muskey.textFields["search"].value as? String, link)
        shot("muskey")
    }
}
