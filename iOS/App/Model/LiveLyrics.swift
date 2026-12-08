import ActivityKit
import Foundation

/// The Live Activity that shows the current lyrics line in the CarPlay Dashboard. It starts when CarPlay connects
/// and ends when it disconnects, so it never shows lyrics on the Lock Screen outside the car.
struct LiveLyricsAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var line: String
        var next: String
        /// The lines after `next`, shown under it when the CarPlay Dashboard has room for them.
        var later: [String] = []
        /// Key shift label, like "+2", empty at 0.
        var shift: String
        var playing: Bool
        /// The song that plays now, shown before the first line and for songs without lyrics. The attributes only
        /// hold the song the activity started with, and the activity lasts the whole drive.
        var title: String = ""
        var artist: String = ""
    }

    var title: String
    var artist: String
}
