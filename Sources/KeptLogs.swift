import SwiftUI

// "Keep debug logs" in Settings > General and in the Send feedback window. Both drive FeedbackKit's
// `FeedbackKeptLogs`, which installs the LaunchDaemon, writes its control file and reads its state back: the label,
// the control file and the daemon's program are the ones that Muskey's own copy of that code used before, so a daemon
// that an older Muskey installed keeps working.

// MARK: - KeptLogsRow

/// The row of Settings > General: a switch for keeping the debug logs, and how long to keep them for.
struct KeptLogsRow: View {
    @ObservedObject var logs: FeedbackKeptLogs

    /// Brings over the time that the old Settings row kept under its own key, once.
    static func migrate() {
        let defaults = UserDefaults.standard
        guard let old = defaults.string(forKey: "keptLogsDuration") else { return }
        if defaults.string(forKey: "feedbackKeptLogsDuration-Muskey") == nil {
            defaults.set(old, forKey: "feedbackKeptLogsDuration-Muskey")
        }
        defaults.removeObject(forKey: "keptLogsDuration")
    }

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                Picker("Keep for", selection: Binding(get: { logs.duration }, set: { logs.choose($0) })) {
                    ForEach(FeedbackKeptLogs.Duration.allCases) { duration in
                        Text(duration.label).tag(duration)
                    }
                }
                .labelsHidden()
                .fixedSize()
                Toggle("Keep debug logs", isOn: Binding(get: { logs.isOn }, set: { logs.setOn($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(logs.installing)
            }
        } label: {
            Text("Keep debug logs")
            if logs.installing {
                Text("Waiting for the administrator password")
            } else if let error = logs.error {
                Text("Couldn't keep logs: \(error)")
            } else if logs.isOn {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(verbatim: logs.detail(at: context.date))
                }
            }
        }
        .help(logs.isOn ? "" : "Asks for an administrator password")
        // The daemon may have ended the time while Settings was closed.
        .onAppear { logs.refresh() }
    }
}
