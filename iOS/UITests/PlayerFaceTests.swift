import XCTest

/// Every gesture of the player face, with the mock engine. The state of the player is read back from the
/// accessibility values: the ring says the key, the waveform the position, the record From the start and Repeat song.
///
/// The tests are split into classes by the part of the face that they cover, since parallel testing gives each
/// simulator a whole class at a time. The helpers are at the end, in an extension of this base class.
class PlayerFaceTestCase: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }
}

// MARK: Record

/// Taps, double taps, presses and slides on the record, and the page turns that they make.
final class PlayerRecordTests: PlayerFaceTestCase {

    func testTapOnRecordPausesAndPlays() {
        launch()
        let record = element("record")
        waitFor { record.label == "Pause" }
        record.tap()
        waitFor { record.label == "Play" }
        record.tap()
        waitFor { record.label == "Pause" }
    }

    func testDoubleTapOnLabelFadesOutThenStartsOver() {
        launch("--seek=40")
        waitFor { self.elapsed() >= 40 }
        element("record").doubleTap()
        waitFor(timeout: 1.5) { self.value("record") == "Starting over" }
        // The song plays on while it fades out, then starts over at the third second.
        XCTAssertGreaterThanOrEqual(elapsed(), 40)
        waitFor(timeout: 6) { self.elapsed() < 3 && self.value("record").isEmpty && self.element("record").label == "Pause" }
    }

    func testTapDuringStartOverKeepsPlaying() {
        launch("--seek=40")
        let record = element("record")
        record.doubleTap()
        waitFor(timeout: 1.5) { self.value("record") == "Starting over" }
        record.tap()
        waitFor(timeout: 2) { self.value("record").isEmpty }
        sleep(4)
        XCTAssertGreaterThan(elapsed(), 40)
        XCTAssertEqual(record.label, "Pause")
    }

    func testDoubleTapOnSidesPlaysNextAndPreviousSong() {
        launch()
        let record = element("record")
        waitFor { self.element("title").label.contains("Paper Lanterns") }
        record.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).doubleTap()
        waitFor { self.element("title").label.contains("Salt and Cedar") }
        // The groove waits for a second tap before it plays or pauses, so a skip never pauses on the way.
        XCTAssertEqual(record.label, "Pause")
        record.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).doubleTap()
        waitFor { self.element("title").label.contains("Paper Lanterns") }
        XCTAssertNotEqual(value("record"), "Starting over")
        XCTAssertEqual(record.label, "Pause")
    }

    func testDoubleTapOnGrooveTopStartsOverWithoutPausing() {
        launch("--seek=40")
        let record = element("record")
        waitFor { self.elapsed() >= 40 }
        record.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).doubleTap()
        waitFor(timeout: 1.5) { self.value("record") == "Starting over" }
        XCTAssertEqual(record.label, "Pause")
        waitFor(timeout: 6) { self.elapsed() < 3 && self.value("record").isEmpty && record.label == "Pause" }
    }

    func testTapOnGroovePausesOnceNoSecondTapCame() {
        launch()
        let record = element("record")
        waitFor { record.label == "Pause" }
        record.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        waitFor(timeout: 1.5) { record.label == "Play" }
        record.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
        waitFor(timeout: 1.5) { record.label == "Pause" }
    }

    func testLongPressOnRecordRepeatsSong() {
        launch()
        let record = element("record")
        record.press(forDuration: 0.8)
        waitFor { self.value("record") == "Repeat song" }
        record.press(forDuration: 0.8)
        waitFor { self.value("record").isEmpty }
    }

    /// A slide down brings the lyrics onto the disc, and the page stays where it is: UI tests list the elements of a
    /// face that turned away too, so a turned page shows as a Songs button that no touch reaches any more.
    func testSlideDownOnRecordShowsLyricsAndSwipeBringsRecordBack() {
        launch()
        drag(element("record"), by: CGVector(dx: 0, dy: 200))
        XCTAssertTrue(element("lyrics").appears(within: 3))
        XCTAssertTrue(element("songsButton").isHittable)
        XCTAssertFalse(element("tracks").exists)
        element("lyrics").swipeRight()
        XCTAssertTrue(element("record").appears(within: 3))
        XCTAssertTrue(element("title").label.contains("Paper Lanterns"))
    }

    /// The record follows a finger that slides it sideways: released towards the left, it plays the next song, and
    /// released towards the right, the previous one.
    func testSlideSidewaysOnRecordChangesSong() {
        launch()
        let title = element("title")
        waitFor { title.label.contains("Paper Lanterns") }
        drag(element("record"), by: CGVector(dx: -150, dy: 0))
        waitFor { title.label.contains("Salt and Cedar") }
        XCTAssertFalse(element("lyrics").exists)
        XCTAssertEqual(element("record").label, "Pause")
        drag(element("record"), by: CGVector(dx: 150, dy: 0))
        waitFor { title.label.contains("Paper Lanterns") }
        XCTAssertTrue(element("songsButton").isHittable)
    }

    /// The title and the record follow the same finger. A slow slide on the title that stops past a third of the way
    /// to the edge skips when it lifts, and a short slide that stops springs back and keeps the song.
    func testSlideOnTitleSkipsOnlyPastAThird() {
        launch()
        let title = element("title")
        waitFor { title.label.contains("Paper Lanterns") }
        let start = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -30, dy: 0)), withVelocity: .slow,
                    thenHoldForDuration: 0.4)
        XCTAssertFalse(poll(1.5) { !title.label.contains("Paper Lanterns") }, title.label)
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -110, dy: 0)), withVelocity: .slow,
                    thenHoldForDuration: 0.4)
        waitFor { title.label.contains("Salt and Cedar") }
    }

    func testSlideUpOnRecordShowsTracksAndSwipeBringsRecordBack() {
        launch()
        drag(element("record"), by: CGVector(dx: 0, dy: -200))
        XCTAssertTrue(element("tracks").appears(within: 3))
        XCTAssertEqual(element("tracksName").label, "Low Tide")
        XCTAssertTrue(element("track-Paper Lanterns").isSelected)
        XCTAssertTrue(element("track-Glass Orchard").exists)
        element("tracks").swipeLeft()
        waitFor { self.element("record").isHittable }
        waitFor { !self.element("tracks").exists }
    }

    func testTapOnTrackPlaysItAndTurnsBack() {
        launch("--tracks")
        XCTAssertTrue(element("tracks").appears(within: 3))
        element("track-Northbound").tap()
        waitFor { self.element("record").isHittable && self.element("title").label.contains("Northbound") }
    }

    func testPullDownPastTopOfTracksTurnsBack() {
        launch("--tracks")
        let tracks = element("tracks")
        XCTAssertTrue(tracks.appears(within: 3))
        drag(tracks, by: CGVector(dx: 0, dy: 260))
        waitFor { self.element("record").isHittable }
    }

    /// The list's heading doesn't scroll, so a short slide down on it turns back while the list is scrolled anywhere.
    func testSlideDownOnTracksHeadingTurnsBack() {
        launch("--tracks")
        let name = element("tracksName")
        XCTAssertTrue(name.appears(within: 3))
        drag(name, by: CGVector(dx: 0, dy: 90))
        waitFor { self.element("record").isHittable }
    }

    func testSongsButtonTurnsThePage() {
        launch()
        // The waveform shows a moment before the record takes a touch.
        XCTAssertTrue(poll(3) { self.element("record").takesTouch })
        element("songsButton").tap()
        waitFor { !self.element("record").isHittable }
    }

    func testSwipeFromTheEdgesTurnsToTheSongs() {
        for start in [0.003, 0.997] {
            launch()
            XCTAssertTrue(poll(3) { self.element("record").takesTouch })
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.5))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: start < 0.5 ? 0.6 : 0.4, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
            waitFor { !self.element("record").isHittable }
        }
    }
}

