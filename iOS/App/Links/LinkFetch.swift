import AVFoundation
import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "yt-dlp")

/// Downloads a song's audio from the address that yt-dlp found, with the headers that it named. The file comes in
/// ranges: YouTube sends a whole file at about the speed that it plays, and each range of it at full speed.
final class LinkFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Failure: Error, LocalizedError {
        case status(Int)
        case empty

        var errorDescription: String? {
            switch self {
            case let .status(code): "The site answered \(code)"
            case .empty: "The site sent no audio"
            }
        }
    }

    /// The default range, as yt-dlp's for YouTube.
    static let defaultChunk: Int64 = 10 * 1024 * 1024

    private let handle: FileHandle
    private let lock = NSLock()
    private var continuation: CheckedContinuation<HTTPURLResponse, Error>?
    private var received: Int64 = 0
    private var writeError: Error?
    private var onData: ((Int64) -> Void)?

    private init(handle: FileHandle) {
        self.handle = handle
    }

    /// What is kept beside a part of a file, which tells whether a new address of the song gives the same file. The
    /// address itself expires within hours, and the format and size stay.
    struct Part: Codable, Equatable {
        var format: String?
        var size: Int64

        init?(_ audio: YTDLPAudio) {
            guard let size = audio.filesize, size > 0 else { return nil }
            format = audio.formatID
            self.size = Int64(size)
        }

        static func url(of file: URL) -> URL { file.appendingPathExtension("part.json") }
    }

    /// The share of `file` that an earlier download left, when its note says it is the same file as `audio`.
    static func kept(_ file: URL, as audio: YTDLPAudio? = nil) -> (bytes: Int64, share: Double)? {
        guard let data = try? Data(contentsOf: Part.url(of: file)), let part = try? JSONDecoder().decode(Part.self, from: data) else { return nil }
        if let audio, Part(audio) != part { return nil }
        let bytes = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        guard bytes > 0, bytes < part.size else { return nil }
        return (bytes, Double(bytes) / Double(part.size))
    }

    /// Downloads `audio` into `file` and returns how many bytes came and how long it took. With `resume`, a part of
    /// the same file that an earlier download left is kept, and the download goes on from its end.
    static func download(_ audio: YTDLPAudio, to file: URL, resume: Bool = false,
                         progress: @escaping @Sendable (Double) -> Void) async throws -> (bytes: Int64, seconds: Double, waited: Double) {
        guard let url = URL(string: audio.url) else { throw Failure.empty }
        var start: Int64 = 0
        if resume, let kept = kept(file, as: audio) {
            start = kept.bytes
            log.notice("going on from \(kept.bytes, privacy: .public) bytes that an earlier download left")
        } else {
            try? FileManager.default.removeItem(at: file)
            FileManager.default.createFile(atPath: file.path, contents: nil)
            if resume, let part = Part(audio), let note = try? JSONEncoder().encode(part) { try? note.write(to: Part.url(of: file)) }
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        if start > 0 {
            try handle.truncate(atOffset: UInt64(start))
            try handle.seekToEnd()
        }
        let fetch = LinkFetch(handle: handle)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 30 * 60
        let session = URLSession(configuration: configuration, delegate: fetch, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var waited = 0.0
        if let availableAt = audio.availableAt {
            let wait = min(60, availableAt - Date().timeIntervalSince1970)
            if wait > 0 {
                log.notice("waiting \(String(format: "%.1f", wait), privacy: .public) s until the site sends the file")
                try await Task.sleep(for: .seconds(wait))
                waited = wait
            }
        }
        let started = Date()
        let chunk = audio.chunk.map { Int64($0) } ?? defaultChunk
        var total: Int64? = audio.filesize.map { Int64($0) }
        var offset: Int64 = start
        while true {
            var request = URLRequest(url: url)
            for (name, value) in audio.headers { request.setValue(value, forHTTPHeaderField: name) }
            request.setValue("bytes=\(offset)-\(offset + chunk - 1)", forHTTPHeaderField: "Range")
            let base = offset
            fetch.onData = { received in
                guard let total, total > 0 else { return }
                progress(min(1, Double(base + received) / Double(total)))
            }
            let response = try await fetch.run(session.dataTask(with: request))
            let got = fetch.received
            switch response.statusCode {
            case 206:
                if let range = response.value(forHTTPHeaderField: "Content-Range"), let size = range.split(separator: "/").last.flatMap({ Int64($0) }) {
                    total = size
                }
            case 200:
                // The site sent the whole file and ignored the range. A part kept from before doesn't count then.
                if offset == start, start > 0 { try? FileManager.default.removeItem(at: Part.url(of: file)) }
                guard offset == 0 else { throw Failure.status(200) }
                total = got
            default:
                throw Failure.status(response.statusCode)
            }
            offset += got
            guard got > 0 else { break }
            if response.statusCode == 200 { break }
            if let total, offset >= total { break }
            if total == nil, got < chunk { break }
        }
        guard offset > 0 else { throw Failure.empty }
        try? FileManager.default.removeItem(at: Part.url(of: file))
        progress(1)
        return (offset - start, Date().timeIntervalSince(started), waited)
    }

    private func run(_ task: URLSessionDataTask) async throws -> HTTPURLResponse {
        received = 0
        writeError = nil
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { self.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        if status != 200, status != 206 {
            log.error("\(http?.url?.host() ?? "the site", privacy: .public) answered \(status, privacy: .public): \(String(describing: http?.allHeaderFields), privacy: .public)")
        }
        completionHandler(status == 200 || status == 206 ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try handle.write(contentsOf: data)
            received += Int64(data.count)
            onData?(received)
        } catch {
            writeError = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let continuation = lock.withLock { () -> CheckedContinuation<HTTPURLResponse, Error>? in
            defer { self.continuation = nil }
            return self.continuation
        }
        guard let continuation else { return }
        let response = task.response as? HTTPURLResponse
        if let writeError { return continuation.resume(throwing: writeError) }
        // A status that the response handler refused ends the task as cancelled; the status says more.
        if let response, response.statusCode != 200, response.statusCode != 206 { return continuation.resume(throwing: Failure.status(response.statusCode)) }
        if let error { return continuation.resume(throwing: error) }
        guard let response else { return continuation.resume(throwing: URLError(.badServerResponse)) }
        continuation.resume(returning: response)
    }
}

/// A downloaded song made ready for the library: an M4A with the right length and tags, named after its artist and
/// title, in the iPhone's Muskey folder.
enum LinkFile {
    struct Names: Equatable, Sendable {
        var title: String
        var artist: String?
        var album: String?
        var cover: String?
    }

    /// `Artist - Title`, without the characters that a file name can't hold.
    static func baseName(_ names: Names) -> String {
        let artist = names.artist?.trimmingCharacters(in: .whitespaces) ?? ""
        var name = artist.isEmpty ? names.title : "\(artist) - \(names.title)"
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        name = name.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if name.isEmpty { name = "Song" }
        return String(name.prefix(120))
    }

    /// Writes the audio into an M4A in `folder` without converting it: YouTube's DASH M4A reads as twice its length
    /// until it is written again, as on the Mac. The title, artist, album and cover go into its tags. The audio of a
    /// video is converted to AAC. A file that can't be written as M4A, like an MP3, is moved as it is.
    static func finish(_ source: URL, ext: String, names: Names, cover: Data?, into folder: URL) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = baseName(names)
        let asset = AVURLAsset(url: source)
        let video = ((try? await asset.loadTracks(withMediaType: .video)) ?? []).isEmpty == false
        if let export = AVAssetExportSession(asset: asset, presetName: video ? AVAssetExportPresetAppleM4A : AVAssetExportPresetPassthrough) {
            export.metadata = metadata(names, cover: cover)
            // Written under a hidden name and renamed once whole, so the folder sync never sends half a file, and
            // the rename never replaces a file that took the name in between.
            let hidden = folder.appending(path: ".muskey-\(UUID().uuidString).m4a")
            defer { try? FileManager.default.removeItem(at: hidden) }
            do {
                try await export.export(to: hidden, as: .m4a)
                let target = MacLink.unique(folder.appending(path: "\(base).m4a"))
                try FileManager.default.moveItem(at: hidden, to: target)
                try? FileManager.default.removeItem(at: source)
                return target
            } catch {
                log.error("writing an M4A failed, keeping the \(ext, privacy: .public) file: \(error.localizedDescription, privacy: .public)")
            }
        }
        let kept = MacLink.unique(folder.appending(path: "\(base).\(ext.isEmpty ? "m4a" : ext)"))
        try FileManager.default.moveItem(at: source, to: kept)
        return kept
    }

    static func metadata(_ names: Names, cover: Data?) -> [AVMetadataItem] {
        func item(_ identifier: AVMetadataIdentifier, _ value: (any NSCopying & NSObjectProtocol)?) -> AVMetadataItem? {
            guard let value else { return nil }
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value
            if identifier == .commonIdentifierArtwork { item.dataType = kCMMetadataBaseDataType_JPEG as String }
            return item
        }
        return [
            item(.commonIdentifierTitle, names.title as NSString),
            item(.commonIdentifierArtist, names.artist.flatMap { $0.isEmpty ? nil : $0 as NSString }),
            item(.commonIdentifierAlbumName, names.album.flatMap { $0.isEmpty ? nil : $0 as NSString }),
            item(.commonIdentifierArtwork, cover as NSData?),
        ].compactMap { $0 }
    }
}
