import Accelerate
import AudioToolbox
import AVFoundation
@testable import Muskey
import Network
import XCTest

/// The audio engine, rendered by hand at the engine's rate, so every check reads exactly what the output would play.
@MainActor
final class EngineTests: XCTestCase {
    let rate = engineRate
    lazy var folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("EngineTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    // MARK: Key and tempo

    func testKeyAndSlowerInRealTime() async throws {
        let result = try await realTime(semitones: 2, speed: 0.8)
        let expected = 440 * pow(2, 2.0 / 12)
        print("engine: +2 semitones at 0.8: \(fmt(result.frequency)) Hz (expected \(fmt(expected))), \(fmt(result.seconds)) s (expected 5.000), rendered \(fmt(result.realTimeFactor))x faster than real time")
        XCTAssertEqual(result.frequency, expected, accuracy: expected * 0.01)
        XCTAssertEqual(result.seconds, 4 / 0.8, accuracy: 4 / 0.8 * 0.01)
    }

    func testFasterKeepsThePitchInRealTime() async throws {
        let result = try await realTime(semitones: 0, speed: 1.25)
        print("engine: 0 semitones at 1.25: \(fmt(result.frequency)) Hz, \(fmt(result.seconds)) s (expected 3.200)")
        XCTAssertEqual(result.frequency, 440, accuracy: 440 * 0.01)
        XCTAssertEqual(result.seconds, 4 / 1.25, accuracy: 4 / 1.25 * 0.01)
    }

    func testKeyAndSlowerInTheSharedFile() async throws {
        let result = try await offline(semitones: 2, speed: 0.8)
        let expected = 440 * pow(2, 2.0 / 12)
        print("render: +2 semitones at 0.8: \(fmt(result.frequency)) Hz, \(fmt(result.seconds)) s long, \(fmt(result.renderSeconds)) s to render")
        XCTAssertEqual(result.frequency, expected, accuracy: expected * 0.01)
        XCTAssertEqual(result.seconds, 4 / 0.8, accuracy: 4 / 0.8 * 0.01)
    }

    func testFasterInTheSharedFile() async throws {
        let result = try await offline(semitones: 0, speed: 1.25)
        print("render: 0 semitones at 1.25: \(fmt(result.frequency)) Hz, \(fmt(result.seconds)) s long")
        XCTAssertEqual(result.frequency, 440, accuracy: 440 * 0.01)
        XCTAssertEqual(result.seconds, 4 / 1.25, accuracy: 4 / 1.25 * 0.01)
    }

    func testKeyChangeWhilePlayingIsSmooth() async throws {
        let url = try writeSine(seconds: 6)
        let engine = LiveEngine(output: .manual)
        _ = try await engine.load(url)
        await engine.song!.waitUntilFinished()
        engine.play()
        var out = engine.core.render(Int(rate * 2)).left
        engine.setSemitones(3)
        out += engine.core.render(Int(rate * 2)).left
        // No click: the output never jumps further than a sine at 0.5 and a little above 1 kHz moves between frames.
        let start = Int(rate * 0.5)
        var jump: Float = 0
        for i in start + 1 ..< out.count { jump = max(jump, abs(out[i] - out[i - 1])) }
        let after = frequency(Array(out[Int(rate * 3) ..< Int(rate * 3.8)]))
        print("engine: key change while playing: largest step \(fmt(Double(jump))), \(fmt(after)) Hz after it")
        XCTAssertLessThan(jump, 0.12)
        XCTAssertEqual(after, 440 * pow(2, 3.0 / 12), accuracy: 5)
    }

    func testSeekLoopAndRewind() async throws {
        let url = try writeSine(seconds: 6)
        let engine = LiveEngine(output: .manual)
        _ = try await engine.load(url)
        await engine.song!.waitUntilFinished()
        engine.seek(to: 2)
        XCTAssertEqual(engine.currentTime, 2, accuracy: 0.001)
        engine.play()
        _ = engine.core.render(Int(rate))
        XCTAssertEqual(engine.currentTime, 3, accuracy: 0.05)
        engine.setLoop(3.2 ... 3.7)
        var positions: [Double] = []
        for _ in 0 ..< 40 {
            _ = engine.core.render(Int(rate * 0.05))
            positions.append(engine.currentTime)
        }
        let late = positions.suffix(30)
        print("engine: loop 3.2–3.7 s, positions \(fmt(late.min()!)) to \(fmt(late.max()!))")
        XCTAssertGreaterThanOrEqual(late.min()!, 3.15)
        XCTAssertLessThanOrEqual(late.max()!, 3.75)
        engine.setLoop(nil)
        let spins = engine.core.snapshot.spins
        engine.rewindToStart()
        _ = engine.core.render(Int(rate * 1.5))
        XCTAssertEqual(engine.core.snapshot.spins, spins + 1)
        // The spin takes 0.9 s, the song comes in from 0 under its last quarter.
        print("engine: 1.5 s after the rewind the song is at \(fmt(engine.currentTime)) s")
        XCTAssertEqual(engine.currentTime, 0.8, accuracy: 0.2)
        XCTAssertTrue(engine.isPlaying)
    }

    /// A seek made while the song is paused waits for the next render. A song loaded before that render starts at its
    /// beginning instead of at the moment of the old seek.
    func testNewSongStartsAtItsBeginningAfterAPausedSeek() async throws {
        let engine = LiveEngine(output: .manual)
        _ = try await engine.load(try writeSine(seconds: 6))
        await engine.song!.waitUntilFinished()
        engine.play()
        _ = engine.core.render(Int(rate * 0.5))
        engine.pause()
        _ = engine.core.render(Int(rate * 0.1))
        engine.seek(to: 4)
        _ = try await engine.load(try writeSine(seconds: 6))
        await engine.song!.waitUntilFinished()
        engine.play()
        _ = engine.core.render(Int(rate * 0.5))
        print("engine: the new song is at \(fmt(engine.currentTime)) s after 0.5 s of playing")
        XCTAssertEqual(engine.currentTime, 0.5, accuracy: 0.1)
    }

    // MARK: Stream

    func testStreamThenSwitchToTheFile() async throws {
        let signal = testSignal(seconds: 30, rate: 48000)
        let wav = folder.appendingPathComponent("signal.wav")
        try write(signal, rate: 48000, to: wav)
        let frames = try encodeADTS(signal, rate: 48000)
        XCTAssertGreaterThan(frames.count, 1000)
        let server = try StreamServer(frames: frames)
        let port = try await server.start()
        defer { server.stop() }

        let engine = LiveEngine(output: .manual)
        let url = URL(string: "http://127.0.0.1:\(port)/api/stream?format=aac")!
        try await engine.loadStream(url, headers: [:])
        engine.play()
        let pump = RenderPump(core: engine.core)
        pump.start()
        try await Task.sleep(for: .seconds(4))
        let streaming = engine.core.snapshot
        let streamTime = engine.currentTime
        print("stream: after 4 s the stream plays at \(fmt(streamTime)) s, \(streaming.underruns) underruns")
        XCTAssertTrue(streaming.streaming)
        XCTAssertEqual(streamTime, 3.6, accuracy: 0.5)

        let switchStart = pump.rendered
        try await engine.switchToFile(wav, at: engine.currentTime)
        let switchEnd = pump.rendered
        try await Task.sleep(for: .seconds(2))
        pump.stop()
        let after = engine.core.snapshot
        XCTAssertFalse(after.streaming)
        XCTAssertNil(engine.reader)

        // Where each tenth of a second of the output sits in the signal: the same place before and after the switch.
        let output = pump.output
        let reference = await referenceAt44k(wav)
        var offsets: [(frame: Int, offset: Int)] = []
        let piece = Int(rate * 0.2)
        var at = max(0, switchStart - Int(rate * 1.5))
        while at + piece < output.count - Int(rate * 0.2) {
            let expected = at + (offsets.last?.offset ?? Int(streamTime * rate) - switchStart)
            let from = max(0, expected - Int(rate * 1.5)), to = min(reference.count, expected + Int(rate * 1.5) + piece)
            if let match = Alignment.find(Array(output[at ..< at + piece]), in: Array(reference[from ..< to]), threshold: 0.5) {
                offsets.append((at, from + match - at))
            }
            at += Int(rate * 0.1)
        }
        let before = offsets.filter { $0.frame + piece < switchStart }.map(\.offset)
        let later = offsets.filter { $0.frame > switchEnd + Int(rate * 0.2) }.map(\.offset)
        XCTAssertFalse(before.isEmpty)
        XCTAssertFalse(later.isEmpty)
        let jump = abs(Double(median(later) - median(before))) / rate * 1000
        let spread = Double((offsets.map(\.offset).max() ?? 0) - (offsets.map(\.offset).min() ?? 0)) / rate * 1000
        // Silence in the output around the switch, in 5 ms parts.
        let around = Array(output[max(0, switchStart - Int(rate * 0.5)) ..< min(output.count, switchEnd + Int(rate))])
        let level = rms(around)
        var quietest: Float = 1
        for i in stride(from: 0, to: around.count - 220, by: 220) { quietest = min(quietest, rms(Array(around[i ..< i + 220]))) }
        print("stream: switched to the file, the sound moved \(fmt(jump)) ms (\(offsets.count) places matched, \(fmt(spread)) ms apart at most), quietest 5 ms at \(fmt(Double(quietest / level) * 100))% of the level, \(after.underruns) underruns")
        XCTAssertLessThan(jump, 5)
        XCTAssertGreaterThan(quietest, level * 0.2)
    }

    /// The stream of a real Mac on this computer, then its copy of the same song: Application Support/EngineTests/mac.json
    /// holds the pairing key and the song's ID in the Mac's library, and the Mac plays the song while the test runs.
    func testRealMacStreamThenSwitchToTheFile() async throws {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let settings = support.appendingPathComponent("EngineTests/mac.json")
        guard let data = try? Data(contentsOf: settings), let mac = try? JSONDecoder().decode([String: String].self, from: data),
              let key = mac["key"], let song = mac["song"] else { throw XCTSkip("No Mac to stream from") }
        let base = URL(string: mac["url"] ?? "http://127.0.0.1:25471")!
        func request(_ path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> Data {
            var request = URLRequest(url: URL(string: path, relativeTo: base)!)
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Muskey-Key")
            if let body {
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            return try await URLSession.shared.data(for: request).0
        }
        func state() async throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: try await request("/api/state")) as? [String: Any] ?? [:]
        }

        // The Mac plays the song, and the file of the same song comes from it, as the app copies it.
        _ = try await request("/api/play", method: "POST", body: ["song": song])
        var macState: [String: Any] = [:]
        for _ in 0 ..< 100 {
            macState = try await state()
            if macState["song"] as? String == song, macState["playing"] as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertEqual(macState["song"] as? String, song)
        let shift = macState["shift"] as? Int ?? 0, macSpeed = macState["speed"] as? Double ?? 1
        let file = folder.appendingPathComponent("mac-song." + (mac["extension"] ?? "m4a"))
        try await request("/api/file?song=\(song)").write(to: file)

        let engine = LiveEngine(output: .manual)
        let stream = URL(string: "/api/stream?format=aac&client=engine-test", relativeTo: base)!.absoluteURL
        try await engine.loadStream(stream, headers: ["X-Muskey-Key": key])
        engine.play()
        let pump = RenderPump(core: engine.core)
        pump.start()
        defer { pump.stop() }
        try await Task.sleep(for: .seconds(5))
        let streaming = engine.core.snapshot
        let heard = Array(pump.output.suffix(Int(rate * 2)))
        print("stream: the Mac plays \(macState["title"] as? String ?? song) with a shift of \(shift) at \(fmt(macSpeed))x; after 5 s the phone heard \(fmt(Double(rms(heard)))) RMS in the last 2 s, \(streaming.underruns) underruns")
        XCTAssertTrue(streaming.streaming)
        XCTAssertGreaterThan(rms(heard), 0.01)

        let position = try await state()["position"] as? Double ?? engine.currentTime
        let switchStart = pump.rendered
        try await engine.switchToFile(file, at: position)
        let switchEnd = pump.rendered
        try await Task.sleep(for: .seconds(2))
        pump.stop()
        _ = try? await request("/api/transport", method: "POST", body: ["action": "pause"])
        try? FileManager.default.removeItem(at: settings)
        XCTAssertFalse(engine.core.snapshot.streaming)

        // Where each tenth of a second of the output sits in the song, before and after the switch.
        let output = pump.output
        let reference = await referenceAt44k(file)
        var offsets: [(frame: Int, offset: Int)] = []
        let piece = Int(rate * 0.2)
        var at = max(0, switchStart - Int(rate * 2))
        while at + piece < output.count - Int(rate * 0.2) {
            let expected = at + (offsets.last?.offset ?? Int(position * rate) - switchStart)
            let from = max(0, expected - Int(rate * 3)), to = min(reference.count, expected + Int(rate * 3) + piece)
            if to - from > piece, let match = Alignment.find(Array(output[at ..< at + piece]), in: Array(reference[from ..< to]), threshold: 0.5) {
                offsets.append((at, from + match - at))
            }
            at += Int(rate * 0.1)
        }
        let before = offsets.filter { $0.frame + piece < switchStart }.map(\.offset)
        let later = offsets.filter { $0.frame > switchEnd + Int(rate * 0.2) }.map(\.offset)
        print("stream: \(before.count) places of the Mac's stream and \(later.count) of the file matched in the song")
        guard shift == 0, abs(macSpeed - 1) < 0.001 else {
            print("stream: the Mac plays the song changed, so the stream can't be matched in the file")
            return
        }
        XCTAssertFalse(before.isEmpty)
        XCTAssertFalse(later.isEmpty)
        guard !before.isEmpty, !later.isEmpty else { return }
        let jump = abs(Double(median(later) - median(before))) / rate * 1000
        print("stream: switched from the Mac's stream to the file, the sound moved \(fmt(jump)) ms, \(engine.core.snapshot.underruns) underruns")
        XCTAssertLessThan(jump, 10)
    }

    // MARK: Analysis

    func testKeyOfAMajorProgression() {
        // D, G, A, D in D major.
        let samples = progression([[62, 66, 69], [67, 71, 74], [69, 73, 76], [62, 66, 69]], seconds: 2, repeats: 4)
        let result = EssentiaAnalyzer.analyze(samples, rate: rate)
        print("essentia: I–IV–V–I in D major reads as \(result.key ?? "nothing")")
        XCTAssertEqual(result.key, "D")
    }

    func testKeyOfAMinorProgression() {
        // Am, Dm, E, Am in A minor.
        let samples = progression([[57, 60, 64], [62, 65, 69], [64, 68, 71], [57, 60, 64]], seconds: 2, repeats: 4)
        let result = EssentiaAnalyzer.analyze(samples, rate: rate)
        print("essentia: i–iv–V–i in A minor reads as \(result.key ?? "nothing")")
        XCTAssertEqual(result.key, "Am")
    }

    func testTempoOfAClickTrack() {
        var samples = progression([[60, 64, 67], [65, 69, 72], [67, 71, 74], [60, 64, 67]], seconds: 2, repeats: 3)
        let beat = Int(rate * 0.5)
        for start in stride(from: 0, to: samples.count, by: beat) {
            for i in 0 ..< min(2000, samples.count - start) {
                let decay = exp(-Float(i) / 300)
                samples[start + i] += 0.6 * decay * sin(2 * .pi * 1000 * Float(i) / Float(rate))
            }
        }
        let bpm = EssentiaAnalyzer.bpm(samples, rate: rate)
        print("essentia: a click every half second reads as \(bpm.map(fmt) ?? "nothing") BPM")
        XCTAssertEqual(bpm ?? 0, 120, accuracy: 2)
    }

    func testWaveform() async throws {
        let url = try writeSine(seconds: 4)
        let engine = LiveEngine(output: .manual)
        _ = try await engine.load(url)
        let bars = await engine.waveform(bins: 100)
        XCTAssertEqual(bars.count, 100)
        XCTAssertEqual(bars.max() ?? 0, 1, accuracy: 0.001)
        XCTAssertGreaterThan(bars[50], 0.9)
    }

    // MARK: Output meter

    func testMeterPulsesOnEachBeatAsItIsHeard() async throws {
        // A quiet tone with a kick every half second from 0.25 s.
        let beat = 0.5, first = 0.25
        let count = Int(rate * 5)
        var samples = (0 ..< count).map { 0.05 * sin(2 * Float.pi * 220 * Float($0) / Float(rate)) }
        for start in stride(from: first, to: 5, by: beat) {
            let at = Int(start * rate)
            for i in 0 ..< min(Int(rate * 0.12), count - at) {
                let t = Float(i) / Float(rate)
                samples[at + i] += 0.6 * exp(-t / 0.04) * sin(2 * .pi * 60 * t)
            }
        }
        let url = folder.appendingPathComponent("kicks.wav")
        try write(samples, rate: rate, to: url)
        let engine = LiveEngine(output: .manual)
        _ = try await engine.load(url)
        await engine.song!.waitUntilFinished()
        engine.play()
        var meters: [(time: TimeInterval, meter: OutputMeter)] = []
        for _ in 0 ..< 400 {
            _ = engine.core.render(Int(rate * 0.01))
            meters.append((engine.currentTime, engine.outputMeter))
        }
        // Each time the pulse rises over 0.6 after it fell under 0.3, and how far that is from the nearest kick. The tone
        // that starts the song out of silence is a hit too, so the count starts once that pulse has faded.
        var hits: [TimeInterval] = []
        var armed = false
        for (time, meter) in meters where time > first - 0.2 {
            if armed, meter.pulse > 0.6 {
                hits.append(time)
                armed = false
            } else if meter.pulse < 0.3 {
                armed = true
            }
        }
        let offsets = hits.map { time in
            let k = ((time - first) / beat).rounded()
            return time - (first + k * beat)
        }
        // The last 50 ms before each kick from the second one on, when only the quiet tone plays.
        let before = meters.filter { m in
            let k = ((m.time - first) / beat).rounded(.up)
            return k >= 1 && first + k * beat - m.time > 0.01 && first + k * beat - m.time < 0.06
        }.map(\.meter)
        let loudest = meters.map(\.meter.level).max() ?? 0
        print("meter: \(hits.count) pulses, \(offsets.map { fmt($0) }.joined(separator: " ")) s from the kicks; before a kick pulse "
            + "\(fmt(Double(before.map(\.pulse).max() ?? 1))), level \(fmt(Double(before.map(\.level).max() ?? 1))); loudest level \(fmt(Double(loudest)))")
        XCTAssertGreaterThanOrEqual(hits.count, 7)
        XCTAssertLessThanOrEqual(hits.count, 8)
        // The pulse comes with the kick that the playhead shows, give or take a render of 10 ms.
        for offset in offsets { XCTAssertEqual(offset, 0, accuracy: 0.02) }
        // The pulse settles before the next kick, and the level falls.
        XCTAssertFalse(before.isEmpty)
        XCTAssertLessThan(before.map(\.pulse).max() ?? 1, 0.15)
        XCTAssertLessThan(before.map(\.level).max() ?? 1, loudest - 0.1)
        XCTAssertGreaterThan(loudest, 0.75)

        engine.pause()
        _ = engine.core.render(Int(rate))
        print("meter: a second after the pause, level \(fmt(Double(engine.outputMeter.level))), pulse \(fmt(Double(engine.outputMeter.pulse)))")
        XCTAssertLessThan(engine.outputMeter.level, 0.2)
        XCTAssertLessThan(engine.outputMeter.pulse, 0.05)
    }

    // MARK: Stems

    /// A real song's clip, separated by the models in Application Support/Models, which the test run copies into the
    /// simulator's app container with the clip.
    func testStemsOfARealClip() async throws {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let clip = support.appendingPathComponent("EngineTests/clip.m4a")
        guard FileManager.default.fileExists(atPath: clip.path),
              (try? StemModelFiles.compiled(.instruments, from: nil)) != nil else {
            throw XCTSkip("Copy clip.m4a into Application Support/EngineTests and the models into Application Support/Models")
        }
        let engine = LiveEngine(output: .manual)
        engine.stemsKey = { "engine-test-\(UUID().uuidString)" }
        engine.modelLocation = { _ in nil }
        let duration = try await engine.load(clip)
        await engine.song!.waitUntilFinished()
        let memoryBefore = footprint()
        var peakMemory = memoryBefore
        let began = Date()
        engine.separateStems()
        var progressSeen: [Double] = []
        while true {
            if case let .separating(p) = engine.stemsState { progressSeen.append(p) }
            if engine.stemsState == .ready { break }
            if case let .failed(message) = engine.stemsState { return XCTFail(message) }
            peakMemory = max(peakMemory, footprint())
            try await Task.sleep(for: .milliseconds(200))
            if Date().timeIntervalSince(began) > 900 { return XCTFail("the separation took longer than 15 minutes") }
        }
        let seconds = Date().timeIntervalSince(began)
        let timing = engine.stems!.timing
        print("stems: \(fmt(duration)) s of song separated in \(fmt(seconds)) s, \(fmt(seconds / duration)) s for each second of audio, \(timing.windows) windows at \(fmt(timing.secondsPerWindow)) s each; memory \(memoryBefore / 1_000_000) MB before, \(peakMemory / 1_000_000) MB at most, \(footprint() / 1_000_000) MB after")

        // The stems add up to the song.
        let song = engine.song!
        let frames = song.frames
        let left = UnsafeMutablePointer<Float>.allocate(capacity: frames), right = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        defer {
            left.deallocate()
            right.deallocate()
        }
        engine.stems!.mix(volumes: [1, 1, 1, 1, 1, 1, 1], into: left, right, count: frames)
        var signal: Float = 0, error: Float = 0
        vDSP_svesq(song.left, 1, &signal, vDSP_Length(frames))
        var difference = [Float](repeating: 0, count: frames)
        vDSP_vsub(left, 1, song.left, 1, &difference, 1, vDSP_Length(frames))
        vDSP_svesq(difference, 1, &error, vDSP_Length(frames))
        let snr = 10 * log10(signal / max(error, 1e-12))
        let vocals = engine.stems!.mono(.vocals)
        let drums = engine.stems!.mono(.drums)
        print("stems: the stems add up to the song within \(fmt(Double(snr))) dB; vocals at \(fmt(Double(rms(vocals)))) RMS, drums at \(fmt(Double(rms(drums)))) RMS")
        XCTAssertGreaterThan(snr, 15)
        XCTAssertGreaterThan(rms(vocals), 0.005)
        let stemsURL = engine.stems!.file.url
        defer { try? FileManager.default.removeItem(at: stemsURL) }

        // The lyrics timing and Transcribe find the stems of the song file once they are whole.
        try await Task.sleep(for: .milliseconds(400))
        StemsLookup.find = { StemsIndex.find($0) }
        XCTAssertEqual(StemsLookup.file(for: clip), stemsURL)
        XCTAssertEqual(try StemsFile(url: stemsURL).frames, frames)

        // The waveform of a stem, the melody of the vocals, and the stems in the output.
        let lane = await engine.waveform(of: [.vocals], bins: 50)
        XCTAssertEqual(lane.count, 50)
        XCTAssertGreaterThan(lane.max() ?? 0, 0.05)
        if let range = await engine.melodyRange() {
            print("stems: the vocals sing from MIDI \(fmt(range.low)) to \(fmt(range.high))")
            XCTAssertLessThan(range.low, range.high)
        } else {
            XCTFail("no melody range")
        }
        engine.setStemVolumes([.vocals: 0])
        engine.seek(to: 5)
        engine.play()
        _ = engine.core.render(Int(rate * 1))
        XCTAssertTrue(engine.core.snapshot.stemsPlaying)
        // The meters follow every stem that has sound there, the muted vocals too.
        let around = Int(rate * 5.5) ..< Int(rate * 6.5)
        let levels = Stem.allCases.map { (stem: $0, rms: rms(Array(engine.stems!.mono($0)[around])), meter: engine.stemLevel($0)) }
        print("stems: meters after a second from 5 s: " + levels.map { "\($0.stem.name) \(fmt(Double($0.meter))) (RMS \(fmt(Double($0.rms))))" }.joined(separator: ", "))
        for level in levels where level.rms > 0.01 {
            XCTAssertGreaterThan(level.meter, 0, level.stem.name)
        }
        XCTAssertTrue(levels.contains { $0.rms > 0.01 })
    }

    /// A stems file from the Mac, in its cache format: the instruments play at their volumes, and the lyrics timing finds
    /// the file by the song.
    func testStemsFromTheMac() async throws {
        let url = try writeSine(seconds: 3)
        let engine = LiveEngine(output: .manual)
        _ = try await engine.load(url)
        await engine.song!.waitUntilFinished()
        let song = engine.song!
        // The whole song in the Bass stem, nothing in the others.
        let stemsURL = folder.appendingPathComponent("mac.stems")
        let file = try StemsCacheFile(creating: stemsURL, frames: song.frames)
        file.write(song.left, count: song.frames, stem: Stem.bass.rawValue, channel: 0, at: 0)
        file.write(song.right, count: song.frames, stem: Stem.bass.rawValue, channel: 1, at: 0)
        file.flush(from: 0, to: song.frames)
        try file.finish()

        engine.useStems(at: stemsURL)
        XCTAssertEqual(engine.stemsState, .ready)
        StemsLookup.find = { StemsIndex.find($0) }
        XCTAssertEqual(StemsLookup.file(for: url), stemsURL)

        engine.setStemVolumes([.bass: 0])
        engine.play()
        let muted = rms(Array(engine.core.render(Int(rate * 1)).left.suffix(Int(rate * 0.5))))
        engine.setStemVolumes([.bass: 1, .drums: 0.5])
        let playing = rms(Array(engine.core.render(Int(rate * 1)).left.suffix(Int(rate * 0.5))))
        print("stems: with the Mac's stems, the Bass stem muted leaves \(fmt(Double(muted))) RMS, at 100% \(fmt(Double(playing))) RMS")
        XCTAssertLessThan(muted, 0.01)
        XCTAssertGreaterThan(playing, 0.3)
    }

    /// The waveform of some instruments is the waveform of their sound mixed, not of each one's loudest moments.
    func testWaveformOfInstrumentsMixesThem() async throws {
        let url = try writeSine(seconds: 3)
        let engine = LiveEngine(output: .manual)
        _ = try await engine.load(url)
        await engine.song!.waitUntilFinished()
        let song = engine.song!
        // The song in the Bass stem, and upside down in the Piano stem, which cancels it in their mix.
        let stemsURL = folder.appendingPathComponent("mix.stems")
        let file = try StemsCacheFile(creating: stemsURL, frames: song.frames)
        let inverted = (0 ..< song.frames).map { -song.left[$0] }
        for channel in 0 ..< 2 {
            file.write(song.left, count: song.frames, stem: Stem.bass.rawValue, channel: channel, at: 0)
            file.write(inverted, count: song.frames, stem: Stem.piano.rawValue, channel: channel, at: 0)
        }
        file.flush(from: 0, to: song.frames)
        try file.finish()
        engine.useStems(at: stemsURL)
        defer { try? FileManager.default.removeItem(at: stemsURL) }

        let bass = await engine.waveform(of: [.bass], bins: 30)
        let piano = await engine.waveform(of: [.piano], bins: 30)
        let both = await engine.waveform(of: [.bass, .piano], bins: 30)
        let withDrums = await engine.waveform(of: [.bass, .drums], bins: 30)
        print("stems: middle bars of Bass \(fmt(Double(bass[15]))), Piano \(fmt(Double(piano[15]))), both \(fmt(Double(both[15]))), "
            + "Bass and the silent Drums \(fmt(Double(withDrums[15])))")
        XCTAssertEqual(both.count, 30)
        XCTAssertGreaterThan(bass[15], 0.9)
        XCTAssertGreaterThan(piano[15], 0.9)
        XCTAssertLessThan(both.max() ?? 1, 0.01)
        XCTAssertEqual(withDrums[15], bass[15], accuracy: 0.001)
    }

    /// The separation starts at the moment heard and plays the song whole until those stems are there. The engine then
    /// reports where the stems begin without a backspin, and a seek to that moment plays the stems.
    func testStemsStepBackWhenTheyArrive() async throws {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let clip = support.appendingPathComponent("EngineTests/clip.m4a")
        guard FileManager.default.fileExists(atPath: clip.path),
              (try? StemModelFiles.compiled(.instruments, from: nil)) != nil else {
            throw XCTSkip("Copy clip.m4a into Application Support/EngineTests and the models into Application Support/Models")
        }
        let engine = LiveEngine(output: .manual)
        engine.stemsKey = { "engine-test-\(UUID().uuidString)" }
        engine.modelLocation = { _ in nil }
        _ = try await engine.load(clip)
        await engine.song!.waitUntilFinished()
        engine.seek(to: 6)
        // A window can take a minute where the model runs on the CPU, as in the simulator: the loop keeps the song near
        // the moment asked for until its stems are there.
        engine.setLoop(6 ... 15)
        engine.play()
        let pump = RenderPump(core: engine.core)
        pump.start()
        try await Task.sleep(for: .milliseconds(300))
        let askedAt = engine.currentTime
        engine.separateStems()
        engine.setStemVolumes([.vocals: 0.2])
        let began = Date()
        let spins = engine.core.snapshot.spins
        while engine.stemsArrivedAt == nil, !engine.core.snapshot.stemsPlaying, Date().timeIntervalSince(began) < 600 {
            try await Task.sleep(for: .milliseconds(100))
        }
        // The player fades out and seeks to where the stems begin; the test seeks at once.
        if let arrived = engine.stemsArrivedAt {
            XCTAssertLessThan(abs(arrived - askedAt), 1)
            engine.seek(to: arrived)
            while !engine.core.snapshot.stemsPlaying, Date().timeIntervalSince(began) < 600 {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        let heard = engine.currentTime
        pump.stop()
        if let url = engine.stems?.file.url {
            engine.stems?.stop()
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.appendingPathExtension("partial"))
        }
        print("stems: asked at \(fmt(askedAt)) s, playing \(fmt(Date().timeIntervalSince(began))) s later at \(fmt(heard)) s")
        XCTAssertTrue(engine.core.snapshot.stemsPlaying)
        XCTAssertEqual(engine.core.snapshot.spins, spins)
    }

    // MARK: Microphone

    func testMicrophoneRecording() async throws {
        guard AVAudioApplication.shared.recordPermission == .granted else { throw XCTSkip("the microphone isn't allowed") }
        let recorder = LiveMicRecorder()
        do {
            try recorder.start()
        } catch {
            throw XCTSkip("the microphone doesn't start here: \(error.localizedDescription)")
        }
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(recorder.isRecording)
        let elapsed = recorder.elapsed
        let url = try await recorder.stop()
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url)
        let seconds = Double(file.length) / file.processingFormat.sampleRate
        print("microphone: \(fmt(elapsed)) s recorded into \(url.lastPathComponent), \(fmt(seconds)) s long")
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "Recordings")
        XCTAssertGreaterThan(seconds, 1.5)
        XCTAssertEqual(AVAudioSession.sharedInstance().category, .playback)
    }

    // MARK: Helpers

    private struct ToneCheck {
        var frequency: Double
        var seconds: Double
        var realTimeFactor = 0.0
        var renderSeconds = 0.0
    }

    private func realTime(semitones: Double, speed: Double) async throws -> ToneCheck {
        let url = try writeSine(seconds: 4)
        let engine = LiveEngine(output: .manual)
        _ = try await engine.load(url)
        await engine.song!.waitUntilFinished()
        engine.setSemitones(semitones)
        engine.setSpeed(speed)
        let ended = Box(false)
        engine.onEnd = { ended.value = true }
        engine.play()
        let ends = engine.core.snapshot.ends
        var out: [Float] = []
        let began = Date()
        while engine.core.snapshot.ends == ends, out.count < Int(rate * 12) {
            out += engine.core.render(4410).left
        }
        let spent = Date().timeIntervalSince(began)
        XCTAssertNotEqual(engine.core.snapshot.ends, ends, "the end of the song was never played")
        XCTAssertFalse(engine.core.snapshot.playing)
        // The engine tells the player on the main thread.
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(engine.isPlaying)
        XCTAssertTrue(ended.value)
        let (first, last) = content(out)
        let attack = out[first ..< first + Int(rate * 0.1)].firstIndex { abs($0) > 0.45 }.map { $0 - first } ?? -1
        let release = out[last - Int(rate * 0.1) ... last].lastIndex { abs($0) > 0.45 }.map { last - $0 } ?? -1
        print("engine: content from frame \(first) to \(last) of \(out.count), \(attack) frames to full level, \(release) frames of release")
        let middle = Array(out[first + Int(rate * 0.5) ..< last - Int(rate * 0.5)])
        return ToneCheck(frequency: frequency(middle), seconds: Double(last - first) / rate, realTimeFactor: Double(out.count) / rate / spent)
    }

    private func offline(semitones: Double, speed: Double) async throws -> ToneCheck {
        let url = try writeSine(seconds: 4)
        let engine = LiveEngine(output: .manual)
        _ = try await engine.load(url)
        engine.setSemitones(semitones)
        engine.setSpeed(speed)
        let out = folder.appendingPathComponent("render.m4a")
        let began = Date()
        try await engine.render(to: out) { _ in }
        let spent = Date().timeIntervalSince(began)
        let file = try AVAudioFile(forReading: out)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        let fileRate = file.processingFormat.sampleRate
        let (first, last) = content(samples)
        let middle = Array(samples[first + Int(fileRate * 0.5) ..< last - Int(fileRate * 0.5)])
        return ToneCheck(frequency: frequency(middle, rate: fileRate), seconds: Double(last - first) / fileRate, renderSeconds: spent)
    }

    /// A 440 Hz sine at half scale, with 5 ms fades so its ends are clean.
    private func writeSine(seconds: Double) throws -> URL {
        let count = Int(rate * seconds), fade = Int(rate * 0.005)
        let samples = (0 ..< count).map { i -> Float in
            let gain = Float(min(1, Double(min(i, count - 1 - i)) / Double(fade)))
            return 0.5 * gain * sin(2 * .pi * 440 * Float(i) / Float(rate))
        }
        let url = folder.appendingPathComponent("sine-\(UUID().uuidString).wav")
        try write(samples, rate: rate, to: url)
        return url
    }

    private func write(_ samples: [Float], rate: Double, to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer {
            buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count)
            buffer.floatChannelData![1].update(from: $0.baseAddress!, count: samples.count)
        }
        try file.write(from: buffer)
    }

