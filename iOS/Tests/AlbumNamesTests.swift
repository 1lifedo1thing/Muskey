import AVFoundation
@testable import Muskey
import XCTest

final class AlbumNamesTests: XCTestCase {
    func testLinkKinds() {
        XCTAssertEqual(AlbumNames.kind(of: "https://music.youtube.com/browse/MPREb_abc"), .youtubeMusicAlbum)
        XCTAssertEqual(AlbumNames.kind(of: "https://music.youtube.com/playlist?list=OLAK5uy_abc"), .youtubeMusicAlbum)
        XCTAssertEqual(AlbumNames.kind(of: "https://www.youtube.com/playlist?list=OLAK5uy_abc"), .youtubeMusicAlbum)
        XCTAssertEqual(AlbumNames.kind(of: "https://www.youtube.com/playlist?list=PLabc"), .youtubePlaylist)
        XCTAssertEqual(AlbumNames.kind(of: "https://open.spotify.com/album/04MsTCBM8AneW8jxZVHKcA?si=x"), .spotifyAlbum)
        XCTAssertNil(AlbumNames.kind(of: "https://open.spotify.com/playlist/abc"))
        XCTAssertNil(AlbumNames.kind(of: "https://www.youtube.com/watch?v=abc&list=RDabc"))
        XCTAssertNil(AlbumNames.kind(of: "https://www.youtube.com/playlist?list=LL"))
        XCTAssertNil(AlbumNames.kind(of: "https://example.com/playlist?list=PLabc"))
    }

    func testNames() {
        XCTAssertEqual(AlbumNames.cleanTitle("Blood Bank (Official Audio)"), "Blood Bank")
        XCTAssertEqual(AlbumNames.cleanTitle("Woods [HD]"), "Woods")
        XCTAssertEqual(AlbumNames.cleanTitle("Babys (Live from Eventim Apollo)"), "Babys (Live from Eventim Apollo)")
        XCTAssertEqual(AlbumNames.albumTitle("Album - Blood Bank"), "Blood Bank")
        XCTAssertEqual(AlbumNames.artistName("Bon Iver - Topic"), "Bon Iver")
        XCTAssertEqual(AlbumNames.albumArtist(["Bon Iver", "Bon Iver", "bon iver", nil], owner: nil), "Bon Iver")
        XCTAssertEqual(AlbumNames.albumArtist(["A", "B", "C"], owner: "Night Radio - Topic"), "Night Radio")
        XCTAssertEqual(AlbumNames.albumArtist(["A", "B", "C"], owner: nil), "Various Artists")
        XCTAssertEqual(AlbumNames.fileName(title: "Where Did My Apple Fall?", track: 8), "08 Where Did My Apple Fall_.m4a")
        XCTAssertEqual(AlbumNames.fileName(title: "Intro", track: 1, disc: 2, discs: 2), "2-01 Intro.m4a")
        XCTAssertEqual(AlbumNames.folder(albumArtist: "AC/DC", album: "High Voltage"), "AC_DC/High Voltage")
    }

    func testSameSong() {
        XCTAssertTrue(AlbumNames.sameSong(("Blood Bank", "Bon Iver"), ("Blood Bank (Official Audio)", "Bon Iver")))
        XCTAssertFalse(AlbumNames.sameSong(("Blood Bank", "Bon Iver"), ("Woods", "Bon Iver")))
    }

    /// The tags that Add Album writes read back as the album's, with the track and disc numbers that Music shows.
    func testWriteTagsAndCover() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "album-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appending(path: "source.m4a")
        try writeSilence(to: source)

        let cover = try XCTUnwrap(AlbumNames.coverJPEG(try squarePNG(side: 1000)))
        let tags = AlbumTags(title: "Beach Baby", artist: "Bon Iver", album: "Blood Bank", albumArtist: "Bon Iver", track: 2, tracks: 4, year: 2009)
        let target = folder.appending(path: AlbumNames.folder(albumArtist: tags.albumArtist, album: tags.album))
            .appending(path: AlbumNames.fileName(title: tags.title, track: tags.track))
        let result = await AlbumNames.write(source, tags: tags, cover: cover, to: target)
        let written = try XCTUnwrap(result)
        XCTAssertEqual(written.lastPathComponent, "02 Beach Baby.m4a")
        XCTAssertEqual(written.deletingLastPathComponent().lastPathComponent, "Blood Bank")
        // Nothing hidden is left next to the song for the folder sync to find.
        let names = try FileManager.default.contentsOfDirectory(atPath: written.deletingLastPathComponent().path)
        XCTAssertEqual(names, ["02 Beach Baby.m4a"])

        let items = try await AVURLAsset(url: written).load(.metadata)
        func value(_ identifier: AVMetadataIdentifier) async -> Any? {
            guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier).first else { return nil }
            return try? await item.load(.value)
        }
        let title = await value(.iTunesMetadataSongName) as? String
        let album = await value(.iTunesMetadataAlbum) as? String
        let albumArtist = await value(.iTunesMetadataAlbumArtist) as? String
        let track = await value(.iTunesMetadataTrackNumber) as? Data
        let art = await value(.iTunesMetadataCoverArt) as? Data
        XCTAssertEqual(title, "Beach Baby")
        XCTAssertEqual(album, "Blood Bank")
        XCTAssertEqual(albumArtist, "Bon Iver")
        XCTAssertEqual(track.map { [UInt8]($0) }, [0, 0, 0, 2, 0, 4, 0, 0])
        let side = art.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?.width
        XCTAssertEqual(side, AlbumNames.coverSide)
    }

    private func writeSilence(to url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2])
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100))
        buffer.frameLength = 44100
        try file.write(from: buffer)
    }

    private func squarePNG(side: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }
}
