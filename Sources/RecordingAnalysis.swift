import Accelerate
import AVFoundation
import SoundAnalysis

// What a recording from the microphone sounds like, part by part: the levels and the scores of Apple's sound classifier
// in quarter seconds, the kinds worked out from them (music, speech, noise and silence), and the parts kept for the key
// and for saving. The Mac's microphone recording and the iPhone's recording screen both use it.

/// What a part of a recording from the microphone sounds like, which decides whether its key counts.
enum SoundKind: String, Codable, CaseIterable {
    case music, speech, noise, silence
}

/// How readily each kind is heard, from 0 to 1. A higher Silence takes louder parts as silence, a higher Noise asks
/// the classifier to be surer before a part counts as music, and a higher Speech takes more parts as speech.
struct RecordingSensitivity: Codable, Equatable {
    /// Where each bar starts, and where a double-click on it puts it back.
    static let standard = 0.5

    var silence = standard
    var noise = standard
    var speech = standard

    /// The level under which a part is silent, in dBFS.
    var silenceLevel: Float { Float(-60 + 30 * silence) }
    /// The music score that a part needs to count as music.
    var musicScore: Float { Float(0.3 + 0.5 * noise) }
    /// The speech score that a part needs to count as speech.
    var speechScore: Float { Float(0.8 - 0.6 * speech) }
}

/// A recording from the microphone, in cells of a quarter second: the level of each cell, the scores that Apple's sound
/// classifier gave the window around it, and the parts that a person added to the key or left out of it. The parts
/// used for the key are worked out from these each time, so a change of sensitivity moves them at once.
struct RecordingAnalysis: Codable, Equatable {
    static let cell = 0.25
    /// Music shorter than this is left out, and a gap in music shorter than this is filled.
    static let shortest = 2.0

    var rate: Double
    var levels: [Float] = []
    /// -1 while the classifier hasn't reached the cell yet.
    var music: [Float] = []
    var speech: [Float] = []
    var silence: [Float] = []
    var sensitivity = RecordingSensitivity()
    var edits: [Edit] = []

    /// A part that a click or a drag added to the key or left out of it, applied in order over what was heard.
    struct Edit: Codable, Equatable {
        var start: Double
        var end: Double
        var include: Bool
    }

    struct Segment: Equatable {
        let kind: SoundKind
        let start: Double
        let end: Double
    }

    var duration: Double { Double(levels.count) * Self.cell }

    mutating func addCell(level: Float) {
        levels.append(level)
        music.append(-1)
        speech.append(-1)
        silence.append(-1)
    }

    /// Scores for the cells whose middles fall between `start` and `end`, in seconds.
    mutating func score(from start: Double, to end: Double, music m: Float, speech s: Float, silence q: Float) {
        guard !levels.isEmpty else { return }
        let first = max(0, Int((start / Self.cell).rounded(.down)))
        let last = min(levels.count - 1, Int((end / Self.cell).rounded(.up)) - 1)
        guard first <= last else { return }
        for i in first ... last {
            music[i] = m
            speech[i] = s
            silence[i] = q
        }
    }

    func kind(at i: Int) -> SoundKind {
        if levels[i] < sensitivity.silenceLevel || silence[i] > 0.6 { return .silence }
        let m = music[i], s = speech[i]
        if m < 0 { return .noise }
        let speaking = s >= sensitivity.speechScore && s > m
        if m >= sensitivity.musicScore, !speaking { return .music }
        return speaking ? .speech : .noise
    }

    func kinds() -> [SoundKind] { levels.indices.map(kind(at:)) }

    /// The cells used for the key: music, with its short gaps filled and its short bits left out, then the edits.
    func included() -> [Bool] {
        let count = levels.count
        var keep = kinds().map { $0 == .music }
        let short = Int(Self.shortest / Self.cell)
        // Gaps first, so two parts of a song with a breath between them stay one part.
        var i = 0
        while i < count {
            guard !keep[i] else { i += 1; continue }
            var j = i
            while j < count, !keep[j] { j += 1 }
            if i > 0, j < count, j - i < short { for k in i ..< j { keep[k] = true } }
            i = j
        }
        i = 0
        while i < count {
            guard keep[i] else { i += 1; continue }
            var j = i
            while j < count, keep[j] { j += 1 }
            if j - i < short { for k in i ..< j { keep[k] = false } }
            i = j
        }
        for edit in edits {
            let first = max(0, Int((edit.start / Self.cell).rounded()))
            let last = min(count, Int((edit.end / Self.cell).rounded()))
            if first < last { for k in first ..< last { keep[k] = edit.include } }
        }
        return keep
    }

