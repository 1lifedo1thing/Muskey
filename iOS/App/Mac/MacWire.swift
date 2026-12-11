import CryptoKit
import Foundation

/// The answers of the Mac's remote server, as the Mac app's WebRemote.swift, WebLibrary.swift and WebSync.swift write
/// them. Only the fields that the iPhone reads are decoded.
enum MacWire {
    /// `GET /api/hello`: the Mac's id and name, and where it can be reached.
    struct Hello: Codable, Equatable, Sendable {
        var id: String
        var name: String
        var version: String?
        var addresses: [String]
        var tailscale: String?
        var https: Bool
        var syncFolder: String?
        /// Missing on Macs that can't separate songs for the iPhone.
        var compute: Compute?
    }

    /// How fast the Mac separates a song, and whether it separates one now.
    struct Compute: Codable, Equatable, Sendable {
        /// Seconds of song separated in each second, learned from the Mac's last whole songs. Nil before the first.
        var stems: Double?
        var runs: Int
        var busy: Bool
        /// The models are loaded, so a separation starts at once.
        var warm: Bool?
        /// Seconds that loading the models took before a separation, when they weren't loaded.
        var startup: Double?
        /// Seconds of audio heard in each second for notes, for lyrics timing and for lyrics written by Whisper, learned
        /// from the Mac's last jobs.
        var notes: Double?
        var lyrics: Double?
        var writing: Double?
        /// The Mac has the models. Nil from a Mac that can't do notes or lyrics timing for the iPhone.
        var stemsModel: Bool?
        var notesModel: Bool?
        var lyricsModel: Bool?
        /// Whisper and the separation model are on the Mac, so it writes the lyrics of a song that no source has. Nil
        /// from a Mac that can't.
        var whisper: Bool?
        /// The Mac transcribes notes, times lyrics or writes lyrics for an iPhone now.
        var working: Bool?
        /// The Mac encodes the stems that it sends as AAC when they are asked for with `packed=aac`. Nil from a Mac that doesn't.
        var packedStems: Bool?
    }

    /// `POST /api/lyrics` with `"write": true`: the lines that Whisper heard in the vocals, with the second at which each
    /// one starts, and an empty line over a long pause in the singing.
    struct WrittenLyrics: Codable, Equatable, Sendable {
        var lines: [LyricLine]
        /// Words heard in the whole song.
        var words: Int
        var language: String?
    }

    /// `GET /api/library`: the songs of the Mac's music folders with their tags.
    struct Library: Codable, Sendable {
        var mac: String
        var id: String
        var folders: [String]
        var songs: [LibrarySong]
        /// Files whose tags the Mac hasn't read yet.
        var pending: Int
        var full: Bool
        /// The folder that is also the Mac's Synced folder, empty when none is. Missing from Macs too old to say.
        var synced: String?
    }

    /// `POST /api/library/trash`: what the Mac did with each path that the iPhone sent, songs of its folders and files
    /// of its Synced folder.
    struct Trashed: Codable, Equatable, Sendable {
        var moved: [String]
        var synced: [String]
        var missing: [String]
        var refused: [String]
    }

    struct LibrarySong: Codable, Equatable, Sendable {
        /// The Mac's id for the song, which its play, file, cover and stems requests take.
        var id: String
        /// The music folder by its name, then the path inside it.
        var path: String
        var title: String
        var artist: String?
        var album: String?
        var track: Int
        var disc: Int
        var duration: Double
        var size: Int64
        var modified: Double
        var hash: String?
        var cover: Bool
        var stems: Bool
        var key: String?
        var bpm: Double?
        var melodyLow: Double?
        var melodyHigh: Double?

        /// The song as the songs face lists it. Songs without tags are grouped under their folder's name.
        func song(macID: String) -> Song {
            let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
            return Song(id: "mac:\(macID):\(path)", source: .mac(macID: macID, songID: path), title: title,
                        artist: artist ?? folder, album: album ?? folder, trackNumber: track, discNumber: max(disc, 1),
                        duration: duration, size: size, key: key, bpm: bpm, melodyLow: melodyLow, melodyHigh: melodyHigh, contentHash: hash,
                        untagged: artist == nil, albumFromFolder: artist != nil && album == nil)
        }
    }

