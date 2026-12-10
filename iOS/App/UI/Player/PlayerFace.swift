import SwiftUI

/// The player face: the top row, the disc with the record or the lyrics inside the circle of fifths, the song title,
/// and the dock floating over the bottom, as the web remote's song view lays them out.
struct PlayerFace: View {
    @Environment(AppModel.self) private var model
    @State private var ui = PlayerUI()
    /// Room that the closed dock takes at the bottom, which the record stays above.
    @State private var dockRoom: CGFloat = 230
    @Environment(\.padMode) private var padMode
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical

    var body: some View {
        GeometryReader { space in
            let safeBottom = space.safeAreaInsets.bottom
            // A wide window shows the lyrics or the tracks beside the record, and keeps the dock open when it fits.
            let pad = PadPlayer(size: space.size, mode: padMode ?? PadMode(width: space.size.width, horizontal: horizontal, vertical: vertical))
            let pinned = pad?.pinsDock == true
            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    TopRow(ui: ui)
                        .zIndex(1)
                    Group {
                        if let notes = ui.notes {
                            NotesRoll(sheet: notes)
                                .padding(.top, 8)
                                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        } else {
                            // The disc and the full screen lyrics share the room, and a zoom on the line in the middle
                            // of the lyrics takes one to the other.
                            LyricsZoom(ui: ui, progress: ui.zoomHold ?? (ui.lyricsFull && model.discFace == .lyrics ? 1 : 0),
                                       pinch: ui.pinch,
                                       disc: stage(pad, width: space.size.width),
                                       full: FullLyrics(ui: ui))
                                .transition(.opacity)
                        }
                    }
                    .padding(.bottom, dockRoom + 12)
                }
                .padding(.horizontal, pad == nil ? 16 : PadPlayer.margin)

                Color.black
                    .opacity(pinned ? 0 : 0.22 * ui.dock)
                    .ignoresSafeArea()
                    .allowsHitTesting(!pinned && ui.dock > 0.5)
                    .onTapGesture { model.dockOpen = false }
                    .accessibilityHidden(true)

                // Read before the frame that stretches it to the bottom, so the top is the top of the dock itself.
                Dock(ui: ui, safeBottom: safeBottom, available: space.size.height)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.frame(in: .named("face")).minY
                    } action: { top in
                        // The open dock that a wide window keeps open is part of the layout, and the stage sits above it.
                        if ui.dock < 0.01 || pinned { dockRoom = max(0, space.size.height - top) }
                    }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(edges: .bottom)
            }
            .coordinateSpace(name: "face")
            .environment(\.padPlayer, pad)
            .padSync(pad, ui: ui)
            // A title or a record that a finger slides is gone once its middle reaches the edge of the face, or the edge
            // of its column in a wide window.
            .onChange(of: pad == nil ? space.size.width / 2 : PadPlayer.reach(width: space.size.width), initial: true) { _, reach in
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
        }
        .task { await PlayerTestHooks.apply(model: model, ui: ui) }
    }

    /// The disc with the title under it, or in a wide window the disc with the lyrics or the tracks beside it.
    @ViewBuilder private func stage(_ pad: PadPlayer?, width: CGFloat) -> some View {
        if pad != nil {
            PadStage(ui: ui)
        } else {
            Stage(ui: ui, fullWidth: width)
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

    var body: some View {
        GeometryReader { space in
            let below = model.settings.songTitle == .below
            // The web remote's `min(86cqw, 100cqh - 130px, 340px)`, where the box is the screen less 12 points.
            // The lyrics face has a row of buttons under the key, which takes its height from the disc.
            let buttons = model.discFace == .lyrics ? KeyStepRow.buttonsHeight : 0
            let disc = max(160, min(0.86 * (fullWidth - 12), space.size.height - (below ? 130 : 50) - buttons, 340))
            RaisedCenter {
                VStack(spacing: 10) {
                    Disc(ui: ui, size: disc)
                    // The title and the buttons under the lyrics streak too while the lyrics zoom to the full screen.
                    if below {
                        SongTitle(ui: ui, place: .below)
                            .lyricsZoomBlur()
                            .padding(.top, 8)
                    }
                    if model.discFace == .lyrics {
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
