import AVFoundation
import CryptoKit
import Foundation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "yt-dlp")

/// Reads and downloads pasted links on the iPhone itself, with the yt-dlp inside the app, while no paired Mac answers.
/// A Mac that answers reads and downloads them instead.
@MainActor
protocol PhoneLinkService: AnyObject {
    /// What a link holds: a song, or the songs of a playlist or an album.
    func details(of link: URL) async throws -> MacWire.LinkDetails
    /// Downloads a link's song into the iPhone's Muskey folder, tagged with `names` when given.
    func download(link: URL, names: MacWire.LinkNames?, progress: @Sendable @escaping (Double) -> Void) async throws -> URL
    /// The links of the albums that YouTube Music finds for an artist and an album's title, best first.
    func albumLinks(searching query: String) async throws -> [URL]
    /// Add Album without a Mac: downloads the songs of an album that `known` doesn't have into the Muskey folder, in
    /// the same layout and with the same tags as the Mac writes, which the folder sync then carries to the Mac.
    /// `previous` is the status of an earlier add of the album that stopped, which this one goes on from.
    func addAlbum(_ details: MacWire.LinkDetails, link: URL, known: [(title: String, artist: String?)], previous: AlbumStatus?,
                  progress: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus
}

/// The times and sizes of a download on the iPhone, for the self-test.
struct PhoneDownload: Sendable {
    var file: URL
    var bytes: Int64
    var fetchSeconds: Double
    /// Seconds spent waiting for the site to send the file.
    var waitSeconds: Double
    var totalSeconds: Double
    var duration: Double
    var expectedDuration: Double?
    var format: String
    var byYTDLP: Bool
}

@MainActor
final class PhoneLinks: PhoneLinkService {
    static let shared = PhoneLinks()

    /// Reads a link with yt-dlp. A read takes a few seconds, and it asks iOS for time to finish when the app leaves the
    /// screen, as a download does.
    func details(of link: URL) async throws -> MacWire.LinkDetails {
        let background = UIApplication.shared.beginBackgroundTask(withName: "Read a link") {}
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
        return try await YTDLP.shared.details(of: link).details
    }

    func download(link: URL, names: MacWire.LinkNames?, progress: @Sendable @escaping (Double) -> Void) async throws -> URL {
        try await timedDownload(link: link, names: names, progress: progress).file
    }

    func albumLinks(searching query: String) async throws -> [URL] {
        let background = UIApplication.shared.beginBackgroundTask(withName: "Search for an album") {}
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
        return try await YTDLP.shared.albumLinks(searching: query, limit: FullAlbums.candidates)
    }

