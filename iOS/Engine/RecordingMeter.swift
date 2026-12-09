import Accelerate
import Foundation

/// The live values that the recording screen draws on every frame: the level, the clipping light, 16 bands and the
/// tuner. The samples come in blocks of about 100 ms, late by about as much, so each block is cut in hops of about
/// 20 ms, and every hop is shown when its moment comes round again after that delay: the dots move smoothly instead of
/// jumping ten times a second.
final class StudioMeter: @unchecked Sendable {
    struct Frame {
        var host: UInt64
        var level: Float
        var bands: [Float]
    }

    static let bandCount = 16
    static let silentBands = [Float](repeating: 0, count: bandCount)
    /// −0.1 dBFS
    static let clipLevel: Float = 0.98855
    static let clipHold = 0.6

    let rate: Double
    let hop: Int
    /// Only the microphone's meter tracks clipping and the tuner.
    let isInput: Bool

    private let lock = NSLock()
    private var frames: [Frame] = []
    private var lag = 0.0
    private var lastClip: UInt64 = 0
    private var _tunerOn = false
    private var _tuner: TunerReading?

    // On the feeding thread.
    private var history = [Float](repeating: 0, count: 4096)
    private var filled = 0
    private let bands: BandAnalyzer
    private let pitch: PitchTracker

    init(rate: Double, input: Bool) {
        self.rate = rate
        isInput = input
        hop = rate >= 32000 ? 1024 : 512
        bands = BandAnalyzer(rate: rate)
        pitch = PitchTracker(rate: rate)
    }

    /// The tuner listens only while paused and nothing plays.
    var tunerOn: Bool {
        get { lock.withLock { _tunerOn } }
        set {
            lock.withLock {
                _tunerOn = newValue
                if !newValue { _tuner = nil }
            }
        }
    }

    var tuner: TunerReading? { lock.withLock { _tuner } }

    func reset() {
        lock.withLock {
            frames = []
            _tuner = nil
            lastClip = 0
        }
    }

    // MARK: Feeding

    /// Samples whose first one was captured, or played, at `host`.
    func take(_ samples: UnsafeBufferPointer<Float>, host: UInt64, now: UInt64 = mach_absolute_time()) {
        let tpf = StudioTransport.ticksPerSecond / rate
        let delay = now > host ? Double(now - host) / StudioTransport.ticksPerSecond : 0
        var made: [Frame] = []
        var clipAt: UInt64?
        let tunerOn = tunerOn
        var reading: TunerReading??
        var i = 0
        while i < samples.count {
            let n = min(hop - filled, samples.count - i)
            // The newest samples go to the end of the history.
            history.withUnsafeMutableBufferPointer { h in
                memmove(h.baseAddress!, h.baseAddress! + n, (h.count - n) * 4)
                memcpy(h.baseAddress! + h.count - n, samples.baseAddress! + i, n * 4)
            }
            filled += n
            i += n
            guard filled == hop else { continue }
            filled = 0
            // A hop can start in the block before this one.
            let offset = Double(i - hop) * tpf
            let hopHost = offset >= 0 ? host &+ UInt64(offset) : host &- UInt64(-offset)
            history.withUnsafeBufferPointer { h in
                let latest = h.baseAddress! + h.count - hop
                var squares: Float = 0
                vDSP_svesq(latest, 1, &squares, vDSP_Length(hop))
                let decibels = 10 * log10(max(squares / Float(hop), 1e-10))
                if isInput {
                    var peak: Float = 0
                    vDSP_maxmgv(latest, 1, &peak, vDSP_Length(hop))
                    if peak >= Self.clipLevel { clipAt = hopHost }
                }
                made.append(Frame(host: hopHost, level: max(0, min(1, (decibels + 60) / 60)),
                                  bands: bands.bands(h.baseAddress! + h.count - BandAnalyzer.size)))
                if isInput, tunerOn {
                    reading = pitch.take(h.baseAddress!, count: h.count, time: Double(hopHost) / StudioTransport.ticksPerSecond)
                }
            }
        }
        lock.withLock {
            // The delay rises at once and comes down slowly, so the hops of a late block are still ahead of the reader.
            lag = delay > lag ? delay : lag * 0.98 + delay * 0.02
            frames += made
            if frames.count > 64 { frames.removeFirst(frames.count - 64) }
            if let clipAt { lastClip = clipAt }
            if let reading, _tunerOn { _tuner = reading }
        }
    }

