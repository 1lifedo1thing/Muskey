import AVFoundation
@testable import Muskey
import XCTest

/// The sound kinds of the recording screen: the clips heard as they record, a lane put together from its clips, the
/// taps and edge drags, the sensitivity, the kind heard now, what Save keeps, and a clip heard again after a crash. Most
/// tests score the classifier's windows by their loudness, so a signal's amplitude says what it is heard as; the last
/// ones run Apple's classifier on real speech and music that live outside the repository.
@MainActor
final class RecordingSoundTests: XCTestCase {
    private let rate = 48000.0
    private let block = 480
    private var root: URL!
    private var folders: StudioFolders!
    private var savedDefaults: [String: Any] = [:]
    private let defaultsKeys = [LiveRecordingStudio.preRollKey, LiveRecordingStudio.gainKey, LiveRecordingStudio.monitorKey,
                                LiveRecordingStudio.voiceIsolationKey, LiveRecordingStudio.sensitivityKey]

    /// Amplitudes of sines that the made-up scores hear as each kind.
    private let music: Float = 0.6
    private let weakMusic: Float = 0.5
    private let speech: Float = 0.25
    private let noise: Float = 0.03

    /// Windows scored by their RMS: music from 0.4 (sure) or 0.3 (unsure), speech from 0.1, noise from 0.005, then
    /// silence.
    private static let byLoudness: @Sendable (UnsafeBufferPointer<Float>) -> WindowScorer.Scores = { samples in
        var squares: Float = 0
        for sample in samples { squares += sample * sample }
        let rms = (squares / Float(max(1, samples.count))).squareRoot()
        if rms >= 0.4 { return (0.95, 0.05, 0) }
        if rms >= 0.3 { return (0.6, 0.05, 0) }
        if rms >= 0.1 { return (0.1, 0.9, 0) }
        if rms >= 0.005 { return (0.1, 0.1, 0) }
        return (0, 0, 0.9)
    }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "sound-tests-\(UUID().uuidString)")
        folders = StudioFolders(projects: root.appending(path: "Projects"), recordings: root.appending(path: "Recordings"))
        try FileManager.default.createDirectory(at: folders.recordings, withIntermediateDirectories: true)
        for key in defaultsKeys { savedDefaults[key] = UserDefaults.standard.object(forKey: key) }
        for key in defaultsKeys { UserDefaults.standard.removeObject(forKey: key) }
        WindowScorer.override = .fake(Self.byLoudness)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        for key in defaultsKeys { UserDefaults.standard.set(savedDefaults[key], forKey: key) }
        WindowScorer.override = nil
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

    /// Runs the transport for `seconds` while the microphone hears `signal(n)` for frame n of the run.
    private func run(_ studio: LiveRecordingStudio, _ seconds: Double, from start: Int = 0, signal: (Int) -> Float) {
        var n = 0
        while n < Int(seconds * rate) {
            let (host, _) = studio.manualRender(block)
            studio.manualFeed((0 ..< block).map { signal(start + n + $0) }, host: host)
            n += block
        }
    }

    private func stop(_ studio: LiveRecordingStudio) {
        studio.pause()
        let (host, _) = studio.manualRender(block)
        studio.manualFeed([Float](repeating: 0, count: block), host: host + ticks(0.2))
    }

    private func sine(_ amplitude: Float, _ frequency: Double = 440) -> (Int) -> Float {
        { n in amplitude * Float(sin(2 * .pi * frequency * Double(n) / self.rate)) }
    }

    /// Parts one after the other, each `(seconds, amplitude)`.
    private func parts(_ parts: [(Double, Float)]) -> (Int) -> Float {
        var bounds: [(end: Int, amplitude: Float)] = []
        var end = 0
        for (seconds, amplitude) in parts {
            end += Int(seconds * rate)
            bounds.append((end, amplitude))
        }
        return { n in
            let amplitude = bounds.first { n < $0.end }?.amplitude ?? 0
            return amplitude * Float(sin(2 * .pi * 440 * Double(n) / self.rate))
        }
    }

    private func kind(_ analysis: RecordingAnalysis, at seconds: Double) -> SoundKind {
        analysis.kind(at: Int(seconds / RecordingAnalysis.cell))
    }

    private func assertRanges(_ ranges: [ClosedRange<Double>], _ expected: [ClosedRange<Double>], accuracy: Double,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(ranges.count, expected.count, "\(ranges)", file: file, line: line)
        for (range, want) in zip(ranges, expected) {
            XCTAssertEqual(range.lowerBound, want.lowerBound, accuracy: accuracy, "\(ranges)", file: file, line: line)
            XCTAssertEqual(range.upperBound, want.upperBound, accuracy: accuracy, "\(ranges)", file: file, line: line)
        }
    }

    private func read(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    private func peak(_ samples: ArraySlice<Float>) -> Float { samples.map(abs).max() ?? 0 }

    private func seconds(_ ranges: [ClosedRange<Double>]) -> Double { ranges.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }

    private func project(_ studio: LiveRecordingStudio) throws -> RecordingProjectFile {
        let id = try XCTUnwrap(studio.recordingID.flatMap(UUID.init(uuidString:)))
        return try XCTUnwrap(RecordingProjectFile.load(folders.project(id)))
    }

    private func wait(_ condition: () -> Bool, seconds: Double = 20) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// A made-up clip analysis: `kinds` one per quarter second, as music, speech, noise or silence scores.
    private func clipAnalysis(_ kinds: [SoundKind], levels: [Float]? = nil) -> RecordingAnalysis {
        var analysis = RecordingAnalysis(rate: rate)
        for (i, kind) in kinds.enumerated() {
            analysis.addCell(level: levels?[i] ?? (kind == .silence ? -80 : -12))
            let scores: (Float, Float, Float) = switch kind {
            case .music: (0.95, 0.05, 0)
            case .speech: (0.1, 0.9, 0)
            case .noise: (0.1, 0.1, 0)
            case .silence: (0, 0, 0.9)
            }
            analysis.music[i] = scores.0
            analysis.speech[i] = scores.1
            analysis.silence[i] = scores.2
        }
        return analysis
    }

    private func frames(_ seconds: Double) -> Int64 { Int64(seconds * rate) }

    // MARK: Lanes from clips

    func testLaneIsPutTogetherFromTheClipsThatPlay() {
        let lane = UUID(), group = UUID()
        var state = ProjectState()
        state.lanes = [ProjectLane(id: lane, name: "First take", clips: [
            ProjectClip(id: UUID(), file: "base", start: 0, frames: frames(8)),
            // Replace over 4–6 s, from the middle of its file.
            ProjectClip(id: UUID(), file: "over", start: frames(4), offset: frames(1), frames: frames(2)),
            ProjectClip(id: UUID(), file: "t0", start: frames(6), frames: frames(2), takes: group, take: 0),
            ProjectClip(id: UUID(), file: "t1", start: frames(6), frames: frames(2), takes: group, take: 1),
        ])]
        state.takes = [ProjectTakes(id: group, lane: lane, start: frames(6), end: frames(8), count: 2, chosen: 1)]
        let over = clipAnalysis([SoundKind](repeating: .speech, count: 12), levels: (0 ..< 12).map { -10 - Float($0) })
        // The second take was heard for one second only: the rest is still to come.
        let sounds: [String: RecordingAnalysis] = [
            "base": clipAnalysis([SoundKind](repeating: .music, count: 32)),
            "over": over,
            "t0": clipAnalysis([SoundKind](repeating: .silence, count: 8)),
            "t1": clipAnalysis([SoundKind](repeating: .noise, count: 4)),
        ]
        let build = { (state: ProjectState) in
            StudioSound.lane(state.pieces(of: state.lanes[0]), rate: self.rate, cells: StudioSound.cells(10), sensitivity: RecordingSensitivity(),
                             edits: []) { sounds[$0] }
        }
        var analysis = build(state)
        XCTAssertEqual(analysis.levels.count, 40)
        XCTAssertEqual(kind(analysis, at: 1), .music)
        XCTAssertEqual(kind(analysis, at: 3.9), .music)
        XCTAssertEqual(kind(analysis, at: 4.1), .speech)
        XCTAssertEqual(kind(analysis, at: 5.9), .speech)
        // 5.125 s is 1.125 s into the Replace clip, 2.125 s into its file: the file's ninth quarter second.
        XCTAssertEqual(analysis.levels[20], -18)
        XCTAssertEqual(kind(analysis, at: 6.5), .noise)
        // The chosen take wasn't heard past its first second yet.
        XCTAssertEqual(analysis.music[Int(7.5 / 0.25)], -1)
        // Silent where the lane has no audio, and scored there.
        XCTAssertEqual(kind(analysis, at: 9), .silence)
        XCTAssertEqual(analysis.music[38], 0)
        XCTAssertEqual(analysis.regions().count, 1)
        XCTAssertEqual(analysis.regions()[0].lowerBound, 0, accuracy: 0.001)
        XCTAssertEqual(analysis.regions()[0].upperBound, 4, accuracy: 0.001)

        state.takes[0].chosen = 0
        analysis = build(state)
        XCTAssertEqual(kind(analysis, at: 6.5), .silence)
        XCTAssertEqual(kind(analysis, at: 7.5), .silence)
        XCTAssertEqual(analysis.music[30], 0)
    }

    func testKeptIsTheTimeWhereAnyLaneKeepsAPart() {
        // Lane A: music 0–3 s and 6–10 s. Lane B: music 2–5 s.
        let a = clipAnalysis([SoundKind](repeating: .music, count: 12) + [SoundKind](repeating: .speech, count: 12)
            + [SoundKind](repeating: .music, count: 16))
        let b = clipAnalysis([SoundKind](repeating: .silence, count: 8) + [SoundKind](repeating: .music, count: 12)
            + [SoundKind](repeating: .silence, count: 20))
        assertRanges(StudioSound.kept([a, b], in: 0 ... 10), [0 ... 5, 6 ... 10], accuracy: 0.001)
        assertRanges(StudioSound.kept([a, b], in: 1 ... 8), [1 ... 5, 6 ... 8], accuracy: 0.001)
        XCTAssertTrue(StudioSound.kept([a, b], in: 5 ... 6).isEmpty)
        XCTAssertTrue(StudioSound.kept([], in: 0 ... 10).isEmpty)

        // Edits where new audio was recorded go; the rest of them stays.
        let edits = [RecordingAnalysis.Edit(start: 1, end: 5, include: false), RecordingAnalysis.Edit(start: 6, end: 7, include: true)]
        let cut = StudioSound.cutting(edits, 2 ... 3)
        XCTAssertEqual(cut, [.init(start: 1, end: 2, include: false), .init(start: 3, end: 5, include: false), .init(start: 6, end: 7, include: true)])
        XCTAssertEqual(StudioSound.cutting(edits, 0 ... 10), [])
    }

    func testCutJoinsTheKeptPartsAndMutesWhatALaneLeavesOut() {
        // Two lanes of constant samples: 0.5 and 0.25, for 4 seconds.
        let first = [Float](repeating: 0.5, count: Int(4 * rate)), second = [Float](repeating: 0.25, count: Int(4 * rate))
        let cut = StudioCut(kept: [0 ... 1, 2 ... 4], lanes: [[0 ... 4], [0 ... 1, 3 ... 4]], rate: rate)
        XCTAssertEqual(cut.parts, [0 ..< 48000, 96000 ..< 192_000])
        XCTAssertEqual(cut.mutes[0], [])
        XCTAssertEqual(cut.mutes[1], [96000 ..< 144_000])
        XCTAssertEqual(cut.frames, 144_000)
        var out: [Float] = []
        first.withUnsafeBufferPointer { a in
            second.withUnsafeBufferPointer { b in
                let lanes = [RenderLane(volume: 1, pieces: [RenderPiece(start: 0, frames: Int64(a.count), samples: a.baseAddress!)]),
                             RenderLane(volume: 1, pieces: [RenderPiece(start: 0, frames: Int64(b.count), samples: b.baseAddress!)])]
                StudioMixdown.forEachChunk(lanes, cut: cut, rate: rate) { samples, count in
                    out.append(contentsOf: UnsafeBufferPointer(start: samples, count: count))
                }
            }
        }
        XCTAssertEqual(out.count, 144_000)
        let fade = Int(rate * 0.015)
        // The first part fades out at its end and the second fades in at its start, over 15 ms each.
        XCTAssertEqual(out[100], 0.75, accuracy: 0.001)
        XCTAssertEqual(out[48000 - fade - 10], 0.75, accuracy: 0.001)
        XCTAssertEqual(out[47999], 0, accuracy: 0.001)
        XCTAssertEqual(out[48000 - fade / 2], 0.375, accuracy: 0.01)
        XCTAssertEqual(out[48000], 0, accuracy: 0.001)
        // The second lane is muted for the first second of the second part, then fades back in where it keeps a part.
        XCTAssertEqual(out[48000 + fade + 10], 0.5, accuracy: 0.001)
        XCTAssertEqual(out[48000 + 24000], 0.5, accuracy: 0.001)
        XCTAssertEqual(out[96000 - 1], 0.5 + 0.25 * Float(fade) / Float(fade + 1), accuracy: 0.001)
        XCTAssertEqual(out[96000 - fade / 2], 0.5 + 0.125, accuracy: 0.01)
        XCTAssertEqual(out[96000 + 100], 0.75, accuracy: 0.001)
        // Nothing to join at the end of the last part. (A clip fades in and out over its first and last few frames.)
        XCTAssertEqual(out[143_999 - 100], 0.75, accuracy: 0.001)
        // A cut of one part is the plain mix.
        XCTAssertEqual(StudioCut.whole(0 ..< 10).parts, [0 ..< 10])
    }

    // MARK: Hearing while recording

    func testEachClipIsHeardAsItRecords() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        let signal = parts([(4, music), (4, speech), (2, 0), (4, music)])
        run(studio, 6, signal: signal)
        let lane = try XCTUnwrap(studio.lanes.first?.id)
        let live = try XCTUnwrap(studio.analysis(of: lane))
        XCTAssertEqual(live.levels.count, 24)
        XCTAssertEqual(kind(live, at: 2), .music)
        XCTAssertEqual(kind(live, at: 4.5), .speech)
        // The newest quarter seconds wait for their window.
        XCTAssertEqual(live.music.last, -1)
        // The analysis beside the clip was saved after five seconds.
        let clip = try XCTUnwrap(try project(studio).state.lanes.first?.clips.first)
        let clipURL = folders.project(try project(studio).id).appending(path: clip.file)
        XCTAssertEqual(StudioSound.load(clipURL)?.levels.count, 20)

        run(studio, 8, from: Int(6 * rate), signal: signal)
        stop(studio)
        let analysis = try XCTUnwrap(studio.analysis(of: lane))
        XCTAssertEqual(analysis.duration, 14, accuracy: 0.26)
        for t in stride(from: 0.5, to: 3.5, by: 0.25) { XCTAssertEqual(kind(analysis, at: t), .music, "\(t)") }
        for t in stride(from: 4.75, to: 7.25, by: 0.25) { XCTAssertEqual(kind(analysis, at: t), .speech, "\(t)") }
        for t in stride(from: 8.75, to: 9.25, by: 0.25) { XCTAssertEqual(kind(analysis, at: t), .silence, "\(t)") }
        for t in stride(from: 10.75, to: 13, by: 0.25) { XCTAssertEqual(kind(analysis, at: t), .music, "\(t)") }
        // The first quarter second and the last moment of a clip are never in the middle half of a window, as on the Mac.
        assertRanges(studio.kept, [0.25 ... 4, 10 ... 13], accuracy: 0.8)
        // At the end, the whole clip is saved beside it.
        let saved = try XCTUnwrap(StudioSound.load(clipURL))
        XCTAssertEqual(Double(saved.levels.count), 56, accuracy: 1)
        XCTAssertEqual(Array(saved.music.prefix(54)), Array(analysis.music.prefix(54)))
    }

    func testTapsAndEdgesChangeOneLaneAndAreSaved() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        run(studio, 6, signal: sine(music))
        stop(studio)
        studio.seek(to: 0)
        studio.mode = .overdub
        studio.record()
        run(studio, 6, signal: sine(speech, 660))
        stop(studio)
        XCTAssertEqual(studio.lanes.count, 2)
        let (first, second) = (studio.lanes[0].id, studio.lanes[1].id)
        assertRanges(try XCTUnwrap(studio.analysis(of: first)).regions(), [0.25 ... 6], accuracy: 0.3)
        XCTAssertTrue(try XCTUnwrap(studio.analysis(of: second)).regions().isEmpty)
        _ = try await studio.save(name: "Two lanes")
        XCTAssertFalse(studio.unsaved)

        // A tap on the speech of the overdub keeps it there, and only there.
        studio.deleteLane(second)
        studio.undoDeleteLane()
        let third = UUID()
        studio.togglePart(of: second, at: 3)
        assertRanges(try XCTUnwrap(studio.analysis(of: second)).regions(), [0.25 ... 6], accuracy: 0.3)
        assertRanges(try XCTUnwrap(studio.analysis(of: first)).regions(), [0.25 ... 6], accuracy: 0.3)
        XCTAssertTrue(studio.unsaved)
        studio.togglePart(of: third, at: 3)
        var saved = try project(studio)
        XCTAssertEqual(saved.state.lanes[1].edits?.count, 1)
        XCTAssertEqual(saved.state.lanes[1].edits?.first?.include, true)
        XCTAssertNil(saved.state.lanes[0].edits)

        // A drag of the end of the first lane's part leaves out what is after it.
        studio.deleteLane(second)
        XCTAssertEqual(studio.lanes.count, 1)
        let region = try XCTUnwrap(studio.analysis(of: first)?.regions().first)
        studio.moveEdge(of: first, part: region, start: false, to: 4)
        assertRanges(try XCTUnwrap(studio.analysis(of: first)).regions(), [region.lowerBound ... 4], accuracy: 0.01)
        // The edit ended the Undo of the deleted lane.
        studio.undoDeleteLane()
        XCTAssertEqual(studio.lanes.count, 1)
        saved = try project(studio)
        XCTAssertEqual(saved.state.lanes[0].edits?.last?.start ?? 0, 4, accuracy: 0.01)

        // Nothing changes while recording.
        studio.seek(to: 6)
        studio.record()
        run(studio, 0.5, signal: sine(music))
        let before = studio.analysis(of: first)?.edits
        studio.togglePart(of: first, at: 1)
        XCTAssertEqual(studio.analysis(of: first)?.edits, before)
        stop(studio)

        // Discard brings back the edits of the last save.
        studio.discard()
        let reopened = try XCTUnwrap(studio.recordings.first?.id)
        try await studio.open(reopened)
        XCTAssertEqual(studio.lanes.count, 2)
        XCTAssertTrue(try XCTUnwrap(studio.analysis(of: studio.lanes[1].id)).regions().isEmpty)
    }

    func testRecordedOverAPartForgetsItsEdits() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        run(studio, 8, signal: sine(music))
        stop(studio)
        let lane = studio.lanes[0].id
        studio.togglePart(of: lane, at: 4)
        XCTAssertTrue(try XCTUnwrap(studio.analysis(of: lane)).regions().isEmpty)
        // Replace from 2 to 4 s: the new audio is heard as it is.
        studio.mode = .replace
        studio.seek(to: 2)
        studio.record()
        run(studio, 2, from: Int(2 * rate), signal: sine(music))
        stop(studio)
        let edits = try XCTUnwrap(try project(studio).state.lanes[0].edits)
        XCTAssertFalse(edits.contains { $0.start < 3.9 && $0.end > 2.1 }, "\(edits)")
        XCTAssertEqual(kind(try XCTUnwrap(studio.analysis(of: lane)), at: 3), .music)
    }

    func testSensitivitySortsAgainAndCarriesToTheNextRecording() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        XCTAssertEqual(studio.sensitivity, RecordingSensitivity())
        studio.record()
        run(studio, 5, signal: sine(weakMusic))
        stop(studio)
        _ = try await studio.save(name: "Unsure")
        let lane = studio.lanes[0].id
        // An unsure 0.6 is music while Noise asks for 0.55, and not once it asks for 0.65.
        XCTAssertFalse(studio.kept.isEmpty)
        var sensitivity = studio.sensitivity
        sensitivity.noise = 0.7
        studio.sensitivity = sensitivity
        XCTAssertTrue(studio.kept.isEmpty)
        XCTAssertEqual(kind(try XCTUnwrap(studio.analysis(of: lane)), at: 2), .noise)
        XCTAssertTrue(studio.unsaved)
        XCTAssertEqual(LiveRecordingStudio.lastSensitivity, sensitivity)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(try project(studio).state.sensitivity, sensitivity)

        studio.newRecording()
        XCTAssertEqual(studio.sensitivity, sensitivity)
        studio.record()
        run(studio, 1, signal: sine(weakMusic))
        stop(studio)
        XCTAssertEqual(try project(studio).state.sensitivity, sensitivity)
    }

    func testHearingAndMarksFollowTheMicrophone() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        XCTAssertNil(studio.hearing)
        XCTAssertTrue(studio.marks.isEmpty)
        // Paused: the microphone is heard all the same.
        run(studio, 2, signal: sine(speech))
        XCTAssertEqual(studio.hearing, .speech)
        // −15 dBFS sits past the Silence bar, a music score of 0.1 under the Noise bar's start, a speech score of 0.9
        // past the Speech bar's end.
        XCTAssertEqual(studio.marks[.silence] ?? -1, 1, accuracy: 0.001)
        XCTAssertEqual(studio.marks[.noise] ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(studio.marks[.speech] ?? -1, 0, accuracy: 0.001)
        run(studio, 2, signal: sine(noise))
        XCTAssertEqual(studio.hearing, .noise)
        // −33.5 dBFS: past the middle of the Silence bar.
        XCTAssertEqual(studio.marks[.silence] ?? -1, (60 - 33.5) / 30, accuracy: 0.02)
        run(studio, 2, signal: { _ in 0 })
        XCTAssertEqual(studio.hearing, .silence)
        studio.record()
        run(studio, 2, signal: sine(music))
        XCTAssertEqual(studio.hearing, .music)
        stop(studio)
        studio.seek(to: 0)
        studio.play()
        XCTAssertNil(studio.hearing)
        XCTAssertTrue(studio.marks.isEmpty)
        run(studio, 1, signal: sine(speech))
        XCTAssertNil(studio.hearing)
        studio.pause()
        XCTAssertNil(studio.hearing)
        run(studio, 2, signal: sine(noise))
        XCTAssertEqual(studio.hearing, .noise)
        // A higher Silence takes the quiet noise as silence at once, and the marks stay where the sound sits.
        let marks = studio.marks
        var sensitivity = studio.sensitivity
        sensitivity.silence = 0.9
        studio.sensitivity = sensitivity
        XCTAssertEqual(studio.marks, marks)
        XCTAssertEqual(studio.hearing, .silence)
    }

    // MARK: Save

    func testSaveKeepsOnlyTheKeptPartsJoinedAndMuted() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        run(studio, 12, signal: parts([(4, music), (4, speech), (4, music)]))
        stop(studio)
        studio.seek(to: 0)
        studio.mode = .overdub
        studio.record()
        run(studio, 12, signal: sine(0.15, 660))
        stop(studio)
        XCTAssertEqual(studio.lanes.count, 2)
        let kept = studio.kept
        assertRanges(kept, [0.25 ... 4, 8 ... 11.5], accuracy: 0.8)

        var url = try await studio.save(name: "Kept")
        var saved = try read(url)
        XCTAssertEqual(saved.count, Int(StudioCut(kept: kept, lanes: [], rate: rate).frames))
        XCTAssertEqual(Double(saved.count) / rate, seconds(kept), accuracy: 0.001)
        // The overdub keeps nothing, so it is muted: only the first lane's music is heard.
        let join = Int(((kept[0].upperBound - kept[0].lowerBound) * rate).rounded())
        XCTAssertEqual(peak(saved[Int(0.5 * rate) ..< join - Int(0.5 * rate)]), music, accuracy: 0.01)
        XCTAssertEqual(peak(saved[join + Int(0.5 * rate) ..< saved.count - Int(0.5 * rate)]), music, accuracy: 0.01)
        // Joined with 15 ms fades.
        XCTAssertLessThan(abs(saved[join - 1]), 0.01)
        XCTAssertLessThan(abs(saved[join]), 0.01)
        XCTAssertLessThan(peak(saved[join - 100 ..< join + 100]), 0.15)
        XCTAssertGreaterThan(peak(saved[join - 2000 ..< join - 1000]), 0.55)

        // The overdub's speech kept by a tap: everything is kept, and the first lane is muted where it has speech.
        studio.togglePart(of: studio.lanes[1].id, at: 6)
        assertRanges(studio.kept, [0.25 ... 11.5], accuracy: 0.8)
        url = try await studio.save(name: "Kept")
        saved = try read(url)
        XCTAssertEqual(Double(saved.count) / rate, seconds(studio.kept), accuracy: 0.001)
        let offset = studio.kept[0].lowerBound
        let at = { (t: Double) in Int((t - offset) * self.rate) }
        // Both lanes where both keep a part: past what the music alone reaches.
        XCTAssertGreaterThan(peak(saved[at(1) ..< at(3)]), music + 0.08)
        XCTAssertEqual(peak(saved[at(5.5) ..< at(6.5)]), 0.15, accuracy: 0.01)
        XCTAssertGreaterThan(peak(saved[at(9) ..< at(11)]), music + 0.08)

        // Nothing kept anywhere: the whole trim, as before.
        studio.togglePart(of: studio.lanes[1].id, at: 6)
        for part in try XCTUnwrap(studio.analysis(of: studio.lanes[0].id)).regions() { studio.togglePart(of: studio.lanes[0].id, at: part.lowerBound + 0.5) }
        XCTAssertTrue(studio.kept.isEmpty)
        studio.trim = 1 ... 11
        url = try await studio.save(name: "Kept")
        XCTAssertEqual(Double(try read(url).count) / rate, 10, accuracy: 0.001)
    }

    // MARK: Crashes and old projects

    func testClipAnalysisIsHeardAgainAfterACrash() async throws {
        let crashed = await makeStudio()
        crashed.newRecording()
        crashed.record()
        run(crashed, 7, signal: parts([(3, speech), (4, music)]))
        // No pause: the app stopped while recording, five seconds after the analysis was last saved.
        let file = try project(crashed)
        let clip = try XCTUnwrap(file.state.lanes.first?.clips.first)
        let clipURL = folders.project(file.id).appending(path: clip.file)
        XCTAssertEqual(StudioSound.load(clipURL)?.levels.count, 20)
        XCTAssertNil(StudioSound.saved(for: clipURL, rate: rate))

        let relaunched = await makeStudio()
        try await relaunched.open(file.id.uuidString)
        let lane = try XCTUnwrap(relaunched.lanes.first?.id)
        await wait { (relaunched.analysis(of: lane)?.music.prefix(26).filter { $0 < 0 }.count ?? 99) <= 1 }
        let analysis = try XCTUnwrap(relaunched.analysis(of: lane))
        XCTAssertEqual(analysis.levels.count, 28)
        XCTAssertEqual(kind(analysis, at: 1.5), .speech)
        XCTAssertEqual(kind(analysis, at: 5.5), .music)
        XCTAssertEqual(StudioSound.load(clipURL)?.levels.count, 28)
        XCTAssertNotNil(StudioSound.saved(for: clipURL, rate: rate))

        // Missing altogether, as in a project from before the sound kinds.
        relaunched.close()
        try FileManager.default.removeItem(at: StudioSound.url(clipURL))
        let again = await makeStudio()
        try await again.open(file.id.uuidString)
        await wait { (again.analysis(of: lane)?.music.prefix(26).filter { $0 < 0 }.count ?? 99) <= 1 }
        XCTAssertEqual(kind(try XCTUnwrap(again.analysis(of: lane)), at: 5.5), .music)
        XCTAssertNotNil(StudioSound.saved(for: clipURL, rate: rate))
    }

    // MARK: Apple's classifier

    /// Speech to 7.8 s, silence to 11.8 s, music to 41.8 s, speech to 46.7 s, music to 66.6 s, then silence.
    private let micTest: [(kind: SoundKind, range: ClosedRange<Double>)] = [
        (.speech, 0 ... 7.8), (.silence, 7.8 ... 11.8), (.music, 11.8 ... 41.8), (.speech, 41.8 ... 46.7), (.music, 46.7 ... 66.6),
        (.silence, 66.6 ... 72.5),
    ]

    private func realAudio(_ name: String) throws -> [Float] {
        guard let folder = ProcessInfo.processInfo.environment["MUSKEY_MIC_AUDIO"] else {
            throw XCTSkip("set TEST_RUNNER_MUSKEY_MIC_AUDIO to the folder with \(name), which is never committed")
        }
        let source = URL(fileURLWithPath: folder).appending(path: name)
        guard FileManager.default.fileExists(atPath: source.path) else { throw XCTSkip("\(name) isn't in \(folder)") }
        let copy = root.appending(path: name)
        try FileManager.default.copyItem(at: source, to: copy)
        let (samples, fileRate) = try XCTUnwrap(EssentiaAnalyzer.mono(copy, seconds: 600))
        XCTAssertEqual(fileRate, rate)
        return samples
    }

    private func requireClassifier() throws {
        let scorer = WindowScorer(rate: rate, source: .classifier)
        let silence = [Float](repeating: 0, count: Int(2 * rate))
        let windows = silence.withUnsafeBufferPointer { scorer.feed($0) }
        if windows.isEmpty { throw XCTSkip("Apple's sound classifier doesn't run here") }
    }

    /// Each part of the file, a second in from its ends: speech and silence are heard as what they are and are left out,
    /// and music is kept, its short bits of other kinds (a sung line, a drum break) included.
    private func assertKinds(_ analysis: RecordingAnalysis, file: StaticString = #filePath, line: UInt = #line) {
        let included = analysis.included()
        for part in micTest {
            let cells = Int((part.range.lowerBound + 1) / 0.25) ..< min(analysis.levels.count, Int((part.range.upperBound - 1) / 0.25))
            let share = { (test: (Int) -> Bool) in Double(cells.filter(test).count) / Double(max(1, cells.count)) }
            if part.kind == .music {
                XCTAssertGreaterThan(share { included[$0] }, 0.95, "kept \(part.range)", file: file, line: line)
                XCTAssertGreaterThan(share { analysis.kind(at: $0) == .music }, 0.6, "music \(part.range)", file: file, line: line)
            } else {
                XCTAssertGreaterThan(share { analysis.kind(at: $0) == part.kind }, 0.9, "\(part.kind) \(part.range)", file: file, line: line)
                XCTAssertEqual(share { included[$0] }, 0, "left out \(part.range)", file: file, line: line)
            }
        }
        assertRanges(analysis.regions(), [11.8 ... 41.8, 46.7 ... 66.6], accuracy: 1, file: file, line: line)
    }

    func testClassifierHearsSpeechSilenceAndMusicAndSaveKeepsTheMusic() async throws {
        try requireClassifier()
        let samples = try realAudio("mic-test.wav")
        WindowScorer.override = .classifier
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        let signal = { (n: Int) in n < samples.count ? samples[n] : 0 }
        // The kind heard now, from the microphone, along the way.
        let checks: [(until: Double, kind: SoundKind)] = [(6, .speech), (11, .silence), (30, .music), (45.5, .speech), (60, .music),
                                                         (72.5, .silence)]
        var at = 0.0
        for check in checks {
            run(studio, check.until - at, from: Int(at * rate), signal: signal)
            at = check.until
            XCTAssertEqual(studio.hearing, check.kind, "at \(at) s")
        }
        stop(studio)
        let lane = try XCTUnwrap(studio.lanes.first?.id)
        let analysis = try XCTUnwrap(studio.analysis(of: lane))
        XCTAssertEqual(analysis.duration, 72.5, accuracy: 0.3)
        assertKinds(analysis)

        let kept = studio.kept
        let url = try await studio.save(name: "Talk and music")
        let saved = try read(url)
        XCTAssertEqual(Double(saved.count) / rate, seconds(kept), accuracy: 0.001)
        XCTAssertEqual(seconds(kept), 49.9, accuracy: 2)
        // What was saved is the music: heard again, it is kept from end to end.
        let again = try XCTUnwrap(RecordingAnalysis.analyze(url, keeping: nil))
        XCTAssertGreaterThan(seconds(again.regions()) / again.duration, 0.9)
    }

    func testOlderRecordingIsHeardFromItsFile() async throws {
        try requireClassifier()
        let samples = try realAudio("mic-test.wav")
        WindowScorer.override = .classifier
        let url = folders.recordings.appending(path: "Talk.m4a")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                                       AVEncoderBitDepthHintKey: 24]
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)))
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            try file.write(from: buffer)
        }
        let studio = await makeStudio()
        try await studio.open("file:Talk.m4a")
        let lane = try XCTUnwrap(studio.lanes.first?.id)
        await wait { (studio.analysis(of: lane)?.music.filter { $0 >= 0 }.count ?? 0) > 200 }
        assertKinds(try XCTUnwrap(studio.analysis(of: lane)))
        XCTAssertFalse(studio.unsaved)
    }
}
