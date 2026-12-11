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
        if text.contains("openwater") { return openWater }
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

    /// Ada Vale's Open Water as YouTube Music has it, with the four songs that `--shelves` downloaded one at a time.
    static let openWater: MacWire.LinkDetails = {
        let titles = ["Harbour Song", "Open Water", "Undertow", "Seawall", "Lighthouse", "Breakwater", "Salt Flats"]
        let entries = titles.enumerated().map { index, title in
            MacWire.LinkDetails.Entry(title: title, artist: "Ada Vale", duration: 200, cover: nil, link: "https://www.youtube.com/watch?v=water\(index)")
        }
        return MacWire.LinkDetails(kind: .list, site: "YouTube Music", title: "Album - Open Water", artist: "Ada Vale",
                                   count: entries.count, entries: entries)
    }()

    /// The title of the song that a mock link downloads as.
    static func title(for link: URL) -> String? {
        let text = link.absoluteString
        if let index = text.range(of: "v=mock").flatMap({ Int(text[$0.upperBound...]) }), playlist.indices.contains(index) {
            return playlist[index].title
        }
        return text.contains("list=") || text.contains("/playlist") || text.contains("/album") ? nil : "Lighthouse Keeper"
    }

    // MARK: Add Album

    private static let args = ProcessInfo.processInfo.arguments
    /// `--album-slow` holds the fourth song as slow, as `--album-holds` does with its progress.
    static let slowAlbum = args.contains("--album-slow")
    /// `--album-stops` stops every add at the fourth song, as a lost network does, and `--album-stops-once` only the
    /// first one.
    static let stopsAlbum = args.contains("--album-stops")
    static let stopsAlbumOnce = args.contains("--album-stops-once")
    /// Songs that an add downloaded, which the next add of the album takes without downloading them again, as the
    /// Mac and the iPhone keep them.
    static var downloaded: Set<Int> = []
    private static var adds = 0

    /// Where a song of the mock album is written: `Coastal Radio/Night Drive/01 Slow Signal.m4a`.
    static func place(_ index: Int) -> String {
        "Coastal Radio/Night Drive/" + AlbumNames.fileName(title: playlist[index].title, track: index + 1)
    }

    /// The iPhone's song of a written song of the mock album, as the folder sync or the iPhone's add brings it.
    static func song(_ index: Int) -> Song {
        let path = place(index)
        return Song(id: "local:" + path, source: .local(path: path), title: playlist[index].title, artist: "Coastal Radio", album: "Night Drive",
                    trackNumber: index + 1, discNumber: 1, duration: playlist[index].duration, size: 6_000_000)
    }

    /// Adds the mock playlist one song at a time with each song's progress, as the Mac and the iPhone report it. The
    /// songs that `from` has as done stay done. `--album-holds` holds the fourth song at 3 of 6, `--album-slow` holds
    /// it as slow, and `failing` fails the last two songs. The written songs join the library, at once when the iPhone
    /// adds them and at the end when the Mac does, as the folder sync brings them then. A stop returns the status of
    /// an add that stopped, and `throwing` throws it instead, as a Mac that went away does.
    static func addAlbum(id: String, link: URL, from: AlbumStatus?, synced: Bool, failing: Bool, onIPhone: Bool, throwing: Error? = nil,
                         progress: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus {
        adds += 1
        let stops = stopsAlbum || (stopsAlbumOnce && adds == 1)
        var status = AlbumStatus(id: id, link: link.absoluteString, title: "Night Drive", artist: "Coastal Radio", synced: synced,
                                 folder: "Coastal Radio/Night Drive")
        status.list(playlist.indices.map { (playlist[$0].title, "https://www.youtube.com/watch?v=mock\($0)") })
        for index in playlist.indices where from?.tracks?.indices.contains(index) == true && from?.tracks?[index].state == .done {
            status.finished(index, file: place(index))
        }
        progress(status)
        for index in status.remaining {
            status.downloading(index)
            progress(status)
            if !downloaded.contains(index) {
                for step in 1 ... 4 {
                    try await Task.sleep(for: .milliseconds(150))
                    if index == 3, step == 3, holdsAlbum || slowAlbum {
                        status.downloading(index, part: 0.42)
                        if slowAlbum { status.tracks?[index].moved = Date().timeIntervalSince1970 - 30 }
                        progress(status.marked())
                        try await Task.sleep(for: .seconds(600))
                    }
                    if index == 3, step == 3, stops {
                        status.downloading(index, part: 0.42)
                        status.stop()
                        status.error = "Stopped"
                        progress(status)
                        if let throwing { throw throwing }
                        return status
                    }
                    status.downloading(index, part: Double(step) / 4 * 0.95)
                    progress(status)
                }
            }
            downloaded.insert(index)
            if failing, index >= playlist.count - 2 {
                status.failed(index)
            } else {
                status.finished(index, file: place(index))
                if onIPhone { join([index]) }
            }
            if status.completed < status.total { progress(status) }
        }
        status.done = true
        if status.failed > 0 {
            status.error = "\(status.failed) songs couldn't be downloaded"
        } else {
            status.progress = 1
        }
        if !onIPhone, synced { join(status.tracks?.indices.filter { status.tracks?[$0].state == .done } ?? []) }
        return status
    }

    /// The written songs join the library, unless they are there already.
    private static func join(_ indices: [Int]) {
        guard let library = AppModel.shared?.library else { return }
        let new = indices.map(song).filter { library.song(id: $0.id) == nil }
        if !new.isEmpty { library.localSongs += new }
    }

    /// `--album-kept=stopped` stands for an add on the iPhone that stopped when Muskey quit, after three songs and 42% of
    /// the fourth, and `--album-kept=mac` for an add that the Studio Mac ran when Muskey quit, which it still runs.
    static func keptAdd() -> AlbumAdding? {
        guard let kind = args.first(where: { $0.hasPrefix("--album-kept=") })?.dropFirst(13) else { return nil }
        let url = URL(string: "https://www.youtube.com/playlist?list=PLmock")!
        var status = AlbumStatus(id: kind == "mac" ? "mock1" : "phone1", link: url.absoluteString, title: "Night Drive", artist: "Coastal Radio",
                                 synced: true, folder: "Coastal Radio/Night Drive")
        status.list(playlist.indices.map { (playlist[$0].title, "https://www.youtube.com/watch?v=mock\($0)") })
        for index in 0 ..< 3 { status.finished(index, file: place(index)) }
        status.downloading(3, part: 0.42)
        downloaded = [0, 1, 2]
        if kind == "mac" {
            return AlbumAdding(url: url, status: status, mac: "Studio Mac", details: details(for: url), place: .mac)
        }
        status.stop()
        status.error = "Stopped"
        return AlbumAdding(url: url, status: status, failed: true, details: details(for: url), place: .iPhoneOpen)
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

    /// Adds the mock playlist's songs on the iPhone, as without a Mac, from where `previous` stopped. `--fail=phone-album`
    /// fails two of them.
    func addAlbum(_ details: MacWire.LinkDetails, link: URL, known: [(title: String, artist: String?)], previous: AlbumStatus?,
                  progress: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus {
        albumsAdded += 1
        return try await MockLinks.addAlbum(id: "phone\(albumsAdded)", link: link, from: previous, synced: true,
                                            failing: MockServices.failing.contains("phone-album"), onIPhone: true, progress: progress)
    }

    /// A search finds the mock playlist as an album of YouTube Music, and Open Water after it with `--shelves`.
    /// `--fail=phone-search` finds nothing.
    func albumLinks(searching query: String) async throws -> [URL] {
        try await Task.sleep(for: .milliseconds(500))
        if MockServices.failing.contains("phone-search") { return [] }
        let playlist = URL(string: "https://music.youtube.com/playlist?list=OLAK5uy_mock")!
        guard ProcessInfo.processInfo.arguments.contains("--shelves") else { return [playlist] }
        return [playlist, URL(string: "https://music.youtube.com/playlist?list=OLAK5uy_openwater")!]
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
