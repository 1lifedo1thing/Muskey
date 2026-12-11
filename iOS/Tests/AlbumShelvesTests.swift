@testable import Muskey
import XCTest

/// Singles and Live, which collect an artist's songs that were downloaded one at a time, and Full Album, which finds
/// the whole album of an album made of such songs.
@MainActor
final class AlbumShelvesTests: XCTestCase {
    private func song(_ path: String, title: String? = nil, artist: String = "Ada Vale", album: String = "Low Tide", track: Int = 0,
                      disc: Int = 1, mac: String? = nil, albumFromFolder: Bool? = false, untagged: Bool? = false) -> Song {
        let name = title ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let source: SongSource = mac.map { .mac(macID: $0, songID: path) } ?? .local(path: path)
        let id = mac.map { "mac:\($0):\(path)" } ?? "local:\(path)"
        return Song(id: id, source: source, title: name, artist: artist, album: album, trackNumber: track, discNumber: disc, duration: 200,
                    size: 1000, untagged: untagged, albumFromFolder: albumFromFolder)
    }

    // MARK: Live

    func testLiveTitles() {
        for title in ["Aproape (Live, la TEDx Bucharest)", "Soarele Tau [Live X Tour- Official]", "Beverly (Unplugged At CBC)",
                      "Papercut (Live at BBC1)", "Yellow - Live at Glastonbury", "Yellow - Live", "Yellow - Live 2003",
                      "Live at the Roundhouse, London", "Dor de Mare [Live @ Club]", "Tiny Desk Concert",
                      "Coyotes (live)", "Full Concert", "Song - Live Version"] {
            XCTAssertTrue(AlbumShelves.isLive(title), title)
        }
        for title in ["Live Forever", "Oasis - Live Forever", "Live and Let Die", "Live in the Moment", "Alive", "Deliver",
                      "Live Your Life", "Olivia", "Lively (feat. X)", "Song - Liverpool Mix"] {
            XCTAssertFalse(AlbumShelves.isLive(title), title)
        }
    }

    func testLiveAlbumNames() {
        XCTAssertTrue(AlbumShelves.isLive("Live"))
        XCTAssertTrue(AlbumShelves.isLive("Live at Leeds"))
        XCTAssertTrue(AlbumShelves.isLive("MTV Unplugged in New York"))
        XCTAssertFalse(AlbumShelves.isLive("Live Through This"))
    }

    // MARK: Which songs go on a shelf

    func testLooseSongsOfSmallAlbumsGoInSingles() {
        let songs = [
            song("a.m4a", album: "One"),
            song("b.m4a", album: "Two"), song("c.m4a", album: "Two"), song("d.m4a", album: "Two"),
            song("e.m4a", title: "Paper Lanterns (Live)", album: "Three"),
        ]
        let shelves = AlbumShelves.shelves(of: songs)
        XCTAssertEqual(shelves["local:a.m4a"], .singles)
        XCTAssertEqual(shelves["local:d.m4a"], .singles, "three songs of an album are still singles")
        XCTAssertEqual(shelves["local:e.m4a"], .live)
    }

    func testFourSongsOfAnAlbumShowAsTheAlbum() {
        let songs = (1 ... 4).map { song("\($0).m4a", album: "Four") }
        XCTAssertTrue(AlbumShelves.shelves(of: songs).isEmpty)
    }

    func testSongsWithTrackNumbersKeepTheirAlbum() {
        // A two-song EP from a whole download, and a single that came with its number.
        let songs = [song("ep/1.m4a", album: "EP", track: 1), song("ep/2.m4a", album: "EP", track: 2),
                     song("s/1.m4a", title: "Song (Live)", album: "Single", track: 1)]
        XCTAssertTrue(AlbumShelves.shelves(of: songs).isEmpty)
    }

    func testFoldersWithoutTagsStayFolders() {
        let songs = [song("2024-05-01/a.m4a", artist: "2024-05-01", album: "2024-05-01", untagged: true)]
        XCTAssertTrue(AlbumShelves.shelves(of: songs).isEmpty)
    }

    func testSongsWithoutAnAlbumAlwaysGoOnAShelf() {
        // Five loose songs at the top of the Muskey folder would otherwise make an album named iPhone.
        let songs = (1 ... 5).map { song("Ada Vale - \($0).m4a", album: "iPhone", albumFromFolder: true) }
        let shelves = AlbumShelves.shelves(of: songs)
        XCTAssertEqual(shelves.count, 5)
        XCTAssertTrue(shelves.values.allSatisfy { $0 == .singles })
    }

    func testOlderIndexSongsAtTheTopCountAsWithoutAnAlbum() {
        let old = song("Ada Vale - Song.m4a", album: "iPhone", albumFromFolder: nil)
        XCTAssertTrue(old.albumless)
        XCTAssertFalse(song("Ada Vale/iPhone/Song.m4a", album: "iPhone", albumFromFolder: nil).albumless)
        XCTAssertNotEqual(old.coverID, song("Ada Vale - Other.m4a", album: "iPhone", albumFromFolder: nil).coverID,
                          "songs without an album keep their own covers")
    }

