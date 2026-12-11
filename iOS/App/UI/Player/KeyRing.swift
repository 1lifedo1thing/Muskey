import SwiftUI

/// The circle of fifths, as the web remote's `.wheel` and the HUD's ring draw it: the song's key at the top with a
/// dot and a fifth up for each slice clockwise. The selected key is honey, keys a fourth or a fifth from it are red,
/// keys a whole step from it are sage, and the relative of the selected key is outlined. A song without a key shows
/// the shifts in semitones. My voice's suggested key gets a honey dot outside its slice.
///
/// Two gestures start on the ring, as on the web remote: a tap picks the key under it, and a flick up or down on any
/// key turns every key over to its relative, which the next tap then picks from. A touch that moves sideways does
/// nothing.
struct KeyRing: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let ui: PlayerUI
    let size: CGFloat
    @State private var drag: RingDrag?

    private var unit: CGFloat { size / 306 }

    var body: some View {
        let player = model.player
        let flight = ui.flight
        let slide = ui.drag
        let reach = ui.reach
        // The ring opens for the record wherever the record is: slid by a finger, flying off after a skip, or coming in
        // with the next song (`RingPose`). The timeline only runs during a skip and while a slide springs back.
        TimelineView(.animation(paused: flight == nil && slide.back == nil)) { context in
            let distance = size * Disc.record * SkipFlight.recordDistance
            let flown = flight?.pose(of: .record, at: context.date, distance: distance, smear: 0) ?? .rest
            let x = flown.x + (slide.active ? slide.x(at: context.date) : 0)
            // The ring is gone before a record that flies off is, also on a face wider than the record's flight.
            let arc = RingArc(RingPose.around(x: x, unit: unit, reach: min(reach, distance), leaving: flown.leaving))
            // While the record that leaves is still on its way out, the ring keeps the keys of its song, which already
            // changed.
            let old = flown.leaving ? flight : nil
            let key = old.map(\.key) ?? player.originalKey
            ZStack {
                ForEach(0 ..< FifthsRing.slots, id: \.self) { step in
                    RingSlot(step: step, key: key, shift: old?.shift ?? player.semitones, relative: ui.relative,
                             relatives: ui.ringRelatives, pressed: drag?.pressed == step, unit: unit, size: size,
                             reduceMotion: reduceMotion, arc: arc)
                }
                if let suggested = model.suggestedShift {
                    let slot = FifthsRing.slot(ofShift: suggested)
                    let angle = arc.turn(of: slot)
                    Circle()
                        .fill(Color(Theme.honey))
                        .frame(width: 7 * unit, height: 7 * unit)
                        .padding(1.5)
                        .background(Theme.background, in: .circle)
                        .position(x: size / 2 + sin(angle) * 158 * unit, y: size / 2 - cos(angle) * 158 * unit)
                        .opacity(arc.nameOpacity(of: slot))
                        .accessibilityHidden(true)
                }
            }
            .opacity(arc.opacity)
        }
        .frame(width: size, height: size)
        .contentShape(Annulus(inner: 111 * unit, outer: 155 * unit), eoFill: true)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged(changed).onEnded(ended))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Key")
        .accessibilityValue(accessibilityValue)
        .accessibilityIdentifier("ring")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: player.setSemitones(player.semitones + 1)
            case .decrement: player.setSemitones(player.semitones - 1)
            @unknown default: break
            }
        }
    }

    private var accessibilityValue: String {
        let player = model.player
        let shift = FifthsRing.label(ofShift: player.semitones)
        guard let key = player.originalKey else { return "\(shift) semitones" }
        return "\(KeySpelling.spoken(KeySpelling.heard(key, shift: player.semitones, relative: ui.relative))), \(shift)"
    }

    // MARK: Gestures

    private struct RingDrag {
        enum Mode { case pending, flick, idle }
        var start: CGPoint
        var pressed: Int?
        var mode = Mode.pending
    }

    /// The angle of a point clockwise from the top, from −π to π.
    private func angle(of point: CGPoint) -> Double {
        atan2(point.x - size / 2, size / 2 - point.y)
    }

    private func slot(at point: CGPoint) -> Int {
        var turn = angle(of: point)
        if turn < 0 { turn += 2 * .pi }
        return Int((turn / (.pi / 6)).rounded()) % FifthsRing.slots
    }

    private func changed(_ value: DragGesture.Value) {
        // A finger of a pinch on the lyrics never picks a key.
        if ui.pinching {
            drag?.mode = .idle
            drag?.pressed = nil
            return
        }
        if drag == nil { drag = RingDrag(start: value.startLocation, pressed: slot(at: value.startLocation)) }
        guard var current = drag, current.mode == .pending else { return }
        let dx = value.translation.width, dy = value.translation.height
        // The web remote's flick: 18 points up or down, mostly vertical.
        if abs(dy) >= 18, abs(dy) >= abs(dx) * 1.4 {
            current.mode = .flick
            current.pressed = nil
            flick()
        } else if hypot(dx, dy) >= 12, abs(dx) > abs(dy) {
            current.mode = .idle
            current.pressed = nil
        }
        drag = current
    }

    private func ended(_ value: DragGesture.Value) {
        defer { drag = nil }
        guard let current = drag, current.mode == .pending, !ui.pinching else { return }
        select(slot(at: current.start))
    }

    /// A tap picks the key, in the mode that the ring shows. The selected slice keeps its exact shift, so a shift of
    /// +7 tapped again stays +7 rather than folding to −5.
    private func select(_ step: Int) {
        let player = model.player
        let offset = FifthsRing.shift(ofSlot: step)
        let inColumn = offset == FifthsRing.normalized(player.semitones)
        ui.relative = player.originalKey != nil && ui.ringRelatives
        player.setSemitones(inColumn ? player.semitones : offset)
        Haptics.tick()
    }

    /// Every key turns over to its relative, one after another clockwise from the top. A song without a key has no
    /// other mode, and a flick does nothing.
    private func flick() {
        guard model.player.originalKey != nil else { return }
        ui.ringRelatives.toggle()
        Haptics.tick()
    }
}

