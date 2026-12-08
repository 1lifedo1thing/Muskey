import SwiftUI

/// A round face lit from inside: its colour mixed 30% with white at the centre, the full colour from 70% of the radius
/// out, and a soft glow of the same colour all round. Pressed, the face lights a little more under the symbol. Busy, the
/// face dims to half and an arc spins on a faint ring around it.
///
/// `light` says how lit the face is. At 1 it has its normal light; below 1 the face and its glow dim towards an unlit
/// disc, as for an instrument that is turned down; up to 1.5 the centre and the glow get brighter.
struct Orb: View {
    let color: Color
    var light: Double = 1
    var pressed = false
    var busy = false
    /// Dims the face to half without the spinning arc, as for a control that is turned off.
    var dimmed = false
    /// The radius of the glow: 14 for a big orb, 9 for a small one, 0 for none.
    var glow: CGFloat = 0

    var body: some View {
        let lit = min(1.5, max(0, light))
        ZStack {
            // An unlit disc shows through a face that is turned down. It is opaque, so nothing behind the orb shows.
            Circle().fill(Theme.background)
            Circle().fill(Theme.fill)
            Circle()
                .fill(EllipticalGradient(stops: [
                    .init(color: color.mix(with: .white, by: 0.3 * lit, in: .device), location: 0),
                    .init(color: color, location: 0.7),
                ], center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5))
                .opacity(0.4 + 0.6 * min(1, lit))
            Circle()
                .fill(EllipticalGradient(colors: [.white.opacity(0.4), .white.opacity(0)], center: .center,
                                         startRadiusFraction: 0, endRadiusFraction: 0.36))
                .opacity(pressed ? 1 : 0)
        }
        .opacity(busy || dimmed ? 0.5 : 1)
        .background {
            if glow > 0 {
                OrbGlow(color: color, light: busy || dimmed ? 0 : lit, radius: glow)
            }
        }
        .overlay {
            if busy { OrbSpinner(color: color) }
        }
        .animation(.easeOut(duration: 0.14), value: pressed)
        .allowsHitTesting(false)
    }
}

/// Only the glow around an orb: the face's area is cut out of it, so a face that is turned down doesn't light up from
/// behind.
struct OrbGlow: View {
    let color: Color
    var light: Double = 1
    let radius: CGFloat
    /// How strong the glow is: 1 for the play button, 2 for the instruments.
    var strength: Double = 1

    var body: some View {
        ZStack {
            Circle()
                .fill(color)
                .shadow(color: color.opacity(min(1, 0.5 * strength * min(1.5, max(0, light)))), radius: radius)
            Circle().blendMode(.destinationOut)
        }
        .compositingGroup()
        .allowsHitTesting(false)
    }
}

/// The ring around a busy orb: a faint track 4 points out from the face, and an arc on it that turns every 0.9 seconds.
private struct OrbSpinner: View {
    let color: Color

    var body: some View {
        TimelineView(.animation) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
            ZStack {
                Circle().stroke(color.opacity(0.2), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: 0.28)
                    .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(turn * 360))
            }
        }
        .padding(-2.75)
    }
}

/// A button drawn as an orb, with the label's symbol on its face. A disabled button dims like a busy one, without the
/// arc.
struct OrbStyle: ButtonStyle {
    let color: Color
    var glow: CGFloat = 14
    var busy = false

    func makeBody(configuration: Configuration) -> some View {
        OrbButton(configuration: configuration, color: color, glow: glow, busy: busy)
    }
}

private struct OrbButton: View {
    @Environment(\.isEnabled) private var enabled
    let configuration: ButtonStyleConfiguration
    let color: Color
    let glow: CGFloat
    let busy: Bool

    var body: some View {
        configuration.label
            .opacity(busy || !enabled ? 0.5 : 1)
            .background {
                Orb(color: color, pressed: configuration.isPressed, busy: busy, dimmed: !enabled, glow: glow)
            }
            .contentShape(.circle)
    }
}
