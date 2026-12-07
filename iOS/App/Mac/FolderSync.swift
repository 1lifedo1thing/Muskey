import Foundation

/// A file of a synced folder: its path inside the folder, size, date and content hash.
struct SyncEntry: Codable, Hashable, Sendable {
    var path: String
    var size: Int64
    /// Seconds since 1970.
    var modified: Double
    var hash: String
}

/// A file that was removed from one side, kept for 30 days so the other side removes its copy instead of sending it
/// back.
struct SyncTombstone: Codable, Hashable, Sendable {
    var path: String
    /// Seconds since 1970.
    var deleted: Double
    var hash: String?
}

enum SyncAction: Hashable, Sendable {
    case upload(String)
    case download(String)
    case deleteLocal(String)
    case deleteRemote(String)
    /// The file changed on both sides since the last sync: the Mac's copy moves to `keptAs` and comes down under that
    /// name, and the iPhone's copy goes up under the original name, so both sides end with both copies.
    case conflict(String, keptAs: String)
}

/// Decides what a sync does from the files of both sides, the tombstones of both sides, and the hash that each path had
/// on both sides after the last sync (`base`). A file is removed only when the other side has a tombstone for it and
/// the file is still as the last sync left it: a file that changed after the other side removed it, or that came back
/// after the last sync, is sent over again rather than removed.
enum SyncPlanner {
    static let tombstoneAge: TimeInterval = 30 * 24 * 3600

    static func plan(local: [SyncEntry], remote: [SyncEntry], localTombstones: [SyncTombstone], remoteTombstones: [SyncTombstone],
                     base: [String: String], macName: String) -> [SyncAction] {
        let l = Dictionary(local.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let r = Dictionary(remote.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let lt = Dictionary(localTombstones.map { ($0.path, $0) }, uniquingKeysWith: { a, b in a.deleted > b.deleted ? a : b })
        let rt = Dictionary(remoteTombstones.map { ($0.path, $0) }, uniquingKeysWith: { a, b in a.deleted > b.deleted ? a : b })
        var taken = Set(l.keys).union(r.keys)
        var actions: [SyncAction] = []
        for path in taken.sorted() {
            let b = base[path]
            switch (l[path], r[path]) {
            case let (mine?, theirs?):
                if mine.hash == theirs.hash { continue }
                if b == mine.hash {
                    actions.append(.download(path))
                } else if b == theirs.hash {
                    actions.append(.upload(path))
                } else {
                    let name = conflictName(path, macName: macName, taken: taken)
                    taken.insert(name)
                    actions.append(.conflict(path, keptAs: name))
                }
            case let (mine?, nil):
                if rt[path] != nil, let b, mine.hash == b {
                    actions.append(.deleteLocal(path))
                } else {
                    actions.append(.upload(path))
                }
            case let (nil, theirs?):
                if lt[path] != nil, let b, theirs.hash == b {
                    actions.append(.deleteRemote(path))
                } else {
                    actions.append(.download(path))
                }
            case (nil, nil):
                continue
            }
        }
        return actions
    }

    /// `Song (Studio Mac).mp3`, or `Song (Studio Mac 2).mp3` when that is taken too.
    static func conflictName(_ path: String, macName: String, taken: Set<String>) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        let file = (path as NSString).lastPathComponent
        let ext = (file as NSString).pathExtension
        let stem = (file as NSString).deletingPathExtension
        let mac = macName.replacingOccurrences(of: "/", with: "-")
        var number = 1
        while true {
            let label = number == 1 ? mac : "\(mac) \(number)"
            let name = "\(stem) (\(label))" + (ext.isEmpty ? "" : ".\(ext)")
            let candidate = folder.isEmpty ? name : "\(folder)/\(name)"
            if !taken.contains(candidate) { return candidate }
            number += 1
        }
    }

    /// The tombstones for the files of `previous` that `current` lacks, added to `tombstones`, without those of files
    /// that are back and of those older than 30 days.
    static func tombstones(previous: [String: SyncEntry], current: [SyncEntry], tombstones: [String: SyncTombstone], now: Date) -> [String: SyncTombstone] {
        var result = tombstones
        let present = Set(current.map(\.path))
        for (path, entry) in previous where !present.contains(path) && result[path] == nil {
            result[path] = SyncTombstone(path: path, deleted: now.timeIntervalSince1970, hash: entry.hash)
        }
        for path in present { result[path] = nil }
        return result.filter { now.timeIntervalSince1970 - $0.value.deleted < tombstoneAge }
    }
}

/// What the iPhone remembers between syncs: its folder as the last sync left it, the tombstones of files removed from
/// it, and for each Mac the hash of each file that both sides had after the last sync. Kept in Application Support.
struct SyncState: Codable, Sendable {
    var lastLocal: [String: SyncEntry] = [:]
    var tombstones: [String: SyncTombstone] = [:]
    /// By Mac id and the name of its Synced folder.
    var bases: [String: [String: String]] = [:]
    var lastSync: [String: Date] = [:]

    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacSync/state.json")
    }

    static func load() -> SyncState {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SyncState.self, from: $0) } ?? SyncState()
    }

    func save() {
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Self.url, options: .atomic)
    }
}

/// The files of the iPhone's Muskey folder, with hashes reused from the last listing for files whose size and date
/// didn't change. Hidden files and the Inbox folder that iOS uses for files opened from other apps are left out.
enum LocalFolder {
    static func list(_ root: URL, known: [String: SyncEntry]) -> [SyncEntry] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        let prefix = root.standardizedFileURL.resolvingSymlinksInPath().path
        var entries: [SyncEntry] = []
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let full = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard full.hasPrefix(prefix) else { continue }
            let path = String(full.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !path.isEmpty, !path.hasPrefix("Inbox/") else { continue }
            let size = Int64(values.fileSize ?? 0)
            let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            if let entry = known[path], entry.size == size, entry.modified == modified {
                entries.append(entry)
            } else if let hash = ContentHash.of(url) {
                entries.append(SyncEntry(path: path, size: size, modified: modified, hash: hash))
            }
        }
        return entries.sorted { $0.path < $1.path }
    }

    /// A path from the Mac as a file inside `root`, or nil for one that would lead out of it.
    static func resolve(_ path: String, in root: URL) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") }) else { return nil }
        return root.appendingPathComponent(path)
    }
}
