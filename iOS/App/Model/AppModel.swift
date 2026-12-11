import AVFoundation
import Foundation
import Observation
import os
import UIKit

let libraryLog = Logger(subsystem: "com.lowtechguys.Muskey", category: "Library")

/// Which side of the page is up.
enum Face: Equatable { case player, songs }

/// What the disc shows on the player face.
enum DiscFace: Equatable { case record, lyrics, tracks }

/// The Song title setting, with the same four places as the web remote.
enum SongTitlePlace: String, CaseIterable, Codable, Identifiable {
    case below, cover, top, grooves
    var id: String { rawValue }
    var name: String {
        switch self {
        case .below: "Below record"
        case .cover: "On cover"
        case .top: "Top row"
        case .grooves: "Grooves"
        }
    }
}

/// How the page turns between the player and the songs. Every style ends with a fast spring that doesn't bounce.
enum PageTurnStyle: String, CaseIterable, Identifiable {
    case slide, tilt, zoom, flip
    var id: String { rawValue }
    var name: String { rawValue.capitalized }
}

/// What the two buttons beside Play in the dock skip: 5 seconds back and forward, or to the previous and next song. A
/// swipe up or down on either of them flips both to the other pair.
enum SkipButtons: String, CaseIterable, Identifiable {
    case seconds, songs
    var id: String { rawValue }
    var name: String {
        switch self {
        case .seconds: "5 seconds"
        case .songs: "Songs"
        }
    }
}

/// How songs of a Mac's folders play on the iPhone, while the Mac's output is the iPhone. Download copies a song before
/// it plays when it arrives quickly, and otherwise behind the stream, and the copy stays in the cache for a week.
/// Stream only plays the Mac's sound, and copies nothing. Copies that are on the iPhone already play in both.
enum MacSongs: String, CaseIterable, Identifiable {
    case download, stream
    var id: String { rawValue }
    var name: String {
        switch self {
        case .download: "Download"
        case .stream: "Stream"
        }
    }
}

/// Settings of the gear sheet, stored in UserDefaults.
@MainActor @Observable
final class AppSettings {
    var songTitle: SongTitlePlace { didSet { save("songTitle", songTitle.rawValue) } }
    var pageTurn: PageTurnStyle { didSet { save("pageTurn", pageTurn.rawValue) } }
    var skipButtons: SkipButtons { didSet { save("skipButtons", skipButtons.rawValue) } }
    /// Mac songs at most this size (and fast enough to arrive in about 3 seconds) are copied before they play.
    var sizeLimitMB: Int { didSet { save("sizeLimitMB", sizeLimitMB) } }
    var lyricsScreen: Bool { didSet { save("lyricsScreen", lyricsScreen) } }
    var dashboardLiveActivity: Bool { didSet { save("dashboardLiveActivity", dashboardLiveActivity) } }
    /// Path of the Mac folder that syncs with the Muskey folder, as the Mac names it.
    var syncedFolder: String? { didSet { save("syncedFolder", syncedFolder) } }
    /// The order of the albums in CarPlay's grids, which hold fewer albums than most libraries have.
    var carPlayAlbums: AlbumOrder { didSet { save("carPlayAlbums", carPlayAlbums.rawValue) } }
    /// The order of the albums on the songs face, set from the albums' heading.
    var songsAlbums: AlbumOrder { didSet { save("songsAlbums", songsAlbums.rawValue) } }
    /// The grid or the vinyl cabinet on the songs face, or the one that suits the order.
    var albumView: AlbumView { didSet { save("albumView", albumView.rawValue) } }
    /// Songs of a Mac's folders are copied to the iPhone as they play, or only streamed from the Mac.
    var macSongs: MacSongs { didSet { save("macSongs", macSongs.rawValue) } }
    /// Setup showed once, on the first launch, or was skipped.
    var setupShown: Bool { didSet { save("setupShown", setupShown) } }
    /// How many times the dock opened with the wide Transcribe button in it. From the fourth time it is a pill beside
    /// Instruments, which opens the wide button again.
    var transcribeSeen: Int { didSet { save("transcribeSeen", transcribeSeen) } }
    /// Songs, albums, artists and folders left out of the songs face and CarPlay, newest last. AppModel's `hide` and
    /// `unhide` change it, since the library filters with a copy.
    var hidden: [HiddenItem] { didSet { save("hidden", try? JSONEncoder().encode(hidden)) } }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        songTitle = SongTitlePlace(rawValue: defaults.string(forKey: "songTitle") ?? "") ?? .below
        pageTurn = PageTurnStyle(rawValue: defaults.string(forKey: "pageTurn") ?? "") ?? .slide
        skipButtons = SkipButtons(rawValue: defaults.string(forKey: "skipButtons") ?? "") ?? .seconds
        sizeLimitMB = defaults.object(forKey: "sizeLimitMB") as? Int ?? 10
        lyricsScreen = defaults.object(forKey: "lyricsScreen") as? Bool ?? true
        dashboardLiveActivity = defaults.object(forKey: "dashboardLiveActivity") as? Bool ?? true
        syncedFolder = defaults.string(forKey: "syncedFolder")
        carPlayAlbums = AlbumOrder(rawValue: defaults.string(forKey: "carPlayAlbums") ?? "") ?? .smart
        songsAlbums = AlbumOrder(rawValue: defaults.string(forKey: "songsAlbums") ?? "") ?? .alphabetical
        albumView = AlbumView(rawValue: defaults.string(forKey: "albumView") ?? "") ?? .automatic
        macSongs = MacSongs(rawValue: defaults.string(forKey: "macSongs") ?? "") ?? .download
        setupShown = defaults.bool(forKey: "setupShown")
        transcribeSeen = defaults.integer(forKey: "transcribeSeen")
        hidden = defaults.data(forKey: "hidden").flatMap { try? JSONDecoder().decode([HiddenItem].self, from: $0) } ?? []
    }

    private func save(_ key: String, _ value: Any?) { defaults.set(value, forKey: key) }
}

/// What Muskey remembers about one song: key shift, tempo and instrument volumes.
struct SongMemory: Codable, Equatable, Sendable {
    var semitones: Int = 0
    var speed: Double = 1
    var volumes: [Int: Float] = [:]
    var saved: Date = .now
    /// Half or double the detected BPM, as a swipe on the BPM set it (0.5, 2, 4…). Optional, so older files decode.
    var bpmScale: Double?

    var isDefault: Bool {
        semitones == 0 && abs(speed - 1) < 0.001 && volumes.values.allSatisfy { abs($0 - 1) < 0.001 } && (bpmScale ?? 1) == 1
    }
}

/// Per-song memory, kept in Application Support as JSON, keyed by `Song.memoryKey`.
@MainActor
final class SongMemoryStore {
    private(set) var entries: [String: SongMemory] = [:]
    private let url: URL

    init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("song-memory.json")) {
        self.url = url
        if let data = try? Data(contentsOf: url), let e = try? JSONDecoder().decode([String: SongMemory].self, from: data) { entries = e }
    }

    subscript(_ song: Song) -> SongMemory? { entries[song.memoryKey] }

    func save(_ memory: SongMemory, for song: Song) {
        if memory.isDefault { entries[song.memoryKey] = nil } else { entries[song.memoryKey] = memory }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: url, options: .atomic)
    }
}

