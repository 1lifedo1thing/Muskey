import Accelerate
import AVFoundation
import Foundation
import os
import SoundAnalysis

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Studio")

/// Writes the microphone into clips while the studio records. Each sample is placed on the timeline through the
/// transport's marks: the sample captured at host time h belongs to the frame that the output played at h minus the
/// latency, which lines an overdub up with what was heard while it was played.
final class StudioRecorder: @unchecked Sendable {
    struct Arm: Sendable {
        let id: Int
        /// The transport generation that the recording runs in. Its marks start the recording, and the first mark
        /// of a later generation, or one that stops, ends it.
        let generation: Int
        let lane: UUID
        let start: Int64
        let loop: Range<Int64>?
        let takes: UUID?
        /// The input and output latency in host ticks, 0 when nothing plays along.
        let latency: UInt64
        let folder: URL
    }

    enum Event: Sendable {
        case started(arm: Int, clip: ProjectClip, lane: UUID)
        case finished(arm: Int, clip: UUID, frames: Int64, peaks: [Float])
        case ended(arm: Int)
    }

    /// The clip being recorded, for the waveform.
    struct Live: Sendable {
        var lane: UUID
        var clip: ProjectClip
        var peaks: [Float]
    }

    let transport: StudioTransport
    let rate: Double
    /// Called on the queue that feeds the recorder.
    var deliver: @Sendable (Event) -> Void = { _ in }
    /// Gets the samples that were recorded, for the key and tempo.
    var listener: StudioListener?

    private let lock = NSLock()
    private var _live: Live?
    private var _armed: Int?

    // Used only on the queue that feeds the recorder.
    private var arm: Arm?
    private var writer: Writer?
    private var pass = 0
    private var nextTake = 0

    init(transport: StudioTransport) {
        self.transport = transport
        rate = transport.rate
    }

    var live: Live? { lock.withLock { _live } }
    /// The id of the recording that still writes, which a pause ends once the samples after it arrive.
    var armed: Int? { lock.withLock { _armed } }

    // MARK: On the feeding queue

    func start(_ arm: Arm) {
        if self.arm != nil { end() }
        self.arm = arm
        pass = 0
        nextTake = 0
        lock.withLock { _armed = arm.id }
    }

    /// Ends the recording with what arrived so far: when the microphone stopped, or right before a new recording.
    func end() {
        guard let arm else { return }
        finishWriter()
        self.arm = nil
        lock.withLock { _armed = nil }
        deliver(.ended(arm: arm.id))
    }

    /// Ends the recording when the transport has left its generation, for a pause after which no samples come.
    func endIfStopped() {
        guard let arm else { return }
        let position = transport.position
        if position.generation != arm.generation || !position.advancing { end() }
    }

    /// Mono samples at the project's rate, gain applied, the first one captured at `host`.
    func ingest(_ samples: UnsafeBufferPointer<Float>, host: UInt64) {
        guard let arm, !samples.isEmpty else { return }
        let tpf = transport.ticksPerFrame
        let base = host > arm.latency ? host - arm.latency : 0
        var k = 0
        while k < samples.count, self.arm != nil {
            let h = base &+ UInt64(Double(k) * tpf)
            guard let (mark, next) = transport.segment(at: h) else {
                // Older than every mark: from before the output started.
                k += 64
                continue
            }
            var count = samples.count - k
            if let next, next > h { count = min(count, max(1, Int((Double(next - h) / tpf).rounded(.up)))) }
            if mark.generation < arm.generation {
                k += count
                continue
            }
            if mark.generation > arm.generation || !mark.advancing {
                end()
                return
            }
            if mark.pass != pass {
                // The loop started over: the pass that ended is a take, and the next one starts.
                finishWriter()
                pass = mark.pass
            }
            let first = mark.frame + Int64((Double(h - mark.host) / tpf).rounded())
            let lower = max(first, arm.start), upper = min(first + Int64(count), arm.loop?.upperBound ?? .max)
            if upper > lower {
                let from = k + Int(lower - first)
                write(UnsafeBufferPointer(rebasing: samples[from ..< from + Int(upper - lower)]), at: lower, arm: arm)
            }
            k += count
        }
    }

