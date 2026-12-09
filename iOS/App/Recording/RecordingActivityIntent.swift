import AppIntents
import Foundation

/// The round button of the recording's Live Activity. The intent is compiled into the app and the MuskeyLive
/// extension, and iOS runs `perform()` in the app, which has the studio, also while the app is in the background.
struct RecordingToggleIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Pause or Record"
    static let isDiscoverable = false

    /// What the button showed when it was pressed: Pause, or Record. A button drawn before the latest update still
    /// does what it showed.
    @Parameter(title: "Pause", default: true)
    var pause: Bool

    init() {}

    init(pause: Bool) {
        self.pause = pause
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !MUSKEY_LIVE_EXTENSION
            if let studio = AppModel.shared?.studio {
                Self.apply(pause: pause, to: studio)
                // The new state shows before iOS takes the button's press as done.
                await RecordingActivity.shared.refresh()
            }
        #endif
        return .result()
    }
}

#if !MUSKEY_LIVE_EXTENSION
    extension RecordingToggleIntent {
        /// Pauses while the studio records or plays, and records while it is paused.
        @MainActor
        static func apply(pause: Bool, to studio: RecordingStudio) {
            if pause {
                if studio.state != .paused { studio.pause() }
            } else if studio.state == .paused {
                studio.record()
            }
        }
    }
#endif
