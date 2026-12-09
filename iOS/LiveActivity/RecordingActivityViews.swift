import AppIntents
import SwiftUI
import UIKit

// The recording's Live Activity: the Lock Screen card and the pieces of the Dynamic Island. Compiled into the app as
// well, for the render tests.

/// The activity's colours: the web remote's palette (LivePalette) and the record red of the recording screen. The
/// card's colours come from RecordingColors.xcassets, because the extension draws the activity ahead of time: a named
/// colour is resolved where the activity shows, in the Lock Screen's light or dark appearance, while a dynamic UIColor
/// or a branch on the colour scheme is resolved in the extension and stays dark on a light Lock Screen.
struct RecordingPalette {
    let ink: Color
    let muted: Color
    let background: Color
    /// oklch(0.6 0.21 26) in light mode, oklch(0.68 0.2 26) in dark mode.
    let red: Color

    static let card = RecordingPalette(ink: Color("RecordingInk"), muted: Color("RecordingMuted"),
                                       background: Color("RecordingBackground"), red: Color("RecordingRed"))
    /// The Dynamic Island is black in both modes.
    static let island = RecordingPalette(ink: .white, muted: .white.opacity(0.55), background: .black,
                                         red: Color(LivePalette.rgb(252, 88, 82, 1)))
}

/// Where a piece of the activity is drawn: on the Lock Screen's card, or in the Dynamic Island.
enum RecordingActivitySurface {
    case card, island

    var palette: RecordingPalette { self == .island ? .island : .card }
}

/// The red dot: full while recording, honey while playing the recording back, faint while paused.
struct RecordingDot: View {
    let state: RecordingActivityAttributes.ContentState
    var surface = RecordingActivitySurface.card
    var size: CGFloat = 9

    var body: some View {
        Circle()
            .fill(state.playing ? LivePalette.honey : surface.palette.red)
            .opacity(state.running ? 1 : 0.35)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The playhead's time, as a timer text that iOS moves while the time runs and that stands still while paused.
struct RecordingTime: View {
    let state: RecordingActivityAttributes.ContentState
    var surface = RecordingActivitySurface.card
    var fontSize: CGFloat = 15

    var body: some View {
        // A timer text takes all the width it is offered, so it gets the width of the longest time it can show
        // before the next update.
        Text(timerInterval: state.timerRange, pauseTime: state.pauseTime, countsDown: false, showsHours: true)
            .font(.system(size: fontSize, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(surface.palette.ink)
            .lineLimit(1)
            .multilineTextAlignment(.leading)
            .frame(width: Self.width(time: state.time(at: Date()), fontSize: fontSize), alignment: .leading)
    }

    /// The width of "0:00", "00:00" or "0:00:00", whichever the time needs a few seconds from now.
    static func width(time: TimeInterval, fontSize: CGFloat) -> CGFloat {
        let sample = time >= 3595 ? "0:00:00" : time >= 595 ? "00:00" : "0:00"
        var font = UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold)
        if let rounded = font.fontDescriptor.withDesign(.rounded) { font = UIFont(descriptor: rounded, size: fontSize) }
        return ceil((sample as NSString).size(withAttributes: [.font: font]).width) + 1
    }
}

/// Six level bars, the oldest on the left: red while recording, honey while playing back, short and faint while
/// paused.
struct RecordingBars: View {
    let state: RecordingActivityAttributes.ContentState
    var surface = RecordingActivitySurface.card
    var height: CGFloat = 14
    var barWidth: CGFloat = 3
    var spacing: CGFloat = 2.5

    var body: some View {
        let palette = surface.palette
        let colour = !state.running ? palette.muted.opacity(0.6) : state.playing ? LivePalette.honey : palette.red
        HStack(alignment: .center, spacing: spacing) {
            ForEach(0 ..< 6, id: \.self) { i in
                let level = i < state.levels.count ? state.levels[i] : 0
                // A bar grows from a dot, so a quiet level still shows.
                Capsule()
                    .fill(colour)
                    .frame(width: barWidth, height: barWidth + (height - barWidth) * CGFloat(min(1, max(0, level))))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// The round red button: two white bars that pause while the time runs, a white dot that records while paused.
struct RecordingButton: View {
    let state: RecordingActivityAttributes.ContentState
    var surface = RecordingActivitySurface.card
    var size: CGFloat = 48

    var body: some View {
        Button(intent: RecordingToggleIntent(pause: state.running)) {
            ZStack {
                Circle().fill(surface.palette.red)
                if state.running {
                    HStack(spacing: size * 0.1) {
                        bar
                        bar
                    }
                } else {
                    Circle().fill(.white).frame(width: size * 0.4, height: size * 0.4)
                }
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.running ? "Pause" : "Record")
    }

    private var bar: some View {
        RoundedRectangle(cornerRadius: size * 0.035, style: .continuous)
            .fill(.white)
            .frame(width: size * 0.1, height: size * 0.34)
    }
}

/// The name, and the key and tempo under it.
struct RecordingTitle: View {
    let state: RecordingActivityAttributes.ContentState
    var surface = RecordingActivitySurface.card
    var nameSize: CGFloat = 16

    var body: some View {
        let palette = surface.palette
        VStack(alignment: .leading, spacing: 1) {
            Text(state.name)
                .font(.system(size: nameSize, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
            if !state.details.isEmpty {
                Text(state.details)
                    .font(.system(size: nameSize - 2, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.muted)
                    .lineLimit(1)
            }
        }
    }
}

/// The Lock Screen card: the dot, the time and the level on top, the name and the key and tempo under them, and the
/// button on the right.
struct RecordingLockScreenView: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 8) {
                    RecordingDot(state: state, size: 10)
                    RecordingTime(state: state, fontSize: 22)
                    RecordingBars(state: state, height: 18)
                }
                RecordingTitle(state: state)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            RecordingButton(state: state, size: 52)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }
}

/// The Dynamic Island's compact leading side: the dot and the time.
struct RecordingIslandClock: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 6) {
            RecordingDot(state: state, surface: .island, size: 8)
            RecordingTime(state: state, surface: .island, fontSize: 15)
        }
        .padding(.leading, 2)
    }
}

/// The Dynamic Island's compact trailing side: the level bars.
struct RecordingIslandLevel: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        RecordingBars(state: state, surface: .island, height: 14, barWidth: 3, spacing: 2)
            .padding(.trailing, 2)
    }
}

/// The expanded Dynamic Island's leading region: the dot and a large time.
struct RecordingIslandExpandedClock: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 8) {
            RecordingDot(state: state, surface: .island, size: 10)
            RecordingTime(state: state, surface: .island, fontSize: 28)
        }
        .padding(.leading, 6)
        .frame(maxHeight: .infinity, alignment: .center)
    }
}

/// The expanded Dynamic Island's bottom region: the name, the key and tempo, and the level.
struct RecordingIslandExpandedDetails: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            RecordingTitle(state: state, surface: .island)
                .frame(maxWidth: .infinity, alignment: .leading)
            RecordingBars(state: state, surface: .island, height: 20, barWidth: 3.5, spacing: 2.5)
        }
        .padding(.horizontal, 6)
    }
}
