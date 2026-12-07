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

/// The one screen: the player face, which turns over to the songs face like a page.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var downward = false

    var body: some View {
        // The page turns half a turn around its horizontal middle; the sign picks the edge that comes towards the eye.
        let angle = model.face == .player ? 0.0 : (downward ? 180.0 : -180.0)
        ZStack {
            Theme.background.ignoresSafeArea()
            PlayerFace()
                .modifier(PageSide(angle: angle, back: false))
            SongsFace()
                .modifier(PageSide(angle: angle, back: true))
        }
        .environment(\.turnPage, TurnPageAction { direction in
            downward = direction == .down
            model.face = model.face == .player ? .songs : .player
        })
        .animation(.spring(duration: 0.55, bounce: 0.12), value: model.face)
        .onChange(of: model.face) { Haptics.flip() }
    }
}

/// One side of the page. The whole page turns, and each side shows only while it faces the eye, so the turn reads as
/// one sheet with a face on each side rather than two views fading.
private struct PageSide: ViewModifier, Animatable {
    var angle: Double
    let back: Bool

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        let shown = back ? abs(angle) > 90 : abs(angle) <= 90
        let turn = back ? angle - (angle >= 0 ? 180 : -180) : angle
        content
            .rotation3DEffect(.degrees(turn), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
    }
}
