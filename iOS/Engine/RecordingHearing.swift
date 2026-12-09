import Accelerate
import AVFoundation
import Foundation
import SoundAnalysis

// How the recording screen hears the microphone: Apple's sound classifier on a queue of its own, fed by the input
// pipeline. It hears the microphone all the time that the screen is up, for the kind heard now, and each clip as it
// records, for the kinds of the lanes, in quarter seconds as the Mac's microphone recording does (MicRecorder in
// Sources/MicRecording.swift).

/// Scores a stream of samples in windows of `RecordingAnalysis.window` seconds, half of each new, as the Mac asks
/// Apple's sound classifier for them. Tests can score the windows themselves.
final class WindowScorer {
    typealias Scores = (music: Float, speech: Float, silence: Float)

    struct Window {
        /// Seconds from the first sample.
        var start: Double
        var length: Double
        var scores: Scores
    }

    enum Source {
        case classifier
        /// Scores worked out from the samples of each window, in place of the classifier.
        case fake(@Sendable (UnsafeBufferPointer<Float>) -> Scores)
        /// Nothing is scored, and every quarter second stays unscored.
        case none
    }

    /// Set by tests. Without it, the recording screen uses the classifier and the manual output of tests uses nothing.
    nonisolated(unsafe) static var override: Source?

    let rate: Double
    private var analyzer: SNAudioStreamAnalyzer?
    private var observer: ClassifierObserver?
    private var format: AVAudioFormat?
    private let lock = NSLock()
    private var results: [Window] = []
    private var fake: (@Sendable (UnsafeBufferPointer<Float>) -> Scores)?
    private var pending: [Float] = []
    private var pendingStart: Int64 = 0
    private var frames: Int64 = 0

    init(rate: Double, source: Source) {
        self.rate = rate
        switch source {
        case .none:
            break
        case let .fake(score):
            fake = score
        case .classifier:
            guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
                  let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return }
            request.windowDuration = CMTime(seconds: RecordingAnalysis.window, preferredTimescale: 1000)
            request.overlapFactor = 0.5
            let stream = SNAudioStreamAnalyzer(format: format)
            let observer = ClassifierObserver { [weak self] result in
                let window = Window(start: result.timeRange.start.seconds, length: result.timeRange.duration.seconds,
                                    scores: RecordingAnalysis.scores(result))
                self?.lock.withLock { self?.results.append(window) }
            }
            guard (try? stream.add(request, withObserver: observer)) != nil else { return }
            self.format = format
            analyzer = stream
            self.observer = observer
        }
    }

    /// The windows that these samples completed. The classifier answers from inside `analyze`, on this thread; an
    /// answer that came on another thread is handed over at the next call.
    func feed(_ samples: UnsafeBufferPointer<Float>) -> [Window] {
        guard let base = samples.baseAddress, !samples.isEmpty else { return [] }
        let start = frames
        frames += Int64(samples.count)
        if let fake { return windows(samples, fake) }
        guard let analyzer, let format, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { return [] }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        buffer.floatChannelData![0].update(from: base, count: samples.count)
        analyzer.analyze(buffer, atAudioFramePosition: start)
        return taken()
    }

    /// The windows that the end of the stream completed.
    func finish() -> [Window] {
        analyzer?.completeAnalysis()
        return taken()
    }

    private func taken() -> [Window] {
        lock.withLock {
            defer { results = [] }
            return results
        }
    }

    /// The made-up scores of tests, over windows placed as the classifier places them.
    private func windows(_ samples: UnsafeBufferPointer<Float>, _ score: (UnsafeBufferPointer<Float>) -> Scores) -> [Window] {
        let length = Int((RecordingAnalysis.window * rate).rounded()), hop = length / 2
        pending.append(contentsOf: samples)
        var out: [Window] = []
        while pending.count >= length {
            let scores = pending.withUnsafeBufferPointer { score(UnsafeBufferPointer(rebasing: $0[0 ..< length])) }
            out.append(Window(start: Double(pendingStart) / rate, length: Double(length) / rate, scores: scores))
            pending.removeFirst(hop)
            pendingStart += Int64(hop)
        }
        return out
    }
}

/// One clip as the classifier hears it while it records, in the clip file's time: the level of each quarter second and
/// the scores of the window around it, as the Mac's microphone recording works them out. The parts heard as music go to
/// the key and tempo as they come.
final class ClipSound {
    /// While recording, the analysis is saved this often, in seconds of the clip.
    static let saveEvery = 5.0

    let rate: Double
    /// The clip file, beside which the analysis is saved. Nil keeps it in memory.
    let file: URL?
    private(set) var analysis: RecordingAnalysis
    private let scorer: WindowScorer
    private let listener: StudioListener?
    private let cellFrames: Int
    private var cellSquares: Float = 0
    private var cellCount = 0
    private var frames: Int64 = 0
    private var savedAt: Int64 = 0
    /// The last seconds of samples, from frame `ringStart`, for the music in them.
    private var ring: [Float] = []
    private var ringStart: Int64 = 0
    private var musicUntil: Int64 = 0

