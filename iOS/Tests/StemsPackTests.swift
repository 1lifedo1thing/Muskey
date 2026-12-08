@testable import Muskey
import XCTest

final class StemsPackTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("StemsPackTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A stems file with `planes` channels of `frames` samples made by `sample`.
    private func stemsFile(planes: Int, frames: Int, sample: (Int, Int) -> Int16) throws -> URL {
        var header = Data(count: StemsPack.stemsHeaderSize)
        header.withUnsafeMutableBytes { raw in
            raw.copyBytes(from: StemsPack.stemsMagic)
            raw.storeBytes(of: UInt32(1), toByteOffset: 8, as: UInt32.self)
            raw.storeBytes(of: UInt32(44100), toByteOffset: 12, as: UInt32.self)
            raw.storeBytes(of: UInt64(frames), toByteOffset: 16, as: UInt64.self)
            raw.storeBytes(of: UInt32(planes), toByteOffset: 24, as: UInt32.self)
            raw.storeBytes(of: Float(1.5), toByteOffset: 28, as: Float.self)
        }
        var samples = [Int16](repeating: 0, count: planes * frames)
        for p in 0 ..< planes { for f in 0 ..< frames { samples[p * frames + f] = sample(p, f) } }
        let url = folder.appendingPathComponent("song.stems")
        try (header + samples.withUnsafeBytes { Data($0) }).write(to: url)
        return url
    }

    private func roundTrip(_ url: URL) throws -> (original: Data, back: Data, packed: Int) {
        let packed = folder.appendingPathComponent("song.stemspack"), back = folder.appendingPathComponent("back.stems")
        try StemsPack.pack(url, to: packed)
        XCTAssertTrue(StemsPack.isPacked(packed))
        XCTAssertFalse(StemsPack.isPacked(url))
        try StemsPack.unpack(packed, to: back)
        let size = try FileManager.default.attributesOfItem(atPath: packed.path)[.size] as? Int ?? 0
        return (try Data(contentsOf: url), try Data(contentsOf: back), size)
    }

    func testEverySampleComesBack() throws {
        // Two blocks for each channel, with silence, a tone, the extremes and noise.
        let frames = StemsPack.blockFrames + 4321
        var generator = SystemRandomNumberGenerator()
        let noise = (0 ..< frames).map { _ in Int16.random(in: .min ... .max, using: &generator) }
        let url = try stemsFile(planes: 4, frames: frames) { plane, frame in
            switch plane {
            case 0: 0
            case 1: Int16(8000 * sin(Double(frame) * 0.03))
            case 2: frame % 2 == 0 ? .max : .min
            default: noise[frame]
            }
        }
        let (original, back, packed) = try roundTrip(url)
        XCTAssertEqual(original, back)
        // Silence and the tone pack to almost nothing, the noise and the extremes can't shrink much.
        XCTAssertLessThan(packed, original.count * 3 / 4)
    }

    func testShortSong() throws {
        let url = try stemsFile(planes: 14, frames: 1000) { plane, frame in Int16(truncatingIfNeeded: plane * 1000 + frame * 7) }
        let (original, back, _) = try roundTrip(url)
        XCTAssertEqual(original, back)
    }

    func testDamagedPackIsRefused() throws {
        let url = try stemsFile(planes: 2, frames: 50000) { _, frame in Int16(frame % 300) }
        let packed = folder.appendingPathComponent("song.stemspack")
        try StemsPack.pack(url, to: packed)
        let data = try Data(contentsOf: packed)
        try data.prefix(data.count - 10).write(to: packed)
        XCTAssertThrowsError(try StemsPack.unpack(packed, to: folder.appendingPathComponent("back.stems")))
    }

    func testPackedStemsShortenTheDownload() {
        let job = StemsPlanner.Job(duration: 240, position: 0, speed: 1, bytes: 8_000_000)
        let whole = StemsPlanner.Mac(id: "m", speed: 3, busy: false, hasStems: false, hasSong: true, download: 5_000_000, upload: 1_000_000, latency: 0.25)
        var packed = whole
        packed.packed = 0.2
        let plain = StemsPlanner.macEstimate(job, mac: whole, playing: 0)!, small = StemsPlanner.macEstimate(job, mac: packed, playing: 0)!
        XCTAssertEqual(plain.download, 0.25 + 240 * StemsPlanner.stemsBytesPerSecond / 5_000_000, accuracy: 0.001)
        XCTAssertEqual(small.download, 0.25 + 240 * StemsPlanner.stemsBytesPerSecond * 0.2 / 5_000_000, accuracy: 0.001)
    }
}
