import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "LinkDetails")

/// What a pasted link holds, read before anything downloads, so that the iPhone app and the web remote can show the
/// song or the songs of a playlist or an album: their titles, artists, lengths and covers. Pages of YouTube and of the
/// other sites that yt-dlp reads are read with yt-dlp. Spotify's songs are read from the public page that Spotify
/// serves for its embedded player, since Spotify's API needs an account, and each one downloads as the first result of
/// a YouTube search for its artist and title.
struct LinkDetails: Codable, Equatable {
    enum Kind: String, Codable { case song, list }

    /// A song of a list.
    struct Entry: Codable, Equatable {
        var title: String
        var artist: String?
        /// Seconds.
        var duration: Double?
        var cover: String?
        /// What `/api/open` downloads or plays: the page of the video, or for a Spotify song a YouTube search for it.
        var link: String
        /// The Spotify URI of a Spotify song, which the web remote plays in Spotify on the Mac.
        var uri: String?
    }

    var kind: Kind
    /// The site that the link is on, as people name it: YouTube, Spotify, SoundCloud.
    var site: String
    var title: String
    /// The artist of a song, or the owner of a list: a channel, an artist, a person.
    var artist: String?
    var duration: Double?
    var cover: String?
    /// For a song: what `/api/open` downloads or plays.
    var link: String?
    /// A Spotify URI for the song or the list.
    var uri: String?
    /// For a list: how many songs the site says it holds, which can be more than `entries` lists.
    var count: Int?
    var entries: [Entry]?
    /// For a list: an album or a playlist that Add Album takes, which `/api/album` downloads into the synced folder.
    var album: Bool?
}

/// The names that a song downloaded from a link is tagged with, instead of the ones that the downloaded page gives:
/// a Spotify song is named as on Spotify, and not by the title of the YouTube video that it downloads from.
struct LinkNames: Equatable {
    var title: String?
    var artist: String?
    var album: String?
    /// A cover that `/api/link` named.
    var cover: String?

    var isEmpty: Bool { [title, artist, album, cover].allSatisfy { $0?.isEmpty != false } }
}

/// The answer of `/api/link`: the details, or why they couldn't be read.
struct LinkAnswer: Codable, Equatable {
    var details: LinkDetails?
    var error: String?
    /// `yt-dlp` when the Mac needs yt-dlp to read the link, which Install yt-dlp in the HUD fixes.
    var needs: String?
}

// MARK: Reading the data

enum LinkParse {
    /// The most songs of a list that are read. yt-dlp reads a long playlist page by page, and 200 songs come back in a
    /// few seconds, well within the time that a phone waits for the answer.
    static let maxEntries = 200

    /// A thumbnail that yt-dlp lists for a page.
    struct Thumbnail: Decodable, Equatable {
        var url: String
        var width: Int?
    }

    /// What `yt-dlp --dump-single-json --flat-playlist` says about a page: a video, or a playlist whose entries are
    /// only their links, titles, lengths and channels.
    struct PageJSON: Decodable {
        var _type: String?
        var title: String?
        var track: String?
        var artist: String?
        var uploader: String?
        var channel: String?
        var duration: Double?
        var thumbnail: String?
        var thumbnails: [Thumbnail]?
        var url: String?
        var webpage_url: String?
        var playlist_count: Int?
        var entries: [PageJSON]?
    }

