import SwiftUI

/// The lyrics over the whole room of the disc, after a pinch out on the lyrics face: a rounded rectangle tinted with
/// the cover's colours and larger lines, with the key and a button on each side of it underneath, since the ring is
/// gone. A pinch in, or the ✕ that takes the place of Songs in the top row, brings the disc back.
struct FullLyrics: View {
    let ui: PlayerUI

    var body: some View {
        VStack(spacing: 12) {
            GeometryReader { space in
                LyricsContent(width: space.size.width, height: space.size.height, full: true)
                    .background { Panel(glow: ui.glow) }
                    .clipShape(.rect(cornerRadius: 30, style: .continuous))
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

/// The background of the full screen lyrics: the card colour with the cover's glow blurred inside it.
struct Panel: View {
    let glow: (vivid: Color, average: Color)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        GeometryReader { space in
            ZStack {
                Theme.fill
                if let glow {
                    RadialGradient(stops: [
                        .init(color: glow.average.opacity(dark ? 0.34 : 0.4), location: 0),
                        .init(color: glow.vivid.opacity(dark ? 0.3 : 0.24), location: 0.55),
                        .init(color: .clear, location: 1),
                    ], center: .center, startRadius: 0, endRadius: max(space.size.width, space.size.height) * 0.75)
                    .blur(radius: 24)
                    .transition(.opacity)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The key under the lyrics (on the disc or over the full screen), with Key down and Key up on its sides, since the
/// ring is hidden there: the shift in semitones matters more than the key while singing.
struct KeyStepRow: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI

    var body: some View {
        let player = model.player
        HStack(spacing: 4) {
            RoundButton(systemImage: "minus", label: "Key down", identifier: "keyDown") { step(-1) }
                .disabled(player.song == nil || player.semitones <= -12)
            Group {
                if player.originalKey == nil, player.song != nil {
                    // A song without a key shows its shift in semitones, as the ring's slices do.
                    Text(FifthsRing.label(ofShift: player.semitones))
                        .font(Theme.font(13, .bold))
                        .foregroundStyle(player.semitones == 0 ? Theme.ink : Theme.honeyText)
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                        .background(player.semitones == 0 ? Theme.fill : Theme.honeyTint, in: .capsule)
                        .accessibilityLabel("\(FifthsRing.label(ofShift: player.semitones)) semitones")
                        .accessibilityIdentifier("keyPill")
                } else {
                    KeyChangeRow(ui: ui, showsShift: true)
                }
            }
            .frame(maxWidth: .infinity)
            RoundButton(systemImage: "plus", label: "Key up", identifier: "keyUp") { step(1) }
                .disabled(player.song == nil || player.semitones >= 12)
        }
        .padding(.horizontal, 4)
    }

    private func step(_ semitones: Int) {
        let player = model.player
        player.setSemitones(player.semitones + semitones)
        Haptics.tick()
    }
}
