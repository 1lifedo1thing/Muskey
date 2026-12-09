import Darwin
import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "FolderSync")

/// A file of a synced folder: its path inside the folder, size, date and content hash.
struct SyncEntry: Codable, Hashable, Sendable {
    var path: String
    var size: Int64
    /// Seconds since 1970.
    var modified: Double
    var hash: String
    /// When the file's attributes last changed, and its file number. With the size and the date, they tell whether the
    /// hash of the last listing still holds: an app that keeps the date while it changes a file still changes them.
    var changed: Double?
    var inode: UInt64?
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

    var removes: Bool {
        switch self {
        case .deleteLocal, .deleteRemote: true
        default: false
        }
    }
}

/// A sync that would remove many files, held back until someone answers: the files that it would remove from the
/// iPhone and from the Mac.
struct SyncStop: Equatable, Sendable {
    var onIPhone: [String]
    var onMac: [String]

    var count: Int { onIPhone.count + onMac.count }

    /// An answer given for this stop covers `other` when `other` removes no file that this one didn't name.
    func covers(_ other: SyncStop) -> Bool {
        Set(other.onIPhone).isSubset(of: Set(onIPhone)) && Set(other.onMac).isSubset(of: Set(onMac))
    }
}

/// Paths that a listing couldn't read, which hold everything inside them too. A held path is left alone by a sync:
/// it isn't sent, fetched or removed, and gets no tombstone.
struct SyncHeld {
    let paths: Set<String>
    init(_ paths: [String]) { self.paths = Set(paths) }

    func holds(_ path: String) -> Bool {
        guard !paths.isEmpty else { return false }
        var current = path
        while true {
            if paths.contains(current) { return true }
            guard let slash = current.lastIndex(of: "/") else { return false }
            current = String(current[..<slash])
        }
    }
}

/// Decides what a sync does from the files of both sides, the tombstones of both sides, and the hash that each path had
/// on both sides after the last sync (`base`). A file is removed only when the other side has a tombstone for it and
/// the file is still as the last sync left it: a file that changed after the other side removed it, or that came back
/// after the last sync, is sent over again rather than removed.
enum SyncPlanner {
    static let tombstoneAge: TimeInterval = 30 * 24 * 3600
    /// A sync stops and asks before it removes at least this many files of one side, when they are more than
    /// `stopShare` of that side's files. It also stops before it removes any file of a side because the other side
    /// lists no files at all, which is how a folder that is gone or empty by mistake looks.
    static let stopCount = 3
    static let stopShare = 0.1

