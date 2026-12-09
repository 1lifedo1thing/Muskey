import Foundation
import Observation

/// The recording screen's engine without a microphone, for UI tests and screenshots (`--mock`). It keeps the clock,
/// the lanes, the takes and the list as `LiveRecordingStudio` does, and makes up the sound: talk, pauses, noise and a
/// song-like level with a beat at 92 BPM, different for each lane, with what the classifier would hear in it
/// (MockRecordingStudio+Sound.swift).
///
/// `--studio=<state>` opens the mock in a state for screenshots: `recording` (a new recording, recording),
/// `paused` (a 1:42 first take, paused at 0:52), `lanes` (a first take and two overdubs), `takes` (three takes over a
/// loop), `tuner` (paused with an A held 6 cents flat), `clip` (recording, clipping), `empty` (no recordings), `kinds`
/// (the paused first take with a part of speech kept and the last part of music left out). `--hearing=speech` holds
/// the kind heard now on one kind.
@MainActor @Observable
final class MockRecordingStudio: RecordingStudio {
    private(set) var recordingID: String?
    private(set) var name = "Recording 5"
    private(set) var state: StudioState = .paused
    var mode: StudioMode = .overdub
    private(set) var lanes: [StudioLane] = []
    var selectedLane: UUID?
    private(set) var takes: [StudioTakes] = []
    var loop: ClosedRange<TimeInterval>?
    private(set) var key: String?
    private(set) var bpm: Double?
    /// Set by the sound kinds' edits too (MockRecordingStudio+Sound.swift).
    var unsaved = false
    private(set) var failure: StudioFailure?
    var trim: ClosedRange<TimeInterval>?
    private(set) var recordings: [StudioRecording] = []
    let inputs = [StudioInput(id: "mic", name: "iPhone Microphone"), StudioInput(id: "airpods", name: "AirPods Pro")]
    var input: String?
    var gain: Float = 0
    var monitor = false
    private(set) var canMonitor = false
    var voiceIsolation = false
    var preRoll: TimeInterval = 2
    /// What each lane keeps or leaves out on top of what was heard, as the taps and edge drags left it.
    var laneEdits: [UUID: [RecordingAnalysis.Edit]] = [:]
    /// The recording's sensitivity, kept for the next recording.
    var tuning = RecordingSensitivity()
    private(set) var hearing: SoundKind?
    private(set) var marks: [SoundKind: Double] = [:]

    // The clock: the playhead was at `anchor` when `since` was.
    @ObservationIgnored private var anchor: TimeInterval = 0
    @ObservationIgnored private var since = Date()
    @ObservationIgnored private var storedDuration: TimeInterval = 0
    /// The lane being recorded and where its recording started.
    @ObservationIgnored private(set) var active: (lane: UUID, from: TimeInterval, takes: UUID?)?
    /// Which made-up sound each lane has, and where in the recording that sound starts.
    @ObservationIgnored private(set) var seeds: [UUID: Double] = [:]
    @ObservationIgnored private(set) var origins: [UUID: TimeInterval] = [:]
    @ObservationIgnored private var deletedLane: (lane: StudioLane, index: Int)?
    @ObservationIgnored private var deletedRecording: (recording: StudioRecording, index: Int)?
    @ObservationIgnored private(set) var heldNote = false
    @ObservationIgnored private var clips = false
    @ObservationIgnored private var tick: Task<Void, Never>?
    @ObservationIgnored private var listening: Task<Void, Never>?

    static let bpmBeat = 60.0 / 92

    init(scenario: String? = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--studio=") }.map { String($0.dropFirst(9)) }) {
        recordings = Self.sampleRecordings()
        switch scenario {
        case "empty":
            recordings = []
        case "paused", "tuner", "kinds":
            openSample(length: 102)
            anchor = 52
            heldNote = scenario == "tuner"
            if scenario == "kinds", let lane = lanes.first?.id {
                // The speech between two parts of the song kept, and the last part of the song left out.
                togglePart(of: lane, at: 58.5)
                togglePart(of: lane, at: 95)
                unsaved = false
            }
        case "lanes":
            openSample(length: 102)
            addLane("Overdub 1", 24 ... 68, seed: 3)
            addLane("Overdub 2", 52 ... 96, seed: 5)
            selectedLane = lanes[1].id
            anchor = 61
        case "takes":
            openSample(length: 102)
            let lane = addLane("Overdub 1", 22 ... 36, seed: 4)
            loop = 22 ... 36
            takes = [StudioTakes(id: UUID(), lane: lane, range: 22 ... 36, count: 4, chosen: 2)]
            anchor = 30
        case "recording", "clip":
            newRecording()
            clips = scenario == "clip"
            record()
        default:
            break
        }
        listen()
    }

