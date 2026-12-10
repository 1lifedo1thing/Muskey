import Foundation

/// Choose Folder in Setup: copies the songs of a folder picked in Files into the Muskey folder, under a folder of the
/// same name, with the folders inside it kept. A song that is there already with the same content isn't copied again,
/// and another file of the same name stays while the new one takes the next free name, as with files opened in Muskey.
enum FolderImport {
    struct Progress: Equatable, Sendable {
        var done: Int
        var total: Int
    }

    enum Failure: Error, Equatable {
        /// The folder holds no audio files, by its name.
        case noSongs(String)
        /// Files couldn't read the folder, or none of its songs could be copied.
        case unreadable
    }

    /// The audio files inside a folder and its folders, hidden files left out, in the order of their paths.
    nonisolated static func songs(in folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])?
            .allObjects as? [URL] ?? []
        return files
            .filter { Library.audioExtensions.contains($0.pathExtension.lowercased()) }
            .filter { (try? $0.resourceValues(forKeys: Set(keys)).isRegularFile) != false }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// Copies the songs of `folder` into `root`, and gives how many of them are in `root` afterwards. A folder that is
    /// inside `root` already is only counted. Each file is read through a file coordinator, so a song that Files keeps
    /// in iCloud only is downloaded first.
    nonisolated static func copy(_ folder: URL, into root: URL, progress: (Progress) -> Void = { _ in }) throws -> Int {
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let source = folder.standardizedFileURL
        let songs = songs(in: source)
        guard !songs.isEmpty else { throw Failure.noSongs(source.lastPathComponent) }
        let rootPath = root.standardizedFileURL.path
        if source.path == rootPath || source.path.hasPrefix(rootPath + "/") { return songs.count }

        let target = root.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        let fm = FileManager.default
        var copied = 0
        progress(Progress(done: 0, total: songs.count))
        for (index, file) in songs.enumerated() {
            let inside = String(file.standardizedFileURL.path.dropFirst(source.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let dest = target.appendingPathComponent(inside)
            try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            var error: NSError?
            NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &error) { readable in
                let written = AppModel.copyIn(readable, to: dest)
                if fm.fileExists(atPath: written.path) { copied += 1 }
            }
            progress(Progress(done: index + 1, total: songs.count))
        }
        guard copied > 0 else { throw Failure.unreadable }
        return copied
    }
}