    func testAnAlbumNamedLiveGoesInLive() {
        let songs = [song("a.m4a", title: "Intro", album: "Live at Leeds")]
        XCTAssertEqual(AlbumShelves.shelves(of: songs)["local:a.m4a"], .live)
    }

    // MARK: The library

    func testShelvesComeAfterTheAlbumsOfTheArtist() {
        let songs = (1 ... 4).map { song("full/\($0).m4a", album: "Zebra") } + [song("x.m4a", album: "One"),
                                                                             song("y.m4a", title: "Y (Live)", album: "Two")]
        let shelves = AlbumShelves.shelves(of: songs)
        let artists = Library.artists(of: songs, shelves: shelves)
        XCTAssertEqual(artists.count, 1)
        XCTAssertEqual(artists[0].albums.map(\.title), ["Zebra", "Singles", "Live"])
        XCTAssertEqual(artists[0].albums[1].shelf, .singles)
        XCTAssertEqual(artists[0].albums[1].id, AlbumShelves.id(artist: "Ada Vale", shelf: .singles))
    }

    func testLibraryFindsTheShelfOfASongAndHidesIt() throws {
        let library = Library()
        let single = song("x.m4a", album: "One")
        let other = song("full/1.m4a", album: "Full", track: 1)
        library.localSongs = [single, other]
        let shelfID = AlbumShelves.id(artist: "Ada Vale", shelf: .singles)
        XCTAssertEqual(library.albumID(of: single), shelfID)
        XCTAssertEqual(library.album(of: single)?.title, "Singles")
        XCTAssertEqual(library.albumID(of: other), other.albumID)
        let shelf = try XCTUnwrap(library.album(id: shelfID))
        library.hidden = HiddenSet([.album(shelf)])
        XCTAssertTrue(library.hides(single))
        XCTAssertFalse(library.hides(other))
        XCTAssertNil(library.album(id: shelfID))
    }

    func testHintsOrderSinglesInTheirAlbum() {
        let songs = (["Second", "Fourth", "First", "Third"]).map { song("\($0).m4a", title: $0, album: "Four") }
        let key = { AlbumNames.matchKey($0, artist: "Ada Vale") }
        let hints = [songs[0].albumID: [key("First"): 1, key("Second"): 2, key("Third"): 3, key("Fourth"): 4]]
        let artists = Library.artists(of: songs, hints: hints)
        XCTAssertEqual(artists[0].albums[0].songs.map(\.title), ["First", "Second", "Third", "Fourth"])
    }

    // MARK: Full Album

    func testFullAlbumShowsOnAlbumsOfSongsDownloadedAlone() {
        let whole = Album(id: "a", title: "Low Tide", artist: "Ada Vale", songs: (1 ... 4).map { song("Ada Vale/Low Tide/\($0).m4a", track: $0) })
        XCTAssertFalse(FullAlbums.misses(whole, hints: [:]))
        let gap = Album(id: "a", title: "Low Tide", artist: "Ada Vale", songs: [1, 2, 4, 5].map { song("Ada Vale/Low Tide/\($0).m4a", track: $0) })
        XCTAssertFalse(FullAlbums.misses(gap, hints: [:]), "tracks left out on purpose")
        let unnumbered = Album(id: "a", title: "Low Tide", artist: "Ada Vale", songs: (1 ... 9).map { song("Ada Vale/Low Tide/\($0).m4a") })
        XCTAssertFalse(FullAlbums.misses(unnumbered, hints: [:]), "a whole album whose files have no track numbers")
        let loose = Album(id: "a", title: "Low Tide", artist: "Ada Vale", songs: (1 ... 4).map { song("Ada Vale - \($0).m4a") })
        XCTAssertTrue(FullAlbums.misses(loose, hints: [:]))
        let mixed = Album(id: "a", title: "Low Tide", artist: "Ada Vale",
                          songs: [song("Ada Vale/Low Tide/01 One.m4a", track: 1), song("Ada Vale - Two.m4a", title: "Two")])
        XCTAssertTrue(FullAlbums.misses(mixed, hints: [:]), "an album with one song downloaded alone")
        let mac = Album(id: "a", title: "Low Tide", artist: "Ada Vale", songs: (1 ... 4).map { song("Ada Vale - \($0).m4a", mac: "m") })
        XCTAssertFalse(FullAlbums.misses(mac, hints: [:]), "the Mac's files")
        var shelf = loose
        shelf.shelf = .singles
        XCTAssertFalse(FullAlbums.misses(shelf, hints: [:]), "never on Singles or Live")
    }