    private func write(_ samples: UnsafeBufferPointer<Float>, at frame: Int64, arm: Arm) {
        var samples = samples
        if let writer {
            let gap = frame - writer.next
            if abs(gap) <= 2 {
                // The marks are a sample apart at most from where the clip goes on: the same run of samples.
            } else if gap > 0, gap < Int64(rate) {
                // A buffer that the input dropped: silence keeps what follows in time.
                [Float](repeating: 0, count: Int(gap)).withUnsafeBufferPointer { writer.write($0) }
            } else if gap < 0 {
                let skip = Int(-gap)
                guard skip < samples.count else { return }
                samples = UnsafeBufferPointer(rebasing: samples[skip...])
            } else {
                finishWriter()
            }
        }
        if writer == nil, !startWriter(at: frame, arm: arm) { return }
        guard let writer else { return }
        if let loop = arm.loop {
            let room = Int(max(0, loop.upperBound - writer.next))
            if room < samples.count { samples = UnsafeBufferPointer(rebasing: samples[..<room]) }
        }
        guard !samples.isEmpty else { return }
        writer.write(samples)
        let peaks = writer.peaks, frames = writer.frames
        lock.withLock {
            _live?.peaks = peaks
            _live?.clip.frames = frames
        }
        listener?.take(samples)
    }

    private func startWriter(at frame: Int64, arm: Arm) -> Bool {
        let id = UUID()
        let file = id.uuidString + ".pcm"
        let url = arm.folder.appendingPathComponent(file)
        try? FileManager.default.createDirectory(at: arm.folder, withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: url.path, contents: nil), let handle = try? FileHandle(forWritingTo: url) else {
            log.error("studio: the clip couldn't be created at \(url.lastPathComponent, privacy: .public)")
            return false
        }
        var take: Int?
        if arm.takes != nil {
            take = nextTake
            nextTake += 1
        }
        let clip = ProjectClip(id: id, file: file, start: frame, frames: 0, takes: arm.takes, take: take, fresh: true, open: true)
        writer = Writer(clip: clip, url: url, handle: handle, binFrames: StudioPeaks.binFrames(rate))
        lock.withLock { _live = Live(lane: arm.lane, clip: clip, peaks: []) }
        deliver(.started(arm: arm.id, clip: clip, lane: arm.lane))
        return true
    }

    private func finishWriter() {
        guard let writer, let arm else { return }
        self.writer = nil
        writer.close()
        lock.withLock { _live = nil }
        deliver(.finished(arm: arm.id, clip: writer.clip.id, frames: writer.frames, peaks: writer.peaks))
    }

    /// One clip file being written, and its peaks.
    private final class Writer {
        let clip: ProjectClip
        let url: URL
        let handle: FileHandle
        let binFrames: Int
        private(set) var frames: Int64 = 0
        /// The last one is the bin being filled.
        private(set) var peaks: [Float] = []
        private var lastSync = Date()

        init(clip: ProjectClip, url: URL, handle: FileHandle, binFrames: Int) {
            self.clip = clip
            self.url = url
            self.handle = handle
            self.binFrames = binFrames
        }

        var next: Int64 { clip.start + frames }

        func write(_ samples: UnsafeBufferPointer<Float>) {
            do {
                try handle.write(contentsOf: UnsafeRawBufferPointer(samples))
            } catch {
                log.error("studio: samples couldn't be written: \(error.localizedDescription, privacy: .public)")
            }
            var i = 0
            while i < samples.count {
                let inBin = Int(frames % Int64(binFrames))
                if inBin == 0 { peaks.append(0) }
                let n = min(binFrames - inBin, samples.count - i)
                var peak: Float = 0
                vDSP_maxmgv(samples.baseAddress! + i, 1, &peak, vDSP_Length(n))
                peaks[peaks.count - 1] = max(peaks[peaks.count - 1], peak)
                frames += Int64(n)
                i += n
            }
            // The samples reach the disk every two seconds, so a crash loses at most that much.
            if Date().timeIntervalSince(lastSync) >= 2 {
                try? handle.synchronize()
                lastSync = Date()
            }
        }

