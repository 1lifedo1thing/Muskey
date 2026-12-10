import SwiftUI

/// Which way a slide turns the page, as the way the faces move: up lifts the bottom edge over the top, down the top
/// edge over the bottom, and left or right turn it sideways, after a swipe from an edge of the screen.
enum PageTurn {
    case up, down, left, right

    var sideways: Bool { self == .left || self == .right }
    /// +1 for a turn down or right, −1 for a turn up or left.
    var way: Double { self == .down || self == .right ? 1 : -1 }
}

/// Turns the page over in the direction of the slide that asked for it. Faces that don't know the direction set
/// `model.face` and the page turns the way it turned last.
struct TurnPageAction {
    var turn: (PageTurn) -> Void
    func callAsFunction(_ direction: PageTurn) { turn(direction) }
}

extension EnvironmentValues {
    @Entry var turnPage = TurnPageAction { _ in }
    /// The other face covers this one: the page turned away from it and settled. Animations that only show on this
    /// face, such as a spinning record or the waveform, stop until the page turns back.
    @Entry var pageCovered = false
}

/// The one screen: the player face, which turns over to the songs face like a page, in the style that the Page turn
/// setting picks.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var direction = RootView.frozenDirection ?? .up
    @State private var size = CGSize(width: 402, height: 874)
    /// The screen's safe area, measured where nothing moves and given to both faces as padding (see `FaceHost`).
    @State private var insets = EdgeInsets()
    /// The search bar's keyboard is up. Each face's own host keeps the keyboard's part of the safe area.
    @State private var keyboardUp = false
    /// The face that the page settled on, set once the turn's spring has settled. A face is covered while the page
    /// shows the other face and has settled there, so the face that comes up animates from the turn's first frame
    /// without another update of both faces when the turn starts.
    @State private var settled: Face?
    @State private var settle: Task<Void, Never>?
    /// An iPad's wide window, which can show the songs beside Now Playing (PadLayout).
    @State private var pad = PadMode.atLaunch

    var body: some View {
        Group {
            if let pad, pad.columns {
                PadColumns(mode: pad)
            } else {
                pages
            }
        }
        .padMode($pad)
        // Record on the songs face opens the recording screen over both faces, in either layout of an iPad's window,
        // and stays open while the window changes from one to the other.
        .fullScreenCover(isPresented: Binding(get: { model.recordingScreen && model.studio != nil },
                                              set: { if !$0 { model.recordingScreen = false } })) {
            if let studio = model.studio {
                RecordingScreen(studio: studio)
                    .environment(model)
                    .testAnimationsOff()
            }
        }
        .task { await RecordingHooks.apply(model) }
    }

    /// The player and the songs on the two sides of a page that turns.
    @ViewBuilder private var pages: some View {
        let style = model.settings.pageTurn
        // 0 while the player is up, 1 while the songs are up; the spring moves it between the two.
        let progress = Self.frozenProgress ?? (model.face == .player ? 0.0 : 1.0)
        let turnPage = TurnPageAction { turn in
            // Without a loaded song the record would be empty, so the songs stay up.
            if model.face == .songs, model.player.song == nil { return }
            direction = turn
            model.face = model.face == .player ? .songs : .player
        }
        ZStack {
            Theme.background.ignoresSafeArea()
            ZStack {
                // Each face is drawn over its own background in this view, so the turn moves a view of this one
                // rather than the face's UIKit view, which stopped short of the end and jumped there a moment later.
                FaceHost(content: face(PlayerFace(), turnPage: turnPage, shown: model.face == .player,
                                       covered: model.face == .songs && settled == .songs),
                         name: "player")
                    .background(Theme.background)
                    .modifier(PageSide(progress: progress, back: false, target: model.face == .player, direction: direction, style: style, size: size))
                FaceHost(content: face(SongsFace(), turnPage: turnPage, shown: model.face == .songs,
                                       covered: model.face == .player && settled == .player, keyboard: keyboardUp),
                         name: "songs")
                    .background(Theme.background)
                    .modifier(PageSide(progress: progress, back: true, target: model.face == .songs, direction: direction, style: style, size: size))
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .ignoresSafeArea()
        }
        // The keyboard's part is left out, since each face's own host keeps it. A view that reaches under the keyboard
        // still counts the keyboard in its safe area, and the faces got it twice: the search bar rose by the height of
        // the keyboard above it. A bottom inset taller than the home indicator's is the keyboard's, and the bottom
        // inset from before it stays, so the player face doesn't move while the keyboard goes down during a turn.
        .background {
            Color.clear
                .ignoresSafeArea(.keyboard)
                .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { new in
                    keyboardUp = new.bottom > 40
                    insets = EdgeInsets(top: new.top, leading: new.leading, bottom: keyboardUp ? insets.bottom : new.bottom,
                                        trailing: new.trailing)
                }
        }
        .animation(style.animation, value: model.face)
        .overlay(alignment: .topTrailing) { TurnMeterProbe() }
        .onChange(of: model.face) { _, face in
            TurnFrameRate.shared.hold(for: style.duration + 0.15)
            TurnMeter.shared.begin(duration: style.duration, to: face == .player ? "player"
                : model.settings.albumView.cabinet(for: model.settings.songsAlbums) ? "cabinet" : "grid")
            // Turned back before the last turn settled: the face that leaves is still on screen.
            if settled == face { settled = nil }
            settle?.cancel()
            settle = Task {
                try? await Task.sleep(for: .seconds(style.duration + 0.15))
                guard !Task.isCancelled else { return }
                settled = face
            }
            Haptics.flip()
            // The songs face turns to landscape and the player doesn't, so a turn to the player stands the screen up.
            OrientationLock.update()
        }
        .onChange(of: model.recordingScreen) { OrientationLock.update() }
        .onAppear {
            OrientationLock.update()
            // A turn held for a screenshot shows both faces.
            if Self.frozenProgress == nil { settled = model.face }
        }
        .task { await TurnMeter.loop(model) }
    }

    /// What a face needs from the root, which its own host doesn't pass on.
    /// `shown` is the face that the page shows, or turns to. `PageSide` hides the other face from VoiceOver and from
    /// touches, but its modifiers stop at the face's hosting controller: the face that turned away kept its buttons, a
    /// little smaller and lower behind the other face, where the UI tests and VoiceOver still found them. Inside the
    /// host, the same modifiers reach every view of the face.
    /// While the keyboard is up, its part of the safe area starts at the bottom of the screen and covers the home
    /// indicator's, so the songs face leaves the bottom inset out.
    private func face(_ content: some View, turnPage: TurnPageAction, shown: Bool, covered: Bool, keyboard: Bool = false) -> some View {
        content
            .safeAreaPadding(keyboard ? EdgeInsets(top: insets.top, leading: insets.leading, bottom: 0, trailing: insets.trailing) : insets)
            .environment(model)
            .environment(\.turnPage, turnPage)
            .environment(\.pageCovered, covered)
            .testAnimationsOff()
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
    }
}

