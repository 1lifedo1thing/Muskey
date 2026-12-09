import SwiftUI
import UIKit

/// The kinds of sound that a recording is sorted into, as the Mac shows them: their names, their icons and their
/// colours (honey for music, lime green for speech, red for noise and a calm blue for silence).
extension SoundKind {
    var title: String {
        switch self {
        case .music: "Music"
        case .speech: "Speech"
        case .noise: "Noise"
        case .silence: "Silence"
        }
    }

    var symbol: String {
        switch self {
        case .music: "music.note"
        case .speech: "text.bubble.fill"
        case .noise: "aqi.medium"
        case .silence: "speaker.slash.fill"
        }
    }

    /// The colour in light and dark mode, the same as the Mac's.
    var color: Color {
        switch self {
        case .music: Color(Theme.honey)
        case .speech: Self.speechColor
        case .noise: Self.noiseColor
        case .silence: Self.silenceColor
        }
    }

    /// The dark mode colour, for the field, which is dark in both modes.
    var onVinyl: Color {
        switch self {
        case .music: Color(Theme.honey)
        case .speech: Color(Self.speechDark)
        case .noise: Color(Self.noiseDark)
        case .silence: Color(Self.silenceDark)
        }
    }

    private static let speechDark = UIColor(red: 0.62, green: 0.88, blue: 0.3, alpha: 1)
    private static let noiseDark = UIColor(red: 1, green: 0.42, blue: 0.38, alpha: 1)
    private static let silenceDark = UIColor(red: 0.5, green: 0.7, blue: 0.95, alpha: 1)
    private static let speechColor = Theme.dynamic(light: UIColor(red: 0.45, green: 0.72, blue: 0.12, alpha: 1), dark: speechDark)
    private static let noiseColor = Theme.dynamic(light: UIColor(red: 0.9, green: 0.27, blue: 0.24, alpha: 1), dark: noiseDark)
    private static let silenceColor = Theme.dynamic(light: UIColor(red: 0.35, green: 0.56, blue: 0.82, alpha: 1), dark: silenceDark)
}

/// What a row of a waveform draws of the kinds: the kind of each quarter second of one lane, or of the loudest lane
/// at that time for the mix, which quarter seconds the classifier hasn't reached yet, and the parts kept.
struct KindRow {
    private struct Source {
        let levels: [Float]
        let kinds: [SoundKind]
        /// Not reached by the classifier yet, and not quiet enough to be silence by its level alone.
        let waiting: [Bool]
    }

    private let sources: [Source]
    /// The parts kept, drawn on a faint honey background with an edge at each end.
    let regions: [ClosedRange<TimeInterval>]

    init(_ analyses: [RecordingAnalysis], regions: [ClosedRange<TimeInterval>]) {
        sources = analyses.map { analysis in
            let kinds = analysis.kinds()
            return Source(levels: analysis.levels, kinds: kinds,
                          waiting: kinds.indices.map { analysis.music[$0] < 0 && kinds[$0] != .silence })
        }
        self.regions = regions
    }

    /// The kind of the loudest quarter second from `from` to `to`, as the Mac's strip picks it for a bar. Nil for a
    /// time that the classifier hasn't reached yet or that no lane has reached.
    func kind(from: TimeInterval, to: TimeInterval) -> SoundKind? {
        let first = max(0, Int(from / RecordingAnalysis.cell))
        let last = max(first + 1, Int((to / RecordingAnalysis.cell).rounded(.up)))
        var best: (level: Float, kind: SoundKind?)?
        for source in sources where first < source.levels.count {
            var loudest = first
            for i in first ..< min(last, source.levels.count) where source.levels[i] > source.levels[loudest] { loudest = i }
            if best == nil || source.levels[loudest] > best!.level {
                best = (source.levels[loudest], source.waiting[loudest] ? nil : source.kinds[loudest])
            }
        }
        return best?.kind
    }
}

/// The part under the finger on the dock's waveform, drawn over a row: the part that a tap changes, outlined in honey
/// when the tap would keep it and dashed in red when it would leave it out, as the Mac's pointer shows it, and the edge
/// of a kept part that a slide moves.
struct WaveMarks {
    var outline: (row: Int, range: ClosedRange<TimeInterval>, keeps: Bool)?
    var edge: (row: Int, time: TimeInterval)?
}

extension RecordingAnalysis {
    /// The part at `time` for VoiceOver and the tests: "Music, kept, 0:34 to 1:28" or "Speech, left out, 0:57 to 1:00".
    /// The kind is the one heard at that time, since a kept part can hold speech that was kept by a tap.
    func partDescription(at time: TimeInterval) -> String? {
        guard let piece = piece(at: time) else { return nil }
        let cell = min(levels.count - 1, max(0, Int(time / Self.cell)))
        return "\(kind(at: cell).title), \(piece.included ? "kept" : "left out"), "
            + "\(timeText(piece.range.lowerBound)) to \(timeText(piece.range.upperBound))"
    }
}