    /// Finds the song's audio, downloads it with URLSession (or with yt-dlp for a stream without a single file), writes
    /// it as a tagged M4A and adds it to the library. iOS gives an app some time to finish when it leaves the screen,
    /// and the download asks for it, so a song keeps downloading while another app is in front.
    /// With `keeping`, the audio downloads into that folder, which a download that stops leaves as it is, and the next
    /// download of the same song goes on from the part that it holds.
    func timedDownload(link: URL, names: MacWire.LinkNames?, into destination: URL? = nil, addToLibrary: Bool = true, keeping: URL? = nil,
                       progress: @Sendable @escaping (Double) -> Void) async throws -> PhoneDownload {
        let started = Date()
        let background = UIApplication.shared.beginBackgroundTask(withName: "Download a song") {}
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
        progress(0)
        var (page, _) = try await YTDLP.shared.audio(of: link)
        guard var audio = page.audio else { throw YTDLP.Failure.unsupported("no audio") }
        let folder = keeping ?? FileManager.default.temporaryDirectory.appending(path: "link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { if keeping == nil { try? FileManager.default.removeItem(at: folder) } }
        let resume = keeping != nil

        // Reading the page is the first tenth of the bar, and writing the M4A the last few percent.
        let scaled: @Sendable (Double) -> Void = { value in progress(0.1 + value * 0.85) }
        progress(0.1)
        var source: URL
        var bytes: Int64 = 0
        var fetchSeconds = 0.0, waitSeconds = 0.0
        var byYTDLP = false
        if audio.isFile {
            source = folder.appending(path: "audio.\(audio.ext ?? "m4a")")
            do {
                (bytes, fetchSeconds, waitSeconds) = try await LinkFetch.download(audio, to: source, resume: resume, progress: scaled)
            } catch LinkFetch.Failure.status(403) where YTDLP.solver == "auto" && YTDLPParse.siteName(link.absoluteString).hasPrefix("YouTube") {
                // YouTube can refuse the address that a client without JavaScript got. The address that the client
                // which solves the challenges gets is tried once.
                log.notice("the site refused the address, finding it again with the challenges solved")
                (page, _) = try await YTDLP.shared.audio(of: link, solving: true)
                guard let solved = page.audio, solved.isFile else { throw LinkFetch.Failure.status(403) }
                audio = solved
                source = folder.appending(path: "audio.\(audio.ext ?? "m4a")")
                (bytes, fetchSeconds, waitSeconds) = try await LinkFetch.download(audio, to: source, resume: resume, progress: scaled)
            }
        } else {
            byYTDLP = true
            let fetchStarted = Date()
            source = try await YTDLP.shared.download(link, into: folder, progress: scaled).file
            fetchSeconds = Date().timeIntervalSince(fetchStarted)
            bytes = Int64((try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }

        let named = Self.names(names, page: page)
        let cover = await Self.coverJPEG(named.cover)
        let ext = source.pathExtension.isEmpty ? (audio.ext ?? "m4a") : source.pathExtension
        let file = try await LinkFile.finish(source, ext: ext, names: named, cover: cover, into: destination ?? Library.folder)
        let duration = (try? await AVURLAssetDuration.seconds(of: file)) ?? 0
        if addToLibrary { await AppModel.shared?.library.scanLocal() }
        progress(1)
        let result = PhoneDownload(file: file, bytes: bytes, fetchSeconds: fetchSeconds, waitSeconds: waitSeconds, totalSeconds: Date().timeIntervalSince(started),
                                   duration: duration, expectedDuration: page.duration ?? audio.duration,
                                   format: "\(audio.formatID ?? "?") \(audio.ext ?? "?") \(audio.protocol ?? "?")", byYTDLP: byYTDLP)
        log.notice("downloaded \(file.lastPathComponent, privacy: .public): \(bytes, privacy: .public) bytes in \(String(format: "%.2f", fetchSeconds), privacy: .public) s, \(String(format: "%.1f", duration), privacy: .public) s long")
        return result
    }


    /// Downloads the songs one after the other, since the iPhone shares its network and battery with everything else,
    /// and writes each one into `Artist/Album/01 Title.m4a` in the Muskey folder with the album's tags and cover, as
    /// soon as it downloaded. An add that stops on a lost network, a full disk or a stop keeps the songs before it, and
    /// the part of the song that it stopped during. `previous` is the status of that add: the next add of the album
    /// takes the songs that it wrote as added, and goes on from the part that is kept.
    func addAlbum(_ details: MacWire.LinkDetails, link: URL, known: [(title: String, artist: String?)], previous: AlbumStatus?,
                  progress: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus {
        let entries = details.entries ?? []
        let plain = AlbumNames.kind(of: link.absoluteString) != .youtubePlaylist
        let songs = entries.map { entry -> (title: String, artist: String?) in
            if entry.artist?.isEmpty == false { return (AlbumNames.cleanTitle(entry.title), entry.artist) }
            return AlbumNames.song(title: entry.title, channel: nil, plain: plain)
        }
        let album = AlbumNames.albumTitle(details.title).isEmpty ? "Unknown Album" : AlbumNames.albumTitle(details.title)
        let albumArtist = AlbumNames.albumArtist(songs.map(\.artist), owner: details.artist)
        let folder = AlbumNames.folder(albumArtist: albumArtist, album: album)
        let places = songs.indices.map { folder + "/" + AlbumNames.fileName(title: songs[$0].title, track: $0 + 1) }
        let work = Self.albumWork(for: link)

        var status = AlbumStatus(id: previous?.id ?? UUID().uuidString, link: link.absoluteString, title: album, artist: albumArtist,
                                 synced: true, folder: folder)
        status.start(songs.indices.map { (songs[$0].title, entries[$0].link) }, places: places, previous: previous,
                     written: { FileManager.default.fileExists(atPath: Library.folder.appending(path: $0).path) },
                     known: { index in known.contains { AlbumNames.sameSong($0, songs[index]) } },
                     kept: { Self.keptPart(in: work.appending(path: "\($0 + 1)")) })

        let run = PhoneAlbumRun(status: status, report: progress)
        defer { run.end() }
        run.send()
        let cover = await Self.albumCover(details)
        for index in run.status.remaining {
            if Task.isCancelled { return run.stop("it was stopped", kept: [:]) }
            guard let url = URL(string: entries[index].link) else {
                run.failed(index)
                continue
            }
            let keeping = work.appending(path: "\(index + 1)")
            // The part kept from before shows from the start, rather than 0% until the page is read.
            let from = run.status.tracks?[index].progress ?? 0
            run.downloading(index)
            do {
                let song = try await timedDownload(link: url, names: nil, into: work, addToLibrary: false, keeping: keeping) { part in
                    Task { @MainActor in run.part(index, max(part, from)) }
                }
                let tags = AlbumTags(title: songs[index].title, artist: songs[index].artist ?? albumArtist, album: album, albumArtist: albumArtist,
                                     track: index + 1, tracks: entries.count)
                let target = Library.folder.appending(path: places[index])
                let wrote = await AlbumNames.write(song.file, tags: tags, cover: cover, to: target) != nil
                if wrote {
                    try? FileManager.default.removeItem(at: song.file)
                    try? FileManager.default.removeItem(at: keeping)
                    run.finished(index, file: places[index])
                } else if Self.diskFull() {
                    try? FileManager.default.removeItem(at: song.file)
                    return run.stop("the disk is full", kept: [:])
                } else {
                    run.failed(index)
                }
            } catch {
                if let reason = Self.stopReason(error) {
                    return run.stop(reason, kept: [index: Self.keptPart(in: keeping) ?? 0])
                }
                log.error("a song of an album couldn't be downloaded: \(error.localizedDescription, privacy: .public)")
                run.failed(index)
            }
        }
        await AppModel.shared?.library.scanLocal()
        status = run.status
        status.done = true
        if status.failed > 0 {
            status.error = status.failed == 1 ? "1 song couldn't be downloaded" : "\(status.failed) songs couldn't be downloaded"
        } else {
            status.progress = 1
            try? FileManager.default.removeItem(at: work)
        }
        return status
    }

    /// The folder that an album's songs download into, one for each link, which an add that stops leaves for the next
    /// add of the same album. iOS may empty it when the iPhone needs space, and the songs then download from the start.
    nonisolated static func albumWork(for link: URL) -> URL {
        let hash = SHA256.hash(data: Data(link.absoluteString.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Muskey/Albums/\(hash)")
    }

    /// The part of a song that an earlier add left in `folder`, as the share of the song's progress that it stands for.
    nonisolated static func keptPart(in folder: URL) -> Double? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        guard let share = files.lazy.compactMap({ LinkFetch.kept($0)?.share }).first else { return nil }
        // Reading the page is the first tenth of a song's progress, and writing the M4A the last few percent.
        return 0.1 + share * 0.85
    }

    /// Why an add stops at a failure, rather than counting the song as failed and going on to the next: the network
    /// went away, the disk is full, or the add was stopped. Nil for a failure of the song itself.
    nonisolated static func stopReason(_ error: Error) -> String? {
        if error is CancellationError { return "it was stopped" }
        if let failure = error as? YTDLP.Failure {
            switch failure {
            case .cancelled: return "it was stopped"
            case .network: return "the network went away"
            case .unsupported, .failed: return nil
            }
        }
        if let error = error as? URLError {
            let network: Set<URLError.Code> = [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost,
                                               .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff,
                                               .callIsActive, .secureConnectionFailed]
            if error.code == .cancelled { return "it was stopped" }
            if network.contains(error.code) { return "the network went away" }
            return nil
        }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileWriteOutOfSpaceError { return "the disk is full" }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOSPC) { return "the disk is full" }
        return nil
    }

    /// Less than 100 MB is left for the iPhone's files, which a song of an album may not fit in.
    nonisolated static func diskFull() -> Bool {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let values = try? documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage else { return false }
        return free < 100_000_000
    }

    /// The album's cover, square and at most as large as the Mac writes it, from Spotify's largest when it is one.
    private static func albumCover(_ details: MacWire.LinkDetails) async -> Data? {
        let addresses = [details.cover.map(AlbumNames.largeSpotifyCover), details.cover, details.entries?.first?.cover].compactMap { $0 }
        for address in addresses {
            guard let url = URL(string: address), url.scheme == "https",
                  let (data, response) = try? await URLSession.shared.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200,
                  data.count < 15_000_000, let jpeg = AlbumNames.coverJPEG(data)
            else { continue }
            return jpeg
        }
        return nil
    }

    /// A Spotify song keeps the names that Spotify gives it; a video is named from its page, as on the Mac.
    nonisolated static func names(_ given: MacWire.LinkNames?, page: YTDLPPage) -> LinkFile.Names {
        let named = YTDLPParse.song(page)
        let title = given?.title ?? named.title.map(YTDLPParse.plainTitle) ?? page.title ?? "Song"
        return LinkFile.Names(title: title, artist: given?.artist ?? named.artist, album: given?.album ?? page.album,
                              cover: given?.cover ?? YTDLPParse.cover(page.thumbnails, fallback: page.thumbnail))
    }

    /// The cover as JPEG, which M4A tags hold; YouTube's thumbnails are often WebP.
    private static func coverJPEG(_ address: String?) async -> Data? {
        guard let address, let url = URL(string: address), url.scheme == "https" else { return nil }
        guard let (data, response) = try? await URLSession.shared.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200,
              data.count < 10_000_000, let image = UIImage(data: data) else { return nil }
        return image.jpegData(compressionQuality: 0.9)
    }
}

enum AVURLAssetDuration {
    static func seconds(of file: URL) async throws -> Double {
        let duration = try await AVURLAsset(url: file).load(.duration)
        let seconds = CMTimeGetSeconds(duration)
        return seconds.isFinite ? seconds : 0
    }
}

/// The status of an album that the iPhone adds, which each song's progress changes. It is sent at most four times a
/// second, and every five seconds while nothing moves, so a song that stalls shows as slow.
@MainActor
final class PhoneAlbumRun {
    private(set) var status: AlbumStatus
    private let report: @Sendable (AlbumStatus) -> Void
    private var sent = Date.distantPast
    private var ticker: Task<Void, Never>?

    init(status: AlbumStatus, report: @escaping @Sendable (AlbumStatus) -> Void) {
        self.status = status
        self.report = report
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                send()
            }
        }
    }

    func send() {
        sent = Date()
        report(status.marked())
    }

    func downloading(_ index: Int) {
        status.downloading(index)
        send()
    }

    /// A part of a song came. One that comes after the song ended, or after the add stopped, is left out.
    func part(_ index: Int, _ value: Double) {
        guard status.tracks?.indices.contains(index) == true, status.tracks?[index].state == .downloading else { return }
        status.downloading(index, part: value)
        if Date().timeIntervalSince(sent) > 0.25 { send() }
    }

    func finished(_ index: Int, file: String) {
        status.finished(index, file: file)
        send()
    }

    func failed(_ index: Int) {
        status.failed(index)
        send()
    }

    /// Ends the add before every song was tried, keeping `kept` of the song that it stopped during.
    func stop(_ reason: String, kept: [Int: Double]) -> AlbumStatus {
        log.notice("adding an album stopped because \(reason, privacy: .public)")
        status.stop(kept: kept)
        status.error = "Stopped"
        send()
        return status
    }

    func end() { ticker?.cancel() }
}
