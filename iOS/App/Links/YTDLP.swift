import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "yt-dlp")

/// What `muskey_ytdlp.py` answers: a page that yt-dlp read, the file that it downloaded, or why it failed, with how long
/// the call took and the JavaScript challenges that it solved on the way.
struct YTDLPAnswer: Decodable, Sendable {
    struct Solve: Decodable, Equatable, Sendable {
        var provider: String
        var seconds: Double
        var preprocessed: Bool
        var bytes: Int
    }

    var error: String?
    /// `unsupported`, `network`, `cancelled`, `python` or `failed`.
    var kind: String?
    var seconds: Double?
    var solves: [Solve]?
    var page: YTDLPPage?
    var file: String?
    var version: String?
    var ejs: String?
    /// `bundled` or `update`.
    var source: String?
    var python: String?
    var importSeconds: Double?

    enum CodingKeys: String, CodingKey {
        case error, kind, seconds, solves, page, file, version, ejs, source, python
        case importSeconds = "import_seconds"
    }
}

/// A page as yt-dlp's JSON names it: a video, or a playlist whose entries are only their links, titles, lengths and
/// channels. A song comes with the audio format that the format selector picked.
struct YTDLPPage: Decodable, Equatable, Sendable {
    struct Thumbnail: Decodable, Equatable, Sendable {
        var url: String
        var width: Int?
    }

    var type: String?
    var id: String?
    var title: String?
    var track: String?
    var artist: String?
    var album: String?
    var uploader: String?
    var channel: String?
    var duration: Double?
    var thumbnail: String?
    var thumbnails: [Thumbnail]?
    var url: String?
    var webpageURL: String?
    var playlistCount: Int?
    var entries: [YTDLPPage]?
    var audio: YTDLPAudio?

    enum CodingKeys: String, CodingKey {
        case type = "_type"
        case id, title, track, artist, album, uploader, channel, duration, thumbnail, thumbnails, url, entries, audio
        case webpageURL = "webpage_url"
        case playlistCount = "playlist_count"
    }
}

/// The address of a song's audio and the headers that it is downloaded with.
struct YTDLPAudio: Decodable, Equatable, Sendable {
    var formatID: String?
    var ext: String?
    var url: String
    /// `https`, or `m3u8_native` and the like for a stream that only yt-dlp downloads.
    var `protocol`: String?
    var acodec: String?
    var headers: [String: String]
    var filesize: Double?
    /// YouTube sends a whole file slowly and a range of it at full speed, so its files are downloaded in ranges of
    /// this many bytes.
    var chunk: Double?
    var duration: Double?
    /// The Unix time from which the site sends the file. YouTube refuses some formats until the ad before the video
    /// would have ended, and yt-dlp's own downloader waits for it too.
    var availableAt: Double?

    enum CodingKeys: String, CodingKey {
        case formatID = "format_id"
        case availableAt = "available_at"
        case ext, url, `protocol`, acodec, headers, filesize, chunk, duration
    }

    /// URLSession downloads it, since it is a single file.
    var isFile: Bool { `protocol` == "https" || `protocol` == "http" }
}

/// The parts of yt-dlp's answers that the songs face shows, read the way the Mac reads them (Sources/LinkDetails.swift).
enum YTDLPParse {
    static let maxEntries = 200

    /// The details of a link: a song, or a list with its songs.
    static func details(_ page: YTDLPPage, link: String) -> MacWire.LinkDetails? {
        let site = siteName(link)
        guard let entries = page.entries else {
            let named = song(page)
            guard let title = named.title, !title.isEmpty else { return nil }
            return MacWire.LinkDetails(kind: .song, site: site, title: title, artist: named.artist, duration: page.duration,
                                       cover: cover(page.thumbnails, fallback: page.thumbnail), link: page.webpageURL ?? link)
        }
        let songs: [MacWire.LinkDetails.Entry] = entries.prefix(maxEntries).compactMap { entry in
            guard let url = entry.url ?? entry.webpageURL, url.hasPrefix("https://") || url.hasPrefix("http://"),
                  let raw = entry.title, !hidden(raw) else { return nil }
            let named = song(entry)
            return MacWire.LinkDetails.Entry(title: named.title ?? raw, artist: named.artist, duration: entry.duration,
                                             cover: cover(entry.thumbnails, fallback: entry.thumbnail), link: url)
        }
        guard !songs.isEmpty else { return nil }
        var title = page.title ?? site
        // YouTube Music names an album's playlist `Album - Name`.
        for prefix in ["Album - ", "EP - ", "Single - "] where title.hasPrefix(prefix) { title = String(title.dropFirst(prefix.count)) }
        let owner = (page.uploader ?? page.channel).map(channelName).flatMap { $0.isEmpty ? nil : $0 }
        let artists = Set(songs.compactMap(\.artist))
        return MacWire.LinkDetails(kind: .list, site: site, title: title, artist: owner ?? (artists.count == 1 ? artists.first : nil),
                                   cover: cover(page.thumbnails, fallback: page.thumbnail) ?? songs.first?.cover,
                                   count: max(page.playlistCount ?? songs.count, songs.count), entries: songs)
    }