// MARK: Lyrics

/// The lyrics under the record and on the full screen, and their buttons.
final class PlayerLyricsTests: PlayerFaceTestCase {

    /// A tap on a line plays the song from a second before the line starts, and leaves a paused song paused.
    func testTapOnLyricSeeksToASecondBeforeIt() {
        launch("--scenario=lyrics", "--paused")
        let line = element("lyric-2")
        XCTAssertTrue(line.appears(within: 4))
        line.tap()
        // The third line starts at 17 seconds.
        waitFor { self.elapsed() == 16 }
        XCTAssertEqual(element("playButton").label, "Play")
    }

    /// A swipe sideways that starts and ends over a line brings the record back, and the song stays where it was, since
    /// the finger that lifts over the line was a swipe, not a tap on it.
    func testSwipeSidewaysOverALineBringsRecordBackWithoutPlayingFromIt() {
        launch("--scenario=lyrics", "--paused", "--seek=30")
        let line = element("lyric-4")
        XCTAssertTrue(line.appears(within: 4))
        waitFor { self.elapsed() == 30 }
        let start = line.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 120, dy: 0)), withVelocity: .default, thenHoldForDuration: 0)
        XCTAssertTrue(element("record").appears(within: 3))
        // The fifth line starts at 26 seconds, so a tap on it would have played from 25.
        XCTAssertEqual(elapsed(), 30)
    }

    /// Lines that a finger scrolled stay there while the song plays on, and scroll back to the current line after 10
    /// seconds without a touch.
    func testScrolledLyricsStayUntilTenSecondsWithoutATouch() {
        launch("--scenario=lyrics", "--long-lyrics", "--seek=20")
        let lyrics = element("lyrics")
        // The third line starts at 17 seconds.
        XCTAssertTrue(element("lyric-2").appears(within: 4))
        let start = lyrics.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -400)), withVelocity: .slow, thenHoldForDuration: 0.1)
        func shown(_ id: String) -> Bool {
            let line = element(id)
            return line.exists && line.frame.midY > lyrics.frame.minY && line.frame.midY < lyrics.frame.maxY
        }
        waitFor { shown("lyric-10") }
        // A line later in the song, lines that follow it would be back near the fourth one.
        Thread.sleep(forTimeInterval: 6)
        XCTAssertTrue(shown("lyric-10"), "the lyrics scrolled back before 10 seconds")
        XCTAssertGreaterThan(elapsed(), 25)
        // The lines scroll back after 30.5 seconds, where the sixth line starts, with the seventh under it.
        waitFor(timeout: 10) { !shown("lyric-10") && shown("lyric-6") }
    }

    /// The lines scroll with a swipe up or down, so a swipe up or down that starts on the credit, or on the title below
    /// it, brings the record back.
    func testSwipeUpOrDownFromTheCreditBringsRecordBack() {
        launch("--scenario=lyrics")
        let credit = element("lyricsCredit")
        XCTAssertTrue(credit.appears(within: 4))
        drag(credit, by: CGVector(dx: 0, dy: -160))
        XCTAssertTrue(element("record").appears(within: 3))
        drag(element("record"), by: CGVector(dx: 0, dy: 200))
        XCTAssertTrue(element("lyricsCredit").appears(within: 3))
        // Below the credit, on the song's title.
        drag(element("title"), by: CGVector(dx: 0, dy: 160))
        XCTAssertTrue(element("record").appears(within: 3))
    }

    func testTapOnFullScreenLyricSeeksToASecondBeforeIt() {
        launch("--scenario=lyrics", "--lyrics-full", "--paused", "--seek=30")
        XCTAssertTrue(element("lyricsFull").appears(within: 4))
        let line = element("lyric-6")
        XCTAssertTrue(line.appears(within: 3))
        line.tap()
        // The seventh line starts at 35 seconds.
        waitFor { self.elapsed() == 34 }
    }

    /// A tap away from the lines plays or pauses: before the first line is sung, the space above it has no line.
    func testTapOnLyricsPlaysAndPauses() {
        launch("--scenario=lyrics")
        let lyrics = element("lyrics")
        XCTAssertTrue(element("lyric-0").appears(within: 4))
        let play = element("playButton")
        waitFor { play.label == "Pause" }
        let above = lyrics.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        above.tap()
        waitFor { play.label == "Play" }
        above.tap()
        waitFor { play.label == "Pause" }
    }

    func testTapOnFullScreenLyricsPlaysAndPauses() {
        launch("--scenario=lyrics", "--lyrics-full")
        let full = element("lyricsFull")
        XCTAssertTrue(element("lyric-0").appears(within: 4))
        let play = element("playButton")
        waitFor { play.label == "Pause" }
        full.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).tap()
        waitFor { play.label == "Play" }
    }

    /// The full screen lyrics open on the line that the disc showed, far down the song, without scrolling there from
    /// the first line: no look at the lyrics while they zoom in finds the first line on screen.
    func testFullScreenLyricsOpenOnTheCurrentLine() {
        launch("--scenario=lyrics", "--long-lyrics", "--seek=100", "--paused", "--animations")
        // The 21st line starts at 98 seconds.
        XCTAssertTrue(element("lyric-20").appears(within: 4))
        element("lyrics").pinch(withScale: 2.5, velocity: 2)
        let full = element("lyricsFull")
        XCTAssertTrue(full.appears(within: 3))
        let first = element("lyric-0")
        let deadline = Date().addingTimeInterval(1.5)
        var looks = 0
        while Date() < deadline {
            let area = full.frame
            XCTAssertFalse(first.exists && first.frame.intersects(area), "the first line is on screen")
            // While the zoom runs, both faces hold the line, so this can be either of them, drawn at another scale.
            let current = element("lyric-20")
            let line = current.exists ? current.frame : .null
            XCTAssertTrue(line.midY > area.minY && line.midY < area.maxY, "the current line is off screen: \(line) in \(area)")
            looks += 1
        }
        XCTAssertGreaterThan(looks, 2)
        // The zoom ends with the disc's lyrics gone.
        XCTAssertTrue(element("lyrics").disappears(within: 2))
    }

    func testKeyPillHidesTheShiftBeforeTheKeyChanges() {
        launch("--scenario=lyrics")
        XCTAssertTrue(element("lyrics").appears(within: 4))
        let pill = element("keyPill")
        XCTAssertTrue(pill.appears(within: 3))
        XCTAssertFalse(pill.label.contains("0"))
        element("keyUp").tap()
        waitFor { pill.label.contains("+1") }
    }

    func testLyricsRetryAfterUnavailable() {
        launch("--scenario=lyrics", "--lyrics-unavailable")
        let retry = element("lyricsRetry")
        XCTAssertTrue(retry.appears(within: 4))
        retry.tap()
        XCTAssertTrue(element("lyric-0").appears(within: 4))
        XCTAssertTrue(element("lyricsCredit").exists)
    }

    func testLyricsThatNoSourceHasAreTranscribed() {
        launch("--scenario=lyrics", "--mock-write")
        // The mock writes them in 6 seconds, with its progress in the pill.
        let writing = element("lyricsWriting")
        XCTAssertTrue(writing.appears(within: 4))
        XCTAssertTrue(writing.label.hasPrefix("Transcribing lyrics"), writing.label)
        XCTAssertTrue(element("lyric-0").appears(within: 10))
        XCTAssertEqual(element("lyricsCredit").label, "Transcribed by Apple speech")
        XCTAssertFalse(element("lyricsRetry").exists)
    }

    func testFailedTranscriptionRetries() {
        launch("--scenario=lyrics", "--mock-write", "--lyrics-write-failed")
        XCTAssertTrue(element("lyricsWriteFailed").appears(within: 5))
        XCTAssertEqual(element("lyricsWriteFailed").label, "Transcribe failed")
        element("lyricsWriteRetry").tap()
        XCTAssertTrue(element("lyric-0").appears(within: 10))
        XCTAssertFalse(element("lyricsWriteFailed").exists)
    }

    func testFailedTranscriptionDismisses() {
        launch("--scenario=lyrics", "--mock-write", "--lyrics-write-failed")
        let dismiss = element("lyricsWriteDismiss")
        XCTAssertTrue(dismiss.appears(within: 5))
        dismiss.tap()
        XCTAssertTrue(element("lyricsRetry").appears(within: 3))
        XCTAssertFalse(element("lyricsWriteFailed").exists)
    }

    func testPinchOutOnLyricsFillsTheScreen() {
        launch("--scenario=lyrics")
        let lyrics = element("lyrics")
        XCTAssertTrue(lyrics.appears(within: 4))
        lyrics.pinch(withScale: 2.5, velocity: 2)
        XCTAssertTrue(element("lyricsFull").appears(within: 3))
        waitFor { !self.element("ring").exists }
        XCTAssertTrue(element("lyric-1").exists)
        let close = element("closeLyrics")
        XCTAssertTrue(close.exists)
        close.tap()
        XCTAssertTrue(element("ring").appears(within: 3))
        XCTAssertTrue(element("lyrics").exists)
        XCTAssertTrue(element("songsButton").exists)
    }

    func testPinchInClosesFullScreenLyrics() {
        launch("--scenario=lyrics", "--lyrics-full")
        let full = element("lyricsFull")
        XCTAssertTrue(full.appears(within: 4))
        XCTAssertFalse(element("ring").exists)
        full.pinch(withScale: 0.4, velocity: -2)
        XCTAssertTrue(element("ring").appears(within: 3))
        waitFor { !self.element("lyricsFull").exists }
    }

    func testFullScreenLyricsHaveOnlyTheLines() {
        launch("--scenario=lyrics", "--lyrics-full")
        XCTAssertTrue(element("lyricsFull").appears(within: 4))
        XCTAssertTrue(element("lyric-1").exists)
        XCTAssertFalse(element("keyUp").exists)
        XCTAssertFalse(element("lyricsCredit").exists)
    }

    func testKeyButtonsUnderLyrics() {
        launch("--scenario=lyrics")
        let up = element("keyUp")
        XCTAssertTrue(up.appears(within: 4))
        up.tap()
        up.tap()
        waitFor { self.element("keyPill").label.contains("+2") }
        element("keyDown").tap()
        waitFor { self.element("keyPill").label.contains("+1") }
        // The key in the middle of the row sets the song back to its key once it changed.
        element("keyPill").tap()
        waitFor { !self.element("keyPill").label.contains("+") }
        XCTAssertFalse(element("lyricsVocals").exists)
    }

    func testSingingButtonsUnderLyrics() {
        launch("--scenario=lyrics", "--seek=60")
        waitFor { self.elapsed() >= 60 }
        let before = elapsed()
        element("forward30").tap()
        waitFor { self.elapsed() >= before + 29 }
        element("back30").tap()
        waitFor { self.elapsed() < before + 10 }
        // The mock separates the stems first, and the button shows its progress until the vocals turn off.
        element("vocalsButton").tap()
        waitFor { self.value("vocalsButton") == "Off" }
    }

    /// A long press on Vocals starts the song again without its vocals, and the record turns to the lyrics.
    func testLongPressOnVocalsShowsLyricsFromTheBeginning() {
        launch("--seek=60")
        waitFor { self.elapsed() >= 60 }
        XCTAssertTrue(poll(3) { self.element("record").takesTouch })
        XCTAssertFalse(element("lyrics").exists)
        element("vocalsButton").press(forDuration: 0.8)
        XCTAssertTrue(element("lyrics").appears(within: 4))
        waitFor { self.value("vocalsButton") == "Off" }
        waitFor { self.elapsed() < 20 }
    }

    func testClosedFullScreenLyricsComeBackOnTheDisc() {
        launch("--scenario=lyrics", "--lyrics-full")
        XCTAssertTrue(element("lyricsFull").appears(within: 4))
        element("closeLyrics").tap()
        let lyrics = element("lyrics")
        XCTAssertTrue(lyrics.appears(within: 3))
        lyrics.swipeRight()
        XCTAssertTrue(element("record").appears(within: 3))
        drag(element("record"), by: CGVector(dx: 0, dy: 200))
        XCTAssertTrue(element("lyrics").appears(within: 3))
        XCTAssertFalse(element("lyricsFull").exists)
    }
}

