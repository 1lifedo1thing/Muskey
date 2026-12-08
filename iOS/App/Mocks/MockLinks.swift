import Foundation

/// What the mock Mac reads from a pasted link: a playlist or an album for a link that names one (`list=`,
/// `/playlist/`, `/album/`), and a song for any other link.
@MainActor
enum MockLinks {
    /// `--link-reading` keeps the Mac reading a link, for a screenshot of the loading row.
    static let holdsReading = ProcessInfo.processInfo.arguments.contains("--link-reading")

    static func details(for link: URL) -> MacWire.LinkDetails {
        let text = link.absoluteString
        let site = text.contains("spotify") ? "Spotify" : "YouTube"
        guard text.contains("list=") || text.contains("/playlist") || text.contains("/album") else {
            return MacWire.LinkDetails(kind: .song, site: site, title: "Lighthouse Keeper", artist: "Ferris Lane", duration: 213,
                                       cover: cover("Lighthouse Keeper"), link: text, uri: site == "Spotify" ? "spotify:track:mock" : nil)
        }
        let spotify = site == "Spotify"
        // A Spotify list ends with a song of the mock library, which plays from there instead of a download.
        let songs = spotify ? playlist + [("Salt and Cedar", "Ada Vale", 214)] : playlist
        let entries = songs.enumerated().map { index, song in
            MacWire.LinkDetails.Entry(title: song.title, artist: song.artist, duration: song.duration, cover: spotify ? nil : cover(song.title),
                                      link: "https://www.youtube.com/watch?v=mock\(index)", uri: spotify ? "spotify:track:mock\(index)" : nil)
        }
        return MacWire.LinkDetails(kind: .list, site: site, title: "Night Drive", artist: "Coastal Radio", cover: cover("Night Drive"),
                                   uri: spotify ? "spotify:playlist:mock" : nil, count: entries.count, entries: entries)
    }

    /// The title of the song that a mock link downloads as.
    static func title(for link: URL) -> String? {
        let text = link.absoluteString
        if let index = text.range(of: "v=mock").flatMap({ Int(text[$0.upperBound...]) }), playlist.indices.contains(index) {
            return playlist[index].title
        }
        return text.contains("list=") || text.contains("/playlist") || text.contains("/album") ? nil : "Lighthouse Keeper"
    }

    static let playlist: [(title: String, artist: String, duration: Double)] = [
        ("Slow Signal", "June Harlow", 201), ("Tail Lights", "The Overpass", 245), ("Midnight Static", "Ferris Lane", 188),
        ("Motorway Hymn", "Ola Brandt", 276), ("Empty Lanes", "June Harlow", 232), ("Last Exit", "The Overpass", 309),
    ]

    /// A cover drawn like the mock albums' covers, in a file, since the covers of links are loaded from addresses.
    private static func cover(_ name: String) -> String? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("mock-link-\(name.replacingOccurrences(of: " ", with: "-")).png")
        if !FileManager.default.fileExists(atPath: file.path) {
            guard let data = MockServices.cover(for: name) else { return nil }
            try? data.write(to: file)
        }
        return file.absoluteString
    }
}
