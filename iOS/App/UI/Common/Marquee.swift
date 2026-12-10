import SwiftUI

/// One line of text that scrolls sideways when it is wider than its place, so that a long title, artist or album can
/// be read whole. It rests at its start for a moment, then scrolls at a steady reading speed until a second copy that
/// follows it reaches the start, and rests again. Text that fits stays still. With Reduce Motion on, nothing scrolls
/// and the text is cut at its end as before.
///
/// The text is laid out as one line cut at its end, so a marquee takes the same place as the text did. The scrolling
/// copies are drawn over it, and VoiceOver reads the text once.
struct Marquee<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The width of the text on one line, and the width of its place.
    @State private var natural: CGFloat = 0
    @State private var box: CGFloat = 0

    var body: some View {
        let scrolls = !reduceMotion && box > 0 && natural > box + 0.5
        content
            .lineLimit(1)
            .truncationMode(.tail)
            .opacity(scrolls ? 0 : 1)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { box = $0 }
            .background(alignment: .leading) {
                content
                    .lineLimit(1)
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { natural = $0 }
            }
            .overlay(alignment: .leading) {
                if scrolls {
                    MarqueeScroll(width: box, textWidth: natural, content: content)
                        // A text that changed length starts over from its start.
                        .id(natural)
                }
            }
            .accessibilityRepresentation { content }
    }
}

/// The scrolling text and the copy that follows it, clipped to the place of the text.
///
/// Each scroll is one linear SwiftUI animation of the offset, started after the rest, so nothing is drawn while the
/// text rests, and a list with several long titles costs nothing between their scrolls. A TimelineView would run the
/// body on every frame, also during the rests and during a page turn.
private struct MarqueeScroll<Content: View>: View {
    let width: CGFloat
    let textWidth: CGFloat
    let content: Content
    /// How far the text has moved, and how far the leading edge has faded in.
    @State private var moved: CGFloat = 0
    @State private var leading: Double = 0

    /// The space between the text and the copy that follows it.
    private static var gap: CGFloat { 40 }
    /// Points per second: slow enough to read while it moves.
    private static var speed: CGFloat { 32 }
    /// How long it rests at its start before each scroll.
    private static var rest: TimeInterval { 2.5 }
    /// How wide the edges are where the text fades in and out.
    private static var fade: CGFloat { 16 }

    /// How far the text moves in one scroll.
    private var length: CGFloat { textWidth + Self.gap }

    var body: some View {
        Color.clear
            .frame(width: width)
            .overlay(alignment: .leading) {
                HStack(spacing: Self.gap) {
                    content
                    content
                }
                .lineLimit(1)
                .fixedSize()
                .offset(x: -moved)
            }
            .clipped()
            .mask { edges }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task { await scroll() }
    }

    /// Rests, scrolls one length, and jumps back to the start, where the copy was, so the jump can't be seen. The
    /// leading edge fades in as the text leaves its start and goes away as the copy reaches it. The loop ends when the
    /// line goes away or its text changes.
    private func scroll() async {
        let duration = Double(length / Self.speed)
        let edge = Double(Self.fade / Self.speed)
        var instant = Transaction()
        instant.disablesAnimations = true
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(Self.rest))
            guard !Task.isCancelled else { return }
            withAnimation(.linear(duration: edge)) { leading = 1 }
            withAnimation(.linear(duration: duration)) { moved = length }
            try? await Task.sleep(for: .seconds(duration - edge))
            guard !Task.isCancelled else { return }
            withAnimation(.linear(duration: edge)) { leading = 0 }
            try? await Task.sleep(for: .seconds(edge))
            guard !Task.isCancelled else { return }
            withTransaction(instant) { moved = 0 }
        }
    }

    /// The text fades out at the trailing edge, and at the leading edge only while it scrolls.
    private var edges: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                .overlay { Color.black.opacity(1 - leading) }
                .frame(width: Self.fade)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: Self.fade)
        }
    }
}
