import Foundation

// Compiled into the Mac app, the `muskey` tool and the iPhone app, which all read the status of Add Album.

/// What `/api/album` answers about an album that is being added, and about one that was. `muskey --add --json`
/// prints the same fields.
struct AlbumStatus: Codable, Equatable, Sendable {
    var id: String
    var link: String
    var title: String?
    var artist: String?
    var done = false
    var error: String?
    /// Songs that are done: added, left out because the library has them, or failed.
    var completed = 0
    var total = 0
    /// The part done, from 0 to 1, once the songs are known.
    var progress: Double?
    var added = 0
    var skipped = 0
    var failed = 0
    /// The album went into the synced folder, which carries it to the iPhone. False when no folder syncs, and the
    /// album went into the Downloads folder.
    var synced = false
    /// The album's folder: its path inside the synced folder, like `Daft Punk/Homework`, or its name in Downloads.
    var folder: String?
    /// The titles of the songs that couldn't be downloaded or written, in the album's order.
    var failedSongs: [String]?
}
