import SwiftUI

/// The lyrics over the whole room of the disc, after a pinch out on the lyrics face: lines floating over the
/// background like the lyrics on the disc, with as many of them as fit and nothing else under them. They open on the
/// line that the disc showed, as a zoom into it (LyricsZoom). A tap on a line plays the song from a second before that
/// line, and a tap anywhere else plays or pauses. A pinch in, or the ✕ that takes the place of Songs in the top row,
/// zooms back out to the disc.
struct FullLyrics: View {
    @Environment(AppModel.self) private var model
    @Environment(\.lyricsPinch) private var pinch
    let ui: PlayerUI

    var body: some View {
        GeometryReader { space in
            let size = space.size
            let zoom = LyricsLayout.zoomPoint(in: CGRect(origin: .zero, size: size), full: true)
            LyricsContent(ui: ui, width: size.width, height: size.height, full: true)
                .contentShape(Rectangle())
                .onTapGesture { playPause(model.player) }
                // A pinch in shrinks the lyrics while the fingers move, around the line that the zoom back to the disc
                // keeps in place. The pinch itself is caught outside, where the lyrics keep their size.
                .scaleEffect(pinch, anchor: UnitPoint(x: zoom.x / max(1, size.width), y: zoom.y / max(1, size.height)))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyricsFull")
        .accessibilityAction(named: "Close full screen") { ui.setLyricsFull(false) }
        .contentShape(Rectangle())
        .simultaneousGesture(
            MagnifyGesture(minimumScaleDelta: 0.04)
                .onChanged { ui.pinchChanged($0.magnification) }
                .onEnded { ui.pinchEnded($0.magnification, velocity: $0.velocity) }
        )
    }
}

/// The controls under the lyrics on the disc, for singing along, on one line: Back 30 seconds, Key down, the key, Key
/// up and Forward 30 seconds, as large round buttons that are easy to hit without looking. The key in the middle turns
/// honey with its shift once it changed, and a tap on it then sets the song back to its key. Vocals is in the dock.
struct KeyStepRow: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    /// The height that the row adds under the title, beside the key pill of the other faces.
    static let buttonsHeight: CGFloat = SingButton.size - 28

    var body: some View {
        let player = model.player
        let none = player.song == nil
        HStack(spacing: 0) {
            Group {
                SingButton(systemImage: "gobackward.30", label: "Back 30 seconds", identifier: "back30") { player.skip(-30) }
                    .disabled(none)
                SingButton(systemImage: "minus", label: "Key down", identifier: "keyDown") { step(-1) }
                    .disabled(none || player.semitones <= -12)
                KeyCircle(ui: ui)
                    .disabled(none)
                SingButton(systemImage: "plus", label: "Key up", identifier: "keyUp") { step(1) }
                    .disabled(none || player.semitones >= 12)
                SingButton(systemImage: "goforward.30", label: "Forward 30 seconds", identifier: "forward30") { player.skip(30) }
                    .disabled(none)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 2)
    }

    private func step(_ semitones: Int) {
        let player = model.player
        player.setSemitones(player.semitones + semitones)
    }
}

/// The key that plays, in a circle as large as the buttons beside it. Once the key changed, the circle turns honey,
/// shows the shift under the key, and a tap on it sets the song back to its key.
private struct KeyCircle: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI

    var body: some View {
        let player = model.player
        let changed = player.semitones != 0 || ui.relative
        let heard = player.originalKey.map { KeySpelling.heard($0, shift: player.semitones, relative: ui.relative) }
        Button {
            guard changed else { return }
            ui.relative = false
            ui.ringRelatives = false
            player.resetKey()
            Haptics.tick()
        } label: {
            VStack(spacing: 0) {
                if let heard {
                    KeyNameText(key: heard, size: KeySpelling.tonic(heard).count + (heard.minor ? 1 : 0) > 3 ? 15 : 18, weight: .bold)
                        .contentTransition(.interpolate)
                } else {
                    // A song without a key shows its shift in semitones, as the ring's slices do.
                    Text(FifthsRing.label(ofShift: player.semitones))
                        .font(Theme.font(18, .bold))
                        .contentTransition(.numericText(value: Double(player.semitones)))
                }
                if changed, heard != nil, player.semitones != 0 {
                    Text(FifthsRing.label(ofShift: player.semitones))
                        .font(Theme.font(11, .heavy))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(player.semitones)))
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(changed ? Theme.honeyText : Theme.ink)
            .frame(width: SingButton.size, height: SingButton.size)
            .background(changed ? Theme.honeyTint : Theme.fill, in: .circle)
            .contentShape(.circle)
            .animation(.snappy(duration: 0.25), value: player.semitones)
            .animation(.snappy(duration: 0.25), value: changed)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(heard.map { "Key \(KeySpelling.spoken($0))" + (player.semitones != 0 ? ", \(FifthsRing.label(ofShift: player.semitones))" : "") }
            ?? "\(FifthsRing.label(ofShift: player.semitones)) semitones")
        .accessibilityHint(changed ? "Resets the key" : "")
        .accessibilityIdentifier("keyPill")
    }
}

/// A button of the row under the lyrics: large and round, easy to hit without looking while singing.
private struct SingButton: View {
    static let size: CGFloat = 58
    let systemImage: String
    let label: String
    let identifier: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button {
            action()
            Haptics.tick()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Theme.ink.opacity(enabled ? 1 : 0.3))
                .frame(width: Self.size, height: Self.size)
                .background(Theme.fill, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
