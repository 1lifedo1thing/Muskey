import Foundation
import Observation
import SwiftUI

/// A folder that the songs face lists at the end: the iPhone's Muskey folder, or one of the current Mac's folders.
enum FolderRef: Hashable {
    case iPhone
    /// A folder of a Mac's Settings > Remote, by its name as the first part of the Mac's song paths.
    case mac(macID: String, root: String)
}

/// A pill at the bottom of the songs face after an action that can't be seen otherwise: Hidden with Undo, a queued
/// album.
struct SongsToast: Identifiable {
    let id = UUID()
    var text: String
    var actionLabel: String?
    var action: (@MainActor () -> Void)?
    /// Runs once the pill goes away without its action.
    var expire: (@MainActor () -> Void)?
}

/// A control that Delete or Remove was used from, which shows the red pill when the Mac doesn't do it: a song row, the
/// open album's heading for the album or its artist, a folder's heading, or a folder row of the Folders section. Folders
/// go by their place, as `HiddenSet.place` writes it.
enum SongsControl: Hashable {
    case song(String)
    case album(String)
    case artist(String)
    case folder(String)
    case root(String)
}

/// A Delete that waits for its dialog: the songs, the name that the dialog asks about, and the control it came from.
struct PendingDelete: Identifiable {
    let id = UUID()
    var name: String
    var songs: [Song]
    var control: SongsControl
}

/// A Remove of a Mac's folder that waits for its dialog.
struct PendingUnshare: Identifiable {
    let id = UUID()
    var macID: String
    var root: String
    var count: Int
}

/// A pasted link that the Mac or the iPhone downloads.
struct LinkJob: Equatable {
    var url: URL
    var progress: Double?
    var failed = false
}

/// Where an album is added, which decides whether it keeps going when Muskey leaves the screen.
enum AlbumPlace: String, Codable {
    /// The Mac downloads the songs, whatever the iPhone does meanwhile.
    case mac
    /// The iPhone downloads them, and iOS keeps Muskey running for it in the background.
    case iPhoneBackground
    /// The iPhone downloads them, and iOS refused the background task, so they download while Muskey is open.
    case iPhoneOpen

    var onIPhone: Bool { self != .mac }
}

/// Add Album of a pasted list, while it adds and after it was added, failed or stopped. It is kept in a file, so an
/// add that stopped when Muskey quit shows with Resume after the next launch.
struct AlbumAdding: Equatable, Codable {
    var url: URL
    var status: AlbumStatus?
    var failed = false
    /// The Mac that adds the album, or nil when the iPhone adds it.
    var mac: String?
    /// The list that was read from the link, which Resume adds again.
    var details: MacWire.LinkDetails?
    var place: AlbumPlace = .iPhoneOpen

    /// `3 of 12`, once the songs are known.
    var count: String? {
        guard let status, status.total > 0 else { return nil }
        return "\(status.completed) of \(status.total)"
    }

    var added: Bool { status?.done == true && !failed }
    /// It stopped before every song was tried, and Resume goes on from where it stopped.
    var stopped: Bool { failed && status?.stopped == true }
    /// The songs still download.
    var running: Bool { !failed && status?.done != true }

    /// `Stopped at 4 of 12`, `2 songs failed`, or `Adding failed` when no song was the cause.
    var failure: String {
        if stopped, let status { return "Stopped at \(status.completed) of \(status.total)" }
        guard let failedSongs = status?.failed, failedSongs > 0 else { return "Adding failed" }
        return failedSongs == 1 ? "1 song failed" : "\(failedSongs) songs failed"
    }

    /// The line under the buttons while the songs download: whether the add keeps going when Muskey leaves the screen.
    var placeLine: String {
        switch place {
        case .mac: "Downloading on \(mac ?? "the Mac") · safe to close Muskey"
        case .iPhoneBackground: "Downloading on this iPhone · safe to switch apps"
        case .iPhoneOpen: "Downloading on this iPhone · keep Muskey open"
        }
    }

    /// The song of the add that a row of the list is, by its link or its place in the list.
    func track(for entry: MacWire.LinkDetails.Entry, at index: Int) -> AlbumTrack? {
        status?.track(for: entry.link, at: index, title: entry.title)
    }
}

/// The last album that was added, in Application Support, so an add that stopped or that the Mac still runs is
/// found again after Muskey was quit.
enum AlbumAddStore {
    static var url: URL {
        if SongsTestProbe.enabled { return FileManager.default.temporaryDirectory.appending(path: "mock-album-add.json") }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appending(path: "AlbumAdd.json")
    }

    static func load() -> AlbumAdding? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(AlbumAdding.self, from: $0) }
    }

    static func save(_ adding: AlbumAdding?) {
        guard let adding else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(adding).write(to: url, options: .atomic)
    }
}

/// What the Mac or the iPhone read from the link in the search bar.
enum LinkLookup: Equatable {
    case reading
    case ready(MacWire.LinkDetails)
    case failed(SongsFailure)
    /// After the ✕ of a failed read: the row downloads the link as it is, as before links were read.
    case plain
}

struct LinkRead: Equatable {
    var url: URL
    var state: LinkLookup
}

/// What the songs face and its sheets show and do. The Mac, the models and per-song memory aren't observable, so
/// `version` is bumped when they change and the views read it.
@MainActor @Observable
final class SongsState {
    let model: AppModel

