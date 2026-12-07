import ActivityKit
import Foundation

/// The Live Activity that shows the current lyrics line in the CarPlay Dashboard. It starts when CarPlay connects
/// and ends when it disconnects, so it never shows lyrics on the Lock Screen outside the car.
struct LiveLyricsAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var line: String
        var next: String
        /// Key shift label, like "+2", empty at 0.
        var shift: String
        var playing: Bool
    }

    var title: String
    var artist: String
}
