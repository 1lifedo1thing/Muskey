import SwiftUI

/// The springs under the columns of the dot field. Each column is pulled towards its band and tied to its two
/// neighbours, stepped on every frame of the display: a note lifts the columns past their level, they settle, and the
/// ripple runs sideways like a liquid. The bands are spread from the middle out, lowest pitch in the middle and highest
/// at both ends.
@MainActor
final class FieldSprings {
    /// How hard a column is pulled towards its band, how hard it is tied to its neighbours, and how much it is damped:
    /// a little overshoot, and a ripple that travels before it dies out.
    private static let pull: Float = 260
    private static let tie: Float = 500
    private static let damping: Float = 10
    /// The springs are stepped at least this often, whatever the display's rate, which keeps the ties between
    /// neighbours steady at any frame rate.
    private static let step: Float = 1.0 / 480

    private var x: [Float] = []
    private var v: [Float] = []
    private var last: TimeInterval?
    private(set) var idle: Float = 1
    private(set) var level: Float = 0
    private(set) var phase: Float = 0

    /// Steps every column by the time that passed since the last frame and returns their values, left to right.
    func step(_ now: TimeInterval, columns n: Int, bands: [Float], live: Bool, loudness: Float, still: Bool) -> [Float] {
        let dt = Float(min(0.1, max(0, last.map { now - $0 } ?? 0)))
        last = now
        if x.count != n {
            x = [Float](repeating: 0, count: n)
            v = x
        }
        let count = bands.count
        let target: [Float] = (0 ..< n).map { c in
            guard live, count > 0 else { return 0 }
            let u = abs(2 * (Float(c) + 0.5) / Float(n) - 1)
            let f = u * Float(count - 1)
            let low = Int(f.rounded(.down)), high = min(count - 1, low + 1)
            let band = bands[low] + (bands[high] - bands[low]) * (f - Float(low))
            // A little lower towards the ends, where the high bands are quieter in music anyway.
            return min(1, max(0, band)) * (1 - 0.35 * u)
        }
        var left = dt
        while left > 0 {
            let h = min(Self.step, left)
            left -= h
            for c in 0 ..< n {
                let before = x[max(0, c - 1)], after = x[min(n - 1, c + 1)]
                v[c] += (Self.pull * (target[c] - x[c]) + Self.tie * (before + after - 2 * x[c]) - Self.damping * v[c]) * h
            }
            for c in 0 ..< n { x[c] = min(1.4, max(-0.2, x[c] + v[c] * h)) }
        }
        let frames = dt * 60
        level += (loudness - level) * (1 - pow(0.75, frames))
        idle += ((live ? 0 : 1) - idle) * (1 - pow(0.88, frames))
        if !still { phase += dt * 2.4 }
        return x
    }
}

/// The field: a card in the vinyl colour in both modes, with a grid of round dots that moves with the sound, the kind
/// of sound heard now at its top left, the key and the tempo heard so far in its bottom corners, and the tuner in its
/// middle while a steady note is held.
struct StudioField: View {
    let studio: RecordingStudio
    /// The field shows. The dots stop moving while the field is turned over to the list.
    var live = true
    @State private var springs = FieldSprings()
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var still

    static let pitch: CGFloat = 9
    static let radius: CGFloat = 2.4
    static let inset: CGFloat = 8
    static let corner: CGFloat = 26

    /// The dots sit on the dark vinyl in both modes, so their unlit and idle colour is always light.
    static let light = Color(Theme.rgb(255, 247, 245))
    static let red = Color(Theme.oklch(0.68, 0.2, 26))

