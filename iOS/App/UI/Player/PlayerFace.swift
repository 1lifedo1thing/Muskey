import SwiftUI

/// The player face: the top row, the disc with the record or the lyrics inside the circle of fifths, the song title,
/// and the dock floating over the bottom, as the web remote's song view lays them out. An iPad's window lays it out
/// beside a rail upright, or with the lyrics beside the record sideways (PadLayout).
struct PlayerFace: View {
    @Environment(AppModel.self) private var model
    @State private var ui = PlayerUI()
    /// Room that the closed dock takes at the bottom, which the record stays above.
    @State private var dockRoom: CGFloat = 230
    /// Sideways, the room that the card of Tempo and Instruments takes under the lyrics, which their band stays above.
    @State private var toolsRoom: CGFloat = 280
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical

    var body: some View {
        GeometryReader { space in
            let below = model.settings.songTitle == .below
            let rail = PadRailState.shared.placement(in: space.size.width)
            let pad = PadPlayer(size: space.size, mode: PadMode(size: space.size, horizontal: horizontal, vertical: vertical),
                                rail: rail, below: below)
            let side = pad.flatMap { $0.upright ? nil : sideLayout(space.size, below: below) }
            let width = pad?.width ?? space.size.width
            ZStack(alignment: rail.trailing ? .topLeading : .topTrailing) {
                face(pad: pad, side: side, size: CGSize(width: width, height: space.size.height), safeBottom: space.safeAreaInsets.bottom)
                    .frame(width: width)
                if let placement = pad?.rail {
                    // Above the record, which a finger can slide or a skip can throw past the rail.
                    PadRail(ui: ui, placement: placement, faceWidth: space.size.width)
                        .padding(placement.trailing ? .trailing : .leading, PadRailState.inset)
                        .frame(maxWidth: .infinity, alignment: placement.trailing ? .trailing : .leading)
                        .transition(.move(edge: placement.trailing ? .trailing : .leading).combined(with: .opacity))
                        .zIndex(2)
                }
            }
            .frame(width: space.size.width, height: space.size.height)
            .environment(\.padPlayer, pad)
            .environment(\.lyricsFont, lyricsFont(pad: pad, side: side))
            .padSync(pad, ui: ui)
            // A title or a record that a finger slides is gone once its middle reaches the edge of Now Playing, or the
            // edge of the record's column sideways.
            .onChange(of: side.map { $0.column / 2 } ?? width / 2, initial: true) { _, reach in
                ui.reach = reach
            }
        }
        .background(Theme.background.ignoresSafeArea())
        // The title and the dock's controls stay more than 16 points from each side, so a swipe that starts there never
        // also skips a song or drags a control.
        .edgePageTurns(enabled: true, band: 16)
        .task(id: model.player.song?.id) { await songChanged() }
        .onChange(of: model.player.isPlaying, initial: true) { syncSpin() }
        .onChange(of: model.player.speed) { syncSpin() }
        .onChange(of: model.discFace) {
            // The record coming back ends the full screen lyrics, so the lyrics face opens on the disc next time.
            if model.discFace == .record, ui.lyricsFull { ui.lyricsFull = false }
        }
        .onChange(of: model.dockOpen, initial: true) {
            withAnimation(.timingCurve(0.3, 0.7, 0.2, 1, duration: 0.34)) { ui.dock = model.dockOpen ? 1 : 0 }
            if model.dockOpen { sawTranscribe() }
        }
        .onChange(of: model.player.song?.id) { old, _ in
            // An iPad pins the dock open, so a new song in the open dock counts as another sighting. The first song
            // after launch doesn't, since the dock that opened with it already counted.
            if old != nil, model.dockOpen, ui.notes == nil { sawTranscribe() }
        }
        .task { await PlayerTestHooks.apply(model: model, ui: ui) }
    }

    /// The wide Transcribe button shows the first three times it is seen, and a pill beside Instruments does after that.
    private func sawTranscribe() {
        let seen = model.settings.transcribeSeen
        ui.transcribePill = seen >= 3
        if seen < 3 { model.settings.transcribeSeen = seen + 1 }
    }

    /// The sideways stage, in the room over the dock's cards.
    private func sideLayout(_ size: CGSize, below: Bool) -> PadSideLayout {
        PadSideLayout(width: size.width - 2 * PadPlayer.margin, height: size.height - PadPlayer.topRow - dockRoom - 12,
                      under: PadPlayer.under(below: below), bandBottom: size.height - PadPlayer.topRow - toolsRoom - 8)
    }

    /// Lyrics as large as the room of a wide window suits, the same size beside the record or on it as over the full
    /// screen.
    private func lyricsFont(pad: PadPlayer?, side: PadSideLayout?) -> CGFloat? {
        guard let pad else { return nil }
        return side?.font ?? min(28, max(21, ((pad.width - 2 * PadPlayer.uprightMargin) * 0.042).rounded()))
    }