// MARK: Waveform

/// The waveform's loop, the song title and the key ring.
final class PlayerRingTests: PlayerFaceTestCase {

    func testLoopMarksThePartPlayedInHoney() {
        // The mock song is 197 seconds long, so 12 seconds of it are about 22 points of the waveform.
        launch("--loop=10-30", "--seek=22", "--paused")
        let looped = honeyColumns(in: element("waveform"))
        launch("--seek=22", "--paused")
        let plain = honeyColumns(in: element("waveform"))
        XCTAssertGreaterThan(looped, 40, "honey columns with a loop")
        XCTAssertLessThan(plain, 8, "honey columns without a loop")
    }

    func testLoopWithoutAnEndMarksWhatThePlayheadPassed() {
        launch("--loop-start=10", "--seek=22", "--paused")
        // The hook starts the loop 400 ms after the waveform loads its bars.
        waitFor { self.value("waveform").contains("loop from") }
        XCTAssertGreaterThan(honeyColumns(in: element("waveform")), 40)
    }

    // MARK: Song title

    func testSwipeOnTitleChangesSong() {
        launch()
        let title = element("title")
        waitFor { title.label.contains("Paper Lanterns") }
        title.swipeLeft()
        waitFor { title.label.contains("Salt and Cedar") }
        title.swipeRight()
        waitFor { title.label.contains("Paper Lanterns") }
    }