/// The songs on the iPhone and on the current Mac, grouped the way the songs face and CarPlay show them.
@MainActor @Observable
final class Library {
    var localSongs: [Song] = [] { didSet { songsChanged() } }
    var macSongs: [Song] = [] { didSet { songsChanged() } }
    /// What Settings > Hidden lists, which the albums, the artists, Recents, the folders and search leave out. The
    /// Queue and the song ids still find a hidden song.
    var hidden = HiddenSet() { didSet { if hidden != oldValue { songsChanged() } } }
    /// Albums grouped under artist names, artists sorted by name, albums by title. Folders of files without tags, often
    /// named by a date, come after the artists from tags. Built once when the songs change, not on every read: the
    /// songs face, CarPlay and the player read it many times a second while they draw.
    private(set) var artists: [(name: String, albums: [Album])] = []
    /// Every song by id, local songs first, rebuilt with `artists`.
    private var byID: [String: Song] = [:]
    /// The id of the Singles or Live that lists each song in one, by song id, rebuilt with `artists`.
    private var shelfIDs: [String: String] = [:]
    /// The track numbers of the songs of albums whose whole album was read, by album id and the song's match key, for
    /// the songs that were downloaded one at a time before it and have no number of their own.
    var trackHints: [String: [String: Int]] = [:] {
        didSet {
            UserDefaults.standard.set(trackHints, forKey: "albumTrackHints")
            songsChanged()
        }
    }
    /// What the last scan read from each file of the Muskey folder, by path.
    @ObservationIgnored private var index: [String: ScannedFile]?
    /// Ids of recently played songs, newest first.
    var recentIDs: [String] = [] { didSet { UserDefaults.standard.set(recentIDs, forKey: "recents") } }
    /// How many songs of each album started playing, by album id, counted on this iPhone.
    var albumPlays: [String: Int] = [:] { didSet { UserDefaults.standard.set(albumPlays, forKey: "albumPlays") } }
    /// Ids in the Queue, in play order.
    var queueIDs: [String] = [] { didSet { UserDefaults.standard.set(queueIDs, forKey: "queue") } }
    var scanning = false
    /// Bumped each time the songs change, for lists that keep what they found among them until they do.
    private(set) var generation = 0

    init() {
        recentIDs = UserDefaults.standard.stringArray(forKey: "recents") ?? []
        albumPlays = UserDefaults.standard.dictionary(forKey: "albumPlays") as? [String: Int] ?? [:]
        queueIDs = UserDefaults.standard.stringArray(forKey: "queue") ?? []
        trackHints = UserDefaults.standard.dictionary(forKey: "albumTrackHints") as? [String: [String: Int]] ?? [:]
    }

    var allSongs: [Song] { localSongs + macSongs }

    /// The songs that aren't hidden, and the iPhone's among them.
    var visibleSongs: [Song] { hidden.isEmpty ? allSongs : allSongs.filter { !hides($0) } }
    var visibleLocalSongs: [Song] { hidden.isEmpty ? localSongs : localSongs.filter { !hides($0) } }

    func song(id: String) -> Song? { byID[id] }

    var recents: [Song] { recentIDs.compactMap { song(id: $0) }.filter { !hides($0) } }
    var queue: [Song] { queueIDs.compactMap { song(id: $0) } }

    /// A hidden song, or one of a hidden album, artist or folder, Singles and Live included.
    func hides(_ song: Song) -> Bool { hidden.hides(song, shelf: shelfIDs[song.id]) }

    /// The album that lists the song: its Singles or Live, or the album of its tags.
    func albumID(of song: Song) -> String { shelfIDs[song.id] ?? song.albumID }

    func album(of song: Song) -> Album? { album(id: albumID(of: song)) }

    private func songsChanged() {
        let all = allSongs
        byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // The copies are matched against every iPhone song, hidden ones too, so hiding the iPhone's copy of a synced
        // song hides the Mac's copy with it.
        let shown = localSongs + Self.withoutCopies(macSongs, of: localSongs)
        // Shelves are found among all the songs, hidden ones too, so hiding one song of an album doesn't move the
        // others of it to Singles.
        let shelves = AlbumShelves.shelves(of: shown)
        shelfIDs = shelves.reduce(into: [:]) { ids, entry in
            if let song = byID[entry.key] { ids[entry.key] = AlbumShelves.id(artist: song.artist, shelf: entry.value) }
        }
        artists = Self.artists(of: hidden.isEmpty ? shown : shown.filter { !hides($0) }, shelves: shelves, hints: trackHints)
        generation += 1
    }

    /// The Mac songs that have no copy in the iPhone's Muskey folder. A sync copies the Mac's Synced folder to the
    /// iPhone while the Mac keeps listing the same files, so without this every synced song shows twice in its album.
    /// The iPhone's copy is the one kept, since it plays without the Mac. Recents and the Queue still find the Mac's
    /// entry by its id, and the Mac's folders still list it.
    nonisolated static func withoutCopies(_ macSongs: [Song], of localSongs: [Song]) -> [Song] {
        guard !localSongs.isEmpty, !macSongs.isEmpty else { return macSongs }
        let hashes = Set(localSongs.compactMap(\.contentHash))
        let files = Set(localSongs.compactMap(fileKey))
        return macSongs.filter { song in
            if let hash = song.contentHash, hashes.contains(hash) { return false }
            if let key = fileKey(song), files.contains(key) { return false }
            return true
        }
    }

    /// The file name and size of a song, which match between a Mac song and its synced copy while the Mac hasn't
    /// hashed the file yet.
    private nonisolated static func fileKey(_ song: Song) -> String? {
        guard song.size > 0, let path = song.source.path else { return nil }
        return "\((path as NSString).lastPathComponent)\u{1F}\(song.size)"
    }

