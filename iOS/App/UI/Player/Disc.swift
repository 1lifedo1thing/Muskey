import SwiftUI

/// The disc: the circle of fifths with the record inside it, or the lyrics over the whole circle with the ring hidden,
/// over the glow of the cover's colours. One unit is a unit of the web remote's 306-wide drawing of the ring.
struct Disc: View {
    /// The record's size against the disc's.
    static let record: CGFloat = 0.68

    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let size: CGFloat
    /// In a wide window the lyrics can show beside the disc (PadSideStage, PadRail), and the record stays on it.
    @Environment(\.padPlayer) private var pad

    var body: some View {
        let lyrics = model.discFace == .lyrics && pad?.lyricsBeside != true
        ZStack {
            Glow(colors: ui.glow, size: size)
            ZStack {
                // The lyrics lie on a plane above the record: they come down onto the disc from above, larger and out
                // of focus, while the record sinks back a little, and they go back up the same way.
                // The record stays on the front while the disc is turned over to the tracks (DiscTracks).
                if !lyrics {
                    RecordView(ui: ui, size: size * Self.record)
                        .transition(.modifier(active: LowerPlane(depth: 1), identity: LowerPlane(depth: 0)))
                } else {
                    // While singing, the shift matters more than the key, so the ring steps aside and the lyrics
                    // take its whole circle; Key down and Key up sit under the disc instead.
                    LyricsDisc(ui: ui, size: size)
                        .transition(.modifier(active: HigherPlane(lift: 1, size: size), identity: HigherPlane(lift: 0, size: size)))
                }
            }
            .frame(width: size, height: size)
            // A record that a finger slides sideways, or that flies off after a skip, passes over the ring rather than
            // under its keys.
            .zIndex(ui.flight == nil && !ui.recordRaised ? 0 : 1)
            KeyRing(ui: ui, size: size)
                .scaleEffect(lyrics ? 1.08 : 1)
                .opacity(lyrics ? 0 : 1)
                .allowsHitTesting(!lyrics)
                .accessibilityHidden(lyrics)
        }
        .frame(width: size, height: size)
        // Slow enough to see the lyrics come down and settle.
        .animation(.spring(duration: 0.45, bounce: 0), value: model.discFace)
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

/// The lyrics come down onto the disc from above, larger and out of focus, as if from a higher plane, and go back up
/// and away when the record returns.
private struct HigherPlane: ViewModifier {
    /// 0 on the disc, 1 up and away.
    let lift: CGFloat
    let size: CGFloat

    func body(content: Content) -> some View {
        content
            .scaleEffect(1 + 0.45 * lift)
            .blur(radius: 16 * lift)
            .offset(y: -size * 0.4 * lift)
            .opacity(1 - lift)
    }
}

/// The record sinks back a little and fades while the lyrics come down over it, and comes forward again after them.
private struct LowerPlane: ViewModifier {
    /// 0 in place, 1 sunk back.
    let depth: CGFloat

    func body(content: Content) -> some View {
        content
            .scaleEffect(1 - 0.12 * depth)
            .blur(radius: 4 * depth)
            .opacity(1 - depth)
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
