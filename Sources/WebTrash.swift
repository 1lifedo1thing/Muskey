import Foundation

/// Moves songs of the folders in Settings > Remote to the Trash for the iPhone app, which names each song by the path
/// of its listing: the folder's name, then the path inside it. Only audio and video files inside those folders move,
/// never a file that a link leads to, nor one whose folders lead out of them through a link. A folder that held a
/// moved song and holds nothing else afterwards moves to the Trash too, so deleting an album on the iPhone doesn't leave
/// its empty folder behind. The roots themselves never move.
enum WebTrash {
    /// A folder of Settings > Remote: its name in the listing and its real path, with every link followed.
    struct Root: Sendable {
        let name: String
        let path: String
    }

    /// What happened to each path that the iPhone sent. `synced` holds the files of the Synced folder.
    struct Result: Codable, Equatable, Sendable {
        var moved: [String] = []
        var synced: [String] = []
        /// Paths that name no file, as after the file was moved or deleted in Finder.
        var missing: [String] = []
        /// Paths outside the folders, links, and files that aren't songs.
        var refused: [String] = []
    }

    /// The most paths that one request takes.
    static let limit = 20000

    /// The file that `path` names inside one of `roots`, or nil for a path that leads out of them or names something
    /// other than a song.
    static func resolve(_ path: String, in roots: [Root], extensions: Set<String>) -> URL? {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"), path.utf8.count < 4096 else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, let root = roots.first(where: { $0.name == parts[0] }) else { return nil }
        let inside = Array(parts.dropFirst())
        guard inside.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && $0.utf8.count <= 255 }) else { return nil }
        guard let name = inside.last, extensions.contains((name as NSString).pathExtension.lowercased()) else { return nil }
        let base = real(root.path)
        // The deepest folder of the path that exists, with its links followed, must lie inside the root.
        var existing = inside.dropLast()
        while !existing.isEmpty, !FileManager.default.fileExists(atPath: base + "/" + existing.joined(separator: "/")) {
            existing = existing.dropLast()
        }
        let folder = real(existing.isEmpty ? base : base + "/" + existing.joined(separator: "/"))
        guard folder == base || folder.hasPrefix(base + "/") else { return nil }
        let rest = inside.dropFirst(existing.count)
        return URL(fileURLWithPath: ([folder] + rest).joined(separator: "/"))
    }

    /// Moves the songs at `paths` with `move`, which is the Trash outside of tests.
    static func trash(_ paths: [String], in roots: [Root], extensions: Set<String>,
                      move: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> Result {
        var result = Result()
        var seen: Set<String> = []
        var folders: [(folder: String, root: String)] = []
        for path in paths.prefix(limit) where seen.insert(path).inserted {
            guard let url = resolve(path, in: roots, extensions: extensions),
                  let root = roots.first(where: { $0.name == path.split(separator: "/").first.map(String.init) })
            else {
                result.refused.append(path)
                continue
            }
            // The attributes of the item itself: a link to a song isn't a song of the folder.
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
                result.missing.append(path)
                continue
            }
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                result.refused.append(path)
                continue
            }
            do {
                try move(url)
                result.moved.append(path)
                folders.append((url.deletingLastPathComponent().path, real(root.path)))
            } catch {
                result.refused.append(path)
            }
        }
        moveEmptyFolders(folders, move: move)
        return result
    }

    /// Moves each folder that holds nothing but hidden files, and then its parent if that holds nothing else either,
    /// up to the root, which stays.
    private static func moveEmptyFolders(_ folders: [(folder: String, root: String)], move: (URL) throws -> Void) {
        var done: Set<String> = []
        // The deepest folders first, so a parent is checked after its folders moved.
        for (start, root) in folders.sorted(by: { $0.folder.count > $1.folder.count }) {
            var folder = start
            while folder.hasPrefix(root + "/"), done.insert(folder).inserted {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? ["?"]
                guard names.allSatisfy({ $0.hasPrefix(".") }), (try? move(URL(fileURLWithPath: folder, isDirectory: true))) != nil else { break }
                folder = (folder as NSString).deletingLastPathComponent
            }
        }
    }

    /// The path with every link followed, as `realpath` gives it, or the path itself when it doesn't exist.
    static func real(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
