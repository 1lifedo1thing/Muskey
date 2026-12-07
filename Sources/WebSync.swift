import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "WebSync")

/// The folder of Settings > Remote > Synced folder, which the iPhone app syncs with its Muskey folder in both
/// directions. The Mac lists its files with a content hash, and keeps a tombstone for 30 days for each file that was
/// removed, whether from the iPhone or in Finder, so the iPhone removes its copy instead of sending it back. The iPhone
/// decides what goes where: the Mac only lists, sends, receives, moves and removes files inside the folder.
enum WebSync {
    static let folderKey = "remoteSyncFolder"
    static let tombstoneAge: TimeInterval = 30 * 24 * 3600

    static var folder: URL? {
        UserDefaults.standard.string(forKey: folderKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    struct File: Codable, Sendable {
        let path: String
        let size: Int64
        /// Seconds since 1970.
        let modified: Double
        let hash: String
    }

    struct Tombstone: Codable, Sendable {
        let path: String
        let deleted: Double
        let hash: String?
    }

    struct Listing: Encodable, Sendable {
        let name: String
        let files: [File]
        let tombstones: [Tombstone]
    }

    /// The files as the last listing found them, which tells the removed ones apart, and the tombstones.
    private struct State: Codable {
        var folder: String
        var files: [String: File] = [:]
        var tombstones: [String: Tombstone] = [:]
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// Every change to the folder and to the state, one at a time.
    private static let lock = NSLock()

    private static var stateFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Muskey/sync.json")
    }

    private static func loadState(_ folder: URL) -> State {
        guard let data = try? Data(contentsOf: stateFile), let state = try? JSONDecoder().decode(State.self, from: data), state.folder == folder.path
        else { return State(folder: folder.path) }
        return state
    }

    private static func saveState(_ state: State) {
        try? FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
    }

    /// Lists the folder, and adds a tombstone for each file that the last listing had and this one doesn't. A folder
    /// that can't be reached lists nothing, so a drive that isn't plugged in never reads as every file removed.
    static func list() throws -> Listing {
        try lock.withLock {
            guard let folder else { throw Failure("No synced folder on the Mac") }
            guard (try? folder.checkResourceIsReachable()) == true else { throw Failure("The synced folder can't be reached") }
            var state = loadState(folder)
            let now = Date().timeIntervalSince1970
            var current: [String: File] = [:]
            let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
            let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
            let root = folder.standardizedFileURL.path
            while let url = walker?.nextObject() as? URL {
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                let path = String(url.standardizedFileURL.path.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                guard !path.isEmpty else { continue }
                let size = Int64(values.fileSize ?? 0)
                let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
                if let known = state.files[path], known.size == size, known.modified == modified {
                    current[path] = known
                } else if let hash = ContentHash.of(url) {
                    current[path] = File(path: path, size: size, modified: modified, hash: hash)
                }
            }
            for (path, file) in state.files where current[path] == nil {
                state.tombstones[path] = Tombstone(path: path, deleted: now, hash: file.hash)
            }
            for path in current.keys { state.tombstones[path] = nil }
            state.tombstones = state.tombstones.filter { now - $0.value.deleted < tombstoneAge }
            state.files = current
            saveState(state)
            return Listing(name: folder.lastPathComponent, files: current.values.sorted { $0.path < $1.path },
                           tombstones: state.tombstones.values.sorted { $0.path < $1.path })
        }
    }

    /// A path sent by the iPhone as a file inside the folder, or nil: no empty, hidden, `.` or `..` parts, and no link
    /// inside the folder that leads out of it.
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
        return url
    }

    /// Puts a file that the iPhone sent at `relative`, with its date, in place of the one there.
    static func receive(_ upload: URL?, at relative: String, modified: Double?) throws -> File {
        try lock.withLock {
            guard let folder, let target = resolve(relative) else { throw Failure("That path isn't in the synced folder") }
            var state = loadState(folder)
            let fm = FileManager.default
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            if let upload {
                try fm.moveItem(at: upload, to: target)
                try? fm.removeItem(at: upload.deletingLastPathComponent())
            } else {
                guard fm.createFile(atPath: target.path, contents: Data()) else { throw Failure("The file couldn't be written") }
            }
            if let modified, modified.isFinite, modified > 0 {
                try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: target.path)
            }
            let values = try target.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let file = File(path: relative, size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0,
                            hash: ContentHash.of(target) ?? "")
            state.files[relative] = file
            state.tombstones[relative] = nil
            saveState(state)
            log.info("sync: received a file of \(file.size) bytes")
            return file
        }
    }

    /// Moves a file removed on the iPhone to the Trash, so nothing the iPhone removes is lost for good, and keeps its
    /// tombstone.
    static func delete(_ relative: String) throws {
        try lock.withLock {
            guard let folder, let target = resolve(relative) else { throw Failure("That path isn't in the synced folder") }
            var state = loadState(folder)
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.trashItem(at: target, resultingItemURL: nil)
            }
            state.tombstones[relative] = Tombstone(path: relative, deleted: Date().timeIntervalSince1970, hash: state.files[relative]?.hash)
            state.files[relative] = nil
            saveState(state)
            log.info("sync: moved a file to the Trash")
        }
    }

    /// Renames the Mac's copy of a file that changed on both sides, before the iPhone sends its own copy.
    static func move(_ from: String, to: String) throws -> File {
        try lock.withLock {
            guard let folder, let source = resolve(from), let target = resolve(to) else { throw Failure("That path isn't in the synced folder") }
            guard !FileManager.default.fileExists(atPath: target.path) else { throw Failure("A file is already there") }
            var state = loadState(folder)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: source, to: target)
            let values = try target.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let file = File(path: to, size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0,
                            hash: ContentHash.of(target) ?? "")
            state.files[from] = nil
            state.files[to] = file
            state.tombstones[to] = nil
            saveState(state)
            return file
        }
    }
}
