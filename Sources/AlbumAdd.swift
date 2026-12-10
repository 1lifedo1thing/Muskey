import AVFoundation
import CryptoKit
import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "AlbumAdd")

/// An album as Add Album downloads it: its names, its cover, and for each song the page that it downloads from.
struct AlbumPlan {
    struct Song {
        var tags: AlbumTags
        /// The page that the song downloads from, or nil until a search finds it, as for a Spotify song that the
        /// album on YouTube Music doesn't have.
        var link: String?
        /// The length that a search result has to match, from Spotify.
        var duration: Double?
    }

    var title: String
    var artist: String
    /// The addresses of the cover, the best first.
    var covers: [String]
    var songs: [Song]
}

// MARK: Reading an album

enum AlbumReader {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// What `yt-dlp --dump-single-json --flat-playlist` says about a playlist.
    struct Page: Decodable {
        struct Thumbnail: Decodable {
            var url: String
            var width: Int?
            var height: Int?
        }

        struct Entry: Decodable {
            var id: String?
            var url: String?
            var title: String?
            var duration: Double?
            var uploader: String?
            var channel: String?
        }

        var title: String?
        var uploader: String?
        var channel: String?
        var thumbnails: [Thumbnail]?
        var entries: [Entry]?
    }

    /// The album of a YouTube playlist: the songs in the playlist's order, with the artist that most of them share as
    /// the album's artist. The covers are the playlist's square pictures, largest first (an album of YouTube Music
    /// has them), and otherwise the pictures of the first video, whose middle square is the cover of a song that a
    /// label uploaded.
    static func plan(youtube data: Data, kind: AlbumNames.LinkKind) -> AlbumPlan? {
        guard let page = try? JSONDecoder().decode(Page.self, from: data), let entries = page.entries else { return nil }
        let hidden: Set<String> = ["[Private video]", "[Deleted video]", "[Unavailable video]"]
        let listed = entries.prefix(LinkParse.maxEntries).compactMap { entry -> (Page.Entry, (title: String, artist: String?))? in
            guard let url = entry.url, url.hasPrefix("https://") || url.hasPrefix("http://"), let title = entry.title, !hidden.contains(title) else { return nil }
            return (entry, AlbumNames.song(title: title, channel: entry.uploader ?? entry.channel, plain: kind == .youtubeMusicAlbum))
        }
        guard !listed.isEmpty else { return nil }
        let album = AlbumNames.albumTitle(page.title ?? "")
        let albumArtist = AlbumNames.albumArtist(listed.map(\.1.artist), owner: page.uploader ?? page.channel)
        let songs = listed.enumerated().map { index, item in
            AlbumPlan.Song(tags: AlbumTags(title: item.1.title, artist: item.1.artist ?? albumArtist, album: album.isEmpty ? "Unknown Album" : album,
                                           albumArtist: albumArtist, track: index + 1, tracks: listed.count),
                           link: item.0.url, duration: item.0.duration)
        }
        let square = (page.thumbnails ?? []).filter { t in
            guard let width = t.width, let height = t.height, width > 0 else { return false }
            return abs(width - height) * 20 < width && t.url.hasPrefix("https://")
        }.sorted { ($0.width ?? 0) > ($1.width ?? 0) }.map(\.url)
        let video = (listed.first?.0.id ?? listed.first.flatMap { URLComponents(string: $0.0.url ?? "")?.queryItems?.first { $0.name == "v" }?.value })
            .map { id in ["maxresdefault", "hq720", "sddefault", "hqdefault"].map { "https://i.ytimg.com/vi/\(id)/\($0).jpg" } } ?? []
        return AlbumPlan(title: album.isEmpty ? "Unknown Album" : album, artist: albumArtist, covers: square + video, songs: songs)
    }