    /// YouTube Music's search for albums, which yt-dlp reads as a list of the albums' links.
    static func albumSearch(_ query: String) -> URL? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        var components = URLComponents(string: "https://music.youtube.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: text)]
        components?.fragment = "albums"
        return components?.url
    }

    /// The album links of a search's answer, in its order.
    static func albumLinks(_ page: YTDLPPage?, limit: Int) -> [URL] {
        let links = (page?.entries ?? []).compactMap { entry -> URL? in
            guard let text = entry.url ?? entry.webpageURL, AlbumNames.kind(of: text) == .youtubeMusicAlbum else { return nil }
            return URL(string: text)
        }
        return Array(links.prefix(limit))
    }

    /// The title and artist of a song. Music sites name the track and the artist. A video names the artist in its
    /// title, as `Artist - Title (Official Video)`, or by its channel.
    static func song(_ page: YTDLPPage) -> (title: String?, artist: String?) {
        if let track = page.track, !track.isEmpty, let artist = page.artist, !artist.isEmpty {
            return (track, artist.components(separatedBy: ", ").first)
        }
        guard let title = page.title else { return (nil, nil) }
        let channel = channelName(page.uploader ?? page.channel ?? "")
        if let dash = title.range(of: " - ") ?? title.range(of: " – ") {
            let named = String(title[..<dash.lowerBound]).trimmingCharacters(in: .whitespaces)
            let rest = String(title[dash.upperBound...]).trimmingCharacters(in: .whitespaces)
            // Some channels write `Title - Artist`, which the channel's name gives away when it is the artist after the
            // dash and not before it.
            if !channel.isEmpty, LyricsFinder.sameArtist(rest, channel), !LyricsFinder.sameArtist(named, channel) {
                return (LyricsFinder.clean(named, artist: rest).title, rest)
            }
            return (LyricsFinder.clean(rest, artist: named).title, named)
        }
        return (LyricsFinder.clean(title, artist: channel).title, channel.isEmpty ? nil : channel)
    }

    /// `Artist - Topic`, `ArtistVEVO` and `Artist Official` name the artist.
    static func channelName(_ name: String) -> String {
        var name = name
        for suffix in [" - Topic", "VEVO", " Official", " official"] where name.hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
        }
        return name.trimmingCharacters(in: .whitespaces)
    }

    /// YouTube lists private and deleted videos of a playlist by these titles, and they can't be played.
    private static func hidden(_ title: String) -> Bool {
        ["[Private video]", "[Deleted video]", "[Unavailable video]"].contains(title)
    }

    /// The smallest https picture at least 300 points wide, or else the largest one.
    static func cover(_ thumbnails: [YTDLPPage.Thumbnail]?, fallback: String?) -> String? {
        let secure = (thumbnails ?? []).filter { $0.url.hasPrefix("https://") }
        if let sharp = secure.filter({ ($0.width ?? 0) >= 300 }).min(by: { ($0.width ?? 0) < ($1.width ?? 0) }) { return sharp.url }
        if let largest = secure.max(by: { ($0.width ?? 0) < ($1.width ?? 0) }) { return largest.url }
        return fallback?.hasPrefix("https://") == true ? fallback : nil
    }

    /// The site's name as people say it, from the link's host.
    static func siteName(_ link: String) -> String {
        let full = link.contains("://") ? link : "https://" + link
        let host = (URL(string: full)?.host ?? "").lowercased()
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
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

    /// A media extension at the end of a title, as a page that names its file gives it: `concert.mp4` reads `concert`.
    static func plainTitle(_ title: String) -> String {
        let extensions: Set<String> = ["mp3", "m4a", "mp4", "mov", "mkv", "webm", "aac", "flac", "wav", "ogg", "opus"]
        guard let dot = title.lastIndex(of: "."), extensions.contains(title[title.index(after: dot)...].lowercased()) else { return title }
        let name = title[..<dot].trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? title : name
    }
}