    /// A flick of the record with animations on: the record flies off, the ring shrinks into a line and grows back for
    /// the next song, and its keys answer again once it is whole.
    func testFlickOnRecordFliesToTheNextSong() {
        launch("--animations")
        let record = element("record")
        let title = element("title")
        waitFor { title.label.contains("Paper Lanterns") }
        record.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
            .press(forDuration: 0.02, thenDragTo: record.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)),
                   withVelocity: .fast, thenHoldForDuration: 0)
        waitFor(timeout: 2) { title.label.contains("Salt and Cedar") }
        sleep(2)
        point(on: element("ring"), slot: 1).tap()
        waitFor { self.element("resetKey").exists }
    }

    func testTitleInTopRow() {
        launch("--title=top")
        XCTAssertTrue(element("topTitle").appears(within: 3))
        XCTAssertTrue(element("topTitle").label.contains("Paper Lanterns"))
        XCTAssertFalse(element("title").exists)
    }

    // MARK: Ring

    func testDragAlongTheRingLeavesTheKey() {
        launch()
        let ring = element("ring")
        waitFor { self.value("ring") == "E major, 0" }
        // From the top slice to two slices clockwise: the ring is no dial, so nothing changes.
        point(on: ring, slot: 0).press(forDuration: 0.05, thenDragTo: point(on: ring, slot: 2), withVelocity: .slow, thenHoldForDuration: 0.1)
        sleep(1)
        XCTAssertEqual(value("ring"), "E major, 0")
        XCTAssertFalse(element("resetKey").exists)
    }

    func testTapOnSlicePicksItsKey() {
        launch()
        let ring = element("ring")
        point(on: ring, slot: 1).tap()
        waitFor { self.value("ring").hasPrefix("B major") }
        element("resetKey").tap()
        waitFor { self.value("ring") == "E major, 0" }
    }

    func testFlickTurnsKeysToRelatives() {
        launch()
        let ring = element("ring")
        let start = point(on: ring, slot: 0)
        start.press(forDuration: 0.01, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -70)), withVelocity: .fast, thenHoldForDuration: 0)
        sleep(1)
        // A tap on the song's own slice now picks it in the other mode.
        point(on: ring, slot: 0).tap()
        waitFor { self.value("ring") == "C♯ minor, 0" }
    }

    func testFlickDownOnAnyKeyTurnsKeysToRelatives() {
        launch()
        let ring = element("ring")
        waitFor { self.value("ring") == "E major, 0" }
        let start = point(on: ring, slot: 3)
        start.press(forDuration: 0.01, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 70)), withVelocity: .fast, thenHoldForDuration: 0)
        sleep(1)
        XCTAssertEqual(value("ring"), "E major, 0")
        point(on: ring, slot: 0).tap()
        waitFor { self.value("ring") == "C♯ minor, 0" }
    }
}

