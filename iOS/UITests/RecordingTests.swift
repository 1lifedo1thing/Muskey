import XCTest

/// The recording screen with the mock studio: Record on the songs face, the dock's transport, lanes and takes, Done
/// and the list of recordings on the back of the field. `--studio=<state>` starts the mock in a state, and the
/// `--recording-*` flags open the screen without a tap.
final class RecordingTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: Helpers

    /// Launches on the songs face, or straight on the recording screen when `extra` has a `--recording-*` flag.
    private func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["--mock", "--scenario=songs"] + extra
        app.launch()
        if extra.contains(where: { $0.hasPrefix("--recording-") }) {
            XCTAssertTrue(element("rec-clock").waitForExistence(timeout: 8))
            return
        }
        XCTAssertTrue(app.textFields["search"].waitForExistence(timeout: 8))
        if !app.textFields["search"].isHittable, app.buttons["Songs"].exists {
            app.buttons["Songs"].tap()
            RunLoop.current.run(until: Date().addingTimeInterval(0.7))
        }
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier]
    }

    private var status: String { element("rec-status").label }

    private func wait(for text: String, in identifier: String, timeout: TimeInterval = 5,
                      file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let item = element(identifier)
            if item.exists, item.label.contains(text) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail("\(identifier) never read \(text): \(element(identifier).exists ? element(identifier).label : "missing")",
                file: file, line: line)
    }

    private func waitUntilGone(_ item: XCUIElement, timeout: TimeInterval = 4, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !item.exists || !item.isHittable { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail("\(item) is still on screen", file: file, line: line)
    }

    private func pause(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: Opening and the transport

    func testRecordOpensScreenAndClockRuns() {
        launch()
        app.buttons["songs-record"].tap()
        XCTAssertTrue(element("rec-clock").waitForExistence(timeout: 5))
        wait(for: "Recording", in: "rec-status")
        let first = element("rec-clock").label
        pause(1.2)
        XCTAssertNotEqual(element("rec-clock").label, first, "the clock didn't move")
        XCTAssertEqual(app.buttons["rec-record"].label, "Pause")
        shot("recording")
    }

    func testPauseAndRecordAgain() {
        launch()
        app.buttons["songs-record"].tap()
        wait(for: "Recording", in: "rec-status")
        pause(1)
        app.buttons["rec-record"].tap()
        wait(for: "Paused", in: "rec-status")
        let paused = element("rec-clock").label
        pause(0.8)
        XCTAssertEqual(element("rec-clock").label, paused, "the clock moved while paused")
        XCTAssertTrue(app.buttons["rec-play"].isEnabled)
        XCTAssertTrue(app.buttons["rec-done"].isEnabled)
        app.buttons["rec-record"].tap()
        wait(for: "Recording", in: "rec-status")
        pause(0.8)
        XCTAssertNotEqual(element("rec-clock").label, paused)
    }

    func testDiscardPillClosesScreen() {
        launch()
        app.buttons["songs-record"].tap()
        wait(for: "Recording", in: "rec-status")
        pause(0.8)
        app.buttons["rec-cancel"].tap()
        XCTAssertTrue(app.buttons["rec-discard"].waitForExistence(timeout: 2))
        shot("discard")
        // The screen stays while the pill shows.
        XCTAssertTrue(element("rec-clock").exists)
        app.buttons["rec-discard"].tap()
        waitUntilGone(element("rec-clock"))
        XCTAssertTrue(app.buttons["songs-record"].waitForExistence(timeout: 3))
    }

    func testCancelClosesAtOnceWithoutChanges() {
        launch(["--studio=paused", "--recording-screen"])
        app.buttons["rec-cancel"].tap()
        waitUntilGone(element("rec-clock"))
        XCTAssertFalse(app.buttons["rec-discard"].exists)
    }

    // MARK: Done

    func testDoneNameSaveListShowsIt() {
        launch()
        app.buttons["songs-record"].tap()
        wait(for: "Recording", in: "rec-status")
        pause(1.5)
        app.buttons["rec-done"].tap()
        let name = app.textFields["rec-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        wait(for: "Paused", in: "rec-status")
        XCTAssertTrue(app.buttons["rec-autotrim"].exists)
        XCTAssertTrue(element("rec-trim-start").exists)
        XCTAssertTrue(element("rec-trim-end").exists)
        shot("done")
        name.tap()
        let old = (name.value as? String) ?? ""
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count + 2))
        name.typeText("Hallway take")
        app.buttons["rec-save"].tap()
        XCTAssertTrue(app.staticTexts["Saved in Recordings"].waitForExistence(timeout: 4))
        // Save turns the field over to the list, with the new recording on top and open.
        let row = element("rec-row-1")
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        XCTAssertTrue(row.label.contains("Hallway take"), row.label)
        XCTAssertTrue(app.buttons["rec-after-notes"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["rec-after-stems"].exists)
        XCTAssertTrue(app.buttons["rec-after-share"].exists)
        shot("saved")
    }

    func testKeepRecordingClosesDone() {
        launch(["--studio=paused", "--recording-done"])
        let keep = app.buttons["rec-keep"]
        XCTAssertTrue(keep.waitForExistence(timeout: 3))
        keep.tap()
        waitUntilGone(app.textFields["rec-name"])
        XCTAssertTrue(app.buttons["rec-record"].isHittable)
    }

    func testFailedSaveShowsRetry() {
        launch(["--studio=paused", "--recording-done", "--fail=save"])
        let save = app.buttons["rec-save"]
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        save.tap()
        wait(for: "Retry", in: "rec-save")
        XCTAssertTrue(app.buttons["rec-save-dismiss"].exists)
        shot("save-failed")
        app.buttons["rec-save-dismiss"].tap()
        wait(for: "Save", in: "rec-save")
    }

    // MARK: The list

    func testRowSwipeDeletesWithUndo() {
        launch(["--recording-list"])
        let row = element("rec-row-2")
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        XCTAssertTrue(row.label.contains("Hallway chords"), row.label)
        row.swipeLeft()
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 2))
        delete.tap()
        XCTAssertTrue(app.staticTexts["Recording deleted"].waitForExistence(timeout: 3))
        wait(for: "Bridge idea", in: "rec-row-2")
        app.buttons["rec-undo"].tap()
        wait(for: "Hallway chords", in: "rec-row-2")
    }

    func testFieldTurnsOverAndBack() {
        launch(["--studio=paused", "--recording-screen"])
        let count = element("rec-list-count")
        XCTAssertFalse(count.exists && count.isHittable)
        app.buttons["rec-list"].tap()
        XCTAssertTrue(count.waitForExistence(timeout: 3))
        wait(for: "4", in: "rec-list-count")
        XCTAssertTrue(app.buttons["rec-list"].isSelected)
        app.buttons["rec-list"].tap()
        waitUntilGone(count)
        // A slide up on the field turns it over too.
        let field = element("rec-field")
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            .press(forDuration: 0.05, thenDragTo: field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)),
                   withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(count.waitForExistence(timeout: 3))
    }

    func testLongPressOnRecordOpensList() {
        launch()
        app.buttons["songs-record"].press(forDuration: 0.9)
        XCTAssertTrue(element("rec-list-count").waitForExistence(timeout: 5))
        wait(for: "Paused", in: "rec-status")
        XCTAssertTrue(element("rec-row-1").exists)
        XCTAssertEqual(app.buttons["rec-record"].label, "Record")
    }

    // MARK: Lanes and takes

    func testOverdubCreatesSecondLane() {
        launch(["--studio=paused", "--recording-screen"])
        XCTAssertTrue(app.buttons["rec-mode-overdub"].isSelected)
        XCTAssertFalse(app.buttons["rec-lane-1"].exists)
        app.buttons["rec-record"].tap()
        // Recording over earlier audio counts in first.
        wait(for: "Pre-roll", in: "rec-status")
        wait(for: "Recording", in: "rec-status", timeout: 5)
        wait(for: "Overdub", in: "rec-over")
        pause(1)
        app.buttons["rec-record"].tap()
        wait(for: "Paused", in: "rec-status")
        XCTAssertTrue(app.buttons["rec-lane-1"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["rec-lane-2"].exists)
        XCTAssertTrue(app.buttons["rec-lane-2"].label.contains("Overdub 1"), app.buttons["rec-lane-2"].label)
        XCTAssertTrue(element("rec-volume-2").exists)
    }

    func testDeleteLaneWithUndo() {
        launch(["--studio=lanes", "--recording-screen"])
        XCTAssertTrue(app.buttons["rec-lane-3"].waitForExistence(timeout: 3))
        app.buttons["rec-lane-delete"].tap()
        XCTAssertTrue(app.staticTexts["Lane deleted"].waitForExistence(timeout: 3))
        waitUntilGone(app.buttons["rec-lane-3"])
        app.buttons["rec-undo"].tap()
        XCTAssertTrue(app.buttons["rec-lane-3"].waitForExistence(timeout: 3))
    }

    func testTakeChipChoosesTake() {
        launch(["--studio=takes", "--recording-screen"])
        let third = app.buttons["rec-take-3"], first = app.buttons["rec-take-1"]
        XCTAssertTrue(third.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["rec-take-4"].exists)
        XCTAssertTrue(third.isSelected)
        XCTAssertTrue(element("rec-loop").exists)
        first.tap()
        let deadline = Date().addingTimeInterval(3)
        while !first.isSelected, Date() < deadline { pause(0.1) }
        XCTAssertTrue(first.isSelected)
        XCTAssertFalse(third.isSelected)
    }

    // MARK: Input and failures

    func testInputSheetControls() {
        launch(["--studio=paused", "--recording-screen"])
        app.buttons["rec-input"].tap()
        XCTAssertTrue(app.navigationBars["Input"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["iPhone Microphone"].exists || app.staticTexts["iPhone Microphone"].exists)
        let monitor = app.switches["rec-monitor"]
        XCTAssertTrue(monitor.exists)
        XCTAssertFalse(monitor.isEnabled)
        XCTAssertTrue(app.staticTexts["Headphones only"].exists)
        let isolation = app.switches["rec-isolation"]
        XCTAssertEqual(isolation.value as? String, "0")
        isolation.switches.firstMatch.exists ? isolation.switches.firstMatch.tap() : isolation.tap()
        XCTAssertEqual(isolation.value as? String, "1")
        let preroll = app.segmentedControls["rec-preroll"]
        XCTAssertTrue(preroll.buttons["2 s"].isSelected)
        preroll.buttons["4 s"].tap()
        XCTAssertTrue(preroll.buttons["4 s"].isSelected)
        let gain = app.sliders["rec-gain"]
        XCTAssertEqual(gain.value as? String, "0 dB")
        gain.adjust(toNormalizedSliderPosition: 0.75)
        wait(for: "+", in: "rec-gain-value")
        XCTAssertTrue(element("rec-level").exists)
        shot("input")
        app.buttons["rec-input-close"].tap()
        waitUntilGone(app.navigationBars["Input"])
    }

    func testFailedRecordShowsRetry() {
        launch(["--fail=record"])
        app.buttons["songs-record"].tap()
        XCTAssertTrue(app.buttons["rec-retry"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["rec-mode-overdub"].exists)
        shot("record-failed")
        app.buttons["rec-dismiss"].tap()
        waitUntilGone(app.buttons["rec-retry"])
        XCTAssertTrue(app.buttons["rec-mode-overdub"].waitForExistence(timeout: 2))
    }

    func testRefusedMicrophoneShowsOpenSettings() {
        launch(["--studio=empty", "--recording-record", "--fail=mic-denied"])
        XCTAssertTrue(app.buttons["rec-open-settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["rec-dismiss"].exists)
    }
}