    // MARK: Reading

    /// The level and bands of the hop whose moment is now, the meter's delay ago.
    func read(now: UInt64 = mach_absolute_time()) -> (level: Float, bands: [Float]) {
        lock.withLock {
            let target = now > StudioTransport.ticks(lag) ? now - StudioTransport.ticks(lag) : 0
            guard let frame = frames.last(where: { $0.host <= target }) ?? frames.first else { return (0, Self.silentBands) }
            // Nothing new for half a second: the input stopped.
            if target > frame.host, Double(target - frame.host) / StudioTransport.ticksPerSecond > 0.5 { return (0, Self.silentBands) }
            return (frame.level, frame.bands)
        }
    }

    func clipping(now: UInt64 = mach_absolute_time()) -> Bool {
        lock.withLock {
            guard lastClip > 0 else { return false }
            let target = now > StudioTransport.ticks(lag) ? now - StudioTransport.ticks(lag) : 0
            return target < lastClip || Double(target - lastClip) / StudioTransport.ticksPerSecond < Self.clipHold
        }
    }
}

/// 16 bands from 80 Hz to 8 kHz, spaced evenly in pitch, from a 2048-point FFT.
final class BandAnalyzer {
    static let size = 2048
    private static let log2n = vDSP_Length(11)
    /// −70 dBFS shows as 0 and −10 dBFS as 1.
    private static let floor: Float = -70
    private static let range: Float = 60

    private let setup: FFTSetup
    private let window: [Float]
    private let edges: [Int]
    private var real = [Float](repeating: 0, count: size / 2)
    private var imag = [Float](repeating: 0, count: size / 2)
    private var windowed = [Float](repeating: 0, count: size)
    private var magnitudes = [Float](repeating: 0, count: size / 2)

    init(rate: Double) {
        setup = vDSP_create_fftsetup(Self.log2n, FFTRadix(kFFTRadix2))!
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: Self.size, isHalfWindow: false)
        let binWidth = rate / Double(Self.size)
        edges = (0 ... StudioMeter.bandCount).map { b in
            let frequency = 80 * pow(100, Double(b) / Double(StudioMeter.bandCount))
            return max(1, min(Self.size / 2 - 1, Int((frequency / binWidth).rounded(.down))))
        }
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func bands(_ samples: UnsafePointer<Float>) -> [Float] {
        vDSP_vmul(samples, 1, window, 1, &windowed, 1, vDSP_Length(Self.size))
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                windowed.withUnsafeBytes { raw in
                    vDSP_ctoz(raw.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(Self.size / 2))
                }
                vDSP_fft_zrip(setup, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(Self.size / 2))
            }
        }
        // A full-scale sine comes out of the FFT at size / 2 with the Hann window and vDSP's scale of 2.
        let scale = Float(Self.size) / 2
        return (0 ..< StudioMeter.bandCount).map { b in
            let lower = edges[b], upper = max(lower + 1, edges[b + 1])
            var peak: Float = 0
            magnitudes.withUnsafeBufferPointer { vDSP_maxv($0.baseAddress! + lower, 1, &peak, vDSP_Length(upper - lower)) }
            let decibels = 20 * log10(max(peak / scale, 1e-9))
            return max(0, min(1, (decibels - Self.floor) / Self.range))
        }
    }
}

/// The note held while paused: YIN on the microphone at half its rate, a note only once it stays within a third of a
/// semitone for 150 ms and is loud enough.
final class PitchTracker {
    static let names = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
    static let steadyFor = 0.15
    static let holdFor = 0.25
    /// −44 dBFS
    static let quietest: Float = 0.006