    init(rate: Double, file: URL?, source: WindowScorer.Source, listener: StudioListener?) {
        self.rate = rate
        self.file = file
        self.listener = listener
        analysis = RecordingAnalysis(rate: rate)
        scorer = WindowScorer(rate: rate, source: source)
        cellFrames = Int(rate * RecordingAnalysis.cell)
    }

    /// Returns whether the analysis changed: a quarter second was completed, or a window was scored.
    @discardableResult
    func take(_ samples: UnsafeBufferPointer<Float>, sensitivity: RecordingSensitivity) -> Bool {
        guard let base = samples.baseAddress, !samples.isEmpty else { return false }
        analysis.sensitivity = sensitivity
        var changed = false
        var i = 0
        while i < samples.count {
            let n = min(cellFrames - cellCount, samples.count - i)
            var squares: Float = 0
            vDSP_svesq(base + i, 1, &squares, vDSP_Length(n))
            cellSquares += squares
            cellCount += n
            i += n
            if cellCount == cellFrames {
                analysis.addCell(level: RecordingAnalysis.level(cellSquares, count: cellCount))
                cellSquares = 0
                cellCount = 0
                changed = true
            }
        }
        if listener != nil {
            ring.append(contentsOf: samples)
            let keep = Int(rate * 12)
            // Trimmed a second at a time, since moving twelve seconds of samples for every buffer adds up.
            if ring.count > keep + Int(rate) {
                ringStart += Int64(ring.count - keep)
                ring.removeFirst(ring.count - keep)
            }
        }
        let windows = scorer.feed(samples)
        frames += Int64(samples.count)
        for window in windows { classified(window) }
        if let file, Double(frames - savedAt) >= Self.saveEvery * rate {
            StudioSound.save(analysis, for: file)
            savedAt = frames
        }
        return changed || !windows.isEmpty
    }

    /// The analysis once the clip has ended, with the last part of a quarter second when it is long enough, saved.
    func finish() -> RecordingAnalysis {
        for window in scorer.finish() { classified(window) }
        if cellCount > cellFrames / 4 {
            analysis.addCell(level: RecordingAnalysis.level(cellSquares, count: cellCount))
            cellSquares = 0
            cellCount = 0
        }
        if let file { StudioSound.save(analysis, for: file) }
        return analysis
    }

    /// Hears a clip file again from its samples and saves what was heard beside it: for a clip whose analysis is
    /// missing, or behind its samples after a crash.
    static func hear(_ clipFile: URL, rate: Double, source: WindowScorer.Source) -> RecordingAnalysis {
        let sound = ClipSound(rate: rate, file: nil, source: source, listener: nil)
        if let data = ClipData(url: clipFile), let samples = data.samples {
            let step = Int64(rate)
            var i: Int64 = 0
            while i < data.frames {
                let n = Int(min(step, data.frames - i))
                sound.take(UnsafeBufferPointer(start: samples + Int(i), count: n), sensitivity: RecordingSensitivity())
                i += Int64(n)
            }
        }
        let analysis = sound.finish()
        StudioSound.save(analysis, for: clipFile)
        return analysis
    }

    /// The scores of a window, and its music for the key, as the Mac's recorder takes them.
    private func classified(_ window: WindowScorer.Window) {
        // The middle half of each window, since the next window starts halfway through it.
        let from = window.start + window.length / 4, to = window.start + window.length * 3 / 4
        analysis.score(from: from, to: to, music: window.scores.music, speech: window.scores.speech, silence: window.scores.silence)
        guard let listener else { return }
        let first = max(0, Int((from / RecordingAnalysis.cell).rounded(.down)))
        guard first < analysis.levels.count, analysis.kind(at: first) == .music else { return }
        let lower = max(Int64(from * rate), musicUntil, ringStart)
        let upper = min(Int64(to * rate), ringStart + Int64(ring.count))
        guard upper > lower else { return }
        listener.music(Array(ring[Int(lower - ringStart) ..< Int(upper - ringStart)]))
        musicUntil = upper
    }
}

/// The recording screen's classifier, on a queue of its own (inline for tests' manual output). The main actor reads
/// what it heard through a lock, and is told when there is news.
final class StudioClassifier: @unchecked Sendable {
    /// The microphone's newest scored quarter second.
    struct Heard: Equatable, Sendable {
        var level: Float
        var music: Float
        var speech: Float
        var silence: Float
    }

    let rate: Double
    let source: WindowScorer.Source
    /// Called with the microphone's newest scored quarter second, on the classifier's queue.
    var onHeard: @Sendable (Heard) -> Void = { _ in }
    /// Called on the classifier's queue when a clip's analysis is finished, to be taken with `takeFinished()`.
    var onFinished: @Sendable () -> Void = {}

    private let queue: DispatchQueue?
    private let lock = NSLock()
    private var _sensitivity = RecordingSensitivity()
    /// Clips being heard, and finished ones that the main actor hasn't taken yet.
    private var _clips: [String: RecordingAnalysis] = [:]
    private var _finished: [String: RecordingAnalysis] = [:]
    private var _version = 0

