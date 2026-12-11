import SwiftUI

/// The lyrics in the place of the disc, with the ring hidden, floating over the cover's glow without a background, the
/// way Apple Music shows them: the current line in honey, the others dimmer and blurred the further they are from it,
/// and fading out at the top and the bottom. A tap on a line plays the song from a second before that line, a tap
/// anywhere else plays or pauses, and a pinch out (on the disc, which holds the pinch) zooms into the full screen
/// lyrics on the line in the middle. The lyrics come down onto the disc from above after a slide down on the record,
/// and a swipe left or right sends them back up and away and brings the record back (`HigherPlane` in Disc.swift).
struct LyricsDisc: View {
    @Environment(AppModel.self) private var model
    @Environment(\.turnPage) private var turnPage
    @Environment(\.lyricsPinch) private var pinch
    let ui: PlayerUI
    let size: CGFloat

    var body: some View {
        let zoom = LyricsLayout.zoomPoint(in: CGRect(x: 0, y: 0, width: size, height: size), full: false)
        LyricsContent(ui: ui, width: size, height: size)
            .frame(width: size, height: size)
            .contentShape(Rectangle())
            .onTapGesture { playPause(model.player) }
            // A pinch out grows the lyrics a little while the fingers move, around the line that the zoom to the full
            // screen keeps in place. The disc that catches the pinch keeps its size.
            .scaleEffect(pinch, anchor: UnitPoint(x: zoom.x / size, y: zoom.y / size))
            // Read outside the pinch's scale, which only draws the lyrics larger.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(LyricsLayout.zoomSpace)) } action: {
                ui.discLyricsFrame = $0
                ui.discZoomPoint = nil
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { _ in ui.lyricsDraggedAt = .now }
                    .onEnded { value in
                        ui.lyricsDraggedAt = .now
                        guard !ui.pinching else { return }
                        let dx = value.translation.width, dy = value.translation.height
                        // Without lines to scroll, a swipe up or down turns the page to the songs.
                        if abs(dy) > abs(dx) * 1.3, !hasLines, abs(dy) > 50 || abs(value.predictedEndTranslation.height) > 120 {
                            turnPage(dy < 0 ? .up : .down)
                            return
                        }
                        guard abs(dx) > abs(dy) * 1.3, abs(dx) > 50 || abs(value.predictedEndTranslation.width) > 120 else { return }
                        ui.showDiscFace(.record, of: model)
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

/// A tap on the lyrics away from their lines plays or pauses, as a tap on the record does.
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
    let ui: PlayerUI
    let width: CGFloat
    let height: CGFloat
    var full = false

    var body: some View {
        ZStack {
            switch model.lyrics {
            case let .ready(lines, credit, _):
                // Over the full screen, the lines get all the height, without the credit. Lyrics that a zoom brings in
                // open on the line that the other face showed.
                LyricsLines(ui: ui, lines: lines, width: width, height: height, full: full, credited: credit != nil && !full,
                            start: ui.zoomLine ?? model.currentLyric.index)
                if !full {
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        LyricsFoot(ui: ui, credit: credit, width: width, height: height)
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

/// The lines, scrolled so that the current one sits in the upper third: inside the disc's circle, or larger over the
/// full screen. A tap on a line plays the song from a second before the line starts, so the music leads into it.
///
/// A finger that scrolls the lines takes them over: they stay where the finger left them while the song plays on, and
/// the line at the height of the current one is the sharp one, with the others dimmer and blurred around it. After 10
/// seconds without a touch, or a tap on a line, they scroll back to the current line and follow it again.
private struct LyricsLines: View {
    @Environment(AppModel.self) private var model
    /// Beside the record in a wide window, the lines start along a circle around the ring.
    @Environment(\.lyricsCurve) private var curve
    @Environment(\.lyricsFont) private var font
    let ui: PlayerUI
    let lines: [LyricLine]
    let width: CGFloat
    let height: CGFloat
    var full = false
    /// The credit pill sits at the bottom, so the lines fade out above it instead of running under it.
    var credited = false
    /// The line tapped a moment ago, which keeps its highlight a little longer than a quick tap would.
    @State private var tapped: Int?
    @State private var tapFade: Task<Void, Never>?
    @State private var position = ScrollPosition(idType: Int.self)
    /// The lines scroll with the song. A finger that scrolls them turns this off until `Self.browseTime` passes
    /// without a touch.
    @State private var following = true
    /// The line at the height of the current line while a finger has the lines, which is drawn sharp.
    @State private var browsed: Int?
    @State private var resume: Task<Void, Never>?
    /// The line that the lyrics open on.
    private let start: Int

    init(ui: PlayerUI, lines: [LyricLine], width: CGFloat, height: CGFloat, full: Bool, credited: Bool, start: Int?) {
        self.ui = ui
        self.lines = lines
        self.width = width
        self.height = height
        self.full = full
        self.credited = credited
        self.start = min(max(0, start ?? 0), max(0, lines.count - 1))
    }

    /// How much larger the current line is drawn. Every line is laid out at the same size and weight and the current
    /// one is only scaled up from its leading edge, so its words keep their places and line breaks as it becomes current.
    private var lift: CGFloat { 1.05 }

    /// How long the lines stay where a finger left them before they scroll back to the current line.
    private static var browseTime: Duration { .seconds(10) }

    var body: some View {
        let current = model.currentLyric.index
        let curve = full ? nil : curve
        let margin = curve != nil ? 0 : LyricsLayout.margin(width: width, full: full)
        let lineWidth = (curve?.lineWidth(in: width) ?? width - 2 * margin) / lift
        // Beside the ring, the current line is level with its middle.
        let anchor = curve.map { UnitPoint(x: 0.5, y: $0.centre.y / max(1, height)) } ?? LyricsLayout.anchor(full: full)
        // The rows touch, with the room between the lines inside them, so a tap between two lines still lands on one.
        let gap: CGFloat = 2 + (full ? 7 : 6) / 2
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines.indices, id: \.self) { i in
                    let isCurrent = i == current
                    // The sharp line is the current one, or the one at its height while a finger has the lines.
                    let focus = following ? current : browsed ?? current
                    let distance = focus.map { i - $0 } ?? 1
                    Button {
                        play(from: i)
                    } label: {
                        Text(lines[i].text)
                            .font(Theme.font(font ?? LyricsLayout.fontSize(full: full), .heavy))
                            .foregroundStyle(isCurrent ? Theme.honeyText : Theme.ink.opacity(Self.opacity(distance)))
                            .multilineTextAlignment(.leading)
                            .frame(width: lineWidth, alignment: .leading)
                            .scaleEffect(isCurrent ? lift : 1, anchor: .leading)
                            .blur(radius: Self.blur(distance))
                            .lyricsZoomBlur()
                            .padding(.vertical, gap)
                            .padding(.leading, margin)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(LyricLineStyle(inset: max(0, margin - 10), lit: tapped == i))
                    // The whole row moves with its line, the fill of a tap too, so the room that the line leaves free
                    // beside the ring plays or pauses as the rest of the band does.
                    .modifier(CurveIndent(curve: curve))
                    .onGeometryChange(for: Bool.self) { proxy in
                        let frame = proxy.frame(in: .scrollView)
                        let y = height * anchor.y
                        return frame.minY <= y && frame.maxY > y
                    } action: { atAnchor in
                        guard atAnchor else { return }
                        ui.lyricsLine = i
                        if !following { browsed = i }
                    }
                    .id(i)
                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
                    .accessibilityIdentifier("lyric-\(i)")
                }
            }
            .scrollTargetLayout()
            // Room above the first line and below the last one, so that every line can reach the height where the
            // current line sits, the last one too. The zoom to and from the full screen expects the line there.
            .padding(.top, height * 0.45)
            .padding(.bottom, height * max(0.45, 1 - anchor.y))
            .animation(.spring(duration: 0.45, bounce: 0.12), value: current)
        }
        .scrollPosition($position, anchor: anchor)
        .scrollIndicators(.hidden)
        .onScrollPhaseChange { _, phase in
            switch phase {
            case .interacting, .decelerating:
                // A finger scrolls the lines, or they glide on after it: they stay where it leaves them.
                if following {
                    following = false
                    browsed = ui.lyricsLine
                }
                resume?.cancel()
            case .idle:
                guard !following else { return }
                resume?.cancel()
                resume = Task { @MainActor in
                    try? await Task.sleep(for: Self.browseTime)
                    guard !Task.isCancelled else { return }
                    follow(anchor: anchor)
                }
            default:
                break
            }
        }
        .onDisappear { resume?.cancel() }
        .onAppear {
            // The lyrics open already on their line, without scrolling there from the first line, which made people
            // feel sick. A scroll position given before the lines are laid out is ignored, so it is set here, before
            // the first frame that shows them.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { position.scrollTo(id: start, anchor: anchor) }
        }
        .onChange(of: current) {
            guard following else { return }
            withAnimation(.spring(duration: 0.55, bounce: 0.1)) {
                position.scrollTo(id: current ?? 0, anchor: anchor)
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

    /// Plays the song from a second before the line starts (never before the start of the song), so the music leads
    /// into the line, and lights the line for a moment. A finger that swiped and lifted over a line plays nothing.
    private func play(from i: Int) {
        guard !ui.lyricsJustDragged else { return }
        resume?.cancel()
        following = true
        browsed = nil
        model.player.seek(to: max(0, lines[i].time - 1))
        Haptics.tick()
        tapped = i
        tapFade?.cancel()
        tapFade = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            tapped = nil
        }
    }

    /// The lines scroll back to the current one and follow the song again.
    private func follow(anchor: UnitPoint) {
        following = true
        browsed = nil
        withAnimation(.spring(duration: 0.55, bounce: 0.1)) {
            position.scrollTo(id: model.currentLyric.index ?? 0, anchor: anchor)
        }
    }

    /// The line just before and the two after the sharp one are easy to read, so the next words can be seen coming;
    /// the rest are dimmer. The sharp line itself is the current one, in honey, or the line that a finger scrolled to.
    private static func opacity(_ distance: Int) -> Double {
        switch distance {
        case 0: 1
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

/// A line of the lyrics lights up with a soft fill behind it while it is pressed or was just tapped, and the fill fades
/// out once the finger lifts.
private struct LyricLineStyle: ButtonStyle {
    /// How far the fill stays from each side of the row, which spans the whole width of the lyrics.
    let inset: CGFloat
    let lit: Bool

    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isPressed || lit
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Theme.fill)
                    .padding(.horizontal, inset)
                    .opacity(on ? 1 : 0)
                    .animation(on ? .easeOut(duration: 0.08) : .easeOut(duration: 0.5), value: on)
            }
    }
}

/// The bottom of the lyrics on the disc, from a little above the credit to the edge, where the lines have faded out. A
/// swipe up or down that starts there sends the lyrics away and brings the record back, as a swipe sideways does,
/// since the lines above it scroll with a swipe up or down.
private struct LyricsFoot: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let credit: String?
    let width: CGFloat
    let height: CGFloat
    @Environment(\.lyricsCurve) private var curve

    var body: some View {
        let bottom = curve != nil ? 4 : width * 0.07
        VStack(spacing: 0) {
            if let credit {
                CreditPill(ui: ui, credit: credit)
            }
        }
        // Beside the ring, the credit starts on the curve, under the lines.
        .frame(maxWidth: .infinity, alignment: curve != nil ? .leading : .center)
        .padding(.leading, curve.map { $0.indent(height - bottom - 18) } ?? 0)
        .frame(height: 22 + 14, alignment: .bottom)
        .padding(.bottom, bottom)
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 10)
                .onChanged { _ in ui.lyricsDraggedAt = .now }
                .onEnded { value in
                    ui.lyricsDraggedAt = .now
                    guard !ui.pinching else { return }
                    let dx = value.translation.width, dy = value.translation.height
                    let predicted = value.predictedEndTranslation.height
                    guard abs(dy) > abs(dx) * 1.3, abs(dy) > 40 || abs(predicted) > 100 else { return }
                    ui.showDiscFace(.record, of: model)
                }
        )
    }
}

/// The source of the lyrics, which opens its site.
private struct CreditPill: View {
    let ui: PlayerUI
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
            guard let url, !ui.lyricsJustDragged else { return }
            openURL(url)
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

/// Moves a line of the lyrics to where the curve beside the ring starts it, at the height where the line is now. The
/// lines scroll, so each frame reads the height again.
private struct CurveIndent: ViewModifier {
    let curve: LyricsCurve?

    func body(content: Content) -> some View {
        if let curve {
            content.visualEffect { content, proxy in
                content.offset(x: curve.indent(proxy.frame(in: .named(LyricsCurve.space)).midY))
            }
        } else {
            content
        }
    }
}
