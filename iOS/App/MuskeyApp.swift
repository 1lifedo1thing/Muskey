import AVFoundation
import SwiftUI

@main
struct MuskeyApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(AppModel.shared)
                .testAnimationsOff()
                .onOpenURL { url in AppModel.shared.handle(url) }
                // A link that the Share sheet couldn't open the app with waits in the App Group.
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    AppModel.shared.takeSharedLink()
                }
        }
        .commands { ControlsCommands() }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        MainActor.assumeIsolated { Services.start() }
        Task.detached(priority: .utility) { LocalFolder.emptyTrash() }
        return true
    }

    /// The songs face turns to landscape, and every other screen stays upright.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { OrientationLock.mask }
    }

    /// iOS woke the app for a model download that ended while it was in the background.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        MainActor.assumeIsolated {
            guard identifier == LiveModelStore.sessionIdentifier else { return completionHandler() }
            LiveModelStore.backgroundEventsDone = completionHandler
            _ = LiveModelStore.shared
        }
    }
}

/// Builds the app's model with the real parts, or with mocks for UI tests and previews.
@MainActor
enum Services {
    static func start() {
        guard AppModel.shared == nil else { return }
        defer { if let model = AppModel.shared { NowPlayingHub.start(model) } }
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--mock") {
            // A link that an earlier share left behind would show up in the search bar of every test.
            ShareInbox.clear()
            AppModel.shared = MockServices.model(scenario: args.first { $0.hasPrefix("--scenario=") }.map { String($0.dropFirst(11)) })
            return
        }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        AppModel.shared = AppModel(engine: LiveServices.engine(), mac: LiveServices.mac(), lyrics: LiveServices.lyrics(),
                                   analyzer: LiveServices.analyzer(), models: LiveServices.models(),
                                   recorder: LiveServices.recorder(), studio: LiveServices.studio(), notes: LiveServices.notes(),
                                   links: LiveServices.links())
        // No song is loaded at launch, so the app opens on the songs instead of an empty record.
        AppModel.shared.face = .songs
        // The Mac's songs of its last answer show at once, also in the car when the app starts in the background, and
        // whether the Mac answers or not. Its kept and cached songs play from the iPhone either way.
        if let link = AppModel.shared.macLink { AppModel.shared.library.macSongs = link.listedSongs() }
        Task { await AppModel.shared.library.scanLocal() }
    }
}
