import SwiftUI

/// The circle of fifths, as the web remote's `.wheel` and the HUD's ring draw it: the song's key at the top with a
/// dot and a fifth up for each slice clockwise. The selected key is honey, keys a fourth or a fifth from it are red,
/// keys a whole step from it are sage, and the relative of the selected key is outlined. A song without a key shows
/// the shifts in semitones. My voice's suggested key gets a honey dot outside its slice.
///
/// Three gestures start on the ring, told apart by the first 12 points: along the ring turns it like a dial, one
/// semitone per slice; fast towards or away from the middle is a flick, which turns every key over to its relative;
/// a touch that never moves that far is a tap, which picks the key under it.
struct KeyRing: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let ui: PlayerUI
    let size: CGFloat
    @State private var drag: RingDrag?

    private var unit: CGFloat { size / 306 }

    var body: some View {
        let player = model.player
        ZStack {
            ForEach(0 ..< FifthsRing.slots, id: \.self) { step in
                RingSlot(step: step, key: player.originalKey, shift: player.semitones, relative: ui.relative,
                         relatives: ui.ringRelatives, pressed: drag?.pressed == step, unit: unit, size: size,
                         reduceMotion: reduceMotion)
            }
            if let suggested = model.suggestedShift {
                let angle = Double(FifthsRing.slot(ofShift: suggested)) * .pi / 6
                Circle()
                    .fill(Color(Theme.honey))
                    .frame(width: 7 * unit, height: 7 * unit)
                    .padding(1.5)
                    .background(Theme.background, in: .circle)
                    .position(x: size / 2 + sin(angle) * 158 * unit, y: size / 2 - cos(angle) * 158 * unit)
                    .accessibilityHidden(true)
            }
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
        enum Mode { case pending, dial, flick, idle }
        var start: CGPoint
        var pressed: Int?
        var mode = Mode.pending
        /// When the finger started moving, for the speed of a flick: a finger may rest before it flicks.
        var moveStart: Date?
        var lastAngle: Double
        var turned = 0.0
        var steps = 0
        let startShift: Int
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
        let player = model.player
        // A finger of a pinch on the lyrics never turns the ring.
        if ui.pinching {
            drag?.mode = .idle
            return
        }
        if drag == nil {
            drag = RingDrag(start: value.startLocation, pressed: slot(at: value.startLocation),
                            lastAngle: angle(of: value.startLocation), startShift: player.semitones)
        }
        guard var current = drag else { return }
        let moved = hypot(value.translation.width, value.translation.height)
        if current.moveStart == nil, moved >= 3 { current.moveStart = value.time }
        if current.mode == .pending, moved >= 12 {
            let rx = current.start.x - size / 2, ry = current.start.y - size / 2
            let radius = max(1, hypot(rx, ry))
            let radial = (value.translation.width * rx + value.translation.height * ry) / radius
            let along = (value.translation.height * rx - value.translation.width * ry) / radius
            if abs(radial) > abs(along) {
                let elapsed = max(0.001, value.time.timeIntervalSince(current.moveStart ?? value.time))
                current.mode = abs(radial) / elapsed > 250 ? .flick : .idle
                if current.mode == .flick { flick() }
            } else {
                current.mode = .dial
            }
            current.pressed = nil
        }
        if current.mode == .dial {
            let now = angle(of: value.location)
            var delta = now - current.lastAngle
            if delta > .pi { delta -= 2 * .pi } else if delta < -.pi { delta += 2 * .pi }
            current.turned += delta
            current.lastAngle = now
            // A step for each line between slices that the finger crosses, so the key changes where the slices meet.
            let steps = Int((current.turned / (.pi / 6)).rounded())
            if steps != current.steps {
                current.steps = steps
                let before = player.semitones
                player.setSemitones(current.startShift + steps)
                if player.semitones != before { Haptics.tick() }
            }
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
        let slice = SliceShape(step: step, inner: 113 * unit, outer: 151 * unit)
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
                .position(x: size / 2 + sin(angle) * 132 * unit, y: size / 2 - cos(angle) * 132 * unit)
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