    /// The details from yt-dlp's JSON about a link.
    static func ytdlp(_ data: Data, link: String) -> LinkDetails? {
        guard let page = try? JSONDecoder().decode(PageJSON.self, from: data) else { return nil }
        let site = siteName(link)
        guard let entries = page.entries else {
            let named = LinkDownload.PageInfo(title: page.title, track: page.track, artist: page.artist, album: nil, uploader: page.uploader,
                                              channel: page.channel, thumbnail: nil).song
            guard let title = named.title, !title.isEmpty else { return nil }
            return LinkDetails(kind: .song, site: site, title: title, artist: named.artist, duration: page.duration,
                               cover: cover(page.thumbnails, fallback: page.thumbnail), link: page.webpage_url ?? link)
        }
        let songs: [LinkDetails.Entry] = entries.prefix(maxEntries).compactMap { entry in
            guard let url = entry.url ?? entry.webpage_url, url.hasPrefix("https://") || url.hasPrefix("http://"),
                  let raw = entry.title, !hidden(raw) else { return nil }
            let named = LinkDownload.PageInfo(title: raw, track: entry.track, artist: entry.artist, album: nil, uploader: entry.uploader,
                                              channel: entry.channel, thumbnail: nil).song
            return LinkDetails.Entry(title: named.title ?? raw, artist: named.artist, duration: entry.duration,
                                     cover: cover(entry.thumbnails, fallback: entry.thumbnail), link: url)
        }
        guard !songs.isEmpty else { return nil }
        var title = page.title ?? site
        // YouTube Music names an album's playlist `Album - Name`.
        for prefix in ["Album - ", "EP - ", "Single - "] where title.hasPrefix(prefix) { title = String(title.dropFirst(prefix.count)) }
        let owner = (page.uploader ?? page.channel).map(LinkDownload.PageInfo.channelName).flatMap { $0.isEmpty ? nil : $0 }
        return LinkDetails(kind: .list, site: site, title: title, artist: owner ?? sharedArtist(songs),
                           cover: cover(page.thumbnails, fallback: page.thumbnail) ?? songs.first?.cover,
                           count: max(page.playlist_count ?? songs.count, songs.count), entries: songs)
    }

    /// YouTube lists private and deleted videos of a playlist by these titles, and they can't be played.
    private static func hidden(_ title: String) -> Bool {
        ["[Private video]", "[Deleted video]", "[Unavailable video]"].contains(title)
    }

    /// The artist of every song of a list, like the artist of a YouTube Music album, whose page names no channel.
    private static func sharedArtist(_ songs: [LinkDetails.Entry]) -> String? {
        let artists = Set(songs.compactMap(\.artist))
        return artists.count == 1 ? artists.first : nil
    }

    /// The smallest https picture at least 300 points wide, which is sharp on a phone's row and in the header of a
    /// list without downloading the largest size, or else the largest one.
    static func cover(_ thumbnails: [Thumbnail]?, fallback: String?) -> String? {
        let secure = (thumbnails ?? []).filter { $0.url.hasPrefix("https://") }
        if let sharp = secure.filter({ ($0.width ?? 0) >= 300 }).min(by: { ($0.width ?? 0) < ($1.width ?? 0) }) { return sharp.url }
        if let largest = secure.max(by: { ($0.width ?? 0) < ($1.width ?? 0) }) { return largest.url }
        return fallback?.hasPrefix("https://") == true ? fallback : nil
    }

    /// The site's name as people say it, from the link's host.
    static func siteName(_ link: String) -> String {
        // A link copied without its scheme, like `youtu.be/…`, has no host until it gets one.
        let full = link.contains("://") ? link : "https://" + link
        let host = (URL(string: full)?.host ?? "").lowercased()
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if link.lowercased().hasPrefix("spotify:") { return "Spotify" }
        switch bare {
        case "music.youtube.com": return "YouTube Music"
        case "youtube.com", "m.youtube.com", "youtu.be": return "YouTube"
        case "open.spotify.com", "play.spotify.com": return "Spotify"
        case "soundcloud.com", "m.soundcloud.com": return "SoundCloud"
        case "vimeo.com": return "Vimeo"
        default:
            if bare.hasSuffix(".bandcamp.com") || bare == "bandcamp.com" { return "Bandcamp" }
            return bare.isEmpty ? "Link" : bare
        }
    }

    // MARK: Spotify

    /// The JSON that Spotify's embed page carries for its player, in the `__NEXT_DATA__` script of Next.js.
    static func nextData(_ html: String) -> Data? {
        let start = #"<script id="__NEXT_DATA__" type="application/json">"#
        guard let open = html.range(of: start), let close = html.range(of: "</script>", range: open.upperBound ..< html.endIndex) else { return nil }
        return Data(html[open.upperBound ..< close.lowerBound].utf8)
    }