    /// The album of a Spotify link, named as on Spotify, in Spotify's order. The songs have no pages yet.
    static func plan(spotify answer: SpotifyLinks.Answer) -> AlbumPlan? {
        let tracks = answer.tracks.filter { !$0.title.isEmpty }
        guard !tracks.isEmpty else { return nil }
        let albumArtist = answer.owner.flatMap { $0.isEmpty ? nil : $0 } ?? tracks.first?.artists.first ?? "Unknown Artist"
        let songs = tracks.enumerated().map { index, track in
            AlbumPlan.Song(tags: AlbumTags(title: track.title, artist: track.artists.isEmpty ? albumArtist : track.artists.joined(separator: ", "),
                                           album: answer.title, albumArtist: albumArtist, track: index + 1, tracks: tracks.count),
                           link: nil, duration: track.duration)
        }
        let cover = answer.cover ?? tracks.first?.cover
        return AlbumPlan(title: answer.title, artist: albumArtist, covers: cover.map { [AlbumNames.largeSpotifyCover($0), $0] } ?? [], songs: songs)
    }

    /// Reads the album of a link: a YouTube or YouTube Music playlist with yt-dlp, or a Spotify album through
    /// Noiseblend, whose songs are then looked for in the same album on YouTube Music.
    static func plan(for link: String, downloader: URL) async throws -> AlbumPlan {
        guard let kind = AlbumNames.kind(of: link) else { throw Failure("That isn't a link to an album") }
        if kind == .spotifyAlbum {
            let session = URLSession(configuration: .ephemeral)
            let answer: SpotifyLinks.Answer
            do { answer = try await SpotifyLinks.read(link, session: session) } catch { throw Failure("Spotify's album couldn't be read: \(error.localizedDescription)") }
            guard var plan = plan(spotify: answer) else { throw Failure("Spotify has no songs for that album") }
            // `--add-album-search` looks for each song on its own, as for an album that YouTube Music doesn't have.
            if !TestFlags.has("--add-album-search"), let found = await findOnYouTubeMusic(plan, downloader: downloader) {
                for (index, candidate) in found { plan.songs[index].link = candidate.link }
                log.info("the album is on YouTube Music with \(found.count) of its \(plan.songs.count) songs")
            } else {
                log.info("the album isn't on YouTube Music, each song is searched for")
            }
            return plan
        }
        let arguments = ["--ignore-config", "--no-warnings", "--dump-single-json", "--flat-playlist", "--playlist-items", "1:\(LinkParse.maxEntries)", "--", link]
        let result = await LinkReader.run(downloader, arguments, seconds: 60)
        guard result.status == 0 else {
            log.error("yt-dlp couldn't read an album: \(result.error, privacy: .public)")
            throw Failure("The link has no album that Muskey can read")
        }
        guard let plan = plan(youtube: result.output, kind: kind) else { throw Failure("The album has no songs that Muskey can download") }
        return plan
    }

    /// The songs of the same album on YouTube Music, by the index of each song of `plan`: the first of the albums that
    /// a search for the artist and the title finds where most songs have the same titles and lengths.
    static func findOnYouTubeMusic(_ plan: AlbumPlan, downloader: URL) async -> [Int: AlbumNames.Candidate]? {
        var components = URLComponents(string: "https://music.youtube.com/search")!
        components.queryItems = [URLQueryItem(name: "q", value: "\(LyricsFinder.firstArtistName(plan.artist)) \(plan.title)")]
        guard let search = components.url?.absoluteString else { return nil }
        let found = await LinkReader.run(downloader, ["--ignore-config", "--no-warnings", "--dump-single-json", "--flat-playlist", "--playlist-items", "1:3", "--",
                                                      search + "#albums"], seconds: 40)
        guard found.status == 0, let page = try? JSONDecoder().decode(Page.self, from: found.output) else { return nil }
        let albums = (page.entries ?? []).compactMap(\.url).filter { $0.contains("/browse/MPREb_") }
        let songs = plan.songs.map { (title: $0.tags.title, duration: $0.duration) }
        let pages = await withTaskGroup(of: (Int, [AlbumNames.Candidate]).self) { group in
            for (index, album) in albums.enumerated() {
                group.addTask {
                    let read = await LinkReader.run(downloader, ["--ignore-config", "--no-warnings", "--dump-single-json", "--flat-playlist", "--", album], seconds: 40)
                    guard read.status == 0, let page = try? JSONDecoder().decode(Page.self, from: read.output) else { return (index, []) }
                    return (index, (page.entries ?? []).compactMap { entry in
                        guard let url = entry.url, let title = entry.title else { return nil }
                        return AlbumNames.Candidate(title: title, channel: entry.uploader ?? entry.channel, duration: entry.duration, link: url)
                    })
                }
            }
            var pages: [Int: [AlbumNames.Candidate]] = [:]
            for await (index, entries) in group { pages[index] = entries }
            return pages
        }
        // The search's order, so the album that YouTube Music ranks first wins over an edition that matches as well.
        for index in albums.indices {
            if let entries = pages[index], let matched = AlbumNames.matchAlbum(songs, to: entries) { return matched }
        }
        return nil
    }