    /// The run of cells left out of the key around `time`, nil when that cell is used for the key.
    func leftOut(at time: Double) -> ClosedRange<Double>? {
        let keep = included()
        let i = Int(time / Self.cell)
        guard keep.indices.contains(i), !keep[i] else { return nil }
        var from = i, to = i + 1
        while from > 0, !keep[from - 1] { from -= 1 }
        while to < keep.count, !keep[to] { to += 1 }
        return Double(from) * Self.cell ... Double(to) * Self.cell
    }

    /// The parts used for the key, in seconds.
    func regions() -> [ClosedRange<Double>] {
        runs(of: included()).filter(\.value).map { Double($0.start) * Self.cell ... Double($0.end) * Self.cell }
    }

    /// Runs of cells of one kind, for drawing.
    func segments() -> [Segment] {
        runs(of: kinds()).map { Segment(kind: $0.value, start: Double($0.start) * Self.cell, end: Double($0.end) * Self.cell) }
    }

    private func runs<T: Equatable>(of values: [T]) -> [(value: T, start: Int, end: Int)] {
        var result: [(value: T, start: Int, end: Int)] = []
        var i = 0
        while i < values.count {
            var j = i
            while j < values.count, values[j] == values[i] { j += 1 }
            result.append((values[i], i, j))
            i = j
        }
        return result
    }

    /// The pieces that a click changes, in order: each part used for the key, and each run of one kind left out of it.
    struct Piece: Equatable {
        let range: ClosedRange<Double>
        /// Music used for the key, or the kind of a part left out of it.
        let kind: SoundKind
        let included: Bool
    }

    func pieces() -> [Piece] {
        let keep = included(), kinds = kinds()
        let keys: [Int] = keep.indices.map { keep[$0] ? -1 : SoundKind.allCases.firstIndex(of: kinds[$0])! }
        return runs(of: keys).map { run in
            Piece(range: Double(run.start) * Self.cell ... Double(run.end) * Self.cell,
                  kind: run.value < 0 ? .music : SoundKind.allCases[run.value], included: run.value < 0)
        }
    }

    func piece(at time: Double) -> Piece? { pieces().first { $0.range.lowerBound <= time && time < $0.range.upperBound } }

    /// A click on the line under the waveform, or an Option-click on the waveform: a part used for the key is left
    /// out, and a run of one kind left out of it is added.
    mutating func toggle(at time: Double) {
        guard let piece = piece(at: time) else { return }
        add(Edit(start: piece.range.lowerBound, end: piece.range.upperBound, include: !piece.included))
    }

    /// Adds an edit over the ones that it covers whole, which no longer change anything. A part toggled back to what
    /// was heard leaves no edit, so a later change of sensitivity still moves it.
    mutating func add(_ edit: Edit) {
        edits.removeAll { edit.start <= $0.start && $0.end <= edit.end }
        let first = max(0, Int((edit.start / Self.cell).rounded())), last = min(levels.count, Int((edit.end / Self.cell).rounded()))
        guard first < last else { return }
        let keep = included()
        if keep[first ..< last].allSatisfy({ $0 == edit.include }) { return }
        edits.append(edit)
    }

    /// A drag of an edge of a part used for the key, from `old` to `new`.
    mutating func moveEdge(of region: ClosedRange<Double>, start: Bool, to new: Double) {
        let new = min(duration, max(0, new))
        if start {
            let edge = min(new, region.upperBound - Self.cell)
            add(edge < region.lowerBound ? Edit(start: edge, end: region.lowerBound, include: true)
                : Edit(start: region.lowerBound, end: edge, include: false))
        } else {
            let edge = max(new, region.lowerBound + Self.cell)
            add(edge > region.upperBound ? Edit(start: region.upperBound, end: edge, include: true)
                : Edit(start: edge, end: region.upperBound, include: false))
        }
    }

