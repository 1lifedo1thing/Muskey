import Foundation

/// Where a song's audio lives.
enum SongSource: Hashable, Codable, Sendable {
    /// A file in the app's Documents folder (On My iPhone › Muskey), by path relative to it.
    case local(path: String)
    /// A song in one of a paired Mac's folders, by the Mac's id and the song id that the Mac's API gives.
    case mac(macID: String, songID: String)
    /// Something that only plays on the Mac and streams to the iPhone: Spotify or another app's song.
    case macStream(macID: String)

    /// Path of a local file in the Muskey folder, or of a song in the Mac's folders.
    var path: String? {
        switch self {
        case let .local(path): path
        case let .mac(_, songID): songID
        case .macStream: nil
        }
    }
}

/// One song, wherever it lives. Tags come from the file (local) or the Mac's folder index.
struct Song: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var source: SongSource
    var title: String
    var artist: String
    var album: String
    var trackNumber: Int
    var discNumber: Int
    var duration: TimeInterval
    /// Size of the file in bytes, when known (Mac songs, for the copy-or-stream rule).
    var size: Int64
    /// Key that was detected or that the Mac knows, as a Muskey key name like "F#m" or "E".
    var key: String?
    var bpm: Double?
    /// The lowest and highest MIDI notes sung in the song, from the vocals (used by My voice).
    var melodyLow: Double?
    var melodyHigh: Double?
    /// Stable hash of the audio content, so per-song memory survives a copy from the Mac.
    var contentHash: String?
    /// True for a file with no artist tag, whose artist and album are then its folder's name. Nil when unknown.
    var untagged: Bool?

    var isLocal: Bool {
        if case .local = source { return true }
        return false
    }

    var macID: String? {
        switch source {
        case .local: nil
        case let .mac(macID, _), let .macStream(macID): macID
        }
    }

    /// Key used for per-song memory and recents: the content hash when known, else the id.
    var memoryKey: String { contentHash ?? id }

    var albumID: String { "\(artist.lowercased())\u{1F}\(album.lowercased())" }
}

/// An album as the songs face and CarPlay show it.
struct Album: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var artist: String
    var songs: [Song]
    /// Song whose cover stands for the album.
    var coverSong: Song? { songs.first }
    /// A folder of files without tags, named after the folder.
    var untagged: Bool { songs.allSatisfy { $0.untagged == true } }
}

/// Where the song that plays was started from, which decides what plays next.
enum PlaybackContext: Hashable, Codable, Sendable {
    case album(id: String)
    case artist(name: String)
    case recents
    case folder(id: String)
    case queue
    case search
    case single

    /// An album, an artist or a folder, which clears the Queue when it starts playing.
    var startsAfresh: Bool {
        switch self {
        case .album, .artist, .folder: true
        case .recents, .queue, .search, .single: false
        }
    }
}

/// The seven instruments of Muskey's stems, in the order of the Mac's stems cache planes.
enum Stem: Int, CaseIterable, Codable, Sendable, Identifiable {
    case bass = 0, drums, other, vocals, guitar, piano, winds

    var id: Int { rawValue }

    var name: String {
        switch self {
        case .bass: "Bass"
        case .drums: "Drums"
        case .other: "Other"
        case .vocals: "Vocals"
        case .guitar: "Guitar"
        case .piano: "Piano"
        case .winds: "Winds"
        }
    }

    /// Order of the instruments row on screen, as in the web remote.
    static let displayOrder: [Stem] = [.bass, .drums, .guitar, .piano, .vocals, .winds, .other]
}