// MARK: Dock

/// The dock's handle, waveform and buttons.
final class PlayerDockTests: PlayerFaceTestCase {

    func testHandleOpensAndClosesTheDock() {
        launch()
        let handle = element("dockHandle")
        waitFor { self.value("dockHandle") == "Closed" }
        handle.tap()
        waitFor { self.value("dockHandle") == "Open" }
        XCTAssertTrue(element("tempo").appears(within: 2))
        drag(handle, by: CGVector(dx: 0, dy: 300))
        waitFor { self.value("dockHandle") == "Closed" }
        drag(handle, by: CGVector(dx: 0, dy: -300))
        waitFor { self.value("dockHandle") == "Open" }
    }

    func testDragOnTheDockBackgroundOpensAndClosesIt() {
        launch()
        let play = element("playButton")
        XCTAssertTrue(play.appears(within: 4))
        waitFor { self.value("dockHandle") == "Closed" }
        // Over the middle of the clocks, just above the play button, where nothing is a control.
        let clocks = play.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -0.25))
        clocks.press(forDuration: 0.05, thenDragTo: clocks.withOffset(CGVector(dx: 0, dy: -300)), withVelocity: .default, thenHoldForDuration: 0.1)
        waitFor { self.value("dockHandle") == "Open" }
        // A tap there does nothing to the dock.
        let open = play.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -0.25))
        open.tap()
        XCTAssertEqual(value("dockHandle"), "Open")
        // The strip across the top of the dock, far from the handle in its middle, drags it closed.
        let strip = element("dockHandle").coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5))
        strip.press(forDuration: 0.05, thenDragTo: strip.withOffset(CGVector(dx: 0, dy: 300)), withVelocity: .default, thenHoldForDuration: 0.1)
        waitFor { self.value("dockHandle") == "Closed" }
    }

    func testThinWaveformUnderFullScreenLyrics() {
        launch("--scenario=lyrics", "--lyrics-full")
        let wave = element("waveform")
        XCTAssertTrue(wave.appears(within: 4))
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let thin = wave.frame.height
        element("closeLyrics").tap()
        // The bars go from 26 points tall back to 64.
        waitFor { wave.frame.height > thin + 30 }
    }

    func testTapOnWaveformSeeks() {
        launch()
        let wave = element("waveform")
        XCTAssertTrue(wave.appears(within: 3))
        wave.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        waitFor { (80 ..< 120).contains(self.elapsed()) }
    }

    func testHoldAndSlideOnWaveformMakesLoop() {
        launch()
        let wave = element("waveform")
        XCTAssertTrue(wave.appears(within: 3))
        let start = wave.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        start.press(forDuration: 0.7, thenDragTo: wave.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.1)
        waitFor { self.value("waveform").contains("loop") }
        XCTAssertEqual(value("loopButton"), "On")
    }

    func testPinchZoomsWaveform() {
        launch()
        let wave = element("waveform")
        XCTAssertTrue(wave.appears(within: 3))
        wave.pinch(withScale: 3, velocity: 2)
        waitFor { self.value("waveform").hasSuffix("x") }
    }

    func testTransportButtons() {
        launch("--seek=30")
        waitFor { self.elapsed() >= 30 }
        let before = elapsed()
        element("forward5").tap()
        waitFor { self.elapsed() >= before + 4 }
        element("back5").tap()
        waitFor { self.elapsed() < before + 4 }
        element("playButton").tap()
        waitFor { self.element("playButton").label == "Play" }
    }

    // The way back (a second swipe, up or down) was checked by hand on a simulator: a second synthesized drag on these
    // buttons doesn't reach the app in a UI test.
    /// The lyrics face has its own 30 second buttons, so the skip buttons change to the songs while it shows and back to
    /// 5 seconds after it, without a change to Skip buttons.
    func testLyricsTurnSkipButtonsToSongs() {
        launch()
        XCTAssertTrue(app.staticTexts["Paper Lanterns"].appears(within: 4))
        drag(element("record"), by: CGVector(dx: 0, dy: 200))
        XCTAssertTrue(element("lyrics").appears(within: 3))
        XCTAssertTrue(element("forward30").appears(within: 3))
        Thread.sleep(forTimeInterval: 0.6)
        // The place of Forward 5 seconds plays the next song while the lyrics show.
        element("forward5").tap()
        XCTAssertTrue(app.staticTexts["Salt and Cedar"].appears(within: 4))
        element("lyrics").swipeRight()
        XCTAssertTrue(element("record").appears(within: 3))
        Thread.sleep(forTimeInterval: 0.6)
        let before = elapsed()
        element("forward5").tap()
        waitFor { self.elapsed() >= before + 4 }
        XCTAssertTrue(app.staticTexts["Salt and Cedar"].exists)
    }

    func testSwipeOnSkipButtonsFlipsThemToSongs() {
        launch()
        flick(element("back5"), dy: -80)
        // UI tests list the turned-away pair too, as a pair that no touch reaches.
        waitFor { self.element("nextSong").isHittable && self.element("previousSong").isHittable && !self.element("forward5").isHittable }
    }

    func testSongButtonsGoToTheNextAndPreviousSong() {
        launch("--skip-buttons=songs")
        XCTAssertTrue(app.staticTexts["Paper Lanterns"].appears(within: 4))
        element("nextSong").tap()
        XCTAssertTrue(app.staticTexts["Salt and Cedar"].appears(within: 4))
        element("previousSong").tap()
        XCTAssertTrue(app.staticTexts["Paper Lanterns"].appears(within: 4))
    }

    func testLoopButtonSetsLoopAndLongPressRepeats() {
        launch()
        let loop = element("loopButton")
        loop.tap()
        waitFor { self.value("loopButton") == "Started" }
        sleep(1)
        loop.tap()
        waitFor { self.value("loopButton") == "On" && self.value("waveform").contains("loop") }
        loop.tap()
        waitFor { !self.value("waveform").contains("loop") }
        loop.press(forDuration: 0.8)
        waitFor { self.value("record") == "Repeat song" }
    }

    func testVocalsButtonTurnsVocalsOff() {
        launch("--scenario=dock")
        element("vocalsButton").tap()
        waitFor { self.value("stem-vocals") == "0%" }
        element("vocalsButton").tap()
        waitFor { self.value("stem-vocals") == "100%" }
    }
}

