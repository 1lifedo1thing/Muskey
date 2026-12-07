import SwiftUI

/// The lyrics over the whole room of the disc, after a pinch out on the lyrics face: larger lines floating over the
/// background like the lyrics on the disc, with the key and a button on each side of it underneath. A tap plays or
/// pauses. A pinch in, or the ✕ that takes the place of Songs in the top row, brings the disc back.
struct FullLyrics: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI

    var body: some View {
        VStack(spacing: 12) {
            GeometryReader { space in
                LyricsContent(width: space.size.width, height: space.size.height, full: true)
                    .contentShape(Rectangle())
                    .onTapGesture { playPause(model.player) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lyricsFull")
            .accessibilityAction(named: "Close full screen") { ui.setLyricsFull(false) }
            KeyStepRow(ui: ui)
        }
        // A pinch in shrinks the lyrics while the fingers move, towards the disc.
        .scaleEffect(min(1, max(0.75, ui.pinch)))
        .contentShape(Rectangle())
        .simultaneousGesture(
            MagnifyGesture(minimumScaleDelta: 0.04)
                .onChanged { ui.pinchChanged($0.magnification) }
                .onEnded { ui.pinchEnded($0.magnification, velocity: $0.velocity) }
        )
    }
}

/// The key under the lyrics (on the disc or over the full screen), with Key down and Key up on its sides, since the
/// ring is hidden there: the shift in semitones matters more than the key while singing.
struct KeyStepRow: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI

    var body: some View {
        let player = model.player
        HStack(spacing: 10) {
            KeyStepButton(systemImage: "minus", label: "Key down", identifier: "keyDown") { step(-1) }
                .disabled(player.song == nil || player.semitones <= -12)
            Group {
                if player.originalKey == nil, player.song != nil {
                    // A song without a key shows its shift in semitones, as the ring's slices do.
                    Text(FifthsRing.label(ofShift: player.semitones))
                        .font(Theme.font(18, .bold))
                        .foregroundStyle(player.semitones == 0 ? Theme.ink : Theme.honeyText)
                        .padding(.horizontal, 18)
                        .frame(height: 44)
                        .background(player.semitones == 0 ? Theme.fill : Theme.honeyTint, in: .capsule)
                        .accessibilityLabel("\(FifthsRing.label(ofShift: player.semitones)) semitones")
                        .accessibilityIdentifier("keyPill")
                } else {
                    KeyChangeRow(ui: ui, large: true)
                }
            }
            .frame(maxWidth: .infinity)
            KeyStepButton(systemImage: "plus", label: "Key up", identifier: "keyUp") { step(1) }
                .disabled(player.song == nil || player.semitones >= 12)
        }
        .padding(.horizontal, 6)
    }

    private func step(_ semitones: Int) {
        let player = model.player
        player.setSemitones(player.semitones + semitones)
        Haptics.tick()
    }
}

/// Key down or Key up under the lyrics: a large round button, easy to hit without looking while singing.
private struct KeyStepButton: View {
    let systemImage: String
    let label: String
    let identifier: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Theme.ink.opacity(enabled ? 1 : 0.3))
                .frame(width: 64, height: 64)
                .background(Theme.fill, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
