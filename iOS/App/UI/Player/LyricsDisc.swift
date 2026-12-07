import SwiftUI

/// The lyrics in the record's place inside the ring: the current line in honey and larger, the lines before and after
/// it dimmed, scrolling smoothly as the song plays. A tap on a line moves the song there, and a swipe left or right
/// brings the record back. The source's credit sits at the bottom, and "Lyrics unavailable" offers Retry.
struct LyricsDisc: View {
    @Environment(AppModel.self) private var model
    @Environment(\.turnPage) private var turnPage
    let ui: PlayerUI
    let size: CGFloat
    @State private var retrying = false

    var body: some View {
        ZStack {
            switch model.lyrics {
            case let .ready(lines, credit, _):
                LyricsLines(lines: lines, size: size, credited: credit != nil)
                if let credit {
                    VStack {
                        Spacer()
                        CreditPill(credit: credit)
                            .padding(.bottom, size * 0.07)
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
        .frame(width: size, height: size)
        .contentShape(.circle)
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    let dx = value.translation.width, dy = value.translation.height
                    // Without lines to scroll, a swipe up or down turns the page, as it does on the record.
                    if abs(dy) > abs(dx) * 1.3, !hasLines, abs(dy) > 50 || abs(value.predictedEndTranslation.height) > 120 {
                        turnPage(dy < 0 ? .up : .down)
                        return
                    }
                    guard abs(dx) > abs(dy) * 1.3, abs(dx) > 50 || abs(value.predictedEndTranslation.width) > 120 else { return }
                    Haptics.tick()
                    model.discFace = .record
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics")
        .accessibilityAction(named: "Lyrics") { model.discFace = .record }
    }

    private var hasLines: Bool {
        if case .ready = model.lyrics { return true }
        return false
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

/// The lines, scrolled so that the current one sits in the middle of the disc.
private struct LyricsLines: View {
    @Environment(AppModel.self) private var model
    let lines: [LyricLine]
    let size: CGFloat
    /// The credit pill sits at the bottom of the disc, so the lines fade out above it instead of running under it.
    var credited = false

    var body: some View {
        let current = model.currentLyric.index
        ScrollViewReader { reader in
            ScrollView(.vertical) {
                VStack(spacing: 10) {
                    ForEach(lines.indices, id: \.self) { i in
                        let isCurrent = i == current
                        Text(lines[i].text)
                            .font(Theme.font(isCurrent ? 19 : 15, isCurrent ? .heavy : .semibold))
                            .foregroundStyle(isCurrent ? Theme.honeyText : Theme.ink.opacity(0.38))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, size * 0.1)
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
                .padding(.vertical, size * 0.42)
                .animation(.snappy(duration: 0.3), value: current)
            }
            .scrollIndicators(.hidden)
            .onChange(of: current, initial: true) {
                withAnimation(.smooth(duration: 0.5)) { reader.scrollTo(current ?? 0, anchor: .center) }
            }
        }
        .mask {
            // The lines fade out towards the top and the bottom of the disc.
            LinearGradient(stops: [
                .init(color: .clear, location: 0.12),
                .init(color: .black, location: 0.36),
                .init(color: .black, location: credited ? 0.62 : 0.7),
                .init(color: .clear, location: credited ? 0.82 : 0.96),
            ], startPoint: .top, endPoint: .bottom)
        }
        .clipShape(.circle)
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
