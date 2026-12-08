import SwiftUI

/// The lyrics in the place of the disc, with the ring hidden, floating over the cover's glow without a background, the
/// way Apple Music shows them: the current line in honey, the others dimmer and blurred the further they are from it,
/// and fading out at the top and the bottom. A tap plays or pauses, a long press on a line moves the song there, a
/// swipe left or right brings the record back, and a pinch out (on the disc, which holds the pinch) fills the screen.
struct LyricsDisc: View {
    @Environment(AppModel.self) private var model
    @Environment(\.turnPage) private var turnPage
    let ui: PlayerUI
    let size: CGFloat

    var body: some View {
        LyricsContent(width: size, height: size)
            .frame(width: size, height: size)
            .contentShape(Rectangle())
            .onTapGesture { playPause(model.player) }
            // A pinch out grows the lyrics a little while the fingers move, towards the full screen.
            .scaleEffect(min(1.4, max(0.92, ui.pinch)))
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onEnded { value in
                        guard !ui.pinching else { return }
                        let dx = value.translation.width, dy = value.translation.height
                        // Without lines to scroll, a swipe up or down turns the page, as it does on the record.
                        if abs(dy) > abs(dx) * 1.3, !hasLines, abs(dy) > 50 || abs(value.predictedEndTranslation.height) > 120 {
                            turnPage(dy < 0 ? .up : .down)
                            return
                        }
                        guard abs(dx) > abs(dy) * 1.3, abs(dx) > 50 || abs(value.predictedEndTranslation.width) > 120 else { return }
                        ui.showDiscFace(.record, of: model, finger: dx < 0 ? -1 : 1)
                    }
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lyrics")
            .accessibilityAction(named: "Fill screen") { ui.setLyricsFull(true) }
            .accessibilityAction(named: "Record") { ui.showDiscFace(.record, of: model) }
    }

    private var hasLines: Bool {
        if case .ready = model.lyrics { return true }
        return false
    }
}

/// A tap on the lyrics plays or pauses, as a tap on the record does.
@MainActor func playPause(_ player: Player) {
    guard player.song != nil else { return }
    player.togglePlay()
    Haptics.tap()
}

/// What the lyrics show, on the disc or over the full screen: the lines with the source's credit at the bottom,
/// "Lyrics unavailable" with Retry, a spinner while they load, and the progress of lyrics that no source has while
/// they are written by ear, which turns red with Retry when that fails.
struct LyricsContent: View {
    @Environment(AppModel.self) private var model
    let width: CGFloat
    let height: CGFloat
    var full = false

    var body: some View {
        ZStack {
            switch model.lyrics {
            case let .ready(lines, credit, _):
                // Over the full screen, the lines get all the height, without the credit.
                LyricsLines(lines: lines, width: width, height: height, full: full, credited: credit != nil && !full)
                if let credit, !full {
                    VStack {
                        Spacer()
                        CreditPill(credit: credit)
                            .padding(.bottom, width * 0.07)
                    }
                }
            case .unavailable, .none:
                VStack(spacing: 8) {
                    StatePill(text: "Lyrics unavailable")
                    if model.player.song != nil {
                        RetryButton { model.retryLyrics() }
                            .accessibilityIdentifier("lyricsRetry")
                    }
                }
            case let .writing(progress):
                StatePill(text: progress.map { "Transcribing lyrics \(Int(($0 * 100).rounded(.down)))%" } ?? "Transcribing lyrics")
                    .contentTransition(.numericText())
                    .animation(.snappy(duration: 0.2), value: progress)
                    .accessibilityIdentifier("lyricsWriting")
            case .writeFailed:
                HStack(spacing: 8) {
                    // The pill's identifier goes on before the ✕, which keeps its own.
                    StatePill(text: "Transcribe failed", tint: Theme.redTint, color: Theme.redText)
                        .accessibilityIdentifier("lyricsWriteFailed")
                        .overlay(alignment: .topTrailing) {
                            Button {
                                model.lyrics = .unavailable
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .heavy))
                                    .foregroundStyle(Theme.ink)
                                    .frame(width: 18, height: 18)
                                    .background(Theme.card, in: .circle)
                                    .overlay(Circle().strokeBorder(Theme.cardLine, lineWidth: 1))
                                    .padding(10)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .offset(x: 18, y: -18)
                            .accessibilityLabel("Dismiss")
                            .accessibilityIdentifier("lyricsWriteDismiss")
                        }
                    RetryButton { model.retryWritingLyrics() }
                        .accessibilityIdentifier("lyricsWriteRetry")
                }
            case .loading:
                ProgressView()
                    .tint(Theme.muted)
            }
        }
        .frame(width: width, height: height)
    }
}

/// "Lyrics unavailable", "Transcribing lyrics 40%" and "Transcribe failed": one capsule in the middle of the lyrics.
private struct StatePill: View {
    let text: String
    var tint: Color = Theme.fill
    var color: Color = Theme.muted

