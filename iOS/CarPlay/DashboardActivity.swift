import ActivityKit
import Foundation
import os

/// The lyrics Live Activity for the CarPlay Dashboard. It runs only while CarPlay is connected and the Dashboard
/// Live Activity setting is on, so lyrics never show on the Lock Screen outside the car.
@MainActor
final class DashboardActivity {
    static let shared = DashboardActivity()

    /// Lines change every two to five seconds; a second between updates keeps each line on time without sending
    /// the play state and the clock's every tick.
    nonisolated static let minimumInterval: TimeInterval = 1

    private weak var model: AppModel?
    private(set) var carConnected = false
    private(set) var activity: Activity<LiveLyricsAttributes>?
    private(set) var lastSent: (state: LiveLyricsAttributes.ContentState, at: Date)?
    private var pending: LiveLyricsAttributes.ContentState?
    private var trailing: Task<Void, Never>?
    private var watchers: [ChangeWatcher] = []
    /// Every update sent, for the throttling check in tests and the log.
    private(set) var sentCount = 0
    let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "LiveActivity")

    func attach(_ model: AppModel) {
        guard self.model == nil else { return }
        self.model = model
        endAll()
        let settings = model.settings
        watchers = [
            ChangeWatcher({ _ = settings.dashboardLiveActivity }) { [weak self] in self?.reconcile() },
            ChangeWatcher({ _ = model.lyrics }) { [weak self] in self?.playerChanged() },
        ]
    }

    func carPlayConnected() {
        carConnected = true
        reconcile()
    }

    func carPlayDisconnected() {
        carConnected = false
        reconcile()
    }

    /// Starts or ends the activity to match the car, the setting and the song.
    func reconcile() {
        guard let model else { return }
        let wanted = carConnected && model.settings.dashboardLiveActivity && model.player.song != nil
        if wanted, activity == nil { start(model) }
        if !wanted, activity != nil { end() }
    }

    func playerChanged() {
        guard let model else { return }
        guard activity != nil else {
            if carConnected { reconcile() }
            return
        }
        send(Self.state(model))
    }

    static func state(_ model: AppModel) -> LiveLyricsAttributes.ContentState {
        let player = model.player
        let cursor = model.lyricsCursor
        return .init(line: cursor.current ?? "", next: cursor.next ?? "",
                     shift: player.semitones == 0 ? "" : FifthsRing.label(ofShift: player.semitones),
                     playing: player.isPlaying, title: player.song?.title ?? "", artist: player.song?.artist ?? "")
    }

    /// Seconds to wait before the next update may go out.
    static func delay(since last: Date?, now: Date, minimum: TimeInterval = minimumInterval) -> TimeInterval {
        guard let last else { return 0 }
        return max(0, minimum - now.timeIntervalSince(last))
    }

    private func start(_ model: AppModel) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            log.info("Live Activities are off in Settings")
            return
        }
        let state = Self.state(model)
        let song = model.player.song
        do {
            activity = try Activity.request(attributes: LiveLyricsAttributes(title: song?.title ?? "", artist: song?.artist ?? ""),
                                            content: ActivityContent(state: state, staleDate: nil), pushType: nil)
            lastSent = (state, Date())
            sentCount += 1
            log.info("Live Activity started")
        } catch {
            // Starting needs a scene in front; the car's scene becoming active calls reconcile again.
            log.error("Live Activity didn't start: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func end() {
        trailing?.cancel()
        trailing = nil
        pending = nil
        lastSent = nil
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
        log.info("Live Activity ended")
    }

    /// Ends activities left from an earlier launch that ended without a disconnect.
    private func endAll() {
        for activity in Activity<LiveLyricsAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private func send(_ state: LiveLyricsAttributes.ContentState) {
        guard state != lastSent?.state else { pending = nil; return }
        pending = state
        let wait = Self.delay(since: lastSent?.at, now: Date())
        if wait <= 0 {
            flush()
        } else if trailing == nil {
            trailing = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.trailing = nil
                self?.flush()
            }
        }
    }

    private func flush() {
        guard let activity, let state = pending else { return }
        pending = nil
        let gap = lastSent.map { Date().timeIntervalSince($0.at) } ?? 0
        lastSent = (state, Date())
        sentCount += 1
        log.debug("Live Activity update \(self.sentCount) after \(String(format: "%.2f", gap), privacy: .public) s: \(state.line, privacy: .public)")
        Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
    }
}
