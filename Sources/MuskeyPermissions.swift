import AppKit

/// The rows of Muskey's Permissions window (FeedbackKit's `PermissionsWindow`), from the approved copy in the
/// Permissions page. Row ids are the `highlight` values of `muskey://permissions?highlight=<id>`.
enum MuskeyPermissions {
    /// The players whose AppleScript sets the time for the seek keys, and Spotify, whose AppleScript plays Spotify
    /// links (`PlayerScript.positionKey`, `Spotify.bundleID`). Only the installed ones get a chip, since a chip of an
    /// app that isn't there could only show its bundle ID.
    static let scriptedPlayers = ["com.spotify.client", "com.apple.Music", "com.apple.TV", "com.swinsian.Swinsian", "org.videolan.vlc"]

    /// The row whose pane the reminders of the features that hear other apps open.
    @MainActor static var systemAudioRecording: PermissionRow { rows[0] }

    @MainActor static var rows: [PermissionRow] {
        [
            PermissionRow(
                id: "systemAudioRecording", kind: .systemAudioRecording, section: .required,
                use: "Needed for analyzing and applying adjustments to the live audio playing from other apps",
                without: "App will only work with files and URLs",
                note: "Listed under Screen & System Audio Recording",
                // TCC has no public check for system audio, so Muskey reads it the way its listens do.
                check: {
                    switch AudioCapturePermission.status {
                    case .granted: .allowed
                    case .denied: .denied
                    case .undetermined: .notAsked
                    }
                },
                request: { await withCheckedContinuation { done in AudioCapturePermission.request { _ in done.resume() } } }
            ),
            PermissionRow(
                id: "microphone", kind: .microphone, section: .optional,
                use: "Needed for “Record from Microphone”",
                without: "Only a phone's microphone will be able to record, through the web remote"
            ),
            PermissionRow(
                id: "automation", kind: .automation, section: .optional,
                use: "Needed for seeking in music players that ignore Now Playing seeks, opening Spotify links",
                without: "All of the listed features will stop working",
                automationTargets: scriptedPlayers.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
            ),
            // The web remote only listens, which needs no permission. The address menu of Settings > Remote looks up the
            // Mac's network names, which makes macOS ask, and so does a Whisper server on the same network. The state is
            // read by browsing for `_muskey._tcp`, which nothing advertises, listed in NSBonjourServices for that.
            PermissionRow(
                id: "localNetwork", kind: .localNetwork, section: .optional,
                use: "Needed for the network names of this Mac in Settings > Remote, and for a Whisper server on the same network",
                without: "Some network names won't be listed, and a Whisper server on the same network can't be reached",
                bonjourType: "_muskey._tcp"
            ),
            PermissionRow(
                id: "administratorPassword", kind: .administratorPassword, section: .accounts,
                use: "Needed for the “Keep debug logs” feature",
                without: "Only non-debug logs will be kept on disk"
            ),
            PermissionRow(
                id: "launchAtLogin", kind: .launchAtLogin, section: .background,
                title: "Launch at login",
                use: "Muskey launches automatically after login, on by default",
                without: "The hotkey won't work until Muskey is launched manually",
                // The switch of Settings > General, which registers the login item.
                isOn: { Preferences.shared.launchAtLogin },
                setOn: { Preferences.shared.launchAtLogin = $0 }
            ),
            PermissionRow(
                id: "keepDebugLogs", kind: .keepDebugLogs, section: .background,
                use: "A small system task that keeps debug lines for reports, and removes itself when the time is up",
                without: "Only non-debug logs will be kept on disk"
            ),
            PermissionRow(
                id: "nowPlayingHelper", kind: .helper, section: .background,
                title: "Now Playing helper",
                use: "Needed for song names, lyrics and song changes from the playing app"
            ),
        ]
    }
}
