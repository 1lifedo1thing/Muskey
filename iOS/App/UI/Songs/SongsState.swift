import Foundation
import Observation
import SwiftUI

/// A folder that the songs face lists at the end: the iPhone's Muskey folder, or one of the current Mac's folders.
enum FolderRef: Hashable {
    case iPhone
    /// A folder of a Mac's Settings > Remote, by its name as the first part of the Mac's song paths.
    case mac(macID: String, root: String)
}

/// A pill at the bottom of the songs face after an action that can't be seen otherwise: a removal with Undo, a queued
/// album, a saved recording.
struct SongsToast: Identifiable {
    let id = UUID()
    var text: String
    var actionLabel: String?
    var action: (@MainActor () -> Void)?
    /// Runs once the pill goes away without its action, like deleting a removed file for good.
    var expire: (@MainActor () -> Void)?
}

/// A pasted link that the Mac downloads.
struct LinkJob: Equatable {
    var url: URL
    var progress: Double?
    var failed = false
}

/// What the songs face and its sheets show and do. The Mac, the models and per-song memory aren't observable, so
/// `version` is bumped when they change and the views read it.
@MainActor @Observable
final class SongsState {
    let model: AppModel

    var query = ""
    var expandedAlbumID: String?
    var toast: SongsToast?
    var link: LinkJob?
    var nowPlaying: Song?
    var isRecording = false
    var micFailed = false
    var keeping: Set<String> = []
    var keepFailed: Set<String> = []
    var failedModels: Set<ModelKind> = []
    var version = 0
    var showSettings = false
    var showPairing = false
    var path: [FolderRef] = []

    private var toastTask: Task<Void, Never>?

    init(model: AppModel) {
        self.model = model
        // Chained, so another part that listens to the same Mac or models still hears about changes.
        if let mac = model.mac {
            let previous = mac.onChange
            mac.onChange = { [weak self] in
                previous?()
                MainActor.assumeIsolated { self?.version += 1 }
            }
        }
        if let models = model.models {
            let previous = models.onChange
            models.onChange = { [weak self] in
                previous?()
                MainActor.assumeIsolated { self?.version += 1 }
            }
        }
    }

    var library: Library { model.library }

    // MARK: Playing

    /// Plays a song from a list and turns the page back to the record.
    func play(_ song: Song, _ context: PlaybackContext) {
        Haptics.flip()
        model.face = .player
        Task { await model.player.play(song, context: context) }
    }

    /// Turns the page back to the record without changing the song.
    func flipToPlayer() {
        Haptics.flip()
        model.face = .player
    }

    // MARK: Queue

    func enqueue(_ songs: [Song]) {
        Haptics.tap()
        library.enqueue(songs)
    }

    func queueAlbum(_ album: Album) {
        Haptics.flip()
        library.enqueue(album.songs)
        show(SongsToast(text: "Album queued"))
    }

    func removeFromQueue(at index: Int) {
        Haptics.tap()
        var ids = library.queue.map(\.id)
        guard ids.indices.contains(index) else { return }
        ids.remove(at: index)
        library.queueIDs = ids
    }

    func moveQueue(from source: IndexSet, to destination: Int) {
        Haptics.tick()
        var ids = library.queue.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        library.queueIDs = ids
    }

    // MARK: Keep and remove

    func isKept(_ song: Song) -> Bool {
        _ = version
        return model.mac?.isKept(song) ?? false
    }

    func isCached(_ song: Song) -> Bool {
        _ = version
        return model.mac?.cachedFile(for: song) != nil
    }

    /// Keeps a Mac song on the iPhone (swipe left).
    func keep(_ song: Song) {
        guard let mac = model.mac else { return }
        Haptics.tap()
        keepFailed.remove(song.id)
        keeping.insert(song.id)
        Task {
            do {
                try await mac.keep(song)
            } catch {
                keepFailed.insert(song.id)
            }
            keeping.remove(song.id)
            version += 1
        }
    }

    /// Removes an iPhone song (swipe left). The file waits in a temporary folder while the Removed pill shows, so
    /// Undo puts it back, and is deleted for good once the pill goes away.
    func remove(_ song: Song) {
        guard case let .local(path) = song.source else { return }
        Haptics.tap()
        let fm = FileManager.default
        let file = Library.folder.appendingPathComponent(path)
        let holder = fm.temporaryDirectory.appendingPathComponent("Removed/\(UUID().uuidString)", isDirectory: true)
        let held = holder.appendingPathComponent(file.lastPathComponent)
        try? fm.createDirectory(at: holder, withIntermediateDirectories: true)
        let moved = (try? fm.moveItem(at: file, to: held)) != nil
        let index = library.localSongs.firstIndex { $0.id == song.id }
        let queueBefore = library.queueIDs
        library.localSongs.removeAll { $0.id == song.id }
        library.queueIDs.removeAll { $0 == song.id }
        if expandedAlbumID == song.albumID, library.album(id: song.albumID) == nil { expandedAlbumID = nil }
        show(SongsToast(text: "Removed", actionLabel: "Undo", action: { [weak self] in
            guard let self else { return }
            if moved {
                try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.moveItem(at: held, to: file)
            }
            try? fm.removeItem(at: holder)
            if !library.localSongs.contains(where: { $0.id == song.id }) {
                library.localSongs.insert(song, at: min(index ?? 0, library.localSongs.count))
            }
            library.queueIDs = queueBefore
            Haptics.tap()
        }, expire: {
            try? fm.removeItem(at: holder)
        }))
    }

