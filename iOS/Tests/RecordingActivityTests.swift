@testable import Muskey
import SwiftUI
import XCTest

@MainActor
final class RecordingActivityTests: XCTestCase {
    typealias State = RecordingActivityAttributes.ContentState

    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let silent = [Double](repeating: 0, count: 6)

    private func state(_ studio: StudioState, at position: TimeInterval, name: String = "Recording 5", key: String? = nil,
                       bpm: Double? = nil, levels: [Double] = [], after seconds: TimeInterval = 0, last: State? = nil) -> State {
        RecordingActivity.state(studio: studio, position: position, name: name, key: key, bpm: bpm, levels: levels,
                                now: now.addingTimeInterval(seconds), last: last)
    }

    // MARK: Content

    func testDetails() {
        XCTAssertEqual(RecordingActivity.details(key: "Am", bpm: 92, name: "Recording 4"), "A minor · 92 BPM")
        XCTAssertEqual(RecordingActivity.details(key: "F#m", bpm: 76.4, name: "Bridge idea"), "F♯ minor · 76 BPM")
        XCTAssertEqual(RecordingActivity.details(key: "Bb", bpm: nil, name: "Bridge idea"), "B♭ major")
        XCTAssertEqual(RecordingActivity.details(key: nil, bpm: 104.6, name: "Bridge idea"), "105 BPM")
        XCTAssertEqual(RecordingActivity.details(key: nil, bpm: 0, name: "Recording 5"), "")
        XCTAssertEqual(RecordingActivity.details(key: nil, bpm: nil, name: "Recording 5"), "")
        // The name that Save suggests says the same, so the line under it stays empty.
        XCTAssertEqual(RecordingActivity.details(key: "Am", bpm: 92, name: "A minor · 92 BPM"), "")
    }

    func testBars() {
        XCTAssertEqual(RecordingActivity.bars([0.2, 0.5], running: true), [0, 0, 0, 0, 0.2, 0.5])
        XCTAssertEqual(RecordingActivity.bars([0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 1.4, -1], running: true), [0.3, 0.4, 0.5, 0.6, 1, 0])
        XCTAssertEqual(RecordingActivity.bars([0.123_456], running: true).last, 0.12)
        XCTAssertEqual(RecordingActivity.bars([.nan, .infinity], running: true), silent)
        XCTAssertEqual(RecordingActivity.bars([0.5, 0.7], running: false), silent)
        XCTAssertEqual(RecordingActivity.bars([], running: true), silent)
    }

    func testTimerWhileRecording() {
        let first = state(.recording, at: 42, levels: [0.4, 0.6])
        XCTAssertTrue(first.recording)
        XCTAssertFalse(first.playing)
        XCTAssertTrue(first.running)
        XCTAssertEqual(first.since, now)
        XCTAssertEqual(first.elapsed, 42)
        XCTAssertNil(first.pauseTime)
        XCTAssertEqual(first.timerRange.lowerBound, now.addingTimeInterval(-42))
        XCTAssertEqual(first.time(at: now.addingTimeInterval(5)), 47, accuracy: 0.001)
        XCTAssertEqual(first.levels, [0, 0, 0, 0, 0.4, 0.6])

        // A refresh of the bars that finds the playhead where the timer is keeps the timer, so it doesn't jump.
        let refreshed = state(.recording, at: 45.3, levels: [0.5, 0.5, 0.5, 0.5, 0.5, 0.5], after: 3, last: first)
        XCTAssertEqual(refreshed.since, now)
        XCTAssertEqual(refreshed.elapsed, 42)
        XCTAssertEqual(refreshed.levels, [0.5, 0.5, 0.5, 0.5, 0.5, 0.5])

        // A loop that went back to its start moves it.
        let looped = state(.recording, at: 22, after: 4, last: refreshed)
        XCTAssertEqual(looped.since, now.addingTimeInterval(4))
        XCTAssertEqual(looped.elapsed, 22)
    }

