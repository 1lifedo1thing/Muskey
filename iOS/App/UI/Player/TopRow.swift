import SwiftUI
import UIKit

/// The top row, always reserved: Songs on the left, which turns the page over (or closes the notes), the title when
/// the Song title setting puts it here or the activity pill, and Share on the right.
struct TopRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.turnPage) private var turnPage
    @Environment(\.padMode) private var padMode
    let ui: PlayerUI

    private var full: Bool { ui.lyricsFull && model.discFace == .lyrics }

    var body: some View {
        HStack(spacing: 10) {
            if ui.notes != nil {
                GlassRoundButton(systemImage: "xmark", label: "Close notes") {
                    withAnimation(.snappy(duration: 0.3)) { ui.notes = nil }
                }
                .accessibilityIdentifier("closeNotes")
            } else if full {
                GlassRoundButton(systemImage: "xmark", label: "Close full screen") { ui.setLyricsFull(false) }
                    .accessibilityIdentifier("closeLyrics")
            } else if padMode?.columns == true {
                // The songs are in view beside Now Playing. The room stays, so the title in the row stays centred.
                Color.clear.frame(width: 44, height: 44)
            } else {
                // The page turns down: its top edge comes over the bottom.
                GlassRoundButton(systemImage: "music.note.list", label: "Songs") { turnPage(.down) }
                    .accessibilityIdentifier("songsButton")
            }
            // What the app is doing before the song plays takes the middle of the row, over the title when the
            // title sits there, so it never covers the ring.
            ZStack {
                let busy = model.player.activity != nil
                // The full screen lyrics hide the record and what is under it, so the title moves up here.
                let shown = model.settings.songTitle == .top || full
                SongTitle(ui: ui, place: .top)
                    .opacity(shown && !busy ? 1 : 0)
                    .accessibilityHidden(!shown || busy)
                ActivityPill()
            }
            .frame(maxWidth: .infinity)
            ShareButton(ui: ui)
                .opacity(model.player.song == nil ? 0 : 1)
                .allowsHitTesting(model.player.song != nil)
        }
        .frame(minHeight: 48)
        .padding(.top, 6)
    }
}

/// A round glass button of the top row, as the web remote's `.glass-round`, in Liquid Glass.
struct GlassRoundButton<Badge: View>: View {
    let systemImage: String
    let label: String
    var tint: Color? = nil
    var glyph: Color = Theme.ink
    let action: () -> Void
    @ViewBuilder var badge: Badge

    init(systemImage: String, label: String, tint: Color? = nil, glyph: Color = Theme.ink, action: @escaping () -> Void,
         @ViewBuilder badge: () -> Badge = { EmptyView() }) {
        self.systemImage = systemImage
        self.label = label
        self.tint = tint
        self.glyph = glyph
        self.action = action
        self.badge = badge()
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(glyph)
                .frame(width: 44, height: 44)
                .overlay { badge }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(tint.map { .regular.tint($0).interactive() } ?? .regular.interactive(), in: .circle)
        .accessibilityLabel(label)
    }
}

/// Share renders the song with its key, tempo and instruments to an M4A named after the song and its key, fills a
/// ring around the button while it works, then opens the share sheet. A failure turns the button red, and a tap on
/// it tries again.
struct ShareButton: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI

    var body: some View {
        ZStack(alignment: .topTrailing) {
            GlassRoundButton(systemImage: "square.and.arrow.up", label: "Share",
                             tint: ui.share == .failed ? Theme.redTint : nil,
                             glyph: ui.share == .failed ? Theme.redText : Theme.ink) {
                share()
            } badge: {
                if case let .rendering(progress) = ui.share {
                    Circle()
                        .trim(from: 0, to: max(0.02, progress))
                        .stroke(Color(Theme.honey), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(1.5)
                        .animation(.linear(duration: 0.1), value: progress)
                }
            }
            .accessibilityIdentifier("shareButton")
            .accessibilityValue(shareValue)

            if ui.share == .failed {
                Button {
                    ui.share = .idle
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(Theme.redText)
                        .frame(width: 20, height: 20)
                        .background(Theme.card, in: .circle)
                        .shadow(color: Theme.shadow, radius: 2, y: 1)
                }
                .buttonStyle(.plain)
                .offset(x: 6, y: -6)
                .accessibilityLabel("Dismiss")
            }
        }
    }

    private var shareValue: String {
        if case let .rendering(progress) = ui.share { return "\(Int(progress * 100))%" }
        return ""
    }

    private func share() {
        let player = model.player
        guard let song = player.song else { return }
        if case .rendering = ui.share { return }
        ui.share = .rendering(0)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(Self.fileName(song, player: player, relative: ui.relative))
        Task {
            try? FileManager.default.removeItem(at: url)
            do {
                try await player.engine.render(to: url) { progress in
                    Task { @MainActor in
                        if case .rendering = ui.share { ui.share = .rendering(progress) }
                    }
                }
                guard !ui.frozenShare else { return }
                ui.share = .idle
                Haptics.tap()
                ShareSheet.present([url])
            } catch {
                ui.share = .failed
            }
        }
    }

    /// "Paper Lanterns in F♯.m4a": the song and the key that it plays in.
    static func fileName(_ song: Song, player: Player, relative: Bool) -> String {
        let title = song.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if let key = player.originalKey {
            let heard = KeySpelling.heard(key, shift: player.semitones, relative: relative)
            return "\(title) in \(KeySpelling.tonic(heard))\(heard.minor ? "m" : "").m4a"
        }
        return player.semitones == 0 ? "\(title).m4a" : "\(title) \(FifthsRing.label(ofShift: player.semitones)).m4a"
    }
}

/// The system share sheet, from the view controller at the top of the key window.
@MainActor
enum ShareSheet {
    static func present(_ items: [Any]) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = top.view
        top.present(controller, animated: true)
    }
}

/// What the app does before the song plays, like "Copying 40%", under the top row. A failure turns it red with Retry,
/// and ✕ puts it away.
struct ActivityPill: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let player = model.player
        ZStack {
            if let activity = player.activity {
                HStack(spacing: 8) {
                    if activity.failed {
                        Text(activity.title)
                            .lineLimit(1)
                        Button("Retry") {
                            Task { await player.retry() }
                        }
                        .buttonStyle(.plain)
                        .font(Theme.font(13, .bold))
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Theme.card, in: .capsule)
                        .accessibilityIdentifier("activityRetry")
                        Button {
                            player.setActivity(nil)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .heavy))
                                .frame(width: 24, height: 24)
                                .contentShape(.circle)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss")
                    } else {
                        Text(activity.title + (activity.progress.map { " \(Int(($0 * 100).rounded()))%" } ?? ""))
                            .monospacedDigit()
                    }
                }
                .font(Theme.font(13, .semibold))
                .foregroundStyle(activity.failed ? Theme.redText : Theme.ink)
                .padding(.leading, 12)
                .padding(.trailing, activity.failed ? 4 : 12)
                .frame(height: 32)
                .background {
                    if activity.failed {
                        Capsule().fill(Theme.redTint)
                    } else {
                        Capsule().fill(Theme.card)
                            .overlay(alignment: .leading) {
                                GeometryReader { box in
                                    Theme.honeyTint.frame(width: box.size.width * (activity.progress ?? 0))
                                }
                                .clipShape(.capsule)
                            }
                            .overlay(Capsule().strokeBorder(Theme.cardLine, lineWidth: 0.5))
                            .shadow(color: Theme.shadow, radius: 8, y: 3)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("activity")
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: player.activity)
    }
}
