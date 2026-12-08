import Foundation

/// Reads a Spotify link through Noiseblend's public API, which answers with the songs of a track, an album, a playlist
/// or an artist without a Spotify account. The iPhone reads Spotify links this way without a Mac, and the Mac reads them
/// this way before it tries Spotify's own page. Each song downloads later as the first YouTube result for its artist
/// and title.
enum SpotifyLinks {
    /// The answer of `GET https://www.noiseblend.com/api/v1/spotify?uri=spotify:TYPE:ID`.
    struct Answer: Decodable, Equatable, Sendable {
        struct Track: Decodable, Equatable, Sendable {
            var uri: String?
            var title: String
            var artists: [String]
            var album: String?
            /// Seconds.
            var duration: Double?
            var isrc: String?
            var cover: String?
        }

        /// `track`, `album`, `playlist` or `artist`.
        var type: String
        var uri: String?
        var title: String
        /// The artists of an album or the owner of a playlist. Nil for a track or an artist.
        var owner: String?
        var cover: String?
        /// How many tracks the album or playlist holds on Spotify, which can be more than `tracks`.
        var count: Int?
        var tracks: [Track]
    }

    enum Failure: Error, LocalizedError {
        /// Spotify has no songs for the link: a podcast, a private playlist or a wrong id.
        case notFound
        /// Noiseblend answered with this status, for too many requests or a failure of Spotify.
        case unavailable(Int)

        var errorDescription: String? {
            switch self {
            case .notFound: "Spotify has no songs for that link"
            case let .unavailable(status): "Noiseblend couldn't read the link (\(status))"
            }
        }
    }

    /// The parts of a link's details, which the Mac's `LinkDetails` and the iPhone's `MacWire.LinkDetails` are made of.
    struct Details: Equatable, Sendable {
        struct Entry: Equatable, Sendable {
            var title: String
            var artist: String?
            var duration: Double?
            var cover: String?
            var link: String
            var uri: String?
        }

        var song: Bool
        var title: String
        var artist: String?
        var duration: Double?
        var cover: String?
        var link: String?
        var uri: String?
        var count: Int?
        var entries: [Entry]
    }

    /// `spotify:TYPE:ID` from a Spotify URI or a link like `https://open.spotify.com/intl-de/album/ID?si=…`, for the
    /// kinds that hold songs.
    static func uri(from text: String) -> String? {
        let kinds = ["track", "album", "playlist", "artist"]
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("spotify:") {
            let parts = trimmed.split(separator: ":").map(String.init)
            guard parts.count >= 3, kinds.contains(parts[parts.count - 2].lowercased()), isID(parts[parts.count - 1]) else { return nil }
            return "spotify:\(parts[parts.count - 2].lowercased()):\(parts[parts.count - 1])"
        }
        guard let url = URL(string: trimmed), let host = url.host?.lowercased(), host.hasSuffix("spotify.com") else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let at = parts.firstIndex(where: { kinds.contains($0.lowercased()) }), at + 1 < parts.count, isID(parts[at + 1]) else { return nil }
        return "spotify:\(parts[at].lowercased()):\(parts[at + 1])"
    }

    private static func isID(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 64 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Asks Noiseblend for the songs of a Spotify link.
    static func read(_ link: String, session: URLSession) async throws -> Answer {
        guard let uri = uri(from: link), let url = URL(string: "https://www.noiseblend.com/api/v1/spotify?uri=\(uri)") else { throw Failure.notFound }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Muskey", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200:
            guard let answer = try? JSONDecoder().decode(Answer.self, from: data), !answer.tracks.isEmpty else { throw Failure.notFound }
            return answer
        case 400, 404:
            throw Failure.notFound
        default:
            throw Failure.unavailable(status)
        }
    }

    /// The details of an answer: a song for a track, and a list for an album, a playlist or an artist's top tracks.
    static func details(_ answer: Answer) -> Details? {
        let entries = answer.tracks.compactMap { track -> Details.Entry? in
            guard !track.title.isEmpty else { return nil }
            return Details.Entry(title: track.title, artist: track.artists.isEmpty ? nil : track.artists.joined(separator: ", "),
                                 duration: track.duration, cover: track.cover, link: searchLink(artist: track.artists.first, title: track.title),
                                 uri: track.uri)
        }
        guard let first = entries.first else { return nil }
        if answer.type == "track" {
            return Details(song: true, title: first.title, artist: first.artist, duration: first.duration, cover: answer.cover ?? first.cover,
                           link: first.link, uri: first.uri ?? answer.uri, count: nil, entries: [])
        }
        let owner = answer.type == "artist" ? "Top tracks" : answer.owner
        return Details(song: false, title: answer.title, artist: owner, cover: answer.cover, uri: answer.uri,
                       count: max(answer.count ?? entries.count, entries.count), entries: entries)
    }

    /// A YouTube search for a song, which yt-dlp downloads the first result of. The title loses what streaming sites
    /// add to it (`- Remastered 2011`, `(feat. X)`), which would find a remaster or a feature instead of the song.
    static func searchLink(artist: String?, title: String) -> String {
        let cleaned = LyricsFinder.clean(title, artist: artist ?? "").title
        let query = [artist, cleaned.isEmpty ? title : cleaned].compactMap { $0 }.joined(separator: " ")
        var components = URLComponents(string: "https://www.youtube.com/results")!
        components.queryItems = [URLQueryItem(name: "search_query", value: query)]
        return components.url!.absoluteString
    }
}
