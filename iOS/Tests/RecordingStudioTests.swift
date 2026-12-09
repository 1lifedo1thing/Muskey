import AVFoundation
@testable import Muskey
import XCTest

/// The recording screen's engine without audio hardware: the tests move the transport block by block and feed the
/// microphone with made-up samples, as the output and the microphone would.
@MainActor
final class RecordingStudioTests: XCTestCase {
    private let rate = 48000.0
    /// 10 ms, a block as the output renders it.
    private let block = 480
    private var root: URL!
    private var folders: StudioFolders!
    private var savedDefaults: [String: Any] = [:]
    private let defaultsKeys = [LiveRecordingStudio.preRollKey, LiveRecordingStudio.gainKey, LiveRecordingStudio.monitorKey,
                                LiveRecordingStudio.voiceIsolationKey]

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "studio-tests-\(UUID().uuidString)")
        folders = StudioFolders(projects: root.appending(path: "Projects"), recordings: root.appending(path: "Recordings"))
        try FileManager.default.createDirectory(at: folders.recordings, withIntermediateDirectories: true)
        for key in defaultsKeys { savedDefaults[key] = UserDefaults.standard.object(forKey: key) }
        for key in defaultsKeys { UserDefaults.standard.removeObject(forKey: key) }
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        for key in defaultsKeys { UserDefaults.standard.set(savedDefaults[key], forKey: key) }
        StudioDebugInput.override = nil
    }

    // MARK: Helpers

    private func makeStudio() async -> LiveRecordingStudio {
        let studio = LiveRecordingStudio(output: .manual, folders: folders)
        await studio.startup?.value
        studio.preRoll = 0
        return studio
    }

    private func ticks(_ seconds: Double) -> UInt64 { StudioTransport.ticks(seconds) }

    /// Runs the transport for `seconds`. The microphone hears `input(n, output)` for the block that starts `n` frames
    /// into the run, `latency` after that block was output: how a microphone hears the speaker.
    @discardableResult
    private func run(_ studio: LiveRecordingStudio, _ seconds: Double, latency: Double = 0,
                     input: (_ n: Int, _ output: [Float]) -> [Float]) -> [Float] {
        var out: [Float] = []
        var n = 0
        while n < Int(seconds * rate) {
            let (host, samples) = studio.manualRender(block)
            out += samples
            studio.manualFeed(input(n, samples), host: host + ticks(latency))
            n += block
        }
        return out
    }

    @discardableResult
    private func run(_ studio: LiveRecordingStudio, _ seconds: Double, signal: @escaping (Int) -> Float) -> [Float] {
        run(studio, seconds) { n, _ in (0 ..< self.block).map { signal(n + $0) } }
    }

    /// Pauses, then lets one more block through, which brings the samples after the pause and ends the recording.
    private func stop(_ studio: LiveRecordingStudio) {
        studio.pause()
        let (host, _) = studio.manualRender(block)
        // Late enough to be past the pause also for a recording moved by its latency.
        studio.manualFeed([Float](repeating: 0, count: block), host: host + ticks(0.2))
    }

    /// The mix from `from`, for `seconds`.
    private func playback(_ studio: LiveRecordingStudio, from: Double, seconds: Double) -> [Float] {
        studio.seek(to: from)
        studio.play()
        XCTAssertEqual(studio.state, .playing)
        var out: [Float] = []
        while out.count < Int(seconds * rate) { out += studio.manualRender(block).samples }
        studio.pause()
        return out
    }

    private func sine(_ frequency: Double, _ amplitude: Float) -> (Int) -> Float {
        { n in amplitude * Float(sin(2 * .pi * frequency * Double(n) / self.rate)) }
    }

    private func value(_ samples: [Float], at seconds: Double) -> Float { samples[Int(seconds * rate)] }

    private func assertSpans(_ spans: [ClosedRange<TimeInterval>], _ expected: [ClosedRange<TimeInterval>], accuracy: Double = 0.012,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(spans.count, expected.count, "\(spans)", file: file, line: line)
        for (span, want) in zip(spans, expected) {
            XCTAssertEqual(span.lowerBound, want.lowerBound, accuracy: accuracy, file: file, line: line)
            XCTAssertEqual(span.upperBound, want.upperBound, accuracy: accuracy, file: file, line: line)
        }
    }

    private func read(_ url: URL) throws -> (samples: [Float], rate: Double) {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return (Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))), file.processingFormat.sampleRate)
    }

    private func peak(_ samples: [Float]) -> Float { samples.map(abs).max() ?? 0 }

    private func writeSong(_ name: String, seconds: Double, signal: (Int) -> Float) throws -> URL {
        let url = folders.recordings.appending(path: name)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                                       AVEncoderBitDepthHintKey: 24]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let count = Int(seconds * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        for i in 0 ..< count { buffer.floatChannelData![0][i] = signal(i) }
        try file.write(from: buffer)
        return url
    }

    /// Where the first sample louder than half sits, in frames.
    private func click(_ samples: [Float]) -> Int? { samples.firstIndex { abs($0) > 0.5 } }

    // MARK: Lanes and takes

    func testFirstTakeThenRecordAtTheEndContinuesIt() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        XCTAssertNotNil(studio.recordingID)
        XCTAssertTrue(studio.name.hasPrefix("Recording "))
        studio.record()
        XCTAssertEqual(studio.state, .recording)
        run(studio, 1.0, signal: sine(440, 0.5))
        XCTAssertEqual(studio.duration, 1.0, accuracy: 0.02)
        stop(studio)
        XCTAssertEqual(studio.state, .paused)
        XCTAssertEqual(studio.lanes.map(\.name), ["First take"])
        assertSpans(studio.lanes[0].spans, [0 ... 1.0])
        assertSpans(studio.lanes[0].fresh, [0 ... 1.0])
        XCTAssertEqual(studio.selectedLane, studio.lanes[0].id)
        XCTAssertTrue(studio.unsaved)

        // The playhead is at the end, so Record continues the same lane.
        XCTAssertEqual(studio.position, 1.0, accuracy: 0.02)
        studio.record()
        XCTAssertEqual(studio.state, .recording)
        run(studio, 0.5, signal: sine(440, 0.5))
        stop(studio)
        XCTAssertEqual(studio.lanes.count, 1)
        assertSpans(studio.lanes[0].spans, [0 ... 1.5], accuracy: 0.03)
        XCTAssertEqual(studio.duration, 1.5, accuracy: 0.03)

        // A sine at 0.5 is −6 dBFS; past the end the columns are −1.
        let peaks = studio.peaks(lane: nil, columns: 10, in: 0 ... 2)
        XCTAssertEqual(peaks.count, 10)
        for column in peaks[0 ..< 7] { XCTAssertEqual(column, (48 - 6.02) / 48, accuracy: 0.03) }
        XCTAssertEqual(peaks[8], -1)
        XCTAssertEqual(peaks[9], -1)
        XCTAssertEqual(studio.peaks(lane: studio.lanes[0].id, columns: 3, in: 0 ... 1.5).count, 3)
    }

    func testOverdubIsANewLaneAndTheOthersPlayAlong() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        run(studio, 2.0, signal: sine(220, 0.5))
        stop(studio)

        studio.seek(to: 0.5)
        studio.mode = .overdub
        studio.record()
        XCTAssertEqual(studio.state, .recording)
        XCTAssertEqual(studio.lanes.map(\.name), ["First take", "Overdub 1"])
        let heard = run(studio, 1.0, signal: sine(660, 0.3))
        stop(studio)
        assertSpans(studio.lanes[0].spans, [0 ... 2.0])
        assertSpans(studio.lanes[1].spans, [0.5 ... 1.5])
        XCTAssertEqual(studio.duration, 2.0, accuracy: 0.02)
        // The first take played while the overdub recorded, from the playhead on.
        let expected = sine(220, 0.5)
        for n in stride(from: 1000, to: 40000, by: 997) { XCTAssertEqual(heard[n], expected(n + 24000), accuracy: 0.001) }
        // The selected lane stays the first one, and the next overdub has the next number.
        XCTAssertEqual(studio.selectedLane, studio.lanes[0].id)
        studio.seek(to: 0.2)
        studio.record()
        run(studio, 0.3, signal: sine(330, 0.2))
        stop(studio)
        XCTAssertEqual(studio.lanes.map(\.name), ["First take", "Overdub 1", "Overdub 2"])
    }

    func testPreRollPlaysBeforeThePlayheadAndRecordsFromIt() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        run(studio, 3.0, signal: { _ in 0.1 })
        stop(studio)
        studio.preRoll = 1
        studio.seek(to: 2.0)
        studio.record()
        XCTAssertEqual(studio.state, .preRoll)
        XCTAssertEqual(studio.position, 1.0, accuracy: 0.02)
        let pre = run(studio, 0.98, signal: { _ in 0.4 })
        XCTAssertEqual(studio.state, .preRoll)
        // The pre-roll plays the earlier audio.
        XCTAssertEqual(value(pre, at: 0.5), 0.1, accuracy: 0.001)
        run(studio, 0.04, signal: { _ in 0.4 })
        XCTAssertEqual(studio.state, .recording)
        run(studio, 0.5, signal: { _ in 0.4 })
        stop(studio)
        assertSpans(studio.lanes[1].spans, [2.0 ... 2.52], accuracy: 0.015)
    }

    func testReplaceRecordsOverTheSelectedLaneAndDiscardBringsItBack() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        run(studio, 2.0, signal: { _ in 0.25 })
        stop(studio)
        _ = try await studio.save(name: "Replace me")

        studio.seek(to: 0.5)
        studio.mode = .replace
        studio.record()
        // The selected lane is silent from the playhead while it is recorded over.
        let heard = run(studio, 0.5, signal: { _ in 0.75 })
        XCTAssertLessThan(peak(heard), 0.001)
        stop(studio)
        XCTAssertEqual(studio.lanes.count, 1)
        assertSpans(studio.lanes[0].spans, [0 ... 2.0])
        assertSpans(studio.lanes[0].fresh, [0.5 ... 1.0])
        XCTAssertTrue(studio.unsaved)
        var mix = playback(studio, from: 0, seconds: 2)
        XCTAssertEqual(value(mix, at: 0.25), 0.25, accuracy: 0.001)
        XCTAssertEqual(value(mix, at: 0.75), 0.75, accuracy: 0.001)
        XCTAssertEqual(value(mix, at: 1.25), 0.25, accuracy: 0.001)

        // Discard goes back to the save, with the audio that Replace recorded over.
        let id = studio.recordingID!
        studio.discard()
        XCTAssertNil(studio.recordingID)
        try await studio.open(id)
        XCTAssertFalse(studio.unsaved)
        XCTAssertTrue(studio.lanes[0].fresh.isEmpty)
        mix = playback(studio, from: 0, seconds: 2)
        XCTAssertEqual(value(mix, at: 0.75), 0.25, accuracy: 0.001)
    }

    func testLoopRecordsTakesOnePerPassAndSaveKeepsTheChosenOne() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        run(studio, 4.0, signal: { _ in 0.1 })
        stop(studio)

        studio.loop = 1.0 ... 2.0
        studio.mode = .overdub
        studio.preRoll = 0.5
        studio.record()
        XCTAssertEqual(studio.state, .preRoll)
        XCTAssertEqual(studio.takes.count, 1)
        XCTAssertEqual(studio.takes[0].count, 1)
        run(studio, 0.5, signal: { _ in 0.05 })
        XCTAssertEqual(studio.state, .recording)
        for take in 1 ... 3 { run(studio, 1.0, signal: { _ in Float(take) * 0.2 }) }
        run(studio, 0.3, signal: { _ in 0.8 })
        XCTAssertEqual(studio.takes[0].count, 4)
        stop(studio)
        XCTAssertEqual(studio.takes.count, 1)
        let takes = studio.takes[0]
        XCTAssertEqual(takes.count, 4)
        XCTAssertEqual(takes.chosen, 3)
        XCTAssertEqual(takes.lane, studio.lanes[1].id)
        XCTAssertEqual(takes.range.lowerBound, 1.0, accuracy: 0.001)
        XCTAssertEqual(takes.range.upperBound, 2.0, accuracy: 0.001)
        // The newest take plays, which stopped 0.3 s into the loop.
        assertSpans(studio.lanes[1].spans, [1.0 ... 1.3], accuracy: 0.015)

        studio.chooseTake(takes.id, 1)
        XCTAssertEqual(studio.takes[0].chosen, 1)
        assertSpans(studio.lanes[1].spans, [1.0 ... 2.0], accuracy: 0.015)
        studio.loop = nil
        let mix = playback(studio, from: 0, seconds: 3)
        XCTAssertEqual(value(mix, at: 0.5), 0.1, accuracy: 0.001)
        XCTAssertEqual(value(mix, at: 1.5), 0.1 + 0.4, accuracy: 0.001)
        XCTAssertEqual(value(mix, at: 2.5), 0.1, accuracy: 0.001)

        let url = try await studio.save(name: "Takes")
        XCTAssertTrue(studio.takes.isEmpty)
        let saved = try read(url)
        XCTAssertEqual(value(saved.samples, at: 1.5), 0.5, accuracy: 0.001)
        // Only the chosen take's clip is left in the project.
        let folder = folders.project(UUID(uuidString: studio.recordingID!)!)
        let clips = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".pcm") }
        XCTAssertEqual(clips.count, 2)
    }

    func testLaneVolumeDeleteAndUndo() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        run(studio, 1.0, signal: { _ in 0.2 })
        stop(studio)
        studio.seek(to: 0)
        studio.record()
        run(studio, 1.0, signal: { _ in 0.4 })
        stop(studio)
        XCTAssertEqual(studio.lanes.count, 2)
        let overdub = studio.lanes[1].id
        XCTAssertEqual(value(playback(studio, from: 0, seconds: 1), at: 0.5), 0.6, accuracy: 0.001)

        studio.setVolume(0.5, of: overdub)
        XCTAssertEqual(studio.lanes[1].volume, 0.5)
        XCTAssertEqual(value(playback(studio, from: 0, seconds: 1), at: 0.5), 0.4, accuracy: 0.001)
        studio.setVolume(3, of: overdub)
        XCTAssertEqual(studio.lanes[1].volume, 1.5)
        studio.setVolume(0.5, of: overdub)

        studio.deleteLane(overdub)
        XCTAssertEqual(studio.lanes.count, 1)
        XCTAssertEqual(value(playback(studio, from: 0, seconds: 1), at: 0.5), 0.2, accuracy: 0.001)
        studio.undoDeleteLane()
        XCTAssertEqual(studio.lanes.map(\.id), [studio.lanes[0].id, overdub])
        XCTAssertEqual(studio.lanes[1].volume, 0.5)
        XCTAssertEqual(value(playback(studio, from: 0, seconds: 1), at: 0.5), 0.4, accuracy: 0.001)

        // Another change ends what Undo can bring back.
        studio.deleteLane(overdub)
        studio.setVolume(0.8, of: studio.lanes[0].id)
        studio.undoDeleteLane()
        XCTAssertEqual(studio.lanes.count, 1)
    }

    // MARK: Latency

    func testOverdubIsMovedEarlierByTheLatency() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        // A click at 1 s.
        run(studio, 2.0, signal: { n in n >= 48000 && n < 48010 ? 0.9 : 0 })
        stop(studio)
        let first = studio.lanes[0].id

        // The microphone hears the speaker 50 ms after the output played it.
        for latency in [0.05, 0.0] {
            studio.manualLatency = latency
            studio.seek(to: 0)
            studio.mode = .overdub
            studio.record()
            run(studio, 2.0, latency: 0.05) { _, output in output }
            stop(studio)
        }
        XCTAssertEqual(studio.lanes.count, 3)
        func clickOf(_ lane: UUID) -> Int? {
            for other in studio.lanes { studio.setVolume(other.id == lane ? 1 : 0, of: other.id) }
            return click(playback(studio, from: 0, seconds: 2))
        }
        let original = try XCTUnwrap(clickOf(first))
        let compensated = try XCTUnwrap(clickOf(studio.lanes[1].id))
        let late = try XCTUnwrap(clickOf(studio.lanes[2].id))
        XCTAssertEqual(original, 48000, accuracy: 2)
        // Moved by the latency, the overdub's click is where it was heard.
        XCTAssertEqual(compensated, original, accuracy: 2)
        XCTAssertEqual(late, original + 2400, accuracy: 2)
        assertSpans(studio.lanes[1].spans, [0 ... 2.0], accuracy: 0.06)
    }

    // MARK: Saving

    func testTrimAndAutoTrimOnAKnownSignal() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        // A second of silence, two of a tone, a second of silence.
        let tone = sine(440, 0.5)
        run(studio, 4.0, signal: { n in n >= 48000 && n < 144_000 ? tone(n) : 0 })
        stop(studio)
        let trim = try XCTUnwrap(studio.autoTrim())
        XCTAssertEqual(trim.lowerBound, 0.9, accuracy: 0.02)
        XCTAssertEqual(trim.upperBound, 3.3, accuracy: 0.02)
        studio.trim = trim
        let url = try await studio.save(name: "Trimmed")
        XCTAssertEqual(url.lastPathComponent, "Trimmed.m4a")
        let saved = try read(url)
        XCTAssertEqual(saved.rate, rate)
        XCTAssertEqual(Double(saved.samples.count) / rate, trim.upperBound - trim.lowerBound, accuracy: 0.001)
        XCTAssertEqual(peak(saved.samples), 0.5, accuracy: 0.005)
        // The silence before the tone is in the file: 0.1 s of it.
        XCTAssertLessThan(peak(Array(saved.samples[0 ..< 4000])), 0.001)
        XCTAssertEqual(studio.trim, trim)
        XCTAssertFalse(studio.unsaved)

        // Nothing over a threshold: no trim.
        studio.newRecording()
        studio.record()
        run(studio, 1.0, signal: { _ in 0 })
        stop(studio)
        XCTAssertNil(studio.autoTrim())
    }

    func testSaveMixesTheLanesAndReplacesTheEarlierSave() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        run(studio, 2.0, signal: sine(440, 0.5))
        stop(studio)
        studio.seek(to: 0)
        studio.record()
        run(studio, 2.0, signal: sine(440, 0.5))
        stop(studio)
        studio.setVolume(0.5, of: studio.lanes[1].id)

        let first = try await studio.save(name: "Idea")
        XCTAssertEqual(studio.name, "Idea")
        XCTAssertFalse(studio.unsaved)
        XCTAssertTrue(studio.lanes.allSatisfy(\.fresh.isEmpty))
        var saved = try read(first)
        XCTAssertEqual(saved.samples.count, Int(2 * rate), accuracy: 10)
        XCTAssertEqual(peak(saved.samples), 0.75, accuracy: 0.005)

        // Lanes that add up over full scale are turned down as a whole.
        for lane in studio.lanes { studio.setVolume(1.5, of: lane.id) }
        let second = try await studio.save(name: "Idea, louder")
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        saved = try read(second)
        XCTAssertEqual(peak(saved.samples), 0.99, accuracy: 0.005)
        await studio.refreshList().value
        XCTAssertEqual(studio.recordings.count, 1)
        XCTAssertEqual(studio.recordings[0].id, studio.recordingID)
        XCTAssertEqual(studio.recordings[0].file?.lastPathComponent, "Idea, louder.m4a")
        XCTAssertEqual(studio.recordings[0].peaks.count, 48)
        XCTAssertFalse(studio.recordings[0].unsaved)

        // Another recording can't take the name: it gets a number.
        studio.newRecording()
        studio.record()
        run(studio, 0.5, signal: sine(440, 0.5))
        stop(studio)
        let third = try await studio.save(name: "Idea, louder")
        XCTAssertEqual(third.lastPathComponent, "Idea, louder 2.m4a")
        XCTAssertEqual(studio.name, "Idea, louder 2")
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    }

    func testDeleteAndUndoDelete() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        run(studio, 0.5, signal: sine(440, 0.5))
        stop(studio)
        let url = try await studio.save(name: "Gone")
        let id = try XCTUnwrap(studio.recordingID)
        await studio.refreshList().value
        XCTAssertEqual(studio.recordings.map(\.id), [id])
        studio.delete(id)
        XCTAssertNil(studio.recordingID)
        XCTAssertTrue(studio.recordings.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folders.project(UUID(uuidString: id)!).path))
        studio.undoDelete()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        await studio.refreshList().value
        XCTAssertEqual(studio.recordings.map(\.id), [id])
        // Deleted for good once the screen closes.
        studio.delete(id)
        studio.close()
        studio.undoDelete()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: Drafts and old recordings

    func testDraftIsRecoveredAfterACrash() async throws {
        let crashed = await makeStudio()
        crashed.newRecording()
        crashed.record()
        run(crashed, 1.0, signal: { _ in 0.3 })
        // No pause: the app stopped while recording. The clip file has everything written so far.
        let id = try XCTUnwrap(crashed.recordingID)
        let json = try XCTUnwrap(RecordingProjectFile.load(folders.project(UUID(uuidString: id)!)))
        XCTAssertEqual(json.state.lanes.first?.clips.first?.frames, 0)
        XCTAssertEqual(json.state.lanes.first?.clips.first?.open, true)

        let relaunched = await makeStudio()
        let draft = try XCTUnwrap(relaunched.recordings.first { $0.id == id })
        XCTAssertTrue(draft.unsaved)
        XCTAssertNil(draft.file)
        XCTAssertEqual(draft.duration, 1.0, accuracy: 0.02)
        try await relaunched.open(id)
        assertSpans(relaunched.lanes[0].spans, [0 ... 1.0], accuracy: 0.02)
        XCTAssertEqual(value(playback(relaunched, from: 0, seconds: 0.9), at: 0.5), 0.3, accuracy: 0.001)
        XCTAssertGreaterThan(relaunched.peaks(lane: nil, columns: 4, in: 0 ... 1)[1], 0.5)
    }

    func testOpeningARecordingWithoutAProjectMakesOne() async throws {
        let url = try writeSong("Old idea.m4a", seconds: 1.5, signal: sine(440, 0.4))
        let studio = await makeStudio()
        let row = try XCTUnwrap(studio.recordings.first)
        XCTAssertEqual(row.id, "file:Old idea.m4a")
        XCTAssertEqual(row.name, "Old idea")
        XCTAssertEqual(row.duration, 1.5, accuracy: 0.001)
        XCTAssertEqual(row.file?.lastPathComponent, url.lastPathComponent)
        XCTAssertFalse(row.unsaved)
        // The row's waveform comes from the file, a moment later.
        for _ in 0 ..< 50 where studio.recordings.first?.peaks.isEmpty != false { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(studio.recordings.first?.peaks.count, 48)

        try await studio.open(row.id)
        let id = try XCTUnwrap(studio.recordingID)
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertEqual(studio.name, "Old idea")
        XCTAssertFalse(studio.unsaved)
        XCTAssertEqual(studio.lanes.map(\.name), ["First take"])
        assertSpans(studio.lanes[0].spans, [0 ... 1.5], accuracy: 0.001)
        XCTAssertTrue(studio.lanes[0].fresh.isEmpty)
        await studio.refreshList().value
        XCTAssertEqual(studio.recordings.map(\.id), [id])
        XCTAssertEqual(studio.recordings[0].file?.lastPathComponent, "Old idea.m4a")

        // Record at the end, and Save replaces the file.
        studio.seek(to: 1.5)
        studio.record()
        run(studio, 0.5, signal: sine(440, 0.4))
        stop(studio)
        assertSpans(studio.lanes[0].fresh, [1.5 ... 2.0], accuracy: 0.015)
        let saved = try await studio.save(name: "Old idea")
        XCTAssertEqual(saved.lastPathComponent, "Old idea.m4a")
        XCTAssertEqual(Double(try read(saved).samples.count) / rate, 2.0, accuracy: 0.015)

        // Opened again by its old id, the project that saved the file is the one that opens.
        try await studio.open("file:Old idea.m4a")
        XCTAssertEqual(studio.recordingID, id)
    }

    // MARK: Plans and names

    func testRecordingPlans() {
        var state = ProjectState()
        var plan = state.plan(at: 3, mode: .overdub, loop: nil, preRoll: 2, rate: rate)
        XCTAssertEqual(state.lanes.map(\.name), ["First take"])
        XCTAssertEqual(plan.start, 0)
        XCTAssertEqual(plan.preRoll, 0)
        XCTAssertFalse(plan.alongside)
        state.lanes[0].clips = [ProjectClip(id: UUID(), file: "a.pcm", start: 0, frames: 480_000)]

        plan = state.plan(at: 9.98, mode: .overdub, loop: nil, preRoll: 2, rate: rate)
        XCTAssertEqual(plan.lane, state.lanes[0].id)
        XCTAssertEqual(plan.start, 480_000)
        XCTAssertFalse(plan.alongside)

        plan = state.plan(at: 1, mode: .overdub, loop: nil, preRoll: 2, rate: rate)
        XCTAssertEqual(state.lanes.last?.name, "Overdub 1")
        XCTAssertTrue(plan.newLane)
        XCTAssertEqual(plan.preRoll, 48000)
        XCTAssertTrue(plan.alongside)

        plan = state.plan(at: 4, mode: .replace, loop: 2 ... 3, preRoll: 2, rate: rate)
        XCTAssertEqual(plan.lane, state.selectedLane)
        XCTAssertEqual(plan.start, 96000)
        XCTAssertEqual(plan.preRoll, 96000)
        XCTAssertEqual(plan.loop, 96000 ..< 144_000)
        XCTAssertEqual(state.takes.count, 1)

        state.lanes.removeAll { $0.name == "Overdub 1" }
        state.lanes.append(ProjectLane(id: UUID(), name: "Overdub 4"))
        XCTAssertEqual(state.nextOverdubName, "Overdub 5")
    }

    func testPiecesCoverEarlierClips() {
        let lane = UUID(), group = UUID()
        var state = ProjectState()
        state.lanes = [ProjectLane(id: lane, name: "First take", clips: [
            ProjectClip(id: UUID(), file: "a", start: 0, frames: 1000),
            ProjectClip(id: UUID(), file: "b", start: 200, frames: 300),
            ProjectClip(id: UUID(), file: "t0", start: 600, frames: 100, takes: group, take: 0),
            ProjectClip(id: UUID(), file: "t1", start: 600, frames: 100, takes: group, take: 1),
        ])]
        state.takes = [ProjectTakes(id: group, lane: lane, start: 600, end: 700, count: 2, chosen: 0)]
        let pieces = state.pieces(of: state.lanes[0])
        XCTAssertEqual(pieces.map(\.file), ["a", "b", "a", "t0", "a"])
        XCTAssertEqual(pieces.map(\.start), [0, 200, 500, 600, 700])
        XCTAssertEqual(pieces.map(\.offset), [0, 0, 500, 0, 700])
        XCTAssertEqual(state.endFrame(), 1000)
        state.compact()
        XCTAssertEqual(state.lanes[0].clips.map(\.file), ["a", "b", "a", "t0", "a"])
        XCTAssertEqual(Set(state.lanes[0].clips.map(\.id)).count, 5)
        XCTAssertTrue(state.takes.isEmpty)
        XCTAssertEqual(state.files, ["a", "b", "t0"])
    }

    func testSuggestedNames() {
        var file = RecordingProjectFile(id: UUID(), rate: rate, number: 4)
        XCTAssertEqual(file.suggestedName, "Recording 4")
        file.state.key = "Am"
        file.state.bpm = 92.4
        XCTAssertEqual(file.suggestedName, "A minor · 92 BPM")
        file.state.key = "F#"
        file.state.bpm = nil
        XCTAssertEqual(file.suggestedName, "F♯ major")
        XCTAssertEqual(LiveRecordingStudio.fileName(" a/b:c ", fallback: "x"), "a-b-c")
        XCTAssertEqual(LiveRecordingStudio.fileName("  ", fallback: "A minor"), "A minor")
    }

    // MARK: Live values

    func testLevelBandsClippingAndTuner() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        XCTAssertEqual(studio.state, .paused)
        // An A held 6 cents flat at −10 dBFS.
        let flat = 220 * pow(2, -6.0 / 1200)
        run(studio, 0.4, signal: sine(flat, 0.3))
        let reading = try XCTUnwrap(studio.tuner)
        XCTAssertEqual(reading.note, "A")
        XCTAssertEqual(reading.octave, 3)
        XCTAssertEqual(reading.cents, -6, accuracy: 1.5)
        XCTAssertEqual(reading.frequency, flat, accuracy: 0.5)
        run(studio, 0.4, signal: sine(233.08, 0.3))
        XCTAssertEqual(studio.tuner?.note, "B♭")
        run(studio, 0.4, signal: sine(277.18, 0.3))
        XCTAssertEqual(studio.tuner?.note, "C♯")
        // Too quiet for a note.
        run(studio, 0.5, signal: sine(220, 0.002))
        XCTAssertNil(studio.tuner)

        // A sine at 0.1 has an RMS of −23 dBFS.
        run(studio, 0.3, signal: sine(1000, 0.1))
        XCTAssertEqual(studio.level, Float((60 - 23.0) / 60), accuracy: 0.03)
        let bands = studio.bands
        XCTAssertEqual(bands.count, 16)
        XCTAssertEqual(bands.firstIndex(of: bands.max()!), 8)
        XCTAssertFalse(studio.clipping)

        run(studio, 0.1, signal: { n in n % 2 == 0 ? 1 : -1 })
        XCTAssertTrue(studio.clipping)
        run(studio, 0.7, signal: { _ in 0 })
        XCTAssertFalse(studio.clipping)
        XCTAssertLessThan(studio.level, 0.05)

        // No tuner while recording.
        studio.record()
        run(studio, 0.4, signal: sine(220, 0.3))
        XCTAssertNil(studio.tuner)
        stop(studio)
    }

    func testGainIsAppliedToTheRecording() async throws {
        let studio = await makeStudio()
        studio.gain = 6
        studio.newRecording()
        studio.record()
        run(studio, 0.5, signal: { _ in 0.1 })
        stop(studio)
        XCTAssertEqual(value(playback(studio, from: 0, seconds: 0.4), at: 0.2), 0.1 * pow(10, 6 / 20), accuracy: 0.001)
        studio.gain = 40
        XCTAssertEqual(studio.gain, 12)
    }

    // MARK: Real time

    /// The debug input in place of the microphone, through AVAudioEngine and the render thread.
    func testDebugInputRecordsInRealTime() async throws {
        let tone = sine(440, 0.4)
        StudioDebugInput.override = StudioDebugInput.Source(samples: (0 ..< 48000).map(tone), rate: rate)
        let studio = LiveRecordingStudio(output: .device, folders: folders)
        await studio.startup?.value
        studio.newRecording()
        studio.record()
        guard studio.failure == nil else { throw XCTSkip("the simulator's output didn't start: \(String(describing: studio.failure))") }
        try await Task.sleep(for: .seconds(1.2))
        XCTAssertEqual(studio.state, .recording)
        XCTAssertGreaterThan(studio.duration, 1.0)
        XCTAssertGreaterThan(studio.level, 0.5)
        studio.pause()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(studio.lanes.count, 1)
        let length = studio.lanes[0].spans.last?.upperBound ?? 0
        XCTAssertEqual(length, 1.2, accuracy: 0.25)
        XCTAssertGreaterThan(studio.peaks(lane: nil, columns: 4, in: 0 ... 1)[2], 0.8)
        let url = try await studio.save(name: "Real time")
        XCTAssertEqual(Double(try read(url).samples.count) / 48000, length, accuracy: 0.05)
        studio.close()
    }
}
