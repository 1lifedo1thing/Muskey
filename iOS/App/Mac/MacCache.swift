import Foundation

/// Copies of Mac songs on the iPhone. A copy stays in Caches/MacSongs for a week after it was last played; a song kept
/// with a swipe left moves to Application Support/MacSongs, which iOS never clears, and stays until it is removed.
/// The index lives in Application Support, so it survives iOS clearing the caches; a copy whose file is gone is
/// simply copied again.
@MainActor
final class MacCache {
    struct Entry: Codable, Equatable, Sendable {
        /// `Song.id` of the Mac song.
        var song: String
        var mac: String
        /// The file's path inside the cache's folder (`kept` false) or the kept folder.
        var file: String
        var hash: String?
        var size: Int64
        var copied: Date
        var used: Date
        var kept = false
        /// The stems that came from the Mac with the song, next to the file.
        var stems: String?
    }

    nonisolated static let maxAge: TimeInterval = 7 * 24 * 3600

    /// The entries that a sweep at `now` removes: copies that weren't kept and weren't played for `maxAge`.
    nonisolated static func expired(_ entries: [Entry], now: Date, maxAge: TimeInterval = maxAge) -> [Entry] {
        entries.filter { !$0.kept && now.timeIntervalSince($0.used) > maxAge }
    }

    let cacheRoot: URL
    let keptRoot: URL
    private let indexURL: URL
    private(set) var entries: [String: Entry] = [:]

    init(cacheRoot: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MacSongs"),
         keptRoot: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacSongs")) {
        self.cacheRoot = cacheRoot
        self.keptRoot = keptRoot
        indexURL = keptRoot.appendingPathComponent("index.json")
        let decoder = JSONDecoder()
        if let data = try? Data(contentsOf: indexURL), let decoded = try? decoder.decode([String: Entry].self, from: data) { entries = decoded }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: keptRoot, withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: indexURL, options: .atomic)
    }

    func url(of entry: Entry) -> URL { (entry.kept ? keptRoot : cacheRoot).appendingPathComponent(entry.file) }

    /// The folder that a new copy of `song` goes into, named by a hash of its id so any title fits.
    func folder(for song: Song) -> URL {
        cacheRoot.appendingPathComponent(song.macID ?? "mac").appendingPathComponent(Self.slug(song.id))
    }

    /// The copy of `song`, if its file is still there and has the content that the Mac lists now. Marks it as played.
    func file(for song: Song, touch: Bool = true) -> URL? {
        guard var entry = entries[song.id] else { return nil }
        let url = self.url(of: entry)
        guard FileManager.default.fileExists(atPath: url.path) else {
            entries[song.id] = nil
            save()
            return nil
        }
        if let hash = song.contentHash, let kept = entry.hash, hash != kept { return nil }
        if touch, Date().timeIntervalSince(entry.used) > 60 {
            entry.used = Date()
            entries[song.id] = entry
            save()
        }
        return url
    }

    func stems(for song: Song) -> URL? {
        guard let entry = entries[song.id], let stems = entry.stems else { return nil }
        let url = (entry.kept ? keptRoot : cacheRoot).appendingPathComponent(stems)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Adds a copy that just arrived at `url`, inside `cacheRoot`.
    func add(_ song: Song, at file: URL, hash: String?) {
        let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        let old = entries[song.id]
        var entry = Entry(song: song.id, mac: song.macID ?? "", file: relative(file, to: cacheRoot), hash: hash ?? song.contentHash, size: size,
                          copied: Date(), used: Date())
        if old?.kept == true, let old {
            // A kept song that was copied again replaces the kept file.
            let target = keptRoot.appendingPathComponent(entry.file)
            try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: url(of: old))
            if (try? FileManager.default.moveItem(at: file, to: target)) != nil { entry.kept = true }
        }
        entries[song.id] = entry
        save()
    }

    func addStems(_ song: Song, at url: URL) {
        guard var entry = entries[song.id] else { return }
        entry.stems = relative(url, to: entry.kept ? keptRoot : cacheRoot)
        entries[song.id] = entry
        save()
    }

    func isKept(_ song: Song) -> Bool { entries[song.id]?.kept == true }

    /// Moves a copy out of the caches, so that iOS and the weekly sweep leave it alone.
    func keep(_ song: Song) throws {
        guard var entry = entries[song.id], !entry.kept else { return }
        let fm = FileManager.default
        let source = url(of: entry)
        let target = keptRoot.appendingPathComponent(entry.file)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: target)
        try fm.moveItem(at: source, to: target)
        if let stems = entry.stems {
            let from = cacheRoot.appendingPathComponent(stems), to = keptRoot.appendingPathComponent(stems)
            try? fm.removeItem(at: to)
            try? fm.moveItem(at: from, to: to)
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = target.deletingLastPathComponent()
        try? folder.setResourceValues(values)
        entry.kept = true
        entries[song.id] = entry
        save()
    }

    /// Removes the copy of `song`, kept or not, with its stems.
    func remove(_ song: Song) {
        guard let entry = entries[song.id] else { return }
        try? FileManager.default.removeItem(at: url(of: entry).deletingLastPathComponent())
        entries[song.id] = nil
        save()
    }

    /// Removes the copies that expired, and returns how many.
    @discardableResult
    func sweep(now: Date = Date()) -> Int {
        let gone = Self.expired(Array(entries.values), now: now)
        for entry in gone {
            try? FileManager.default.removeItem(at: url(of: entry).deletingLastPathComponent())
            entries[entry.song] = nil
        }
        if !gone.isEmpty { save() }
        return gone.count
    }

    private func relative(_ url: URL, to root: URL) -> String {
        String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func slug(_ text: String) -> String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        return String(hash, radix: 16)
    }
}