    var query = ""
    var expandedAlbumID: String?
    /// The album ids of the last Smart or Random draw, which the grid keeps until the shuffle button or another order
    /// asks for a new one. Albums added after the draw come after it.
    @ObservationIgnored private var drawnAlbums: [String] = []
    /// Bumped after each new draw, so the grid reads the albums again.
    private(set) var draws = 0
    /// Where the sleeve flow of Smart and Random stands, kept here so it stays after the list scrolls it away.
    @ObservationIgnored let albumFlow = SleeveFlowModel()
    /// The songs face read its launch arguments and Setup into this state, which it does once.
    @ObservationIgnored var prepared = false
    /// The row that the list scrolls to the top next, set when an album opens.
    var scrollTarget: String?
    /// Select is on for the Queue, and the rows picked by their place in it.
    var queueSelecting = false
    var queueSelection: Set<Int> = []
    var toast: SongsToast?
    var link: LinkJob?
    var linkRead: LinkRead?
    /// Play all of a pasted list, while its first song downloads or after it failed. The url is the pasted link.
    var playingAll: LinkJob?
    var addingAlbum: AlbumAdding? {
        didSet { if addingAlbum != oldValue { keepAlbum(oldValue) } }
    }
    /// The album that the grid or the vinyl cabinet brings into view next, after it was added.
    var revealAlbumID: String?
    var nowPlaying: Song?
    var keeping: Set<String> = []
    /// Songs whose Mac Retry asks whether it answers again, by song id.
    var checking: Set<String> = []
    /// Song rows whose keep or play failed, by song id.
    var rowFailures: [String: SongsRowFailure] = [:]
    /// Pair again in Settings, after a request to the Mac failed because it refused the pairing key.
    var macFailure: SongsFailure?
    /// The Mac whose Not reachable or Pair again pill was dismissed, until it answers again.
    var dismissedUnreachable: String?
    var failedModels: Set<ModelKind> = []
    var pendingDelete: PendingDelete?
    var pendingUnshare: PendingUnshare?
    /// Deletes and Removes that wait for the Mac, by the control they came from, which shows a spinner meanwhile.
    var working: Set<SongsControl> = []
    /// Headings and folder rows whose Delete or Remove failed. A song row's failure is in `rowFailures`.
    var controlFailures: [SongsControl: SongsRowFailure] = [:]
    var version = 0
    var showSettings = false
    var showPairing = false
    /// Setup over the whole screen, on the first launch.
    var showSetup = false
    var path: [FolderRef] = []
    /// The glass button at the bottom right shows its controls.
    var controlsOpen = false
    /// The search bar at the bottom is open, which it also is while the query has text.
    var searching = false
    /// Rows whose swipe buttons show, by row and edge. The record and the glass button at the bottom right fade out
    /// meanwhile, so they don't cover the buttons of a row at their height.
    private(set) var openSwipes: Set<String> = []

    private var toastTask: Task<Void, Never>?
    /// Downloads the songs of a list after its first one, as the Queue needs them.
    private var listTask: Task<Void, Never>?
    /// The adds that run, by their link, which a Resume or the end of a background task stops.
    @ObservationIgnored private var albumTasks: [URL: Task<Void, Never>] = [:]
    /// The task that keeps an album that the iPhone adds going in the background.
    @ObservationIgnored private var albumBackgrounds: [URL: AlbumBackground] = [:]
    /// When the add was written to its file last, since its percent changes many times a second.
    @ObservationIgnored private var albumKept = Date.distantPast

    /// The albums in the order of the songs face: by artist in A–Z, or in the order of the last draw, which is made
    /// the first time the albums show in Smart or Random.
    func orderedAlbums() -> [Album] {
        _ = draws
        let all = model.library.artists.flatMap(\.albums)
        let order = model.settings.songsAlbums
        guard order != .alphabetical else { return all }
        let library = model.library
        if drawnAlbums.isEmpty { drawnAlbums = AlbumOrder.draw(all, order, plays: { library.plays(of: $0) }) }
        return AlbumOrder.arrange(all, drawn: drawnAlbums)
    }

    /// The albums show as the vinyl cabinet rather than the grid, as the Album view setting picks for the order.
    var showsCabinet: Bool { model.settings.albumView.cabinet(for: model.settings.songsAlbums) }

    func setAlbumView(_ view: AlbumView) {
        guard view != model.settings.albumView else { return }
        // An album open in the grid would otherwise come up in a sheet over the sleeves, and the other way around.
        expandedAlbumID = nil
        model.settings.albumView = view
    }

    func setAlbumOrder(_ order: AlbumOrder) {
        guard order != model.settings.songsAlbums else { return }
        // An album open in the grid would otherwise come up in a sheet over the sleeves, and the other way around.
        expandedAlbumID = nil
        model.settings.songsAlbums = order
        drawnAlbums = []
        draws += 1
    }

    /// The shuffle button: another Smart or Random order.
    func drawAlbumsAgain() {
        drawnAlbums = []
        draws += 1
    }