    // On the queue.
    private var clips: [String: ClipSound] = [:]
    private var micScorer: WindowScorer?
    /// The levels of the microphone's last quarter seconds, by their number modulo the count.
    private var micLevels = [Float](repeating: -100, count: 64)
    private var micCells = 0
    private var micSquares: Float = 0
    private var micCount = 0

    init(rate: Double, source: WindowScorer.Source, queue: DispatchQueue?) {
        self.rate = rate
        self.source = source
        self.queue = queue
    }

    var sensitivity: RecordingSensitivity {
        get { lock.withLock { _sensitivity } }
        set { lock.withLock { _sensitivity = newValue } }
    }

    /// Changes whenever the analysis of a clip being heard does.
    var version: Int { lock.withLock { _version } }

    /// The analysis of a clip file that is being heard, or that was finished and not taken yet.
    func analysis(of file: String) -> RecordingAnalysis? { lock.withLock { _clips[file] } }

    /// The analyses of the clips that were finished since the last call.
    func takeFinished() -> [String: RecordingAnalysis] {
        lock.withLock {
            let finished = _finished
            _finished = [:]
            for file in finished.keys { _clips[file] = nil }
            return finished
        }
    }

    /// Waits until everything given to the classifier so far was heard.
    func settle() async {
        guard let queue else { return }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in queue.async { done.resume() } }
    }

    // MARK: From the input pipeline's queue

    /// The microphone, all the time that the screen is up.
    func hear(_ samples: UnsafeBufferPointer<Float>) {
        run(samples) { [self] in hearMicrophone($0) }
    }

    /// A clip file that starts recording. What the clip hears as music goes to `listener`.
    func startClip(_ url: URL, listener: StudioListener?) {
        let source = source, rate = rate
        let start = { [self] in
            clips[url.lastPathComponent] = ClipSound(rate: rate, file: url, source: source, listener: listener)
            publish(url.lastPathComponent, RecordingAnalysis(rate: rate))
        }
        if let queue { queue.async(execute: start) } else { start() }
    }

    /// Samples written to a clip file.
    func takeClip(_ file: String, _ samples: UnsafeBufferPointer<Float>) {
        run(samples) { [self] samples in
            guard let sound = clips[file], sound.take(samples, sensitivity: sensitivity) else { return }
            publish(file, sound.analysis)
        }
    }

    /// A clip file that stopped recording.
    func finishClip(_ file: String) {
        let finish = { [self] in
            guard let sound = clips.removeValue(forKey: file) else { return }
            let analysis = sound.finish()
            lock.withLock {
                _clips[file] = analysis
                _finished[file] = analysis
                _version += 1
            }
            onFinished()
        }
        if let queue { queue.async(execute: finish) } else { finish() }
    }

    // MARK: On the queue

    private func run(_ samples: UnsafeBufferPointer<Float>, _ work: @escaping (UnsafeBufferPointer<Float>) -> Void) {
        guard let queue else { return work(samples) }
        let copy = Array(samples)
        queue.async { copy.withUnsafeBufferPointer(work) }
    }

    private func publish(_ file: String, _ analysis: RecordingAnalysis) {
        lock.withLock {
            _clips[file] = analysis
            _version += 1
        }
    }

    /// The level of each quarter second of the microphone, and the newest scored one, worked out as the Mac's HUD
    /// takes the last scored quarter second of a recording (MicState in Sources/RecordingView.swift).
    private func hearMicrophone(_ samples: UnsafeBufferPointer<Float>) {
        guard let base = samples.baseAddress, !samples.isEmpty else { return }
        if micScorer == nil { micScorer = WindowScorer(rate: rate, source: source) }
        let cellFrames = Int(rate * RecordingAnalysis.cell)
        var i = 0
        while i < samples.count {
            let n = min(cellFrames - micCount, samples.count - i)
            var squares: Float = 0
            vDSP_svesq(base + i, 1, &squares, vDSP_Length(n))
            micSquares += squares
            micCount += n
            i += n
            if micCount == cellFrames {
                micLevels[micCells % micLevels.count] = RecordingAnalysis.level(micSquares, count: micCount)
                micCells += 1
                micSquares = 0
                micCount = 0
            }
        }
        guard let windows = micScorer?.feed(samples), let window = windows.last else { return }
        // The cells that `RecordingAnalysis.score` gives the middle half of the window, of those heard so far.
        let from = window.start + window.length / 4, to = window.start + window.length * 3 / 4
        let first = max(0, Int((from / RecordingAnalysis.cell).rounded(.down)))
        let last = min(micCells - 1, Int((to / RecordingAnalysis.cell).rounded(.up)) - 1)
        guard first <= last, micCells - last <= micLevels.count else { return }
        onHeard(Heard(level: micLevels[last % micLevels.count], music: window.scores.music, speech: window.scores.speech,
                      silence: window.scores.silence))
    }
}