    // MARK: Pills

    func show(_ new: SongsToast) {
        toastTask?.cancel()
        toast?.expire?()
        withAnimation(.spring(duration: 0.35)) { toast = new }
        let id = new.id
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, self.toast?.id == id else { return }
            self.toast?.expire?()
            withAnimation(.easeOut(duration: 0.25)) { self.toast = nil }
        }
    }

    func runToastAction() {
        guard let toast else { return }
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.25)) { self.toast = nil }
        toast.action?()
    }

    // MARK: Links

    /// A pasted http(s) link in the search bar.
    var linkInQuery: URL? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(" "), let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host(), host.contains(".") else { return nil }
        return url
    }

    /// Sends a link to the Mac, which downloads it and returns the file, then plays it.
    func download(_ url: URL) {
        guard let mac = model.mac else { return }
        Haptics.tap()
        link = LinkJob(url: url, progress: 0)
        Task {
            do {
                let file = try await mac.download(link: url) { progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.link?.url == url, self.link?.failed == false else { return }
                        self.link?.progress = progress
                    }
                }
                let song = await importFile(file)
                link = nil
                query = ""
                play(song, .single)
            } catch {
                link = LinkJob(url: url, progress: nil, failed: true)
            }
        }
    }

    /// Puts a file into the Muskey folder (if it isn't there already) and into the list of iPhone songs, without
    /// reading the whole folder again.
    func importFile(_ file: URL) async -> Song {
        let fm = FileManager.default
        let root = Library.folder.standardizedFileURL.path
        var dest = file.standardizedFileURL
        if !dest.path.hasPrefix(root + "/") {
            dest = Library.folder.appendingPathComponent(file.lastPathComponent)
            var n = 2
            while fm.fileExists(atPath: dest.path) {
                let base = file.deletingPathExtension().lastPathComponent
                dest = Library.folder.appendingPathComponent("\(base) \(n).\(file.pathExtension)")
                n += 1
            }
            try? fm.copyItem(at: file, to: dest)
        }
        let rel = String(dest.standardizedFileURL.path.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let song = await Library.readTags(dest, id: "local:" + rel, source: .local(path: rel))
        library.localSongs.removeAll { $0.id == song.id }
        library.localSongs.append(song)
        return song
    }

    // MARK: Recording

    func toggleRecording() {
        guard let recorder = model.recorder else { return }
        if recorder.isRecording {
            stopRecording()
            return
        }
        do {
            try recorder.start()
            Haptics.tap()
            micFailed = false
            isRecording = true
        } catch {
            micFailed = true
        }
    }

    func stopRecording() {
        guard let recorder = model.recorder else { return }
        Haptics.tap()
        isRecording = false
        Task {
            guard let file = try? await recorder.stop() else { return }
            let song = await importFile(file)
            show(SongsToast(text: "Saved in Recordings", actionLabel: "Play", action: { [weak self] in
                self?.play(song, .folder(id: self?.model.player.folderID(of: song) ?? ""))
            }))
        }
    }

    // MARK: The Mac

    /// Name of a paired Mac, for the folder rows.
    func macName(_ id: String?) -> String? {
        _ = version
        return model.mac?.macs.first { $0.id == id }?.name
    }

    func select(_ mac: MacInfo) {
        guard model.mac?.current?.id != mac.id else { return }
        Haptics.tick()
        model.mac?.current = mac
        // The songs of the Mac that was picked replace the other's, or none while it doesn't answer.
        library.macSongs = []
        nowPlaying = nil
        version += 1
    }

    /// Reads the current Mac's songs, after launch and whenever another Mac is picked.
    func loadMacSongs() async {
        guard let mac = model.mac, mac.current != nil else { return }
        if let songs = try? await mac.songs() { library.macSongs = songs }
    }

    /// Asks the Mac what it plays from another app, every few seconds while the songs face is up.
    func watchNowPlaying() async {
        guard let mac = model.mac else { return }
        while !Task.isCancelled, model.face == .songs {
            nowPlaying = mac.current == nil ? nil : await mac.nowPlaying()
            try? await Task.sleep(for: .seconds(5))
        }
    }
}
