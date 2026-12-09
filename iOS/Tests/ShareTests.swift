@testable import Muskey
import XCTest

/// What Muskey in the Share sheet takes from other apps, and the way the link reaches the app.
final class ShareTests: XCTestCase {
    func testLinkInSharedText() {
        XCTAssertEqual(LinkFinder.find(in: "Check out this album https://music.youtube.com/browse/MPREb_x?si=abc")?.absoluteString,
                       "https://music.youtube.com/browse/MPREb_x?si=abc")
        // Spotify's Share > Copy link and its share text.
        XCTAssertEqual(LinkFinder.find(in: "https://open.spotify.com/album/2noRn2Aes5aoNVsU6iWThc?si=Xy-1_2")?.absoluteString,
                       "https://open.spotify.com/album/2noRn2Aes5aoNVsU6iWThc?si=Xy-1_2")
        XCTAssertEqual(LinkFinder.find(in: "Discovery by Daft Punk\nhttps://open.spotify.com/album/2noRn2Aes5aoNVsU6iWThc?si=abc")?.absoluteString,
                       "https://open.spotify.com/album/2noRn2Aes5aoNVsU6iWThc?si=abc")
        XCTAssertEqual(LinkFinder.find(in: "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")?.absoluteString, "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")
        // The YouTube app shares the short link of a video, and the address of a playlist.
        XCTAssertEqual(LinkFinder.find(in: "https://youtu.be/dQw4w9WgXcQ?si=abc")?.absoluteString, "https://youtu.be/dQw4w9WgXcQ?si=abc")
        XCTAssertEqual(LinkFinder.find(in: "https://youtube.com/playlist?list=PLx&si=abc")?.absoluteString, "https://youtube.com/playlist?list=PLx&si=abc")
        XCTAssertNil(LinkFinder.find(in: "Daft Punk - Discovery"))
    }

    func testAppAddressKeepsTheWholeLink() {
        for text in ["https://music.youtube.com/playlist?list=OLAK5uy_x&si=a+b/c?d#e", "https://open.spotify.com/album/2noRn2Aes5aoNVsU6iWThc?si=abc",
                     "https://www.youtube.com/watch?v=abc&list=PLx&index=2"] {
            let link = URL(string: text)!
            let address = ShareInbox.appURL(for: link)
            XCTAssertEqual(address.scheme, "muskey")
            XCTAssertEqual(address.host(), "link")
            XCTAssertEqual(ShareInbox.link(from: address), link, address.absoluteString)
        }
    }

    func testOnlyWebAndSpotifyLinksAreTaken() {
        XCTAssertNil(ShareInbox.link(from: URL(string: "muskey://link?url=javascript%3Aalert(1)")!))
        XCTAssertNil(ShareInbox.link(from: URL(string: "muskey://link?url=file%3A%2F%2F%2Fetc%2Fhosts")!))
        XCTAssertNil(ShareInbox.link(from: URL(string: "muskey://link")!))
        XCTAssertNil(ShareInbox.link(from: URL(string: "muskey://pair?url=https%3A%2F%2Fexample.com%2Fa")!))
        XCTAssertNil(ShareInbox.link(from: URL(string: "https://example.com/link?url=https%3A%2F%2Fexample.com%2Fa")!))
        XCTAssertEqual(ShareInbox.link(from: URL(string: "muskey://link?url=spotify%3Aalbum%3Aabc")!)?.absoluteString, "https://open.spotify.com/album/abc")
    }

    func testInboxHandsTheLinkOverOnce() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "share-inbox-tests"))
        defer { defaults.removePersistentDomain(forName: "share-inbox-tests") }
        let link = URL(string: "https://music.youtube.com/browse/MPREb_x")!
        ShareInbox.put(link, in: defaults)
        XCTAssertEqual(ShareInbox.take(from: defaults), link)
        XCTAssertNil(ShareInbox.take(from: defaults))

        ShareInbox.put(link, in: defaults, at: Date().addingTimeInterval(-ShareInbox.lifetime - 1))
        XCTAssertNil(ShareInbox.take(from: defaults))

        ShareInbox.put(link, in: defaults)
        ShareInbox.clear(in: defaults)
        XCTAssertNil(ShareInbox.take(from: defaults))
    }
}