/// A face in a hosting controller of its own, which leaves out the screen's safe area: the root gives it as padding
/// instead. SwiftUI works out a view's safe area from where the view is drawn, even under `ignoresSafeArea`, so a face
/// that the turn had moved saw a different safe area at each frame and laid itself out again once the turn ended. The
/// dock and the riffle's covers jumped into place. The keyboard's part stays, since only the songs face shows one, and
/// never during a turn.
private struct FaceHost<Content: View>: UIViewControllerRepresentable {
    let content: Content
    /// For the turn meter's counts.
    let name: String

    func makeUIViewController(context: Context) -> UIHostingController<Content> {
        let host = TurnMeter.counting ? CountedHost(rootView: content, name: name) : UIHostingController(rootView: content)
        host.safeAreaRegions = .keyboard
        host.view.backgroundColor = .clear
        return host
    }

    func updateUIViewController(_ host: UIHostingController<Content>, context: Context) {
        host.rootView = content
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: UIHostingController<Content>, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

/// A face's host that counts its layouts for the turn meter (`--turn-meter` only).
private final class CountedHost<Content: View>: UIHostingController<Content> {
    private var name = ""

    convenience init(rootView: Content, name: String) {
        self.init(rootView: rootView)
        self.name = name
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        TurnMeter.shared.note(name + "Layout")
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        TurnMeter.shared.note(name + "Safe")
    }
}

extension RootView {
    /// A turn held at one point for screenshots: `--turn-progress=0.4` (mock launches only).
    static let frozenProgress: Double? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--mock") else { return nil }
        return arguments.first { $0.hasPrefix("--turn-progress=") }.flatMap { Double($0.dropFirst(16)) }
    }()

    /// The way that held turn goes: `--turn=left|right|down` (mock launches only).
    static let frozenDirection: PageTurn? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--mock") else { return nil }
        return switch arguments.first(where: { $0.hasPrefix("--turn=") })?.dropFirst(7) {
        case "left": .left
        case "right": .right
        case "down": .down
        default: nil
        }
    }()
}

extension PageTurnStyle {
    /// Fast springs without a bounce: the page settles in a quarter of a second or so and never wobbles.
    var animation: Animation {
        .spring(duration: duration, bounce: 0)
    }