    /// The albums of the songs under their artists. A song in `shelves` is listed in its artist's Singles or Live, by
    /// title, which come after the artist's albums. A song without a track number takes the one that `hints` holds
    /// for it in its album.
    static func artists(of songs: [Song], shelves: [String: AlbumShelf] = [:],
                        hints: [String: [String: Int]] = [:]) -> [(name: String, albums: [Album])] {
        let byAlbum = Dictionary(grouping: songs) { song in
            shelves[song.id].map { AlbumShelves.id(artist: song.artist, shelf: $0) } ?? song.albumID
        }
        let albums = byAlbum.map { id, songs -> Album in
            if let shelf = shelves[songs[0].id] {
                return Album(id: id, title: shelf.title, artist: songs[0].artist,
                             songs: songs.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }, shelf: shelf)
            }
            let albumHints = hints[id] ?? [:]
            func track(_ song: Song) -> Int {
                guard song.trackNumber == 0, !albumHints.isEmpty else { return song.trackNumber }
                return albumHints[AlbumNames.matchKey(song.title, artist: song.artist)] ?? 0
            }
            return Album(id: id, title: songs[0].album, artist: songs[0].artist,
                         songs: songs.sorted { ($0.discNumber, track($0), $0.title) < ($1.discNumber, track($1), $1.title) })
        }
        return Dictionary(grouping: albums, by: \.artist)
            .map { (name: $0.key, albums: $0.value.sorted { a, b in
                // The albums of the tags first, then Singles, then Live.
                func place(_ album: Album) -> Int { album.shelf.flatMap { AlbumShelf.allCases.firstIndex(of: $0) }.map { $0 + 1 } ?? 0 }
                if place(a) != place(b) { return place(a) < place(b) }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }) }
            .sorted { a, b in
                let (aFolder, bFolder) = (a.albums.allSatisfy(\.untagged), b.albums.allSatisfy(\.untagged))
                if aFolder != bFolder { return bFolder }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    func album(id: String) -> Album? { artists.lazy.flatMap(\.albums).first { $0.id == id } }

    /// Songs of an artist, album by album, in track order.
    func songs(ofArtist name: String) -> [Song] { artists.first { $0.name == name }?.albums.flatMap(\.songs) ?? [] }

    func addRecent(_ song: Song) {
        recentIDs.removeAll { $0 == song.id }
        recentIDs.insert(song.id, at: 0)
        if recentIDs.count > 50 { recentIDs.removeLast(recentIDs.count - 50) }
        albumPlays[albumID(of: song), default: 0] += 1
    }

    /// How often an album played: its counted plays, and at least one for an album with a song in Recents, which
    /// covers the plays from before the count.
    func plays(of album: Album) -> Int {
        let counted = albumPlays[album.id] ?? 0
        if counted > 0 { return counted }
        return recents.contains { albumID(of: $0) == album.id } ? 1 : 0
    }

    func enqueue(_ songs: [Song]) { queueIDs.append(contentsOf: songs.map(\.id)) }

    /// The iPhone's Muskey folder: On My iPhone › Muskey.
    static var folder: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    nonisolated static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf", "alac", "mp4", "m4v", "mov", "ogg", "opus"]

    /// Lists the audio files of the Muskey folder with their tags. The songs of the last scan show at once from an index
    /// in Caches, and only the files that are new or changed since are read again, away from the main thread.
    func scanLocal() async {
        scanning = true
        let started = Date()
        defer { scanning = false }
        let root = Self.folder
        let previous: [String: ScannedFile]
        if let index {
            previous = index
        } else {
            previous = await Task.detached(priority: .userInitiated) { Self.loadIndex() }.value
            if localSongs.isEmpty, !previous.isEmpty {
                localSongs = SongAnalysisStore.shared.apply(to: Self.songs(in: previous))
                libraryLog.info("Library: \(self.localSongs.count) songs from the index in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            }
        }
        let (scanned, read) = await Task.detached(priority: .userInitiated) { await Self.scan(root, previous: previous) }.value
        index = scanned
        let songs = SongAnalysisStore.shared.apply(to: Self.songs(in: scanned))
        if songs != localSongs { localSongs = songs }
        if scanned != previous { Task.detached(priority: .utility) { Self.saveIndex(scanned) } }
        libraryLog.info("Library: \(self.localSongs.count) songs in \(Int(Date().timeIntervalSince(started) * 1000)) ms, \(read) files read")
    }

    /// What a scan read from one file. A file with the same size and modification date isn't read again.
    struct ScannedFile: Codable, Equatable, Sendable {
        var size: Int64
        var modified: Double
        var song: Song
    }

    /// The second index. The first one was written before the track and disc numbers of M4A files were read, so every
    /// song in it has track 0 and its albums are in the order of their titles.
    private nonisolated static var indexURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("library-index-2.json")
    }

    private nonisolated static var firstIndexURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("library-index.json")
    }

    private nonisolated static func loadIndex() -> [String: ScannedFile] {
        let decode = { (url: URL) in (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: ScannedFile].self, from: $0) } }
        if let index = decode(indexURL) { return index }
        // The songs of the first index show at once, and with no date that matches, every file is read again.
        guard var index = decode(firstIndexURL) else { return [:] }
        for rel in index.keys { index[rel]?.modified = -1 }
        return index
    }

    private nonisolated static func saveIndex(_ index: [String: ScannedFile]) {
        try? JSONEncoder().encode(index).write(to: indexURL, options: .atomic)
        try? FileManager.default.removeItem(at: firstIndexURL)
    }

    /// The songs in the order of their paths, so the list doesn't change order between scans.
    private nonisolated static func songs(in index: [String: ScannedFile]) -> [Song] {
        index.sorted { $0.key < $1.key }.map(\.value.song)
    }

    /// Lists the folder and reads the tags of new and changed files, four at a time. Returns the new index and how many
    /// files were read.
    nonisolated static func scan(_ root: URL, previous: [String: ScannedFile]) async -> ([String: ScannedFile], Int) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let rootPath = root.standardizedFileURL.path
        var scanned: [String: ScannedFile] = [:]
        var changed: [(file: URL, rel: String, size: Int64, modified: Double)] = []
        // Hidden files are left out: the Trash, where the folder sync puts the songs it replaces or removes, and songs
        // that are still being written under a hidden name.
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])?.allObjects as? [URL] ?? []
        for file in files where audioExtensions.contains(file.pathExtension.lowercased()) {
            let values = try? file.resourceValues(forKeys: keys)
            guard values?.isRegularFile != false else { continue }
            let rel = String(file.standardizedFileURL.path.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let size = Int64(values?.fileSize ?? 0)
            let modified = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
            if let known = previous[rel], known.size == size, known.modified == modified {
                scanned[rel] = known
            } else {
                changed.append((file, rel, size, modified))
            }
        }
        await withTaskGroup(of: (String, ScannedFile).self) { group in
            var next = changed.makeIterator()
            func add() {
                guard let item = next.next() else { return }
                group.addTask {
                    let song = await readTags(item.file, id: "local:" + item.rel, source: .local(path: item.rel))
                    return (item.rel, ScannedFile(size: item.size, modified: item.modified, song: song))
                }
            }
            for _ in 0 ..< 4 { add() }
            while let (rel, file) = await group.next() {
                scanned[rel] = file
                add()
            }
        }
        return (scanned, changed.count)
    }

    nonisolated static func readTags(_ file: URL, id: String, source: SongSource) async -> Song {
        let asset = AVURLAsset(url: file)
        var title = file.deletingPathExtension().lastPathComponent
        var artist = "", album = ""
        var track = 0
        if let items = try? await asset.load(.commonMetadata) {
            for item in items {
                guard let key = item.commonKey else { continue }
                let value = try? await item.load(.stringValue)
                switch key {
                case .commonKeyTitle: if let v = value, !v.isEmpty { title = v }
                case .commonKeyArtist: artist = value ?? ""
                case .commonKeyAlbumName: album = value ?? ""
                default: break
                }
            }
        }
        var disc = 1
        if let all = try? await asset.load(.metadata) {
            for item in all {
                guard let identifier = item.identifier else { continue }
                let isTrack = identifier == .iTunesMetadataTrackNumber || identifier == .id3MetadataTrackNumber
                let isDisc = identifier == .iTunesMetadataDiscNumber || identifier == .id3MetadataPartOfASet
                guard isTrack || isDisc else { continue }
                var number = 0
                if identifier.rawValue.hasPrefix("itsk"), let data = try? await item.load(.dataValue), data.count >= 4 {
                    // An M4A keeps the number and the count as big-endian 16-bit values after two bytes of padding, as
                    // raw data that AVFoundation gives neither as a number nor as text.
                    number = Int(data[data.startIndex + 2]) << 8 | Int(data[data.startIndex + 3])
                } else if let n = try? await item.load(.numberValue) {
                    number = n.intValue
                } else if let text = try? await item.load(.stringValue) {
                    number = Int(text.split(separator: "/").first?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
                }
                if isTrack { track = number } else { disc = max(1, number) }
            }
        }
        let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0 ?? 0) } ?? 0
        let folderName = file.deletingLastPathComponent().lastPathComponent
        return Song(id: id, source: source, title: title,
                    artist: artist.isEmpty ? (folderName == "Documents" ? "iPhone" : folderName) : artist,
                    album: album.isEmpty ? (folderName == "Documents" ? "iPhone" : folderName) : album,
                    trackNumber: track, discNumber: disc, duration: duration.isFinite ? duration : 0, size: size,
                    contentHash: ContentHash.of(file), untagged: artist.isEmpty, albumFromFolder: !artist.isEmpty && album.isEmpty)
    }
}

