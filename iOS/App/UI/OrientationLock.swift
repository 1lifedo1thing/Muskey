import SwiftUI
import UIKit

/// Which ways the screen may turn. The songs face turns to landscape while nothing covers it; the player face, the
/// recording screen and pairing stay upright, and a page turn to the player turns the screen back upright. An iPad
/// turns every way on every screen.
@MainActor
enum OrientationLock {
    /// Screens over the songs face that keep it upright while they show, by name.
    private static var holds: Set<String> = []
    private(set) static var mask: UIInterfaceOrientationMask = UIDevice.current.userInterfaceIdiom == .pad ? .all : .portrait

    static func hold(_ name: String) {
        holds.insert(name)
        update()
    }

    static func release(_ name: String) {
        holds.remove(name)
        update()
    }

    /// The interface orientation that matches how the iPhone is held, while it is held sideways. The device's
    /// landscape left is the interface's landscape right.
    private static var heldSideways: UIInterfaceOrientationMask? {
        switch UIDevice.current.orientation {
        case .landscapeLeft: .landscapeRight
        case .landscapeRight: .landscapeLeft
        default: nil
        }
    }

    /// Asks iOS again which ways the screen may turn, after the face, the recording screen or a hold changed.
    static func update() {
        // An iPad's window turns every way and can be any size, so each layout follows the window instead.
        if UIDevice.current.userInterfaceIdiom == .pad {
            mask = .all
            return
        }
        let songs = AppModel.shared.map { $0.face == .songs && !$0.recordingScreen } ?? false
        let new: UIInterfaceOrientationMask = songs && holds.isEmpty ? [.portrait, .landscapeLeft, .landscapeRight] : .portrait
        guard new != mask else { return }
        mask = new
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes where scene.session.role == .windowApplication {
            for window in scene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            let sideways = scene.effectiveGeometry.interfaceOrientation.isLandscape
            if new == .portrait, sideways {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
            } else if new != .portrait, !sideways, let held = heldSideways {
                // Back on the songs with the iPhone still held sideways, which doesn't rotate the screen until it moves.
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: held))
            }
        }
    }
}
