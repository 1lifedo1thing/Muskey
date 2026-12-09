import Accelerate
@testable import Muskey
import XCTest

/// The waveform's bars from WaveLevels, which the iPhone app, the Mac's HUD and the web remote share.
final class WaveLevelsTests: XCTestCase {
    private let rate = 44100
    /// Ten bins a second.
    private let binRate = 10.0

    /// Noise that always gives the same samples, from a linear congruential generator.
    private struct Noise {
        var seed: UInt64 = 12345
        mutating func next() -> Float {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(seed >> 40) / Float(1 << 24) * 2 - 1
        }
    }

    /// A soft tone with a hi-hat on every sixteenth note that peaks as high as the loud part does, like a quiet verse.
    private func quiet(_ seconds: Double, noise: inout Noise) -> [Float] {
        (0 ..< Int(seconds * Double(rate))).map { i in
            let t = Float(i) / Float(rate)
            let sinceHit = t.truncatingRemainder(dividingBy: 0.1)
            return 0.06 * sin(2 * .pi * 220 * t) + 0.9 * exp(-sinceHit / 0.004) * noise.next()
        }
    }

    /// Dense noise squeezed under the same peak, like a loud, compressed chorus.
    private func loud(_ seconds: Double, noise: inout Noise) -> [Float] {
        (0 ..< Int(seconds * Double(rate))).map { _ in 0.95 * tanh(3 * noise.next()) }
    }