    /// The kind heard now and its marks, four times a second, as the classifier's windows come in.
    private func listen() {
        listening = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                let heard = heardNow()
                if heard.kind != hearing { hearing = heard.kind }
                if heard.marks != marks { marks = heard.marks }
            }
        }
    }

    // MARK: Live values

    var position: TimeInterval {
        switch state {
        case .paused: anchor
        case .preRoll, .recording, .playing: anchor + Date().timeIntervalSince(since)
        }
    }

    var duration: TimeInterval { state == .recording ? max(storedDuration, position) : storedDuration }

    var level: Float {
        switch state {
        case .recording, .preRoll, .playing: Float(Self.amplitude(position, seed: 1))
        case .paused: heldNote ? 0.42 : 0.08
        }
    }

    var clipping: Bool { clips && state == .recording && Int(position * 2) % 3 == 0 }

    var bands: [Float] {
        let t = Date().timeIntervalSinceReferenceDate, level = Double(level)
        return (0 ..< 16).map { band in
            let low = 1 - Double(band) / 20
            return Float(max(0, min(1, level * low * (0.7 + 0.3 * sin(t * (3 + Double(band)) + Double(band))))))
        }
    }

    var tuner: TunerReading? {
        guard state == .paused, heldNote else { return nil }
        return TunerReading(note: "A", octave: 3, cents: -6, frequency: 219.2)
    }

    func peaks(lane: UUID?, columns: Int, in range: ClosedRange<TimeInterval>) -> [Float] {
        guard columns > 0 else { return [] }
        let end = duration, step = (range.upperBound - range.lowerBound) / Double(columns)
        let shown = lane.map { id in lanes.filter { $0.id == id } } ?? lanes
        return (0 ..< columns).map { c in
            let t = range.lowerBound + (Double(c) + 0.5) * step
            if t > end { return -1 }
            var peak = 0.0
            for lane in shown where spans(of: lane).contains(where: { $0.contains(t) }) {
                peak = max(peak, sound(of: lane.id, at: t) * Double(min(1, lane.volume)))
            }
            return Float(peak)
        }
    }

    /// The lane's spans, with the one being recorded grown to the playhead.
    func spans(of lane: StudioLane) -> [ClosedRange<TimeInterval>] {
        guard let active, active.lane == lane.id, state == .recording else { return lane.spans }
        return lane.spans + [active.from ... max(active.from, position)]
    }

    // MARK: Transport

    func newRecording() {
        close()
        recordingID = UUID().uuidString
        name = "Recording \(recordings.count + 1)"
        lanes = []
        takes = []
        loop = nil
        trim = nil
        key = nil
        bpm = nil
        anchor = 0
        storedDuration = 0
        selectedLane = nil
        laneEdits = [:]
        unsaved = true
    }

    func open(_ id: String) async throws {
        guard let recording = recordings.first(where: { $0.id == id }) else { return }
        close()
        openSample(length: recording.duration)
        recordingID = id
        name = recording.name
        key = recording.key
        bpm = recording.bpm
        unsaved = recording.unsaved
        anchor = 0
    }

    func record() {
        if MockServices.failing.contains("record") {
            failure = .noInput
            return
        }
        if MockServices.failing.contains("mic-denied") {
            failure = .microphoneDenied
            return
        }
        finishPass()
        let start = loop?.lowerBound ?? position
        let atEnd = start >= storedDuration - 0.05
        var lane: UUID
        if lanes.isEmpty {
            lane = addLane("First take", nil, seed: 1)
        } else if atEnd {
            lane = selectedLane ?? lanes[0].id
        } else if mode == .overdub {
            lane = addLane("Overdub \(lanes.count)", nil, seed: Double(lanes.count + 2))
        } else {
            lane = selectedLane ?? lanes[0].id
        }
        if origins[lane] == nil { origins[lane] = start }
        var group: UUID?
        if let loop {
            let takes = StudioTakes(id: UUID(), lane: lane, range: loop, count: 1, chosen: 0)
            self.takes.append(takes)
            group = takes.id
        }
        active = (lane, start, group)
        unsaved = true
        let pre = !atEnd && preRoll > 0 ? min(preRoll, start) : 0
        anchor = start - pre
        since = Date()
        state = pre > 0 ? .preRoll : .recording
        if pre > 0 {
            tick = Task { [weak self] in
                try? await Task.sleep(for: .seconds(pre))
                guard let self, !Task.isCancelled, state == .preRoll else { return }
                anchor = start
                since = Date()
                state = .recording
                watchLoop()
            }
        } else {
            watchLoop()
        }
        // The key and tempo come in after a few bars.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, state == .recording, key == nil else { return }
            key = "Am"
            bpm = 92
            if name.hasPrefix("Recording") { name = "A minor · 92 BPM" }
        }
    }

    /// With a loop, each pass that reaches its end becomes a take and the next one starts at its beginning.
    private func watchLoop() {
        guard let loop else { return }
        tick = Task { [weak self] in
            while let self, !Task.isCancelled, state == .recording {
                try? await Task.sleep(for: .milliseconds(50))
                guard position >= loop.upperBound else { continue }
                finishPass()
                if let group = active?.takes, let i = takes.firstIndex(where: { $0.id == group }) {
                    takes[i].count += 1
                    takes[i].chosen = takes[i].count - 1
                }
                anchor = loop.lowerBound
                since = Date()
            }
        }
    }

    /// Writes the pass that was recorded into its lane.
    private func finishPass() {
        guard let active, state == .recording, let i = lanes.firstIndex(where: { $0.id == active.lane }) else { return }
        let end = loop.map { min(position, $0.upperBound) } ?? position
        guard end > active.from else { return }
        let span = active.from ... end
        lanes[i].spans = merge(lanes[i].spans + [span])
        lanes[i].fresh = merge(lanes[i].fresh + [span])
        storedDuration = max(storedDuration, end)
    }

    func pause() {
        tick?.cancel()
        let now = position
        finishPass()
        active = nil
        anchor = loop.map { min(now, $0.upperBound) } ?? min(now, max(storedDuration, now))
        state = .paused
    }

    func play() {
        finishPass()
        active = nil
        if anchor >= storedDuration - 0.05 { anchor = loop?.lowerBound ?? 0 }
        since = Date()
        state = .playing
        tick = Task { [weak self] in
            while let self, !Task.isCancelled, state == .playing {
                try? await Task.sleep(for: .milliseconds(50))
                if let loop, position >= loop.upperBound {
                    anchor = loop.lowerBound
                    since = Date()
                } else if position >= storedDuration {
                    anchor = storedDuration
                    state = .paused
                }
            }
        }
    }

    func seek(to time: TimeInterval) {
        anchor = max(0, min(storedDuration, time))
        since = Date()
    }

    func chooseTake(_ group: UUID, _ index: Int) {
        guard let i = takes.firstIndex(where: { $0.id == group }), index < takes[i].count else { return }
        takes[i].chosen = index
        unsaved = true
    }

    func setVolume(_ volume: Float, of lane: UUID) {
        guard let i = lanes.firstIndex(where: { $0.id == lane }) else { return }
        lanes[i].volume = max(0, min(1.5, volume))
        unsaved = true
    }

    func deleteLane(_ lane: UUID) {
        guard let i = lanes.firstIndex(where: { $0.id == lane }) else { return }
        deletedLane = (lanes[i], i)
        lanes.remove(at: i)
        takes.removeAll { $0.lane == lane }
        if selectedLane == lane { selectedLane = lanes.first?.id }
        storedDuration = lanes.flatMap(\.spans).map(\.upperBound).max() ?? 0
        unsaved = true
    }

    func undoDeleteLane() {
        guard let deletedLane else { return }
        lanes.insert(deletedLane.lane, at: min(deletedLane.index, lanes.count))
        storedDuration = max(storedDuration, deletedLane.lane.spans.map(\.upperBound).max() ?? 0)
        self.deletedLane = nil
    }

    func dismissFailure() { failure = nil }

    // MARK: Saving

    func autoTrim() -> ClosedRange<TimeInterval>? {
        guard storedDuration > 1 else { return nil }
        return 0.4 ... max(0.5, storedDuration - 0.8)
    }

    func save(name: String) async throws -> URL {
        if MockServices.failing.contains("save") {
            failure = .saveFailed("The file couldn't be written")
            throw CocoaError(.fileWriteUnknown)
        }
        pause()
        self.name = name
        unsaved = false
        for i in lanes.indices { lanes[i].fresh = [] }
        takes = []
        let file = Library.folder.appendingPathComponent("Recordings/\(name).m4a")
        let id = recordingID ?? UUID().uuidString
        // Only the kept parts are saved, or the whole trim when no lane keeps a part.
        let kept = kept
        let length = kept.isEmpty ? trim.map { $0.upperBound - $0.lowerBound } ?? storedDuration : kept.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        let saved = StudioRecording(id: id, name: name, key: key, bpm: bpm, duration: length,
                                    date: Date(), unsaved: false, file: file, peaks: Self.rowPeaks(seed: 1))
        recordings.removeAll { $0.id == id }
        recordings.insert(saved, at: 0)
        recordingID = id
        return file
    }

    func discard() {
        pause()
        if let id = recordingID, recordings.first(where: { $0.id == id })?.file == nil { recordings.removeAll { $0.id == id } }
        recordingID = nil
        lanes = []
        takes = []
        laneEdits = [:]
        storedDuration = 0
        anchor = 0
        unsaved = false
    }

    func close() {
        pause()
        guard let id = recordingID, unsaved, !lanes.isEmpty else { return }
        // An unsaved recording stays as a draft.
        if let i = recordings.firstIndex(where: { $0.id == id }) {
            recordings[i].unsaved = true
        } else {
            recordings.insert(StudioRecording(id: id, name: name, key: key, bpm: bpm, duration: storedDuration, date: Date(), unsaved: true,
                                              file: nil, peaks: Self.rowPeaks(seed: 2)), at: 0)
        }
    }

    // MARK: The list

    func delete(_ id: String) {
        guard let i = recordings.firstIndex(where: { $0.id == id }) else { return }
        deletedRecording = (recordings[i], i)
        recordings.remove(at: i)
        if recordingID == id { discard() }
    }

    func undoDelete() {
        guard let deletedRecording else { return }
        recordings.insert(deletedRecording.recording, at: min(deletedRecording.index, recordings.count))
        self.deletedRecording = nil
    }

    // MARK: Made-up sound

    private func openSample(length: TimeInterval) {
        recordingID = recordings.first?.id
        name = recordings.first?.name ?? "Recording 4"
        key = "Am"
        bpm = 92
        lanes = []
        takes = []
        laneEdits = [:]
        storedDuration = length
        addLane("First take", 0 ... length, seed: 1, fresh: false)
        unsaved = false
    }

    @discardableResult
    private func addLane(_ name: String, _ span: ClosedRange<TimeInterval>?, seed: Double, fresh: Bool = true) -> UUID {
        let id = UUID()
        seeds[id] = seed
        if let span { origins[id] = span.lowerBound }
        lanes.append(StudioLane(id: id, name: name, volume: 1, spans: span.map { [$0] } ?? [], fresh: fresh ? span.map { [$0] } ?? [] : []))
        if selectedLane == nil { selectedLane = id }
        if let span { storedDuration = max(storedDuration, span.upperBound) }
        return id
    }

    func merge(_ spans: [ClosedRange<TimeInterval>]) -> [ClosedRange<TimeInterval>] {
        var out: [ClosedRange<TimeInterval>] = []
        for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, span.lowerBound <= last.upperBound + 0.01 {
                out[out.count - 1] = last.lowerBound ... max(last.upperBound, span.upperBound)
            } else {
                out.append(span)
            }
        }
        return out
    }

    /// A level that rises and falls by sections, with a hit on every beat.
    static func amplitude(_ t: TimeInterval, seed: Double) -> Double {
        let section = 0.55 + 0.35 * pow(sin(t / 9 + seed), 2)
        let beat = exp(-(t.truncatingRemainder(dividingBy: bpmBeat)) / 0.09)
        let wobble = 0.16 * sin(t * 17.3 + seed * 3) * sin(t * 5.1)
        return min(1, max(0.05, section * (0.42 + 0.42 * beat) + wobble))
    }

    static func rowPeaks(seed: Double) -> [Float] { (0 ..< 48).map { Float(amplitude(Double($0) * 2.1, seed: seed)) } }

    static func sampleRecordings() -> [StudioRecording] {
        let folder = Library.folder.appendingPathComponent("Recordings")
        let day = 86400.0, now = Date()
        return [
            StudioRecording(id: "mock-4", name: "Recording 4", key: "Am", bpm: 92, duration: 102, date: now.addingTimeInterval(-3600), unsaved: false,
                            file: folder.appendingPathComponent("Recording 4.m4a"), peaks: rowPeaks(seed: 1)),
            StudioRecording(id: "mock-3", name: "Hallway chords", key: "D", bpm: 104, duration: 134, date: now.addingTimeInterval(-3 * 3600), unsaved: false,
                            file: folder.appendingPathComponent("Hallway chords.m4a"), peaks: rowPeaks(seed: 2)),
            StudioRecording(id: "mock-2", name: "Bridge idea", key: "F#m", bpm: 76, duration: 48, date: now.addingTimeInterval(-3 * day), unsaved: true,
                            file: nil, peaks: rowPeaks(seed: 3)),
            StudioRecording(id: "file:Voice memo.m4a", name: "Voice memo", key: "C", bpm: 120, duration: 185, date: now.addingTimeInterval(-5 * day), unsaved: false,
                            file: folder.appendingPathComponent("Voice memo.m4a"), peaks: rowPeaks(seed: 5)),
        ]
    }
}