    static func plan(local: [SyncEntry], remote: [SyncEntry], localTombstones: [SyncTombstone], remoteTombstones: [SyncTombstone],
                     base: [String: String], macName: String, held: [String] = []) -> [SyncAction] {
        let l = Dictionary(local.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let r = Dictionary(remote.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let lt = Dictionary(localTombstones.map { ($0.path, $0) }, uniquingKeysWith: { a, b in a.deleted > b.deleted ? a : b })
        let rt = Dictionary(remoteTombstones.map { ($0.path, $0) }, uniquingKeysWith: { a, b in a.deleted > b.deleted ? a : b })
        let paths = Set(l.keys).union(r.keys)
        // Names that differ only by case are one file on a Mac disk and two files on the iPhone. Such a name is synced
        // only while both sides have it spelled the same, so neither side ever writes one of them over the other.
        // Swift compares names by their accents rather than by how they are written, so `é` and `e` with a combining
        // accent are already one name.
        var spellings: [String: Set<String>] = [:]
        for path in paths { spellings[fold(path), default: []].insert(path) }
        let holds = SyncHeld(held)
        var taken = Set(paths.map(fold))
        var actions: [SyncAction] = []
        for path in paths.sorted() {
            if holds.holds(path) { continue }
            if (spellings[fold(path)]?.count ?? 0) > 1, l[path] == nil || r[path] == nil { continue }
            let b = base[path]
            switch (l[path], r[path]) {
            case let (mine?, theirs?):
                if mine.hash == theirs.hash { continue }
                if b == mine.hash {
                    actions.append(.download(path))
                } else if b == theirs.hash {
                    actions.append(.upload(path))
                } else {
                    let name = conflictName(path, macName: macName) { taken.contains(fold($0)) }
                    taken.insert(fold(name))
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

    /// A name as a case-insensitive disk compares it.
    static func fold(_ path: String) -> String { path.lowercased() }

    /// `Song (Studio Mac).mp3`, or `Song (Studio Mac 2).mp3` when that is taken too, by a name that differs only by
    /// case as well.
    static func conflictName(_ path: String, macName: String, taken: Set<String>) -> String {
        let folded = Set(taken.map(fold))
        return conflictName(path, macName: macName) { folded.contains(fold($0)) }
    }

    private static func conflictName(_ path: String, macName: String, isTaken: (String) -> Bool) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        let file = (path as NSString).lastPathComponent
        let ext = (file as NSString).pathExtension
        var stem = (file as NSString).deletingPathExtension
        let mac = macName.replacingOccurrences(of: "/", with: "-")
        var number = 1
        while true {
            let label = number == 1 ? mac : "\(mac) \(number)"
            var name = "\(stem) (\(label))" + (ext.isEmpty ? "" : ".\(ext)")
            // A file name holds 255 bytes, so a long name gives up the end of its stem.
            while name.utf8.count > 255, !stem.isEmpty {
                stem.removeLast()
                name = "\(stem) (\(label))" + (ext.isEmpty ? "" : ".\(ext)")
            }
            let candidate = folder.isEmpty ? name : "\(folder)/\(name)"
            if !isTaken(candidate) { return candidate }
            number += 1
        }
    }

    /// The tombstones for the files of `previous` that `current` lacks, added to `tombstones`, without those of files
    /// that are back, of `held` files that couldn't be read, and of those older than 30 days.
    static func tombstones(previous: [String: SyncEntry], current: [SyncEntry], held: [String] = [], tombstones: [String: SyncTombstone],
                           now: Date) -> [String: SyncTombstone] {
        var result = tombstones
        let present = Set(current.map(\.path))
        let holds = SyncHeld(held)
        for (path, entry) in previous where !present.contains(path) && result[path] == nil && !holds.holds(path) {
            result[path] = SyncTombstone(path: path, deleted: now.timeIntervalSince1970, hash: entry.hash)
        }
        for path in present { result[path] = nil }
        return result.filter { now.timeIntervalSince1970 - $0.value.deleted < tombstoneAge }
    }

    /// The removals of `actions` when there are too many of them to make without asking, or nil.
    static func stop(_ actions: [SyncAction], localCount: Int, remoteCount: Int) -> SyncStop? {
        var onIPhone: [String] = [], onMac: [String] = []
        for action in actions {
            switch action {
            case let .deleteLocal(path): onIPhone.append(path)
            case let .deleteRemote(path): onMac.append(path)
            default: break
            }
        }
        func tooMany(_ removals: Int, of count: Int, otherSide: Int) -> Bool {
            guard removals > 0 else { return false }
            if otherSide == 0 { return true }
            return removals >= stopCount && Double(removals) > stopShare * Double(count)
        }
        guard tooMany(onIPhone.count, of: localCount, otherSide: remoteCount) || tooMany(onMac.count, of: remoteCount, otherSide: localCount)
        else { return nil }
        return SyncStop(onIPhone: onIPhone, onMac: onMac)
    }
}

/// What the iPhone remembers between syncs: its folder as the last sync left it, the tombstones of files removed from
/// it, and for each Mac the hash of each file that both sides had after the last sync. Kept in Application Support.
struct SyncState: Codable, Sendable {
    var lastLocal: [String: SyncEntry] = [:]
    var tombstones: [String: SyncTombstone] = [:]
    /// By Mac id and the id of its Synced folder, or its name for a Mac too old to give an id.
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

/// The files of the iPhone's Muskey folder that a sync sees, and those that it couldn't read.
struct LocalListing: Sendable {
    var files: [SyncEntry]
    /// Files and folders that are there but couldn't be read, which the sync leaves alone this time.
    var held: [String]
}

enum SyncFailure: LocalizedError {
    /// The iPhone's Muskey folder can't be read.
    case unreadable
    /// A file isn't what the listing saw anymore, so it is left as it is.
    case changed
    /// A file from the Mac didn't arrive whole.
    case incomplete
    /// The sync would remove many files and waits for an answer.
    case stopped

    var errorDescription: String? {
        switch self {
        case .unreadable: "The Muskey folder can't be read"
        case .changed: "The file changed since the listing"
        case .incomplete: "The file didn't arrive whole"
        case .stopped: "The sync would remove many files"
        }
    }
}

enum LocalFolder {
    /// The files of the iPhone's Muskey folder, with hashes reused from the last listing for files whose size, dates
    /// and file number didn't change. Hidden files, the Trash and the Inbox folder that iOS uses for files opened from
    /// other apps are left out. A file or a folder that can't be read is held, so it never reads as removed. Nil when
    /// the folder itself can't be read.
    static func scan(_ root: URL, known: [String: SyncEntry]) -> LocalListing? {
        let fm = FileManager.default
        guard (try? fm.contentsOfDirectory(atPath: root.path)) != nil else { return nil }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .attributeModificationDateKey, .fileIdentifierKey]
        let prefix = root.standardizedFileURL.resolvingSymlinksInPath().path
        // The folders of a path with their links followed, which turns /var into /private/var, but not a link at the
        // path itself.
        func relative(_ url: URL) -> String? {
            let full = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent).path
            guard full == prefix || full.hasPrefix(prefix + "/") else { return nil }
            return String(full.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        final class Errors: @unchecked Sendable { var paths: [String] = [] }
        let errors = Errors()
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                         errorHandler: { url, _ in
                                             errors.paths.append(relative(url) ?? "")
                                             return true
                                         })
        else { return nil }
        var entries: [SyncEntry] = []
        var held: [String] = []
        for case let url as URL in walker {
            guard let path = relative(url), !path.isEmpty, path != "Inbox", !path.hasPrefix("Inbox/") else { continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                held.append(path)
                continue
            }
            guard values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            let changed = values.attributeModificationDate?.timeIntervalSince1970
            let inode = values.fileIdentifier
            if let entry = known[path], entry.size == size, entry.modified == modified, entry.changed != nil, entry.changed == changed,
               entry.inode == inode
            {
                entries.append(entry)
            } else if let hash = ContentHash.of(url) {
                entries.append(SyncEntry(path: path, size: size, modified: modified, hash: hash, changed: changed, inode: inode))
            } else {
                held.append(path)
            }
        }
        if errors.paths.contains("") { return nil }
        return LocalListing(files: entries.sorted { $0.path < $1.path }, held: held + errors.paths)
    }

    /// The files of the folder, for the self-test's log.
    static func list(_ root: URL, known: [String: SyncEntry]) -> [SyncEntry] {
        scan(root, known: known)?.files ?? []
    }

    /// A path from the Mac as a file inside `root`, or nil for one that would lead out of it: no empty, hidden, `.` or
    /// `..` parts, and no link at the path or in its folders.
    static func resolve(_ path: String, in root: URL) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"), path.utf8.count < 1024,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") && $0.utf8.count <= 255 })
        else { return nil }
        let url = root.appendingPathComponent(path)
        var folder = root
        for part in parts {
            folder.appendPathComponent(String(part))
            var info = stat()
            if lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK { return nil }
        }
        return url
    }

    /// The hash of the file at `url`, or nil when nothing is there. Throws for a folder, a link or a file that can't be
    /// read, which a sync never replaces or removes.
    static func currentHash(_ url: URL) throws -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw SyncFailure.unreadable
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw SyncFailure.changed }
        guard let hash = ContentHash.of(url) else { throw SyncFailure.unreadable }
        return hash
    }

    /// Moves a file to the Trash of the Muskey folder, which Muskey empties after 30 days, instead of
    /// deleting it. Gives where it went.
    static func recycle(_ url: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    /// The Trash of the iPhone's Muskey folder, where `recycle` puts the files that a sync or a Delete removes.
    static var trash: URL {
        // The Muskey folder is the app's Documents folder (`Library.folder`, which only the main actor reads).
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: folder, create: false))
            ?? folder.appendingPathComponent(".Trash")
    }

    static let trashDays = 30

    /// Deletes what has been in the Trash for more than 30 days, so the songs that a sync or a Delete removed don't use
    /// the iPhone's storage forever. An item's time in the Trash counts from when it was moved there; an item whose
    /// date can't be read stays. Gives the number of items deleted.
    @discardableResult
    static func emptyTrash(_ trash: URL = LocalFolder.trash, now: Date = Date()) -> Int {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .attributeModificationDateKey]
        guard let items = try? fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: Array(keys)) else { return 0 }
        let limit = now.addingTimeInterval(-Double(trashDays) * 24 * 3600)
        var deleted = 0
        for item in items {
            // The date the item was added to the Trash folder. The date its attributes last changed is the fallback,
            // since a move into the Trash changes it too.
            guard let values = try? item.resourceValues(forKeys: keys),
                  let added = values.addedToDirectoryDate ?? values.attributeModificationDate, added < limit
            else { continue }
            if (try? fm.removeItem(at: item)) != nil { deleted += 1 }
        }
        if deleted > 0 { log.info("Emptied \(deleted) items from the Trash after \(trashDays) days") }
        return deleted
    }

    /// Renames `from` to `to` without ever replacing a file at `to`.
    static func renameExclusive(_ from: URL, to: URL) throws {
        guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Puts a file downloaded from the Mac at `target`, once it is checked to be the whole file that the Mac listed.
    /// The file at `target` must still have the hash `previous` that the listing saw (nil for no file), and goes to the
    /// Trash. The new file waits under a hidden name next to its place until the rename, so a target never holds part
    /// of a file.
    static func place(_ file: URL, at target: URL, size: Int64, hash: String, modified: Double, replacing previous: String?,
                      recycle: (URL) throws -> URL?) throws {
        let fm = FileManager.default
        let arrived = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
        guard arrived == size, ContentHash.of(file) == hash else { throw SyncFailure.incomplete }
        guard try currentHash(target) == previous else { throw SyncFailure.changed }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hidden = target.deletingLastPathComponent().appendingPathComponent(".muskey-sync-\(UUID().uuidString)")
        try fm.moveItem(at: file, to: hidden)
        defer { try? fm.removeItem(at: hidden) }
        if modified > 0 { try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: hidden.path) }
        var recycled: URL?
        if previous != nil { recycled = try recycle(target) }
        do {
            try renameExclusive(hidden, to: target)
        } catch {
            // The old file goes back in its place.
            if let recycled { try? renameExclusive(recycled, to: target) }
            throw error
        }
    }
}

