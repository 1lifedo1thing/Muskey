import AVFoundation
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
    /// Add Album without a Mac: downloads the songs of an album that `known` doesn't have into the Muskey folder, in
    /// the same layout and with the same tags as the Mac writes, which the folder sync then carries to the Mac.
    func addAlbum(_ details: MacWire.LinkDetails, link: URL, known: [(title: String, artist: String?)],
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

    /// Finds the song's audio, downloads it with URLSession (or with yt-dlp for a stream without a single file), writes
    /// it as a tagged M4A and adds it to the library. iOS gives an app some time to finish when it leaves the screen,
    /// and the download asks for it, so a song keeps downloading while another app is in front.
    func timedDownload(link: URL, names: MacWire.LinkNames?, into destination: URL? = nil, addToLibrary: Bool = true,
                          progress: @Sendable @escaping (Double) -> Void) async throws -> PhoneDownload {
        let started = Date()
        let background = UIApplication.shared.beginBackgroundTask(withName: "Download a song") {}
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
        progress(0)
        var (page, _) = try await YTDLP.shared.audio(of: link)
        guard var audio = page.audio else { throw YTDLP.Failure.unsupported("no audio") }
        let folder = FileManager.default.temporaryDirectory.appending(path: "link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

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
                (bytes, fetchSeconds, waitSeconds) = try await LinkFetch.download(audio, to: source, progress: scaled)
            } catch LinkFetch.Failure.status(403) where YTDLP.solver == "auto" && YTDLPParse.siteName(link.absoluteString).hasPrefix("YouTube") {
                // YouTube can refuse the address that a client without JavaScript got. The address that the client
                // which solves the challenges gets is tried once.
                log.notice("the site refused the address, finding it again with the challenges solved")
                (page, _) = try await YTDLP.shared.audio(of: link, solving: true)
                guard let solved = page.audio, solved.isFile else { throw LinkFetch.Failure.status(403) }
                audio = solved
                source = folder.appending(path: "audio.\(audio.ext ?? "m4a")")
                (bytes, fetchSeconds, waitSeconds) = try await LinkFetch.download(audio, to: source, progress: scaled)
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
    /// and writes each one into `Artist/Album/01 Title.m4a` in the Muskey folder with the album's tags and cover. The
    /// album asks iOS for time to finish when the app leaves the screen, as a song does.
    func addAlbum(_ details: MacWire.LinkDetails, link: URL, known: [(title: String, artist: String?)],
                  progress: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus {
        let background = UIApplication.shared.beginBackgroundTask(withName: "Add an album") {}
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
        let entries = details.entries ?? []
        let plain = AlbumNames.kind(of: link.absoluteString) != .youtubePlaylist
        let songs = entries.map { entry -> (title: String, artist: String?) in
            if entry.artist?.isEmpty == false { return (AlbumNames.cleanTitle(entry.title), entry.artist) }
            return AlbumNames.song(title: entry.title, channel: nil, plain: plain)
        }
        let album = AlbumNames.albumTitle(details.title).isEmpty ? "Unknown Album" : AlbumNames.albumTitle(details.title)
        let albumArtist = AlbumNames.albumArtist(songs.map(\.artist), owner: details.artist)
        let folder = AlbumNames.folder(albumArtist: albumArtist, album: album)
        var status = AlbumStatus(id: UUID().uuidString, link: link.absoluteString, title: album, artist: albumArtist, total: entries.count,
                                 progress: 0, synced: true, folder: folder)
        let pending = songs.indices.filter { index in !known.contains { AlbumNames.sameSong($0, songs[index]) } }
        status.skipped = entries.count - pending.count
        status.completed = status.skipped
        progress(status)
        let cover = await Self.albumCover(details)
        let work = FileManager.default.temporaryDirectory.appending(path: "album-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        for index in pending {
            try Task.checkCancellation()
            let done = Double(status.completed), total = Double(max(1, entries.count))
            let snapshot = status
            do {
                guard let url = URL(string: entries[index].link) else { throw YTDLP.Failure.unsupported("no link") }
                let song = try await timedDownload(link: url, names: nil, into: work, addToLibrary: false) { part in
                    var moving = snapshot
                    moving.progress = (done + part) / total
                    progress(moving)
                }
                let tags = AlbumTags(title: songs[index].title, artist: songs[index].artist ?? albumArtist, album: album, albumArtist: albumArtist,
                                     track: index + 1, tracks: entries.count)
                let name = AlbumNames.fileName(title: tags.title, track: tags.track)
                let target = Library.folder.appending(path: folder).appending(path: name)
                if await AlbumNames.write(song.file, tags: tags, cover: cover, to: target) != nil { status.added += 1 } else { status.failed += 1 }
                try? FileManager.default.removeItem(at: song.file)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                log.error("a song of an album couldn't be downloaded: \(error.localizedDescription, privacy: .public)")
                status.failed += 1
            }
            status.completed += 1
            status.progress = Double(status.completed) / total
            if status.completed < entries.count { progress(status) }
        }
        await AppModel.shared?.library.scanLocal()
        status.done = true
        status.progress = 1
        if status.failed > 0 { status.error = status.failed == 1 ? "1 song couldn't be downloaded" : "\(status.failed) songs couldn't be downloaded" }
        return status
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
