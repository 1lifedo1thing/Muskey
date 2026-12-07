import ActivityKit
import SwiftUI
import WidgetKit

@main
struct MuskeyLiveBundle: WidgetBundle {
    var body: some Widget { LyricsLiveActivity() }
}

/// The current lyrics line in the CarPlay Dashboard (small family).
struct LyricsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LiveLyricsAttributes.self) { context in
            VStack(alignment: .leading, spacing: 4) {
                Text(context.state.line).font(.system(.headline, design: .rounded))
                Text(context.state.next).font(.system(.subheadline, design: .rounded)).foregroundStyle(.secondary)
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) { Text(context.state.line) }
            } compactLeading: {
                Text(context.state.shift)
            } compactTrailing: {
                Image(systemName: "music.note")
            } minimal: {
                Image(systemName: "music.note")
            }
        }
        .supplementalActivityFamilies([.small])
    }
}
