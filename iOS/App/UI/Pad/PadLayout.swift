import SwiftUI

/// How a wide window lays out Now Playing: an iPad's full screen, a wide Split View half or a large Stage Manager
/// window. The layout follows the window's size and size classes, never the model of the device, so a narrow window
/// (Slide Over, a narrow Split View, a small Stage Manager window) keeps the iPhone's layout.
///
/// A window taller than wide keeps the iPhone's Now Playing, as wide as the room allows, with a rail of albums or
/// lyrics floating on one side (`PadRail`). A window wider than tall shows the lyrics beside the record, the transport
/// under the record and the tempo and instruments under the lyrics (`PadSideStage`). The songs are a page turn away
/// in both, as on an iPhone.
struct PadMode: Equatable {
    /// Taller than wide, or as tall as wide.
    var upright: Bool

    /// The narrowest window with room for Now Playing beside a rail, or for the lyrics beside the record: an iPad mini
    /// held upright is 744 points wide.
    static let minimumWidth: CGFloat = 680

    init?(size: CGSize, horizontal: UserInterfaceSizeClass?, vertical: UserInterfaceSizeClass?) {
        guard horizontal == .regular, vertical == .regular, size.width >= Self.minimumWidth else { return nil }
        upright = size.height >= size.width
    }
}

extension EnvironmentValues {
    /// Now Playing's wide layout, or nil for the iPhone's.
    @Entry var padPlayer: PadPlayer?
    /// Sideways, whether Tempo and Instruments sit side by side in the card under the lyrics; elsewhere the dock's
    /// width picks it.
    @Entry var padToolsRow: Bool?
}

extension SongsState {
    /// The songs face's state, which outlives the face: the songs face is made again when the window changes size, and
    /// the rail beside Now Playing plays and opens the same albums and folders.
    static var kept: SongsState?

    /// The kept state, or a new one that is kept from now on. The songs face sets it up when it first shows.
    static func shared(model: AppModel) -> SongsState {
        if let kept { return kept }
        let state = SongsState(model: model)
        kept = state
        return state
    }
}
