import Foundation

/// Which songs go in an artist's Singles and Live instead of an album of their own.
///
/// A song that a link downloaded comes without a track number, and often with an album that holds only that song. A
/// song like that whose album has fewer than `albumSize` songs in the library, or that has no album at all, goes in
/// Singles, or in Live when its title or its album says it was played live. Once four songs of one album are in the
/// library, they show as that album again. Songs with track numbers keep their album however few they are, so a
/// short EP or a single that came from a whole download stays as it is, and so do folders of files without tags.
enum AlbumShelves {
    /// The fewest songs of an album that show as the album: more than three.
    static let albumSize = 4

    /// The id of an artist's Singles or Live, which no album of the tags can have.
    static func id(artist: String, shelf: AlbumShelf) -> String {
        "\(artist.lowercased())\u{1F}\u{1E}\(shelf.rawValue)"
    }

    /// The shelf of each song that goes in one, by song id.
    static func shelves(of songs: [Song]) -> [String: AlbumShelf] {
        var sizes: [String: Int] = [:]
        for song in songs where song.untagged != true && !song.albumless { sizes[song.albumID, default: 0] += 1 }
        var shelves: [String: AlbumShelf] = [:]
        for song in songs where song.untagged != true && song.trackNumber == 0 {
            let albumless = song.albumless
            guard albumless || sizes[song.albumID, default: 0] < albumSize else { continue }
            let live = isLive(song.title) || (!albumless && isLive(song.album))
            shelves[song.id] = live ? .live : .singles
        }
        return shelves
    }

    // MARK: Live

    /// A title or an album name that says it was played live: `Song (Live)`, `Song [Live at Wembley]`,
    /// `Song - Live from Paris`, `Live at Leeds`, `Song (Unplugged At CBC)`, `Full Concert`, an album named `Live`.
    /// "Live" as a word of a title, as in `Live Forever`, `Oasis - Live Forever` or `Live in the Moment`, doesn't count.
    static func isLive(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return livePatterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    private static let livePatterns: [NSRegularExpression] = [
        // In brackets: (Live), [Live X Tour], (Live, la TEDx Bucharest), (Unplugged At CBC), (Tiny Desk Concert).
        #"[\(\[][^\)\]]*\b(live|concert|unplugged)\b[^\)\]]*[\)\]]"#,
        // After a dash, as Spotify names live versions: `Song - Live`, `Song - Live at Wembley`, `Song - Live 2003`.
        #"\s[-–—]\s*(live|unplugged)(\s*$|\s*[,(\[]|\s+(at|from|in|on|@|version|session|acoustic|recording)\b|\s+\d)"#,
        // A phrase anywhere: `Live at Leeds`, `Live from Amsterdam`, `Live @ DWMT`, `MTV Unplugged`.
        #"\blive\s+(at|from|@)\s"#,
        #"\b(live session|live concert|full concert|in concert|tiny desk|mtv unplugged)\b"#,
        // An album named only that.
        #"^\s*(live|unplugged)\s*$"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
}