    private struct SpotifyPage: Decodable {
        struct Props: Decodable { var pageProps: PageProps }
        struct PageProps: Decodable { var state: State? }
        struct State: Decodable { var data: DataBox? }
        struct DataBox: Decodable { var entity: Entity? }
        struct Artist: Decodable { var name: String }
        struct Image: Decodable {
            var url: String
            var maxWidth: Int?
        }

        struct Visual: Decodable { var image: [Image]? }
        struct Track: Decodable {
            var uri: String?
            var title: String?
            /// The track's artists, joined by commas.
            var subtitle: String?
            /// Milliseconds.
            var duration: Double?
            var isPlayable: Bool?
        }

        struct Entity: Decodable {
            var type: String?
            var name: String?
            var title: String?
            var subtitle: String?
            var uri: String?
            var artists: [Artist]?
            var duration: Double?
            var visualIdentity: Visual?
            var trackList: [Track]?
        }

        var props: Props
    }

    /// The details from the JSON of Spotify's embed page for a track, an album, a playlist or an artist.
    static func spotify(_ data: Data) -> LinkDetails? {
        guard let page = try? JSONDecoder().decode(SpotifyPage.self, from: data), let entity = page.props.pageProps.state?.data?.entity,
              let title = entity.title ?? entity.name, !title.isEmpty else { return nil }
        let images = (entity.visualIdentity?.image ?? []).map { Thumbnail(url: $0.url, width: $0.maxWidth) }
        let cover = cover(images, fallback: nil)
        if entity.type == "track" {
            let artists = (entity.artists ?? []).map(\.name)
            return LinkDetails(kind: .song, site: "Spotify", title: title, artist: artists.isEmpty ? nil : artists.joined(separator: ", "),
                               duration: entity.duration.map { $0 / 1000 }, cover: cover, link: searchLink(artist: artists.first, title: title),
                               uri: entity.uri)
        }
        guard ["album", "playlist", "artist"].contains(entity.type ?? "") else { return nil }
        let songs: [LinkDetails.Entry] = (entity.trackList ?? []).prefix(maxEntries).compactMap { track in
            guard let name = track.title, !name.isEmpty, track.isPlayable != false else { return nil }
            let artist = track.subtitle.map(plainSpaces).flatMap { $0.isEmpty ? nil : $0 }
            return LinkDetails.Entry(title: name, artist: artist, duration: track.duration.map { $0 / 1000 },
                                     // A playlist's songs come from many albums, whose covers the page doesn't give.
                                     cover: entity.type == "album" ? cover : nil,
                                     link: searchLink(artist: artist.map(firstArtist), title: name), uri: track.uri)
        }
        guard !songs.isEmpty else { return nil }
        return LinkDetails(kind: .list, site: "Spotify", title: title, artist: entity.subtitle.map(plainSpaces), cover: cover, uri: entity.uri,
                           count: max(entity.trackList?.count ?? 0, songs.count), entries: songs)
    }

