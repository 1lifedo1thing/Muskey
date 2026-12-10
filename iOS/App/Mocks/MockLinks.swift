import Foundation

/// What the mock Mac reads from a pasted link: a playlist or an album for a link that names one (`list=`,
/// `/playlist/`, `/album/`), and a song for any other link.
@MainActor
enum MockLinks {
    /// `--link-reading` keeps the Mac reading a link, for a screenshot of the loading row.
    static let holdsReading = ProcessInfo.processInfo.arguments.contains("--link-reading")
    /// `--album-holds` keeps Add Album at 3 of 6, for a screenshot of its progress.
    static let holdsAlbum = ProcessInfo.processInfo.arguments.contains("--album-holds")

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
        // A link with `longtitle` in it gives a list whose name is one long word, for checking how the name wraps.
        let title = text.contains("longtitle") ? "Neverendingsummer" : "Night Drive"
        return MacWire.LinkDetails(kind: .list, site: site, title: title, artist: "Coastal Radio", cover: cover("Night Drive"),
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

/// Stands in for yt-dlp on the iPhone in UI tests: it reads a link as the mock Mac does, and downloads it with progress.
/// `--no-phone-links` stands for an iPhone without it. `--fail=phone-details` makes a read fail as one without a
/// network, `--fail=phone-download` makes a download fail, and `--fail=phone-once` fails only the first download.
@MainActor
final class MockPhoneLinks: PhoneLinkService {
    static func make() -> MockPhoneLinks? {
        ProcessInfo.processInfo.arguments.contains("--no-phone-links") ? nil : MockPhoneLinks()
    }

    private(set) var downloads = 0

    private(set) var albumsAdded = 0

    /// Adds the mock playlist's songs on the iPhone, as without a Mac. `--fail=phone-album` fails two of them.
    func addAlbum(_ details: MacWire.LinkDetails, link: URL, known: [(title: String, artist: String?)],
                  progress: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus {
        albumsAdded += 1
        let failing = MockServices.failing.contains("phone-album")
        let songs = max(1, details.entries?.count ?? 0)
        var status = AlbumStatus(id: "phone\(albumsAdded)", link: link.absoluteString, title: details.title, artist: details.artist, total: songs,
                                 progress: 0, synced: true, folder: AlbumNames.folder(albumArtist: details.artist ?? "Unknown Artist", album: details.title))
        progress(status)
        for done in 1 ... songs {
            try await Task.sleep(for: .milliseconds(MockLinks.holdsAlbum && done == 4 ? 600_000 : 700))
            status.completed = done
            if failing, done > songs - 2 { status.failed += 1 } else { status.added += 1 }
            status.progress = Double(done) / Double(songs)
            if done < songs { progress(status) }
        }
        status.done = true
        if status.failed > 0 { status.error = "\(status.failed) songs couldn't be downloaded" }
        return status
    }

    func details(of link: URL) async throws -> MacWire.LinkDetails {
        try await Task.sleep(for: .milliseconds(MockLinks.holdsReading ? 600_000 : 900))
        if MockServices.failing.contains("phone-details") { throw YTDLP.Failure.network("The Internet connection appears to be offline.") }
        return MockLinks.details(for: link)
    }

    func download(link: URL, names: MacWire.LinkNames?, progress: @Sendable @escaping (Double) -> Void) async throws -> URL {
        downloads += 1
        // Slow enough for a UI test to see the progress, and for a screenshot of it.
        for i in 1 ... 10 { try await Task.sleep(for: .milliseconds(400)); progress(Double(i) / 10 * 0.95) }
        if MockServices.failing.contains("phone-download") || (MockServices.failing.contains("phone-once") && downloads == 1) {
            throw LinkFetch.Failure.status(403)
        }
        progress(1)
        return URL(fileURLWithPath: "/mock/\(names?.title ?? MockLinks.title(for: link) ?? "link").m4a")
    }
}
