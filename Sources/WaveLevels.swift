import Accelerate
import Foundation

/// The heights of a waveform's bars, worked out so that the parts of a song read apart at a glance: a quiet intro, the
/// verses, louder choruses, a drop, a breakdown and the outro.
///
/// A bar shows how loud the song is around its moment, not its loudest sample. Songs are mastered so loud that their
/// peaks reach the top almost everywhere, which drew one even block. The loudness is the RMS in decibels, mostly over
/// about a second, so that a section reads as one shape, and partly over a tenth of a second, so that the beats still
/// show in a close-up. Plain RMS rather than a perceptual weighting, because the bass is what comes and goes between a
/// drop and a breakdown, and the Mac keeps only plain RMS for songs from other players.
///
/// The decibels are then spread over the bar's height in two parts. One is a straight stretch between the quiet and
/// the loud ends of the song. The other is the share of the song that is quieter than the moment, which spreads a song
/// that is loud throughout, where a chorus is only a few decibels louder than a verse. That second part weighs less for
/// a song whose loudness barely changes, so a steady sound stays even instead of turning noise into shapes.
///
/// The iPhone app and the Mac's HUD draw their waveforms through this file, and the web remote through its copy in
/// remote.js, so all three show the same bars.
enum WaveLevels {
    /// Moments quieter than this draw as silence: a thin line instead of a bar.
    static let silence: Float = -60
    /// The height of the quietest moment that is heard, so that it still shows as a bar.
    static let floor: Float = 0.06
    /// An instrument's lane stretches over more decibels than the song, halfway down to this far under the song's
    /// loud end, so that an instrument quieter than the whole song keeps its shape instead of lying on the floor.
    static let laneRange: Float = 36
    /// In a lane, anything this far under the song's loud end draws as silence: it is the bleed of the other
    /// instruments that separation leaves in a stem.
    static let bleed: Float = 45

    /// Where a song's loudness lies, which its bars and the lanes of its instruments are spread over, so that the
    /// lanes compare with each other and with the song.
    struct Scale: Equatable, Sendable {
        /// The loudness of every moment that is heard, quietest first.
        let sorted: [Float]
        /// The quiet and the loud ends of the song, in decibels.
        let low: Float
        let high: Float
        /// How much of the height comes from the share of the song that is quieter than a moment, from 0 to 0.5.
        let rankWeight: Float

        init?(_ loudness: [Float]) {
            // NaN, for a moment that wasn't heard, is never above the silence.
            let heard = loudness.filter { $0 > WaveLevels.silence }.sorted()
            guard !heard.isEmpty else { return nil }
            func at(_ share: Double) -> Float { heard[min(heard.count - 1, Int(Double(heard.count) * share))] }
            high = at(0.99)
            // A song that is almost one level throughout still gets 12 dB, so that its small changes stay small.
            low = min(at(0.05), high - 12)
            // A song whose middle 80% spans 3 dB or more gets the full half.
            rankWeight = 0.5 * min(1, max(0, (at(0.9) - at(0.1)) / 3))
            sorted = heard
        }

        /// The share of the song's moments that are as loud as `loudness` or quieter.
        func share(_ loudness: Float) -> Float {
            var lower = 0, upper = sorted.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if sorted[middle] <= loudness { lower = middle + 1 } else { upper = middle }
            }
            return Float(lower) / Float(sorted.count)
        }
    }

    /// The mean square of each of `bins` equal parts of the channels, over all of them.
    static func meanSquares(_ channels: [UnsafePointer<Float>], frames: Int, bins: Int) -> [Float] {
        guard frames > 0, bins > 0, !channels.isEmpty else { return [] }
        return (0 ..< bins).map { b in
            let from = frames * b / bins, count = max(1, frames * (b + 1) / bins - from)
            guard from + count <= frames else { return 0 }
            var total: Float = 0
            for channel in channels {
                var value: Float = 0
                vDSP_measqv(channel + from, 1, &value, vDSP_Length(count))
                total += value
            }
            return total / Float(channels.count)
        }
    }

    /// The loudness of each bin in decibels, from the mean square of each, `rate` bins a second: 70% the loudness over
    /// a second around it and 30% over a tenth of a second. A bin with a negative mean square wasn't heard: it comes
    /// out as NaN, and the bins around it are worked out from the ones that were heard. A bin that is silent over its
    /// tenth of a second is silent, even next to a loud second.
    static func loudness(_ meanSquares: [Float], rate: Double) -> [Float] {
        let n = meanSquares.count
        guard n > 0 else { return [] }
        // Running sums of what was heard, so that a mean over any width costs the same.
        var sums = [Double](repeating: 0, count: n + 1), counts = [Int](repeating: 0, count: n + 1)
        for i in 0 ..< n {
            let heard = meanSquares[i] >= 0
            sums[i + 1] = sums[i] + (heard ? Double(meanSquares[i]) : 0)
            counts[i + 1] = counts[i] + (heard ? 1 : 0)
        }
        func decibels(_ i: Int, width: Int) -> Float {
            let from = max(0, i - width / 2), to = min(n, i - width / 2 + width)
            let heard = counts[to] - counts[from]
            guard heard > 0 else { return -120 }
            return Float(10 * log10(max((sums[to] - sums[from]) / Double(heard), 1e-12)))
        }
        let slow = max(1, Int((rate * 1).rounded())), fast = max(1, Int((rate * 0.1).rounded()))
        return (0 ..< n).map { i in
            guard meanSquares[i] >= 0 else { return .nan }
            let short = decibels(i, width: fast)
            return short <= silence ? -120 : 0.7 * decibels(i, width: slow) + 0.3 * short
        }
    }

    /// The height of each bin from 0 to 1, 0 for silence and -1 for a bin that wasn't heard. A lane is an
    /// instrument, or a few played together, on the scale of the song they come from.
    static func levels(_ loudness: [Float], scale: Scale?, lane: Bool = false) -> [Float] {
        guard let scale else { return loudness.map { $0.isNaN ? -1 : 0 } }
        let low = lane ? scale.low + (scale.high - laneRange - scale.low) / 2 : scale.low
        let gate = lane ? max(silence, scale.high - bleed) : silence
        let span = max(0.001, scale.high - low)
        let weight = scale.rankWeight
        return loudness.map { value in
            if value.isNaN { return -1 }
            guard value > gate else { return 0 }
            let straight = min(1, max(0, (value - low) / span))
            return floor + (1 - floor) * ((1 - weight) * straight + weight * scale.share(value))
        }
    }

    /// A song's bars from the mean square of each bin, `rate` bins a second, and the scale that its lanes share.
    static func song(_ meanSquares: [Float], rate: Double) -> (levels: [Float], scale: Scale?) {
        let loudness = loudness(meanSquares, rate: rate)
        let scale = Scale(loudness)
        return (levels(loudness, scale: scale), scale)
    }

    /// An instrument's bars on the scale of its song.
    static func lane(_ meanSquares: [Float], rate: Double, song scale: Scale?) -> [Float] {
        levels(loudness(meanSquares, rate: rate), scale: scale, lane: true)
    }
}