    /// Chords of tones with six harmonics, each sounding `seconds` and fading, over a bass an octave under the root.
    private func progression(_ chords: [[Int]], seconds: Double, repeats: Int) -> [Float] {
        let length = Int(rate * seconds)
        var out = [Float](repeating: 0, count: length * chords.count * repeats)
        for r in 0 ..< repeats {
            for (c, chord) in chords.enumerated() {
                let start = (r * chords.count + c) * length
                for note in chord + [chord[0] - 12] {
                    let f = 440 * pow(2, Double(note - 69) / 12)
                    for h in 1 ... 6 where f * Double(h) < 10000 {
                        let w = 2 * Double.pi * f * Double(h) / rate
                        let a = 0.08 / Double(h)
                        for i in 0 ..< length {
                            let envelope = exp(-Double(i) / (rate * 1.2)) * min(1, Double(i) / 200)
                            out[start + i] += Float(a * envelope * sin(w * Double(i)))
                        }
                    }
                }
            }
        }
        return out
    }

    /// Tones that change every quarter second over quiet noise, from a fixed seed: no stretch of it looks like another.
    private func testSignal(seconds: Double, rate: Double) -> [Float] {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 11) / Double(1 << 53)
        }
        let count = Int(rate * seconds), part = Int(rate * 0.25)
        var out = [Float](repeating: 0, count: count)
        var phase = [Double](repeating: 0, count: 3)
        var frequencies = [220.0, 330.0, 440.0]
        for i in 0 ..< count {
            if i % part == 0 { frequencies = (0 ..< 3).map { _ in 150 * pow(2, random() * 4) } }
            var value = (random() - 0.5) * 0.1
            for k in 0 ..< 3 {
                phase[k] += 2 * .pi * frequencies[k] / rate
                value += 0.15 * sin(phase[k])
            }
            out[i] = Float(value)
        }
        return out
    }

    /// AAC-LC at 160 kbit/s in ADTS frames, as the Mac's phone stream sends it.
    private func encodeADTS(_ samples: [Float], rate: Double) throws -> [Data] {
        let pcm = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        var description = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: UInt32(MPEG4ObjectID.AAC_LC.rawValue),
                                                      mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: 2,
                                                      mBitsPerChannel: 0, mReserved: 0)
        let aac = AVAudioFormat(streamDescription: &description)!
        guard let converter = AVAudioConverter(from: pcm, to: aac) else { throw CocoaError(.featureUnsupported) }
        converter.bitRate = 160_000
        let input = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(samples.count))!
        samples.withUnsafeBufferPointer {
            input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count)
            input.floatChannelData![1].update(from: $0.baseAddress!, count: samples.count)
        }
        input.frameLength = AVAudioFrameCount(samples.count)
        let rates: [Double] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        let rateIndex = UInt8(rates.firstIndex(of: rate) ?? 3)
        var frames: [Data] = []
        var given = false
        while true {
            let packet = AVAudioCompressedBuffer(format: aac, packetCapacity: 1, maximumPacketSize: max(converter.maximumOutputPacketSize, 1536))
            var error: NSError?
            let status = converter.convert(to: packet, error: &error) { _, outStatus in
                if given {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                given = true
                outStatus.pointee = .haveData
                return input
            }
            if status == .error { throw error ?? CocoaError(.fileWriteUnknown) }
            if packet.packetCount > 0, packet.byteLength > 0 {
                let length = 7 + Int(packet.byteLength)
                var frame = Data([0xFF, 0xF1, 1 << 6 | rateIndex << 2, 2 << 6 | UInt8((length >> 11) & 3),
                                  UInt8((length >> 3) & 0xFF), UInt8((length & 7) << 5) | 0x1F, 0xFC])
                frame.append(Data(bytes: packet.data, count: Int(packet.byteLength)))
                frames.append(frame)
            }
            if status == .endOfStream { break }
        }
        return frames
    }

    private func referenceAt44k(_ url: URL) async -> [Float] {
        let song = try! SongBuffer(url: url)
        await song.waitUntilFinished()
        return Array(UnsafeBufferPointer(start: song.left, count: song.frames))
    }

    private func content(_ samples: [Float]) -> (Int, Int) {
        let first = samples.firstIndex { abs($0) > 0.05 } ?? 0
        let last = samples.lastIndex { abs($0) > 0.05 } ?? samples.count - 1
        return (first, last)
    }

    /// The frequency of a steady tone, from the times of its rising zero crossings.
    private func frequency(_ samples: [Float], rate: Double? = nil) -> Double {
        let rate = rate ?? self.rate
        var crossings: [Double] = []
        for i in 1 ..< samples.count where samples[i - 1] < 0 && samples[i] >= 0 {
            let t = Double(i - 1) + Double(-samples[i - 1] / (samples[i] - samples[i - 1]))
            crossings.append(t)
        }
        guard crossings.count > 2 else { return 0 }
        return Double(crossings.count - 1) / ((crossings.last! - crossings.first!) / rate)
    }

    private func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var value: Float = 0
        vDSP_rmsqv(samples, 1, &value, vDSP_Length(samples.count))
        return value
    }

    private func median(_ values: [Int]) -> Int { values.sorted()[values.count / 2] }

    private func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}