// MARK: Running a sync

/// What a sync asks of the Mac. MacLink sends each as a request to the Mac's WebSync, and the tests call it directly.
@MainActor protocol SyncRemote {
    func list() async throws -> MacWire.SyncListing
    /// The Mac's file at `path`, into `destination`.
    func download(_ path: String, to destination: URL) async throws
    /// Sends `file`, whose content hash is `hash`, to the Mac's `path`. The Mac refuses unless its file there still has
    /// the hash `replaces`, or no file is there when it is nil.
    func upload(_ path: String, from file: URL, modified: Double, hash: String, replaces: String?) async throws
    /// The Mac moves its file at `path` to the Trash, unless it no longer has the hash `hash`.
    func delete(_ path: String, hash: String) async throws
    /// The Mac renames its file at `path`, unless it no longer has the hash `hash` or a file is at `to`.
    func move(_ path: String, to: String, hash: String) async throws
}

/// The answer to a sync that stopped: remove the files it named, or keep them and copy them back where they're missing.
enum SyncAnswer: Equatable, Sendable {
    case remove(SyncStop)
    case keep(SyncStop)
}

/// What one sync did.
struct SyncReport {
    /// The name of the Mac's Synced folder.
    var folder: String
    var actions: [SyncAction] = []
    var failures: [(action: SyncAction, error: Error)] = []
    /// Set when the sync stopped before doing anything, since it would remove many files.
    var stop: SyncStop?
}