    private func silence(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * Double(rate))) }

    private func meanSquares(_ samples: [Float]) -> [Float] {
        let bins = Int(Double(samples.count) / Double(rate) * binRate)
        return samples.withUnsafeBufferPointer { WaveLevels.meanSquares([$0.baseAddress!], frames: samples.count, bins: bins) }
    }

    /// The loudest sample of each bin over the song's loudest, as the waveform drew it before.
    private func peaks(_ samples: [Float]) -> [Float] {
        let bins = Int(Double(samples.count) / Double(rate) * binRate)
        var top: Float = 0
        vDSP_maxmgv(samples, 1, &top, vDSP_Length(samples.count))
        return (0 ..< bins).map { b in
            let from = samples.count * b / bins, to = samples.count * (b + 1) / bins
            var value: Float = 0
            samples.withUnsafeBufferPointer { vDSP_maxmgv($0.baseAddress! + from, 1, &value, vDSP_Length(to - from)) }
            return value / top
        }
    }

    /// The bins of a part, a second in from each of its ends, where the loudness over a second around a bin stays
    /// inside the part.
    private func inside(_ levels: [Float], from: Double, to: Double) -> [Float] {
        Array(levels[Int((from + 1) * binRate) ..< Int((to - 1) * binRate)])
    }

    private func mean(_ values: [Float]) -> Float { values.reduce(0, +) / Float(values.count) }

    func testQuietLoudAndSilenceReadApart() {
        var noise = Noise()
        // 0–8 s quiet, 8–16 s loud, 16–20 s silent, 20–28 s loud again.
        let samples = quiet(8, noise: &noise) + loud(8, noise: &noise) + silence(4) + loud(8, noise: &noise)
        let levels = WaveLevels.song(meanSquares(samples), rate: binRate).levels
        let quietPart = inside(levels, from: 0, to: 8), loudPart = inside(levels, from: 8, to: 16)
        let silentPart = inside(levels, from: 16, to: 20), loudAgain = inside(levels, from: 20, to: 28)
        print("waveform: quiet \(String(format: "%.2f", mean(quietPart))), loud \(String(format: "%.2f", mean(loudPart))), "
            + "silent \(String(format: "%.2f", silentPart.max() ?? -1)), loud again \(String(format: "%.2f", mean(loudAgain)))")
        XCTAssertEqual(levels.count, 280)
        XCTAssertTrue(silentPart.allSatisfy { $0 == 0 }, "silence draws as a line")
        XCTAssertTrue(quietPart.allSatisfy { $0 >= WaveLevels.floor }, "the quiet part still shows as bars")
        XCTAssertLessThan(mean(quietPart), 0.5)
        XCTAssertGreaterThan(mean(loudPart), 0.8)
        XCTAssertGreaterThan(mean(loudPart) - mean(quietPart), 0.4)
        XCTAssertEqual(mean(loudAgain), mean(loudPart), accuracy: 0.05)
        XCTAssertTrue(levels.allSatisfy { $0 >= 0 && $0 <= 1 })

        // The loudest sample of each bin barely tells the quiet part from the loud one, since the hi-hat peaks almost
        // as high as the compressed chorus.
        let old = peaks(samples)
        let oldGap = mean(inside(old, from: 8, to: 16)) - mean(inside(old, from: 0, to: 8))
        let gap = mean(loudPart) - mean(quietPart)
        print("waveform: the quiet part is \(String(format: "%.2f", gap)) under the loud one, and was \(String(format: "%.2f", oldGap))")
        XCTAssertLessThan(oldGap, 0.2)
        XCTAssertGreaterThan(gap, 4 * oldGap)
    }

    /// A sound that keeps one level draws even bars, instead of its small changes stretched into shapes.
    func testSteadySoundStaysEven() {
        var noise = Noise()
        let samples = (0 ..< rate * 20).map { _ in 0.3 * noise.next() }
        let levels = inside(WaveLevels.song(meanSquares(samples), rate: binRate).levels, from: 0, to: 20)
        let spread = (levels.max() ?? 0) - (levels.min() ?? 0)
        print("waveform: a steady sound spans \(String(format: "%.3f", spread)) of the height")
        XCTAssertLessThan(spread, 0.1)
        XCTAssertGreaterThan(levels.min() ?? 0, 0.8)
    }

    /// An instrument's lane is on the song's scale: lower than the song where it plays under it, still a shape, and
    /// silent where its stem only holds the bleed of the others.
    func testLaneSharesTheSongsScale() {
        var noise = Noise()
        let song = loud(20, noise: &noise)
        // A voice 12 dB under the song for the first 10 seconds, then only bleed 50 dB under it.
        let voice = (0 ..< rate * 20).map { i in
            let t = Float(i) / Float(rate)
            return (t < 10 ? 0.25 : 0.003) * (0.7 + 0.3 * sin(2 * .pi * 0.5 * t)) * sin(2 * .pi * 330 * t)
        }
        let songLevels = WaveLevels.song(meanSquares(song), rate: binRate)
        let lane = WaveLevels.lane(meanSquares(voice), rate: binRate, song: songLevels.scale)
        let singing = inside(lane, from: 0, to: 10), bleed = inside(lane, from: 10, to: 20)
        print("waveform: the voice's lane at \(String(format: "%.2f", mean(singing))) under the song at "
            + "\(String(format: "%.2f", mean(inside(songLevels.levels, from: 0, to: 20))))")
        XCTAssertTrue(bleed.allSatisfy { $0 == 0 }, "the bleed draws as silence")
        XCTAssertGreaterThan(singing.min() ?? 0, 0.2)
        XCTAssertLessThan(singing.max() ?? 1, mean(inside(songLevels.levels, from: 0, to: 20)))
        // The voice swells and fades every two seconds, which its lane shows.
        XCTAssertGreaterThan((singing.max() ?? 0) - (singing.min() ?? 0), 0.05)
    }

    /// The bars of a stereo song of four minutes take one pass over its samples and a sort of its bins, quick enough to
    /// draw as soon as the song is decoded.
    func testFourMinutesOfStereoIsQuick() {
        var noise = Noise()
        let frames = rate * 240
        let left = (0 ..< frames).map { i in 0.3 * noise.next() * (i % (rate * 20) < rate * 10 ? 1 : 0.2) }
        let right = left.reversed() as [Float]
        let start = Date()
        let levels = left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                let squares = WaveLevels.meanSquares([l.baseAddress!, r.baseAddress!], frames: frames, bins: 4000)
                return WaveLevels.song(squares, rate: 4000 / 240).levels
            }
        }
        let seconds = Date().timeIntervalSince(start)
        print("waveform: four minutes of stereo in \(String(format: "%.1f", seconds * 1000)) ms")
        XCTAssertEqual(levels.count, 4000)
        XCTAssertLessThan(seconds, 1)
    }

    /// The Mac sends moments that weren't heard yet, which stay apart and leave the bars around them as they were.
    func testUnheardMomentsStayUnheard() {
        var noise = Noise()
        let squares = meanSquares(quiet(10, noise: &noise) + loud(10, noise: &noise))
        var holed = squares
        for i in 120 ..< 140 { holed[i] = -1 }
        let whole = WaveLevels.loudness(squares, rate: binRate), partial = WaveLevels.loudness(holed, rate: binRate)
        let scale = WaveLevels.Scale(whole)
        let levels = WaveLevels.levels(partial, scale: scale)
        XCTAssertTrue(levels[120 ..< 140].allSatisfy { $0 == -1 })
        XCTAssertEqual(Array(WaveLevels.levels(whole, scale: scale)[0 ..< 100]), Array(levels[0 ..< 100]))
        XCTAssertNil(WaveLevels.Scale([Float](repeating: .nan, count: 10)))
        XCTAssertEqual(WaveLevels.levels([.nan, -120], scale: nil), [-1, 0])
    }
}
