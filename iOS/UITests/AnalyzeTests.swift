import XCTest

/// Analyze on the back of the record: the keys of the album's songs come in one by one, the song that plays first, a
/// stop and another Analyze that goes on. With `--keys-missing` the mock songs have no keys, and Analyze finds them.
final class TrackListAnalyzeTests: PlayerFaceTestCase {
    private func row(_ title: String) -> XCUIElement { element("track-\(title)") }

    /// Waits until the Analyze pill says that some songs have a key and some don't yet, for at most `timeout` seconds.
    private func waitForSomeKeys(timeout: TimeInterval = 6) {
        waitFor(timeout: timeout) {
            let value = self.element("analyze-progress").value as? String ?? ""
            return value == "1 of 4 keys" || value == "2 of 4 keys"
        }
    }

    func testKeysComeInOneByOne() {
        launch("--tracks", "--keys-missing")
        XCTAssertTrue(element("tracks").appears(within: 3))
        let analyze = element("analyze")
        XCTAssertTrue(analyze.appears(within: 3))
        XCTAssertFalse(row("Glass Orchard").label.contains("F#m"))
        trackShot("analyze-idle")
        analyze.tap()
        waitForSomeKeys()
        XCTAssertTrue(element("key-reading").exists || element("key-waiting").exists)
        XCTAssertTrue(row("Glass Orchard").label.contains("Key not found yet"), row("Glass Orchard").label)
        trackShot("analyze-running")
        // Once every song has a key, Analyze goes away.
        waitFor(timeout: 8) { !self.element("analyze-progress").exists }
        XCTAssertFalse(element("analyze").exists)
        XCTAssertFalse(element("key-waiting").exists)
        XCTAssertFalse(row("Glass Orchard").label.contains("Key not found yet"), row("Glass Orchard").label)
        trackShot("analyze-done")
    }

    func testThePlayingSongGetsItsKeyFirst() {
        launch("--tracks", "--keys-missing")
        XCTAssertTrue(element("tracks").appears(within: 3))
        row("Northbound").tap()
        waitFor { self.element("record").isHittable && self.element("title").label.contains("Northbound") }
        drag(element("record"), by: CGVector(dx: 0, dy: -200))
        XCTAssertTrue(element("tracks").appears(within: 3))
        element("analyze").tap()
        waitForSomeKeys()
        XCTAssertFalse(row("Northbound").label.contains("Key not found yet"), row("Northbound").label)
        XCTAssertTrue(row("Glass Orchard").label.contains("Key not found yet"), row("Glass Orchard").label)
    }

    func testAStopKeepsTheKeysAndAnalyzeGoesOn() {
        launch("--tracks", "--keys-missing")
        XCTAssertTrue(element("tracks").appears(within: 3))
        element("analyze").tap()
        waitForSomeKeys()
        element("analyze-progress").tap()
        XCTAssertTrue(element("analyze").appears(within: 3))
        XCTAssertFalse(element("key-waiting").exists)
        XCTAssertFalse(row("Paper Lanterns").label.contains("Key not found yet"), row("Paper Lanterns").label)
        // Another Analyze counts from the keys that are there.
        element("analyze").tap()
        let progress = element("analyze-progress")
        XCTAssertTrue(progress.appears(within: 2))
        XCTAssertNotEqual(progress.value as? String, "0 of 4 keys")
        waitFor(timeout: 8) { !self.element("analyze-progress").exists }
        XCTAssertFalse(element("analyze").exists)
    }

    func testSongsWithKeysShowNoAnalyze() {
        launch("--tracks")
        XCTAssertTrue(element("tracks").appears(within: 3))
        XCTAssertFalse(element("analyze").exists)
    }

    /// Saved like the songs face's shots, with `TEST_RUNNER_SONGS_SHOTS=<folder>`.
    private func trackShot(_ name: String) {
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
}

/// Analyze in an open album of the songs face: Mac songs get their keys from the Mac, and the songs of a Mac that
/// doesn't answer are left alone.
final class SongsAnalyzeTests: SongsFaceTestCase {
    func testMacSongsGetTheirKeysFromTheMac() {
        launch("songs", ["--keys-missing", "--album-view=grid"])
        openAlbum("Field Notes")
        let analyze = reveal(app.buttons["analyze"])
        shot("analyze-album-idle")
        analyze.tap()
        let progress = app.buttons["analyze-progress"]
        XCTAssertTrue(progress.appears(within: 2))
        shot("analyze-album-running")
        XCTAssertTrue(progress.disappears(within: 8))
        XCTAssertFalse(app.buttons["analyze"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["key-waiting"].exists)
        shot("analyze-album-done")
    }

    func testSongsOfAMacThatIsAwayAreLeftAlone() {
        launch("songs", ["--keys-missing", "--album-view=grid", "--mac-offline"])
        openAlbum("Field Notes")
        XCTAssertTrue(reveal(app.buttons["album-queue"]).exists)
        XCTAssertFalse(app.buttons["analyze"].exists)
        // The iPhone's own album can still be analysed.
        app.collectionViews.firstMatch.swipeDown(velocity: .fast)
        openAlbum("Low Tide")
        XCTAssertTrue(reveal(app.buttons["analyze"]).exists)
    }
}
