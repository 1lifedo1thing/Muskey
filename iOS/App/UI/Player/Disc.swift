import SwiftUI

/// The disc: the circle of fifths with the record inside it, or the lyrics over the whole circle with the ring hidden,
/// over the glow of the cover's colours. One unit is a unit of the web remote's 306-wide drawing of the ring.
struct Disc: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let size: CGFloat

    var body: some View {
        let lyrics = model.discFace == .lyrics
        ZStack {
            Glow(colors: ui.glow, size: size)
            ZStack {
                // The record and the lyrics sit side by side like two pages that the finger pushes: the one that
                // leaves goes the way the finger went, and the other comes in from the opposite side.
                let toRight = ui.slide > 0
                let page = AnyTransition.asymmetric(
                    insertion: .move(edge: toRight ? .leading : .trailing).combined(with: .opacity),
                    removal: .move(edge: toRight ? .trailing : .leading).combined(with: .opacity)
                )
                // The record stays on the front while the disc is turned over to the tracks (DiscTracks).
                if model.discFace != .lyrics {
                    RecordView(ui: ui, size: size * 0.68)
                        .transition(page)
                } else {
                    // While singing, the shift matters more than the key, so the ring steps aside and the lyrics
                    // take its whole circle; Key down and Key up sit under the disc instead.
                    LyricsDisc(ui: ui, size: size)
                        .transition(page)
                }
            }
            .frame(width: size, height: size)
            KeyRing(ui: ui, size: size)
                .scaleEffect(lyrics ? 1.08 : 1)
                .opacity(lyrics ? 0 : 1)
                .allowsHitTesting(!lyrics)
                .accessibilityHidden(lyrics)
        }
        .frame(width: size, height: size)
        .animation(.spring(duration: 0.26, bounce: 0), value: model.discFace)
        // The pinch is caught on the whole disc, so fingers anywhere on it count.
        .simultaneousGesture(
            MagnifyGesture(minimumScaleDelta: 0.04)
                .onChanged { ui.pinchChanged($0.magnification) }
                .onEnded { ui.pinchEnded($0.magnification, velocity: $0.velocity) },
            isEnabled: lyrics
        )
        .modifier(DiscTracks(ui: ui, size: size))
    }
}

/// The glow behind the disc, in the cover's colours: its most colourful tone in the middle and its average further
/// out, blurred.
private struct Glow: View {
    let colors: (vivid: Color, average: Color)?
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            if let colors {
                Circle()
                    .fill(RadialGradient(stops: [
                        .init(color: colors.average.opacity(dark ? 0.42 : 0.55), location: 0),
                        .init(color: colors.vivid.opacity(dark ? 0.44 : 0.36), location: dark ? 0.5 : 0.52),
                        .init(color: .clear, location: 1),
                    ], center: .center, startRadius: 0, endRadius: size * 0.75))
                    .blur(radius: 14)
                    .transition(.opacity)
            }
        }
        .frame(width: size * 1.5, height: size * 1.5)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
