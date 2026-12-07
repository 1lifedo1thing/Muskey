import ActivityKit
import SwiftUI
import WidgetKit

@main
struct MuskeyLiveBundle: WidgetBundle {
    var body: some Widget { LyricsLiveActivity() }
}

/// The lyrics line in the CarPlay Dashboard (the small family), and on the Lock Screen and in the Dynamic Island
/// while CarPlay is connected.
struct LyricsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LiveLyricsAttributes.self) { context in
            FamilyView(state: context.state)
                .activityBackgroundTint(LivePalette.background)
                .activitySystemActionForegroundColor(LivePalette.ink)
        } dynamicIsland: { context in
            let text = LiveLyricsText(context.state)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ShiftPill(shift: context.state.shift, fontSize: 14)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    PlayStateGlyph(playing: context.state.playing, size: 15)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(text.primary)
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        if !text.secondary.isEmpty {
                            Text(text.secondary)
                                .font(.system(size: 14, weight: .medium, design: .rounded))
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                if context.state.shift.isEmpty {
                    Image(systemName: "music.mic").foregroundStyle(LivePalette.honey)
                } else {
                    ShiftPill(shift: context.state.shift, fontSize: 12)
                }
            } compactTrailing: {
                PlayStateGlyph(playing: context.state.playing, size: 13)
            } minimal: {
                Image(systemName: "music.mic").foregroundStyle(LivePalette.honey)
            }
        }
        .supplementalActivityFamilies([.small])
    }
}

/// Picks the layout by the activity family: small in the CarPlay Dashboard, medium on the Lock Screen.
private struct FamilyView: View {
    let state: LiveLyricsAttributes.ContentState
    @Environment(\.activityFamily) private var family

    var body: some View {
        switch family {
        case .small: LiveLyricsView(state: state, size: .small).padding(10)
        default: LiveLyricsView(state: state, size: .medium)
        }
    }
}