/// The song that plays and every change made to it. The UI and CarPlay call only this.
@MainActor @Observable
final class Player {
    private(set) var song: Song?
    private(set) var context: PlaybackContext = .single
    private(set) var isPlaying = false
    private(set) var time: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var semitones = 0
    private(set) var speed: Double = 1
    /// A long press on Vocals: once the stems are separated, the song fades out and starts from its beginning instead
    /// of from the moment that played when the vocals were turned off.
    private(set) var restartsFromBeginning = false
    /// The detected BPM halved or doubled by a swipe, for a song whose tempo was read at the wrong octave. It changes
    /// only the number shown, never the tempo that plays.
    private(set) var bpmScale: Double = 1
    private(set) var volumes: [Stem: Float] = Dictionary(uniqueKeysWithValues: Stem.allCases.map { ($0, 1) })
    /// Lock Key: the key that every next song is moved to, from the key heard when it was turned on and from every
    /// change of the key after that. Nil while Lock Key is off.
    private(set) var keptKey: MusicKey?
    /// Lock Tempo: the speed that every next song plays at. Nil while Lock Tempo is off.
    private(set) var keptSpeed: Double?
    /// Lock Instruments: the volumes that every next song plays with. Nil while Lock Instruments is off.
    private(set) var keptVolumes: [Stem: Float]?
    /// The song that plays waits for its key, which moves it to the kept key once it is known.
    private(set) var keyPending = false
    /// What the song that plays got from Lock Key, Lock Tempo and Lock Instruments rather than from a person. Its memory
    /// keeps what it had for these, so a kept change is never saved as the song's own.
    @ObservationIgnored private var fromKeep: Set<KeptChange> = []
    enum KeptChange { case key, tempo, instruments }
    private(set) var stemsState: StemsState = .none
    /// How far a Mac got with separating the song's instruments for the iPhone, from 0 to 1, while the iPhone has no
    /// stems of its own. It shows as `stemsState`'s progress.
    private(set) var macStems: Double?
    /// How far the separation got toward the moment that the changed instruments are heard, from 0 to 1, while the
    /// instruments are separated: the stems that the restart waits for, or a Mac's progress when it gets there first.
    private(set) var separationProgress: Double?
    /// The stems state, with the progress toward the moment that the instruments are heard, as the buttons show it.
    var shownStemsState: StemsState {
        if case .separating = stemsState, let separationProgress { return .separating(progress: separationProgress) }
        return stemsState
    }
    private(set) var loop: ClosedRange<TimeInterval>?
    var repeatSong = false
    /// From the start is fading the song out or holding it silent at its start, before it plays again.
    private(set) var startingOver = false
    @ObservationIgnored private var startOverTask: Task<Void, Never>?
    /// The song is streaming from the Mac (not yet switched to a downloaded copy).
    private(set) var streaming = false
    /// Where the song that plays on the Mac is heard while it streams; with `.mac` the iPhone only sends changes.
    var streamOutput: MacOutput?
    /// What the app is doing before the song plays: "Copying", "Downloading" with progress, or a failure.
    private(set) var activity: Activity?

    struct Activity: Equatable {
        var title: String
        var progress: Double?
        var failed = false
    }

    var engine: AudioEngine
    let library: Library
    let memory: SongMemoryStore
    weak var model: AppModel?
    private var saveTask: Task<Void, Never>?
    private var ticker: Task<Void, Never>?

    init(engine: AudioEngine, library: Library, memory: SongMemoryStore) {
        self.engine = engine
        self.library = library
        self.memory = memory
        // A stream from the Mac ends with the Mac's song, which `refresh` sees.
        self.engine.onEnd = { [weak self] in if self?.streaming == false { self?.songEnded() } }
        self.engine.onChange = { [weak self] in self?.refresh() }
    }

    /// The detected key moved by the shift, if the key is known.
    var shiftedKey: MusicKey? { song?.key.flatMap(MusicKey.init)?.transposed(semitones) }
    var originalKey: MusicKey? { song?.key.flatMap(MusicKey.init) }

    // MARK: Playing

    func play(_ song: Song, context: PlaybackContext) async {
        endStartingOver()
        // A failure left by an earlier song would read as this one's, from the songs face, the car or Next alike.
        if activity?.failed == true { activity = nil }
        // Another album, artist or folder starts without the songs queued before it, which would otherwise take over as
        // soon as its first song ends. The next song of the same album keeps the Queue.
        if context.startsAfresh, context != self.context, !library.queueIDs.isEmpty { library.queueIDs = [] }
        // A song played from further down the Queue skips the songs before it, which leave the Queue.
        if context == .queue, let i = library.queueIDs.firstIndex(of: song.id), i > 0 { dropQueue(before: i) }
        self.song = song
        self.context = context
        model?.voice.songChanged(song)
        library.addRecent(song)
        loop = nil
        restartsFromBeginning = false
        model?.stopMacStems()
        macStems = nil
        stemsState = .none
        let remembered = memory[song] ?? SongMemory()
        semitones = remembered.semitones
        speed = remembered.speed
        bpmScale = remembered.bpmScale ?? 1
        volumes = Dictionary(uniqueKeysWithValues: Stem.allCases.map { ($0, remembered.volumes[$0.rawValue] ?? 1) })
        applyKept(to: song)
        do {
            try await model?.open(song, on: self)
        } catch {
            // A Mac that doesn't answer is named as the reason; another failure shows the song, and Retry plays it again.
            activity = Activity(title: Self.unreachable(error) ? "Not reachable" : song.title, progress: nil, failed: true)
            return
        }
        if streaming {
            await model?.startedOnMac(song, remembered: memory[song], on: self)
        } else {
            engine.setSemitones(Double(semitones))
            engine.setSpeed(speed)
            if volumes.values.contains(where: { abs($0 - 1) > 0.001 }) {
                separateStems()
                engine.setStemVolumes(volumes)
            }
            engine.play()
        }
        startTicker()
        refresh()
    }

    /// The Mac's key and tempo for a song that the iPhone has no changes for. A kept key or tempo wins over the Mac's.
    func adoptRemote(semitones: Int, speed: Double) {
        if keptKey == nil { self.semitones = max(-12, min(12, semitones)) }
        if keptSpeed == nil { self.speed = (max(0.5, min(1.5, speed)) * 100).rounded() / 100 }
    }

    // MARK: Keep

    var keepKey: Bool { keptKey != nil }
    var keepTempo: Bool { keptSpeed != nil }
    var keepInstruments: Bool { keptVolumes != nil }
    /// Lock Key shows while the song plays in another key than its own, once that key is known, and while it is on,
    /// so it can be turned off, also on a song that waits for its key.
    var canKeepKey: Bool { keptKey != nil || (semitones != 0 && shiftedKey != nil) }

    /// Lock Key on the key row: the next songs are moved to the key that plays now.
    func toggleKeepKey() {
        if keptKey != nil {
            keptKey = nil
            keyPending = false
        } else {
            keptKey = shiftedKey
        }
    }

    /// Lock Tempo in the Tempo section: the next songs play at the tempo that plays now.
    func toggleKeepTempo() { keptSpeed = keptSpeed == nil ? speed : nil }

    /// Lock Instruments in the Instruments section: the next songs play with the instruments as they play now.
    func toggleKeepInstruments() { keptVolumes = keptVolumes == nil ? volumes : nil }

    /// The kept key, tempo and instruments for a song that starts: they win over the song's memory, which keeps what it
    /// had. A song whose key isn't known yet plays in its own key until its key is found.
    private func applyKept(to song: Song) {
        fromKeep = []
        keyPending = false
        if let keptSpeed {
            speed = keptSpeed
            fromKeep.insert(.tempo)
        }
        if let keptVolumes {
            volumes = keptVolumes
            fromKeep.insert(.instruments)
        }
        if let keptKey {
            fromKeep.insert(.key)
            if let key = song.key.flatMap(MusicKey.init) {
                semitones = key.shift(to: keptKey)
            } else {
                semitones = 0
                keyPending = true
            }
        }
    }

    /// The key of the song that plays was found, by the analysis or by the Mac that plays it: a song that waits for it
    /// moves to the kept key.
    func keyFound(_ key: MusicKey) {
        guard keyPending, let keptKey else { return }
        keyPending = false
        semitones = key.shift(to: keptKey)
        if streaming { model?.sendToMac(.semitones(semitones)) } else { engine.setSemitones(Double(semitones)) }
    }