        func close() {
            try? handle.synchronize()
            try? handle.close()
            StudioPeaks.write(peaks, for: url)
        }
    }
}

/// Listens to what gets recorded for the key and tempo, as the microphone recording does: Apple's sound classifier
/// marks the parts that are music, the key is read from those, and the tempo from the last 30 seconds recorded. A new
/// reading comes every 10 seconds once 8 seconds of music were heard.
final class StudioListener: @unchecked Sendable {
    static let keySeconds = 120.0
    static let tempoSeconds = 30.0
    static let every = 10.0
    static let enough = 8.0

    let rate: Double
    /// Called on the listener's queue with the key and tempo, and with the seconds of music heard so far.
    var onReading: @Sendable (_ key: String?, _ bpm: Double?) -> Void = { _, _ in }
    var onMusic: @Sendable (_ seconds: Double) -> Void = { _ in }

    private let queue = DispatchQueue(label: "muskey.studio.listener", qos: .utility)
    private var analyzer: SNAudioStreamAnalyzer?
    private var observer: Observer?
    private var format: AVAudioFormat?
    private var frames: AVAudioFramePosition = 0
    private var ring: [Float] = []
    private var ringStart: AVAudioFramePosition = 0
    private var music: [Float] = []
    private var musicUntil: AVAudioFramePosition = 0
    private var musicSeconds = 0.0
    private var lastReading: AVAudioFramePosition = 0
    private var reading = false

    init(rate: Double, musicSeconds: Double) {
        self.rate = rate
        self.musicSeconds = musicSeconds
        queue.async { [self] in
            guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else { return }
            self.format = format
            let analyzer = SNAudioStreamAnalyzer(format: format)
            guard let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return }
            request.windowDuration = CMTime(seconds: MicRecordingSession.window, preferredTimescale: 1000)
            request.overlapFactor = 0.5
            let observer = Observer { [weak self] result in self?.queue.async { self?.classified(result) } }
            if (try? analyzer.add(request, withObserver: observer)) != nil {
                self.analyzer = analyzer
                self.observer = observer
            }
        }
    }

    func take(_ samples: UnsafeBufferPointer<Float>) {
        let copy = Array(samples)
        queue.async { [self] in add(copy) }
    }

    func stop() {
        queue.async { [self] in
            analyzer?.completeAnalysis()
            analyzer = nil
            observer = nil
        }
    }

    private func add(_ samples: [Float]) {
        if let format, let analyzer, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) {
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            analyzer.analyze(buffer, atAudioFramePosition: frames)
        }
        frames += AVAudioFramePosition(samples.count)
        ring += samples
        let keep = Int(rate * Self.tempoSeconds)
        if ring.count > keep + Int(rate) {
            ringStart += AVAudioFramePosition(ring.count - keep)
            ring.removeFirst(ring.count - keep)
        }
        guard !reading, musicSeconds >= Self.enough, Double(frames - lastReading) >= Self.every * rate else { return }
        lastReading = frames
        reading = true
        let music = music, recent = ring, rate = rate
        DispatchQueue.global(qos: .utility).async { [self] in
            let key = EssentiaAnalyzer.key(music, rate: rate)
            let bpm = EssentiaAnalyzer.bpm(recent, rate: rate)
            queue.async { [self] in
                reading = false
                onReading(key, bpm)
            }
        }
    }

    /// The middle half of each window that the classifier heard as music is kept for the key, up to two minutes of it.
    private func classified(_ result: SNClassificationResult) {
        var musicScore: Float = 0, speech: Float = 0
        for item in result.classifications {
            if MicRecordingSession.musicLabels.contains(item.identifier) { musicScore = max(musicScore, Float(item.confidence)) }
            if MicRecordingSession.speechLabels.contains(item.identifier) { speech = max(speech, Float(item.confidence)) }
        }
        guard musicScore >= 0.5, musicScore > speech else { return }
        let start = result.timeRange.start.seconds, length = result.timeRange.duration.seconds
        let lower = max(AVAudioFramePosition((start + length / 4) * rate), musicUntil, ringStart)
        let upper = min(AVAudioFramePosition((start + length * 3 / 4) * rate), ringStart + AVAudioFramePosition(ring.count))
        guard upper > lower else { return }
        musicSeconds += Double(upper - lower) / rate
        if Double(music.count) / rate < Self.keySeconds { music += ring[Int(lower - ringStart) ..< Int(upper - ringStart)] }
        musicUntil = upper
        onMusic(musicSeconds)
    }

    private final class Observer: NSObject, SNResultsObserving {
        let handle: (SNClassificationResult) -> Void
        init(_ handle: @escaping (SNClassificationResult) -> Void) { self.handle = handle }
        func request(_: SNRequest, didProduce result: SNResult) {
            if let result = result as? SNClassificationResult { handle(result) }
        }
    }
}

