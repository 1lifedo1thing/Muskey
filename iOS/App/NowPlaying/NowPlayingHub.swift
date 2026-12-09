import Foundation
import notify

/// Starts everything that shows the song outside the app's screen: the system's Now Playing, CarPlay, the
/// Dashboard Live Activity and the Live Activity of a recording. Called once from `Services.start()`.
@MainActor
enum NowPlayingHub {
    static func start(_ model: AppModel) {
        NowPlayingCenter.shared.attach(model)
        DashboardActivity.shared.attach(model)
        RecordingActivity.shared.attach(model)
        model.observers.append { model in
            NowPlayingCenter.shared.update(model)
            CarPlayHub.shared.playerChanged(model)
            DashboardActivity.shared.playerChanged()
        }
        if ProcessInfo.processInfo.arguments.contains("--mock") { CarTestHooks.install() }
    }
}

/// Lets a test drive CarPlay and the Live Activity in the `--mock` app, since the iOS Simulator has no CarPlay screen.
/// Each command is a Darwin notification named `com.lowtechguys.Muskey.test.carplay.<command>`, posted with
/// `xcrun simctl spawn <device> notifyutil -p <name>`. The template stack is written to the log (category CarPlay)
/// after every command.
@MainActor
enum CarTestHooks {
    static let prefix = "com.lowtechguys.Muskey.test.carplay."
    private static var navigation: OffscreenCarPlayNavigation?
    private static var tokens: [Int32] = []

    static let commands: [String] = ["connect", "disconnect", "dump", "recents", "queue", "artists", "albums", "upnext", "back", "nowplaying"]
        + CarPlayAction.allCases.map { "action.\($0)" }
        + (0 ..< 12).map { "album.\($0)" } + (0 ..< 12).map { "song.\($0)" } + (0 ..< 12).map { "line.\($0)" }

    static func install() {
        for command in commands {
            var token: Int32 = 0
            notify_register_dispatch(prefix + command, &token, DispatchQueue.main) { _ in
                MainActor.assumeIsolated { run(command) }
            }
            tokens.append(token)
        }
    }

    static func run(_ command: String) {
        let hub = CarPlayHub.shared
        switch command {
        case "connect":
            let navigation = OffscreenCarPlayNavigation()
            self.navigation = navigation
            hub.connect(navigation)
        case "disconnect":
            hub.disconnect()
            navigation = nil
        case "recents": hub.controller?.showRecents()
        case "queue": hub.controller?.showQueue()
        case "artists": hub.controller?.showArtists()
        case "albums": hub.controller?.showAlbums()
        case "upnext": hub.controller?.showLyrics()
        case "nowplaying": hub.controller?.showNowPlaying()
        case "back": navigation?.popTemplate(animated: false, completion: nil)
        default:
            let parts = command.split(separator: ".")
            guard parts.count == 2, let controller = hub.controller else { break }
            let name = String(parts[1])
            switch parts[0] {
            case "action":
                if let action = CarPlayAction.allCases.first(where: { "\($0)" == name }) { controller.perform(action) }
            case "album":
                let albums = AppModel.shared.library.artists.flatMap(\.albums)
                if let i = Int(name), albums.indices.contains(i) { controller.showAlbum(albums[i]) }
            case "song", "line":
                if let i = Int(name) { CarPlayDump.select(row: i, in: navigation?.topTemplate) }
            default: break
            }
        }
        CarPlayDump.log(navigation?.templates ?? [], activity: DashboardActivity.shared)
    }
}