    var duration: Double {
        let duration: Double = switch self {
        case .slide: 0.3
        case .tilt: 0.28
        case .zoom: 0.24
        case .flip: 0.34
        }
        return duration * Self.slowdown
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
    let direction: PageTurn
    let style: PageTurnStyle
    let size: CGSize

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    /// Where this side is: 0 while it is up, 1 once it is gone.
    private var hidden: Double { back ? 1 - progress : progress }

    func body(content: Content) -> some View {
        let look = self.look
        let shown = style == .flip ? look.flipShown : hidden < 0.5
        let _ = back ? () : TurnMeter.shared.step(progress)
        let sideways = direction.sideways
        content
            .rotation3DEffect(.degrees(look.rotation), axis: sideways ? (x: 0, y: 1, z: 0) : (x: 1, y: 0, z: 0), perspective: look.perspective)
            .scaleEffect(look.scale)
            .offset(x: sideways ? look.offset * size.width : 0, y: sideways ? 0 : look.offset * size.height)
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
        /// In heights of the screen, or widths for a turn sideways.
        var offset = 0.0
        var opacity = 1.0
        var flipShown = true
    }

    private var look: Look {
        let h = hidden
        // The way the content moves: up for a turn up, down for a turn down, and the same sideways.
        let way = direction.way
        // Around the vertical axis, a positive angle turns the right edge towards the eye, the opposite of the way that
        // a positive angle around the horizontal axis turns the bottom edge, so a turn sideways tips the other way.
        let tip = direction.sideways ? -1.0 : 1.0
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
            look.rotation = tip * (target ? -way : way) * 16 * h
            look.offset = (target ? -way : way) * 0.08 * h
            look.scale = 1 - 0.04 * h
            look.opacity = target ? 1 - h : max(0, 1 - 1.6 * h)
        case .zoom:
            // The old side grows past the eye and fades while the new one settles into place from a little smaller.
            look.scale = target ? 1 - 0.06 * h : 1 + 0.06 * h
            look.opacity = target ? 1 - h : max(0, 1 - 1.4 * h)
        case .flip:
            // The whole page turns half a turn around its horizontal middle, as before but faster and flatter.
            let angle = tip * progress * (way > 0 ? 180 : -180)
            look.flipShown = back ? abs(angle) > 90 : abs(angle) <= 90
            look.rotation = back ? angle - (angle >= 0 ? 180 : -180) : angle
            look.perspective = 0.25
            look.opacity = look.flipShown ? 1 : 0
        }
        return look
    }
}

extension View {
    /// A swipe in from the left or right edge of the screen turns the page, and the other face comes in from that edge.
    /// Without `left`, the left edge stays free for the system's back swipe. With a `band`, only a swipe that starts
    /// within that many points of the edge turns the page, so controls that come close to the edge keep their swipes.
    func edgePageTurns(left: Bool = true, enabled: Bool, band: CGFloat? = nil) -> some View {
        modifier(EdgePageTurns(left: left, enabled: enabled, band: band))
    }
}

private struct EdgePageTurns: ViewModifier {
    let left: Bool
    let enabled: Bool
    let band: CGFloat?
    @Environment(\.turnPage) private var turnPage

    func body(content: Content) -> some View {
        content
            .gesture(ScreenEdgePan(edge: .right, enabled: enabled, band: band) { turnPage(.left) })
            .gesture(ScreenEdgePan(edge: .left, enabled: enabled && left, band: band) { turnPage(.right) })
    }
}

/// UIKit's swipe from an edge of the screen, which starts only at the edge and lets a list scroll under it. The page
/// turns as soon as the finger has moved a little, or on a quick flick.
private struct ScreenEdgePan: UIGestureRecognizerRepresentable {
    let edge: UIRectEdge
    var enabled = true
    var band: CGFloat?
    let turn: () -> Void

    static let distance: CGFloat = 36
    static let speed: CGFloat = 450

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(edge: edge, band: band) }

    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let recognizer = UIScreenEdgePanGestureRecognizer()
        recognizer.edges = edge
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIScreenEdgePanGestureRecognizer, context: Context) {
        recognizer.isEnabled = enabled
        context.coordinator.band = band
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
        let edge: UIRectEdge
        var band: CGFloat?
        var turned = false

        init(edge: UIRectEdge, band: CGFloat?) {
            self.edge = edge
            self.band = band
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let band, let window = recognizer.view?.window else { return true }
            let x = touch.location(in: window).x
            return edge == .left ? x <= band : x >= window.bounds.width - band
        }
    }
}