    /// Spotify joins the artists of a song in a list with a comma and a no-break space.
    static func plainSpaces(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    /// The first of the artists that Spotify joins with commas.
    static func firstArtist(_ artists: String) -> String {
        artists.components(separatedBy: ", ").first ?? artists
    }

    /// A YouTube search for a song, which yt-dlp downloads the first result of.
    static func searchLink(artist: String?, title: String) -> String {
        SpotifyLinks.searchLink(artist: artist, title: title)
    }

    /// The details of a Spotify link that Noiseblend read.
    static func details(_ spotify: SpotifyLinks.Details) -> LinkDetails {
        if spotify.song {
            return LinkDetails(kind: .song, site: "Spotify", title: spotify.title, artist: spotify.artist, duration: spotify.duration,
                               cover: spotify.cover, link: spotify.link, uri: spotify.uri)
        }
        let entries = spotify.entries.map { LinkDetails.Entry(title: $0.title, artist: $0.artist, duration: $0.duration, cover: $0.cover, link: $0.link, uri: $0.uri) }
        return LinkDetails(kind: .list, site: "Spotify", title: spotify.title, artist: spotify.artist, cover: spotify.cover, uri: spotify.uri,
                           count: spotify.count, entries: entries)
    }

    /// The page of Spotify's embedded player for a Spotify URI like `spotify:album:ID`.
    static func spotifyEmbed(_ uri: String) -> URL? {
        let parts = uri.split(separator: ":")
        guard parts.count == 3, ["track", "album", "playlist", "artist"].contains(String(parts[1])) else { return nil }
        return URL(string: "https://open.spotify.com/embed/\(parts[1])/\(parts[2])")
    }

    /// The arguments that make yt-dlp print a page's details without downloading it. A link to a video in a YouTube Mix
    /// (`list=RD…`) reads as the video, since a Mix is an endless list made from that one song.
    static func ytdlpArguments(_ link: String) -> [String] {
        var arguments = ["--ignore-config", "--no-warnings", "--dump-single-json", "--flat-playlist", "--playlist-items", "1:\(maxEntries)"]
        if let items = URLComponents(string: link)?.queryItems, items.contains(where: { $0.name == "v" }),
           items.contains(where: { $0.name == "list" && ($0.value ?? "").hasPrefix("RD") })
        {
            arguments.append("--no-playlist")
        }
        // After `--`, a link can't pass options to yt-dlp.
        return arguments + ["--", link]
    }
}

// MARK: The reader

/// Reads the details of links for the remote, and keeps them for a while, since the same link is often read again
/// when the search bar is edited or the page shows the link again.
@MainActor final class LinkReader {
    static let shared = LinkReader()

    private var cache: [String: (at: Date, answer: LinkAnswer)] = [:]
    private var reading: [String: Task<LinkAnswer, Never>] = [:]
    /// The covers that answers named, which the web remote loads through the Mac. A page's rules allow only pictures
    /// of the Mac's own server, and the Mac fetches only the pictures that it named itself, never any address.
    private(set) var covers: Set<String> = []
    private var coverData: [String: (at: Date, data: Data, type: String)] = [:]

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()

    func details(for link: String) async -> LinkAnswer {
        let now = Date()
        cache = cache.filter { now.timeIntervalSince($0.value.at) < 15 * 60 }
        if let kept = cache[link] { return kept.answer }
        if let running = reading[link] { return await running.value }
        let task = Task { await read(link) }
        reading[link] = task
        let answer = await task.value
        reading[link] = nil
        // A failure is kept only briefly, so that Retry reads the link again once yt-dlp is installed or the network
        // is back.
        if answer.details != nil {
            cache[link] = (Date(), answer)
            if cache.count > 100, let oldest = cache.min(by: { $0.value.at < $1.value.at })?.key { cache[oldest] = nil }
        }
        return answer
    }

    private func read(_ link: String) async -> LinkAnswer {
        let started = Date()
        var answer: LinkAnswer
        if let uri = Spotify.uri(from: link) {
            answer = await readSpotify(uri)
        } else {
            answer = await readPage(link)
        }
        if answer.details?.kind == .list, AlbumNames.kind(of: link) != nil { answer.details?.album = true }
        if let details = answer.details {
            for cover in [details.cover] + (details.entries ?? []).map(\.cover) {
                if let cover { covers.insert(cover) }
            }
            log.info("\(String(format: "read a %@ of %@ in %.1fs (%d songs)", details.kind.rawValue, details.site, Date().timeIntervalSince(started), details.entries?.count ?? 1), privacy: .public)")
        } else {
            log.error("reading a link failed: \(answer.error ?? "", privacy: .public)")
        }
        return answer
    }

