@testable import Muskey
import XCTest

/// Links found in the search bar's text, and the Mac's answers about them.
final class LinkFinderTests: XCTestCase {
    func testPlainLink() {
        XCTAssertEqual(LinkFinder.find(in: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")?.absoluteString, "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
    }

    func testLinkWithWhitespace() {
        XCTAssertEqual(LinkFinder.find(in: "  \n https://youtu.be/dQw4w9WgXcQ?si=abc \n")?.absoluteString, "https://youtu.be/dQw4w9WgXcQ?si=abc")
    }

    func testLinkInsideText() {
        let shared = "Never Gonna Give You Up https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT?si=x listen!"
        XCTAssertEqual(LinkFinder.find(in: shared)?.absoluteString, "https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT?si=x")
        XCTAssertEqual(LinkFinder.find(in: "this one: https://music.youtube.com/playlist?list=OLAK5uy_x.")?.absoluteString,
                       "https://music.youtube.com/playlist?list=OLAK5uy_x")
    }

    func testLinkWithoutScheme() {
        XCTAssertEqual(LinkFinder.find(in: "youtu.be/dQw4w9WgXcQ")?.absoluteString, "https://youtu.be/dQw4w9WgXcQ")
        XCTAssertEqual(LinkFinder.find(in: "www.youtube.com/watch?v=abc")?.absoluteString, "https://www.youtube.com/watch?v=abc")
    }

    func testSpotifyURI() {
        XCTAssertEqual(LinkFinder.find(in: "spotify:album:4m2880jivSbbyEGAKfITCa")?.absoluteString, "https://open.spotify.com/album/4m2880jivSbbyEGAKfITCa")
        XCTAssertTrue(LinkFinder.isSpotify(LinkFinder.find(in: "spotify:track:abc")!))
        XCTAssertFalse(LinkFinder.isSpotify(URL(string: "https://youtu.be/abc")!))
    }

    func testSearchesAreNotLinks() {
        for text in ["mr. brightside", "Radio.fm", "Vol. 2", "hello world", "cedar", "", "a.b", "song.mp3", "someone@example.com", "ftp://example.com/song"] {
            XCTAssertNil(LinkFinder.find(in: text), text)
        }
    }
}

/// The JSON of `/api/link`, as the Mac's LinkDetails.swift writes it.
final class LinkAnswerTests: XCTestCase {
    private func decode(_ json: String) throws -> MacWire.LinkAnswer {
        try JSONDecoder().decode(MacWire.LinkAnswer.self, from: Data(json.utf8))
    }

    func testSong() throws {
        let answer = try decode(#"""
        {"details":{"kind":"song","site":"YouTube","title":"Never Gonna Give You Up","artist":"Rick Astley","duration":213,
         "cover":"https://i.ytimg.com/vi/dQw4w9WgXcQ/hq720.jpg","link":"https://www.youtube.com/watch?v=dQw4w9WgXcQ"}}
        """#)
        let details = try XCTUnwrap(answer.details)
        XCTAssertEqual(details.kind, .song)
        XCTAssertNil(details.entries)
        let song = try XCTUnwrap(details.song)
        XCTAssertEqual(song.title, "Never Gonna Give You Up")
        XCTAssertEqual(song.artist, "Rick Astley")
        XCTAssertEqual(song.link, "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        XCTAssertEqual(timeText(song.duration ?? 0), "3:33")
        // A YouTube song keeps the names that its page gives.
        XCTAssertNil(MacWire.LinkNames.of(song, in: details))
    }

    func testSpotifyAlbum() throws {
        let answer = try decode(#"""
        {"details":{"kind":"list","site":"Spotify","title":"Random Access Memories","artist":"Daft Punk",
         "cover":"https://image-cdn-fa.spotifycdn.com/image/ab67616d00001e029b9b36b0e22870b9f542d937","uri":"spotify:album:4m2880jivSbbyEGAKfITCa",
         "count":13,"entries":[
          {"title":"Give Life Back to Music","artist":"Daft Punk","duration":275.386,
           "cover":"https://image-cdn-fa.spotifycdn.com/image/ab67616d00001e029b9b36b0e22870b9f542d937",
           "link":"https://www.youtube.com/results?search_query=Daft%20Punk%20Give%20Life%20Back%20to%20Music","uri":"spotify:track:0dEIca2nhcxDUV8C5QkPYb"},
          {"title":"The Game of Love","artist":"Daft Punk","duration":322.146,
           "link":"https://www.youtube.com/results?search_query=Daft%20Punk%20The%20Game%20of%20Love","uri":"spotify:track:3ctALmweZBapfBdFiIVpji"}]}}
        """#)
        let details = try XCTUnwrap(answer.details)
        XCTAssertEqual(details.kind, .list)
        XCTAssertNil(details.song)
        XCTAssertEqual(details.count, 13)
        let entries = try XCTUnwrap(details.entries)
        XCTAssertEqual(entries.map(\.title), ["Give Life Back to Music", "The Game of Love"])
        XCTAssertEqual(timeText(entries[1].duration ?? 0), "5:22")
        // A Spotify song downloads with Spotify's names, and the album's name for a song of an album.
        let names = try XCTUnwrap(MacWire.LinkNames.of(entries[0], in: details))
        XCTAssertEqual(names, MacWire.LinkNames(title: "Give Life Back to Music", artist: "Daft Punk", album: "Random Access Memories",
                                               cover: "https://image-cdn-fa.spotifycdn.com/image/ab67616d00001e029b9b36b0e22870b9f542d937"))
    }

    func testSpotifyPlaylistHasNoAlbum() throws {
        let answer = try decode(#"""
        {"details":{"kind":"list","site":"Spotify","title":"Today’s Top Hits","artist":"Spotify","uri":"spotify:playlist:37i9dQZF1DXcBWIGoYBM5M",
         "count":50,"entries":[{"title":"DtMF","artist":"Bad Bunny","duration":237.117,
          "link":"https://www.youtube.com/results?search_query=Bad%20Bunny%20DtMF","uri":"spotify:track:3sK8wGT43QFpWrvNQsrQya"}]}}
        """#)
        let details = try XCTUnwrap(answer.details)
        XCTAssertEqual(MacWire.LinkNames.of(details.entries![0], in: details)?.album, nil)
        XCTAssertEqual(MacWire.LinkNames.of(details.entries![0], in: details)?.title, "DtMF")
    }

    func testFailures() throws {
        let missing = try decode(#"{"error":"links of this site need yt-dlp","needs":"yt-dlp"}"#)
        XCTAssertNil(missing.details)
        XCTAssertEqual(missing.needs, "yt-dlp")
        XCTAssertEqual(SongsFailure.of(MacLink.Failure.needsDownloader), .needsDownloader)
        let unreadable = try decode(#"{"error":"the link has no song"}"#)
        XCTAssertNil(unreadable.needs)
        XCTAssertEqual(unreadable.error, "the link has no song")
        // A failure without words of its own reads as No songs found on the link row.
        XCTAssertNil(SongsFailure.of(MacLink.Failure.mac("the link has no song")))
        XCTAssertEqual(SongsFailure.noSongs.text, "No songs found")
    }

    /// Fields that a newer Mac adds are left alone.
    func testUnknownFields() throws {
        let answer = try decode(#"{"details":{"kind":"song","site":"SoundCloud","title":"Song","link":"https://soundcloud.com/a/b","extra":1}}"#)
        XCTAssertEqual(answer.details?.site, "SoundCloud")
        XCTAssertNil(answer.details?.artist)
    }
}