    /// Retry on the activity pill. A song whose Mac doesn't answer asks the Mac first, which the play itself doesn't,
    /// and shows Connecting while it waits for the answer.
    func retry() async {
        guard let song else { return }
        setActivity(nil)
        if let model, !model.canPlay(song), let mac = model.mac, let info = mac.mac(id: song.macID) {
            setActivity(.init(title: "Connecting", progress: nil))
            _ = await mac.check(info)
            model.macsChanged()
            guard self.song?.id == song.id else { return }
            setActivity(nil)
        }
        await play(song, context: context)
    }

    /// The error says that a Mac doesn't answer: the probe found no address, or a request to it failed on the network.
    static func unreachable(_ error: Error) -> Bool {
        if case MacLink.Failure.unreachable = error { return true }
        return error is URLError
    }

    /// Called by `AppModel.open` while it prepares the song.
    func setActivity(_ activity: Activity?) { self.activity = activity }
    func setStreaming(_ streaming: Bool) { self.streaming = streaming }
    func setDuration(_ duration: TimeInterval) { self.duration = duration }
    /// The song that plays got a key or a tempo from the analyzer.
    func songChanged(_ song: Song) {
        guard self.song?.id == song.id else { return }
        self.song = song
        if let key = song.key.flatMap(MusicKey.init) { keyFound(key) }
    }

    func togglePlay() {
        guard song != nil else { return }
        // A tap while From the start fades the song out keeps it playing where it is.
        if startingOver {
            stopStartingOver()
            return
        }
        if streaming {
            model?.sendToMac(isPlaying ? .pause : .play)
            return
        }
        engine.isPlaying ? engine.pause() : engine.play()
        refresh()
    }

    /// Pauses the song, also while From the start fades it out, where `togglePlay` keeps it playing. The recording
    /// screen opens over a silent player, so the microphone doesn't hear the song.
    func pause() {
        guard song != nil else { return }
        endStartingOver()
        if streaming {
            if isPlaying { model?.sendToMac(.pause) }
            return
        }
        if engine.isPlaying { engine.pause() }
        refresh()
    }

    func seek(to time: TimeInterval) {
        if streaming {
            model?.sendToMac(.seek(max(0, duration > 0 ? min(time, duration) : time)))
            return
        }
        engine.seek(to: max(0, min(time, duration)))
        refresh()
    }

    func skip(_ seconds: TimeInterval) { seek(to: (streaming ? time : engine.currentTime) + seconds) }

    /// Starts the song over calmly (double tap on the middle of the record, VoiceOver's and CarPlay's From the start):
    /// the song fades out over 2 seconds, moves to its start while silent, and plays from there at the third second.
    /// A second call, or a tap on the record, stops it.
    func fromTheStart() {
        guard song != nil else { return }
        if startingOver {
            stopStartingOver()
            return
        }
        restart(at: 0)
    }

    /// Fades the song out and starts it again from `target`, as From the start does from 0. A paused song only moves
    /// there.
    private func restart(at target: TimeInterval) {
        startOverTask?.cancel()
        startingOver = true
        startOverTask = Task { [weak self] in
            await self?.startOver(at: target)
        }
    }

    private func startOver(at target: TimeInterval = 0) async {
        let fade = 2.0
        if streaming {
            // The Mac's player fades its own pause, so the iPhone only waits through the fade and the silent second.
            if isPlaying {
                model?.sendToMac(.pause)
                try? await Task.sleep(for: .seconds(fade))
                guard !Task.isCancelled else { return }
                model?.sendToMac(.seek(0))
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
            } else {
                model?.sendToMac(.seek(0))
            }
            model?.sendToMac(.play)
        } else if engine.isPlaying {
            let steps = 40
            for step in 1 ... steps {
                try? await Task.sleep(for: .seconds(fade / Double(steps)))
                guard !Task.isCancelled else { return }
                // Squared, so the fade sounds even to the ear instead of hanging loud and dropping at the end.
                let left = 1 - Float(step) / Float(steps)
                engine.setOutputVolume(left * left)
            }
            engine.pause()
            engine.seek(to: target)
            engine.setOutputVolume(1)
            refresh()
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            engine.play()
        } else if target == 0 {
            // Paused, there is nothing to fade: the song starts from its beginning at once.
            engine.seek(to: 0)
            engine.play()
        } else {
            // Stems that arrive while paused move the song back to where they were asked for, and it stays paused.
            engine.seek(to: target)
        }
        startingOver = false
        startOverTask = nil
        refresh()
    }

    /// Stops From the start halfway: the volume comes back, and a song that already waits silent at its start plays.
    func stopStartingOver() {
        guard startingOver else { return }
        endStartingOver()
        if streaming {
            model?.sendToMac(.play)
            return
        }
        // A restart for the stems that was stopped: they come in where the song plays instead.
        if engine.stemsArrivedAt != nil { engine.seek(to: engine.currentTime) }
        if !engine.isPlaying { engine.play() }
        refresh()
    }

    /// Ends From the start without playing, as a new song starts.
    private func endStartingOver() {
        guard startingOver else { return }
        startOverTask?.cancel()
        startOverTask = nil
        startingOver = false
        if !streaming { engine.setOutputVolume(1) }
    }

    // MARK: Changes

    func setSemitones(_ value: Int) {
        semitones = max(-12, min(12, value))
        if streaming { model?.sendToMac(.semitones(semitones)) } else { engine.setSemitones(Double(semitones)) }
        // A change of the key while Lock Key is on is the key that the next songs get.
        keyPending = false
        fromKeep.remove(.key)
        if keptKey != nil, let heard = shiftedKey { keptKey = heard }
        remember()
    }

    /// The song's BPM as read, with the half or double that a swipe chose.
    var bpm: Double? { song?.bpm.map { $0 * bpmScale } }

    /// Halves or doubles the BPM shown for the song, kept for the song. The tempo that plays doesn't change.
    func scaleBPM(up: Bool) {
        guard let read = song?.bpm, read > 0 else { return }
        let next = bpmScale * (up ? 2 : 0.5)
        guard (20...500).contains(read * next) else { return }
        bpmScale = next
        remember()
    }

    func setSpeed(_ value: Double) {
        speed = (max(0.5, min(1.5, value)) * 100).rounded() / 100
        if streaming { model?.sendToMac(.speed(speed)) } else { engine.setSpeed(speed) }
        fromKeep.remove(.tempo)
        if keptSpeed != nil { keptSpeed = speed }
        remember()
    }

    func setVolume(_ volume: Float, of stem: Stem) {
        if stemsState == .none, !streaming { separateStems() }
        volumes[stem] = max(0, min(1.5, volume))
        if streaming { model?.sendToMac(.volumes(volumes)) } else { engine.setStemVolumes(volumes) }
        instrumentsChanged()
        remember()
    }

    /// A change of the instruments while Lock Instruments is on is the one that the next songs get.
    private func instrumentsChanged() {
        fromKeep.remove(.instruments)
        if keptVolumes != nil { keptVolumes = volumes }
    }

    var vocalsOff: Bool { (volumes[.vocals] ?? 1) < 0.01 }

    /// The vocals are turned off and the singing has stopped, so the Vocals button can show it.
    var vocalsSilenced: Bool {
        guard vocalsOff else { return false }
        if case .separating = stemsState { return !streaming && engine.stemsHeard }
        return stemsState == .ready || streaming
    }

    /// Turns the vocals off or on (the dock's Vocals button, CarPlay's Vocals button).
    func toggleVocals() {
        if !vocalsOff { restartsFromBeginning = false }
        setVolume(vocalsOff ? 1 : 0, of: .vocals)
    }

