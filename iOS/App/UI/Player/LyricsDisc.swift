import SwiftUI

/// The lyrics over the whole circle of the disc, with the ring hidden: the current line in honey and larger, the lines
/// before and after it a little dimmed, scrolling smoothly as the song plays. A tap on a line moves the song there, a swipe left or right
/// brings the record back, and a pinch out (on the disc, which holds the pinch) fills the screen with them.
struct LyricsDisc: View {
    @Environment(AppModel.self) private var model
    @Environment(\.turnPage) private var turnPage
    let ui: PlayerUI
    let size: CGFloat

    var body: some View {
        LyricsContent(width: size, height: size)
            .frame(width: size, height: size)
            .background { Panel(glow: ui.glow).clipShape(.circle) }
            .contentShape(.circle)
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

/// What the lyrics show, on the disc or over the full screen: the lines with the source's credit at the bottom,
/// "Lyrics unavailable" with Retry, or a spinner while they load.
struct LyricsContent: View {
    @Environment(AppModel.self) private var model
    let width: CGFloat
    let height: CGFloat
    var full = false
    @State private var retrying = false

    var body: some View {
        ZStack {
            switch model.lyrics {
            case let .ready(lines, credit, _):
                LyricsLines(lines: lines, width: width, height: height, full: full, credited: credit != nil)
                if let credit {
                    VStack {
                        Spacer()
                        CreditPill(credit: credit)
                            .padding(.bottom, full ? 14 : width * 0.07)
                    }
                }
            case .unavailable, .none:
                VStack(spacing: 8) {
                    Text("Lyrics unavailable")
                        .font(Theme.font(13, .semibold))
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(Theme.fill, in: .capsule)
                    if model.player.song != nil {
                        Button("Retry", action: retry)
                            .buttonStyle(.plain)
                            .font(Theme.font(14, .bold))
                            .foregroundStyle(Color(Theme.honeyInk))
                            .padding(.horizontal, 16)
                            .frame(height: 34)
                            .background(Color(Theme.honey), in: .capsule)
                            .disabled(retrying)
                            .accessibilityIdentifier("lyricsRetry")
                    }
                }
            case .loading:
                ProgressView()
                    .tint(Theme.muted)
            }
        }
        .frame(width: width, height: height)
    }

    /// Asks the lyrics sources again for the song that plays.
    private func retry() {
        let player = model.player
        guard let song = player.song, let service = model.lyricsService else { return }
        retrying = true
        model.lyrics = .loading
        let audio: URL? = switch song.source {
        case let .local(path): Library.folder.appendingPathComponent(path)
        case .mac: model.mac?.cachedFile(for: song)
        case .macStream: nil
        }
        Task {
            let result = await service.lyrics(for: song, audio: audio)
            if player.song?.id == song.id { model.lyrics = result }
            retrying = false
        }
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
    /// one is only scaled up, so its words keep their places and line breaks as it becomes current.
    private var lift: CGFloat { full ? 1.22 : 1.18 }

    var body: some View {
        let current = model.currentLyric.index
        // In the circle, the lines keep away from its curved edges; each is laid out narrow enough to stay inside
        // once it is scaled up.
        let margin = full ? 22 : width * 0.13
        let lineWidth = (width - 2 * margin) / lift
        ScrollViewReader { reader in
            ScrollView(.vertical) {
                VStack(spacing: full ? 16 : 11) {
                    ForEach(lines.indices, id: \.self) { i in
                        let isCurrent = i == current
                        Text(lines[i].text)
                            .font(Theme.font(full ? 21 : 16, .bold))
                            .foregroundStyle(isCurrent ? Theme.honeyText : Theme.ink.opacity(neighbourOpacity(i, current)))
                            .multilineTextAlignment(.center)
                            .frame(width: lineWidth)
                            .scaleEffect(isCurrent ? lift : 1)
                            .padding(.vertical, isCurrent ? (full ? 7 : 5) : 0)
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                model.player.seek(to: lines[i].time)
                                Haptics.tick()
                            }
                            .id(i)
                            .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
                            .accessibilityIdentifier("lyric-\(i)")
                    }
                }
                .padding(.vertical, height * (full ? 0.4 : 0.42))
                .animation(.snappy(duration: 0.3), value: current)
            }
            .scrollIndicators(.hidden)
            .onChange(of: current, initial: true) {
                // The current line sits a little above the middle, so more of the lines that come next show.
                withAnimation(.smooth(duration: 0.5)) { reader.scrollTo(current ?? 0, anchor: UnitPoint(x: 0.5, y: 0.42)) }
            }
        }
        .mask {
            // The lines fade out towards the top and the bottom.
            LinearGradient(stops: full ? [
                .init(color: .clear, location: 0.02),
                .init(color: .black, location: 0.16),
                .init(color: .black, location: credited ? 0.78 : 0.86),
                .init(color: .clear, location: credited ? 0.9 : 0.99),
            ] : [
                .init(color: .clear, location: 0.05),
                .init(color: .black, location: 0.2),
                .init(color: .black, location: credited ? 0.72 : 0.8),
                .init(color: .clear, location: credited ? 0.86 : 0.95),
            ], startPoint: .top, endPoint: .bottom)
        }
        .clipShape(full ? AnyShape(.rect) : AnyShape(.circle))
    }

    /// The line just before and the two after the current one are easy to read, so the next words can be seen coming;
    /// the rest are dimmer.
    private func neighbourOpacity(_ i: Int, _ current: Int?) -> Double {
        guard let current else { return 0.6 }
        return switch i - current {
        case -1, 1, 2: 0.66
        case -2, 3: 0.48
        default: 0.34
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