    /// The page of a song that the album on YouTube Music doesn't have: the YouTube video whose title has the song's
    /// title and whose length is within a few seconds of Spotify's.
    static func search(_ song: AlbumPlan.Song, downloader: URL) async -> String? {
        let artist = LyricsFinder.firstArtistName(song.tags.artist ?? song.tags.albumArtist)
        let title = LyricsFinder.clean(song.tags.title, artist: artist).title
        let result = await LinkReader.run(downloader, ["--ignore-config", "--no-warnings", "--dump-single-json", "--flat-playlist", "--",
                                                       "ytsearch8:\(artist) \(title.isEmpty ? song.tags.title : title)"], seconds: 40)
        guard result.status == 0, let page = try? JSONDecoder().decode(Page.self, from: result.output) else { return nil }
        let candidates = (page.entries ?? []).compactMap { entry -> AlbumNames.Candidate? in
            guard let url = entry.url, let title = entry.title else { return nil }
            return AlbumNames.Candidate(title: title, channel: entry.uploader ?? entry.channel, duration: entry.duration, link: url)
        }
        return AlbumNames.pick(candidates, title: song.tags.title, artist: song.tags.artist, duration: song.duration)?.link
    }

    /// The first cover that loads, square and as JPEG.
    static func cover(_ addresses: [String]) async -> Data? {
        for address in addresses {
            guard let url = URL(string: address), url.scheme == "https",
                  let (data, response) = try? await quickSession.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200, data.count < 15_000_000,
                  let jpeg = AlbumNames.coverJPEG(data)
            else { continue }
            return jpeg
        }
        return nil
    }
}

extension LyricsFinder {
    /// The first of the artists of a song, as Spotify and YouTube join them: `Daft Punk, Pharrell Williams`.
    static func firstArtistName(_ artists: String) -> String {
        let cut = [",", " & ", " feat", " ft.", " x "].compactMap { artists.range(of: $0, options: .caseInsensitive)?.lowerBound }.min()
        return (cut.map { String(artists[..<$0]) } ?? artists).trimmingCharacters(in: .whitespaces)
    }
}

// MARK: Downloading a song

enum AlbumDownload {
    /// What yt-dlp says about a song's page before it downloads it.
    struct Info: Codable {
        var release_year: Int?
        var release_date: String?
        var upload_date: String?
        var duration: Double?

        /// The year that the song was released in, or nil when the page doesn't say: the upload date of a video is
        /// often years after the song.
        var year: Int? { release_year ?? release_date.flatMap { Int($0.prefix(4)) } }
    }

    private static let progressTag = "muskey-progress ", infoTag = "muskey-info ", fileTag = "muskey-file "

