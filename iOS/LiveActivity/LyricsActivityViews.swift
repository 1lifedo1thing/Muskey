import SwiftUI
import UIKit

/// The web remote's palette for the Live Activity. The extension doesn't compile the app's Theme, so the few
/// colours it needs are repeated here with the same values (light and dark).
enum LivePalette {
    static let ink = dynamic(light: rgb(33, 20, 26), dark: rgb(255, 247, 245))
    static let muted = dynamic(light: rgb(74, 51, 61, 0.62), dark: rgb(232, 217, 219, 0.58))
    static let background = dynamic(light: rgb(255, 253, 252), dark: rgb(32, 29, 30))
    /// oklch(0.84 0.13 74) and its ink, the honey of the remote's key pill.
    static let honey = Color(UIColor(red: 0.992, green: 0.742, blue: 0.386, alpha: 1))
    static let honeyInk = Color(rgb(46, 28, 8))

    static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> UIColor {
        UIColor(red: r / 255, green: g / 255, blue: b / 255, alpha: a)
    }
}

/// The two lines of the activity: the line being sung with the next one dimmed under it, or the song title and its
/// artist before the first line and for songs without lyrics.
struct LiveLyricsText {
    var primary: String
    var secondary: String

    init(_ state: LiveLyricsAttributes.ContentState) {
        if state.line.isEmpty {
            primary = state.title
            secondary = state.artist
        } else {
            primary = state.line
            secondary = state.next
        }
    }
}

/// How big the activity is drawn: the Lock Screen and banners, or the small family of the CarPlay Dashboard.
enum LiveLyricsSize { case medium, small }

struct LiveLyricsView: View {
    let state: LiveLyricsAttributes.ContentState
    let size: LiveLyricsSize

    var body: some View {
        let text = LiveLyricsText(state)
        switch size {
        case .medium:
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(text.primary)
                        .font(.system(size: 19, weight: .semibold, design: .rounded))
                        .foregroundStyle(LivePalette.ink)
                        .lineLimit(2)
                    if !text.secondary.isEmpty {
                        Text(text.secondary)
                            .font(.system(size: 15, weight: .medium, design: .rounded))
                            .foregroundStyle(LivePalette.muted)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 8) {
                    ShiftPill(shift: state.shift, fontSize: 14)
                    PlayStateGlyph(playing: state.playing, size: 15)
                }
            }
            .padding(16)
        case .small:
            // The Dashboard draws this at 240×100, 240×78 or 170×78 points, depending on the car. The line being sung
            // stays whole. The first layout that fits wins: three lines to come before two, and the smaller text
            // before fewer lines, so every size shows at least two lines to come.
            let lines = LiveLyricsLines(state)
            ViewThatFits(in: .vertical) {
                small(lines, coming: 3, compact: false)
                small(lines, coming: 3, compact: true)
                small(lines, coming: 2, compact: false)
                small(lines, coming: 2, compact: true)
                small(lines, coming: 1, compact: true)
                small(lines, coming: 0, compact: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }

    private func small(_ lines: LiveLyricsLines, coming count: Int, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 1 : 2) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(lines.lead)
                    .font(.system(size: compact ? 14 : 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(LivePalette.ink)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ShiftPill(shift: state.shift, fontSize: 11)
                if !state.playing { PlayStateGlyph(playing: false, size: 11) }
            }
            ForEach(Array(lines.coming.prefix(count).enumerated()), id: \.offset) { index, line in
                Text(line)
                    .font(.system(size: compact ? 12 : 13, weight: .medium, design: .rounded))
                    .foregroundStyle(LivePalette.muted)
                    .opacity(index == 0 ? 1 : 0.75)
                    .lineLimit(1)
            }
        }
    }
}

/// The lines of the small family, top to bottom: the line being sung, then the lines after it. Before the first line
/// and during a break the song's title leads the lines to come; a song without lyrics shows its title and artist.
struct LiveLyricsLines {
    var lead: String
    var coming: [String]

    init(_ state: LiveLyricsAttributes.ContentState) {
        let upcoming = ([state.next] + state.later).filter { !$0.isEmpty }
        if !state.line.isEmpty {
            lead = state.line
            coming = upcoming
        } else {
            lead = state.title
            coming = upcoming.isEmpty ? [state.artist].filter { !$0.isEmpty } : upcoming
        }
    }
}

/// The key shift in the remote's honey pill ("+2"). Nothing at 0.
struct ShiftPill: View {
    let shift: String
    var fontSize: CGFloat = 13

    var body: some View {
        if !shift.isEmpty {
            Text(shift)
                .font(.system(size: fontSize, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(LivePalette.honeyInk)
                .padding(.horizontal, fontSize * 0.45)
                .padding(.vertical, fontSize * 0.12)
                .background(LivePalette.honey, in: RoundedRectangle(cornerRadius: fontSize * 0.6, style: .continuous))
        }
    }
}

struct PlayStateGlyph: View {
    let playing: Bool
    var size: CGFloat = 14

    var body: some View {
        Image(systemName: playing ? "waveform" : "pause.fill")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(LivePalette.muted)
    }
}