// MARK: Tempo

/// The tempo, the instruments and the top row's buttons.
final class PlayerInstrumentTests: PlayerFaceTestCase {

    func testTempoStepsSlideAndDoubleTap() {
        launch("--scenario=dock")
        let tempo = element("tempo")
        XCTAssertTrue(tempo.appears(within: 3))
        waitFor { self.value("tempo") == "96 BPM, 1x" }
        element("tempo+1").tap()
        waitFor { self.value("tempo") == "97 BPM, 1.01x" }
        element("tempo-5").tap()
        waitFor { self.value("tempo") == "92 BPM, 0.96x" }
        tempo.doubleTap()
        waitFor { self.value("tempo") == "96 BPM, 1x" }
        drag(tempo, by: CGVector(dx: 60, dy: 0))
        waitFor { self.speed() > 1.04 }
        element("resetTempo").tap()
        waitFor { self.value("tempo") == "96 BPM, 1x" }
    }

    /// A swipe up on the BPM doubles the reading and a swipe down halves it, with the speed and the dock left as they
    /// were.
    func testSwipeOnBPMDoublesAndHalves() {
        launch("--scenario=dock")
        let tempo = element("tempo")
        XCTAssertTrue(tempo.appears(within: 3))
        waitFor { self.value("tempo") == "96 BPM, 1x" }
        drag(tempo, by: CGVector(dx: 0, dy: -50))
        waitFor { self.value("tempo") == "192 BPM, 1x" }
        drag(tempo, by: CGVector(dx: 0, dy: 50))
        waitFor { self.value("tempo") == "96 BPM, 1x" }
        drag(tempo, by: CGVector(dx: 0, dy: 50))
        waitFor { self.value("tempo") == "48 BPM, 1x" }
        XCTAssertEqual(value("dockHandle"), "Open")
    }