    /// Now Playing in `size`: the top row, the stage or the notes, and the dock, or the dock's two cards sideways.
    private func face(pad: PadPlayer?, side: PadSideLayout?, size: CGSize, safeBottom: CGFloat) -> some View {
        let pinned = pad?.pinsDock == true
        return ZStack(alignment: .top) {
            VStack(spacing: 0) {
                TopRow(ui: ui, notesOpen: ui.notes != nil)
                    .zIndex(1)
                Group {
                    // Sideways, the notes take the place of the lyrics beside the record (`PadSideStage`).
                    if let notes = ui.notes, side == nil {
                        NotesRoll(sheet: notes)
                            .padding(.top, 8)
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    } else {
                        // The disc and the full screen lyrics share the room, and a zoom on the line in the middle
                        // of the lyrics takes one to the other.
                        LyricsZoom(ui: ui, progress: ui.zoomHold ?? (ui.lyricsFull && model.discFace == .lyrics ? 1 : 0),
                                   pinch: ui.pinch,
                                   disc: stage(pad, side: side, width: size.width),
                                   full: FullLyrics(ui: ui))
                            .transition(.opacity)
                    }
                }
                .padding(.bottom, dockRoom + 12)
            }
            .padding(.horizontal, pad?.margin ?? 16)

            if side == nil {
                Color.black
                    .opacity(pinned ? 0 : 0.22 * ui.dock)
                    .ignoresSafeArea()
                    .allowsHitTesting(!pinned && ui.dock > 0.5)
                    .onTapGesture { model.dockOpen = false }
                    .accessibilityHidden(true)
            }

            // Read before the frame that stretches it to the bottom, so the top is the top of the dock itself.
            if let side {
                PadSideCard(ui: ui, layout: side, safeBottom: safeBottom, transport: true)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("face")).minY } action: { dockRoom = max(0, size.height - $0) }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(edges: .bottom)
                PadSideCard(ui: ui, layout: side, safeBottom: safeBottom, transport: false)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("face")).minY } action: { toolsRoom = max(0, size.height - $0) }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                Dock(ui: ui, safeBottom: safeBottom, available: size.height)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.frame(in: .named("face")).minY
                    } action: { top in
                        // The open dock that a wide window keeps open is part of the layout, and the stage sits above it.
                        if ui.dock < 0.01 || pinned { dockRoom = max(0, size.height - top) }
                    }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .coordinateSpace(name: "face")
    }

    /// The disc with the title under it, or sideways the disc with the lyrics beside it.
    @ViewBuilder private func stage(_ pad: PadPlayer?, side: PadSideLayout?, width: CGFloat) -> some View {
        if let side {
            PadSideStage(ui: ui, layout: side)
        } else {
            Stage(ui: ui, fullWidth: width, pad: pad)
        }
    }

    private func syncSpin() {
        ui.spin.set(playing: model.player.isPlaying, rate: model.player.speed)
    }

    /// A new song: the ring goes back to the song's mode, and the cover and its glow load.
    private func songChanged() async {
        ui.songChanged()
        guard let song = model.player.song else {
            ui.cover = nil
            ui.glow = nil
            return
        }
        let image = await model.artwork.image(for: song) ?? PlayerTestHooks.mockCover(for: song)
        guard model.player.song?.id == song.id else { return }
        let colors = image?.glowColors()
        // After a skip, the record comes in with its new cover at once, rather than fading from the old one.
        withAnimation(ui.flight == nil ? .easeInOut(duration: 0.6) : nil) { ui.cover = image }
        withAnimation(.easeInOut(duration: 0.6)) { ui.glow = colors }
    }
}

/// The disc with the title and the key under it, as one group a little above the middle of the room over the dock.
private struct Stage: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let fullWidth: CGFloat
    /// Upright beside the rail on an iPad, where the disc is as wide as Now Playing.
    let pad: PadPlayer?

    var body: some View {
        GeometryReader { space in
            let below = model.settings.songTitle == .below
            // Beside the rail, the lyrics show in the rail, and the disc keeps the record.
            let lyrics = model.discFace == .lyrics && pad?.lyricsBeside != true
            // The lyrics face has a row of buttons under the key, which takes its height from the disc.
            let buttons = lyrics ? KeyStepRow.buttonsHeight : 0
            let room = space.size.height - PadPlayer.under(below: below) - buttons
            // The web remote's `min(86cqw, 100cqh - 130px, 340px)`, where the box is the screen less 12 points.
            let disc = pad != nil ? max(200, min(space.size.width, room)).rounded()
                : max(160, min(0.86 * (fullWidth - 12), room, 340))
            RaisedCenter {
                VStack(spacing: 10) {
                    Disc(ui: ui, size: disc)
                    // The title and the buttons under the lyrics streak too while the lyrics zoom to the full screen.
                    if below {
                        SongTitle(ui: ui, place: .below)
                            .lyricsZoomBlur()
                            .padding(.top, 8)
                    }
                    if lyrics {
                        KeyStepRow(ui: ui)
                            .frame(width: min(fullWidth - 32, max(disc, 336)))
                            .lyricsZoomBlur()
                            .transition(.opacity)
                    } else {
                        KeyChangeRow(ui: ui)
                            .transition(.opacity)
                    }
                }
                .animation(.spring(duration: 0.26, bounce: 0), value: model.discFace)
            }
        }
    }
}

