import Darwin
import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "WebSync")

/// The folder of Settings > Remote > Synced folder, which the iPhone app syncs with its Muskey folder in both
/// directions. The Mac lists its files with a content hash, and keeps a tombstone for 30 days for each file that was
/// removed, whether from the iPhone or in Finder, so the iPhone removes its copy instead of sending it back. The iPhone
/// decides what goes where: the Mac only lists, sends, receives, moves and removes files inside the folder.
///
/// The folder is usually a real music library, so every change is checked against what the iPhone saw: a file is
/// replaced, moved or removed only while it still has the hash that the iPhone's listing had, and a replaced or
/// removed file goes to the Trash, never away for good.
enum WebSync {
    static let folderKey = "remoteSyncFolder"
    static let tombstoneAge: TimeInterval = 30 * 24 * 3600

    /// Tests point the sync at temporary folders, and move what would go to the Trash into a folder of their own.
    nonisolated(unsafe) static var testFolder: URL?
    nonisolated(unsafe) static var testStateFile: URL?
    /// Moves a file to the Trash and gives where it went.
    nonisolated(unsafe) static var moveToTrash: (URL) throws -> URL? = { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    static var folder: URL? {
        if let testFolder { return testFolder }
        return UserDefaults.standard.string(forKey: folderKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    struct File: Codable, Sendable {
        var path: String
        var size: Int64
        /// Seconds since 1970.
        var modified: Double
        var hash: String
        /// When the file's attributes last changed, and its file number. With the size and the date, they tell whether
        /// the hash of the last listing still holds: a tag editor that keeps the date still changes them.
        var changed: Double?
        var inode: UInt64?
    }

    struct Tombstone: Codable, Sendable {
        let path: String
        let deleted: Double
        let hash: String?
    }

    struct Listing: Encodable, Sendable {
        let name: String
        /// Made when the setting points at a folder, so the iPhone keeps what it knows of each folder apart, even of
        /// two folders with the same name.
        let id: String
        let files: [File]
        let tombstones: [Tombstone]
        /// Files and folders that are there but couldn't be read this time. The iPhone leaves them alone.
        let held: [String]
    }

    /// The files as the last listing found them, which tells the removed ones apart, and the tombstones.
    private struct State: Codable {
        var folder: String
        var id: String?
        var files: [String: File] = [:]
        var tombstones: [String: Tombstone] = [:]
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// The answer when a file isn't what the iPhone's listing saw, which the iPhone tells apart from other failures.
    static let changedText = "The file changed on the Mac"

    /// Every change to the folder and to the state, one at a time.
    private static let lock = NSLock()

    private static var stateFile: URL {
        if let testStateFile { return testStateFile }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Muskey/sync.json")
    }

    private static func loadState(_ folder: URL) -> State {
        if let data = try? Data(contentsOf: stateFile), var state = try? JSONDecoder().decode(State.self, from: data), state.folder == folder.path {
            if state.id == nil { state.id = newID() }
            return state
        }
        return State(folder: folder.path, id: newID())
    }

    private static func newID() -> String { UUID().uuidString.lowercased() }

    private static func saveState(_ state: State) {
        try? FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
    }

    // MARK: Listing

    /// Lists the folder, and adds a tombstone for each file that the last listing had and this one doesn't. A folder
    /// that can't be reached or read throws, so a drive that isn't plugged in or a folder that Muskey lost access to
    /// never reads as every file removed. A file or a folder inside that can't be read is held: it gets no tombstone,
    /// and the iPhone leaves it alone.
    static func list(now: Date = Date()) throws -> Listing {
        try lock.withLock {
            guard let folder else { throw Failure("No synced folder on the Mac") }
            guard (try? folder.checkResourceIsReachable()) == true else { throw Failure("The synced folder can't be reached") }
            guard (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil else { throw Failure("The synced folder can't be read") }
            var state = loadState(folder)
            let scan = try scan(folder, known: state.files)
            let held = HeldPaths(scan.held)
            var kept = scan.files
            for (path, file) in state.files where kept[path] == nil {
                // A file that couldn't be read keeps what the last listing knew of it, so it can still be told apart
                // later from one that was removed.
                if held.holds(path) {
                    kept[path] = file
                } else {
                    state.tombstones[path] = Tombstone(path: path, deleted: now.timeIntervalSince1970, hash: file.hash)
                }
            }
            for path in scan.files.keys { state.tombstones[path] = nil }
            state.tombstones = state.tombstones.filter { now.timeIntervalSince1970 - $0.value.deleted < tombstoneAge }
            state.files = kept
            saveState(state)
            return Listing(name: folder.lastPathComponent, id: state.id ?? "", files: scan.files.values.sorted { $0.path < $1.path },
                           tombstones: state.tombstones.values.sorted { $0.path < $1.path }, held: scan.held.sorted())
        }
    }

    /// Finder gives a file this creation date while it copies it (kMagicBusyCreationDate, in seconds since 1904).
    static let busyDate = Date(timeIntervalSince1970: 0x4F3A_FDB0 - 2_082_844_800)

    struct Scan {
        var files: [String: File] = [:]
        var held: [String] = []
    }

    /// The files of `folder` with their hashes, reusing the hash of `known` for a file whose size, dates and file
    /// number didn't change. Hidden files, and files that Finder is still copying, are left out.
    static func scan(_ folder: URL, known: [String: File]) throws -> Scan {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .attributeModificationDateKey,
                                      .fileIdentifierKey, .creationDateKey]
        let root = folder.standardizedFileURL.path
        func relative(_ url: URL) -> String {
            String(url.standardizedFileURL.path.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        final class Errors: @unchecked Sendable { var paths: [String] = [] }
        let errors = Errors()
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                          errorHandler: { url, _ in
                                                              errors.paths.append(relative(url))
                                                              return true
                                                          })
        else { throw Failure("The synced folder can't be read") }
        var result = Scan()
        while let url = walker.nextObject() as? URL {
            let path = relative(url)
            guard !path.isEmpty else { continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                result.held.append(path)
                continue
            }
            guard values.isRegularFile == true else { continue }
            if let created = values.creationDate, abs(created.timeIntervalSince(busyDate)) < 1 {
                result.held.append(path)
                continue
            }
            let size = Int64(values.fileSize ?? 0)
            let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            let changed = values.attributeModificationDate?.timeIntervalSince1970
            let inode = values.fileIdentifier
            if let entry = known[path], entry.size == size, entry.modified == modified, entry.changed != nil, entry.changed == changed,
               entry.inode == inode
            {
                result.files[path] = entry
            } else if let hash = ContentHash.of(url) {
                result.files[path] = File(path: path, size: size, modified: modified, hash: hash, changed: changed, inode: inode)
            } else {
                result.held.append(path)
            }
        }
        // The folder itself failed: nothing in it can be told apart from removed.
        if errors.paths.contains("") { throw Failure("The synced folder can't be read") }
        result.held += errors.paths
        return result
    }

    /// Paths that a listing couldn't read, which hold everything inside them too.
    struct HeldPaths {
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

    // MARK: Paths

    /// A path sent by the iPhone as a file inside the folder, or nil: no empty, hidden, `.` or `..` parts, no link at
    /// the path itself, and no link inside the folder that leads out of it.
    static func resolve(_ relative: String) -> URL? {
        guard let folder, !relative.isEmpty, !relative.hasPrefix("/"), !relative.contains("\0"), relative.utf8.count < 1024 else { return nil }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && $0.utf8.count <= 255 }) else { return nil }
        let url = folder.appending(path: relative).standardizedFileURL
        let root = folder.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        // The deepest folder of the path that exists already, with its links followed, must lie inside the folder.
        var existing = url.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: existing.path), existing.path.count > 1 { existing = existing.deletingLastPathComponent() }
        guard (existing.resolvingSymlinksInPath().path + "/").hasPrefix(root) else { return nil }
        // A link at the path would be followed by a read, out of the folder.
        var info = stat()
        if lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK { return nil }
        return url
    }

    /// The hash of the file at `url`, or nil when nothing is there. Throws for a folder, a link or a file that can't be
    /// read, which a sync never replaces or removes. A name that differs only by case or by how its accents are
    /// written finds the same file on a Mac disk, so it counts as taken.
    static func currentHash(_ url: URL) throws -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw Failure("The file can't be read")
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Failure("Something other than a file is there") }
        guard let hash = ContentHash.of(url) else { throw Failure("The file can't be read") }
        return hash
    }

    /// Renames `from` to `to` without ever replacing a file at `to`.
    static func renameExclusive(_ from: URL, to: URL) throws {
        if renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        // Some disks (FAT, network shares) can't rename exclusively: check, then rename.
        guard code == ENOTSUP || code == EINVAL else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        var info = stat()
        guard lstat(to.path, &info) != 0, errno == ENOENT else { throw POSIXError(.EEXIST) }
        guard rename(from.path, to.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    // MARK: Changes

    /// Puts a file that the iPhone sent at `relative`, with its date. `hash` is the content hash of the file that the
    /// iPhone sent, and `replaces` the hash of the Mac's file that the iPhone's listing had at that path, or `none` for
    /// no file. When the folder holds something else there now (a file changed or added after the listing, or a name
    /// that differs only by case), nothing is written. A file that is replaced goes to the Trash.
    ///
    /// The file arrives under a hidden name next to its place and is checked before it is renamed, so a copy that
    /// fails halfway never leaves part of a file under the real name. Without `hash` and `replaces`, from an iPhone app
    /// made before these checks, the file is still written whole and the old one still goes to the Trash.
    static func receive(_ upload: URL, at relative: String, modified: Double?, hash: String? = nil, replaces: String? = nil) throws -> File {
        try lock.withLock {
            guard let folder, let target = resolve(relative) else { throw Failure("That path isn't in the synced folder") }
            let fm = FileManager.default
            if let hash, ContentHash.of(upload) != hash { throw Failure("The file didn't arrive whole") }
            let existing = try currentHash(target)
            switch replaces {
            case "none"?:
                guard existing == nil else { throw Failure(changedText) }
            case let expected?:
                guard existing == expected else { throw Failure(changedText) }
            case nil:
                break
            }
            var state = loadState(folder)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let temporary = target.deletingLastPathComponent().appending(path: ".muskey-sync-\(UUID().uuidString)")
            do {
                try fm.moveItem(at: upload, to: temporary)
            } catch {
                try? fm.removeItem(at: temporary)
                throw error
            }
            if let hash, ContentHash.of(temporary) != hash {
                try? fm.removeItem(at: temporary)
                throw Failure("The file didn't arrive whole")
            }
            if let modified, modified.isFinite, modified > 0 {
                try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: temporary.path)
            }
            var trashed: URL?
            if existing != nil {
                do {
                    trashed = try moveToTrash(target)
                } catch {
                    try? fm.removeItem(at: temporary)
                    throw error
                }
            }
            do {
                try renameExclusive(temporary, to: target)
            } catch {
                // The old file goes back in its place.
                if let trashed { try? renameExclusive(trashed, to: target) }
                try? fm.removeItem(at: temporary)
                throw error
            }
            let file = try entry(target, path: relative)
            state.files[relative] = file
            state.tombstones[relative] = nil
            saveState(state)
            log.info("sync: received a file of \(file.size) bytes")
            return file
        }
    }

    /// Moves a file removed on the iPhone to the Trash, so nothing the iPhone removes is lost for good, and keeps its
    /// tombstone. With `hash`, a file that changed since the iPhone's listing stays.
    static func delete(_ relative: String, hash: String? = nil, now: Date = Date()) throws {
        try lock.withLock {
            guard let folder, let target = resolve(relative) else { throw Failure("That path isn't in the synced folder") }
            var state = loadState(folder)
            let existing = try currentHash(target)
            if let hash, let existing, existing != hash { throw Failure(changedText) }
            if existing != nil { _ = try moveToTrash(target) }
            state.tombstones[relative] = Tombstone(path: relative, deleted: now.timeIntervalSince1970, hash: existing ?? state.files[relative]?.hash)
            state.files[relative] = nil
            saveState(state)
            log.info("sync: moved a file to the Trash")
        }
    }

    /// Renames the Mac's copy of a file that changed on both sides, before the iPhone sends its own copy. With `hash`,
    /// a file that changed since the iPhone's listing stays where it is. Nothing at `to` is ever replaced.
    static func move(_ from: String, to: String, hash: String? = nil) throws -> File {
        try lock.withLock {
            guard let folder, let source = resolve(from), let target = resolve(to) else { throw Failure("That path isn't in the synced folder") }
            guard let existing = try currentHash(source) else { throw Failure("The file isn't there") }
            if let hash, existing != hash { throw Failure(changedText) }
            guard try currentHash(target) == nil else { throw Failure("A file is already there") }
            var state = loadState(folder)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try renameExclusive(source, to: target)
            let file = try entry(target, path: to)
            state.files[from] = nil
            state.files[to] = file
            state.tombstones[to] = nil
            saveState(state)
            return file
        }
    }

    private static func entry(_ url: URL, path: String) throws -> File {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .attributeModificationDateKey, .fileIdentifierKey])
        guard let hash = ContentHash.of(url) else { throw Failure("The file can't be read") }
        return File(path: path, size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0,
                    hash: hash, changed: values.attributeModificationDate?.timeIntervalSince1970, inode: values.fileIdentifier)
    }
}