    // MARK: Instruments

    func testSlideOnInstrumentSetsVolume() {
        launch("--scenario=dock")
        let bass = element("stem-bass")
        XCTAssertTrue(bass.appears(within: 3))
        // The first 8 points only start the slide, and a synthesized drag reports its moves unevenly, so the slides are
        // long and the checks leave room. The finger rests a moment first, as it does on a slide: the instruments sit
        // in the dock's scroll view, which takes a drag that moves at once.
        drag(bass, by: CGVector(dx: 0, dy: -70), press: 0.2)
        waitFor { (self.percent("stem-bass") ?? 0) > 110 }
        let raised = percent("stem-bass") ?? 0
        drag(bass, by: CGVector(dx: 0, dy: 120), press: 0.2)
        waitFor { (self.percent("stem-bass") ?? 100) < raised - 40 }
    }

    func testTapOnInstrumentMutesAndPlays() {
        launch("--scenario=dock")
        let drums = element("stem-drums")
        XCTAssertTrue(drums.appears(within: 3))
        drums.tap()
        waitFor { self.value("stem-drums") == "0%" }
        sleep(1)
        drums.tap()
        waitFor { self.value("stem-drums") == "100%" }
    }

    func testLongPressSolosAndTranscribes() {
        launch("--scenario=dock")
        let vocals = element("stem-vocals")
        XCTAssertTrue(vocals.appears(within: 3))
        XCTAssertEqual(element("transcribe").label, "Transcribe")
        vocals.press(forDuration: 0.9)
        waitFor { self.value("stem-bass") == "0%" && self.value("stem-vocals") == "100%" }
        waitFor { self.element("transcribe").label == "Transcribe vocals" }
        element("transcribe").tap()
        XCTAssertTrue(element("notes").appears(within: 4))
        waitFor { self.value("dockHandle") == "Closed" }
        let close = element("closeNotes")
        XCTAssertTrue(close.appears(within: 3))
        close.tap()
        XCTAssertTrue(element("record").appears(within: 3))
    }

    func testTranscribePillOpensTheWideButton() {
        launch("--scenario=dock", "--transcribe-seen=3")
        let pill = element("transcribePill")
        XCTAssertTrue(pill.appears(within: 3))
        XCTAssertFalse(element("transcribe").exists)
        pill.tap()
        let wide = element("transcribe")
        XCTAssertTrue(wide.appears(within: 2))
        XCTAssertTrue(wide.isHittable)
        // The wide button shows its hint even with no instrument picked.
        XCTAssertEqual(wide.label, "Transcribe")
        XCTAssertFalse(element("transcribePill").exists)
    }