/// The microphone's way in: mono, at the project's rate, with the gain, then to the meter and the recorder. Runs on a
/// serial queue of its own, or on the caller's thread when `queue` is nil (tests).
final class StudioInputPipeline: @unchecked Sendable {
    let queue: DispatchQueue?
    let rate: Double
    let recorder: StudioRecorder
    let meter: StudioMeter
    let clock: StudioClock

    private let lock = NSLock()
    private var _gain: Float = 1
    // On the queue.
    private var converter: AVAudioConverter?
    private var converterRate = 0.0

    init(recorder: StudioRecorder, meter: StudioMeter, clock: StudioClock, queue: DispatchQueue?) {
        self.recorder = recorder
        self.meter = meter
        self.clock = clock
        self.queue = queue
        rate = recorder.rate
    }

    /// Linear gain applied to the microphone.
    var gain: Float {
        get { lock.withLock { _gain } }
        set { lock.withLock { _gain = newValue } }
    }

    func run(_ work: @escaping @Sendable () -> Void) {
        if let queue { queue.async(execute: work) } else { work() }
    }

    func runAndWait(_ work: () -> Void) {
        if let queue { queue.sync(execute: work) } else { work() }
    }

    /// Mono samples at `inputRate`, the first one captured at `host`.
    func take(_ samples: [Float], rate inputRate: Double, host: UInt64) {
        run { [self] in process(samples, inputRate: inputRate, host: host) }
    }

    private func process(_ input: [Float], inputRate: Double, host: UInt64) {
        var samples = inputRate == rate ? input : convert(input, from: inputRate)
        guard !samples.isEmpty else { return }
        var gain = gain
        if gain != 1 { vDSP_vsmul(samples, 1, &gain, &samples, 1, vDSP_Length(samples.count)) }
        samples.withUnsafeBufferPointer { buffer in
            meter.take(buffer, host: host, now: clock.now())
            recorder.ingest(buffer, host: host)
        }
    }

    /// The microphone at another rate than the project's (a headset), converted as it streams.
    private func convert(_ samples: [Float], from inputRate: Double) -> [Float] {
        if converter == nil || converterRate != inputRate {
            guard let from = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputRate, channels: 1, interleaved: false),
                  let to = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)
            else { return [] }
            converter = AVAudioConverter(from: from, to: to)
            converterRate = inputRate
        }
        guard let converter, let input = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat,
                                            frameCapacity: AVAudioFrameCount(Double(samples.count) * rate / inputRate) + 64)
        else { return [] }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        var fed = false
        var error: NSError?
        _ = converter.convert(to: output, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return input
        }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
}
