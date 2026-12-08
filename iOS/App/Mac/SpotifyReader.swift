import Foundation

/// Reads a pasted Spotify link on the iPhone through Noiseblend, so its songs show without a Mac. Songs that are in the
/// library already play from there; the others still need a Mac, which downloads them from YouTube.
@MainActor
enum SpotifyReader {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        return URLSession(configuration: configuration)
    }()

    static func details(of link: URL) async throws -> MacWire.LinkDetails {
        if ProcessInfo.processInfo.arguments.contains("--mock") {
            try await Task.sleep(for: .milliseconds(MockLinks.holdsReading ? 600_000 : 600))
            if MockServices.failing.contains("spotify") { throw SpotifyLinks.Failure.unavailable(502) }
            return MockLinks.details(for: link)
        }
        guard let details = SpotifyLinks.details(try await SpotifyLinks.read(link.absoluteString, session: session)) else {
            throw SpotifyLinks.Failure.notFound
        }
        return MacWire.LinkDetails(details)
    }
}

extension MacWire.LinkDetails {
    init(_ spotify: SpotifyLinks.Details) {
        if spotify.song {
            self.init(kind: .song, site: "Spotify", title: spotify.title, artist: spotify.artist, duration: spotify.duration, cover: spotify.cover,
                      link: spotify.link, uri: spotify.uri)
        } else {
            self.init(kind: .list, site: "Spotify", title: spotify.title, artist: spotify.artist, cover: spotify.cover, uri: spotify.uri,
                      count: spotify.count, entries: spotify.entries.map {
                          Entry(title: $0.title, artist: $0.artist, duration: $0.duration, cover: $0.cover, link: $0.link, uri: $0.uri)
                      })
        }
    }
}

extension Library {
    /// A title in letters and digits only, without case, accents or what streaming sites add to it (`- Remastered
    /// 2011`, `(feat. X)`).
    static func matchKey(_ title: String, artist: String) -> String {
        let cleaned = LyricsFinder.clean(title, artist: artist).title
        return LyricsFinder.normalized(cleaned.isEmpty ? title : cleaned)
    }

    /// The songs of the library that are the same songs as a link's songs, by the link of each song: the same title,
    /// and the same first artist. A song on the iPhone comes before a song of a Mac's folders.
    func matches(of entries: [MacWire.LinkDetails.Entry]) -> [String: Song] {
        guard !entries.isEmpty else { return [:] }
        var byTitle: [String: [Song]] = [:]
        for song in artists.flatMap({ $0.albums.flatMap(\.songs) }) {
            let key = Self.matchKey(song.title, artist: song.artist)
            if !key.isEmpty { byTitle[key, default: []].append(song) }
        }
        var found: [String: Song] = [:]
        for entry in entries {
            let artist = entry.artist ?? ""
            guard let candidates = byTitle[Self.matchKey(entry.title, artist: artist)] else { continue }
            // A link's song without an artist can't tell two songs of the same title apart.
            let same = candidates.filter { LyricsFinder.sameArtist($0.artist, artist) }
            if let song = same.first(where: \.isLocal) ?? same.first { found[entry.link] = song }
        }
        return found
    }
}