/// yt-dlp on the iPhone: starts it, reads links, finds the audio of songs and downloads the streams that only yt-dlp
/// can download. A failed call updates yt-dlp once in a while and is tried again, as the Mac runs `yt-dlp -U`.
actor YTDLP {
    static let shared = YTDLP()

    enum Failure: Error, LocalizedError, Equatable {
        /// Nothing at the link plays: a site that yt-dlp doesn't read, or a page without audio.
        case unsupported(String)
        case network(String)
        case cancelled
        case failed(String)

        var errorDescription: String? {
            switch self {
            case let .unsupported(text): "yt-dlp found no song: \(text)"
            case let .network(text): "yt-dlp couldn't reach the site: \(text)"
            case .cancelled: "The download was cancelled"
            case let .failed(text): "yt-dlp failed: \(text)"
            }
        }

        static func of(_ answer: YTDLPAnswer) -> Failure? {
            guard let error = answer.error else { return nil }
            switch answer.kind {
            case "unsupported": return .unsupported(error)
            case "network": return .network(error)
            case "cancelled": return .cancelled
            default: return .failed(error)
            }
        }
    }

    /// How yt-dlp started: its version, where it came from and how long the start took.
    struct Started: Sendable {
        var version: String
        var ejs: String?
        var source: String
        var python: String
        var pythonSeconds: Double
        var importSeconds: Double
    }

    /// When YouTube's JavaScript challenges are solved, in JavaScriptCore inside the app. `auto` reads YouTube through a
    /// client that needs no JavaScript first, which is faster and sends the file without a wait, and solves the
    /// challenges when that client is refused. `--ytdlp-jsc=javascriptcore` always solves them and `--ytdlp-jsc=none`
    /// never does, for a comparison.
    nonisolated static var solver: String {
        ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--ytdlp-jsc=") }.map { String($0.dropFirst(12)) } ?? "auto"
    }

    private var started: Started?
    private var starting: Task<Started, Error>?
    /// The audio of songs read a moment ago, by their link, so that a download after a read doesn't read the page again.
    private var audios: [String: (at: Date, page: YTDLPPage)] = [:]
    /// The answers of reads, kept a while, since the same link is often read again when the search bar is edited.
    private var reads: [String: (at: Date, details: MacWire.LinkDetails)] = [:]

    nonisolated static var cacheFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "yt-dlp")
    }

    func start() async throws -> Started {
        if let started { return started }
        if let starting { return try await starting.value }
        let task = Task { try await Self.load() }
        starting = task
        defer { starting = nil }
        let value = try await task.value
        started = value
        return value
    }

    private static func load() async throws -> Started {
        let pythonSeconds = try await PythonRuntime.start()
        try? FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        YTDLPUpdate.pruneCache(cacheFolder)
        var request: [String: Any] = ["cache": cacheFolder.path, "jsc": solver]
        if let update = YTDLPUpdate.installed() { request["update"] = ["path": update.file.path, "version": update.version] }
        let answer = try await call("start", request)
        if let failure = Failure.of(answer) { throw failure }
        let started = Started(version: answer.version ?? "?", ejs: answer.ejs, source: answer.source ?? "bundled", python: answer.python ?? "?",
                              pythonSeconds: pythonSeconds, importSeconds: answer.importSeconds ?? 0)
        log.notice("yt-dlp \(started.version, privacy: .public) (\(started.source, privacy: .public)) started, import took \(String(format: "%.2f", started.importSeconds), privacy: .public) s")
        return started
    }

    static func call(_ function: String, _ request: [String: Any]) async throws -> YTDLPAnswer {
        let argument = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let data = try await PythonRuntime.call(function, argument)
        do {
            return try JSONDecoder().decode(YTDLPAnswer.self, from: data)
        } catch {
            throw Failure.failed("unreadable answer: \(String(decoding: data.prefix(300), as: UTF8.self))")
        }
    }

    /// Reads a link's song or list. A song's audio is kept for its download.
    func details(of link: URL) async throws -> (details: MacWire.LinkDetails, answer: YTDLPAnswer) {
        let key = link.absoluteString
        reads = reads.filter { Date().timeIntervalSince($0.value.at) < 15 * 60 }
        if let kept = reads[key] { return (kept.details, YTDLPAnswer()) }
        let answer = try await updating { try await self.run("read", ["url": key]) }
        guard let page = answer.page, let details = YTDLPParse.details(page, link: key) else { throw Failure.unsupported("nothing that plays") }
        if page.audio != nil {
            audios[key] = (Date(), page)
            if let own = page.webpageURL { audios[own] = (Date(), page) }
        }
        reads[key] = (Date(), details)
        log.notice("read a \(details.kind.rawValue, privacy: .public) of \(details.site, privacy: .public) in \(String(format: "%.2f", answer.seconds ?? 0), privacy: .public) s")
        return (details, answer)
    }

    /// The page of a song with its audio: of a video, or of the first result of a search link. `solving` solves
    /// YouTube's challenges from the start, after the site refused the address of a client that needs none.
    func audio(of link: URL, solving: Bool = false) async throws -> (page: YTDLPPage, answer: YTDLPAnswer?) {
        let key = link.absoluteString
        // A format's address works for a few hours; the one found by a read a moment ago is used once.
        if !solving, let kept = audios.removeValue(forKey: key), Date().timeIntervalSince(kept.at) < 20 * 60 { return (kept.page, nil) }
        let answer = try await updating { try await self.run("audio", ["url": key, "solve": solving]) }
        guard let page = answer.page, page.audio != nil else { throw Failure.unsupported("no audio") }
        return (page, answer)
    }

    /// Downloads a stream that has no single file with yt-dlp itself, into `folder`.
    func download(_ link: URL, into folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> (file: URL, page: YTDLPPage?) {
        let job = UUID().uuidString
        PythonJobs.begin(job, progress: progress)
        defer { PythonJobs.end(job) }
        let answer = try await withTaskCancellationHandler {
            try await run("download", ["url": link.absoluteString, "folder": folder.path, "job": job])
        } onCancel: {
            PythonJobs.cancel(job)
        }
        guard let file = answer.file else { throw Failure.failed("no file") }
        return (URL(fileURLWithPath: file), answer.page)
    }

    /// The albums that YouTube Music finds for `query`, best first, as links that Add Album takes. The search names only
    /// their links, so each one has to be read to learn its title and its songs.
    func albumLinks(searching query: String, limit: Int = 3) async throws -> [URL] {
        guard let search = YTDLPParse.albumSearch(query) else { return [] }
        let answer = try await updating { try await self.run("read", ["url": search.absoluteString, "limit": limit]) }
        return YTDLPParse.albumLinks(answer.page, limit: limit)
    }

    private func run(_ function: String, _ request: [String: Any]) async throws -> YTDLPAnswer {
        _ = try await start()
        let answer = try await Self.call(function, request)
        for solve in answer.solves ?? [] {
            log.notice("\(solve.provider, privacy: .public) solved a challenge in \(String(format: "%.2f", solve.seconds), privacy: .public) s\(solve.preprocessed ? " from the kept player" : "", privacy: .public)")
        }
        if let failure = Failure.of(answer) { throw failure }
        return answer
    }

    /// Runs a call, and when it fails for a reason other than the network, updates yt-dlp if a newer release came out
    /// and runs it again with the new copy.
    private func updating(_ work: @escaping () async throws -> YTDLPAnswer) async throws -> YTDLPAnswer {
        do {
            return try await work()
        } catch let failure as Failure where failure != .cancelled {
            if case .network = failure { throw failure }
            guard try await update(force: false) else { throw failure }
            return try await work()
        }
    }

    /// Downloads the newest yt-dlp when it is newer than the one in use, and starts it. Returns whether it changed.
    /// Without `force`, the release is checked at most every few hours. The self-test passes an old `current`, so that
    /// the newest release is downloaded and started even when it is the one in use.
    @discardableResult
    func update(force: Bool, current version: String? = nil) async throws -> Bool {
        let current = try await start()
        guard let installed = try await YTDLPUpdate.check(current: version ?? current.version, force: force) else { return false }
        var update: [String: Any] = ["path": installed.file.path, "version": installed.version]
        if version != nil { update["force"] = true }
        let answer = try await Self.call("start", ["cache": Self.cacheFolder.path, "jsc": Self.solver, "update": update])
        if let failure = Failure.of(answer) { throw failure }
        started?.version = answer.version ?? installed.version
        started?.source = answer.source ?? "update"
        audios = [:]
        reads = [:]
        log.notice("yt-dlp \(installed.version, privacy: .public) took over")
        return answer.source == "update"
    }

    func version() -> Started? { started }
}