    func testFullAlbumHidesOnceHintsNumberTheLooseSongs() {
        let songs = [song("Ada Vale/Low Tide/1.m4a", track: 1), song("Ada Vale/Low Tide/2.m4a", track: 2), song("Ada Vale - Third.m4a", title: "Third")]
        let album = Album(id: "a", title: "Low Tide", artist: "Ada Vale", songs: songs)
        XCTAssertTrue(FullAlbums.misses(album, hints: [:]))
        XCTAssertFalse(FullAlbums.misses(album, hints: [AlbumNames.matchKey("Third", artist: "Ada Vale"): 3]))
    }

    func testAFoundAlbumMatchesBySongs() {
        let album = Album(id: "a", title: "Live & Ember Sessions", artist: "Lena Moor",
                          songs: ["Saffron Gold", "Catch A Ride", "Walking The Pier", "The Overpass: Reworked"]
                              .map { song("\($0).m4a", title: $0, artist: "Lena Moor") })
        func found(_ title: String, _ songs: [String]) -> MacWire.LinkDetails {
            MacWire.LinkDetails(kind: .list, site: "YouTube Music", title: title, artist: nil, count: songs.count,
                                entries: songs.enumerated().map { MacWire.LinkDetails.Entry(title: $1, artist: "lena moor", link: "https://x/\($0)") })
        }
        XCTAssertFalse(FullAlbums.matches(found("Album - The Ember Journey", ["Intro", "The Ride", "The Overpass", "Saffron"]), album: album),
                       "another album of the artist with similar titles")
        XCTAssertTrue(FullAlbums.matches(found("Album - Live & Ember Sessions", ["Intro", "Catch A Ride", "Saffron Gold"]), album: album))
        XCTAssertTrue(FullAlbums.matches(found("Album - Live & Ember Sessions", ["Catch A Ride"]), album: album), "one song and the title")
        XCTAssertFalse(FullAlbums.matches(found("Album - Other", ["Catch A Ride"]), album: album), "one song without the title")
    }

    /// YouTube Music's album search with the app's own yt-dlp, over the network, for two well-known albums.
    func testLiveAlbumSearchFindsTheWholeAlbum() async throws {
        guard ProcessInfo.processInfo.environment["MUSKEY_LIVE_LINKS"] == "1" else { throw XCTSkip("set TEST_RUNNER_MUSKEY_LIVE_LINKS=1") }
        func album(_ title: String, _ artist: String, _ songs: [String]) -> Album {
            Album(id: "x", title: title, artist: artist, songs: songs.map { song("\($0).m4a", title: $0, artist: artist, album: title) })
        }
        let cases = [
            album("Random Access Memories", "Daft Punk", ["Get Lucky (feat. Pharrell Williams and Nile Rodgers)", "Instant Crush (feat. Julian Casablancas)",
                                                          "Contact", "Within"]),
            album("MTV Unplugged in New York", "Nirvana", ["About a Girl", "Come as You Are", "The Man Who Sold the World",
                                                           "Where Did You Sleep Last Night"]),
        ]
        for album in cases {
            let started = Date()
            let links = try await YTDLP.shared.albumLinks(searching: "\(album.artist) \(album.title)", limit: FullAlbums.candidates)
            print("album search: \(album.title): \(links.count) albums in \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
            XCTAssertFalse(links.isEmpty, album.title)
            var matched: MacWire.LinkDetails?
            for link in links {
                let details = try await YTDLP.shared.details(of: link).details
                let fits = FullAlbums.matches(details, album: album)
                print("album search:   \(details.title) by \(details.artist ?? "?"), \(details.entries?.count ?? 0) songs, match \(fits)")
                if fits { matched = details; break }
            }
            XCTAssertNotNil(matched, album.title)
            if let matched {
                let hints = FullAlbums.hints(matched)
                let numbered = album.songs.filter { hints[AlbumNames.matchKey($0.title, artist: $0.artist)] != nil }.count
                print("album search:   \(numbered) of \(album.songs.count) songs get a track number")
            }
        }
    }

    func testAlbumSearchLinks() {
        let url = YTDLPParse.albumSearch("Daft Punk Random Access Memories")
        XCTAssertEqual(url?.host, "music.youtube.com")
        XCTAssertEqual(url?.fragment, "albums")
        let page = YTDLPPage(entries: [YTDLPPage(url: "https://music.youtube.com/browse/MPREb_K8qWMWVqXGi"),
                                       YTDLPPage(url: "https://www.youtube.com/watch?v=x"),
                                       YTDLPPage(url: "https://music.youtube.com/browse/MPREb_OgeEnoHTsCm")])
        XCTAssertEqual(YTDLPParse.albumLinks(page, limit: 3).map(\.absoluteString),
                       ["https://music.youtube.com/browse/MPREb_K8qWMWVqXGi", "https://music.youtube.com/browse/MPREb_OgeEnoHTsCm"])
    }
}
