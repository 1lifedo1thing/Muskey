@testable import Muskey
import XCTest

/// Hide, the Synced folder's single row in Folders, and the words of the Delete and Remove dialogs.
@MainActor
final class HiddenTests: XCTestCase {
    private func song(_ path: String, artist: String = "Ada Vale", album: String = "Low Tide", mac: String? = nil, size: Int64 = 1000,
                      hash: String? = nil) -> Song {
        let title = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let source: SongSource = mac.map { .mac(macID: $0, songID: path) } ?? .local(path: path)
        let id = mac.map { "mac:\($0):\(path)" } ?? "local:\(path)"
        return Song(id: id, source: source, title: title, artist: artist, album: album, trackNumber: 0, discNumber: 1, duration: 200,
                    size: size, contentHash: hash)
    }

    // MARK: What hides what

    func testSongHidesItsCopyByHash() {
        let local = song("Low Tide/Paper Lanterns.m4a", hash: "aa")
        let copy = song("Music/Low Tide/Paper Lanterns.m4a", mac: "m", hash: "aa")
        let other = song("Low Tide/Northbound.m4a", hash: "bb")
        let hidden = HiddenSet([.song(local)])
        XCTAssertTrue(hidden.hides(local))
        XCTAssertTrue(hidden.hides(copy))
        XCTAssertFalse(hidden.hides(other))
    }

    func testAlbumAndArtistIgnoreCase() {
        let a = song("x/1.m4a", artist: "Ada Vale", album: "Low Tide")
        let b = song("x/2.m4a", artist: "ada vale", album: "Other")
        let c = song("x/3.m4a", artist: "Mira Os", album: "Low Tide")
        let album = Album(id: a.albumID, title: "Low Tide", artist: "Ada Vale", songs: [a])
        XCTAssertTrue(HiddenSet([.album(album)]).hides(a))
        XCTAssertFalse(HiddenSet([.album(album)]).hides(c), "another artist's album of the same name")
        let artist = HiddenSet([.artist("Ada Vale")])
        XCTAssertTrue(artist.hides(a))
        XCTAssertTrue(artist.hides(b))
        XCTAssertFalse(artist.hides(c))
    }

    func testFoldersHideEverythingInside() {
        let root = song("Song.m4a")
        let inside = song("Ada Vale/Low Tide/1.m4a")
        let deeper = song("Ada Vale/Low Tide/Bonus/2.m4a")
        let neighbour = song("Ada Vale/Low Tides/3.m4a")
        let onMac = song("Music/Ada Vale/Low Tide/1.m4a", mac: "m")
        let lowTide = HiddenSet([.folder("local:Ada Vale/Low Tide/", name: "Ada Vale › Low Tide", mac: "iPhone")])
        XCTAssertTrue(lowTide.hides(inside))
        XCTAssertTrue(lowTide.hides(deeper))
        XCTAssertFalse(lowTide.hides(neighbour), "a folder whose name starts the same")
        XCTAssertFalse(lowTide.hides(root))
        XCTAssertFalse(lowTide.hides(onMac))
        let iPhone = HiddenSet([.folder(HiddenSet.place(of: .iPhone), name: "iPhone", mac: nil)])
        XCTAssertTrue(iPhone.hides(root))
        XCTAssertTrue(iPhone.hides(deeper))
        XCTAssertFalse(iPhone.hides(onMac))
        XCTAssertTrue(iPhone.hides(folder: .iPhone))
        let music = HiddenSet([.folder(HiddenSet.place(of: .mac(macID: "m", root: "Music")), name: "Music", mac: "Studio Mac")])
        XCTAssertTrue(music.hides(onMac))
        XCTAssertFalse(music.hides(song("Music 2/Ada Vale/1.m4a", mac: "m")), "Music 2 isn't inside Music")
        XCTAssertFalse(music.hides(inside))
    }

    // MARK: The library