@MainActor
enum SyncRun {
    /// Runs one sync of the iPhone's folder `root` with the Mac's Synced folder, and updates `state`. Throws when it
    /// can't start: a failed listing, or a folder that can't be read. A sync that would remove many files does nothing
    /// and returns the stop, until an `answer` for it is given.
    ///
    /// Every change is checked against the listings: a file is sent, replaced or removed only while it still has the
    /// hash that the listing saw, a file from the Mac replaces nothing until it is checked whole, and a file replaced
    /// or removed on either side goes to its Trash. Copies run before removals, so a sync cut short leaves a file in
    /// both places rather than in neither.
    static func run(root: URL, remote: some SyncRemote, state: inout SyncState, macID: String, macName: String, answer: SyncAnswer? = nil,
                    now: Date = Date(), recycle: @escaping (URL) throws -> URL? = LocalFolder.recycle) async throws -> SyncReport {
        let listing = try await remote.list()
        let known = state.lastLocal
        guard let scan = await Task.detached(priority: .utility, operation: { LocalFolder.scan(root, known: known) }).value else {
            throw SyncFailure.unreadable
        }
        let original = state
        state.tombstones = SyncPlanner.tombstones(previous: state.lastLocal, current: scan.files, held: scan.held, tombstones: state.tombstones, now: now)
        let key = "\(macID)/\(listing.id ?? listing.name)"
        // What the iPhone knew of the folder by its name, from before the Mac named its folders by id.
        let oldKey = "\(macID)/\(listing.name)"
        let base = state.bases[key] ?? (listing.id != nil ? state.bases[oldKey] : nil) ?? [:]
        var remoteTombstones = listing.tombstones
        if case let .keep(stop) = answer {
            // The iPhone forgets that it removed these, and takes no removal of these from the Mac, so each file goes
            // back to the side that lacks it.
            for path in stop.onMac { state.tombstones[path] = nil }
            let ignored = Set(stop.onIPhone)
            remoteTombstones.removeAll { ignored.contains($0.path) }
        }
        let heldHere = scan.held, heldThere = listing.held ?? []
        let actions = SyncPlanner.plan(local: scan.files, remote: listing.files, localTombstones: Array(state.tombstones.values),
                                       remoteTombstones: remoteTombstones, base: base, macName: macName, held: heldHere + heldThere)
        var report = SyncReport(folder: listing.name, actions: actions)
        if let stop = SyncPlanner.stop(actions, localCount: scan.files.count, remoteCount: listing.files.count) {
            var answered = false
            if case let .remove(given) = answer { answered = given.covers(stop) }
            if !answered {
                state = original
                report.actions = []
                report.stop = stop
                log.notice("sync: stopped before removing \(stop.onIPhone.count) files on the iPhone and \(stop.onMac.count) on the Mac")
                return report
            }
        }

        let l = Dictionary(scan.files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let r = Dictionary(listing.files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        // The hash that each path had on both sides when a copy between them succeeded.
        var transferred: [String: String] = [:]

        func send(_ path: String, _ mine: SyncEntry, replaces: String?) async throws {
            guard let file = LocalFolder.resolve(path, in: root) else { throw SyncFailure.changed }
            guard try LocalFolder.currentHash(file) == mine.hash else { throw SyncFailure.changed }
            try await remote.upload(path, from: file, modified: mine.modified, hash: mine.hash, replaces: replaces)
        }

        func fetch(_ path: String, _ theirs: SyncEntry, replacing previous: String?) async throws {
            guard let target = LocalFolder.resolve(path, in: root) else { throw SyncFailure.changed }
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("sync-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temporary) }
            try await remote.download(path, to: temporary)
            try LocalFolder.place(temporary, at: target, size: theirs.size, hash: theirs.hash, modified: theirs.modified, replacing: previous,
                                  recycle: recycle)
        }

        for action in actions.filter({ !$0.removes }) + actions.filter(\.removes) {
            guard !Task.isCancelled else { break }
            do {
                switch action {
                case let .upload(path):
                    guard let mine = l[path] else { continue }
                    try await send(path, mine, replaces: r[path]?.hash)
                    transferred[path] = mine.hash
                case let .download(path):
                    guard let theirs = r[path] else { continue }
                    try await fetch(path, theirs, replacing: l[path]?.hash)
                    transferred[path] = theirs.hash
                case let .deleteLocal(path):
                    guard let mine = l[path], let file = LocalFolder.resolve(path, in: root) else { continue }
                    guard try LocalFolder.currentHash(file) == mine.hash else { throw SyncFailure.changed }
                    _ = try recycle(file)
                case let .deleteRemote(path):
                    guard let theirs = r[path] else { continue }
                    try await remote.delete(path, hash: theirs.hash)
                    // Done its job: a file that comes back to the Mac later comes down again.
                    state.tombstones[path] = nil
                case let .conflict(path, keptAs):
                    guard let mine = l[path], let theirs = r[path] else { continue }
                    try await remote.move(path, to: keptAs, hash: theirs.hash)
                    var kept = theirs
                    kept.path = keptAs
                    try await fetch(keptAs, kept, replacing: nil)
                    transferred[keptAs] = theirs.hash
                    try await send(path, mine, replaces: nil)
                    transferred[path] = mine.hash
                }
            } catch {
                report.failures.append((action, error))
                log.error("sync: \(String(describing: action), privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
        }

        // What both sides hold now is the base of the next sync.
        let merged = known.merging(l) { _, new in new }
        guard let after = await Task.detached(priority: .utility, operation: { LocalFolder.scan(root, known: merged) }).value else { return report }
        let remoteAfter: MacWire.SyncListing? = actions.isEmpty ? listing : try? await remote.list()
        let mineAfter = Dictionary(after.files.map { ($0.path, $0.hash) }, uniquingKeysWith: { a, _ in a })
        let theirsAfter = remoteAfter.map { Dictionary($0.files.map { ($0.path, $0.hash) }, uniquingKeysWith: { a, _ in a }) }
        let heldAfter = SyncHeld(heldHere + after.held + heldThere + (remoteAfter?.held ?? []))
        var newBase: [String: String] = [:]
        for path in Set(mineAfter.keys).union(theirsAfter.map { Array($0.keys) } ?? Array(r.keys)) {
            if let mine = mineAfter[path], mine == theirsAfter?[path] {
                newBase[path] = mine
            } else if let copied = transferred[path] {
                // Both sides had this content when it was copied, even if one changed it since.
                newBase[path] = copied
            } else if let mine = l[path]?.hash, mine == r[path]?.hash {
                newBase[path] = mine
            } else if let old = base[path] {
                newBase[path] = old
            }
        }
        for (path, hash) in base where newBase[path] == nil && heldAfter.holds(path) { newBase[path] = hash }
        state.bases[key] = newBase
        if key != oldKey { state.bases[oldKey] = nil }
        var lastLocal = Dictionary(after.files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        for (path, entry) in state.lastLocal where lastLocal[path] == nil && SyncHeld(after.held).holds(path) { lastLocal[path] = entry }
        state.lastLocal = lastLocal
        state.tombstones = SyncPlanner.tombstones(previous: [:], current: after.files, tombstones: state.tombstones, now: now)
        state.lastSync[key] = now
        return report
    }
}
