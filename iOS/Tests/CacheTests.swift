import AVFoundation
import ImageIO
@testable import Muskey
import UniformTypeIdentifiers
import XCTest

/// The library index reads only what changed, and covers are kept trimmed and at the size that the screen shows.
final class CacheTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("CacheTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A tenth of a second of silence.
    private func writeSong(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4410)!
        buffer.frameLength = 4410
        try file.write(from: buffer)
        return url
    }

    func testScanReadsOnlyNewAndChangedFiles() async throws {
        let first = try writeSong("One.wav")
        _ = try writeSong("Two.wav")

        let (index, read) = await Library.scan(folder, previous: [:])
        XCTAssertEqual(read, 2)
        XCTAssertEqual(Set(index.keys), ["One.wav", "Two.wav"])
        XCTAssertEqual(index["One.wav"]?.song.title, "One")

        let (again, readAgain) = await Library.scan(folder, previous: index)
        XCTAssertEqual(readAgain, 0)
        XCTAssertEqual(again, index)

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: first.path)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Two.wav"))
        let (changed, readChanged) = await Library.scan(folder, previous: again)
        XCTAssertEqual(readChanged, 1)
        XCTAssertEqual(Set(changed.keys), ["One.wav"])
    }

    @MainActor
    func testArtistsFollowTheSongs() {
        let library = Library()
        let song = Song(id: "local:a.mp3", source: .local(path: "a.mp3"), title: "A", artist: "Ada Vale", album: "Low Tide",
                        trackNumber: 1, discNumber: 1, duration: 60, size: 1, contentHash: nil, untagged: false)
        XCTAssertTrue(library.artists.isEmpty)
        library.localSongs = [song]
        XCTAssertEqual(library.artists.map(\.name), ["Ada Vale"])
        XCTAssertEqual(library.song(id: song.id)?.title, "A")
        library.localSongs = []
        XCTAssertTrue(library.artists.isEmpty)
        XCTAssertNil(library.song(id: song.id))
    }

    /// A 2400 × 1800 video thumbnail with bars above and below comes out square, without the bars and at 1024 pixels.
    func testPreparedCoverIsTrimmedAndScaled() throws {
        let width = 2400, height = 1800, bar = 225
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let picture = CGRect(x: 0, y: bar, width: width, height: height - 2 * bar)
        let colors = [CGColor(srgbRed: 0.86, green: 0.24, blue: 0.16, alpha: 1), CGColor(srgbRed: 0.16, green: 0.35, blue: 0.9, alpha: 1)] as CFArray
        context.clip(to: picture)
        context.drawLinearGradient(CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1])!,
                                   start: CGPoint(x: 0, y: picture.minY), end: CGPoint(x: picture.maxX, y: picture.maxY), options: [])
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let cover = try XCTUnwrap(ArtworkStore.prepared(data as Data)?.cgImage)
        XCTAssertEqual(cover.width, cover.height)
        XCTAssertLessThanOrEqual(cover.width, ArtworkStore.largePixels)
        XCTAssertGreaterThan(cover.width, 900)
    }
}