    func testLibraryLeavesHiddenSongsOut() {
        let library = Library()
        let kept = song("Ada Vale/Low Tide/1.m4a")
        let gone = song("Mira Os/Quiet Engines/1.m4a", artist: "Mira Os", album: "Quiet Engines")
        let macSong = song("Music/The Wending/Field Notes/1 Copper Sky.m4a", artist: "The Wending", album: "Field Notes", mac: "m")
        library.localSongs = [kept, gone]
        library.macSongs = [macSong]
        library.recentIDs = [gone.id, kept.id]
        library.queueIDs = [gone.id]
        library.hidden = HiddenSet([.artist("Mira Os"), .folder("mac:m:Music/", name: "Music", mac: "Studio Mac")])
        XCTAssertEqual(library.artists.map(\.name), ["Ada Vale"])
        XCTAssertEqual(library.recents.map(\.id), [kept.id])
        XCTAssertEqual(library.visibleLocalSongs.map(\.id), [kept.id])
        XCTAssertEqual(library.search("quiet").count, 0)
        XCTAssertEqual(library.songs(in: .iPhone).map(\.id), [kept.id])
        XCTAssertTrue(library.macFolders(macID: "m").isEmpty, "a folder whose songs are all hidden has no row")
        XCTAssertEqual(library.queue.map(\.id), [gone.id], "the Queue still finds a hidden song by its id")
        library.hidden = HiddenSet()
        XCTAssertEqual(library.artists.count, 3)
        XCTAssertEqual(library.recents.count, 2)
    }

    /// Hiding the iPhone's copy of a synced song hides the Mac's copy too, since the albums show only one of them.
    func testHidingTheIPhoneCopyHidesTheMacCopy() {
        let library = Library()
        let local = song("Ada Vale/Low Tide/1 Paper Lanterns.m4a", size: 6400)
        let copy = song("Music 2/Ada Vale/Low Tide/1 Paper Lanterns.m4a", mac: "m", size: 6400)
        library.localSongs = [local]
        library.macSongs = [copy]
        XCTAssertEqual(library.artists.flatMap { $0.albums.flatMap(\.songs) }.map(\.id), [local.id])
        library.hidden = HiddenSet([.song(local)])
        XCTAssertTrue(library.artists.isEmpty)
    }

    func testSyncedFolderHasNoRow() {
        let library = Library()
        library.macSongs = [song("Music/a.m4a", mac: "m"), song("Music 2/b.m4a", mac: "m"), song("Music 2/c.m4a", mac: "m")]
        XCTAssertEqual(library.macFolders(macID: "m").map(\.root), ["Music", "Music 2"])
        XCTAssertEqual(library.macFolders(macID: "m", synced: "Music 2").map(\.root), ["Music"])
    }

    /// A Mac too old to name its Synced folder: of Music and Music 2, the one whose songs have copies on the iPhone.
    func testSyncedFolderOfAnOlderMac() {
        let locals = (1 ... 5).map { song("Ada Vale/\($0).m4a", size: Int64(1000 + $0)) }
        let copies = locals.map { song("Music 2/\($0.source.path!)", mac: "m", size: $0.size) }
        let others = (1 ... 3).map { song("Music/Other/\($0).m4a", mac: "m", size: Int64(5000 + $0)) }
        XCTAssertEqual(Library.syncedRoot(named: "Music", macSongs: others + copies, localSongs: locals), "Music 2")
        XCTAssertNil(Library.syncedRoot(named: "Music", macSongs: others, localSongs: locals), "no folder has the copies")
        XCTAssertNil(Library.syncedRoot(named: "Songs", macSongs: others + copies, localSongs: locals), "no folder has that name")
    }

    func testSyncedCopiesArePathsInTheSyncedFolder() {
        let library = Library()
        let local = song("Ada Vale/1.m4a")
        let copy = song("Music 2/Ada Vale/1.m4a", mac: "m")
        let sameName = song("Music/Ada Vale/1.m4a", mac: "m")
        library.macSongs = [copy, sameName]
        XCTAssertEqual(library.syncedCopies(of: [local], macID: "m", synced: "Music 2").map(\.id), [copy.id])
    }

