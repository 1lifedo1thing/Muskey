import SwiftUI

/// Which way a slide turns the page: up lifts the bottom edge over the top, down the top edge over the bottom.
enum PageTurn { case up, down }

/// Turns the page over in the direction of the slide that asked for it. Faces that don't know the direction set
/// `model.face` and the page turns the way it turned last.
struct TurnPageAction {
    var turn: (PageTurn) -> Void
    func callAsFunction(_ direction: PageTurn) { turn(direction) }
}

extension EnvironmentValues {
    @Entry var turnPage = TurnPageAction { _ in }
}

/// The one screen: the player face, which turns over to the songs face like a page, in the style that the Page turn
/// setting picks.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var downward = false
    @State private var height: CGFloat = 874

    var body: some View {
        let style = model.settings.pageTurn
        // 0 while the player is up, 1 while the songs are up; the spring moves it between the two.
        let progress = Self.frozenProgress ?? (model.face == .player ? 0.0 : 1.0)
        ZStack {
            Theme.background.ignoresSafeArea()
            PlayerFace()
                .modifier(PageSide(progress: progress, back: false, target: model.face == .player, downward: downward, style: style, height: height))
            SongsFace()
                .modifier(PageSide(progress: progress, back: true, target: model.face == .songs, downward: downward, style: style, height: height))
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .environment(\.turnPage, TurnPageAction { direction in
            downward = direction == .down
            model.face = model.face == .player ? .songs : .player
        })
        .animation(style.animation, value: model.face)
        .onChange(of: model.face) { Haptics.flip() }
    }
}

extension RootView {
    /// A turn held at one point for screenshots: `--turn-progress=0.4` (mock launches only).
    static let frozenProgress: Double? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--mock") else { return nil }
        return arguments.first { $0.hasPrefix("--turn-progress=") }.flatMap { Double($0.dropFirst(16)) }
    }()
}

extension PageTurnStyle {
    /// Fast springs without a bounce: the page settles in a quarter of a second or so and never wobbles.
    var animation: Animation {
        let duration: Double = switch self {
        case .slide: 0.3
        case .tilt: 0.28
        case .zoom: 0.24
        case .flip: 0.34
        }
        return .spring(duration: duration * Self.slowdown, bounce: 0)
    }

    /// Screenshots of a turn halfway through slow it down with `--slow-turn` (mock launches only).
    private static let slowdown: Double = {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--mock") && arguments.contains("--slow-turn") ? 20 : 1
    }()
}

/// One side of the page, placed by how far the turn went. The side that is coming up is drawn over the other.
private struct PageSide: ViewModifier, Animatable {
    var progress: Double
    let back: Bool
    /// This side is the one that the turn brings up.
    let target: Bool
    let downward: Bool
    let style: PageTurnStyle
    let height: CGFloat

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    /// Where this side is: 0 while it is up, 1 once it is gone.
    private var hidden: Double { back ? 1 - progress : progress }

    func body(content: Content) -> some View {
        let look = self.look
        let shown = style == .flip ? look.flipShown : hidden < 0.5
        content
            .rotation3DEffect(.degrees(look.rotation), axis: (x: 1, y: 0, z: 0), perspective: look.perspective)
            .scaleEffect(look.scale)
            .offset(y: look.offset * height)
            .opacity(look.opacity)
            // The turn is drawn frame by frame from `progress`. Without this, the UIKit views inside a face (the song
            // list, the navigation stack) get the turn's animation as well and jump to where the turn ends, so the
            // list sat in place over the record while the face's background was still sliding in.
            .transaction { $0.animation = nil }
            .zIndex(target ? 1 : 0)
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
    }

    private struct Look {
        var rotation = 0.0
        var perspective = 0.3
        var scale = 1.0
        /// In heights of the screen.
        var offset = 0.0
        var opacity = 1.0
        var flipShown = true
    }

    private var look: Look {
        let h = hidden
        // The way the content moves: up for a turn up, down for a turn down.
        let way = downward ? 1.0 : -1.0
        var look = Look()
        switch style {
        case .slide:
            // The new side slides in over the old one, which drifts a little the same way and dims.
            if target {
                look.offset = -way * h
            } else {
                look.offset = way * h * 0.25
                look.scale = 1 - 0.05 * h
                look.opacity = h > 0.995 ? 0 : 1 - 0.6 * h
            }
        case .tilt:
            // Both sides tip a little around the middle of the screen and cross over.
            look.perspective = 0.5
            look.rotation = (target ? -way : way) * 16 * h
            look.offset = (target ? -way : way) * 0.08 * h
            look.scale = 1 - 0.04 * h
            look.opacity = target ? 1 - h : max(0, 1 - 1.6 * h)
        case .zoom:
            // The old side grows past the eye and fades while the new one settles into place from a little smaller.
            look.scale = target ? 1 - 0.06 * h : 1 + 0.06 * h
            look.opacity = target ? 1 - h : max(0, 1 - 1.4 * h)
        case .flip:
            // The whole page turns half a turn around its horizontal middle, as before but faster and flatter.
            let angle = progress * (downward ? 180 : -180)
            look.flipShown = back ? abs(angle) > 90 : abs(angle) <= 90
            look.rotation = back ? angle - (angle >= 0 ? 180 : -180) : angle
            look.perspective = 0.25
            look.opacity = look.flipShown ? 1 : 0
        }
        return look
    }
}
