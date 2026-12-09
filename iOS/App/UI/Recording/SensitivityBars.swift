import SwiftUI

/// How readily silence, noise and speech are heard, as on the Mac: a bar for each, with its icon and name inside it,
/// filled up to its value in its kind's colour. The bar of the kind heard now lights up, a mark on each bar shows where
/// the sound heard now sits (filled past the mark, the bar takes that sound as its kind), and every bar dims while music
/// is heard, which no bar is about. A slide sets a bar, and a double tap puts it back in the middle.
struct SensitivityBars: View {
    let studio: RecordingStudio

    var body: some View {
        let current = studio.hearing
        let marks = studio.marks
        VStack(spacing: 8) {
            bar(.silence, \.silence, current: current, marks: marks)
            bar(.noise, \.noise, current: current, marks: marks)
            bar(.speech, \.speech, current: current, marks: marks)
        }
    }

    private func bar(_ kind: SoundKind, _ path: WritableKeyPath<RecordingSensitivity, Double>, current: SoundKind?,
                     marks: [SoundKind: Double]) -> some View {
        SensitivityBar(kind: kind, value: studio.sensitivity[keyPath: path], lit: current == kind, mark: marks[kind],
                       dimmed: current == .music) { value in
            var changed = studio.sensitivity
            changed[keyPath: path] = value
            studio.sensitivity = changed
        }
    }
}

private struct SensitivityBar: View {
    let kind: SoundKind
    let value: Double
    let lit: Bool
    let mark: Double?
    let dimmed: Bool
    let set: (Double) -> Void
    @Environment(\.colorScheme) private var scheme
    /// The value when the finger came down, and whether it slides yet.
    @State private var press: (from: Double, sliding: Bool)?
    @State private var trackWidth: CGFloat = 1

    static let height: CGFloat = 34
    static let knob: CGFloat = 16

    var body: some View {
        let tint = kind.color
        let sliding = press?.sliding == true
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 16)
                Text(kind.title)
                    .font(Theme.font(14, .bold))
                    .fixedSize()
            }
            .foregroundStyle(Theme.ink.opacity(lit ? 1 : 0.72))
            .frame(width: 88, alignment: .leading)
            GeometryReader { box in
                let width = box.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.ink.opacity(0.1)).frame(height: 6)
                    // Filled up to the value: the share of sounds that the bar takes as its kind.
                    Capsule().fill(tint.opacity(0.85)).frame(width: max(6, width * value), height: 6)
                    // Where the sound heard now sits: filling past it takes the sound as this kind.
                    if let mark {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Theme.ink.opacity(0.85))
                            .frame(width: 2, height: 18)
                            .offset(x: min(width - 2, max(0, width * mark - 1)))
                            .animation(.easeOut(duration: 0.25), value: mark)
                    }
                    Circle()
                        .fill(Color.white.opacity(scheme == .dark ? 0.92 : 1))
                        .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
                        .frame(width: Self.knob, height: Self.knob)
                        .scaleEffect(sliding ? 1.2 : 1)
                        .offset(x: min(width - Self.knob, max(0, width * value - Self.knob / 2)))
                }
                .frame(maxHeight: .infinity)
                .onAppear { trackWidth = width }
                .onChange(of: width) { _, new in trackWidth = new }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .frame(height: Self.height)
        // Tinted in its colour at rest too, so each bar reads as its kind before anything lights it.
        .background(Capsule().fill(tint.opacity(lit ? 0.24 : 0.12)))
        .overlay(Capsule().strokeBorder(tint.opacity(lit ? 0.9 : 0), lineWidth: 1.5))
        // Lit in its colour while the sound heard now is its kind, so the kind reads from across the room.
        .shadow(color: tint.opacity(lit ? 0.6 : 0), radius: lit ? 8 : 0)
        .opacity(dimmed ? 0.4 : 1)
        .contentShape(.capsule)
        .gesture(DragGesture(minimumDistance: 0).onChanged(changed).onEnded(ended))
        .simultaneousGesture(TapGesture(count: 2).onEnded(reset))
        .animation(.easeOut(duration: 0.2), value: lit)
        .animation(.easeOut(duration: 0.3), value: dimmed)
        .animation(.snappy(duration: 0.15), value: sliding)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(kind.title) sensitivity")
        .accessibilityValue("\(Int((value * 100).rounded()))%")
        .accessibilityIdentifier("rec-sensitivity-\(kind.rawValue)")
        .accessibilityAdjustableAction { direction in
            set(min(1, max(0, value + (direction == .increment ? 0.05 : -0.05))))
        }
    }

    /// A slide moves the value by the distance that the finger travels along the track, from where it was.
    private func changed(_ gesture: DragGesture.Value) {
        if press == nil { press = (value, false) }
        guard var current = press else { return }
        if !current.sliding {
            guard abs(gesture.translation.width) >= 4 else { return }
            current.sliding = true
            press = current
            Haptics.tick()
        }
        let next = min(1, max(0, current.from + Double(gesture.translation.width / max(1, trackWidth))))
        guard abs(next - value) > 0.001 else { return }
        // A tick when the bar crosses the sound heard now, which changes the kind it is taken as.
        if let mark, (value - mark) * (next - mark) < 0 { Haptics.tick() }
        set(next)
    }

    private func ended(_: DragGesture.Value) {
        press = nil
    }

    /// A double tap puts the bar back where a recording starts. It is a tap gesture of its own beside the slide, since
    /// the sheet's scroll view hands the slide only one of two quick taps.
    private func reset() {
        guard abs(value - RecordingSensitivity.standard) > 0.001 else { return }
        set(RecordingSensitivity.standard)
        Haptics.tick()
    }
}
