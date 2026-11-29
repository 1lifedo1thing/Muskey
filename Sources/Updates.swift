import AppKit
import os
import Sparkle

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "Updates")

final class Updates: NSObject, SPUStandardUserDriverDelegate, SPUUpdaterDelegate {
    static let shared = Updates()
    /// Settings > Updates > Update channel: true for Beta.
    static let channelKey = "betaUpdates"
    /// Settings > Updates > Update reminder: true for the gentle reminder in the HUD, false for Sparkle's update window.
    /// The key is the one that the other Low Tech Guys apps use.
    static let gentleKey = "gentleUpdateReminders"

    private(set) lazy var controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
    var updater: SPUUpdater { controller.updater }

    /// The version that a scheduled check found and that waits for a click on the gentle reminder, or nil.
    private(set) var newVersion: String? {
        didSet { if newVersion != oldValue { onNewVersion(newVersion) } }
    }

    /// The HUD and the menu bar menu show the reminder.
    var onNewVersion: (String?) -> Void = { _ in }

    func start() {
        UserDefaults.standard.register(defaults: [Self.gentleKey: true])
        _ = controller
        // `--update-version 1.4.2` shows the reminder without a check, for renders and tests.
        if let version = TestFlags.value("--update-version") { newVersion = version }
    }

    /// Check for Updates in Settings, and a click on the reminder, which shows Sparkle's window for the update that
    /// a scheduled check found.
    func check() {
        NSApp.activate()
        controller.checkForUpdates(nil)
    }

    /// Betas are published on the beta channel of the same feed.
    func allowedChannels(for _: SPUUpdater) -> Set<String> {
        UserDefaults.standard.bool(forKey: Self.channelKey) ? ["beta"] : []
    }

    // Muskey has no Dock icon, so a scheduled update shows as a reminder in the HUD instead of a window behind others.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// Sparkle shows an update itself only when it can take focus, like right after launch.
    func standardUserDriverShouldHandleShowingScheduledUpdate(_: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state _: SPUUserUpdateState) {
        // Updates that Sparkle shows itself, including the ones from Check for Updates, need no reminder.
        guard !handleShowingUpdate else {
            log.info("update: Sparkle shows v\(update.displayVersionString, privacy: .public) itself")
            return
        }
        // With the reminder set to the full dialog, Sparkle's window comes forward as a click on the reminder brings it.
        guard UserDefaults.standard.bool(forKey: Self.gentleKey) else {
            log.info("update: v\(update.displayVersionString, privacy: .public) found, showing the update window")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.check() }
            return
        }
        log.info("update: v\(update.displayVersionString, privacy: .public) found, gentle reminder in the HUD")
        newVersion = update.displayVersionString
    }

    /// The update was installed, skipped or put off, so the reminder goes.
    func standardUserDriverWillFinishUpdateSession() {
        if newVersion != nil { log.info("update: the update session ended, the reminder goes") }
        newVersion = nil
    }
}
