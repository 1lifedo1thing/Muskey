import SwiftUI

/// Tempo: one capsule with steps of 1% and 5% on each side of the BPM, which a slide left or right changes smoothly,
/// 1% every 6 points, and a double tap sets back to 1x. A swipe up on the BPM doubles the number and a swipe down
/// halves it, for a tempo that was read at the wrong octave; the tempo that plays stays. The speed shows in a pill at
/// the top right, with the reset before it.
struct TempoSection: View {
    @Environment(AppModel.self) private var model
    /// The speed when a slide on the readout started, or nil for a swipe up or down.
    @State private var slide: (x: CGFloat, speed: Double)?
    /// The finger moved up or down first, so the drag halves or doubles the BPM instead of changing the speed.
    @State private var vertical = false

    var body: some View {
        let player = model.player
        let speed = player.speed
        let bpm = player.bpm
        let tone: Color? = speed < 0.999 ? Theme.slowerText : speed > 1.001 ? Theme.fasterText : nil
        VStack(spacing: 8) {
            HStack {
                SectionLabel(text: "Tempo")
                Spacer()
                HStack(spacing: 8) {
                    if abs(speed - 1) > 0.001 {
                        ResetButton(label: "Reset tempo") {
                            player.resetSpeed()
                            Haptics.tick()
                        }
                        .accessibilityIdentifier("resetTempo")
                        .transition(.scale.combined(with: .opacity))
                    }
                    if bpm != nil {
                        Text(Self.times(speed))
                            .font(Theme.font(13, .bold))
                            .monospacedDigit()
                            .foregroundStyle(tone ?? Theme.ink)
                            // Whole beside the lock, which would otherwise squeeze 0.9x into an ellipsis.
                            .fixedSize()
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(speed < 0.999 ? Theme.slowerTint : speed > 1.001 ? Theme.fasterTint : Theme.fill, in: .capsule)
                            .accessibilityIdentifier("speedPill")
                    }
                    // At the end of the row, after the pill, so the lock doesn't move when the pill shows.
                    LockToggle(title: "Lock tempo", isOn: player.keepTempo, small: true) {
                        player.toggleKeepTempo()
                        Haptics.tick()
                    }
                    .accessibilityIdentifier("keepTempo")
                }
                .animation(.snappy(duration: 0.2), value: abs(speed - 1) > 0.001)
            }
            .frame(minHeight: 30)
            .padding(.horizontal, 2)

            WeightedRow(weights: [1, 1, 1.7, 1, 1], spacing: 3) {
                step(-5, label: "5% slower")
                step(-1, label: "1% slower")
                value(speed: speed, bpm: bpm, tone: tone)
                step(1, label: "1% faster")
                step(5, label: "5% faster")
            }
            .padding(4)
            .frame(height: 52)
            .background(Theme.fill, in: .rect(cornerRadius: 18, style: .continuous))
        }
    }

    /// A speed as a multiple of the song's tempo: 0.9x, 1x, 1.25x.
    static func times(_ speed: Double) -> String {
        var text = String(format: "%.2f", speed)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + "x"
    }

    private func step(_ percent: Int, label: String) -> some View {
        let player = model.player
        let disabled = percent < 0 ? player.speed <= 0.5 + 0.001 : player.speed >= 1.5 - 0.001
        return Button {
            player.setSpeed(player.speed + Double(percent) / 100)
            Haptics.tick()
        } label: {
            Text(percent < 0 ? "−\(-percent)" : "+\(percent)")
                .font(Theme.font(15, .heavy))
                .monospacedDigit()
                .foregroundStyle(percent < 0 ? Theme.slowerText : Theme.fasterText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(percent < 0 ? Theme.slowerTint : Theme.fasterTint, in: .rect(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(label)
        .accessibilityIdentifier("tempo\(percent > 0 ? "+" : "")\(percent)")
    }

    private func value(speed: Double, bpm: Double?, tone: Color?) -> some View {
        let player = model.player
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let bpm {
                Text("\(Int((bpm * speed).rounded()))")
                    .font(Theme.font(24, .heavy))
                    .foregroundStyle(tone ?? Theme.ink)
                    .contentTransition(.numericText())
                Text("BPM")
                    .font(Theme.font(12, .bold))
                    .foregroundStyle(Theme.muted.opacity(0.8))
            } else {
                Text(Self.times(speed))
                    .font(Theme.font(24, .heavy))
                    .foregroundStyle(tone ?? Theme.ink)
            }
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(slide != nil ? Theme.fill : .clear, in: .rect(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            player.resetSpeed()
            Haptics.tick()
        }
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { drag in
                    if slide == nil, !vertical {
                        // The way the finger went first decides: up or down for the BPM, sideways for the speed.
                        if bpm != nil, abs(drag.translation.height) > abs(drag.translation.width) {
                            vertical = true
                            return
                        }
                        slide = (drag.startLocation.x, player.speed)
                    }
                    guard let current = slide else { return }
                    let next = (max(0.5, min(1.5, current.speed + drag.translation.width / 600)) * 100).rounded() / 100
                    if abs(next - player.speed) > 0.001 {
                        player.setSpeed(next)
                        Haptics.tick()
                    }
                }
                .onEnded { drag in
                    defer {
                        slide = nil
                        vertical = false
                    }
                    guard vertical else { return }
                    let dy = drag.translation.height, predicted = drag.predictedEndTranslation.height
                    guard abs(dy) > 20 || abs(predicted) > 60 else { return }
                    withAnimation(.snappy(duration: 0.25)) { player.scaleBPM(up: dy < 0) }
                    Haptics.tick()
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tempo")
        .accessibilityValue(bpm.map { "\(Int(($0 * speed).rounded())) BPM, \(Self.times(speed))" } ?? Self.times(speed))
        .accessibilityIdentifier("tempo")
        .accessibilityAction(named: "Double BPM") { player.scaleBPM(up: true) }
        .accessibilityAction(named: "Half BPM") { player.scaleBPM(up: false) }
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: player.setSpeed(player.speed + 0.01)
            case .decrement: player.setSpeed(player.speed - 0.01)
            @unknown default: break
            }
        }
    }
}

/// A row whose children share its width by weight, like CSS flex grow.
struct WeightedRow: Layout {
    let weights: [CGFloat]
    var spacing: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 320, height: 44))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let total = weights.prefix(subviews.count).reduce(0, +)
        let room = bounds.width - spacing * CGFloat(max(0, subviews.count - 1))
        var x = bounds.minX
        for (i, subview) in subviews.enumerated() {
            let width = room * (i < weights.count ? weights[i] : 1) / max(1, total)
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}
