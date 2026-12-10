import SwiftUI

/// How a wide window lays out the two faces: an iPad's full screen, a wide Split View half or a large Stage Manager
/// window. The layout follows the window's width and size classes, never the model of the device, so a narrow window
/// (Slide Over, a narrow Split View, a small Stage Manager window) keeps the iPhone's layout.
///
/// From 680 points, Now Playing shows the lyrics or the tracks beside the record (`PadPlayer`). From 1100 points the
/// songs stay in a column beside Now Playing (`PadColumns`), where the iPhone turns the page to them.
struct PadMode: Equatable {
    /// The width of the songs' column beside Now Playing, or nil while the page turns between the two.
    var songsWidth: CGFloat?

    var columns: Bool { songsWidth != nil }

    /// The narrowest window with room for two columns of at least 300 points in Now Playing: an iPad mini held upright
    /// is 744 points wide.
    static let minimumWidth: CGFloat = 680
    /// The narrowest window that keeps the songs beside Now Playing: every iPad held sideways, from the iPad mini's
    /// 1133 points. A 13-inch iPad held upright (1032 points) turns the page, as the songs' column would leave Now
    /// Playing too narrow for the lyrics beside the record.
    static let columnsWidth: CGFloat = 1100

    /// The layout of the window that the app opens in, read from its scene before the window is laid out, so that a
    /// window that opens wide doesn't first make the faces of a page that turns.
    @MainActor static var atLaunch: PadMode? {
        let scene = UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first {
            $0.session.role == .windowApplication
        }
        guard let scene else { return nil }
        let traits = scene.traitCollection
        return PadMode(width: scene.effectiveGeometry.coordinateSpace.bounds.width,
                       horizontal: UserInterfaceSizeClass(traits.horizontalSizeClass),
                       vertical: UserInterfaceSizeClass(traits.verticalSizeClass))
    }

    init?(width: CGFloat, horizontal: UserInterfaceSizeClass?, vertical: UserInterfaceSizeClass?) {
        guard horizontal == .regular, vertical == .regular, width >= Self.minimumWidth else { return nil }
        // About as wide as an iPhone, which the songs face is made for.
        songsWidth = width >= Self.columnsWidth ? min(420, max(360, (width * 0.3).rounded())) : nil
    }
}

extension EnvironmentValues {
    /// The songs' column beside Now Playing, or nil while the page turns between the two.
    @Entry var padMode: PadMode?
    /// Now Playing's wide layout, or nil for the iPhone's.
    @Entry var padPlayer: PadPlayer?
}

/// The songs in a column on the left and Now Playing beside them, in a window wide enough for both. Both faces show
/// at once, so neither one covers the other, and the page doesn't turn: the edge swipes, the pull past the top of the
/// songs and the Songs button have nothing to do.
struct PadColumns: View {
    let mode: PadMode

    var body: some View {
        HStack(spacing: 0) {
            // The songs and the line beside them stay above Now Playing, so a record that a finger slides left goes under them.
            SongsFace()
                .frame(width: mode.songsWidth)
                .zIndex(1)
            Rectangle()
                .fill(Theme.cardLine)
                .frame(width: 1)
                .ignoresSafeArea()
                .zIndex(1)
            PlayerFace()
                // The search bar's keyboard covers the bottom of Now Playing and leaves it where it is.
                .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .background(Theme.background.ignoresSafeArea())
        .environment(\.padMode, mode)
        .testAnimationsOff()
    }
}

extension View {
    /// Reads the window's width and size classes into `mode`. While the songs show beside Now Playing, the songs face
    /// counts as the face that is up: it keeps asking the Mac what it plays, and a song that a tap plays (which turns
    /// the page on an iPhone) leaves it up. A window that gets too narrow for the columns turns the page to the player.
    func padMode(_ mode: Binding<PadMode?>) -> some View {
        modifier(PadModeReader(mode: mode))
    }
}

private struct PadModeReader: ViewModifier {
    @Binding var mode: PadMode?
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onChange(of: PadMode(width: width, horizontal: horizontal, vertical: vertical), initial: true) { old, new in
                mode = new
                if new?.columns == true, model.face != .songs {
                    model.face = .songs
                } else if old?.columns == true, new?.columns != true, model.player.song != nil {
                    model.face = .player
                }
            }
            .onChange(of: model.face) { _, face in
                if mode?.columns == true, face != .songs { model.face = .songs }
            }
    }
}

extension SongsState {
    /// The songs face is made again when the window switches between turning pages and columns, as when an iPad
    /// turns sideways, and keeps the open folder, the album and the search across. An iPhone makes it once.
    static var kept: SongsState?
}
