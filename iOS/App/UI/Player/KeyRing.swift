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
        // A skip shrinks the ring into a line at its outer edge and grows the next song's ring back from it
        // (`SkipFlight.ringPose`), and a slide of the record or the title shrinks it as far as the finger went
        // (`SkipDrag`). The timeline only runs during a skip and while a slide springs back.
        TimelineView(.animation(paused: flight == nil && slide.back == nil)) { context in
            let slid: RingPose = slide.active ? SkipDrag.ringPose(x: slide.x(at: context.date), reach: reach) : RingPose.rest
            let skipped: RingPose = flight?.ringPose(at: context.date) ?? RingPose.rest
            let pose: RingPose = skipped.combined(with: slid)
            // While it shrinks away, the ring keeps the keys of the song that leaves, which already changed.
            let old = pose.leaving ? flight : nil
            let key = old.map(\.key) ?? player.originalKey
            ZStack {
                ForEach(0 ..< FifthsRing.slots, id: \.self) { step in
                    RingSlot(step: step, key: key, shift: old?.shift ?? player.semitones, relative: ui.relative,
                             relatives: ui.ringRelatives, pressed: drag?.pressed == step, unit: unit, size: size,
                             reduceMotion: reduceMotion, collapse: pose.collapse)
                }
                if let suggested = model.suggestedShift {
                    let angle = Double(FifthsRing.slot(ofShift: suggested)) * .pi / 6
                    Circle()
                        .fill(Color(Theme.honey))
                        .frame(width: 7 * unit, height: 7 * unit)
                        .padding(1.5)
                        .background(Theme.background, in: .circle)
                        .position(x: size / 2 + sin(angle) * 158 * unit, y: size / 2 - cos(angle) * 158 * unit)
                        .opacity(max(0, 1 - pose.collapse * 2))
                        .accessibilityHidden(true)
                }
            }
            .rotationEffect(.degrees(pose.rotation))
            .opacity(pose.opacity)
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
    /// How far a skip shrank the ring towards its outer edge: 0 whole, 1 only a line.
    let collapse: Double

    private var offset: Int { FifthsRing.shift(ofSlot: step) }
    private var angle: Double { Double(step) * .pi / 6 }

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
        // The inner edge closes in on the outer one, and the name rides in the middle of what is left, shrinking and
        // fading well before the band becomes a line.
        let inner = (113 + 37 * collapse) * unit
        let middle = (inner + 151 * unit) / 2
        let slice = SliceShape(step: step, inner: inner, outer: 151 * unit)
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
                .scaleEffect(1 - 0.35 * collapse)
                .opacity(max(0, 1 - collapse * 2.2))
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

/// A key's slice of the ring: a twelfth of the ring between two radii, centred on its place.
struct SliceShape: Shape {
    let step: Int
    let inner: CGFloat
    let outer: CGFloat

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let middle = Double(step) * .pi / 6, half = Double.pi / 12, steps = 16
        func point(_ radius: CGFloat, _ turn: Double) -> CGPoint {
            CGPoint(x: center.x + sin(turn) * radius, y: center.y - cos(turn) * radius)
        }
        var path = Path()
        for i in 0 ... steps {
            let turn = middle - half + 2 * half * Double(i) / Double(steps)
            i == 0 ? path.move(to: point(outer, turn)) : path.addLine(to: point(outer, turn))
        }
        for i in 0 ... steps {
            path.addLine(to: point(inner, middle + half - 2 * half * Double(i) / Double(steps)))
        }
        path.closeSubpath()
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