    var body: some View {
        ZStack {
            Theme.vinyl
            GeometryReader { box in
                TimelineView(.animation(paused: !live)) { context in
                    dots(size: box.size, date: context.date)
                }
            }
            pills
        }
        .clipShape(.rect(cornerRadius: Self.corner, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                .strokeBorder(.white.opacity(0.06), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rec-field")
    }

    private func columns(_ width: CGFloat) -> Int {
        max(1, Int(((width - 2 * Self.inset) / Self.pitch).rounded(.down)))
    }

    /// One frame of the dots, read from the studio's live values.
    private func dots(size: CGSize, date: Date) -> some View {
        let state = studio.state
        let tuner = state == .paused ? studio.tuner : nil
        let live = state != .paused
        let values = springs.step(date.timeIntervalSinceReferenceDate, columns: columns(size.width), bands: studio.bands,
                                  live: live, loudness: studio.level, still: still)
        let lit = state == .recording ? Self.red : Color(Theme.honey)
        let inTune = tuner.map { abs($0.cents) <= 5 } ?? false
        let column = tuner.map { Float(min(1, max(0, ($0.cents + 50) / 100))) } ?? -1
        return ZStack {
            Rectangle()
                .fill(.white)
                .colorEffect(ShaderLibrary.studioField(
                    .boundingRect,
                    .float(scale),
                    .float(Self.pitch),
                    .float(Self.radius),
                    .float(Self.inset),
                    .float(springs.idle),
                    .float(springs.phase),
                    .float(springs.level),
                    // The microphone clips while paused too, which is when the gain gets set; while playing, the
                    // field shows the recording instead of the microphone.
                    .float(state != .playing && studio.clipping ? 1 : 0),
                    .float(column),
                    .color(lit),
                    .color(Self.light),
                    .color(Self.red),
                    .color(inTune ? Color(Theme.honey) : Self.red),
                    .floatArray(values)
                ))
            if let tuner {
                TunerReadout(reading: tuner, inTune: inTune)
            }
        }
        .allowsHitTesting(false)
    }

    /// The kind of sound heard now at the top left, while recording and while paused with the microphone open. The key
    /// at the bottom left in honey once a key is heard, the tempo at the bottom right.
    private var pills: some View {
        let hearing = studio.state == .playing ? nil : studio.hearing
        return VStack {
            HStack {
                if let hearing {
                    HearingPill(kind: hearing)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .animation(.snappy(duration: 0.2), value: hearing)
            Spacer(minLength: 0)
            HStack {
                if let key = RecordingText.key(studio.key) {
                    FieldPill(text: key, fill: Color(Theme.honey).opacity(0.9), ink: Color(Theme.honeyInk))
                        .accessibilityIdentifier("rec-key")
                }
                Spacer(minLength: 0)
                if let bpm = RecordingText.bpm(studio.bpm) {
                    FieldPill(text: bpm, fill: .white.opacity(0.14), ink: Self.light)
                        .accessibilityIdentifier("rec-bpm")
                }
            }
            .padding(12)
        }
        .animation(.snappy(duration: 0.25), value: studio.key)
        .animation(.snappy(duration: 0.25), value: studio.bpm)
    }
}

/// The kind of sound that the microphone hears now, with its icon, in its colour as the dark mode draws it, since
/// the field is dark in both modes.
private struct HearingPill: View {
    let kind: SoundKind

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: kind.symbol)
                .font(.system(size: 11, weight: .bold))
            Text(kind.title)
                .font(Theme.font(13, .heavy))
        }
        .foregroundStyle(kind.onVinyl)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(kind.onVinyl.opacity(0.18), in: .capsule)
        .contentTransition(.opacity)
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sound")
        .accessibilityValue(kind.title)
        .accessibilityIdentifier("rec-hearing")
    }
}

/// A pill on the field, light on the vinyl in both modes.
private struct FieldPill: View {
    let text: String
    let fill: Color
    let ink: Color

    var body: some View {
        Text(text)
            .font(Theme.font(13, .heavy))
            .monospacedDigit()
            .foregroundStyle(ink)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(fill, in: .capsule)
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }
}

/// The note held while paused, large in the middle of the field, with how far off it is under it.
private struct TunerReadout: View {
    let reading: TunerReading
    let inTune: Bool

    var body: some View {
        VStack(spacing: 6) {
            Text(reading.note)
                .font(Theme.font(64, .heavy))
                .foregroundStyle(inTune ? Color(Theme.honey) : StudioField.light)
                .shadow(color: .black.opacity(0.6), radius: 12)
            Text(RecordingText.cents(reading.cents))
                .font(Theme.font(13, .heavy))
                .monospacedDigit()
                .foregroundStyle(StudioField.light)
                .padding(.horizontal, 10)
                .frame(height: 26)
                // The vinyl under the pill keeps the dots of the tuner's column from showing through the text.
                .background { Capsule().fill(Theme.vinyl).overlay(Capsule().fill(.white.opacity(0.14))) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(reading.note)
        .accessibilityValue(RecordingText.cents(reading.cents))
        .accessibilityIdentifier("rec-tuner")
    }
}
