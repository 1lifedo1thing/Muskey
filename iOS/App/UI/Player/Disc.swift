import SwiftUI

/// The disc: the circle of fifths with the record inside it, or the lyrics in the record's place, over the glow of
/// the cover's colours. One unit is a unit of the web remote's 306-wide drawing of the ring.
struct Disc: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let size: CGFloat

    var body: some View {
        let unit = size / 306
        // How far a pinch out on the lyrics went: the ring grows and fades away as the lyrics grow.
        let grow = model.discFace == .lyrics ? max(0, ui.pinch - 1) : 0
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
                if model.discFace == .record {
                    RecordView(ui: ui, size: size * 0.68)
                        .transition(page)
                } else {
                    LyricsDisc(ui: ui, size: 2 * 110 * unit)
                        .transition(page)
                }
            }
            .frame(width: size, height: size)
            KeyRing(ui: ui, size: size)
                .scaleEffect(1 + grow * 0.5)
                .opacity(1 - min(1, grow * 3))
        }
        .frame(width: size, height: size)
        .animation(.spring(duration: 0.26, bounce: 0), value: model.discFace)
        // The pinch is caught on the whole disc, so fingers that land on the ring count too; the ring ignores them.
        .simultaneousGesture(
            MagnifyGesture(minimumScaleDelta: 0.04)
                .onChanged { ui.pinchChanged($0.magnification) }
                .onEnded { ui.pinchEnded($0.magnification, velocity: $0.velocity) },
            isEnabled: model.discFace == .lyrics
        )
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