/// A value that closures share, read and written on one queue at a time.
final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

private func fmt(_ value: Double) -> String { String(format: "%.3f", value) }

/// Renders the core in real time on a thread of its own, as the audio thread would, and keeps what it played.
final class RenderPump: @unchecked Sendable {
    private let core: EngineCore
    private let lock = NSLock()
    private var running = false
    private var samples: [Float] = []
    private var thread: Thread?

    init(core: EngineCore) { self.core = core }

    var output: [Float] { lock.withLock { samples } }
    var rendered: Int { lock.withLock { samples.count } }

    func start() {
        running = true
        let thread = Thread { [self] in
            let began = Date()
            var done = 0
            while lock.withLock({ running }) {
                let due = Int(Date().timeIntervalSince(began) * engineRate) - done
                if due >= 512 {
                    let out = core.render(512).left
                    lock.withLock { samples += out }
                    done += 512
                } else {
                    Thread.sleep(forTimeInterval: 0.002)
                }
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
        self.thread = thread
    }

    func stop() { lock.withLock { running = false } }

    /// The loudness of the last `count` frames rendered.
    func rms(last count: Int) -> Float {
        lock.withLock {
            let tail = samples.suffix(count)
            guard !tail.isEmpty else { return 0 }
            return (tail.reduce(Float(0)) { $0 + $1 * $1 } / Float(tail.count)).squareRoot()
        }
    }
}

/// The Mac's `/api/stream` on 127.0.0.1: ADTS frames sent as they would play, with the Mac's headers.
final class StreamServer: @unchecked Sendable {
    private let frames: [Data]
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.stream.server")
    private var connections: [NWConnection] = []

    init(frames: [Data]) throws {
        self.frames = frames
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            let resumed = Box(false)
            listener.stateUpdateHandler = { [listener] state in
                guard !resumed.value else { return }
                switch state {
                case .ready:
                    resumed.value = true
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case let .failed(error):
                    resumed.value = true
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.async { [self] in
            listener.cancel()
            connections.forEach { $0.cancel() }
        }
    }

    private func serve(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] _, _, _, _ in
            guard let self else { return }
            let header = "HTTP/1.1 200 OK\r\nContent-Type: audio/aac\r\nCache-Control: no-store\r\nX-Sample-Rate: 48000\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(header.utf8), completion: .contentProcessed { _ in })
            let began = Date()
            var sent = 0
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(20))
            timer.setEventHandler { [frames] in
                let due = min(frames.count, Int(Date().timeIntervalSince(began) / (1024.0 / 48000)) + 1)
                guard due > sent else { return }
                var chunk = Data()
                for frame in frames[sent ..< due] { chunk.append(frame) }
                sent = due
                connection.send(content: chunk, completion: .contentProcessed { error in if error != nil { timer.cancel() } })
                if sent == frames.count { timer.cancel() }
            }
            timer.resume()
        }
    }
}