    /// Turns the vocals off and starts the song from its beginning without them, with the fade of From the start: at
    /// once when the stems are there, or once they are all separated (a long press on Vocals).
    func vocalsOffFromBeginning() {
        guard song != nil else { return }
        if !vocalsOff { setVolume(0, of: .vocals) }
        if streaming {
            fromTheStart()
            return
        }
        if stemsState == .ready {
            restart(at: 0)
        } else {
            restartsFromBeginning = true
        }
    }

    /// Solo one instrument, or bring them all back if it already plays alone.
    /// Every instrument back at 100%.
    func playAllInstruments() {
        for s in Stem.allCases { volumes[s] = 1 }
        if streaming { model?.sendToMac(.volumes(volumes)) } else { engine.setStemVolumes(volumes) }
        instrumentsChanged()
        remember()
    }

    /// The instruments changed, and the song still plays as it was until their stems are separated.
    var instrumentsWaiting: Bool {
        guard separationProgress != nil, volumes.values.contains(where: { abs($0 - 1) > 0.001 }) else { return false }
        return streaming ? model?.macPlayback?.separating != nil : !engine.stemsHeard
    }

    func solo(_ stem: Stem) {
        let alone = Stem.allCases.allSatisfy { $0 == stem ? (volumes[$0] ?? 1) > 0.01 : (volumes[$0] ?? 1) < 0.01 }
        if stemsState == .none, !streaming { separateStems() }
        for s in Stem.allCases { volumes[s] = alone ? 1 : (s == stem ? max(volumes[s] ?? 1, 1) : 0) }
        if streaming { model?.sendToMac(.volumes(volumes)) } else { engine.setStemVolumes(volumes) }
        instrumentsChanged()
        remember()
    }

    /// Separates the song's instruments where the stems play soonest: on the iPhone, or on a paired Mac. After a
    /// failure, it tries again.
    func separateStems() {
        guard !streaming else { return }
        switch stemsState {
        case .none, .failed: break
        case .separating, .ready: return
        }
        if let model { model.separateStems(on: self) } else { engine.separateStems() }
    }

    /// While a Mac separates the instruments: its progress, or nil once its stems arrived or it gave up.
    func setMacStems(_ progress: Double?) {
        macStems = progress
        refresh()
    }

    func resetKey() { setSemitones(0) }
    func resetSpeed() { setSpeed(1) }

    func setLoop(_ range: ClosedRange<TimeInterval>?) {
        loop = range
        if streaming { model?.sendToMac(.loop(range)) } else { engine.setLoop(range) }
    }

    private func remember() {
        guard let song else { return }
        // What the song only got from Keep stays out of its memory, which keeps what it had for it.
        let saved = memory[song] ?? SongMemory()
        let memo = SongMemory(semitones: fromKeep.contains(.key) ? saved.semitones : semitones,
                              speed: fromKeep.contains(.tempo) ? saved.speed : speed,
                              volumes: fromKeep.contains(.instruments) ? saved.volumes
                                  : Dictionary(uniqueKeysWithValues: volumes.map { ($0.key.rawValue, $0.value) }),
                              bpmScale: bpmScale == 1 ? nil : bpmScale)
        saveTask?.cancel()
        saveTask = Task { [memory, weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            memory.save(memo, for: song)
            self?.model?.voice.refresh()
        }
        refresh()
    }

    // MARK: Order

    /// Songs of the list that the current song was started from.
    var contextSongs: [Song] {
        switch context {
        // A song that moved between Singles and its album since it started, or since a launch saved the album's id,
        // goes on with the album that lists it now.
        case let .album(id):
            if let album = library.album(id: id), song.map({ song in album.songs.contains { $0.id == song.id } }) ?? true { album.songs }
            else { song.flatMap(library.album(of:))?.songs ?? [] }
        case let .artist(name): library.songs(ofArtist: name)
        case .recents: library.recents
        // Sorted by file name, as the songs face lists a folder, so the next song is the next row.
        case let .folder(id): library.visibleSongs.filter { folderID(of: $0) == id }.sorted { Library.pathOrder($0, $1) }
        case .queue: library.queue
        case .search, .single: song.map { [$0] } ?? []
        }
    }

    func folderID(of song: Song) -> String {
        switch song.source {
        case let .local(path): "local:" + (path as NSString).deletingLastPathComponent
        case let .mac(macID, songID): "mac:\(macID):" + (songID as NSString).deletingLastPathComponent
        case let .macStream(macID): "stream:\(macID)"
        }
    }

    /// The song can play now. Songs of a Mac that doesn't answer, without a copy on the iPhone, are skipped.
    private func canPlay(_ song: Song) -> Bool { model?.canPlay(song) ?? true }

    /// The first song of the Queue that can play now, other than the one that plays.
    private var nextInQueue: Song? { library.queue.first { $0.id != song?.id && canPlay($0) } }

    /// Takes the songs before `index` out of the Queue, except the ones that wait for a Mac that doesn't answer, which
    /// play once it answers again.
    func dropQueue(before index: Int) {
        let ids = library.queueIDs
        guard index > 0, index <= ids.count else { return }
        let waiting = ids[..<index].filter { id in library.song(id: id).map { !canPlay($0) } ?? false }
        library.queueIDs = Array(waiting) + ids[index...]
    }

    /// A song that can play comes after this one in its list, so Next has somewhere to go.
    var hasNext: Bool {
        guard let song else { return false }
        if context == .queue { return nextInQueue != nil }
        let list = contextSongs
        guard let i = list.firstIndex(where: { $0.id == song.id }) else { return false }
        return list[(i + 1)...].contains(where: canPlay)
    }

    /// Plays the next song of the list that can play. Next on the last one does nothing; only the end of the last song
    /// stops it and goes back to its start.
    func next(ended: Bool = false) async {
        guard ended || hasNext else { return }
        if context == .queue {
            if let song, let i = library.queueIDs.firstIndex(of: song.id) { library.queueIDs.remove(at: i) }
            if let first = nextInQueue { await play(first, context: .queue) } else { stop() }
            return
        }
        let list = contextSongs
        guard let song, let i = list.firstIndex(where: { $0.id == song.id }) else { return }
        if let following = list[(i + 1)...].first(where: canPlay) { await play(following, context: context) } else { stop() }
    }

    /// Previous only goes back to the start of this song: a few seconds into it, or on the first song of the list that
    /// can play.
    var previousRestarts: Bool {
        if (streaming ? time : engine.currentTime) > 3 { return true }
        guard let song, let i = contextSongs.firstIndex(where: { $0.id == song.id }) else { return true }
        return !contextSongs[..<i].contains(where: canPlay)
    }

    func previous() async {
        if (streaming ? time : engine.currentTime) > 3 { seek(to: 0); return }
        let list = contextSongs
        guard let song, let i = list.firstIndex(where: { $0.id == song.id }), let earlier = list[..<i].last(where: canPlay) else {
            seek(to: 0)
            return
        }
        await play(earlier, context: context)
    }

    func stop() {
        if streaming {
            model?.sendToMac(.pause)
            model?.sendToMac(.seek(0))
            return
        }
        engine.pause()
        engine.seek(to: 0)
        refresh()
    }

    private func songEnded() {
        if repeatSong, streaming {
            model?.sendToMac(.seek(0))
            model?.sendToMac(.play)
            return
        }
        if repeatSong { engine.seek(to: 0); engine.play(); return }
        if context != .queue, let first = nextInQueue {
            Task { await play(first, context: .queue) }
            return
        }
        Task { await next(ended: true) }
    }

    // MARK: State

    func refresh() {
        let separated = stemsState != .ready && engine.stemsState == .ready
        if streaming {
            // The Mac plays the song: its last answer, moved on by the time since.
            if let playback = model?.macPlayback {
                isPlaying = playback.playing
                time = playback.heard(output: streamOutput)
                if let total = playback.duration, total > 0 { duration = total }
            }
            if model?.macSongEnded() == true {
                model?.playerChanged()
                songEnded()
                return
            }
        } else {
            isPlaying = engine.isPlaying
            time = engine.currentTime
            duration = engine.duration
        }
        stemsState = engine.stemsState
        // The stems of the moment that played when the instruments changed are there: instead of a backspin, the song
        // fades out and starts again from that moment, or from its beginning after a long press on Vocals once every
        // stem is separated.
        // The long press waits for every stem, also when the first ones crossed in at once and nothing arrived late.
        if !streaming, !startingOver {
            if restartsFromBeginning, stemsState == .ready {
                restartsFromBeginning = false
                restart(at: 0)
            } else if !restartsFromBeginning, let arrived = engine.stemsArrivedAt, let target = engine.stemsRestart(from: arrived) {
                // A separation slower than the song waits until its stems last to the end of the song, or for a Mac's.
                restart(at: max(0, target))
            }
        }
        // The Mac separates the song that it plays, after a tap on Vocals.
        if streaming, let separating = model?.macPlayback?.separating { stemsState = .separating(progress: separating) }
        // The Mac found the key of the song that waits for the kept key.
        if streaming, keyPending, let key = model?.macPlayback?.key.flatMap(MusicKey.init) { keyFound(key) }
        // A Mac that separates, also after the iPhone failed and the retry went to the Mac.
        if let macStems {
            switch stemsState {
            case .none, .failed: stemsState = .separating(progress: macStems)
            case .separating, .ready: break
            }
        }
        var progress: Double?
        if case let .separating(whole) = stemsState {
            progress = streaming ? whole : max(engine.stemsWaitProgress ?? whole, macStems ?? 0)
        }
        if progress != separationProgress { separationProgress = progress }
        if separated, let song { model?.voice.stemsReady(for: song) }
        model?.playerChanged()
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                // Ten times a second while the song moves and the screen shows it; less often when nothing moves or
                // only the lock screen, CarPlay and the Live Activity read the time, so the iPhone wakes less.
                let moving = self.map { $0.isPlaying || $0.streaming } ?? false
                let shown = UIApplication.shared.applicationState != .background
                try? await Task.sleep(for: .milliseconds(moving ? (shown ? 100 : 250) : 500), tolerance: .milliseconds(moving ? 20 : 100))
                guard let self else { return }
                let t = self.engine.currentTime
                if self.streaming || abs(t - self.time) > 0.05 || self.isPlaying != self.engine.isPlaying { self.refresh() }
            }
        }
    }
}