    let rate: Double
    private let factor: Int
    private let fs: Double
    private let window = 1024
    private let shortestLag: Int
    private let longestLag: Int
    private var low: [Float]
    private var difference: [Float]
    private var normalized: [Float]
    private var estimates: [(time: Double, midi: Double?)] = []
    private var reading: TunerReading?
    private var steadyAt = 0.0

    init(rate: Double) {
        self.rate = rate
        factor = rate >= 32000 ? 2 : 1
        fs = rate / Double(factor)
        shortestLag = Int(fs / 1100)
        longestLag = Int(fs / 60) + 1
        low = [Float](repeating: 0, count: 1024 + Int(fs / 60) + 2)
        difference = [Float](repeating: 0, count: Int(fs / 60) + 2)
        normalized = [Float](repeating: 1, count: Int(fs / 60) + 2)
    }

    static func name(midi: Int) -> (note: String, octave: Int) {
        (names[((midi % 12) + 12) % 12], Int((Double(midi) / 12).rounded(.down)) - 1)
    }

    /// The latest samples, newest last. Returns the reading after them, nil while no note is steady.
    func take(_ samples: UnsafePointer<Float>, count: Int, time: Double) -> TunerReading? {
        let needed = low.count * factor
        guard count >= needed else { return nil }
        // Half the rate by averaging pairs, which also takes off what is above the tuner's range.
        let start = samples + count - needed
        for i in 0 ..< low.count {
            var sum: Float = 0
            for j in 0 ..< factor { sum += start[i * factor + j] }
            low[i] = sum / Float(factor)
        }
        estimates.append((time, Self.pitch(of: low, window: window, shortest: shortestLag, longest: longestLag, fs: fs,
                                            difference: &difference, normalized: &normalized).map { 69 + 12 * log2($0 / 440) }))
        estimates.removeAll { time - $0.time > Self.steadyFor + 0.05 }
        let recent = estimates.filter { time - $0.time <= Self.steadyFor }
        let midis = recent.compactMap(\.midi)
        if let oldest = estimates.first?.time, time - oldest >= Self.steadyFor - 0.03, midis.count == recent.count, midis.count >= 3 {
            let median = midis.sorted()[midis.count / 2]
            if midis.allSatisfy({ abs($0 - median) <= 0.35 }) {
                let note = Int(median.rounded())
                let (name, octave) = Self.name(midi: note)
                reading = TunerReading(note: name, octave: octave, cents: (median - Double(note)) * 100,
                                       frequency: 440 * pow(2, (median - 69) / 12))
                steadyAt = time
                return reading
            }
        }
        if time - steadyAt > Self.holdFor { reading = nil }
        return reading
    }

    /// The frequency of the newest `window` samples, nil when they are too quiet or have no clear pitch.
    static func pitch(of x: [Float], window: Int, shortest: Int, longest: Int, fs: Double, difference: inout [Float],
                      normalized: inout [Float]) -> Double? {
        guard x.count >= window + longest + 1 else { return nil }
        return x.withUnsafeBufferPointer { buffer -> Double? in
            let start = buffer.baseAddress! + x.count - window - longest - 1
            var rms: Float = 0
            vDSP_rmsqv(start + longest, 1, &rms, vDSP_Length(window))
            guard rms >= quietest else { return nil }
            for lag in 1 ... longest { vDSP_distancesq(start, 1, start + lag, 1, &difference[lag], vDSP_Length(window)) }
            var running: Float = 0
            for lag in 1 ... longest {
                running += difference[lag]
                normalized[lag] = running > 0 ? difference[lag] * Float(lag) / running : 1
            }
            var lag = shortest
            var found: Int?
            while lag < longest {
                if normalized[lag] < 0.15 {
                    while lag + 1 < longest, normalized[lag + 1] < normalized[lag] { lag += 1 }
                    found = lag
                    break
                }
                lag += 1
            }
            guard let tau = found, tau > shortest, tau < longest else { return nil }
            let a = normalized[tau - 1], b = normalized[tau], c = normalized[tau + 1]
            let shift = (a - c) / (2 * (a - 2 * b + c))
            let period = Double(tau) + Double(shift.isFinite && abs(shift) < 1 ? shift : 0)
            return fs / period
        }
    }
}