/// How a slice is marked, relative to the key that plays.
private enum SliceLook: Equatable { case selected, partner, fourthOrFifth, wholeStep, plain }

/// One key's slice of the ring and its name, which turns over like a card on a flick while the slice stays still.
private struct RingSlot: View {
    let step: Int
    let key: MusicKey?
    let shift: Int
    let relative: Bool
    let relatives: Bool
    let pressed: Bool
    let unit: CGFloat
    let size: CGFloat
    let reduceMotion: Bool
    /// How far the ring opened for the record.
    let arc: RingArc

    private var offset: Int { FifthsRing.shift(ofSlot: step) }

    private func look(second: Bool) -> SliceLook {
        let inColumn = offset == FifthsRing.normalized(shift)
        if key != nil ? inColumn && relative == second : inColumn { return .selected }
        if inColumn { return .partner }
        switch FifthsRing.tint(ofShift: offset, selected: shift) {
        case .fourthOrFifth: return .fourthOrFifth
        case .wholeStep: return .wholeStep
        default: return .plain
        }
    }

    var body: some View {
        let shown = look(second: relatives)
        // The slice squeezes into what is left of the ring and thins towards a point with it, and the name shrinks
        // with the slice and fades well before the ring is a point.
        let angle = arc.turn(of: step)
        let band = RingArc.band * arc.thickness
        let middle = RingArc.middle * unit
        let slice = SliceShape(pieces: arc.pieces(of: step), inner: middle - band * unit, outer: middle + band * unit)
        ZStack {
            slice.fill(fill(shown))
            if pressed { slice.fill(Color.black.opacity(0.07)) }
            slice.stroke(shown == .partner ? Color(Theme.honey).opacity(0.75) : Theme.ink.opacity(0.1), lineWidth: shown == .partner ? 1.5 : 0.75)
            face(second: false)
                .modifier(CardFlip(angle: relatives ? 180 : 0, axis: (x: cos(angle), y: sin(angle), z: 0),
                                   lift: CGSize(width: sin(angle) * 7 * unit, height: -cos(angle) * 7 * unit),
                                   back: face(second: true)))
                .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.42, bounce: 0.28).delay(Double(step) * 0.022),
                           value: relatives)
                .scaleEffect(arc.nameScale)
                .opacity(arc.nameOpacity(of: step))
                .position(x: size / 2 + sin(angle) * middle, y: size / 2 - cos(angle) * middle)
        }
        .frame(width: size, height: size)
        .animation(.snappy(duration: 0.18), value: shown)
    }

    private func fill(_ look: SliceLook) -> Color {
        switch look {
        case .selected: Color(Theme.honey)
        case .fourthOrFifth: Theme.redTint
        case .wholeStep: Theme.sageTint
        case .partner, .plain: Theme.ink.opacity(0.06)
        }
    }

    private func face(second: Bool) -> some View {
        let look = look(second: second)
        let original = key != nil && offset == 0 && !second
        let color: Color = switch look {
        case .selected: Color(Theme.honeyInk)
        case .fourthOrFifth: Theme.redText
        case .wholeStep: Theme.sageText
        case .partner: Theme.honeyText
        case .plain: original ? Theme.ink : Theme.muted
        }
        let weight: Font.Weight = look == .selected ? .heavy : .semibold
        // The song's own key has a dot under its name, which lifts the name a little.
        return VStack(spacing: 1.5 * unit) {
            if let key {
                let moved = key.transposed(offset)
                KeyNameText(key: second ? moved.relative : moved, size: 14 * unit, weight: weight, accidental: 0.55)
            } else {
                Text(FifthsRing.label(ofShift: offset))
                    .font(Theme.font(14 * unit, weight))
                    .monospacedDigit()
            }
            if original {
                Circle()
                    .fill(color)
                    .frame(width: 4 * unit, height: 4 * unit)
            }
        }
        .foregroundStyle(color)
        .offset(y: original ? 2.5 * unit : 0)
        .frame(width: 60 * unit, height: 30 * unit)
    }
}

