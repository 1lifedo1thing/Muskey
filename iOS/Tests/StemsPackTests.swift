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
        let packed = folder.appendingPathComponent("song.stemsaac"), back = folder.appendingPathComponent("back.stems")
        try StemsPack.pack(url, to: packed)
        XCTAssertTrue(StemsPack.isPacked(packed))
        XCTAssertFalse(StemsPack.isPacked(url))
        try StemsPack.unpack(packed, to: back)
        let size = try FileManager.default.attributesOfItem(atPath: packed.path)[.size] as? Int ?? 0
        return (try Data(contentsOf: url), try Data(contentsOf: back), size)
    }

    /// The samples of one channel of a stems file.
    private func plane(_ data: Data, _ plane: Int, frames: Int) -> [Int16] {
        data.withUnsafeBytes { raw in
            let base = raw.baseAddress!.advanced(by: StemsPack.stemsHeaderSize + plane * frames * 2).assumingMemoryBound(to: Int16.self)
            return Array(UnsafeBufferPointer(start: base, count: frames))
        }
    }

    /// How far a channel is above the difference between it and what came back, in decibels.
    private func signalToNoise(_ original: [Int16], _ back: [Int16]) -> Double {
        var signal = 0.0, noise = 0.0
        for (a, b) in zip(original, back) {
            signal += Double(a) * Double(a)
            noise += (Double(a) - Double(b)) * (Double(a) - Double(b))
        }
        return 10 * log10(signal / max(noise, 1))
    }

    func testStemsComeBackClose() throws {
        // Three seconds of four stems: silence, a tone, a chord and a sweep, in time with the originals.
        let frames = 3 * 44100
        let url = try stemsFile(planes: 8, frames: frames) { plane, frame in
            let t = Double(frame) / 44100
            switch plane / 2 {
            case 0: return 0
            case 1: return Int16(9000 * sin(2 * .pi * 440 * t))
            case 2: return Int16(5000 * (sin(2 * .pi * 261.6 * t) + sin(2 * .pi * 329.6 * t) + sin(2 * .pi * 392 * t)))
            default: return Int16(8000 * sin(2 * .pi * (200 + 600 * t) * t))
            }
        }
        let (original, back, packed) = try roundTrip(url)
        XCTAssertEqual(original.count, back.count)
        XCTAssertEqual(original.prefix(StemsPack.stemsHeaderSize), back.prefix(StemsPack.stemsHeaderSize))
        XCTAssertLessThan(packed, original.count / 6)
        XCTAssertLessThanOrEqual(plane(back, 0, frames: frames).map { abs(Int($0)) }.max() ?? 0, 4)
        for p in 2 ..< 8 {
            XCTAssertGreaterThan(signalToNoise(plane(original, p, frames: frames), plane(back, p, frames: frames)), 20, "channel \(p)")
        }
    }

    func testShortSong() throws {
        let url = try stemsFile(planes: 14, frames: 1000) { plane, frame in Int16(3000 * sin(Double(frame * (plane + 1)) * 0.02)) }
        let (original, back, _) = try roundTrip(url)
        XCTAssertEqual(original.count, back.count)
        XCTAssertEqual(original.prefix(StemsPack.stemsHeaderSize), back.prefix(StemsPack.stemsHeaderSize))
    }

    func testDamagedPackIsRefused() throws {
        let url = try stemsFile(planes: 2, frames: 50000) { _, frame in Int16(4000 * sin(Double(frame) * 0.05)) }
        let packed = folder.appendingPathComponent("song.stemsaac")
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