    func testMacNamesItsSyncedFolder() {
        let model = MockServices.model(scenario: "idle")
        let mac = model.mac as! MockMac
        XCTAssertNil(model.syncedRoot(macID: "mock"), "the Mac said it has none")
        mac.synced = "Music 2"
        XCTAssertEqual(model.syncedRoot(macID: "mock"), "Music 2")
    }

    func testListingOfAnOlderMacDecodes() throws {
        let old = #"{"mac":"Studio","id":"x","folders":["Music"],"songs":[],"pending":0,"full":false}"#
        XCTAssertNil(try JSONDecoder().decode(MacWire.Library.self, from: Data(old.utf8)).synced)
        let new = #"{"mac":"Studio","id":"x","folders":["Music","Music 2"],"songs":[],"pending":0,"full":false,"synced":"Music 2"}"#
        XCTAssertEqual(try JSONDecoder().decode(MacWire.Library.self, from: Data(new.utf8)).synced, "Music 2")
    }

    // MARK: Settings

    func testHiddenItemsAreKeptInSettings() {
        let defaults = UserDefaults(suiteName: "hidden-tests")!
        defaults.removePersistentDomain(forName: "hidden-tests")
        let settings = AppSettings(defaults: defaults)
        settings.hidden = [.artist("Mira Os"), .folder("mac:m:Music/", name: "Music", mac: "Studio Mac")]
        XCTAssertEqual(AppSettings(defaults: defaults).hidden, settings.hidden)
    }

    func testHideAndUnhide() {
        let model = MockServices.model(scenario: "idle")
        let album = model.library.album(id: MockServices.songs[7].albumID)!
        model.hide(.album(album))
        model.hide(.album(album))
        XCTAssertEqual(model.settings.hidden.count, 1, "hiding twice keeps one item")
        XCTAssertNil(model.library.album(id: album.id))
        model.unhide(.album(album))
        XCTAssertNotNil(model.library.album(id: album.id))
        XCTAssertTrue(model.settings.hidden.isEmpty)
    }

    // MARK: Dialogs

    func testDeleteDialogWords() {
        XCTAssertEqual(SongsState.deleteButton(count: 1), "Delete Song")
        XCTAssertEqual(SongsState.deleteButton(count: 12), "Delete 12 Songs")
        XCTAssertEqual(SongsState.deleteButton(count: 12000), "Delete 12\u{202F}000 Songs")
        XCTAssertEqual(SongsState.deleteMessage(count: 4, iPhone: true, mac: nil), "4 songs on iPhone.")
        XCTAssertEqual(SongsState.deleteMessage(count: 1, iPhone: false, mac: "Studio Mac"), "1 song on Studio Mac. Studio Mac moves it to the Trash.")
        XCTAssertEqual(SongsState.deleteMessage(count: 12, iPhone: true, mac: "Studio Mac"),
                       "12 songs on iPhone and Studio Mac. Studio Mac moves its copies to the Trash.")
        XCTAssertEqual(SongsState.unshareMessage(count: 19, mac: "Studio Mac"), "Studio Mac stops sharing this folder. Its 19 songs stay on Studio Mac.")
        XCTAssertEqual(SongsState.unshareMessage(count: 1, mac: "Studio Mac"), "Studio Mac stops sharing this folder. Its 1 song stays on Studio Mac.")
    }

    /// iPhone songs go through the Mac only while it syncs its Synced folder with the iPhone.
    func testDeletePlaces() {
        let model = MockServices.model(scenario: "idle")
        let state = SongsState(model: model)
        let local = MockServices.songs[0], onMac = MockServices.songs[4]
        model.settings.syncedFolder = nil
        XCTAssertTrue(state.places(of: [local]).iPhone)
        XCTAssertNil(state.places(of: [local]).mac)
        XCTAssertFalse(state.places(of: [onMac]).iPhone)
        XCTAssertEqual(state.places(of: [onMac]).mac, "Studio Mac")
        model.settings.syncedFolder = "Music"
        XCTAssertEqual(state.places(of: [local]).mac, "Studio Mac")
    }
}
