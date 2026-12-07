import SwiftUI
import UIKit

/// Haptic ticks: each semitone of the ring, each 1% of tempo, the flip of the page and the snap of a loop's ends.
@MainActor
enum Haptics {
    private static let selection = UISelectionFeedbackGenerator()
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)

    static func tick() { selection.selectionChanged() }
    static func tap() { light.impactOccurred() }
    static func flip() { medium.impactOccurred() }
}

/// The round glass button of the top row (Songs, Share), as in the web remote.
struct GlassCircleButton: View {
    let systemImage: String
    let label: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 44, height: 44)
        }
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
    }
}

/// A small capsule with a value or a state, like the web remote's pills.
struct Pill: View {
    let text: String
    var tint: Color = Theme.fill
    var textColor: Color = Theme.ink

    var body: some View {
        Text(text)
            .font(Theme.font(13, .semibold))
            .monospacedDigit()
            .foregroundStyle(textColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(tint, in: .capsule)
    }
}

/// Time as m:ss.
func timeText(_ t: TimeInterval) -> String {
    let s = max(0, Int(t.rounded(.down)))
    return "\(s / 60):" + String(format: "%02d", s % 60)
}