/// The whole app's state. One instance, shared by the iPhone screens and CarPlay.
@MainActor @Observable
final class AppModel {
    static var shared: AppModel!

    let settings: AppSettings
    let library: Library
    let player: Player
    let mac: MacService?
    /// yt-dlp inside the app, which reads and downloads links while no Mac answers.
    let links: PhoneLinkService?
    let lyricsService: LyricsService?
    let analyzer: SongAnalyzer?
    let models: ModelStore?
    let recorder: MicRecorder?
    /// The recording screen's engine (RecordingStudio.swift).
    let studio: RecordingStudio?
    let notes: NotesTranscriber?
    let artwork = ArtworkStore()
    /// Analyze in the lists of songs (KeyQueue.swift).
    let keys = KeyQueue()
    /// Songs whose key the listen that runs when they play reads now.
    @ObservationIgnored var analysing: Set<String> = []

    var face: Face = .player
    /// A link from the Share sheet of another app, which the songs face takes into its search bar as if it was pasted.
    var sharedLink: URL?
    /// The recording screen is up (Record on the songs face). The Live Activity of a recording lasts as long.
    var recordingScreen = false
    var discFace: DiscFace = .record
    var dockOpen = false
    var lyrics: LyricsState = .none
    /// The key shift that My voice suggests for the song that plays, if any.
    var suggestedShift: Int?
    /// The singer's range, learned from saved shifts, and the suggestion above.
    let voice: MyVoice
    /// Called after every change of the player, for CarPlay and the Live Activity.
    var observers: [(AppModel) -> Void] = []
    /// A Mac that separates the song's instruments for the iPhone (AppModel+Stems.swift).
    @ObservationIgnored var macStemsTask: Task<Void, Never>?
    /// Songs whose lyrics a Mac times now, so that another play of the song doesn't time them at the same time.
    @ObservationIgnored var macLyricsTiming: Set<String> = []
    /// The lyrics written by ear for the song that plays (AppModel+Work.swift), and how far along they are.
    @ObservationIgnored var lyricsWrite: (song: String, id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored var lyricsWriteProgress: Double?
    /// How each paired Mac answers, by id, copied from the Mac link whenever it changes, since the link itself isn't
    /// observable. The songs face and CarPlay dim the songs that need a Mac that doesn't answer.
    private(set) var macStatuses: [String: MacStatus] = [:]

    init(engine: AudioEngine, mac: MacService?, lyrics: LyricsService?, analyzer: SongAnalyzer?,
         models: ModelStore? = nil, recorder: MicRecorder? = nil, studio: RecordingStudio? = nil, notes: NotesTranscriber? = nil,
         settings: AppSettings? = nil, memory: SongMemoryStore? = nil, voice: MyVoice? = nil, links: PhoneLinkService? = nil) {
        self.settings = settings ?? AppSettings()
        self.voice = voice ?? MyVoice()
        library = Library()
        library.hidden = HiddenSet(self.settings.hidden)
        player = Player(engine: engine, library: library, memory: memory ?? SongMemoryStore())
        self.mac = mac
        self.links = links
        lyricsService = lyrics
        self.analyzer = analyzer
        self.models = models
        self.recorder = recorder
        self.studio = studio
        self.notes = notes
        artwork.mac = mac
        player.model = self
        self.voice.model = self
        keys.model = self
        keys.readFile = { _, url in await analyzer?.analyze(url) ?? (nil, nil) }
        keys.askMac = { [weak mac] song in
            guard let mac else { throw MacLink.Failure.noMac }
            return try await mac.key(of: song)
        }
        // Chained, so the songs face, which listens to the same Mac, still hears about changes.
        if let mac {
            let previous = mac.onChange
            mac.onChange = { [weak self] in
                previous?()
                MainActor.assumeIsolated { self?.macsChanged() }
            }
        }
        macsChanged()
    }

    /// Copies how each Mac answers from the Mac link.
    func macsChanged() {
        guard let mac else { return }
        let now = Dictionary(mac.macs.map { ($0.id, mac.status(of: $0)) }, uniquingKeysWith: { first, _ in first })
        if now != macStatuses { macStatuses = now }
    }

    // MARK: Hidden

    /// Leaves a song, an album, an artist or a folder out of the songs face and CarPlay. Nothing is deleted.
    func hide(_ item: HiddenItem) {
        guard !settings.hidden.contains(where: { $0.id == item.id }) else { return }
        settings.hidden.append(item)
        library.hidden = HiddenSet(settings.hidden)
    }

    /// Shows a hidden item again, from Settings > Hidden or the Undo of the Hidden pill.
    func unhide(_ item: HiddenItem) {
        settings.hidden.removeAll { $0.id == item.id }
        library.hidden = HiddenSet(settings.hidden)
    }

    // MARK: Synced folder

    /// The folder of a Mac's listing that is also its Synced folder, whose songs are the iPhone's own: the one the Mac
    /// names, or for a Mac too old to name it, the folder named like the Synced folder whose songs all have copies on
    /// the iPhone.
    func syncedRoot(macID: String) -> String? {
        if let named = mac?.syncedRoot(of: macID) { return named.isEmpty ? nil : named }
        guard let name = settings.syncedFolder, !name.isEmpty else { return nil }
        return Library.syncedRoot(named: name, macSongs: library.macSongs.filter { $0.macID == macID }, localSongs: library.localSongs)
    }

    /// The Mac answers, or nobody knows yet: its first probe runs. A Mac that isn't paired anymore doesn't.
    func macAnswers(_ id: String?) -> Bool {
        guard let id, let status = macStatuses[id] else { return false }
        return status == .connected || status == .connecting
    }

    /// What a cover view asks the artwork for: the song's album, and whether its Mac answers, so that a cover that
    /// couldn't be asked from a Mac that didn't answer is asked again once it does.
    func coverRequest(_ song: Song?) -> String {
        guard let song else { return "" }
        guard let id = song.macID else { return song.coverID }
        return song.coverID + (macStatuses[id] == .connected ? "|answers" : "|away")
    }

    /// The song can play now: a song of the iPhone, a Mac song with a copy on the iPhone, or a song of a Mac that
    /// answers. The others are dimmed, and skipped by Next and at the end of a song, until their Mac answers again.
    func canPlay(_ song: Song) -> Bool {
        switch song.source {
        case .local: true
        case .mac: macAnswers(song.macID) || mac?.cachedFile(for: song) != nil
        case .macStream: macAnswers(song.macID)
        }
    }

    /// Prepares a song: copies or streams Mac songs by the size rule, then loads it in the engine.
    func open(_ song: Song, on player: Player) async throws {
        lyrics = .loading
        switch song.source {
        case let .local(path):
            endMacStream()
            let url = Library.folder.appendingPathComponent(path)
            player.setDuration(try await player.engine.load(url))
            player.setStreaming(false)
            fetchLyrics(song, audio: url)
            analyzeIfNeeded(song, file: url)
        case .mac, .macStream:
            // A copy when there is one or it arrives fast, else the Mac plays it (AppModel+Mac.swift).
            try await openMac(song, on: player)
        }
    }

    func fetchLyrics(_ song: Song, audio: URL?) {
        guard let lyricsService else { lyrics = .unavailable; return }
        // Lyrics written by ear for a song that stopped playing aren't needed now.
        if let write = lyricsWrite, write.song != song.id {
            write.task.cancel()
            lyricsWrite = nil
        }
        Task {
            let result = await lyricsService.lyrics(for: song, audio: audio)
            if player.song?.id == song.id { lyrics = result }
            if result == .unavailable {
                // No source has them: they are written by ear. A failed lookup waits for Retry instead.
                startWritingLyrics(song, audio: audio ?? fileOnPhone(of: song))
                return
            }
            guard case .ready(_, _, true) = result else { return }
            // The copy of a Mac's song can arrive while the lyrics are found.
            await timeLyrics(song, audio: audio ?? fileOnPhone(of: song))
        }
    }

    /// Retry under Lyrics unavailable: the sources are asked again, and lyrics that no source has are written by ear.
    func retryLyrics() {
        guard let song = player.song, let lyricsService else { return }
        lyricsService.forget(song)
        lyrics = .loading
        fetchLyrics(song, audio: fileOnPhone(of: song))
    }

    /// Writes the lyrics of the song that plays by ear when no source has them and nothing writes them already: the
    /// lyrics face shows their progress meanwhile.
    func startWritingLyrics(_ song: Song, audio: URL?) {
        guard player.song?.id == song.id, lyricsService?.unwritten(for: song) == true else { return }
        if let write = lyricsWrite {
            if write.song == song.id {
                lyrics = .writing(lyricsWriteProgress)
                return
            }
            write.task.cancel()
        }
        let id = UUID()
        lyricsWriteProgress = nil
        let task = Task { @MainActor [weak self] in
            await self?.writeLyrics(song, audio: audio)
            if self?.lyricsWrite?.id == id { self?.lyricsWrite = nil }
        }
        lyricsWrite = (song.id, id, task)
    }

    /// Lyrics without times show estimated while they are timed by ear, on a Mac when one times them sooner or better,
    /// and on the iPhone otherwise. A song of a Mac's folders without a file on the iPhone is timed by a Mac that has
    /// it.
    func timeLyrics(_ song: Song, audio: URL?) async {
        guard let lyricsService else { return }
        if let timed = await timeLyricsOnMac(song, audio: audio) {
            if player.song?.id == song.id { lyrics = timed }
            return
        }
        // While a Mac times them for another play of the song, the iPhone doesn't. When the Mac failed, the iPhone
        // times them with the copy of a Mac's song that arrived in the meantime.
        guard !macLyricsTiming.contains(song.id), let audio = audio ?? fileOnPhone(of: song),
              let timed = await lyricsService.timed(for: song, audio: audio) else { return }
        if player.song?.id == song.id { lyrics = timed }
    }

    /// The lyrics line at the current time, and the next one.
    var currentLyric: (current: LyricLine?, next: LyricLine?, index: Int?) {
        guard case let .ready(lines, _, _) = lyrics, !lines.isEmpty else { return (nil, nil, nil) }
        let t = player.time
        guard let i = lines.lastIndex(where: { $0.time <= t }) else { return (nil, lines.first, nil) }
        return (lines[i], i + 1 < lines.count ? lines[i + 1] : nil, i)
    }

    func playerChanged() { observers.forEach { $0(self) } }

    /// Files opened in Muskey from another app (Open in, Files) are copied into the Muskey folder and play.
    /// `muskey://link?url=…` from Muskey in the Share sheet shows the link on the songs face. A pairing link isn't
    /// taken here, since any web page can open the app's scheme: a Mac pairs only in Pair a Mac.
    func handle(_ url: URL) {
        if url.isFileURL {
            Task {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                var dest = Library.folder.appendingPathComponent(url.lastPathComponent)
                if url.standardizedFileURL.path != dest.standardizedFileURL.path {
                    dest = Self.copyIn(url, to: dest)
                }
                await library.scanLocal()
                if let song = library.localSongs.first(where: { $0.source.path == dest.lastPathComponent }) {
                    face = .player
                    await player.play(song, context: .single)
                }
            }
        } else if let link = ShareInbox.link(from: url) {
            ShareInbox.clear()
            showShared(link)
        }
    }

    /// Copies a file opened from another app into the Muskey folder, and gives where it went. A file of the same name
    /// with other content stays, and the copy takes the next free name, since the folder syncs with the Mac and a song
    /// written over here would be written over there too. The copy is made under a hidden name and then renamed, so
    /// a sync never sees half of it.
    nonisolated static func copyIn(_ url: URL, to dest: URL) -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path), let hash = ContentHash.of(dest), hash == ContentHash.of(url) { return dest }
        let hidden = dest.deletingLastPathComponent().appendingPathComponent(".muskey-\(UUID().uuidString).\(dest.pathExtension)")
        defer { try? fm.removeItem(at: hidden) }
        guard (try? fm.copyItem(at: url, to: hidden)) != nil else { return dest }
        // A name that is taken in between fails the move rather than replacing that file, and the next name is tried.
        for _ in 0 ..< 5 {
            let target = MacLink.unique(dest)
            if (try? fm.moveItem(at: hidden, to: target)) != nil { return target }
        }
        return dest
    }

    /// The link that Muskey in the Share sheet left in the App Group when iOS didn't open the app with it.
    func takeSharedLink() {
        if let link = ShareInbox.take() { showShared(link) }
    }

    /// Turns to the songs face, which takes the link into its search bar. The recording screen stays up over it,
    /// since closing it would stop a recording.
    func showShared(_ link: URL) {
        face = .songs
        sharedLink = link
    }
}
