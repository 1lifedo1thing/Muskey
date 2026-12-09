import SwiftUI

/// UI tests launch the mock app with `--no-animations`. Page turns, sheets and the glass controls then change at once,
/// so a test neither waits out an animation nor waits for XCTest to see the app idle after it. Gestures, scrolling,
/// the sleeve flow's own motion and the timelines that draw the record and the waveform keep running, since they are
/// what the tests check. Only mock launches read the flag, and a test that checks an animation itself launches without
/// it.
///
/// UIKit's own animations stay on: without them, a tap beside an open menu closes the menu and also lands on the view
/// under it, which no one sees with animations on.
enum TestAnimations {
    static let off: Bool = {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--mock") && arguments.contains("--no-animations")
    }()
}

extension View {
    /// Drops the animation of every change in this view while UI tests turn animations off. Each sheet gets it too,
    /// since a sheet's content is a hierarchy of its own.
    func testAnimationsOff() -> some View {
        transaction { transaction in
            guard TestAnimations.off else { return }
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }
}
