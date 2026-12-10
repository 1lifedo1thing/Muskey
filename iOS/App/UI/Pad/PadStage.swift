import SwiftUI

/// Now Playing in a wide window: the lyrics or the tracks of the album beside the record rather than over it, and the
/// dock open under them while the window is tall enough for it. The record keeps the ring of keys around it, so the
/// key, the lyrics and the next songs are all in view without a slide.
struct PadPlayer: Equatable {
    /// The room of Now Playing inside the safe area.
    var size: CGSize
    /// The tempo, the instruments and Transcribe stay open under the stage, without the dock's handle.
    var pinsDock: Bool

    /// Room on each side of the stage.
    static let margin: CGFloat = 28
    /// Room between the record's column and the panel's.
    static let gap: CGFloat = 32
    /// From the record's middle to the edge of its column, in a face `width` points wide: how far a finger slides the
    /// record and the title before they're gone.
    static func reach(width: CGFloat) -> CGFloat { (width - 2 * margin - gap) / 4 }
    /// The top row, as tall as its glass buttons with the room above them.
    static let topRow: CGFloat = 54
    /// The height of the dock with its sheet open, as an iPad mini lays it out: the waveform, the clocks and the
    /// buttons under a row of Tempo and Instruments and Transcribe.
    static let openDock: CGFloat = 400
    /// The smallest record beside the panel, with the title and the key under it, that leaves the dock open.
    static let smallestStage: CGFloat = 300 + 130

    init?(size: CGSize, mode: PadMode?) {
        guard mode != nil, size.width >= PadMode.minimumWidth else { return nil }
        self.size = size
        pinsDock = size.height - Self.topRow - Self.openDock - 12 >= Self.smallestStage
    }
}

/// The record in the ring with the title and the key under it, and the panel of lyrics or tracks beside it, both a
/// little above the middle of the room over the dock. Without a song, the record shows alone.
struct PadStage: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI

    var body: some View {
        GeometryReader { space in
            let below = model.settings.songTitle == .below
            // The title and the key under the record, as the iPhone's stage leaves room for them.
            let under: CGFloat = below ? 130 : 50
            let column = max(0, (space.size.width - PadPlayer.gap) / 2)
            let disc = max(220, min(column - 16, space.size.height - under, 520)).rounded()
            // As tall as the record with its title, less the switch under the panel, and no wider than its column.
            let panel = min(column, disc + under - PadPanel.switchHeight).rounded()
            let song = model.player.song != nil
            PadRaised {
                HStack(alignment: .top, spacing: PadPlayer.gap) {
                    VStack(spacing: 10) {
                        Disc(ui: ui, size: disc)
                        if below {
                            SongTitle(ui: ui, place: .below)
                                .padding(.top, 8)
                        }
                        KeyChangeRow(ui: ui)
                    }
                    .frame(width: column)
                    if song {
                        PadPanel(ui: ui, size: panel)
                            .frame(width: column)
                    }
                }
            }
        }
        // Beside the record, the record face shows the lyrics too, so they never leave for the record's sake: a swipe
        // that sends them away on an iPhone, or a song that changes, leaves them in the panel.
        .onChange(of: "\(model.discFace) \(model.player.song?.id ?? "")", initial: true) {
            guard model.discFace == .record, model.player.song != nil else { return }
            model.discFace = .lyrics
            PadPlayer.showedLyrics = true
        }
    }
}

/// The lyrics, or the songs of the album, the artist or the list that plays, in a square as large as the record. The
/// panel turns over between the two the way the record turns over to the tracks on an iPhone: a slide up on the record,
/// or the pills under the panel. A pinch out on the lyrics zooms into the full screen lyrics.
private struct PadPanel: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let size: CGFloat

    /// The Lyrics and Tracks switch under the panel, with the room above it.
    static let switchHeight: CGFloat = 34 + 18

    var body: some View {
        let tracks = model.discFace == .tracks
        VStack(spacing: 18) {
            LyricsDisc(ui: ui, size: size)
                .modifier(DiscFlip(progress: tracks ? 1 : 0, back: TrackListDisc(ui: ui, size: size)))
                .simultaneousGesture(
                    MagnifyGesture(minimumScaleDelta: 0.04)
                        .onChanged { ui.pinchChanged($0.magnification) }
                        .onEnded { ui.pinchEnded($0.magnification, velocity: $0.velocity) },
                    isEnabled: !tracks
                )
            PadPanelSwitch(ui: ui)
        }
    }
}

