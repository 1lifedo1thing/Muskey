@testable import Muskey
import XCTest

@MainActor
final class SpotifyLinksTests: XCTestCase {
    func testURIs() {
        XCTAssertEqual(SpotifyLinks.uri(from: "https://open.spotify.com/intl-de/album/4m2880jivSbbyEGAKfITCa?si=abc"), "spotify:album:4m2880jivSbbyEGAKfITCa")
        XCTAssertEqual(SpotifyLinks.uri(from: "spotify:track:4cOdK2wGLETKBW3PvgPWqT"), "spotify:track:4cOdK2wGLETKBW3PvgPWqT")
        XCTAssertEqual(SpotifyLinks.uri(from: "https://open.spotify.com/embed/playlist/37i9dQZF1DXcBWIGoYBM5M"), "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertNil(SpotifyLinks.uri(from: "https://open.spotify.com/show/5CfCWKI5pZ28U0uOzXkDHe"))
        XCTAssertNil(SpotifyLinks.uri(from: "https://www.youtube.com/watch?v=abc"))
    }

    /// An album as Noiseblend answers it, cut to two songs.
    private let album = """
    {"type":"album","uri":"spotify:album:4m2880jivSbbyEGAKfITCa","title":"Random Access Memories","owner":"Daft Punk",
     "cover":"https://i.scdn.co/image/a","count":13,"tracks":[
      {"uri":"spotify:track:0dEIca2nhcxDUV8C5QkPYb","title":"Give Life Back to Music","artists":["Daft Punk"],"album":"Random Access Memories",
       "duration":275.386,"isrc":"USQX91300101","cover":"https://i.scdn.co/image/b","explicit":false},
      {"uri":"spotify:track:2KHRENHQzTIQ001nlP9Gdc","title":"Get Lucky (feat. Pharrell Williams and Nile Rodgers)","artists":["Daft Punk","Pharrell Williams"],
       "album":"Random Access Memories","duration":369.626,"isrc":null,"cover":null,"explicit":false}]}
    """

    func testAlbumAnswer() throws {
        let answer = try JSONDecoder().decode(SpotifyLinks.Answer.self, from: Data(album.utf8))
        let details = MacWire.LinkDetails(try XCTUnwrap(SpotifyLinks.details(answer)))
        XCTAssertEqual(details.kind, .list)
        XCTAssertEqual(details.site, "Spotify")
        XCTAssertEqual(details.title, "Random Access Memories")
        XCTAssertEqual(details.artist, "Daft Punk")
        XCTAssertEqual(details.count, 13)
        let entries = try XCTUnwrap(details.entries)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[1].artist, "Daft Punk, Pharrell Williams")
        XCTAssertEqual(entries[1].uri, "spotify:track:2KHRENHQzTIQ001nlP9Gdc")
        XCTAssertEqual(entries[0].duration ?? 0, 275.386, accuracy: 0.001)
        // The search names only the first artist, and the title without the features.
        let query = URLComponents(string: entries[1].link)?.queryItems?.first?.value
        XCTAssertEqual(query, "Daft Punk Get Lucky")
    }

    func testTrackAnswerIsASong() throws {
        let track = """
        {"type":"track","uri":"spotify:track:4cOdK2wGLETKBW3PvgPWqT","title":"Never Gonna Give You Up","owner":null,"cover":"https://i.scdn.co/image/c",
         "count":null,"tracks":[{"uri":"spotify:track:4cOdK2wGLETKBW3PvgPWqT","title":"Never Gonna Give You Up","artists":["Rick Astley"],
         "album":"Whenever You Need Somebody","duration":213.573,"isrc":"GBARL9300135","cover":"https://i.scdn.co/image/c","explicit":false}]}
        """
        let answer = try JSONDecoder().decode(SpotifyLinks.Answer.self, from: Data(track.utf8))
        let details = MacWire.LinkDetails(try XCTUnwrap(SpotifyLinks.details(answer)))
        XCTAssertEqual(details.kind, .song)
        XCTAssertEqual(details.song?.artist, "Rick Astley")
        XCTAssertEqual(details.song?.uri, "spotify:track:4cOdK2wGLETKBW3PvgPWqT")
        XCTAssertNil(details.entries)
    }

    func testArtistShowsTopTracks() throws {
        let answer = SpotifyLinks.Answer(type: "artist", uri: "spotify:artist:x", title: "Daft Punk", tracks: [
            .init(uri: "spotify:track:y", title: "One More Time", artists: ["Daft Punk"], duration: 320),
        ])
        XCTAssertEqual(SpotifyLinks.details(answer)?.artist, "Top tracks")
    }

    private func song(_ title: String, _ artist: String, local: Bool) -> Song {
        Song(id: "\(local ? "local" : "mac"):\(title)", source: local ? .local(path: "\(title).m4a") : .mac(macID: "m", songID: "Music/\(title).m4a"),
             title: title, artist: artist, album: "A", trackNumber: 1, discNumber: 1, duration: 200, size: 1)
    }

    private func entry(_ title: String, _ artist: String?) -> MacWire.LinkDetails.Entry {
        MacWire.LinkDetails.Entry(title: title, artist: artist, link: "https://www.youtube.com/results?search_query=\(title)")
    }

    func testLibraryMatches() {
        let library = Library()
        library.localSongs = [song("Get Lucky", "Daft Punk feat. Pharrell Williams", local: true), song("Intro", "", local: true)]
        library.macSongs = [song("Get Lucky", "Daft Punk", local: false), song("Instant Crush", "Daft Punk", local: false)]
        let lucky = entry("Get Lucky - Radio Edit", "Daft Punk, Pharrell Williams")
        let crush = entry("Instant Crush (feat. Julian Casablancas)", "Daft Punk, Julian Casablancas")
        let other = entry("Get Lucky", "Someone Else")
        let intro = entry("Intro", "The xx")
        let found = library.matches(of: [lucky, crush, other, intro])
        // A song on the iPhone comes before the same song of a Mac's folders.
        XCTAssertEqual(found[lucky.link]?.isLocal, true)
        XCTAssertEqual(found[crush.link]?.title, "Instant Crush")
        XCTAssertNil(found[other.link])
        // A song without an artist never stands in for a link's song with one.
        XCTAssertNil(found[intro.link])
    }
}
