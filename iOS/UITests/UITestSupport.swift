import XCTest

extension XCUIApplication {
    /// The app with the mocks and `arguments`. UI tests turn its animations off with `--no-animations`, unless a test
    /// passes `--animations` because it checks an animation itself.
    static func mock(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--mock"] + arguments + (arguments.contains("--animations") ? [] : ["--no-animations"])
        return app
    }
}

extension XCUIElement {
    /// Waits until the element exists, and says whether it does. XCTest's `waitForExistence(timeout:)` checks once a
    /// second, the first time a second after the call, so it costs a second even for an element that is already on
    /// screen. This checks at once and then four times a second.
    func appears(within timeout: TimeInterval) -> Bool {
        poll(timeout) { self.exists }
    }

    /// Waits until the element is gone, and says whether it is, checking as often as `appears(within:)`.
    func disappears(within timeout: TimeInterval) -> Bool {
        poll(timeout) { !self.exists }
    }

    /// The element is on screen and takes a touch. Its frame is read from a snapshot, which says nil for an element
    /// that went away since the last query, where `frame` would fail the test. An element without a frame, like one
    /// in the middle of a page turn, has no point to tap, and asking whether it is hittable would fail the test too.
    var takesTouch: Bool {
        guard let snapshot = try? snapshot(), snapshot.frame.height > 1 else { return false }
        return isHittable
    }
}

/// Checks a condition at once and then four times a second, until it holds or the time runs out, and says whether it
/// held. Each check of an element asks the app for a snapshot of its views on the main thread, so checking more often
/// keeps the app too busy to show what the test waits for.
func poll(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while true {
        if condition() { return true }
        if Date() >= deadline { return false }
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    }
}
