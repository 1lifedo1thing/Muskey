import SwiftUI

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
}

/// The pill at the bottom of the songs face: Hidden with Undo, Album queued, Saved in Recordings with Play.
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