    func testTimerWhilePaused() {
        let recording = state(.recording, at: 40, levels: [0.8])
        let paused = state(.paused, at: 47.5, levels: [0.8], after: 7.5, last: recording)
        XCTAssertFalse(paused.recording)
        XCTAssertFalse(paused.running)
        XCTAssertEqual(paused.elapsed, 47.5)
        XCTAssertEqual(paused.since, now.addingTimeInterval(7.5))
        XCTAssertEqual(paused.time(at: now.addingTimeInterval(100)), 47.5)
        XCTAssertEqual(paused.levels, silent)
        // The timer text stands at the pause time, 47.5 seconds after its start: 0:47.
        XCTAssertEqual(paused.pauseTime.map { $0.timeIntervalSince(paused.timerRange.lowerBound) } ?? -1, 47.5, accuracy: 0.001)

        // A name heard while paused keeps the timer as it was.
        let named = state(.paused, at: 47.5, name: "A minor · 92 BPM", key: "Am", bpm: 92, after: 20, last: paused)
        XCTAssertEqual(named.since, paused.since)
        XCTAssertEqual(named.elapsed, 47.5)
        XCTAssertEqual(named.details, "")
        // A seek while paused moves it.
        let moved = state(.paused, at: 10, after: 30, last: named)
        XCTAssertEqual(moved.elapsed, 10)
        XCTAssertEqual(moved.time(at: now.addingTimeInterval(60)), 10)

        // Recording again starts a new run from the playhead.
        let again = state(.recording, at: 10, after: 31, last: moved)
        XCTAssertTrue(again.running)
        XCTAssertEqual(again.since, now.addingTimeInterval(31))
        XCTAssertEqual(again.time(at: now.addingTimeInterval(33)), 12, accuracy: 0.001)
    }

    func testPreRollAndPlayback() {
        let preRoll = state(.preRoll, at: 18)
        XCTAssertTrue(preRoll.recording)
        XCTAssertTrue(preRoll.running)
        let playing = state(.playing, at: 30, levels: [0.3])
        XCTAssertFalse(playing.recording)
        XCTAssertTrue(playing.playing)
        XCTAssertTrue(playing.running)
        XCTAssertEqual(playing.levels.last, 0.3)
    }

    func testStateFromTheMockStudio() {
        let studio = MockRecordingStudio(scenario: "paused")
        let state = RecordingActivity.state(studio: studio.state, position: studio.position, name: studio.name, key: studio.key,
                                            bpm: studio.bpm, levels: [Double(studio.level)], now: now, last: nil)
        XCTAssertEqual(state.name, "Recording 4")
        XCTAssertEqual(state.details, "A minor · 92 BPM")
        XCTAssertFalse(state.running)
        XCTAssertEqual(state.elapsed, 52)
        XCTAssertEqual(state.levels, silent)
    }