/// Turns a key's name over on the line that touches the ring at its place, with the side nearest to the eye swinging
/// outwards as if pushed from the middle of the disc, and lifting out a little on the way.
private struct CardFlip<Back: View>: ViewModifier, Animatable {
    var angle: Double
    let axis: (x: CGFloat, y: CGFloat, z: CGFloat)
    let lift: CGSize
    let back: Back

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        let showsBack = angle > 90
        let push = sin(angle * .pi / 180)
        ZStack {
            content.opacity(showsBack ? 0 : 1)
            back
                .rotation3DEffect(.degrees(180), axis: axis)
                .opacity(showsBack ? 1 : 0)
        }
        .rotation3DEffect(.degrees(angle), axis: axis, perspective: 0.7)
        .offset(x: lift.width * push, y: lift.height * push)
    }
}

/// What is left of the ring after it opened for the record (`RingPose`). The gap is centred on the record's side, and
/// the twelve slices squeeze into the rest, each keeping its share of it, so the keys turn towards the far side as the
/// gap grows and turn back into place as it closes. The slice that the record breaks through splits in two, one half
/// at each end.
struct RingArc {
    /// The slot in the middle of what is left: on the far side from the record.
    let centre: Int
    /// The part of the ring that is left: 1 whole, 0 a point.
    let left: Double
    /// How thick the band is, as a part of its whole width (`RingPose.band`).
    let band: Double

    init(_ pose: RingPose) {
        centre = pose.side < 0 ? 3 : 9
        left = 1 - pose.open
        band = pose.band
    }

    /// The radius in the middle of the band and half its width, in units of the ring.
    static let middle: CGFloat = 132
    static let band: CGFloat = 19

    private static let slot = Double.pi / 6

    /// How many slots `step` is from the middle of what is left, from -6, the slice that the record breaks through, to 5.
    private func place(of step: Int) -> Int { (step - centre + 18) % 12 - 6 }

    private func angle(_ places: Double) -> Double { (Double(centre) + places * left) * Self.slot }

    /// Where the middle of a slot is drawn, clockwise from the top.
    func turn(of step: Int) -> Double { angle(Double(place(of: step))) }

    /// The arcs that a slot's slice covers, as angles clockwise from the top: two halves for the slice that the record
    /// breaks through once the ring opened.
    func pieces(of step: Int) -> [(from: Double, to: Double)] {
        let at = Double(place(of: step))
        guard at == -6, left < 1 else { return [(angle(at - 0.5), angle(at + 0.5))] }
        return [(angle(-6), angle(-5.5)), (angle(5.5), angle(6))]
    }

    /// The band is a line while the ring is open, and the line thins further as what is left gets short, so it ends
    /// as a point.
    var thickness: CGFloat { CGFloat(min(band, left / 0.3)) }

    /// The names shrink with the band and with their slices.
    var nameScale: CGFloat { CGFloat(min(0.6 + 0.4 * band, pow(left, 0.7))) }

    /// The names fade while the band thins, since a line has no room for them, and the name of the slice that the
    /// record breaks through fades as soon as it splits.
    func nameOpacity(of step: Int) -> Double {
        let thin = min(1, max(0, (band - 0.3) / 0.5))
        if place(of: step) == -6 { return min(thin, max(0, 1 - (1 - left) * 8)) }
        return min(thin, max(0, (left - 0.2) / 0.25))
    }

    /// The point that is left fades out.
    var opacity: Double { min(1, left / 0.06) }
}

/// A key's slice of the ring: arcs of the ring between two radii, as angles clockwise from the top.
struct SliceShape: Shape {
    let pieces: [(from: Double, to: Double)]
    let inner: CGFloat
    let outer: CGFloat

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        func point(_ radius: CGFloat, _ turn: Double) -> CGPoint {
            CGPoint(x: center.x + sin(turn) * radius, y: center.y - cos(turn) * radius)
        }
        var path = Path()
        for piece in pieces where piece.to > piece.from {
            let steps = max(2, Int(16 * (piece.to - piece.from) / (Double.pi / 6)))
            for i in 0 ... steps {
                let turn = piece.from + (piece.to - piece.from) * Double(i) / Double(steps)
                i == 0 ? path.move(to: point(outer, turn)) : path.addLine(to: point(outer, turn))
            }
            for i in 0 ... steps {
                path.addLine(to: point(inner, piece.to - (piece.to - piece.from) * Double(i) / Double(steps)))
            }
            path.closeSubpath()
        }
        return path
    }
}

/// The band between two circles, which catches the touches of the ring and lets the record's through.
struct Annulus: Shape {
    let inner: CGFloat
    let outer: CGFloat

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.addEllipse(in: CGRect(x: center.x - outer, y: center.y - outer, width: outer * 2, height: outer * 2))
        path.addEllipse(in: CGRect(x: center.x - inner, y: center.y - inner, width: inner * 2, height: inner * 2))
        return path
    }
}
