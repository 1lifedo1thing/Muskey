import Foundation

/// My voice's range, learned from the key shifts saved on songs whose melody range is known. Each such song gives one
/// sample, its melody range moved by its shift, and the range is the median of the samples once there are three.
enum VoiceRange: Equatable {
    case learning(songs: Int)
    case range(low: Int, high: Int)

    static let needed = 3

    @MainActor
    static func compute(songs: [Song], memory: SongMemoryStore) -> VoiceRange {
        var lows: [Double] = []
        var highs: [Double] = []
        var seen: Set<String> = []
        for song in songs {
            // A Mac song kept on the iPhone and its copy share one memory, so they count once.
            guard seen.insert(song.memoryKey).inserted,
                  let low = song.melodyLow, let high = song.melodyHigh,
                  let shift = memory[song]?.semitones, shift != 0 else { continue }
            lows.append(low + Double(shift))
            highs.append(high + Double(shift))
        }
        guard lows.count >= needed else { return .learning(songs: lows.count) }
        return .range(low: Int(median(lows).rounded()), high: Int(median(highs).rounded()))
    }

    /// "A2 to E4", or "1 of 3 songs" while it learns.
    var text: String {
        switch self {
        case let .learning(songs): "\(songs) of \(Self.needed) songs"
        case let .range(low, high): "\(Self.noteName(low)) to \(Self.noteName(high))"
        }
    }

    /// A MIDI note as a name and an octave, with middle C as C4.
    static func noteName(_ midi: Int) -> String {
        let names = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
        return names[((midi % 12) + 12) % 12] + "\(Int((Double(midi) / 12).rounded(.down)) - 1)"
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