    /// The classifier's labels that count as music or as speech.
    static let musicLabels: Set<String> = [
        "music", "singing", "choir_singing", "rapping", "humming", "whistling", "yodeling", "orchestra", "accordion", "acoustic_guitar",
        "bagpipes", "banjo", "bass_drum", "bass_guitar", "bassoon", "bowed_string_instrument", "brass_instrument", "cello", "clarinet",
        "cowbell", "cymbal", "didgeridoo", "disc_scratching", "double_bass", "drum", "drum_kit", "electric_guitar", "electric_piano",
        "electronic_organ", "flute", "french_horn", "glockenspiel", "gong", "guitar", "guitar_strum", "guitar_tapping", "hammond_organ",
        "harmonica", "harp", "harpsichord", "hi_hat", "keyboard_musical", "mallet_percussion", "mandolin", "marimba_xylophone", "oboe",
        "organ", "percussion", "piano", "plucked_string_instrument", "rattle_instrument", "saxophone", "shofar", "singing_bowl", "sitar",
        "snare_drum", "steel_guitar_slide_guitar", "steelpan", "synthesizer", "tabla", "tambourine", "theremin", "timpani", "trombone",
        "trumpet", "ukulele", "vibraphone", "violin_fiddle", "wind_instrument", "zither",
    ]
    static let speechLabels: Set<String> = [
        "speech", "whispering", "chatter", "babble", "shout", "yell", "laughter", "giggling", "chuckle_chortle", "belly_laugh", "snicker",
        "children_shouting",
    ]

    /// The scores of one window of the classifier: the surest label of each group.
    static func scores(_ result: SNClassificationResult) -> (music: Float, speech: Float, silence: Float) {
        var music: Float = 0, speech: Float = 0, silence: Float = 0
        for item in result.classifications {
            let confidence = Float(item.confidence)
            if musicLabels.contains(item.identifier) { music = max(music, confidence) }
            else if speechLabels.contains(item.identifier) { speech = max(speech, confidence) }
            else if item.identifier == "silence" { silence = confidence }
        }
        return (music, speech, silence)
    }

    static func level(_ squares: Float, count: Int) -> Float {
        guard count > 0 else { return -100 }
        return max(-100, 10 * log10(max(squares / Float(count), 1e-10)))
    }
}

/// The classifier's results for a window, handed to a closure on the thread that analyses.
final class ClassifierObserver: NSObject, SNResultsObserving {
    let handle: (SNClassificationResult) -> Void
    init(_ handle: @escaping (SNClassificationResult) -> Void) { self.handle = handle }

    func request(_: SNRequest, didProduce result: SNResult) {
        if let result = result as? SNClassificationResult { handle(result) }
    }
}

extension RecordingAnalysis {
    /// The classifier hears windows this long, half of each new.
    static let window = 1.5

    /// The levels and the classifier's scores of a whole song file, keeping the sensitivity and the edits of `old`.
    static func analyze(_ url: URL, keeping old: RecordingAnalysis?) -> RecordingAnalysis? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        var analysis = RecordingAnalysis(rate: rate)
        if let old {
            analysis.sensitivity = old.sensitivity
            analysis.edits = old.edits
        }
        let cellFrames = AVAudioFrameCount(rate * RecordingAnalysis.cell)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: cellFrames) else { return nil }
        while (try? file.read(into: buffer, frameCount: cellFrames)) != nil, buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] {
            var squares: Float = 0
            vDSP_svesq(channel, 1, &squares, vDSP_Length(buffer.frameLength))
            analysis.addCell(level: RecordingAnalysis.level(squares, count: Int(buffer.frameLength)))
        }
        guard let analyzer = try? SNAudioFileAnalyzer(url: url), let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return analysis }
        request.windowDuration = CMTime(seconds: window, preferredTimescale: 1000)
        request.overlapFactor = 0.5
        let observer = ClassifierObserver { result in
            let scores = RecordingAnalysis.scores(result)
            let start = result.timeRange.start.seconds, length = result.timeRange.duration.seconds
            analysis.score(from: start + length / 4, to: start + length * 3 / 4, music: scores.music, speech: scores.speech, silence: scores.silence)
        }
        guard (try? analyzer.add(request, withObserver: observer)) != nil else { return analysis }
        analyzer.analyze()
        return analysis
    }
}