    /// `POST /api/link`: what a link holds, read by the Mac before anything downloads. A song has its own `link`; a
    /// playlist or an album lists its songs in `entries`, each with the link that downloads it.
    struct LinkDetails: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case song, list }

        struct Entry: Codable, Equatable, Sendable, Identifiable {
            var title: String
            var artist: String?
            /// Seconds.
            var duration: Double?
            var cover: String?
            /// The page of the song, or for a Spotify song a YouTube search that the Mac downloads the first result of.
            var link: String
            /// A Spotify song's URI. Its download is named as on Spotify, not as the video it comes from.
            var uri: String?

            var id: String { link }
        }

        var kind: Kind
        /// The site's name: YouTube, Spotify, SoundCloud.
        var site: String
        var title: String
        /// The artist of a song, or the owner of a list.
        var artist: String?
        var duration: Double?
        var cover: String?
        var link: String?
        var uri: String?
        /// How many songs the site says the list holds, which can be more than `entries`.
        var count: Int?
        var entries: [Entry]?

        /// The song itself as an entry, for a song link.
        var song: Entry? {
            guard kind == .song else { return nil }
            return Entry(title: title, artist: artist, duration: duration, cover: cover, link: link ?? "", uri: uri)
        }
    }

    /// The answer of `/api/link`.
    struct LinkAnswer: Codable, Equatable, Sendable {
        var details: LinkDetails?
        var error: String?
        /// `yt-dlp` when the Mac needs yt-dlp to read the link.
        var needs: String?
    }

    /// The names that a Spotify song's download is tagged with on the Mac.
    struct LinkNames: Equatable, Sendable {
        var title: String?
        var artist: String?
        var album: String?
        var cover: String?

        /// A Spotify song keeps the names that Spotify gives it, and the cover of its album.
        static func of(_ entry: LinkDetails.Entry, in details: LinkDetails) -> LinkNames? {
            guard entry.uri != nil else { return nil }
            let album = details.uri?.hasPrefix("spotify:album:") == true ? details.title : nil
            return LinkNames(title: entry.title, artist: entry.artist, album: album, cover: entry.cover)
        }
    }

    /// A job of the Mac, like a play or a download, which is asked about until it is done.
    struct Job: Codable, Sendable {
        var error: String?
        var message: String?
        var job: String?
        var step: String?
        var progress: Double?
        var done: Bool
        var file: String?
    }

    /// `GET /api/state`: the song that plays on the Mac.
    struct State: Codable, Sendable {
        var title: String?
        var artist: String?
        var app: String?
        var playing: Bool
        /// Muskey listens for the key now. Missing on older Macs.
        var listening: Bool?
        var key: String?
        var shift: Int
        var bpm: Double?
        var speed: Double
        var song: String?
        var position: Double?
        var duration: Double?
        var seekable: Bool
        var mac: String
        var source: String?
        var sourceApp: String?
        var listeners: Int?
        /// By the instrument's name in lowercase, for the instruments that don't play at 100%.
        var stemVolumes: [String: Double]?
        /// How far the Mac separated the song that plays, while it separates it. Missing on older Macs.
        var separating: Double?
    }

    /// `GET /api/sync`: the files of the Mac's Synced folder and the tombstones of the removed ones.
    struct SyncListing: Codable, Sendable {
        var name: String
        /// Made by the Mac for each folder that the setting points at. Missing from older Macs.
        var id: String?
        var files: [SyncEntry]
        var tombstones: [SyncTombstone]
        /// Files and folders that the Mac couldn't read this time, which the sync leaves alone. Missing from older Macs.
        var held: [String]?
    }
}

/// A hash of a file that stays the same when the file is copied: SHA-256 of its size, its first 256 KiB and its last
/// 256 KiB, as 32 hex digits. The Mac computes the same hash (ContentHash in its WebLibrary.swift).
enum ContentHash {
    static let edge = 256 * 1024

    static func of(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        var hasher = SHA256()
        hasher.update(data: Data("\(size)\n".utf8))
        do {
            try handle.seek(toOffset: 0)
            if size <= UInt64(edge * 2) {
                hasher.update(data: try handle.readToEnd() ?? Data())
            } else {
                hasher.update(data: try handle.read(upToCount: edge) ?? Data())
                try handle.seek(toOffset: size - UInt64(edge))
                hasher.update(data: try handle.read(upToCount: edge) ?? Data())
            }
        } catch {
            return nil
        }
        return hasher.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// Where the song that streams from the Mac is, from the Mac's last answer and the time since.
struct MacPlayback: Equatable, Sendable {
    /// The Mac's id of the song that plays, when it plays one of its folders.
    var song: String?
    var title: String?
    var playing: Bool
    var position: TimeInterval?
    var duration: TimeInterval?
    var speed: Double
    var shift: Int
    /// How far the Mac separated the song, while it separates it.
    var separating: Double? = nil
    /// The key that the Mac found for the song that the iPhone streams, once it isn't listening anymore.
    var key: String? = nil
    /// When the Mac answered.
    var at: Date

    /// The moment that is heard: the Mac's position moved on by the time since it answered, and on the iPhone a
    /// little behind, since the stream reaches it later.
    func heard(at now: Date = Date(), output: MacOutput?) -> TimeInterval {
        guard var position else { return 0 }
        if playing {
            position += now.timeIntervalSince(at) * speed
            if output == .iPhone { position -= MacPlayback.streamDelay * speed }
        }
        return max(0, min(position, duration ?? .infinity))
    }

    /// How long the iPhone hears the Mac's sound after the Mac plays it: the AAC encoder, the network and the buffer of
    /// the player.
    static let streamDelay: TimeInterval = 0.35
}