    /// Downloads the audio of a page into `folder` as `name` with yt-dlp: M4A when the site has it, which is kept as
    /// it is, and with ffmpeg any other audio converted to M4A. The link comes after `--`, so it can't pass options.
    static func run(_ link: String, into folder: URL, name: String, downloader: URL, stopped: @escaping @Sendable () -> Bool = { false },
                    progress: @escaping @Sendable (Double) -> Void) async -> (file: URL, info: Info?, error: String)? {
        // Without `--no-part`, a song that stops downloading stays as a `.part` file, which yt-dlp continues from the
        // next time, and a file under the song's own name is always whole.
        var arguments = ["--ignore-config", "--no-warnings", "--no-playlist", "--no-mtime", "--continue",
                         "-o", folder.appending(path: "\(name).%(ext)s").path,
                         "--progress", "--newline", "--progress-template",
                         "download:\(progressTag)%(progress.downloaded_bytes)s %(progress.total_bytes)s %(progress.total_bytes_estimate)s",
                         "--print", "before_dl:\(infoTag)%(.{release_year,release_date,upload_date,duration})j",
                         "--print", "after_move:\(fileTag)%(filepath)s"]
        if let ffmpeg = Downloader.ffmpeg {
            arguments += ["--ffmpeg-location", ffmpeg, "-f", "ba[ext=m4a]/ba/b", "-x", "--audio-format", "m4a"]
        } else {
            arguments += ["-f", "ba[ext=m4a]/ba[ext=mp3]/b[ext=mp4]"]
        }
        arguments += ["--", link]
        let lines = await Lines.run(downloader, arguments, seconds: 1200, quiet: 180, stopped: stopped) { line in
            guard line.hasPrefix(progressTag) else { return }
            let numbers = line.dropFirst(progressTag.count).split(separator: " ").map { Double($0) }
            let total = numbers.count == 3 ? numbers[1] ?? numbers[2] : nil
            if let done = numbers.first ?? nil, let total, total > 0 { progress(min(1, done / total)) }
        }
        let info = lines.output.last { $0.hasPrefix(infoTag) }.flatMap { try? JSONDecoder().decode(Info.self, from: Data($0.dropFirst(infoTag.count).utf8)) }
        guard lines.status == 0, let path = lines.output.last(where: { $0.hasPrefix(fileTag) })?.dropFirst(fileTag.count),
              FileManager.default.fileExists(atPath: String(path))
        else { return nil }
        return (URL(fileURLWithPath: String(path)), info, lines.error)
    }

    /// The title and artist of each song file in `folder` and the folders inside it, read from their tags.
    static func songs(in folder: URL) async -> [(title: String, artist: String?)] {
        let audio: Set<String> = ["m4a", "mp3", "aac", "flac", "wav", "aif", "aiff", "alac", "opus", "ogg"]
        let files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?.allObjects as? [URL] ?? [])
            .filter { audio.contains($0.pathExtension.lowercased()) }
        var songs: [(String, String?)] = []
        for file in files.prefix(2000) {
            let common = (try? await AVURLAsset(url: file).load(.commonMetadata)) ?? []
            func string(_ key: AVMetadataKey) async -> String? {
                guard let item = AVMetadataItem.metadataItems(from: common, withKey: key, keySpace: .common).first else { return nil }
                return try? await item.load(.stringValue)
            }
            let title = await string(.commonKeyTitle) ?? SongName.title(file.deletingPathExtension().lastPathComponent)
            songs.append((title, await string(.commonKeyArtist)))
        }
        return songs
    }
}

