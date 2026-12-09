import ActivityKit
import Foundation
import os
import UIKit

/// Starts, updates and ends the Live Activity of a recording. It starts when a recording starts on the recording
/// screen, which is in front then, changes with the studio's state, name, key and tempo, and ends as soon as the
/// screen closes. The level bars are refreshed about once a second, and only while the app is in the background,
/// where the Lock Screen and the Dynamic Island show them. Updates are local, with no pushes: the app runs in the
/// background while it records.
@MainActor
final class RecordingActivity {
    typealias State = RecordingActivityAttributes.ContentState

    static let shared = RecordingActivity()

    /// Seconds between refreshes of the level bars while the app is in the background.
    nonisolated static let levelInterval: TimeInterval = 1
    /// Level samples per refresh, one per bar.
    nonisolated static let barCount = 6
    /// How far the timer may drift from the playhead before an update moves it. Smaller drifts are left alone, so
    /// the timer doesn't jump on every refresh of the bars.
    nonisolated static let timerSlack: TimeInterval = 0.5

    private weak var model: AppModel?
    private(set) var activity: Activity<RecordingActivityAttributes>?
    private(set) var lastSent: State?
    /// Every update sent, for the log.
    private(set) var sentCount = 0
    private var watcher: ChangeWatcher?
    private var observers: [NSObjectProtocol] = []
    private var meter: Task<Void, Never>?
    private var levels: [Double] = []
    private var inBackground = false
    /// With `--recording-activity`, the activity runs from the studio without the recording screen, and the app asks
    /// for background time, so the Dynamic Island and the Lock Screen can be checked in the iOS Simulator with the
    /// mock studio, which records nothing and so doesn't keep the app running.
    private var forced = false
    private var keepAlive: UIBackgroundTaskIdentifier = .invalid
    let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "RecordingActivity")

    func attach(_ model: AppModel) {
        guard self.model == nil else { return }
        endAll()
        guard let studio = model.studio else { return }
        self.model = model
        forced = ProcessInfo.processInfo.arguments.contains("--recording-activity")
        inBackground = UIApplication.shared.applicationState == .background
        watcher = ChangeWatcher({
            _ = model.recordingScreen
            _ = studio.recordingID
            _ = studio.state
            _ = studio.name
            _ = studio.key
            _ = studio.bpm
        }) { [weak self] in self?.reconcile() }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.movedToBackground(true) }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.movedToBackground(false) }
            },
            // A request made before the app was in front failed; it's made again once it is.
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reconcile() }
            },
        ]
        reconcile()
    }

    /// Starts, updates or ends the activity to match the screen and the studio.
    func reconcile() {
        guard let model, let studio = model.studio else { return }
        guard model.recordingScreen || forced else {
            end()
            return
        }
        if activity == nil {
            // Opening the screen without recording, on the recordings, doesn't start it.
            guard Self.recording(studio.state) else { return }
            start(studio)
        } else {
            send(state(of: studio))
        }
        updateMeter()
    }

    /// Sends the studio's state at once and waits until the activity shows it. Called by the activity's button.
    func refresh() async {
        guard let activity, let studio = model?.studio else { return }
        let state = state(of: studio)
        guard state != lastSent else { return }
        lastSent = state
        sentCount += 1
        log.info("Recording Live Activity button: \(state.running ? "running" : "paused", privacy: .public) at \(String(format: "%.1f", state.elapsed), privacy: .public) s")
        updateMeter()
        await activity.update(Self.content(state))
    }

    // MARK: Content

    /// Recording, or in the pre-roll that leads into it.
    static func recording(_ state: StudioState) -> Bool { state == .recording || state == .preRoll }

    private func state(of studio: RecordingStudio) -> State {
        Self.state(studio: studio.state, position: studio.position, name: studio.name, key: studio.key, bpm: studio.bpm,
                   levels: levels, now: Date(), last: lastSent)
    }

    /// The content state for the studio's values. `last` is the state sent before, whose timer stays when it still
    /// shows the playhead within `timerSlack`.
    static func state(studio: StudioState, position: TimeInterval, name: String, key: String?, bpm: Double?,
                      levels: [Double], now: Date, last: State?) -> State {
        let recording = recording(studio), playing = studio == .playing
        var state = State(recording: recording, playing: playing, since: now, elapsed: max(0, position), name: name,
                          details: details(key: key, bpm: bpm, name: name), levels: bars(levels, running: recording || playing))
        if let last, last.running == state.running, abs(last.time(at: now) - state.elapsed) < (state.running ? timerSlack : 0.05) {
            state.since = last.since
            state.elapsed = last.elapsed
        }
        return state
    }

    /// "A minor · 92 BPM", "92 BPM", or nothing before a key or a tempo is heard. Nothing when the name already says
    /// the same, as the name that Save suggests does.
    static func details(key: String?, bpm: Double?, name: String) -> String {
        var parts: [String] = []
        if let key, let musicKey = MusicKey(key) { parts.append(musicKey.longName) }
        if let bpm, bpm > 0 { parts.append("\(Int(bpm.rounded())) BPM") }
        let text = parts.joined(separator: " · ")
        return text == name ? "" : text
    }

    /// The last `barCount` levels, oldest first, from 0 to 1 in steps of 0.01, padded with 0 at the start. All 0
    /// while the time stands still.
    static func bars(_ levels: [Double], running: Bool) -> [Double] {
        guard running else { return Array(repeating: 0, count: barCount) }
        let last = levels.suffix(barCount).map { ($0.isFinite ? min(1, max(0, $0)) : 0) }
        return (Array(repeating: 0, count: barCount - last.count) + last).map { ($0 * 100).rounded() / 100 }
    }

    static func content(_ state: State) -> ActivityContent<State> {
        // Above the lyrics activity, in the rare case that both run.
        ActivityContent(state: state, staleDate: nil, relevanceScore: 100)
    }

    // MARK: Lifecycle

    private func start(_ studio: RecordingStudio) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            log.info("Live Activities are off in Settings")
            return
        }
        levels = []
        let state = state(of: studio)
        do {
            activity = try Activity.request(attributes: RecordingActivityAttributes(name: studio.name), content: Self.content(state), pushType: nil)
            lastSent = state
            sentCount = 1
            log.info("Recording Live Activity started")
        } catch {
            // Starting needs the app in front; becoming active calls reconcile again.
            log.error("Recording Live Activity didn't start: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func send(_ state: State) {
        guard let activity, state != lastSent else { return }
        lastSent = state
        sentCount += 1
        log.debug("Recording Live Activity update \(self.sentCount): \(state.running ? "running" : "paused", privacy: .public) at \(String(format: "%.1f", state.elapsed), privacy: .public) s")
        Task { @MainActor in await activity.update(Self.content(state)) }
    }

    private func end() {
        meter?.cancel()
        meter = nil
        guard let activity else { return }
        let final = lastSent
        self.activity = nil
        lastSent = nil
        levels = []
        Task { @MainActor in await activity.end(final.map(Self.content), dismissalPolicy: .immediate) }
        log.info("Recording Live Activity ended")
    }

    /// Ends activities left from an earlier launch that quit while recording.
    private func endAll() {
        for activity in Activity<RecordingActivityAttributes>.activities {
            Task { @MainActor in await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private func movedToBackground(_ background: Bool) {
        inBackground = background
        if forced { holdBackgroundTime(background) }
        // The playhead may have moved while paused, by a seek on the screen.
        if background { reconcile() } else { updateMeter() }
    }

    private func holdBackgroundTime(_ hold: Bool) {
        if hold, keepAlive == .invalid {
            keepAlive = UIApplication.shared.beginBackgroundTask(withName: "Recording Live Activity check") { [weak self] in
                MainActor.assumeIsolated { self?.holdBackgroundTime(false) }
            }
        } else if !hold, keepAlive != .invalid {
            UIApplication.shared.endBackgroundTask(keepAlive)
            keepAlive = .invalid
        }
    }

    /// Samples the level `barCount` times a second and sends the bars once a second, while the app is in the
    /// background and the time runs.
    private func updateMeter() {
        let wanted = activity != nil && inBackground && lastSent?.running == true
        guard wanted else {
            meter?.cancel()
            meter = nil
            // Bars from before a pause would show for a second after the time runs again.
            levels = []
            return
        }
        guard meter == nil else { return }
        meter = Task { @MainActor [weak self] in
            // Deadlines rather than plain sleeps, since iOS stretches each sleep of a background app.
            let clock = ContinuousClock()
            let step = Duration.seconds(Self.levelInterval / Double(Self.barCount))
            var next = clock.now
            var lastSend = clock.now
            var samples: [Double] = []
            while !Task.isCancelled {
                next = max(next.advanced(by: step), clock.now)
                try? await Task.sleep(until: next, tolerance: .milliseconds(20), clock: clock)
                guard !Task.isCancelled, let self, let studio = self.model?.studio else { return }
                samples = Array((samples + [Double(studio.level)]).suffix(Self.barCount))
                guard clock.now - lastSend >= .seconds(Self.levelInterval * 0.95) else { continue }
                lastSend = clock.now
                self.levels = samples
                self.send(self.state(of: studio))
            }
        }
    }
}