/// Places its one child a little above the middle: the room above it and below it are as 1 to 1.6.
private struct RaisedCenter: Layout {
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

/// The key that plays once it changed, after the song's key and with the reset button before it. Under the title the row
/// stays empty while the song plays in its key; between Key down and Key up it always shows the key.
struct KeyChangeRow: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    /// Larger, between the Key down and Key up buttons under the lyrics.
    var large = false

    var body: some View {
        let player = model.player
        let changed = player.semitones != 0 || ui.relative
        HStack(spacing: 8) {
            if changed {
                ResetButton(label: "Reset key", size: large ? 40 : 28) {
                    ui.relative = false
                    ui.ringRelatives = false
                    player.resetKey()
                    Haptics.tick()
                }
                .accessibilityIdentifier("resetKey")
                .transition(.scale.combined(with: .opacity))
            }
            if let key = player.originalKey, changed || large {
                keyPill(key, changed: changed, player: player)
            }
            // Under the record only: between Key down and Key up under the lyrics there is no room for it.
            if !large, player.canKeepKey {
                LockToggle(title: "Lock key", isOn: player.keepKey, waiting: player.keyPending) {
                    player.toggleKeepKey()
                    Haptics.tick()
                }
                .accessibilityIdentifier("keepKey")
                .transition(.opacity)
            }
        }
        .frame(minHeight: 28)
        .animation(.snappy(duration: 0.2), value: changed)
        .animation(.snappy(duration: 0.2), value: player.canKeepKey)
    }

    private func keyPill(_ key: MusicKey, changed: Bool, player: Player) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            KeyNameText(key: key, size: large ? 18 : 13, weight: .bold)
            if changed {
                Text("→")
                KeyNameText(key: KeySpelling.heard(key, shift: player.semitones, relative: ui.relative), size: large ? 18 : 13, weight: .bold)
                if player.semitones != 0 {
                    ShiftChip(semitones: player.semitones, large: large)
                }
            }
        }
        .font(Theme.font(large ? 18 : 13, .bold))
        .foregroundStyle(changed ? Theme.honeyText : Theme.ink)
        // Between Key down and Key up the row is narrow; the pill keeps its width and never truncates.
        .fixedSize()
        .padding(.horizontal, large ? 18 : 9)
        .frame(height: large ? 44 : 24)
        .background(changed ? Theme.honeyTint : Theme.fill, in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("keyPill")
    }
}

/// Lock Key, Lock Tempo and Lock Instruments: a capsule with a lock, red while the next songs get the change. `waiting`
/// shows a spinner while a new song waits for its key to be found. The `small` one sits at the end of a heading in the
/// dock, beside the smaller pills there.
struct LockToggle: View {
    let title: String
    let isOn: Bool
    var waiting = false
    var small = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                // The open lock is the wider glyph, and holds the place of the closed lock and the spinner, so the
                // toggle keeps its width and the key row stays still when it turns on.
                Image(systemName: "lock.open")
                    .font(.system(size: small ? 8.5 : 10, weight: .bold))
                    .hidden()
                    .overlay {
                        if waiting {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(Theme.redText)
                        } else {
                            Image(systemName: isOn ? "lock.fill" : "lock.open")
                                .font(.system(size: small ? 8.5 : 10, weight: .bold))
                        }
                    }
                Text(title)
                    .font(Theme.font(small ? 11 : 13, .bold))
            }
            .foregroundStyle(isOn ? Theme.redText : Theme.muted)
            .fixedSize()
            .padding(.horizontal, small ? 7 : 9)
            .frame(height: small ? 20 : 24)
            .background(isOn ? Theme.redTint : Theme.fill, in: .capsule)
            // A taller place to tap than the capsule shows, as the other pills have.
            .padding(.vertical, small ? 12 : 10)
            .contentShape(Rectangle())
            .padding(.vertical, small ? -12 : -10)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// The shift in semitones beside a key, in honey.
private struct ShiftChip: View {
    let semitones: Int
    var large = false

    var body: some View {
        Text(FifthsRing.label(ofShift: semitones))
            .font(Theme.font(large ? 15 : 11, .bold))
            .foregroundStyle(Color(Theme.honeyInk))
            .padding(.horizontal, large ? 7 : 5)
            .frame(height: large ? 24 : 17)
            .background(Color(Theme.honey), in: .rect(cornerRadius: large ? 11 : 8))
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - (large ? 5 : 4) }
    }
}

/// The small round button that resets a value, shown beside it once it changed.
struct ResetButton: View {
    let label: String
    var size: CGFloat = 28
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: size * 0.43, weight: .bold))
                .foregroundStyle(Theme.ink)
                .frame(width: size, height: size)
                .background(Theme.fill, in: .circle)
                .padding(8)
                .contentShape(Rectangle())
                .padding(-8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