/// Runs a program and hands each line that it prints to `line` as it comes, for its progress. A run that prints
/// nothing for `quiet` seconds, or that takes longer than `seconds`, is ended, and so is a run once `stopped` is true.
enum Lines {
    static func run(_ program: URL, _ arguments: [String], seconds: Double, quiet: Double, stopped: @escaping @Sendable () -> Bool = { false },
                    line: @escaping @Sendable (String) -> Void) async -> (status: Int32, output: [String], error: String) {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = program
            process.arguments = arguments
            process.environment = Downloader.environment
            process.standardInput = FileHandle.nullDevice
            let output = Pipe(), errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            let last = OSAllocatedUnfairLock(initialState: Date())
            do { try process.run() } catch { return continuation.resume(returning: (-1, [], "the program didn't start")) }
            // The errors are read on their own, since a full pipe of errors would stop the program before it ends.
            let errorsRead = DispatchGroup()
            var errorText = ""
            errorsRead.enter()
            DispatchQueue.global().async {
                let data = errors.fileHandleForReading.readDataToEndOfFile()
                errorText = String(decoding: data.suffix(8000), as: UTF8.self)
                errorsRead.leave()
            }
            DispatchQueue.global().async {
                let handle = output.fileHandleForReading
                var pending = Data()
                var kept: [String] = []
                func take(_ text: String) {
                    if !text.hasPrefix("muskey-progress ") { kept.append(text) }
                    line(text)
                }
                while true {
                    let data = handle.availableData
                    if data.isEmpty { break }
                    last.withLock { $0 = Date() }
                    pending.append(data)
                    while let end = pending.firstIndex(of: 0x0A) {
                        take(String(decoding: pending[pending.startIndex ..< end], as: UTF8.self))
                        pending.removeSubrange(pending.startIndex ... end)
                    }
                }
                if !pending.isEmpty { take(String(decoding: pending, as: UTF8.self)) }
                errorsRead.wait()
                process.waitUntilExit()
                let error = errorText.split(separator: "\n").last { $0.hasPrefix("ERROR") }.map(String.init) ?? ""
                continuation.resume(returning: (process.terminationStatus, kept, error))
            }
            let started = Date()
            func watch() {
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    guard process.isRunning else { return }
                    if stopped() {
                        process.terminate()
                        return
                    }
                    if Date().timeIntervalSince(last.withLock { $0 }) > quiet || Date().timeIntervalSince(started) > seconds {
                        log.error("yt-dlp stopped answering, ending it")
                        process.terminate()
                        return
                    }
                    watch()
                }
            }
            watch()
        }
    }
}

// MARK: Adding

/// An album that is being added, or that was. Read and changed on the main thread only.
final class AlbumJob: @unchecked Sendable {
    let id = String(UUID().uuidString.prefix(8)).lowercased()
    let link: String
    /// Started from the iPhone with Hide HUD for phone actions on: the Mac shows no pill for it.
    let quiet: Bool
    /// The folder that `muskey --add -o` names, which the album goes into instead of the synced folder. Its songs are
    /// checked only against the songs already in that folder.
    let into: URL?
    fileprivate(set) var status: AlbumStatus
    /// The album's folder, for Show in Finder.
    fileprivate(set) var folder: URL?
    /// False while the album waits for the one before it.
    fileprivate(set) var started = false
    /// Ctrl-C in `muskey --add`: the songs that download stop, no new song starts downloading, and nothing more is
    /// written.
    fileprivate(set) var cancelled = false
    /// Set with `cancelled`, for the threads that watch yt-dlp.
    let stop = StopFlag()

    init(link: String, quiet: Bool, into: URL? = nil) {
        self.link = link
        self.quiet = quiet
        self.into = into
        status = AlbumStatus(id: id, link: link)
    }
}

/// Add Album: downloads every song of an album or a playlist from a link into the synced folder, in the layout of
/// the albums already there (`Artist/Album/01 Title.m4a`), with the album's tags and cover, so the folder sync carries
/// it to the iPhone like any other album. Songs that the library has already are left out. Without a synced folder,
/// the album goes into the Downloads folder. One album is added at a time, and a few of its songs download at once.
@MainActor final class AlbumAdder {
    static let shared = AlbumAdder()

    /// Every change of a job, for the pill at the top right of the screen.
    var onChange: (AlbumJob) -> Void = { _ in }
    /// The songs that the library has, which an album's songs are checked against.
    var librarySongs: () async -> [(title: String, artist: String?)] = { await AlbumAdder.macLibrary() }
    /// The folder that albums go into, or nil for the Downloads folder.
    var destination: () -> URL? = {
        guard let folder = WebSync.folder, (try? folder.checkResourceIsReachable()) == true else { return nil }
        return folder
    }

    var downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    /// Songs of an album that download at once.
    static let parallel = 3

    private var jobs: [String: AlbumJob] = [:]
    private var last: Task<Void, Never>?

    func job(_ id: String) -> AlbumJob? { jobs[id] }

    /// The files that the adds wrote, by the page of each song, while Muskey runs.
    private var written: [String: URL] = [:]

    /// The file that an add wrote for the song of a page, so a Play all of the list after it was added plays the
    /// album's songs instead of downloading them again.
    func writtenFile(for page: String) -> URL? {
        guard let file = written[Self.pageKey(page)], FileManager.default.fileExists(atPath: file.path) else { return nil }
        return file
    }