/// How fast songs arrive from a Mac, from the last transfers on the same kind of route, which decides whether a song is
/// copied before it plays.
struct TransferSpeeds: Codable, Equatable, Sendable {
    /// Bytes per second of the last transfers, the newest last.
    var local: [Double] = []
    var remote: [Double] = []

    /// Before the first transfer: a local network brings about 4 MB a second, Tailscale from afar about 1 MB.
    static let defaultLocal = 4_000_000.0
    static let defaultRemote = 1_000_000.0
    /// The time a request takes before the first byte arrives.
    static let latency = 0.25

    mutating func add(bytes: Int64, seconds: Double, local isLocal: Bool) {
        // Small files measure the round trip more than the speed.
        guard bytes >= 256 * 1024, seconds > 0.01 else { return }
        let speed = Double(bytes) / seconds
        if isLocal { local = Array((local + [speed]).suffix(8)) } else { remote = Array((remote + [speed]).suffix(8)) }
    }

    func bytesPerSecond(local isLocal: Bool) -> Double {
        let speeds = isLocal ? local : remote
        guard !speeds.isEmpty else { return isLocal ? Self.defaultLocal : Self.defaultRemote }
        let sorted = speeds.sorted()
        return sorted[sorted.count / 2]
    }

    func seconds(forBytes bytes: Int64, local isLocal: Bool) -> Double {
        Self.latency + Double(max(0, bytes)) / max(1, bytesPerSecond(local: isLocal))
    }

    /// Bytes per second of the last songs sent to a Mac, the newest last. Optional, since speeds kept by older builds
    /// don't have them.
    var uploadLocal: [Double]?
    var uploadRemote: [Double]?

    /// Before the first upload: as fast as a download on the same network, and half of that from afar, where the
    /// iPhone's connection sends slower than it receives.
    static let defaultUploadRemote = 500_000.0

    mutating func addUpload(bytes: Int64, seconds: Double, local isLocal: Bool) {
        guard bytes >= 256 * 1024, seconds > 0.01 else { return }
        let speed = Double(bytes) / seconds
        if isLocal { uploadLocal = Array(((uploadLocal ?? []) + [speed]).suffix(8)) } else { uploadRemote = Array(((uploadRemote ?? []) + [speed]).suffix(8)) }
    }

    /// The part of the stems file's size that the last packed stems took, the newest last. Optional, since speeds kept
    /// by older builds don't have them. Parts kept under an older name were measured with a format that packed larger.
    var aacParts: [Double]?

    mutating func addPacked(bytes: Int64, of unpacked: Int64) {
        guard bytes > 0, unpacked > 0 else { return }
        aacParts = Array(((aacParts ?? []) + [Double(bytes) / Double(unpacked)]).suffix(8))
    }

    /// The part of the stems file's size that packed stems take, from the last ones.
    var packedPart: Double {
        guard let parts = aacParts, !parts.isEmpty else { return StemsPlanner.defaultPackedPart }
        return parts.sorted()[parts.count / 2]
    }

    func uploadBytesPerSecond(local isLocal: Bool) -> Double {
        let speeds = (isLocal ? uploadLocal : uploadRemote) ?? []
        guard !speeds.isEmpty else { return isLocal ? Self.defaultLocal : Self.defaultUploadRemote }
        return speeds.sorted()[speeds.count / 2]
    }
}

/// Decides how a Mac song starts: a copy first when it is small and arrives fast, otherwise the Mac plays it and streams
/// to the iPhone while the copy downloads behind it. With Mac songs set to Stream, nothing is copied.
enum MacCopyRule {
    /// The copy has to arrive within this many seconds.
    static let maxSeconds = 3.0

    static func copiesFirst(size: Int64, limit: Int64, seconds: Double, output: MacOutput, source: SongSource,
                            mode: MacSongs = .download) -> Bool {
        guard case .mac = source, output == .iPhone, mode == .download else { return false }
        return size > 0 && size <= limit && seconds <= maxSeconds
    }

    /// A song that streams to the iPhone downloads behind the stream, and the iPhone plays the copy once it arrives.
    static func copiesBehind(output: MacOutput, source: SongSource, mode: MacSongs) -> Bool {
        guard case .mac = source else { return false }
        return output == .iPhone && mode == .download
    }
}
