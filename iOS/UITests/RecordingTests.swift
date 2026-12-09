import XCTest

/// The recording screen with the mock studio: Record on the songs face, the dock's transport, lanes and takes, Done
/// and the list of recordings on the back of the field. `--studio=<state>` starts the mock in a state, and the
/// `--recording-*` flags open the screen without a tap.
///
/// The tests are split into classes by the part of the screen that they cover, since parallel testing gives each
/// simulator a whole class at a time. The helpers live in this base class, which has no tests of its own.
class RecordingTestCase: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: Helpers

    /// Launches on the songs face, or straight on the recording screen when `extra` has a `--recording-*` flag.
    func launch(_ extra: [String] = []) {
        app = XCUIApplication.mock(["--scenario=songs"] + extra)
        app.launch()
        if extra.contains(where: { $0.hasPrefix("--recording-") }) {
            XCTAssertTrue(element("rec-clock").appears(within: 8))
            return
        }
        let controls = app.buttons["songs-controls"]
        XCTAssertTrue(controls.appears(within: 8))
        // Right after launch the glass button can exist before it takes a touch, so the Songs button is only tapped
        // once the player face shows.
        let songs = app.buttons["Songs"]
        if poll(3, { controls.takesTouch || songs.takesTouch }), !controls.takesTouch {
            songs.tap()
            _ = poll(3) { controls.takesTouch }
        }
    }

    /// Record, in the glass controls at the bottom right of the songs face.
    var record: XCUIElement {
        let record = app.buttons["songs-record"]
        if !record.exists {
            app.buttons["songs-controls"].tap()
            XCTAssertTrue(record.appears(within: 3))
        }
        return record
    }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier]
    }

    var status: String { element("rec-status").label }

    func wait(for text: String, in identifier: String, timeout: TimeInterval = 5,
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

    func waitUntilGone(_ item: XCUIElement, timeout: TimeInterval = 4, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            // Mid-turn, an element has no point to tap and asking whether it is hittable fails the test. An element that
            // went away since the last query fails it when its frame is read, so the frame comes from a snapshot.
            guard let frame = (try? item.snapshot())?.frame else { return }
            if frame.isEmpty || !app.windows.firstMatch.frame.intersects(frame) || !item.isHittable { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail("\(item) is still on screen", file: file, line: line)
    }

    func pause(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

// MARK: Opening and the transport

/// Opening the screen, the dock's transport, and Done.
final class RecordingTransportTests: RecordingTestCase {

    func testRecordOpensScreenAndClockRuns() {
        launch()
        record.tap()
        XCTAssertTrue(element("rec-clock").appears(within: 5))
        wait(for: "Recording", in: "rec-status")
        let first = element("rec-clock").label
        pause(1.2)
        XCTAssertNotEqual(element("rec-clock").label, first, "the clock didn't move")
        XCTAssertEqual(app.buttons["rec-record"].label, "Pause")
        shot("recording")
    }

    func testPauseAndRecordAgain() {
        launch()
        record.tap()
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
        record.tap()
        wait(for: "Recording", in: "rec-status")
        pause(0.8)
        app.buttons["rec-cancel"].tap()
        XCTAssertTrue(app.buttons["rec-discard"].appears(within: 2))
        shot("discard")
        // The screen stays while the pill shows.
        XCTAssertTrue(element("rec-clock").exists)
        app.buttons["rec-discard"].tap()
        waitUntilGone(element("rec-clock"))
        XCTAssertTrue(app.buttons["songs-controls"].appears(within: 3))
    }

    func testCancelClosesAtOnceWithoutChanges() {
        launch(["--studio=paused", "--recording-screen"])
        app.buttons["rec-cancel"].tap()
        waitUntilGone(element("rec-clock"))
        XCTAssertFalse(app.buttons["rec-discard"].exists)
    }

    // MARK: Done

    func testDoneNameSaveListShowsIt() {
        // Save turns the screen to the list while the keyboard goes away. Without the turn's animation, the list
        // sometimes turns straight back, which never happens with animations on, so this test keeps them.
        launch(["--animations"])
        record.tap()
        wait(for: "Recording", in: "rec-status")
        pause(1.5)
        app.buttons["rec-done"].tap()
        let name = app.textFields["rec-name"]
        XCTAssertTrue(name.appears(within: 3))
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
        XCTAssertTrue(app.staticTexts["Saved in Recordings"].appears(within: 4))
        // Save turns the field over to the list, with the new recording on top and open.
        let row = element("rec-row-1")
        XCTAssertTrue(row.appears(within: 3))
        XCTAssertTrue(row.label.contains("Hallway take"), row.label)
        XCTAssertTrue(app.buttons["rec-after-notes"].appears(within: 2))
        XCTAssertTrue(app.buttons["rec-after-stems"].exists)
        XCTAssertTrue(app.buttons["rec-after-share"].exists)
        shot("saved")
    }

    func testKeepRecordingClosesDone() {
        launch(["--studio=paused", "--recording-done"])
        let keep = app.buttons["rec-keep"]
        XCTAssertTrue(keep.appears(within: 3))
        keep.tap()
        waitUntilGone(app.textFields["rec-name"])
        XCTAssertTrue(app.buttons["rec-record"].isHittable)
    }

    func testFailedSaveShowsRetry() {
        launch(["--studio=paused", "--recording-done", "--fail=save"])
        let save = app.buttons["rec-save"]
        XCTAssertTrue(save.appears(within: 3))
        save.tap()
        wait(for: "Retry", in: "rec-save")
        XCTAssertTrue(app.buttons["rec-save-dismiss"].exists)
        shot("save-failed")
        app.buttons["rec-save-dismiss"].tap()
        wait(for: "Save", in: "rec-save")
    }
}

// MARK: The list

/// The list of recordings, lanes and takes, the Input sheet and the failures.
final class RecordingListTests: RecordingTestCase {

    func testRowSwipeDeletesWithUndo() {
        launch(["--recording-list"])
        let row = element("rec-row-2")
        XCTAssertTrue(row.appears(within: 3))
        XCTAssertTrue(row.label.contains("Hallway chords"), row.label)
        row.swipeLeft()
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.appears(within: 2))
        delete.tap()
        XCTAssertTrue(app.staticTexts["Recording deleted"].appears(within: 3))
        wait(for: "Bridge idea", in: "rec-row-2")
        app.buttons["rec-undo"].tap()
        wait(for: "Hallway chords", in: "rec-row-2")
    }

    func testFieldTurnsOverAndBack() {
        launch(["--studio=paused", "--recording-screen"])
        let count = element("rec-list-count")
        XCTAssertFalse(count.exists && count.isHittable)
        app.buttons["rec-list"].tap()
        XCTAssertTrue(count.appears(within: 3))
        wait(for: "4", in: "rec-list-count")
        XCTAssertTrue(app.buttons["rec-list"].isSelected)
        app.buttons["rec-list"].tap()
        waitUntilGone(count)
        // A slide up on the field turns it over too.
        let field = element("rec-field")
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            .press(forDuration: 0.05, thenDragTo: field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)),
                   withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(count.appears(within: 3))
    }

    func testLongPressOnRecordOpensList() {
        launch()
        record.press(forDuration: 0.9)
        XCTAssertTrue(element("rec-list-count").appears(within: 5))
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
        XCTAssertTrue(app.buttons["rec-lane-1"].appears(within: 3))
        XCTAssertTrue(app.buttons["rec-lane-2"].exists)
        XCTAssertTrue(app.buttons["rec-lane-2"].label.contains("Overdub 1"), app.buttons["rec-lane-2"].label)
        XCTAssertTrue(element("rec-volume-2").exists)
    }

    func testDeleteLaneWithUndo() {
        launch(["--studio=lanes", "--recording-screen"])
        XCTAssertTrue(app.buttons["rec-lane-3"].appears(within: 3))
        app.buttons["rec-lane-delete"].tap()
        XCTAssertTrue(app.staticTexts["Lane deleted"].appears(within: 3))
        waitUntilGone(app.buttons["rec-lane-3"])
        app.buttons["rec-undo"].tap()
        XCTAssertTrue(app.buttons["rec-lane-3"].appears(within: 3))
    }

    func testTakeChipChoosesTake() {
        launch(["--studio=takes", "--recording-screen"])
        let third = app.buttons["rec-take-3"], first = app.buttons["rec-take-1"]
        XCTAssertTrue(third.appears(within: 3))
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
        XCTAssertTrue(app.navigationBars["Input"].appears(within: 3))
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
        record.tap()
        XCTAssertTrue(app.buttons["rec-retry"].appears(within: 5))
        XCTAssertFalse(app.buttons["rec-mode-overdub"].exists)
        shot("record-failed")
        app.buttons["rec-dismiss"].tap()
        waitUntilGone(app.buttons["rec-retry"])
        XCTAssertTrue(app.buttons["rec-mode-overdub"].appears(within: 2))
    }

    func testRefusedMicrophoneShowsOpenSettings() {
        launch(["--studio=empty", "--recording-record", "--fail=mic-denied"])
        XCTAssertTrue(app.buttons["rec-open-settings"].appears(within: 5))
        XCTAssertTrue(app.buttons["rec-dismiss"].exists)
    }
}

// MARK: Sound kinds

/// The parts of a take that the sound kinds mark, the loop and the sensitivity.
final class RecordingSoundKindsTests: RecordingTestCase {

    // The mock's first take, 1:42 long and paused at 0:52, talks to 0:06, is quiet to 0:08.5, and keeps its music from
    // 0:08.5 to 0:31, 0:34.5 to 0:57, 1:00 to 1:27 and 1:31.5 to the end. The waveform shows 1:46.08 across its width,
    // under a strip of 16 points for the loop's tabs, out of 108.

    private static let span = 106.08

    /// A point on the dock's waveform at `seconds`, in the middle of row `row` of `rows`.
    private func wavePoint(_ seconds: Double, row: Int = 0, rows: Int = 1) -> XCUICoordinate {
        let rowHeight = (108.0 - 16 - 4 * Double(rows - 1)) / Double(rows)
        let y = 16 + Double(row) * (rowHeight + 4) + rowHeight / 2
        return element("rec-wave").coordinate(withNormalizedOffset: CGVector(dx: seconds / Self.span, dy: y / 108))
    }

    private func value(_ identifier: String) -> String {
        (element(identifier).value as? String) ?? ""
    }

    private func wait(value text: String, in identifier: String, timeout: TimeInterval = 4,
                      file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if value(identifier).contains(text) { return }
            pause(0.1)
        }
        XCTFail("\(identifier) never had \(text): \(value(identifier))", file: file, line: line)
    }

    func testTapTogglesPart() {
        launch(["--studio=paused", "--recording-screen"])
        wait(value: "Music, kept, 0:34 to 0:57", in: "rec-wave")
        wavePoint(52).tap()
        wait(value: "Music, left out, 0:34 to 0:57", in: "rec-wave")
        // A tap doesn't move the playhead any more.
        XCTAssertEqual(element("rec-time").label, "0:52")
        wavePoint(52).tap()
        wait(value: "Music, kept, 0:34 to 0:57", in: "rec-wave")
        // The speech after it is left out, and a tap keeps it, which joins the two parts of the song around it.
        wavePoint(58.5).tap()
        wait(value: "Music, kept, 0:34 to 1:27", in: "rec-wave")
        shot("kinds-tapped")
    }

    func testTapTogglesPartOnItsLane() {
        launch(["--studio=lanes", "--recording-screen"])
        XCTAssertTrue(app.buttons["rec-lane-2"].appears(within: 3))
        // Paused at 1:01: the first take and the first overdub keep music there.
        wait(value: "Music, kept, 1:00 to 1:27", in: "rec-lane-1")
        wait(value: "Music, kept, 0:44 to 1:08", in: "rec-lane-2")
        wavePoint(61, row: 1, rows: 3).tap()
        wait(value: "Music, left out", in: "rec-lane-2")
        XCTAssertTrue(value("rec-lane-1").contains("Music, kept"), value("rec-lane-1"))
    }

    func testSlideMovesPlayhead() {
        launch(["--studio=paused", "--recording-screen"])
        XCTAssertEqual(element("rec-time").label, "0:52")
        wavePoint(45).press(forDuration: 0.05, thenDragTo: wavePoint(20), withVelocity: .default, thenHoldForDuration: 0.05)
        let deadline = Date().addingTimeInterval(3)
        while element("rec-time").label == "0:52", Date() < deadline { pause(0.1) }
        let time = element("rec-time").label
        XCTAssertTrue(["0:18", "0:19", "0:20", "0:21", "0:22"].contains(time), time)
        // A slide moves the playhead and keeps the parts as they were.
        wait(value: "Music, kept, 0:08 to 0:31", in: "rec-wave")
    }

    func testHoldThenSlideMakesLoop() {
        launch(["--studio=paused", "--recording-screen"])
        wait(value: "Music, kept, 0:34 to 0:57", in: "rec-wave")
        // Held past 400 ms first, away from the edges of the parts, then slid to the right.
        wavePoint(14).press(forDuration: 0.7, thenDragTo: wavePoint(26), withVelocity: .default, thenHoldForDuration: 0.1)
        wait(value: "loop 0:1", in: "rec-wave")
        let loop = value("rec-wave")
        XCTAssertTrue(loop.contains(" to 0:2"), loop)
        // The parts stay as they were.
        XCTAssertTrue(loop.contains("Music, kept, 0:34 to 0:57") || loop.contains("Music, kept, 0:08 to 0:31"), loop)
    }

    func testEdgeDragMovesPart() {
        launch(["--studio=paused", "--recording-screen"])
        wait(value: "Music, kept, 0:34 to 0:57", in: "rec-wave")
        // The start of the part at the playhead, dragged from 0:34.5 to 0:45.
        wavePoint(34.7).press(forDuration: 0.05, thenDragTo: wavePoint(45), withVelocity: .slow, thenHoldForDuration: 0.1)
        wait(value: "Music, kept, 0:4", in: "rec-wave")
        let part = value("rec-wave")
        XCTAssertTrue(part.contains("Music, kept, 0:44 to 0:57") || part.contains("Music, kept, 0:45 to 0:57"), part)
        // The playhead stayed.
        XCTAssertEqual(element("rec-time").label, "0:52")
    }

    func testSensitivityBars() {
        launch(["--studio=paused", "--recording-screen", "--hearing=speech"])
        app.buttons["rec-input"].tap()
        XCTAssertTrue(app.navigationBars["Input"].appears(within: 3))
        let silence = element("rec-sensitivity-silence"), noise = element("rec-sensitivity-noise"),
            speech = element("rec-sensitivity-speech")
        XCTAssertTrue(silence.appears(within: 3))
        for bar in [silence, noise, speech] {
            XCTAssertEqual(bar.value as? String, "50%")
        }
        shot("sensitivity")
        // A slide to the right raises a bar.
        noise.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: noise.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)),
                   withVelocity: .default, thenHoldForDuration: 0.05)
        let deadline = Date().addingTimeInterval(3)
        while value("rec-sensitivity-noise") == "50%", Date() < deadline { pause(0.1) }
        let raised = Int(value("rec-sensitivity-noise").dropLast()) ?? 0
        XCTAssertGreaterThan(raised, 60, value("rec-sensitivity-noise"))
        // A double tap puts it back in the middle.
        noise.doubleTap()
        wait(value: "50%", in: "rec-sensitivity-noise")
        // A slide to the left lowers one.
        speech.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: speech.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
                   withVelocity: .default, thenHoldForDuration: 0.05)
        let lowered = Date().addingTimeInterval(3)
        while value("rec-sensitivity-speech") == "50%", Date() < lowered { pause(0.1) }
        XCTAssertLessThan(Int(value("rec-sensitivity-speech").dropLast()) ?? 100, 40, value("rec-sensitivity-speech"))
        // The other rows are still in view under the bars.
        XCTAssertTrue(app.switches["rec-isolation"].isHittable)
        XCTAssertTrue(app.segmentedControls["rec-preroll"].isHittable)
    }

    func testHearingPillWhileRecording() {
        launch(["--studio=recording", "--recording-screen"])
        let pill = element("rec-hearing")
        XCTAssertTrue(pill.appears(within: 3))
        // The mock's new recording talks for its first 6 seconds.
        wait(value: "Speech", in: "rec-hearing")
        shot("hearing")
        app.buttons["rec-record"].tap()
        wait(for: "Paused", in: "rec-status")
        // While paused, the microphone stays open and the pill stays.
        XCTAssertTrue(pill.exists)
        app.buttons["rec-play"].tap()
        wait(for: "Playing", in: "rec-status")
        waitUntilGone(pill, timeout: 2)
    }

    func testDoneLengthCountsKeptParts() {
        launch(["--studio=kinds", "--recording-done"])
        // 0:08.5 to 0:31 and 0:34.5 to 1:27 are kept, with the speech between two parts of the song: 1:15 of 1:42.
        XCTAssertTrue(element("rec-done-length").appears(within: 3))
        XCTAssertEqual(element("rec-done-length").label, "1:15")
        XCTAssertTrue(app.buttons["rec-keep"].label == "Keep recording")
    }
}
