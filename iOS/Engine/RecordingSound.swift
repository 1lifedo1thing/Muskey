import Foundation

// The sound kinds of the recording screen, put together from the clips. Each clip file has its analysis beside it
// (<clip>.json): the level and the classifier's scores of each quarter second of the file, as RecordingHearing.swift
// hears it. A lane's analysis is made from the clips that play in it, in the recording's time, with the lane's edits and
// the recording's sensitivity, and the shared model (Sources/RecordingAnalysis.swift) works out the kinds and the parts
// that the lane keeps from it, as on the Mac.

enum StudioSound {
    /// The fades where Save joins two kept parts, and where it mutes a part that a lane leaves out.
    static let fade = 0.015

    /// The analysis saved beside a clip file.
    static func url(_ clipFile: URL) -> URL { clipFile.deletingPathExtension().appendingPathExtension("json") }

    static func load(_ clipFile: URL) -> RecordingAnalysis? {
        guard let data = try? Data(contentsOf: url(clipFile)) else { return nil }
        return try? JSONDecoder().decode(RecordingAnalysis.self, from: data)
    }

    static func save(_ analysis: RecordingAnalysis, for clipFile: URL) {
        guard let data = try? JSONEncoder().encode(analysis) else { return }
        try? data.write(to: url(clipFile), options: .atomic)
    }

    /// The analysis saved beside a clip, nil when it is missing or has fewer quarter seconds than the clip's samples:
    /// it is saved every five seconds while recording, so a crash leaves it behind them.
    static func saved(for clipFile: URL, rate: Double) -> RecordingAnalysis? {
        guard let analysis = load(clipFile) else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: clipFile.path)[.size] as? Int) ?? 0
        let full = Int(Double(size / 4) / (rate * RecordingAnalysis.cell))
        return analysis.levels.count >= full ? analysis : nil
    }

    /// The quarter seconds of a recording `seconds` long. The last one counts when its middle is inside the recording.
    static func cells(_ seconds: Double) -> Int { max(0, Int((seconds / RecordingAnalysis.cell).rounded())) }

    /// A lane's analysis in the recording's time. Each quarter second takes the level and the scores of the clip that
    /// plays at its middle, and is silent where the lane has no audio. A clip that wasn't heard that far yet leaves the
    /// quarter second unscored (a music score of −1). `pieces` are sorted, as `ProjectState.pieces(of:)` gives them.
    static func lane(_ pieces: [LanePiece], rate: Double, cells: Int, sensitivity: RecordingSensitivity, edits: [RecordingAnalysis.Edit],
                     sound: (String) -> RecordingAnalysis?) -> RecordingAnalysis {
        var out = RecordingAnalysis(rate: rate)
        out.sensitivity = sensitivity
        out.edits = edits
        out.levels.reserveCapacity(cells)
        out.music.reserveCapacity(cells)
        out.speech.reserveCapacity(cells)
        out.silence.reserveCapacity(cells)
        let cellFrames = rate * RecordingAnalysis.cell
        var heard: [String: RecordingAnalysis?] = [:]
        var p = 0
        for k in 0 ..< cells {
            let middle = Int64(((Double(k) + 0.5) * cellFrames).rounded(.down))
            while p < pieces.count, pieces[p].end <= middle { p += 1 }
            guard p < pieces.count, pieces[p].start <= middle else {
                out.levels.append(-100)
                out.music.append(0)
                out.speech.append(0)
                out.silence.append(1)
                continue
            }
            let piece = pieces[p]
            if heard[piece.file] == nil { heard[piece.file] = .some(sound(piece.file)) }
            let i = Int(Double(middle - piece.start + piece.offset) / cellFrames)
            if let analysis = heard[piece.file] ?? nil, i < analysis.levels.count {
                out.levels.append(analysis.levels[i])
                out.music.append(analysis.music[i])
                out.speech.append(analysis.speech[i])
                out.silence.append(analysis.silence[i])
            } else {
                out.levels.append(-100)
                out.music.append(-1)
                out.speech.append(-1)
                out.silence.append(-1)
            }
        }
        return out
    }

    /// What Save keeps: the time where any lane keeps a part, inside `bounds`, sorted and merged.
    static func kept(_ lanes: [RecordingAnalysis], in bounds: ClosedRange<Double>) -> [ClosedRange<Double>] {
        merge(lanes.flatMap { $0.regions() }).compactMap { range in
            let lower = max(range.lowerBound, bounds.lowerBound), upper = min(range.upperBound, bounds.upperBound)
            return upper - lower > 1e-9 ? lower ... upper : nil
        }
    }

    /// Ranges that overlap or touch, as one.
    static func merge(_ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, range.lowerBound <= last.upperBound + 1e-9 {
                out[out.count - 1] = last.lowerBound ... max(last.upperBound, range.upperBound)
            } else {
                out.append(range)
            }
        }
        return out
    }

    /// The edits without what they say about `range`, where new audio was recorded: a part that was kept or left out
    /// there was a choice about the audio that it replaced.
    static func cutting(_ edits: [RecordingAnalysis.Edit], _ range: ClosedRange<Double>) -> [RecordingAnalysis.Edit] {
        edits.flatMap { edit -> [RecordingAnalysis.Edit] in
            guard edit.start < range.upperBound, edit.end > range.lowerBound else { return [edit] }
            var parts: [RecordingAnalysis.Edit] = []
            if edit.start < range.lowerBound { parts.append(.init(start: edit.start, end: range.lowerBound, include: edit.include)) }
            if edit.end > range.upperBound { parts.append(.init(start: range.upperBound, end: edit.end, include: edit.include)) }
            return parts
        }
    }
}

/// The frames that Save writes: the kept parts one after the other, and for each lane the frames inside them that the
/// lane leaves out, which are muted.
struct StudioCut: Equatable, Sendable {
    var parts: [Range<Int64>]
    /// One list for each lane, in the order of the lanes, sorted.
    var mutes: [[Range<Int64>]]

    var frames: Int64 { parts.reduce(0) { $0 + Int64($1.count) } }

    /// Everything in `range`, with nothing muted.
    static func whole(_ range: Range<Int64>) -> StudioCut { StudioCut(parts: range.isEmpty ? [] : [range], mutes: []) }

    /// The kept parts, with the parts that each lane keeps (`lanes`, in the order of the lanes) muting the rest of it.
    init(kept: [ClosedRange<Double>], lanes: [[ClosedRange<Double>]], rate: Double) {
        let frame = { (seconds: Double) in Int64((max(0, seconds) * rate).rounded()) }
        let parts = kept.map { frame($0.lowerBound) ..< frame($0.upperBound) }.filter { !$0.isEmpty }
        self.parts = parts
        mutes = lanes.map { regions in
            let keeps = regions.map { frame($0.lowerBound) ..< frame($0.upperBound) }.filter { !$0.isEmpty }
            return parts.flatMap { Self.subtract(keeps, from: $0) }
        }
    }

    init(parts: [Range<Int64>], mutes: [[Range<Int64>]]) {
        self.parts = parts
        self.mutes = mutes
    }

    /// What is left of `range` without `holes`, which are sorted.
    static func subtract(_ holes: [Range<Int64>], from range: Range<Int64>) -> [Range<Int64>] {
        var out: [Range<Int64>] = []
        var from = range.lowerBound
        for hole in holes where hole.upperBound > from && hole.lowerBound < range.upperBound {
            if hole.lowerBound > from { out.append(from ..< hole.lowerBound) }
            from = max(from, hole.upperBound)
        }
        if from < range.upperBound { out.append(from ..< range.upperBound) }
        return out
    }
}