    init(model: AppModel) {
        self.model = model
        // Chained, so another part that listens to the same Mac or models still hears about changes.
        if let mac = model.mac {
            let previous = mac.onChange
            mac.onChange = { [weak self] in
                previous?()
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // A Mac that answers again shows its Not reachable pill the next time it stops answering.
                    if let mac = self.model.mac, let current = mac.current, mac.status(of: current) == .connected,
                       self.dismissedUnreachable == current.id {
                        self.dismissedUnreachable = nil
                    }
                    // Not reachable goes away from the songs whose Mac answers again.
                    for (id, failure) in self.rowFailures where failure.pill == .notReachable {
                        if let song = self.library.song(id: id), self.model.canPlay(song) { self.rowFailures[id] = nil }
                    }
                    self.version += 1
                }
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

    /// Plays a song from a list and turns the page back to the record. The page turn plays its own haptic. A song
    /// that doesn't start leaves a red pill on its row, seen once the page turns back. The row of the song that plays
    /// only turns the page back, since a double tap on the record is what starts a song over.
    func play(_ song: Song, _ context: PlaybackContext) {
        guard model.canPlay(song) else { return unreachable(song, context) }
        rowFailures[song.id] = nil
        model.face = .player
        if model.player.song?.id == song.id, model.player.activity?.failed != true { return }
        Task {
            let player = model.player
            await player.play(song, context: context)
            guard player.song?.id == song.id, player.activity?.failed == true else { return }
            let pill = await rowPill(of: nil, for: song) ?? .didntStart
            var retry: (@MainActor () -> Void)?
            if pill != .notOnMac { retry = { [weak self] in self?.play(song, context) } }
            rowFailures[song.id] = SongsRowFailure(pill: pill, retry: retry)
        }
    }

    /// A song that needs a Mac that doesn't answer stays on the songs face: its row says Not reachable at once, and
    /// Retry, or another tap, asks the Mac whether it answers now and plays the song if it does.
    private func unreachable(_ song: Song, _ context: PlaybackContext) {
        if rowFailures[song.id]?.pill == .notReachable { return retryUnreachable(song, context) }
        Haptics.tap()
        rowFailures[song.id] = SongsRowFailure(pill: .notReachable, retry: { [weak self] in self?.retryUnreachable(song, context) })
    }

    private func retryUnreachable(_ song: Song, _ context: PlaybackContext) {
        guard !checking.contains(song.id) else { return }
        Haptics.tap()
        rowFailures[song.id] = nil
        checking.insert(song.id)
        Task {
            if let mac = model.mac, let info = mac.mac(id: song.macID) { _ = await mac.check(info) }
            model.macsChanged()
            checking.remove(song.id)
            if model.canPlay(song) {
                play(song, context)
            } else {
                rowFailures[song.id] = SongsRowFailure(pill: .notReachable, retry: { [weak self] in self?.retryUnreachable(song, context) })
            }
        }
    }

    /// Turns the page back to the record without changing the song, the way the page turned last.
    func flipToPlayer() {
        guard model.player.song != nil else { return }
        model.face = .player
    }

    /// Plays an album from its first song that can play, after a tap on its sleeve. An album that already plays only
    /// turns the page back, as the row of the song that plays does. An album whose songs all wait for a Mac that
    /// doesn't answer opens its songs under `row` instead, where each one says so on a tap.
    func playAlbum(_ album: Album, row: String? = nil) {
        if model.player.song.map(library.albumID(of:)) == album.id, model.player.activity?.failed != true {
            flipToPlayer()
            return
        }
        guard let first = album.songs.first(where: model.canPlay) else {
            if let row, expandedAlbumID != album.id { toggleAlbum(album.id, row: row) }
            return
        }
        play(first, .album(id: album.id))
    }

    /// Plays every album of an artist from the first song that can play.
    func playArtist(_ name: String) {
        let songs = library.songs(ofArtist: name)
        guard let first = songs.first(where: model.canPlay) ?? songs.first else { return }
        play(first, .artist(name: name))
    }

    /// Opens an album's songs under its row after a long press on its sleeve, or closes them. The list scrolls the
    /// row to the top once it opens, so the songs start on screen even when an album above it just closed. The sleeves
    /// of Smart and Random open the songs in a sheet instead, which needs no scroll.
    func toggleAlbum(_ id: String, row: String) {
        Haptics.tick()
        if expandedAlbumID == id {
            expandedAlbumID = nil
        } else {
            expandedAlbumID = id
            if row != SongsSleeveFlow.rowID { scrollTarget = SongsSleeveRowItems.scrollID(row) }
        }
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
        queueSelection = []
    }

    /// Select on the Queue's heading: a tap on a row of the Queue picks it instead of playing it.
    func toggleQueueSelecting() {
        Haptics.tick()
        queueSelecting.toggle()
        queueSelection = []
    }

    /// Picks or unpicks a row of the Queue by its place, since the same song can be queued twice.
    func toggleQueueSelection(_ index: Int) {
        Haptics.tick()
        if queueSelection.contains(index) { queueSelection.remove(index) } else { queueSelection.insert(index) }
    }

    func removeSelectedFromQueue() {
        let before = library.queueIDs
        let ids = library.queue.map(\.id)
        let kept = ids.indices.filter { !queueSelection.contains($0) }.map { ids[$0] }
        let removed = ids.count - kept.count
        guard removed > 0 else { return }
        Haptics.tap()
        library.queueIDs = kept
        queueSelection = []
        queueSelecting = false
        show(SongsToast(text: removed == 1 ? "1 song removed" : "\(spacedCount(removed)) songs removed", actionLabel: "Undo", action: { [weak self] in
            self?.library.queueIDs = before
            Haptics.tap()
        }))
    }

    func clearQueue() {
        let before = library.queueIDs
        guard !before.isEmpty else { return }
        Haptics.flip()
        library.queueIDs = []
        queueSelection = []
        queueSelecting = false
        show(SongsToast(text: "Queue cleared", actionLabel: "Undo", action: { [weak self] in
            self?.library.queueIDs = before
            Haptics.tap()
        }))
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
        rowFailures[song.id] = nil
        keeping.insert(song.id)
        Task {
            do {
                try await mac.keep(song)
            } catch {
                let pill = await rowPill(of: error, for: song)
                var retry: (@MainActor () -> Void)?
                if pill == .notReachable {
                    // The Mac is asked whether it answers again first, since a Mac that didn't answer isn't asked
                    // by the keep itself.
                    retry = { [weak self] in self?.keepAfterCheck(song) }
                } else if pill != .notOnMac, pill != .pairAgain {
                    retry = { [weak self] in self?.keep(song) }
                }
                rowFailures[song.id] = SongsRowFailure(pill: pill, retry: retry)
            }
            keeping.remove(song.id)
            version += 1
        }
    }

    private func keepAfterCheck(_ song: Song) {
        rowFailures[song.id] = nil
        keeping.insert(song.id)
        Task {
            if let mac = model.mac, let info = mac.mac(id: song.macID) { _ = await mac.check(info) }
            keeping.remove(song.id)
            keep(song)
        }
    }

    /// The pill for a failed keep or play of a song row. A play that failed has no error to read, so a song that the
    /// Mac no longer lists is found by asking for the Mac's songs again. The list keeps the row until its ✕, so the
    /// pill has somewhere to show.
    private func rowPill(of error: Error?, for song: Song) async -> SongsFailure? {
        if let error, let failure = SongsFailure.of(error) {
            if failure == .pairAgain { macFailure = .pairAgain }
            return failure
        }
        if !model.canPlay(song) { return .notReachable }
        guard case .mac = song.source, let mac = model.mac, let songs = try? await mac.songs() else { return nil }
        return songs.contains(where: { $0.id == song.id }) ? nil : .notOnMac
    }

    /// The ✕ of a failed row. A song that isn't on the Mac anymore leaves the list then.
    func dismissRowFailure(_ song: Song) {
        let gone = rowFailures[song.id]?.pill == .notOnMac
        rowFailures[song.id] = nil
        if gone { Task { await loadMacSongs() } }
    }

    // MARK: Hide

    /// Leaves a song, an album, an artist or a folder out of the songs face and CarPlay. Nothing is deleted and the
    /// sync goes on. The hidden songs leave the Queue, and Undo on the Hidden pill puts both back.
    func hide(_ item: HiddenItem) {
        Haptics.tap()
        let queueBefore = library.queueIDs
        model.hide(item)
        let queue = library.queueIDs.filter { id in !(library.song(id: id).map(library.hides) ?? false) }
        if queue != library.queueIDs { library.queueIDs = queue }
        closeWhatLeft()
        show(SongsToast(text: "Hidden", actionLabel: "Undo", action: { [weak self] in
            guard let self else { return }
            model.unhide(item)
            library.queueIDs = queueBefore
            Haptics.tap()
        }))
    }

    /// Show in Settings > Hidden.
    func unhide(_ item: HiddenItem) {
        Haptics.tap()
        model.unhide(item)
    }

    /// The open album, and the folders open on top of the face, close once nothing of them shows anymore.
    private func closeWhatLeft() {
        if let id = expandedAlbumID, library.album(id: id) == nil { expandedAlbumID = nil }
        let open = path.filter { !library.songs(in: $0).isEmpty || $0 == .iPhone && !library.hidesIPhone }
        if open != path { path = open }
    }

    // MARK: Delete

    /// The current Mac syncs its Synced folder with the iPhone's Muskey folder, so deleting an iPhone song moves the
    /// Mac's copy to the Mac's Trash too.
    private var syncsWithMac: Bool {
        model.settings.syncedFolder?.isEmpty == false && model.mac?.current != nil
    }

    private static func onMac(_ song: Song) -> Bool {
        if case .mac = song.source { return true }
        return false
    }

    /// The Mac whose files a Delete moves to its Trash, if any, and whether it deletes files on the iPhone.
    func places(of songs: [Song]) -> (iPhone: Bool, mac: String?) {
        let iPhone = songs.contains(where: \.isLocal)
        let mac = songs.contains(where: Self.onMac) || iPhone && syncsWithMac ? model.mac?.current?.name : nil
        return (iPhone, mac)
    }

    /// The words under the Delete dialog's title: how many songs, where they are, and where the Mac's files go.
    static func deleteMessage(count: Int, iPhone: Bool, mac: String?) -> String {
        let songs = count == 1 ? "1 song" : "\(spacedCount(count)) songs"
        guard let mac else { return "\(songs) on iPhone." }
        guard iPhone else { return "\(songs) on \(mac). \(mac) moves \(count == 1 ? "it" : "them") to the Trash." }
        return "\(songs) on iPhone and \(mac). \(mac) moves its copies to the Trash."
    }

    static func deleteButton(count: Int) -> String {
        count == 1 ? "Delete Song" : "Delete \(spacedCount(count)) Songs"
    }

    /// Delete on a row, a heading or a folder: the dialog asks first.
    func askDelete(_ songs: [Song], name: String, from control: SongsControl) {
        let songs = songs.filter { $0.isLocal || Self.onMac($0) }
        guard !songs.isEmpty else { return }
        Haptics.tick()
        pendingDelete = PendingDelete(name: name, songs: songs, control: control)
    }

    /// The Delete of the dialog. The Mac moves its files to its Trash first: its songs, and its copies of the iPhone
    /// songs in its Synced folder. Only once it did are the iPhone's files deleted, so a Mac that doesn't answer leaves
    /// everything as it was, with Not reachable and Retry on the control that was used.
    func delete(_ pending: PendingDelete) {
        if pendingDelete?.id == pending.id { pendingDelete = nil }
        let control = pending.control
        clearFailure(control)
        Haptics.tap()
        let songs = pending.songs
        let local = songs.filter(\.isLocal)
        let fromMac = songs.filter(Self.onMac)
        let syncs = syncsWithMac
        Task {
            var copies: [Song] = []
            if let mac = model.mac, !fromMac.isEmpty || syncs && !local.isEmpty {
                working.insert(control)
                if syncs, let macID = mac.current?.id, let root = model.syncedRoot(macID: macID) {
                    copies = library.syncedCopies(of: local, macID: macID, synced: root)
                }
                do {
                    _ = try await mac.trash(syncs ? songs : fromMac)
                } catch {
                    working.remove(control)
                    failed(control, error, fallback: .deleteFailed) { [weak self] in self?.delete(pending) }
                    return
                }
                working.remove(control)
            }
            let fm = FileManager.default
            for song in local {
                guard case let .local(path) = song.source else { continue }
                // To the Trash, as the sync removes files, since the removal syncs to the Mac too.
                let url = Library.folder.appendingPathComponent(path)
                if (try? LocalFolder.recycle(url)) == nil { try? fm.removeItem(at: url) }
            }
            let gone = Set(songs.map(\.id) + copies.map(\.id))
            if !local.isEmpty { library.localSongs.removeAll { gone.contains($0.id) } }
            if !fromMac.isEmpty || !copies.isEmpty { library.macSongs.removeAll { gone.contains($0.id) } }
            let queue = library.queueIDs.filter { !gone.contains($0) }
            if queue != library.queueIDs { library.queueIDs = queue }
            closeWhatLeft()
            show(SongsToast(text: songs.count == 1 ? "1 song deleted" : "\(spacedCount(songs.count)) songs deleted"))
            if !fromMac.isEmpty || syncs && !local.isEmpty { await loadMacSongs() }
        }
    }

    // MARK: Remove a Mac's folder

    func askUnshare(macID: String, root: String, count: Int) {
        Haptics.tick()
        pendingUnshare = PendingUnshare(macID: macID, root: root, count: count)
    }

    /// The Remove of the dialog: the Mac takes the folder out of its Settings > Remote, and its songs leave the iPhone's
    /// list. No file is deleted.
    func unshare(_ pending: PendingUnshare) {
        if pendingUnshare?.id == pending.id { pendingUnshare = nil }
        guard let mac = model.mac else { return }
        let folder = FolderRef.mac(macID: pending.macID, root: pending.root)
        let control = SongsControl.root(HiddenSet.place(of: folder))
        clearFailure(control)
        working.insert(control)
        Haptics.tap()
        Task {
            do {
                try await mac.unshare(root: pending.root)
            } catch {
                working.remove(control)
                failed(control, error, fallback: .removeFailed) { [weak self] in self?.unshare(pending) }
                return
            }
            working.remove(control)
            library.macSongs.removeAll { $0.macID == pending.macID && Library.macRoot(of: $0) == pending.root }
            closeWhatLeft()
            show(SongsToast(text: "Folder removed"))
            await loadMacSongs()
        }
    }

    /// The red pill on the control that a Delete or a Remove came from, with Retry, which does it again without asking.
    private func failed(_ control: SongsControl, _ error: Error, fallback: SongsFailure, retry: @escaping @MainActor () -> Void) {
        let pill = SongsFailure.of(error) ?? fallback
        if pill == .pairAgain { macFailure = .pairAgain }
        let failure = SongsRowFailure(pill: pill, retry: pill == .pairAgain ? nil : retry)
        if case let .song(id) = control { rowFailures[id] = failure } else { controlFailures[control] = failure }
    }

    func clearFailure(_ control: SongsControl) {
        if case let .song(id) = control { rowFailures[id] = nil } else { controlFailures[control] = nil }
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

    /// A link from Muskey in the Share sheet goes into the search bar as a paste would, and is read the same way. The
    /// sheets, a folder and Select of the Queue close, so the link shows at once.
    func takeShared(_ link: URL) {
        showSettings = false
        showPairing = false
        queueSelecting = false
        queueSelection = []
        path = []
        controlsOpen = false
        if showsCabinet { expandedAlbumID = nil }
        query = link.absoluteString
    }

    func swipesShown(_ key: String, _ shown: Bool) {
        if shown { openSwipes.insert(key) } else { openSwipes.remove(key) }
    }

    // MARK: Search

    /// Search in the glass controls: the search bar opens at the bottom, over the songs face's top level, where the
    /// results show.
    func openSearch() {
        controlsOpen = false
        path = []
        searching = true
        // An add that stopped shows again with its link, where Resume is.
        if query.isEmpty, let reminder = albumReminder { query = reminder.url.absoluteString }
    }

    /// The search bar's close button, or a tap on the sleeves while it is open and empty: the text goes and the keyboard
    /// with it.
    func closeSearch() {
        query = ""
        searching = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// A link in the search bar, also with words or spaces around it.
    var linkInQuery: URL? {
        if foundLink.query != query { foundLink = (query, LinkFinder.find(in: query)) }
        return foundLink.url
    }

    /// The link found in the search bar's text, which views read several times for each change of the text.
    @ObservationIgnored private var foundLink: (query: String, url: URL?) = ("", nil)

    /// What the Mac read from the link in the search bar, once it is the link that the search bar holds.
    var lookup: LinkLookup? {
        guard let linkRead, linkRead.url == linkInQuery else { return nil }
        return linkRead.state
    }

    /// Reads the link in the search bar on the Mac, or on the iPhone while no Mac answers, a moment after the text stops
    /// changing, since a link typed by hand would otherwise be read at every letter. A Spotify link is read through
    /// Noiseblend. A link that was read already is left as it is.
    func readLink(again: Bool = false) async {
        guard let url = linkInQuery else { return }
        let spotify = LinkFinder.isSpotify(url)
        guard spotify || model.mac?.current != nil || model.links != nil else { return }
        if !again, linkRead?.url == url { return }
        if !again {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, linkInQuery == url else { return }
        }
        linkRead = LinkRead(url: url, state: .reading)
        do {
            let details = try await spotify ? readSpotify(url) : readDetails(url)
            guard linkRead?.url == url else { return }
            linkRead?.state = .ready(details)
        } catch {
            // A read that stopped because the search bar changed, or because the songs face was left, leaves no
            // failure behind, and the link is read again when the face shows it again.
            if Task.isCancelled {
                if linkRead?.url == url, linkRead?.state == .reading { linkRead = nil }
                return
            }
            guard linkRead?.url == url else { return }
            let failure = SongsFailure.of(error) ?? .noSongs
            if failure == .pairAgain { macFailure = .pairAgain }
            linkRead?.state = .failed(failure)
        }
    }

    // MARK: The Mac or the iPhone

    /// The Mac that reads and downloads links: the current one while it answers. Without yt-dlp on the iPhone, the
    /// current Mac is asked whether it answers or not, and its failure shows.
    private var linkMac: MacService? {
        guard let mac = model.mac, let current = mac.current else { return nil }
        return model.macAnswers(current.id) || model.links == nil ? mac : nil
    }

    /// Who downloads a pasted link now, for the link row: the Mac's name, or iPhone while no Mac answers.
    var linkDownloader: String? {
        if let mac = linkMac, let current = mac.current { return current.name }
        return model.links != nil ? "iPhone" : nil
    }

    /// A failure of the Mac after which the iPhone does the work: the Mac went away, or it has no yt-dlp.
    static func macAway(_ error: Error) -> Bool {
        if let failure = error as? MacLink.Failure {
            switch failure {
            case .unreachable, .noMac, .needsDownloader: return true
            case .refused, .noSyncedFolder, .notAMacSong, .gone, .mac: return false
            }
        }
        return false
    }

    /// Reads a link on the Mac while it answers, and with the iPhone's yt-dlp otherwise or once the Mac fails.
    private func readDetails(_ url: URL) async throws -> MacWire.LinkDetails {
        if let mac = linkMac {
            do {
                return try await mac.linkDetails(url)
            } catch where model.links != nil && Self.macAway(error) && !Task.isCancelled {}
        }
        guard let links = model.links else { throw MacLink.Failure.noMac }
        return try await links.details(of: url)
    }

    /// Downloads a link's song on the Mac while it answers, and on the iPhone otherwise or once the Mac fails.
    private func fetch(_ url: URL, names: MacWire.LinkNames?, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        if let mac = linkMac {
            do {
                return try await mac.download(link: url, names: names, progress: progress)
            } catch where model.links != nil && Self.macAway(error) && !Task.isCancelled {
                progress(0)
            }
        }
        guard let links = model.links else { throw MacLink.Failure.noMac }
        return try await links.download(link: url, names: names, progress: progress)
    }

    /// Whether a link's song can be downloaded now, by a Mac or by the iPhone.
    private var canDownload: Bool { model.links != nil || model.mac?.current != nil }

    /// A Spotify link through Noiseblend, and through the Mac when Noiseblend can't be reached.
    private func readSpotify(_ url: URL) async throws -> MacWire.LinkDetails {
        do {
            return try await SpotifyReader.details(of: url)
        } catch SpotifyLinks.Failure.notFound {
            throw SpotifyLinks.Failure.notFound
        } catch {
            guard !Task.isCancelled, let mac = linkMac, mac.current != nil else { throw error }
            return try await mac.linkDetails(url)
        }
    }

    /// The matches of the last link that was read, with what they were found from.
    @ObservationIgnored private var matched: (url: URL, songs: Int, added: Int, matches: [String: Song])?

    /// Songs of the library that are the same songs as the read link's songs, by the link of each song. They are found
    /// again whenever the library's songs change, so the songs that an add of the list brought play from the library
    /// instead of downloading again.
    private var linkMatches: [String: Song] {
        guard let linkRead, case let .ready(details) = linkRead.state else { return [:] }
        let url = linkRead.url
        let songs = library.generation
        let adding = addingAlbum?.url == url ? addingAlbum : nil
        let added = adding?.status?.added ?? 0
        if let matched, matched.url == url, matched.songs == songs, matched.added == added { return matched.matches }
        let entries = details.song.map { [$0] } ?? details.entries ?? []
        var matches = library.matches(of: entries)
        // The songs that an add of this list wrote, by their files, which also finds a song whose link names no artist.
        if let adding {
            for (index, entry) in entries.enumerated() where matches[entry.link] == nil {
                if let file = adding.track(for: entry, at: index)?.file, let song = song(atAlbumFile: file) { matches[entry.link] = song }
            }
        }
        matched = (url, songs, added, matches)
        return matches
    }

    /// The song of a file that an add wrote, by its path in the album's folder: the iPhone's copy, which the folder sync
    /// brought, or the current Mac's.
    private func song(atAlbumFile file: String) -> Song? {
        if let local = library.song(id: "local:" + file) { return local }
        let macID = model.mac?.current?.id
        return library.macSongs.first { song in
            guard song.macID == macID, let path = song.source.path else { return false }
            return path == file || path.hasSuffix("/" + file)
        }
    }

    /// The song of the library that a link's song plays as, instead of a download. A song of a Mac's folders counts
    /// while that Mac is the one in use.
    func librarySong(for entry: MacWire.LinkDetails.Entry) -> Song? {
        guard let song = linkMatches[entry.link] else { return nil }
        if case let .mac(macID, _) = song.source { return model.mac?.current?.id == macID ? song : nil }
        return song
    }

    /// A link's song that is in the library plays from there.
    func playFromLibrary(_ song: Song) {
        Haptics.tap()
        query = ""
        play(song, .single)
    }

    /// Whether a link's song can play: from the library, or downloaded by a Mac or by the iPhone.
    func canPlay(_ entry: MacWire.LinkDetails.Entry) -> Bool {
        librarySong(for: entry) != nil || canDownload
    }

    /// Retry beside a link that couldn't be read.
    func retryLink() {
        Haptics.tap()
        Task { await readLink(again: true) }
    }

    /// The ✕ beside a link that couldn't be read: the row downloads the link as it is.
    func dismissLinkFailure() {
        guard let url = linkInQuery else { return }
        linkRead = LinkRead(url: url, state: .plain)
    }

    /// Downloads a link's song on the Mac, or on the iPhone while no Mac answers, then plays it. A Spotify song comes
    /// with the names that Spotify gives it, which its file is tagged with.
    func download(_ url: URL, names: MacWire.LinkNames? = nil) {
        guard canDownload else { return }
        Haptics.tap()
        link = LinkJob(url: url, progress: 0)
        Task {
            do {
                let file = try await fetch(url, names: names) { progress in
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
                if SongsFailure.of(error) == .pairAgain { macFailure = .pairAgain }
                link = LinkJob(url: url, progress: nil, failed: true)
            }
        }
    }

    /// Play all of a pasted playlist or album: its first song downloads and plays, as soon as it arrives, and the songs
    /// after it fill the Queue. The Queue starts again with the list, as it does for an album of the library.
    func playAll(_ details: MacWire.LinkDetails, from list: URL) {
        let entries = (details.entries ?? []).filter(canPlay)
        guard let first = entries.first else { return }
        if let song = librarySong(for: first) {
            Haptics.tap()
            listTask?.cancel()
            query = ""
            library.queueIDs = []
            play(song, .single)
            let rest = Array(entries.dropFirst())
            guard !rest.isEmpty else { return }
            listTask = Task { await queueList(rest, of: details, after: song) }
            return
        }
        guard canDownload, let url = URL(string: first.link) else { return }
        Haptics.tap()
        listTask?.cancel()
        playingAll = LinkJob(url: list, progress: 0)
        Task {
            do {
                let file = try await fetch(url, names: .of(first, in: details)) { progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.playingAll?.url == list, self.playingAll?.failed == false else { return }
                        self.playingAll?.progress = progress
                    }
                }
                let song = await importFile(file)
                playingAll = nil
                query = ""
                library.queueIDs = []
                play(song, .single)
                let rest = Array(entries.dropFirst())
                guard !rest.isEmpty else { return }
                listTask = Task { await queueList(rest, of: details, after: song) }
            } catch {
                if SongsFailure.of(error) == .pairAgain { macFailure = .pairAgain }
                playingAll = LinkJob(url: list, progress: nil, failed: true)
            }
        }
    }

    /// Add Album shows for a link to an album or a playlist of YouTube, YouTube Music or Spotify, while a Mac answers
    /// or the iPhone has yt-dlp. The iPhone adds the album to its Muskey folder, which the folder sync carries to the
    /// Mac.
    func canAddAlbum(_ url: URL) -> Bool {
        guard AlbumNames.kind(of: url.absoluteString) != nil else { return false }
        let macAnswers = model.mac?.current.map { model.macAnswers($0.id) } ?? false
        return macAnswers || model.links != nil
    }

    /// Add Album: the Mac downloads every song of the list into its synced folder, and the folder sync brings them
    /// over. Without a Mac that answers, the iPhone downloads them into its Muskey folder. Retry adds the songs that
    /// are still missing, and Resume goes on from where an add that stopped got to.
    /// `onIPhone` adds it on the iPhone also while a Mac answers, as Full Album does, since the Mac can't skip the
    /// songs that only the iPhone has.
    func addAlbum(_ details: MacWire.LinkDetails, from url: URL, onIPhone: Bool = false) {
        guard canAddAlbum(url), addingAlbum?.url != url || addingAlbum?.failed == true else { return }
        Haptics.tap()
        let previous = addingAlbum?.url == url ? addingAlbum : nil
        albumTasks[url]?.cancel()
        albumTasks[url] = Task { await runAlbum(details, from: url, previous: previous, onIPhone: onIPhone) }
    }

    /// The ✕ beside a failed or stopped add: it is forgotten, with the parts of songs that it kept.
    func dismissAlbum() {
        if let adding = addingAlbum, adding.place.onIPhone { try? FileManager.default.removeItem(at: PhoneLinks.albumWork(for: adding.url)) }
        addingAlbum = nil
    }

    /// The status of the add of `url`, while it is the one that runs.
    private func albumProgress(_ status: AlbumStatus, url: URL) {
        guard addingAlbum?.url == url, addingAlbum?.running == true else { return }
        addingAlbum?.status = status
        albumBackgrounds[url]?.update(status)
    }

    private func runAlbum(_ details: MacWire.LinkDetails, from url: URL, previous: AlbumAdding?, onIPhone: Bool) async {
        let progress: @Sendable (AlbumStatus) -> Void = { status in
            Task { @MainActor [weak self] in self?.albumProgress(status, url: url) }
        }
        // The songs that an earlier add got to show at once, until the new add reports. Its id is left empty, which
        // tells it apart from a status that the Mac sent.
        var shown = previous?.status
        shown?.id = ""
        shown?.done = false
        shown?.stopped = nil
        shown?.error = nil
        var status: AlbumStatus?
        // An album that the iPhone started adding goes on on the iPhone, where its songs and their parts are.
        if !onIPhone, let mac = linkMac, previous?.place.onIPhone != true {
            addingAlbum = AlbumAdding(url: url, status: shown, mac: mac.current?.name, details: details, place: .mac)
            do {
                status = try await mac.addAlbum(link: url, progress: progress)
            } catch {
                // The iPhone adds the album when the Mac went away before it took it. Once the Mac took it, the Mac
                // goes on adding it, and Resume asks the Mac again.
                let taken = addingAlbum?.url == url && addingAlbum?.status?.id.isEmpty == false
                if taken || Task.isCancelled || model.links == nil || !Self.macAway(error) { return endAlbum(url, failure: error) }
            }
        }
        if status == nil {
            guard let links = model.links else { return endAlbum(url, failure: MacLink.Failure.noMac) }
            let background = AlbumBackground.start(album: AlbumNames.albumTitle(details.title)) { [weak self] in self?.albumTasks[url]?.cancel() }
            albumBackgrounds[url] = background
            let resumes = previous?.place.onIPhone == true
            addingAlbum = AlbumAdding(url: url, status: resumes ? shown : nil, details: details, place: background == nil ? .iPhoneOpen : .iPhoneBackground)
            let known = library.allSongs.map { (title: $0.title, artist: Optional($0.artist)) }
            do {
                status = try await links.addAlbum(details, link: url, known: known, previous: resumes ? previous?.status : nil, progress: progress)
            } catch {
                background?.end(success: false)
                albumBackgrounds[url] = nil
                return endAlbum(url, failure: error)
            }
            background?.end(success: status?.error == nil)
            albumBackgrounds[url] = nil
            // The folder sync carries the album to the Mac.
            if (status?.added ?? 0) > 0, model.mac?.current != nil { try? await model.mac?.sync() }
        }
        guard let status else { return }
        endAlbum(url, status: status)
    }

    /// The add couldn't go on. One that had started stops where it got to, with Resume; one that hadn't fails, with
    /// Retry.
    private func endAlbum(_ url: URL, failure error: Error) {
        if SongsFailure.of(error) == .pairAgain { macFailure = .pairAgain }
        guard addingAlbum?.url == url else { return }
        if addingAlbum?.status?.total ?? 0 > 0 {
            addingAlbum?.status?.stop()
            addingAlbum?.status?.error = "Stopped"
        }
        addingAlbum?.failed = true
    }

    private func endAlbum(_ url: URL, status: AlbumStatus) {
        guard addingAlbum?.url == url else { return }
        addingAlbum?.status = status
        addingAlbum?.failed = status.error != nil
        guard status.error == nil, status.synced else { return }
        Task { await showAdded(url, status: status) }
    }

    /// Turns to the albums once the added album is in the library, with it in front. Its songs come with the folder
    /// sync or with the Mac's list of songs, a moment after the add ends. A person who went on to something else
    /// meanwhile is left there.
    private func showAdded(_ url: URL, status: AlbumStatus) async {
        if addingAlbum?.place == .mac { await loadMacSongs() }
        var album: Album?
        for _ in 0 ..< 40 {
            album = addedAlbum(status)
            guard album == nil, !Task.isCancelled else { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard let album, linkInQuery == url || query.isEmpty, path.isEmpty, !showSettings, !showPairing, !showSetup else { return }
        reveal(album)
    }

    /// The album of the library that holds most of the added songs: by the files that the add wrote, by its folder,
    /// or by the songs of the list, when the library had every one of them.
    private func addedAlbum(_ status: AlbumStatus) -> Album? {
        var counts: [String: Int] = [:]
        for file in (status.tracks ?? []).compactMap(\.file) {
            if let song = song(atAlbumFile: file) { counts[library.albumID(of: song), default: 0] += 1 }
        }
        if counts.isEmpty, let folder = status.folder {
            for song in library.allSongs where song.source.path.map({ $0.hasPrefix(folder + "/") || $0.contains("/" + folder + "/") }) == true {
                counts[library.albumID(of: song), default: 0] += 1
            }
        }
        if counts.isEmpty, let entries = addingAlbum?.details?.entries {
            for song in library.matches(of: entries).values { counts[library.albumID(of: song), default: 0] += 1 }
        }
        guard let id = counts.max(by: { $0.value < $1.value })?.key else { return nil }
        return library.album(id: id)
    }

    /// Brings an album into view on the songs face, as the Album view setting shows the albums: first in a Smart or
    /// Random order, in front of the vinyl cabinet, and open under its row in the grid, which scrolls to it.
    func reveal(_ album: Album) {
        query = ""
        searching = false
        path = []
        controlsOpen = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if model.settings.songsAlbums != .alphabetical {
            // The draw is made first when none was, so the album goes in front of the albums of that draw.
            _ = orderedAlbums()
            drawnAlbums.removeAll { $0 == album.id }
            drawnAlbums.insert(album.id, at: 0)
            draws += 1
        }
        if !showsCabinet { expandedAlbumID = album.id }
        revealAlbumID = album.id
    }

    /// After a launch: an add that the Mac still runs is followed again, and one that the iPhone ran stopped when
    /// Muskey quit, so Resume goes on from where it got to.
    func restoreAlbum() {
        guard addingAlbum == nil, var kept = AlbumAddStore.load() else { return }
        guard kept.running else {
            addingAlbum = kept
            return
        }
        if kept.place == .mac, let mac = model.mac, mac.current?.name == kept.mac, let started = kept.status, !started.id.isEmpty {
            addingAlbum = kept
            let url = kept.url
            albumTasks[url] = Task {
                let progress: @Sendable (AlbumStatus) -> Void = { status in
                    Task { @MainActor [weak self] in self?.albumProgress(status, url: url) }
                }
                do {
                    endAlbum(url, status: try await mac.watchAlbum(started, progress: progress))
                } catch {
                    endAlbum(url, failure: error)
                }
            }
            return
        }
        if kept.status?.total ?? 0 > 0 {
            kept.status?.stop()
            kept.status?.error = "Stopped"
        }
        kept.failed = true
        addingAlbum = kept
    }

    /// Writes the add into its file: at once when a song's state changes, and every few seconds for its percent. An
    /// add that was added is forgotten.
    private func keepAlbum(_ old: AlbumAdding?) {
        guard let adding = addingAlbum, !adding.added else {
            albumKept = .distantPast
            return AlbumAddStore.save(nil)
        }
        let states = { (adding: AlbumAdding?) in adding?.status?.tracks?.map(\.state) }
        let changed = old?.url != adding.url || old?.failed != adding.failed || states(old) != states(adding) || old?.status?.id != adding.status?.id
        guard changed || Date().timeIntervalSince(albumKept) > 3 else { return }
        albumKept = Date()
        AlbumAddStore.save(adding)
    }

    /// A failed or stopped add whose link isn't in the search bar, which the glass button and Search mark with a red
    /// dot. Search brings its link back, with the add's control.
    var albumReminder: AlbumAdding? {
        guard let adding = addingAlbum, adding.failed, linkInQuery != adding.url else { return nil }
        return adding
    }

    /// Songs that are downloaded ahead of the one that plays. Each one takes seconds to a minute, and a whole playlist
    /// downloaded at once would fill the iPhone with songs that may never be played.
    static let listAhead = 2

    /// Downloads the songs of a list one by one, while fewer than `listAhead` of them wait in the Queue, and adds each
    /// one to the end of the Queue. It stops once the list is left: another song plays and the Queue holds none of the
    /// list's songs, as after Clear or a tap on an album. A song that can't be downloaded is skipped, and three in a
    /// row stop it, since the Mac or the network is then likely gone. A song that is in the library joins the Queue
    /// from there.
    private func queueList(_ entries: [MacWire.LinkDetails.Entry], of details: MacWire.LinkDetails, after first: Song) async {
        var ids: Set<String> = [first.id]
        var pending = entries[...]
        var failures = 0
        // The first song starts playing a moment after the tap.
        for _ in 0 ..< 50 where model.player.song?.id != first.id {
            try? await Task.sleep(for: .milliseconds(200))
        }
        while let entry = pending.first, !Task.isCancelled, failures < 3 {
            let playing = model.player.song?.id
            let waiting = library.queueIDs.filter { ids.contains($0) && $0 != playing }.count
            guard ids.contains(playing ?? "") || waiting > 0 else { break }
            if let song = librarySong(for: entry) {
                pending = pending.dropFirst()
                ids.insert(song.id)
                library.enqueue([song])
                continue
            }
            if waiting >= Self.listAhead {
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            pending = pending.dropFirst()
            guard canDownload, let url = URL(string: entry.link) else { continue }
            do {
                let file = try await fetch(url, names: .of(entry, in: details)) { _ in }
                guard !Task.isCancelled else { return }
                let song = await importFile(file)
                ids.insert(song.id)
                library.enqueue([song])
                failures = 0
            } catch {
                failures += 1
            }
        }
    }

    /// Puts a file into the Muskey folder (if it isn't there already) and into the list of iPhone songs.
    func importFile(_ file: URL) async -> Song {
        await library.importFile(file)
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
        macFailure = nil
        model.mac?.current = mac
        // The songs of the Mac that was picked replace the other's, or none while it doesn't answer.
        library.macSongs = []
        nowPlaying = nil
        version += 1
    }

    /// Reads the current Mac's songs, after launch and whenever another Mac is picked.
    func loadMacSongs() async {
        guard let mac = model.mac, let current = mac.current else { return }
        do {
            library.macSongs = try await mac.songs()
            // The songs of the last answer come back while the Mac doesn't answer, so only a Mac that answered
            // clears Pair again.
            if mac.status(of: current) == .connected { macFailure = nil }
        } catch {
            if SongsFailure.of(error) == .pairAgain { macFailure = .pairAgain }
        }
        version += 1
    }

    /// The reminder behind the gear's red dot: Pair again after a refused key, or Not reachable while the Mac doesn't answer.
    var macReminder: SongsFailure? {
        _ = version
        guard let mac = model.mac, let current = mac.current else { return nil }
        if let macFailure { return macFailure }
        guard dismissedUnreachable != current.id else { return nil }
        switch mac.status(of: current) {
        case .unreachable: return .notReachable
        case .refused: return .pairAgain
        case .connected, .connecting: return nil
        }
    }

    /// Retry beside Not reachable: asks the Mac whether it answers now, then for its songs.
    func retryMac() {
        Haptics.tap()
        dismissedUnreachable = nil
        Task {
            if let mac = model.mac, let current = mac.current { _ = await mac.check(current) }
            await loadMacSongs()
        }
    }

    func dismissMacFailure() {
        if macFailure != nil {
            macFailure = nil
        } else {
            dismissedUnreachable = model.mac?.current?.id
        }
    }

    /// Asks the Mac what it plays from another app, every few seconds while the songs face is up. Nothing is asked while
    /// the app is in the background, where a song can keep it running for hours.
    func watchNowPlaying() async {
        guard let mac = model.mac else { return }
        while !Task.isCancelled, model.face == .songs {
            if UIApplication.shared.applicationState != .background {
                nowPlaying = mac.current == nil ? nil : await mac.nowPlaying()
            }
            try? await Task.sleep(for: .seconds(5), tolerance: .seconds(1))
        }
    }
}