    /// A YouTube page by its video, which the playlist and the watch page name in different addresses.
    static func pageKey(_ page: String) -> String {
        URLComponents(string: page)?.queryItems?.first { $0.name == "v" }?.value ?? page
    }

    /// An album is being added, so the next one waits for it.
    var busy: Bool { jobs.values.contains { $0.started && !$0.status.done } }

    /// Adds the album of a link after the albums that are being added already, into the synced folder or into
    /// `folder`. A link that is being added into the same place gives the job that adds it.
    func add(_ link: String, quiet: Bool = false, into folder: URL? = nil) -> AlbumJob {
        if let running = jobs.values.first(where: { $0.link == link && $0.into == folder && !$0.status.done && !$0.cancelled }) { return running }
        let job = AlbumJob(link: link, quiet: quiet, into: folder)
        // An album that was added is asked about for a while after, by a phone that was in the background.
        jobs = jobs.filter { Date().timeIntervalSince(finished[$0.key] ?? Date()) < 3600 }
        jobs[job.id] = job
        let previous = last
        last = Task { @MainActor in
            await previous?.value
            await self.run(job)
        }
        onChange(job)
        return job
    }

    private var finished: [String: Date] = [:]

    /// Stops adding an album: the songs that download stop, no other song starts, and nothing more is written into the
    /// album's folder.
    func cancel(_ id: String) {
        guard let job = jobs[id], !job.status.done else { return }
        job.cancelled = true
        job.stop.set()
        log.info("adding an album was stopped")
    }

    private func update(_ job: AlbumJob, _ change: (inout AlbumStatus) -> Void) {
        change(&job.status)
        onChange(job)
    }

    private func end(_ job: AlbumJob, error: String? = nil) {
        if let error { log.error("adding an album failed: \(error, privacy: .public)") }
        finished[job.id] = Date()
        update(job) {
            $0.done = true
            $0.error = error
            $0.progress = error == nil ? 1 : $0.progress
        }
    }

    /// Ends an album that was stopped before every song was tried: the songs that downloaded wait again with what
    /// they have on disk, which the next add of the album goes on from.
    private func stop(_ job: AlbumJob) {
        log.info("adding an album stopped")
        finished[job.id] = Date()
        update(job) {
            $0.stop()
            $0.error = "Stopped"
        }
    }

    /// The folder that an album's songs download into before they are written into the album: one for each link and
    /// destination, kept when the add stops or fails, so the next add of the same album takes the songs that are
    /// whole from there and continues the ones that aren't.
    static func workFolder(for job: AlbumJob) -> URL {
        let key = job.link + "|" + (job.into?.path ?? "")
        let hash = SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return works.appending(path: hash)
    }

