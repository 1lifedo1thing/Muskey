import SwiftUI

/// The search bar, like the web remote's `.field`: a soft fill, 44 points tall.
struct SongsSearchBar: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.muted.opacity(0.55))
            TextField("Search", text: $text)
                .font(Theme.font(16))
                .foregroundStyle(Theme.ink)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .accessibilityIdentifier("search")
            if !text.isEmpty {
                Button {
                    text = ""
                    focused = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.muted.opacity(0.5))
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, text.isEmpty ? 14 : 4)
        .frame(height: 44)
        .background(Theme.fill, in: .rect(cornerRadius: 14, style: .continuous))
    }
}

/// A pull down past the top of a list turns the page back to the record. The song's record shows in the space
/// that the pull opens, with a ring that fills; past the end of the ring it ticks, and letting go turns the page.
/// Without a loaded song, a pull only bounces the list.
struct SongsPullToFlip: ViewModifier {
    let song: Song?
    @Environment(\.turnPage) private var turnPage
    @State private var pull: CGFloat = 0
    @State private var armed = false
    @State private var dragging = false

    static let threshold: CGFloat = 96

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                -(geometry.contentOffset.y + geometry.contentInsets.top)
            } action: { _, value in
                pull = song == nil ? 0 : max(0, value)
                guard dragging else { return }
                let past = pull >= Self.threshold
                if past != armed {
                    armed = past
                    if past { Haptics.tick() }
                }
            }
            .onScrollPhaseChange { old, new in
                dragging = new == .interacting
                if old == .interacting, new != .interacting {
                    // The pull brings the top edge down over the bottom, so the page turns that way.
                    if armed { turnPage(.down) }
                    armed = false
                }
            }
            .overlay(alignment: .top) {
                indicator
                    .offset(y: max(0, pull / 2 - 22))
                    .opacity(pull > 10 ? min(1, (pull - 10) / 30) : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    private var indicator: some View {
        let progress = min(1, pull / Self.threshold)
        return ZStack {
            Circle()
                .stroke(Theme.fill, lineWidth: 3)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(armed ? SongsPalette.honey : Theme.honeyText.opacity(0.7), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            SongsRecord(song: song, size: 34)
                .rotationEffect(.degrees(Double(progress) * 220))
        }
        .frame(width: 44, height: 44)
        .scaleEffect(armed ? 1.12 : 0.8 + 0.2 * progress)
        .animation(.spring(duration: 0.25), value: armed)
    }
}

extension View {
    func songsPullToFlip(song: Song?) -> some View {
        modifier(SongsPullToFlip(song: song))
    }

    /// A swipe in from the left or right edge of the screen turns the page to the record, which comes in from that
    /// edge. The left edge is left to the system's back swipe while a folder is open. Without a loaded song, neither
    /// edge turns the page.
    func songsEdgeSwipes(left: Bool, enabled: Bool) -> some View {
        modifier(SongsEdgeSwipes(left: left, enabled: enabled))
    }
}

private struct SongsEdgeSwipes: ViewModifier {
    let left: Bool
    let enabled: Bool
    @Environment(\.turnPage) private var turnPage

    func body(content: Content) -> some View {
        content
            .gesture(SongsEdgePan(edge: .right, enabled: enabled) { turnPage(.left) })
            .gesture(SongsEdgePan(edge: .left, enabled: enabled && left) { turnPage(.right) })
    }
}

/// UIKit's swipe from an edge of the screen, which starts only at the edge and lets the list scroll under it. The
/// page turns as soon as the finger has moved a little, or on a quick flick.
private struct SongsEdgePan: UIGestureRecognizerRepresentable {
    let edge: UIRectEdge
    var enabled = true
    let turn: () -> Void

    static let distance: CGFloat = 36
    static let speed: CGFloat = 450

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let recognizer = UIScreenEdgePanGestureRecognizer()
        recognizer.edges = edge
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIScreenEdgePanGestureRecognizer, context: Context) {
        recognizer.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIScreenEdgePanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            context.coordinator.turned = false
        case .changed, .ended:
            guard !context.coordinator.turned else { return }
            // Positive for a finger that moves away from its edge.
            let away: CGFloat = edge == .left ? 1 : -1
            let moved = recognizer.translation(in: recognizer.view).x * away
            let speed = recognizer.velocity(in: recognizer.view).x * away
            if moved > Self.distance || (moved > 8 && speed > Self.speed) {
                context.coordinator.turned = true
                turn()
            }
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var turned = false

        func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }
    }
}

/// The pill at the bottom of the songs face: Removed with Undo, Album queued, Saved in Recordings with Play.
struct SongsToastView: View {
    let state: SongsState

    var body: some View {
        ZStack {
            if let toast = state.toast {
                HStack(spacing: 14) {
                    Text(toast.text)
                        .font(Theme.font(15, .semibold))
                        .foregroundStyle(Theme.ink)
                        .accessibilityIdentifier("toast")
                    if let label = toast.actionLabel {
                        Button(label) { state.runToastAction() }
                            .font(Theme.font(15, .bold))
                            .foregroundStyle(Theme.honeyText)
                            .buttonStyle(.plain)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
                .padding(.horizontal, 20)
                .frame(height: 48)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, 10)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(toast.id)
            }
        }
        .animation(.spring(duration: 0.35), value: state.toast?.id)
    }
}