    func testContentStateRoundTrip() throws {
        let state = state(.recording, at: 61.4, name: "Hallway chords", key: "D", bpm: 104, levels: [0.1, 0.9])
        let data = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(State.self, from: data), state)
    }

    // MARK: The button

    func testButtonPausesAndRecords() {
        let studio = MockRecordingStudio(scenario: "recording")
        XCTAssertEqual(studio.state, .recording)
        // A Record button drawn before the latest update does nothing while recording.
        RecordingToggleIntent.apply(pause: false, to: studio)
        XCTAssertEqual(studio.state, .recording)
        RecordingToggleIntent.apply(pause: true, to: studio)
        XCTAssertEqual(studio.state, .paused)
        RecordingToggleIntent.apply(pause: true, to: studio)
        XCTAssertEqual(studio.state, .paused)
        RecordingToggleIntent.apply(pause: false, to: studio)
        XCTAssertEqual(studio.state, .recording)
        studio.pause()

        let playing = MockRecordingStudio(scenario: "paused")
        playing.play()
        RecordingToggleIntent.apply(pause: true, to: playing)
        XCTAssertEqual(playing.state, .paused)
    }

    func testTimeWidthGrowsWithTheTime() {
        let short = RecordingTime.width(time: 102, fontSize: 15)
        let minutes = RecordingTime.width(time: 754, fontSize: 15)
        let hours = RecordingTime.width(time: 3700, fontSize: 15)
        XCTAssertLessThan(short, minutes)
        XCTAssertLessThan(minutes, hours)
        // Ahead of the next update: 9:57 already gets the width of 10:00.
        XCTAssertEqual(RecordingTime.width(time: 597, fontSize: 15), minutes)
    }

    // MARK: Renders

    /// Draws the Lock Screen card and the Dynamic Island's layouts to PNG files, in light and dark mode. The island is
    /// drawn as a black shape around the views that the activity gives it, the way iOS places them.
    func testRenderRecordingActivity() throws {
        let folder = ProcessInfo.processInfo.environment["MUSKEY_RENDER_DIR"].map(URL.init(fileURLWithPath:))
            ?? FileManager.default.temporaryDirectory
        let start = Date()
        let states: [(String, State)] = [
            ("recording", State(recording: true, since: start, elapsed: 102, name: "Recording 4", details: "A minor · 92 BPM",
                                levels: [0.35, 0.62, 0.9, 0.5, 0.74, 0.4])),
            ("paused", State(recording: false, since: start, elapsed: 102, name: "Recording 4", details: "A minor · 92 BPM", levels: silent)),
            ("playing", State(recording: false, playing: true, since: start, elapsed: 52, name: "Hallway chords", details: "D major · 104 BPM",
                              levels: [0.5, 0.42, 0.66, 0.8, 0.55, 0.3])),
            ("suggested", State(recording: true, since: start, elapsed: 47, name: "A minor · 92 BPM", details: "",
                                levels: [0.2, 0.3, 0.55, 0.7, 0.45, 0.6])),
            ("starting", State(recording: true, since: start, elapsed: 0, name: "Recording 5", details: "", levels: silent)),
            ("long", State(recording: true, since: start, elapsed: 754, name: "Hallway chords for the second verse, slower this time",
                           details: "F♯ minor · 104 BPM", levels: [0.8, 0.95, 0.7, 1, 0.85, 0.9])),
            ("hour", State(recording: false, since: start, elapsed: 3725, name: "Rehearsal", details: "E♭ major · 120 BPM", levels: silent)),
        ]
        for (name, state) in states {
            for scheme in [ColorScheme.dark, .light] {
                let card = RecordingLockScreenView(state: state)
                    .frame(width: 370)
                    .background(RecordingPalette.card.background, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .padding(14)
                    .background(scheme == .dark ? Color(white: 0.12) : Color(white: 0.82))
                try render(card, scheme: scheme, to: folder.appendingPathComponent("recording-live-\(name)-lock-\(scheme == .dark ? "dark" : "light").png"))
            }
            try render(island(state), scheme: .dark, to: folder.appendingPathComponent("recording-live-\(name)-island.png"))
        }
    }

    /// The compact, minimal and expanded island, one under the other, over a grey wallpaper.
    private func island(_ state: State) -> some View {
        VStack(spacing: 16) {
            HStack(spacing: 0) {
                RecordingIslandClock(state: state)
                    .padding(.leading, 14)
                Spacer(minLength: 96)
                RecordingIslandLevel(state: state)
                    .padding(.trailing, 14)
            }
            .frame(width: 250, height: 37)
            .background(.black, in: Capsule())
            HStack(spacing: 8) {
                Capsule().fill(.black).frame(width: 126, height: 37)
                RecordingDot(state: state, surface: .island, size: 10)
                    .frame(width: 37, height: 37)
                    .background(.black, in: Circle())
            }
            VStack(spacing: 10) {
                HStack(alignment: .center) {
                    RecordingIslandExpandedClock(state: state)
                    Spacer(minLength: 0)
                    RecordingButton(state: state, surface: .island, size: 44)
                        .padding(.trailing, 4)
                }
                .frame(height: 52)
                RecordingIslandExpandedDetails(state: state)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 16)
            .frame(width: 370)
            .background(.black, in: RoundedRectangle(cornerRadius: 44, style: .continuous))
        }
        .padding(16)
        .background(Color(white: 0.45))
    }

    /// Draws with the colour scheme alone and leaves the trait collection as it is, so a dynamic UIColor, which the
    /// Live Activity's renderer resolves in the extension's appearance, shows up wrong here too.
    private func render(_ view: some View, scheme: ColorScheme, to url: URL) throws {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
        renderer.scale = 3
        let data = renderer.uiImage?.pngData()
        try XCTUnwrap(data).write(to: url)
        print("rendered \(url.path)")
    }
}