    var body: some View {
        Text(text)
            .font(Theme.font(13, .semibold))
            .monospacedDigit()
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(tint, in: .capsule)
    }
}

private struct RetryButton: View {
    let action: () -> Void

    var body: some View {
        Button("Retry", action: action)
            .buttonStyle(.plain)
            .font(Theme.font(14, .bold))
            .foregroundStyle(Color(Theme.honeyInk))
            .padding(.horizontal, 16)
            .frame(height: 34)
            .background(Color(Theme.honey), in: .capsule)
    }
}

/// The lines, scrolled so that the current one sits in the middle: inside the disc's circle, or larger over the full
/// screen.
private struct LyricsLines: View {
    @Environment(AppModel.self) private var model
    let lines: [LyricLine]
    let width: CGFloat
    let height: CGFloat
    var full = false
    /// The credit pill sits at the bottom, so the lines fade out above it instead of running under it.
    var credited = false

    /// How much larger the current line is drawn. Every line is laid out at the same size and weight and the current
    /// one is only scaled up from its leading edge, so its words keep their places and line breaks as it becomes current.
    private var lift: CGFloat { 1.05 }

    var body: some View {
        let current = model.currentLyric.index
        let margin = full ? 24 : width * 0.07
        let lineWidth = (width - 2 * margin) / lift
        ScrollViewReader { reader in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: full ? 7 : 6) {
                    ForEach(lines.indices, id: \.self) { i in
                        let isCurrent = i == current
                        let distance = current.map { i - $0 } ?? 1
                        Text(lines[i].text)
                            .font(Theme.font(full ? 24 : 21, .heavy))
                            .foregroundStyle(isCurrent ? Theme.honeyText : Theme.ink.opacity(Self.opacity(distance)))
                            .multilineTextAlignment(.leading)
                            .frame(width: lineWidth, alignment: .leading)
                            .scaleEffect(isCurrent ? lift : 1, anchor: .leading)
                            .blur(radius: Self.blur(distance))
                            .padding(.vertical, 2)
                            .padding(.leading, margin)
                            .contentShape(Rectangle())
                            .onLongPressGesture(minimumDuration: 0.35) {
                                model.player.seek(to: lines[i].time)
                                Haptics.tick()
                            }
                            .id(i)
                            .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction(named: "Play from here") { model.player.seek(to: lines[i].time) }
                            .accessibilityIdentifier("lyric-\(i)")
                    }
                }
                .padding(.vertical, height * 0.45)
                .animation(.spring(duration: 0.45, bounce: 0.12), value: current)
            }
            .scrollIndicators(.hidden)
            .onChange(of: current, initial: true) {
                // The current line sits in the upper third, so the lines that come next have room below it. Over the full
                // screen it sits higher, since there are more lines to come below it.
                withAnimation(.spring(duration: 0.55, bounce: 0.1)) {
                    reader.scrollTo(current ?? 0, anchor: UnitPoint(x: 0.5, y: full ? 0.26 : 0.36))
                }
            }
        }
        .mask {
            // The lines fade out towards the top and the bottom, with no edge to the area that holds them.
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: full ? 0.1 : 0.2),
                .init(color: .black, location: credited ? 0.74 : full ? 0.86 : 0.82),
                .init(color: .clear, location: credited ? 0.88 : 1),
            ], startPoint: .top, endPoint: .bottom)
        }
    }

    /// The line just before and the two after the current one are easy to read, so the next words can be seen coming;
    /// the rest are dimmer.
    private static func opacity(_ distance: Int) -> Double {
        switch distance {
        case 1: 0.62
        case -1, 2: 0.46
        case -2, 3: 0.34
        default: 0.24
        }
    }

    /// Lines away from the current one go out of focus, a little more for each line.
    private static func blur(_ distance: Int) -> CGFloat {
        switch abs(distance) {
        case 0: 0
        case 1: 0.5
        case 2: 1.2
        default: 2
        }
    }
}

/// The source of the lyrics, which opens its site.
private struct CreditPill: View {
    let credit: String
    @Environment(\.openURL) private var openURL

    private var url: URL? {
        switch credit.lowercased() {
        case "lrclib": URL(string: "https://lrclib.net")
        case "lrc.red": URL(string: "https://lrc.red")
        case "netease": URL(string: "https://music.163.com")
        case "amll": URL(string: "https://github.com/Steve-xmh/amll-ttml-db")
        default: nil
        }
    }

    var body: some View {
        Button {
            if let url { openURL(url) }
        } label: {
            Text(url == nil ? credit : "\(credit) ↗")
                .font(Theme.font(12, .bold))
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(.ultraThinMaterial, in: .capsule)
        }
        .buttonStyle(.plain)
        .disabled(url == nil)
        .accessibilityIdentifier("lyricsCredit")
    }
}