    func testWaveformShowsTheInstrumentsThatPlay() {
        launch("--scenario=dock")
        let vocals = element("stem-vocals")
        XCTAssertTrue(vocals.appears(within: 3))
        XCTAssertFalse(value("waveform").contains("showing"))
        // Alone, the vocals take the whole waveform once the stems are separated.
        vocals.press(forDuration: 0.9)
        waitFor(timeout: 6) { self.value("waveform").hasSuffix("showing Vocals") }
        // The guitar comes back in a row of its own, and a tap on that lower row still moves the song.
        element("stem-guitar").tap()
        waitFor { self.value("waveform").hasSuffix("showing Guitar and Vocals") }
        element("waveform").coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.7)).tap()
        waitFor { self.elapsed() > 130 }
        // With every instrument back, the waveform is the whole song again, and with only the vocals off, the six
        // others share one row.
        for name in ["bass", "drums", "piano", "winds", "other"] { element("stem-\(name)").tap() }
        waitFor { !self.value("waveform").contains("showing") }
        vocals.tap()
        waitFor { self.value("waveform").hasSuffix("showing Bass, Drums, Guitar, Piano, Winds and Other") }
    }

    func testPlayAllInstrumentsSetsEveryInstrumentBack() {
        launch("--scenario=dock")
        let guitar = element("stem-guitar")
        XCTAssertTrue(guitar.appears(within: 3))
        XCTAssertFalse(element("playAllInstruments").exists)
        element("stem-vocals").press(forDuration: 0.9)
        let reset = element("playAllInstruments")
        XCTAssertTrue(reset.appears(within: 2))
        reset.tap()
        waitFor { self.value("stem-guitar").hasPrefix("100%") && self.value("stem-vocals").hasPrefix("100%") }
        waitFor { !reset.exists }
    }

    func testFailedTranscribeShowsTheReasonAndItsButton() {
        for (reason, text, action) in [("model", "Notes model missing", "Download"), ("separation", "Not separated", "Retry"),
                                       ("copy", "Not copied yet", nil), ("download", "Download failed", "Retry"),
                                       ("error", "The song can't be decoded", "Retry")] {
            launch("--scenario=dock", "--transcribe-failed=\(reason)")
            XCTAssertTrue(element("transcribeFailure").appears(within: 3), reason)
            XCTAssertEqual(element("transcribeFailure").label, text)
            XCTAssertEqual(element("transcribeRecover").exists, action != nil, reason)
            if let action { XCTAssertEqual(element("transcribeRecover").label, action) }
            element("transcribeDismiss").tap()
            waitFor { !self.element("transcribeFailure").exists && self.element("transcribe").label == "Transcribe" }
            app.terminate()
        }
    }

    func testRetryAfterAFailedSeparationTranscribes() {
        launch("--scenario=dock", "--transcribe-failed=separation")
        let vocals = element("stem-vocals")
        XCTAssertTrue(vocals.appears(within: 3))
        vocals.press(forDuration: 0.9)
        waitFor { self.value("stem-bass") == "0%" && self.value("stem-vocals") == "100%" }
        element("transcribeRecover").tap()
        XCTAssertTrue(element("notes").appears(within: 4))
    }

    // MARK: Top row

    func testShareRendersThenShowsShareSheet() {
        launch()
        element("shareButton").tap()
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.appears(within: 6))
    }

    func testFailedActivityRetries() {
        launch("--activity=failed")
        let retry = element("activityRetry")
        XCTAssertTrue(retry.appears(within: 3))
        retry.tap()
        XCTAssertTrue(element("activity").disappears(within: 4))
    }
}

// MARK: Helpers

extension PlayerFaceTestCase {
    func launch(_ arguments: String...) {
        app = XCUIApplication.mock((arguments.contains { $0.hasPrefix("--scenario=") } ? [] : ["--scenario=playing"]) + arguments)
        app.launch()
        XCTAssertTrue(element("waveform").appears(within: 6))
    }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func value(_ identifier: String) -> String {
        element(identifier).value as? String ?? ""
    }

    /// How many columns of pixels in the element's screenshot hold honey: at least twelve bright, saturated pixels
    /// with an amber hue. The honey tips of the columns near the playhead hold fewer than that, and a loop's A tab is
    /// a line only a few pixels wide, so the count stays low without marked bars.
    func honeyColumns(in element: XCUIElement) -> Int {
        guard let image = element.screenshot().image.cgImage else { return 0 }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return 0 }
        var columns = 0
        for x in 0 ..< width {
            var found = 0
            for y in 0 ..< height {
                let i = (y * width + x) * 4
                let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
                let top = max(r, g, b), bottom = min(r, g, b)
                guard top > 0.55, top - bottom > 0.4 * top, r == top, r > b else { continue }
                let hue = (g - b) / (r - b)
                if hue > 0.35, hue < 0.9 { found += 1 }
                if found >= 12 { break }
            }
            if found >= 12 { columns += 1 }
        }
        return columns
    }

    func waitFor(timeout: TimeInterval = 4, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            Thread.sleep(forTimeInterval: 0.15)
        }
        guard !condition() else { return }
        let state = ["record", "ring", "waveform", "dockHandle", "tempo", "loopButton"]
            .map { "\($0)=\(element($0).exists ? "\"\(value($0))\"" : "missing")" }
            .joined(separator: " ")
        XCTFail("Timed out after \(timeout) s: \(state)", file: file, line: line)
    }

    /// Seconds played, from the waveform's value, like "0:12 of 3:05".
    func elapsed() -> Double {
        let time = value("waveform").split(separator: " ").first.map(String.init) ?? ""
        let parts = time.split(separator: ":").compactMap { Double($0) }
        return parts.count == 2 ? parts[0] * 60 + parts[1] : -1
    }

    /// The tempo as a multiple, from the readout's value, like "97 BPM, 1.01x".
    func speed() -> Double {
        let times = value("tempo").split(separator: " ").last.map { String($0.dropLast()) } ?? ""
        return Double(times) ?? 0
    }

    func percent(_ identifier: String) -> Int? {
        Int(value(identifier).dropLast())
    }

    /// The middle of a slice of the ring: slot 0 is at the top, and each slot a twelfth of a turn clockwise.
    func point(on ring: XCUIElement, slot: Int) -> XCUICoordinate {
        let angle = Double(slot) * .pi / 6
        let radius = 132.0 / 306
        return ring.coordinate(withNormalizedOffset: CGVector(dx: 0.5 + sin(angle) * radius, dy: 0.5 - cos(angle) * radius))
    }

    /// A quick vertical swipe that starts on `element`, as a thumb does.
    func flick(_ element: XCUIElement, dy: CGFloat) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: .fast, thenHoldForDuration: 0)
    }

    func drag(_ element: XCUIElement, by offset: CGVector, press: TimeInterval = 0.05) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: press, thenDragTo: start.withOffset(offset), withVelocity: .default, thenHoldForDuration: 0.05)
    }
}
