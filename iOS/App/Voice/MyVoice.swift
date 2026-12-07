import Foundation
import Observation

/// My voice learns the singer's range from the key shifts saved on songs, and suggests a key for each song.
///
/// Each song with a saved shift and a known melody range gives a sample: the melody range moved by the shift. The
/// range is the middle of those samples (the median of their lowest notes and of their highest notes) once there are
/// at least three. The suggestion for a song is the smallest shift that fits its melody range inside that range. It
/// only marks a slice of the ring: nothing changes the key until that slice is tapped.
///
/// Mac songs carry their melody range from the Mac's analysis. iPhone songs get one from their vocals once the
/// instruments are separated, kept here by `Song.memoryKey`.
@MainActor @Observable
final class MyVoice {
    /// The lowest and highest sung notes, as MIDI pitches.
    struct Range: Codable, Equatable, Sendable {
        var low: Double
        var high: Double
    }

    static let samplesNeeded = 3

    /// The singer's range, nil while fewer than three songs are known.
    private(set) var range: Range?
    /// Songs that gave a sample so far.
    private(set) var sampleCount = 0

    /// "A2 to E4", or "1 of 3 songs" while learning.
    var rangeText: String {
        if let range { return "\(Self.noteName(range.low)) to \(Self.noteName(range.high))" }
        return "\(min(sampleCount, Self.samplesNeeded)) of \(Self.samplesNeeded) songs"
    }

    @ObservationIgnored weak var model: AppModel?
    /// Melody ranges of songs by `Song.memoryKey`, saved so that a Mac song keeps its sample when the Mac is away.
    @ObservationIgnored private(set) var melodies: [String: Range] = [:]
    @ObservationIgnored private let url: URL

    init(url: URL = URL.applicationSupportDirectory.appending(path: "melody-ranges.json")) {
        self.url = url
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([String: Range].self, from: data) { melodies = saved }
    }

    // MARK: Hooks

    /// A song started: its melody range is kept when the Mac knows it, and its suggestion is worked out.
    func songChanged(_ song: Song?) {
        if let song, let melody = Self.melody(of: song), melodies[song.memoryKey] != melody { keep(melody, for: song) }
        refresh()
    }

    /// The instruments of the song that plays were separated: an iPhone song's melody range comes from its vocals.
    func stemsReady(for song: Song) {
        guard Self.melody(of: song) == nil, melodies[song.memoryKey] == nil, let engine = model?.player.engine else { return }
        Task {
            guard let found = await engine.melodyRange(), found.high >= found.low else { return }
            keep(Range(low: found.low, high: found.high), for: song)
            refresh()
        }
    }

    /// Works out the range from the saved shifts again, and the suggestion for the song that plays. Called when a
    /// song starts, after a shift is saved and when a melody range arrives.
    func refresh() {
        guard let model else { return }
        var known = melodies
        for song in model.library.allSongs { if let melody = Self.melody(of: song) { known[song.memoryKey] = melody } }
        let samples = Self.samples(memories: model.player.memory.entries, melodies: known)
        sampleCount = samples.count
        range = Self.range(of: samples)
        let suggestion: Int? = if let song = model.player.song, let range, let melody = known[song.memoryKey] ?? Self.melody(of: song) {
            Self.suggestion(for: melody, in: range)
        } else {
            nil
        }
        if model.suggestedShift != suggestion { model.suggestedShift = suggestion }
    }

    private func keep(_ melody: Range, for song: Song) {
        melodies[song.memoryKey] = melody
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(melodies).write(to: url, options: .atomic)
        } catch {}
    }

    // MARK: Math

    static func melody(of song: Song) -> Range? {
        guard let low = song.melodyLow, let high = song.melodyHigh, high >= low else { return nil }
        return Range(low: low, high: high)
    }

    /// One sample for each song with a saved shift and a known melody range: the range moved by the shift. A song
    /// saved without a shift says nothing about the voice, since only its tempo or instruments were changed.
    static func samples(memories: [String: SongMemory], melodies: [String: Range]) -> [Range] {
        memories.sorted { $0.key < $1.key }.compactMap { key, memory in
            guard memory.semitones != 0, let melody = melodies[key] else { return nil }
            return Range(low: melody.low + Double(memory.semitones), high: melody.high + Double(memory.semitones))
        }
    }

    /// The median of the lowest notes and of the highest notes, once there are enough samples.
    static func range(of samples: [Range]) -> Range? {
        guard samples.count >= samplesNeeded else { return nil }
        return Range(low: median(samples.map(\.low)), high: median(samples.map(\.high)))
    }

    /// The shift of the smallest size that puts the melody inside the range, among the shifts of the ring (−6 to +5).
    /// Notes are compared as the nearest semitone, the way they show. Nil when no shift fits: a melody wider than the
    /// range, or one that would need more than half an octave.
    static func suggestion(for melody: Range, in range: Range) -> Int? {
        let lowest = Int(range.low.rounded()) - Int(melody.low.rounded())
        let highest = Int(range.high.rounded()) - Int(melody.high.rounded())
        guard lowest <= highest else { return nil }
        let shift = min(max(0, lowest), highest)
        return (-6 ... 5).contains(shift) ? shift : nil
    }

    /// "A2", "C#4": the note nearest to a MIDI pitch, with middle C as C4.
    static func noteName(_ pitch: Double) -> String {
        let midi = Int(pitch.rounded())
        let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        return names[((midi % 12) + 12) % 12] + String(Int((Double(midi) / 12).rounded(.down)) - 1)
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}