    static var works: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Muskey/Albums")
    }

    /// Removes the work folders of albums that nobody added again for a week.
    private static func clearOldWork(except kept: URL) {
        let fm = FileManager.default
        let old = Date().addingTimeInterval(-7 * 24 * 3600)
        for folder in (try? fm.contentsOfDirectory(at: works, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where folder != kept {
            let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < old { try? fm.removeItem(at: folder) }
        }
    }

    private func run(_ job: AlbumJob) async {
        let started = Date()
        job.started = true
        update(job) { _ in }
        guard !job.cancelled else { return stop(job) }
        guard let downloader = Downloader.find() else { return end(job, error: "Adding an album needs yt-dlp. Install it from the HUD with Open URL") }
        let plan: AlbumPlan
        do {
            plan = try await AlbumReader.plan(for: job.link, downloader: downloader)
        } catch {
            return end(job, error: error.localizedDescription)
        }
        guard !job.cancelled else { return stop(job) }
        let root = job.into ?? destination()
        let folder: URL
        if let root {
            folder = root.appending(path: AlbumNames.folder(albumArtist: plan.artist, album: plan.title))
        } else {
            folder = downloads.appending(path: AlbumNames.downloadsFolder(albumArtist: plan.artist, album: plan.title))
        }
        job.folder = folder
        update(job) {
            $0.title = plan.title
            $0.artist = plan.artist
            $0.total = plan.songs.count
            $0.synced = root != nil && job.into == nil
            $0.folder = root != nil ? AlbumNames.folder(albumArtist: plan.artist, album: plan.title) : folder.lastPathComponent
            $0.progress = 0
        }
        log.info("adding an album of \(plan.songs.count) songs into \(root != nil ? "the synced folder" : "Downloads", privacy: .public)")

        // Songs that the library has, and songs of the same artist in the folder that the album goes into.
        let artistFolder = (root ?? downloads).appending(path: AlbumNames.safeName(plan.artist))
        var library = job.into == nil ? await librarySongs() : []
        if root != nil { library += await AlbumDownload.songs(in: artistFolder) } else { library += await AlbumDownload.songs(in: folder) }
        // The titles of a large library take seconds to clean up, which would stop the HUD if they ran on the main thread.
        let titles = plan.songs.map { (title: $0.tags.title, artist: $0.tags.artist) }
        let pending = await Task.detached(priority: .userInitiated) { [library] in
            let known = AlbumNames.Known(library)
            return titles.indices.filter { !known.contains(titles[$0]) }
        }.value
        guard !job.cancelled else { return stop(job) }
        let skipped = plan.songs.count - pending.count
        let left = Set(pending)
        update(job) { $0.list(plan.songs.map { ($0.tags.title, $0.link) }, skipped: Set(plan.songs.indices).subtracting(left)) }

        async let cover = AlbumReader.cover(plan.covers)
        let work = Self.workFolder(for: job)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        Self.clearOldWork(except: work)

        // Each song's name in the album, known before it downloads, so the iPhone knows where each one lands.
        let discs = Set(plan.songs.map(\.tags.disc)).count
        let names = plan.songs.map { song in
            AlbumNames.fileName(title: song.tags.title, track: song.tags.track, disc: song.tags.disc, discs: max(song.tags.discs, discs))
        }
        let albumFolder = AlbumNames.folder(albumArtist: plan.artist, album: plan.title)
        let synced = root != nil && job.into == nil
        let state = AlbumRun(pending: pending, job: job)
        state.onStart = { [weak self] index in self?.update(job) { $0.downloading(index) } }
        state.onPart = { [weak self] index, part in self?.update(job) { $0.downloading(index, part: part) } }
        state.onDone = { [weak self] index in self?.update(job) { $0.finished(index, file: synced ? albumFolder + "/" + names[index] : nil) } }
        state.onFail = { [weak self] index in self?.update(job) { $0.failed(index) } }
        let workers = (0 ..< min(Self.parallel, max(1, pending.count))).map { _ in
            Task { @MainActor in
                while let index = state.next() { await state.download(index, of: plan, into: work, downloader: downloader) }
            }
        }
        for worker in workers { await worker.value }
        guard !job.cancelled else { return stop(job) }

        // The year that the pages give, the same for every song, once they are all known.
        let downloaded = state.downloaded
        let year = AlbumNames.year(downloaded.values.map { $0.info?.year })
        let art = await cover
        var added = 0
        for index in downloaded.keys.sorted() {
            guard !job.cancelled else { return stop(job) }
            guard let (file, _) = downloaded[index] else { continue }
            var tags = plan.songs[index].tags
            tags.year = year
            tags.discs = max(tags.discs, discs)
            if let target = await AlbumNames.write(file, tags: tags, cover: art, to: folder.appending(path: names[index])) {
                added += 1
                if let page = plan.songs[index].link { written[Self.pageKey(page)] = target }
                AlbumRun.forget(index, in: work)
            } else {
                update(job) { $0.failed(index) }
            }
        }
        let failed = job.status.failed
        log.info("\(String(format: "added an album in %.1f s: %d songs added, %d in the library already, %d failed, cover %@", Date().timeIntervalSince(started), added, skipped, failed, art.map { "\($0.count) bytes" } ?? "missing"), privacy: .public)")
        if failed > 0 {
            return end(job, error: failed == 1 ? "1 song couldn't be downloaded" : "\(failed) songs couldn't be downloaded")
        }
        // Every song is in the album, so nothing is left to continue.
        try? FileManager.default.removeItem(at: work)
        end(job)
    }

    /// The songs of the folders in Settings > Remote, as the iPhone app lists them.
    nonisolated static func macLibrary() async -> [(title: String, artist: String?)] {
        let index = await WebRemote.shared.folderIndex()
        let listing = await WebLibrary.shared.listing(index) { songs in await MainActor.run { WebRemote.shared.known(songs) } }
        return listing.songs.map { ($0.title, $0.artist) }
    }
}

/// The downloads of one album's songs, which a few workers take from in turn. A song that downloaded whole before, in
/// an add of the same album that stopped or failed, is taken from the work folder without downloading it again.
@MainActor private final class AlbumRun {
    private var queue: ArraySlice<Int>
    private(set) var downloaded: [Int: (file: URL, info: AlbumDownload.Info?)] = [:]
    private var updated = false
    var onStart: (Int) -> Void = { _ in }
    var onPart: (Int, Double) -> Void = { _, _ in }
    var onDone: (Int) -> Void = { _ in }
    var onFail: (Int) -> Void = { _ in }

    private let job: AlbumJob

    init(pending: [Int], job: AlbumJob) {
        queue = pending[...]
        self.job = job
    }

    func next() -> Int? { job.cancelled ? nil : queue.popFirst() }

    /// What is kept beside a song that downloaded whole: its file's name and what its page said.
    private struct Kept: Codable {
        var file: String
        var info: AlbumDownload.Info?
    }

    private static func keptURL(_ index: Int, in work: URL) -> URL { work.appending(path: "\(index + 1).done.json") }

    /// The song, when it downloaded whole in an earlier add of the album.
    private static func kept(_ index: Int, in work: URL) -> (file: URL, info: AlbumDownload.Info?)? {
        guard let data = try? Data(contentsOf: keptURL(index, in: work)), let kept = try? JSONDecoder().decode(Kept.self, from: data) else { return nil }
        let file = work.appending(path: kept.file)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return (file, kept.info)
    }

    /// Removes the download of a song that was written into the album, since it isn't needed again.
    static func forget(_ index: Int, in work: URL) {
        if let kept = kept(index, in: work) { try? FileManager.default.removeItem(at: kept.file) }
        try? FileManager.default.removeItem(at: keptURL(index, in: work))
    }

    func download(_ index: Int, of plan: AlbumPlan, into work: URL, downloader: URL) async {
        if let kept = Self.kept(index, in: work) {
            log.info("song \(index + 1) of the album downloaded before, taking it from there")
            downloaded[index] = kept
            return onDone(index)
        }
        onStart(index)
        var song = plan.songs[index]
        if song.link == nil { song.link = await AlbumReader.search(song, downloader: downloader) }
        guard !job.cancelled else { return }
        guard let link = song.link else {
            log.error("no video has the length of song \(index + 1) of the album")
            return onFail(index)
        }
        for attempt in 0 ..< 2 {
            let stop = job.stop
            let result = await AlbumDownload.run(link, into: work, name: String(index + 1), downloader: downloader, stopped: { stop.isSet }) { [weak self] part in
                Task { @MainActor [weak self] in
                    guard let self, downloaded[index] == nil, !job.cancelled else { return }
                    onPart(index, part)
                }
            }
            if let result {
                downloaded[index] = (result.file, result.info)
                if let data = try? JSONEncoder().encode(Kept(file: result.file.lastPathComponent, info: result.info)) {
                    try? data.write(to: Self.keptURL(index, in: work), options: .atomic)
                }
                return onDone(index)
            }
            // The song of an album that was stopped is neither failed nor tried again.
            guard !job.cancelled else { return }
            // Sites change faster than yt-dlp's releases, so the copy that Muskey installed updates itself once.
            guard attempt == 0, !updated, downloader == Downloader.installed else { break }
            updated = true
            _ = await LinkDownload.run(downloader, ["-U"], seconds: 120)
        }
        log.error("song \(index + 1) of the album couldn't be downloaded")
        onFail(index)
    }
}
