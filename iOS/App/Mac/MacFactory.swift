import Foundation

extension LiveServices {
    /// The Mac link. It runs while the app launches, since the background sync can only be registered then.
    static func mac() -> MacService? {
        MacLink.registerBackgroundSync()
        MacSelfTest.startIfAsked()
        return MacLink.shared
    }
}