/// Lyrics and Tracks under the panel, with the side that shows selected.
private struct PadPanelSwitch: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI

    var body: some View {
        let tracks = model.discFace == .tracks
        let hasTracks = TrackListDisc.hasSongs(in: model)
        HStack(spacing: 2) {
            pill("Lyrics", selected: !tracks, identifier: "panelLyrics") { ui.showTracks(false, of: model) }
            pill("Tracks", selected: tracks, identifier: "panelTracks") { ui.showTracks(true, of: model) }
                .disabled(!hasTracks)
        }
        .padding(3)
        .background(Theme.fill, in: .capsule)
    }

    private func pill(_ title: String, selected: Bool, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.font(13, .semibold))
                .foregroundStyle(selected ? Theme.ink : Theme.muted.opacity(0.75))
                .padding(.horizontal, 14)
                .frame(height: 28)
                .background(selected ? Theme.card : .clear, in: .capsule)
                .shadow(color: selected ? Theme.shadow : .clear, radius: 3, y: 1)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

/// Places its one child a little above the middle, as the iPhone's stage does: the room above it and below it are as
/// 1 to 1.6.
private struct PadRaised: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let size = child.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let free = max(0, bounds.height - size.height)
        child.place(at: CGPoint(x: bounds.midX, y: bounds.minY + free / 2.6), anchor: .top,
                    proposal: ProposedViewSize(width: bounds.width, height: size.height))
    }
}

extension Notification.Name {
    /// Lyrics in the Controls menu: the lyrics on the disc and back to the record, or beside the record, the full
    /// screen lyrics and back.
    static let muskeyLyrics = Notification.Name("com.lowtechguys.Muskey.lyrics")
    /// Tracks in the Controls menu: the songs that the song plays among, and the record or the lyrics again.
    static let muskeyTracks = Notification.Name("com.lowtechguys.Muskey.tracks")
}

extension PadPlayer {
    /// The dock is open because a wide window keeps it open, rather than by its handle.
    @MainActor static var openedDock = false
    /// The disc shows the lyrics because the panel beside the record showed them.
    @MainActor static var showedLyrics = false
}

extension View {
    /// Keeps the dock and the record in step with the window: the dock stays open while a wide window has room for it,
    /// and a window that gets narrow again closes it and shows the record, as an iPhone does. Each player face that a
    /// switch between turning pages and columns makes picks this up where the last one left it.
    func padSync(_ pad: PadPlayer?, ui: PlayerUI) -> some View {
        modifier(PadSync(pad: pad, ui: ui))
    }
}

private struct PadSync: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.padMode) private var padMode
    let pad: PadPlayer?
    let ui: PlayerUI

    func body(content: Content) -> some View {
        let pinned = pad?.pinsDock == true
        content
            .onChange(of: pinned, initial: true) {
                if pinned {
                    PadPlayer.openedDock = true
                    if !model.dockOpen { model.dockOpen = true }
                } else if PadPlayer.openedDock {
                    PadPlayer.openedDock = false
                    model.dockOpen = false
                }
            }
            // Without its handle the dock stays open, also when the notes show.
            .onChange(of: model.dockOpen) {
                if pinned, !model.dockOpen { model.dockOpen = true }
            }
            .onChange(of: pad != nil, initial: true) {
                guard pad == nil, PadPlayer.showedLyrics else { return }
                PadPlayer.showedLyrics = false
                if model.discFace == .lyrics, !ui.lyricsFull { model.discFace = .record }
            }
            .onReceive(NotificationCenter.default.publisher(for: .muskeyLyrics)) { _ in
                guard model.player.song != nil else { return }
                showPlayer()
                if pad != nil, model.discFace != .tracks {
                    ui.setLyricsFull(!ui.lyricsFull)
                } else {
                    ui.showDiscFace(model.discFace == .lyrics ? .record : .lyrics, of: model)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .muskeyTracks)) { _ in
                guard model.player.song != nil else { return }
                showPlayer()
                if ui.lyricsFull { ui.setLyricsFull(false) }
                ui.showTracks(model.discFace != .tracks, of: model)
            }
    }

    /// Turns the page to the player, which the songs' column has beside it already.
    private func showPlayer() {
        if padMode?.columns != true, model.face != .player { model.face = .player }
    }
}

/// Tempo and Instruments side by side in the dock of a wide window, in two halves of the row. The instruments' seven
/// circles need 350 points, which they take from Tempo in a narrow row, as on an iPad mini held upright.
struct PadDockRow: Layout {
    static let gap: CGFloat = 28
    static let instruments: CGFloat = 350

    private func widths(_ width: CGFloat) -> (CGFloat, CGFloat) {
        let instruments = max(Self.instruments, ((width - Self.gap) / 2).rounded())
        return (max(0, width - Self.gap - instruments), instruments)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 720
        let (tempo, instruments) = widths(width)
        let heights = zip(subviews, [tempo, instruments]).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }
        return CGSize(width: width, height: heights.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (tempo, instruments) = widths(bounds.width)
        var x = bounds.minX
        for (subview, width) in zip(subviews, [tempo, instruments]) {
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading, proposal: ProposedViewSize(width: width, height: nil))
            x += width + Self.gap
        }
    }
}