    /// Reads a Spotify link through Noiseblend, which lists up to 500 songs of a playlist, and through the page of
    /// Spotify's embedded player when Noiseblend can't be reached.
    private func readSpotify(_ uri: String) async -> LinkAnswer {
        guard let page = LinkParse.spotifyEmbed(uri) else { return LinkAnswer(error: "Spotify's podcasts can't be read") }
        do {
            if let details = SpotifyLinks.details(try await SpotifyLinks.read(uri, session: session)) {
                return LinkAnswer(details: LinkParse.details(details))
            }
        } catch SpotifyLinks.Failure.notFound {
            return LinkAnswer(error: "Spotify has no songs for that link")
        } catch {
            log.error("Noiseblend couldn't read a Spotify link, reading Spotify's page: \(error.localizedDescription, privacy: .public)")
        }
        do {
            let (data, response) = try await session.data(from: page)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 5_000_000 else { return LinkAnswer(error: "Spotify didn't answer") }
            guard let json = LinkParse.nextData(String(decoding: data, as: UTF8.self)), let details = LinkParse.spotify(json) else {
                return LinkAnswer(error: "Spotify's page has no songs for that link")
            }
            return LinkAnswer(details: details)
        } catch {
            return LinkAnswer(error: "Spotify couldn't be reached: \(error.localizedDescription)")
        }
    }

    /// yt-dlp's own errors go to the log only: they name its extractors and options, and the phone shows a pill.
    private func readPage(_ link: String) async -> LinkAnswer {
        guard let downloader = Downloader.find() else {
            return LinkAnswer(error: "links of this site need yt-dlp. Click Install yt-dlp in Muskey's HUD on the Mac", needs: "yt-dlp")
        }
        let result = await Self.run(downloader, LinkParse.ytdlpArguments(link), seconds: 40)
        guard result.status == 0 else {
            log.error("yt-dlp couldn't read a link: \(result.error, privacy: .public)")
            return LinkAnswer(error: result.status == Self.timedOut ? "reading the link took too long" : "the link has no song that Muskey can play")
        }
        guard let details = LinkParse.ytdlp(result.output, link: link) else { return LinkAnswer(error: "the link has no song that Muskey can play") }
        return LinkAnswer(details: details)
    }

    /// The status of a run of yt-dlp that took too long and was ended.
    private static let timedOut: Int32 = -2

    /// A cover that an answer named, for the web remote. Pictures are kept for an hour.
    func cover(_ url: String) async -> (data: Data, type: String)? {
        guard covers.contains(url), let address = URL(string: url), address.scheme == "https" else { return nil }
        coverData = coverData.filter { Date().timeIntervalSince($0.value.at) < 3600 }
        if let kept = coverData[url] { return (kept.data, kept.type) }
        guard let (data, response) = try? await session.data(from: address), let http = response as? HTTPURLResponse, http.statusCode == 200,
              let type = http.mimeType, type.hasPrefix("image/"), data.count < 5_000_000 else { return nil }
        coverData[url] = (Date(), data, type)
        if coverData.count > 300, let oldest = coverData.min(by: { $0.value.at < $1.value.at })?.key { coverData[oldest] = nil }
        return (data, type)
    }

    /// Runs yt-dlp for its JSON. The last `ERROR:` line that it prints is the error, which the log keeps. A run that
    /// takes longer than `seconds` is ended.
    nonisolated static func run(_ program: URL, _ arguments: [String], seconds: Double) async -> (status: Int32, output: Data, error: String) {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = program
            process.arguments = arguments
            process.environment = Downloader.environment
            process.standardInput = FileHandle.nullDevice
            let output = Pipe(), errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            let lock = NSLock()
            var resumed = false
            let resume = { (status: Int32, data: Data, error: String) in
                lock.withLock {
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: (status, data, error))
                }
            }
            do { try process.run() } catch { return resume(-1, Data(), "yt-dlp didn't start") }
            // Both pipes are read at once: a full pipe of errors would stop yt-dlp before it writes its JSON.
            let group = DispatchGroup()
            var data = Data(), errorData = Data()
            group.enter()
            DispatchQueue.global().async {
                data = output.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            group.enter()
            DispatchQueue.global().async {
                errorData = errors.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            DispatchQueue.global().async {
                group.wait()
                process.waitUntilExit()
                let error = String(decoding: errorData, as: UTF8.self).split(separator: "\n").last { $0.hasPrefix("ERROR") }
                    .map { String($0.dropFirst("ERROR: ".count)) } ?? ""
                resume(process.terminationStatus, data, error)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                if process.isRunning { process.terminate() }
                resume(timedOut, Data(), "yt-dlp took longer than \(Int(seconds)) seconds")
            }
        }
    }
}
