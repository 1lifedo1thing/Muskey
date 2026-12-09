import AVFoundation
import Foundation
import Observation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Studio")

/// The recording screen's engine: the microphone recorded into lanes of a project on disk, played back with the lanes'
/// volumes, mixed into an Apple Lossless file in Muskey/Recordings by Save. See RecordingStudio.swift for the contract
/// and RecordingProject.swift for the files.
///
/// The output's render thread runs the transport (RecordingTransport.swift), which plays the lanes and leaves a mark of
/// host time and timeline frame for every buffer. The microphone's samples go through a queue of their own
/// (RecordingRecorder.swift), where each one is placed at the frame that was heard when it was played, then written to
/// a clip file as it comes.
@MainActor @Observable
final class LiveRecordingStudio: RecordingStudio {
    enum Output {
        /// AVAudioEngine with the microphone, or the debug input.
        case device
        /// No audio hardware: tests move the transport and feed the input with `manualRender` and `manualFeed`.
        case manual
    }

    // MARK: Observed

    private(set) var recordingID: String?
    private(set) var name = "Recording 1"
    private(set) var state: StudioState = .paused {
        didSet {
            guard state != oldValue else { return }
            // What the microphone hears while playing is the playback, so the kind heard now waits for a new window.
            if state == .playing { micHeard = nil }
            updateHearing()
        }
    }

    var mode: StudioMode = .overdub
    private(set) var lanes: [StudioLane] = []
    var selectedLane: UUID? {
        didSet {
            guard selectedLane != oldValue, !publishing, project != nil else { return }
            project?.state.selectedLane = selectedLane
            persist()
        }
    }

    private(set) var takes: [StudioTakes] = []
    var loop: ClosedRange<TimeInterval>? {
        didSet {
            guard loop != oldValue, !publishing else { return }
            loopChanged()
        }
    }

    private(set) var key: String?
    private(set) var bpm: Double?
    private(set) var unsaved = false
    private(set) var failure: StudioFailure?
    var trim: ClosedRange<TimeInterval>? {
        didSet {
            guard trim != oldValue, !publishing, project != nil else { return }
            project?.state.trim = trim
            persist()
        }
    }

    private(set) var recordings: [StudioRecording] = []
    private(set) var inputs: [StudioInput] = []
    var input: String? {
        didSet {
            guard input != oldValue else { return }
            applyInput()
        }
    }

    var gain: Float = 0 {
        didSet {
            let clamped = max(-12, min(12, gain))
            guard clamped == gain else { return gain = clamped }
            pipeline?.gain = linearGain
            updateMonitor()
            UserDefaults.standard.set(Double(gain), forKey: Self.gainKey)
        }
    }

    var monitor = false {
        didSet {
            updateMonitor()
            UserDefaults.standard.set(monitor, forKey: Self.monitorKey)
        }
    }

    private(set) var canMonitor = false
    var voiceIsolation = false {
        didSet {
            guard voiceIsolation != oldValue else { return }
            UserDefaults.standard.set(voiceIsolation, forKey: Self.voiceIsolationKey)
            restartGraph()
        }
    }

    var preRoll: TimeInterval = 2 {
        didSet { UserDefaults.standard.set(preRoll, forKey: Self.preRollKey) }
    }

    var sensitivity = RecordingSensitivity() {
        didSet {
            guard sensitivity != oldValue, !publishing else { return }
            sensitivityChanged()
        }
    }

    var hearing: SoundKind?
    var marks: [SoundKind: Double] = [:]
    /// Changes whenever what was heard, the edits or the sensitivity change, so the screen draws the kinds again.
    var soundRevision = 0

    /// The length of what was recorded, without the pass that is being recorded.
    private(set) var storedDuration: TimeInterval = 0

    // MARK: Machinery

    @ObservationIgnored let output: Output
    @ObservationIgnored let folders: StudioFolders
    @ObservationIgnored let clock: StudioClock
    /// Seconds that an overdub is moved earlier by in tests, in place of the session's latency.
    @ObservationIgnored var manualLatency: TimeInterval = 0
    /// The project that is open, as it is on disk after `persist()`.
    @ObservationIgnored var project: RecordingProjectFile?
    @ObservationIgnored private var transport: StudioTransport?
    @ObservationIgnored var recorder: StudioRecorder?
    /// Hears the microphone and each clip as it records (RecordingHearing.swift).
    @ObservationIgnored var classifier: StudioClassifier?
    /// What was heard in the open recording's clip files that are no longer recording, by file name.
    @ObservationIgnored var clipSounds: [String: RecordingAnalysis] = [:]
    /// Each lane's analysis, and what it was made from.
    @ObservationIgnored var soundCache: [UUID: (key: LaneSoundKey, analysis: RecordingAnalysis)] = [:]
    /// The microphone's newest scored quarter second, while it isn't playback that it hears.
    @ObservationIgnored var micHeard: StudioClassifier.Heard?
    /// The key and tempo read from the kept parts after a change, and what they were read from.
    @ObservationIgnored var keyTask: Task<Void, Never>?
    @ObservationIgnored var keyRead: KeySource?
    @ObservationIgnored private var pipeline: StudioInputPipeline?
    @ObservationIgnored private var inputMeter: StudioMeter?
    @ObservationIgnored private var outputMeter: StudioMeter?
    @ObservationIgnored private var listener: StudioListener?
    @ObservationIgnored private var graph: StudioAudioGraph?
    @ObservationIgnored private var events: EventBox?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var armCount = 0
    /// The recording in progress, until the recorder has written its last samples.
    @ObservationIgnored private var activeArm: (id: Int, plan: RecordPlan)?
    /// While the recorder still waits for the last samples after a pause: the playhead, which the length doesn't go
    /// under meanwhile.
    @ObservationIgnored private var finishing: TimeInterval?
    /// What the transport plays, to rebuild it when a volume or a take changes.
    @ObservationIgnored private var current: (running: Bool, start: Int64, loop: Range<Int64>?, stopAt: Int64?, mute: (lane: UUID, from: Int64)?)?
    @ObservationIgnored private var anchor: TimeInterval = 0
    @ObservationIgnored private var clips: [String: ClipData] = [:]
    @ObservationIgnored private var clipPeaks: [String: [Float]] = [:]
    /// Programs that the render thread may still hold, so it never frees one.
    @ObservationIgnored private var retired: [StudioProgram] = []
    @ObservationIgnored var deletedLane: (lane: ProjectLane, index: Int, takes: [ProjectTakes])?
    @ObservationIgnored private var deletedRecording: (moves: [(from: URL, to: URL)], recording: StudioRecording, index: Int)?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// The screen is up: the microphone stays on.
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private var pendingRecord = false
    @ObservationIgnored var publishing = false
    @ObservationIgnored private var listGeneration = 0
    @ObservationIgnored private var closeGeneration = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// The first listing of the recordings, after the drafts that a crash left were recovered.
    @ObservationIgnored private(set) var startup: Task<Void, Never>?

    static let manualRate = 48000.0
    static let preRollKey = "studioPreRoll"
    static let gainKey = "studioGain"
    static let monitorKey = "studioMonitor"
    static let voiceIsolationKey = "studioVoiceIsolation"

    init(output: Output = .device, folders: StudioFolders = .live) {
        self.output = output
        self.folders = folders
        clock = StudioClock(manual: output == .manual ? 1_000_000_000 : nil)
        let defaults = UserDefaults.standard
        if let seconds = defaults.object(forKey: Self.preRollKey) as? Double { preRoll = seconds }
        gain = Float(defaults.double(forKey: Self.gainKey))
        monitor = defaults.bool(forKey: Self.monitorKey)
        voiceIsolation = defaults.bool(forKey: Self.voiceIsolationKey)
        if output == .device { observeSession() }
        startup = Task { @MainActor [weak self] in
            guard let self else { return }
            let folders = self.folders
            await Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folders.trash) }.value
            await refreshList().value
        }
    }

    private var linearGain: Float { pow(10, gain / 20) }
    var rate: Double { project?.rate ?? transport?.rate ?? Self.manualRate }
    private var projectFolder: URL? { project.map { folders.project($0.id) } }

    // MARK: Live values

    var position: TimeInterval {
        guard state != .paused, let transport, let current else { return anchor }
        let at = transport.position
        // Until the render thread takes the new program, the playhead is where it starts.
        guard at.generation == generation else { return Double(current.start) / transport.rate }
        var frame = Double(at.frame)
        if at.advancing {
            // The frame that is output now: a little before the last one rendered, or a little after it when the
            // render thread is late.
            let now = clock.now()
            let delta = (Double(now) - Double(at.host)) / transport.ticksPerFrame
            frame += max(-transport.rate * 0.1, min(transport.rate * 0.1, delta))
        }
        return max(0, frame / transport.rate)
    }

    var duration: TimeInterval {
        let stored = max(storedDuration, finishing ?? 0)
        return state == .recording ? max(stored, position) : stored
    }

    var level: Float { meter?.read(now: clock.now()).level ?? 0 }
    var bands: [Float] { meter?.read(now: clock.now()).bands ?? StudioMeter.silentBands }
    var clipping: Bool { inputMeter?.clipping(now: clock.now()) ?? false }
    var tuner: TunerReading? { state == .paused ? inputMeter?.tuner : nil }

    /// The output's meter while playing, the microphone's otherwise.
    private var meter: StudioMeter? { state == .playing ? outputMeter : inputMeter }

    func peaks(lane: UUID?, columns: Int, in range: ClosedRange<TimeInterval>) -> [Float] {
        guard let project else { return [Float](repeating: -1, count: max(0, columns)) }
        let live = recorder?.live.map { (lane: $0.lane, clip: $0.clip, peaks: $0.peaks) }
        return StudioWaveform.peaks(project.state, rate: project.rate, clipPeaks: clipPeaks, lane: lane, columns: columns, range: range,
                                    end: duration, live: live)
    }

    // MARK: Transport

    func newRecording() {
        leaveCurrent()
        let number = nextNumber()
        var file = RecordingProjectFile(id: UUID(), rate: output == .manual ? Self.manualRate : 0, number: number)
        file.unsaved = true
        // A new recording hears as the last one did.
        file.state.sensitivity = Self.lastSensitivity
        project = file
        anchor = 0
        isOpen = true
        publish(all: true)
        ensureEngine()
        makeListener()
    }

    func open(_ id: String) async throws {
        leaveCurrent()
        var file: RecordingProjectFile
        var imported: (clip: String, url: URL)?
        if id.hasPrefix("file:") {
            let name = String(id.dropFirst(5))
            (file, imported) = try await importRecording(named: name)
        } else {
            guard let uuid = UUID(uuidString: id), let loaded = RecordingProjectFile.load(folders.project(uuid)) else {
                throw CocoaError(.fileNoSuchFile)
            }
            file = loaded
            if file.recover(in: folders.project(uuid)) { log.info("studio: recovered a clip of \(id, privacy: .public)") }
        }
        file.state.clearFresh()
        project = file
        let folder = folders.project(file.id)
        let rate = file.rate
        let names = Array(file.state.files)
        clipPeaks = await Task.detached(priority: .userInitiated) {
            Dictionary(uniqueKeysWithValues: names.map { ($0, StudioPeaks.read(for: folder.appendingPathComponent($0), rate: rate)) })
        }.value
        clips = [:]
        await loadSound(file, imported: imported)
        anchor = 0
        state = .paused
        isOpen = true
        makeListener()
        publish(all: true)
        persist()
        ensureEngine()
        refreshList()
    }

    func record() {
        if state == .recording || state == .preRoll { return }
        if project == nil { newRecording() }
        isOpen = true
        guard ensureEngine() else {
            pendingRecord = failure == nil
            return
        }
        guard var file = project, let recorder, let pipeline, let folder = projectFolder else { return }
        if state == .playing { stopTransport() }
        settleNow()
        if listener?.rate != file.rate { makeListener() }
        deletedLane = nil
        failure = nil
        let plan = file.state.plan(at: anchor, mode: mode, loop: loop, preRoll: preRoll, rate: file.rate)
        file.unsaved = true
        file.modified = Date()
        project = file
        persist(force: true)
        armCount += 1
        generation += 1
        let latency = plan.alongside ? StudioTransport.ticks(output == .manual ? manualLatency : StudioAudioGraph.roundTrip) : 0
        let arm = StudioRecorder.Arm(id: armCount, generation: generation, lane: plan.lane, start: plan.start, loop: plan.loop,
                                     takes: plan.takes, latency: latency, folder: folder)
        activeArm = (armCount, plan)
        finishing = nil
        recorder.listener = listener
        pipeline.run { recorder.start(arm) }
        schedule(running: true, start: plan.start - plan.preRoll, loop: plan.loop, stopAt: nil, mute: (plan.lane, plan.start))
        state = plan.preRoll > 0 ? .preRoll : .recording
        inputMeter?.tunerOn = false
        publish()
        updateMonitor()
        startTicker()
    }

    func pause() {
        guard state != .paused else { return }
        let now = position
        let wasRecording = state == .recording || state == .preRoll
        stopTransport(at: now)
        if wasRecording {
            anchor = loop.map { min(now, $0.upperBound) } ?? now
            if state == .recording { finishing = anchor }
            // The last samples come a moment after the pause; without input the recording ends here.
            if output == .device {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    guard let self, let recorder = self.recorder, let pipeline = self.pipeline else { return }
                    pipeline.run { recorder.endIfStopped() }
                }
            }
        } else {
            anchor = now
        }
        state = .paused
        inputMeter?.tunerOn = true
        updateMonitor()
        stopTicker()
        publish()
    }

    func play() {
        if state == .recording || state == .preRoll { pause() }
        guard state != .playing, project != nil else { return }
        settleNow()
        guard storedDuration > 0 else { return }
        isOpen = true
        guard ensureEngine() else { return }
        if anchor >= storedDuration - 0.05 { anchor = loop?.lowerBound ?? 0 }
        generation += 1
        schedule(running: true, start: frame(anchor), loop: loopFrames, stopAt: loopFrames == nil ? frame(storedDuration) : nil)
        state = .playing
        inputMeter?.tunerOn = false
        outputMeter?.reset()
        startTicker()
    }

    func seek(to time: TimeInterval) {
        guard state != .recording, state != .preRoll else { return }
        anchor = max(0, min(storedDuration, time))
        guard state == .playing else { return }
        generation += 1
        schedule(running: true, start: frame(anchor), loop: loopFrames, stopAt: loopFrames == nil ? frame(storedDuration) : nil)
    }

    func chooseTake(_ group: UUID, _ index: Int) {
        guard var file = project, let i = file.state.takes.firstIndex(where: { $0.id == group }), index >= 0, index < file.state.takes[i].count
        else { return }
        file.state.takes[i].chosen = index
        file.unsaved = true
        project = file
        deletedLane = nil
        changed()
    }

    func setVolume(_ volume: Float, of lane: UUID) {
        guard var file = project, let i = file.state.lane(lane) else { return }
        file.state.lanes[i].volume = max(0, min(1.5, volume))
        file.unsaved = true
        project = file
        deletedLane = nil
        changed(soon: true)
    }

    func deleteLane(_ lane: UUID) {
        guard var file = project, let i = file.state.lane(lane), activeArm?.plan.lane != lane else { return }
        let removed = file.state.lanes.remove(at: i)
        let groups = file.state.takes.filter { $0.lane == lane }
        file.state.takes.removeAll { $0.lane == lane }
        if file.state.selectedLane == lane { file.state.selectedLane = file.state.lanes.first?.id }
        file.unsaved = true
        project = file
        deletedLane = (removed, i, groups)
        changed()
    }

    func undoDeleteLane() {
        guard var file = project, let deletedLane else { return }
        file.state.lanes.insert(deletedLane.lane, at: min(deletedLane.index, file.state.lanes.count))
        file.state.takes += deletedLane.takes
        project = file
        self.deletedLane = nil
        changed()
    }

    func dismissFailure() { failure = nil }

    // MARK: Saving

    func autoTrim() -> ClosedRange<TimeInterval>? {
        guard let project else { return nil }
        return StudioWaveform.autoTrim(project.state, rate: project.rate, clipPeaks: clipPeaks, end: storedDuration)
    }

    func save(name requested: String) async throws -> URL {
        if state != .paused { pause() }
        await settleRecorder()
        await settleSound()
        guard var file = project, file.state.endFrame() > 0 else {
            failure = .saveFailed(StudioMixdown.Failure.nothingRecorded.localizedDescription)
            throw StudioMixdown.Failure.nothingRecorded
        }
        let fm = FileManager.default
        let base = Self.fileName(requested, fallback: file.name ?? file.suggestedName)
        try? fm.createDirectory(at: folders.recordings, withIntermediateDirectories: true)
        // A name that another recording has gets a number after it, so Save never replaces a different recording.
        var target = folders.recordings.appendingPathComponent(base + ".m4a")
        var number = 2
        while fm.fileExists(atPath: target.path), target.lastPathComponent != file.savedFile {
            target = folders.recordings.appendingPathComponent("\(base) \(number).m4a")
            number += 1
        }
        let rate = file.rate
        let range = Self.trimFrames(file)
        let (lanes, data) = renderLanes(file.state)
        // Only the parts that the lanes keep, or the whole trim when they keep nothing.
        let plan = soundPlan(within: Double(range.lowerBound) / rate ... Double(range.upperBound) / rate)
        let cut = plan.source.cut ?? .whole(range)
        let readKey = plan.readsKey && keyRead != plan.source
        let folder = folders.project(file.id)
        let temporary = folder.appendingPathComponent("save.m4a")
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let reading = try await Task.detached(priority: .userInitiated) { () -> (key: String?, bpm: Double?)? in
                // The mapped files stay open while the mix reads them.
                try withExtendedLifetime(data) {
                    try StudioMixdown.write(lanes, cut: cut, rate: rate, to: temporary)
                    return readKey ? EssentiaAnalyzer.analyze(StudioMixdown.mono(lanes, cut: cut, rate: rate), rate: rate) : nil
                }
            }.value
            if let reading {
                keyRead = plan.source
                if let key = reading.key { file.state.key = key }
                if let bpm = reading.bpm { file.state.bpm = bpm }
            } else if plan.scored, !plan.readsKey {
                // Too little is kept for a key: only the kept parts count.
                file.state.key = nil
                file.state.bpm = nil
            }
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.moveItem(at: temporary, to: target)
        } catch {
            try? fm.removeItem(at: temporary)
            log.error("studio: save failed: \(error.localizedDescription, privacy: .public)")
            failure = .saveFailed(error.localizedDescription)
            throw error
        }
        // The earlier save under another name goes: this recording has one file.
        let old = file.savedFile.map { folders.recordings.appendingPathComponent($0) }
        if let old, old.lastPathComponent != target.lastPathComponent { try? fm.removeItem(at: old) }
        let savedName = target.deletingPathExtension().lastPathComponent
        file.state.compact()
        file.state.clearFresh()
        file.saved = file.state
        file.savedFile = target.lastPathComponent
        file.name = savedName
        file.unsaved = false
        file.modified = Date()
        project = file
        deletedLane = nil
        removeUnusedFiles()
        persist(force: true)
        if folders.inLibrary {
            SongAnalysisStore.shared.store(.init(key: file.state.key, bpm: file.state.bpm), forID: StudioFolders.analysisID(target))
            addToLibrary(target, replacing: old)
        }
        failure = nil
        publish(all: true)
        refreshList()
        return target
    }

    func discard() {
        if state != .paused { pause() }
        settleNow()
        guard var file = project else { return }
        let folder = folders.project(file.id)
        if let saved = file.saved, file.savedFile != nil {
            file.state = saved
            file.unsaved = false
            project = file
            removeUnusedFiles()
            persist(force: true)
        } else {
            try? FileManager.default.removeItem(at: folder)
        }
        clearOpen()
        refreshList()
    }

    func close() {
        if state != .paused { pause() }
        isOpen = false
        pendingRecord = false
        micHeard = nil
        updateHearing()
        closeGeneration += 1
        let generation = closeGeneration
        let finish = { [weak self] in
            guard let self, generation == self.closeGeneration, !self.isOpen else { return }
            self.settleNow()
            if let file = self.project, file.state.lanes.isEmpty, file.savedFile == nil {
                try? FileManager.default.removeItem(at: self.folders.project(file.id))
            } else {
                self.persist()
            }
            self.stopGraph()
            self.purgeTrash()
            self.refreshList()
        }
        if output == .manual {
            finish()
        } else {
            Task { @MainActor in
                await settleRecorder()
                finish()
            }
        }
    }

    // MARK: The list

    func delete(_ id: String) {
        purgeTrash()
        guard let index = recordings.firstIndex(where: { $0.id == id }) else { return }
        let recording = recordings[index]
        let fm = FileManager.default
        if recordingID == id {
            if state != .paused { pause() }
            settleNow()
            clearOpen()
        }
        let stamp = folders.trash.appendingPathComponent(UUID().uuidString)
        try? fm.createDirectory(at: stamp, withIntermediateDirectories: true)
        var moves: [(from: URL, to: URL)] = []
        if let uuid = UUID(uuidString: id) {
            let folder = folders.project(uuid)
            let to = stamp.appendingPathComponent("project")
            if fm.fileExists(atPath: folder.path), (try? fm.moveItem(at: folder, to: to)) != nil { moves.append((folder, to)) }
        }
        if let file = recording.file, fm.fileExists(atPath: file.path) {
            let to = stamp.appendingPathComponent(file.lastPathComponent)
            if (try? fm.moveItem(at: file, to: to)) != nil {
                moves.append((file, to))
                removeFromLibrary(file)
            }
        }
        deletedRecording = (moves, recording, index)
        recordings.remove(at: index)
    }

    func undoDelete() {
        guard let deleted = deletedRecording else { return }
        deletedRecording = nil
        for move in deleted.moves { try? FileManager.default.moveItem(at: move.to, to: move.from) }
        recordings.insert(deleted.recording, at: min(deleted.index, recordings.count))
        if let file = deleted.recording.file, FileManager.default.fileExists(atPath: file.path) { addToLibrary(file, replacing: nil) }
        refreshList()
    }

    // MARK: Input

    private func applyInput() {
        guard output == .device else { return }
        let session = AVAudioSession.sharedInstance()
        let port = session.availableInputs?.first { $0.uid == input }
        do { try session.setPreferredInput(port) } catch { log.error("studio: the input couldn't be set: \(error.localizedDescription, privacy: .public)") }
        refreshRoute()
    }

    private func refreshRoute() {
        guard output == .device else { return }
        let session = AVAudioSession.sharedInstance()
        let available = (session.availableInputs ?? []).map { StudioInput(id: $0.uid, name: $0.portName) }
        if available != inputs { inputs = available }
        let headphones = StudioAudioGraph.headphones
        if headphones != canMonitor { canMonitor = headphones }
        updateMonitor()
    }

    private func updateMonitor() {
        let on = monitor && canMonitor && (state == .recording || state == .preRoll)
        graph?.setMonitor(on ? min(1, linearGain) : 0)
    }

    // MARK: Engine

    /// Starts the microphone and the output, once the permission is there. Returns whether they run.
    @discardableResult
    private func ensureEngine() -> Bool {
        if output == .manual {
            prepareAudio(rate: project?.rate ?? Self.manualRate)
            return true
        }
        if let graph, graph.isRunning {
            if project?.rate == 0 { project?.rate = StudioAudioGraph.sessionRate }
            // A project of another rate needs a transport of its rate.
            if transport?.rate == project?.rate ?? transport?.rate { return true }
        }
        let debug = StudioDebugInput.current
        if debug == nil {
            switch AVAudioApplication.shared.recordPermission {
            case .denied:
                failure = .microphoneDenied
                return false
            case .undetermined:
                AVAudioApplication.requestRecordPermission { [weak self] granted in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self, self.isOpen else { return }
                            guard granted else { return self.failure = .microphoneDenied }
                            if self.ensureEngine(), self.pendingRecord {
                                self.pendingRecord = false
                                self.record()
                            }
                        }
                    }
                }
                return false
            default:
                break
            }
        }
        do {
            stopGraph(restoreSession: false)
            try StudioAudioGraph.activateSession()
            if project?.rate == 0 { project?.rate = StudioAudioGraph.sessionRate }
            prepareAudio(rate: project?.rate ?? StudioAudioGraph.sessionRate)
            guard let transport, let pipeline, let outputMeter else { return false }
            let graph = try StudioAudioGraph(transport: transport, pipeline: pipeline, outputMeter: outputMeter, voiceIsolation: voiceIsolation,
                                             debug: debug, muted: StudioDebugInput.override != nil)
            try graph.start()
            self.graph = graph
            // The transport starts paused where the playhead is.
            schedule(running: false, start: frame(anchor), loop: nil, stopAt: nil, newGeneration: true)
            refreshRoute()
            if failure == .noInput { failure = nil }
            inputMeter?.tunerOn = state == .paused
            return true
        } catch {
            log.error("studio: the microphone couldn't start: \(error.localizedDescription, privacy: .public)")
            stopGraph()
            failure = .noInput
            return false
        }
    }

    /// The transport, the recorder and the meters for a rate. Made again when a project of another rate opens.
    private func prepareAudio(rate: Double) {
        if let transport, transport.rate == rate { return }
        stopGraph(restoreSession: false)
        let transport = StudioTransport(rate: rate)
        let recorder = StudioRecorder(transport: transport)
        let inputMeter = StudioMeter(rate: rate, input: true)
        let manual = output == .manual
        let classifier = StudioClassifier(rate: rate, source: soundSource,
                                          queue: manual ? nil : DispatchQueue(label: "muskey.studio.classifier", qos: .userInitiated))
        classifier.sensitivity = sensitivity
        classifier.onHeard = { [weak self] heard in
            if manual {
                MainActor.assumeIsolated { self?.heardMicrophone(heard) }
            } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.heardMicrophone(heard) } }
            }
        }
        classifier.onFinished = { [weak self] in
            if manual {
                MainActor.assumeIsolated { self?.drainSound() }
            } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.drainSound() } }
            }
        }
        recorder.classifier = classifier
        let pipeline = StudioInputPipeline(recorder: recorder, meter: inputMeter, clock: clock,
                                           queue: manual ? nil : DispatchQueue(label: "muskey.studio.input", qos: .userInteractive),
                                           classifier: classifier)
        pipeline.gain = linearGain
        let events = EventBox()
        recorder.deliver = { [weak self, events] event in
            events.add(event)
            if manual {
                MainActor.assumeIsolated { self?.drainEvents() }
            } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.drainEvents() } }
            }
        }
        self.classifier = classifier
        inputMeter.tunerOn = state == .paused
        self.transport = transport
        self.recorder = recorder
        self.inputMeter = inputMeter
        outputMeter = StudioMeter(rate: rate, input: false)
        self.pipeline = pipeline
        self.events = events
        recorder.listener = listener
    }

    /// Stops the microphone and the output. `restoreSession` gives the player its session back; an engine that is
    /// made again right after keeps the recording's session, so the route doesn't change twice.
    private func stopGraph(restoreSession: Bool = true) {
        graph?.stop()
        if graph != nil, restoreSession { StudioAudioGraph.restoreSession() }
        graph = nil
    }

    /// Voice isolation changes the microphone's unit, which only an engine made again picks up.
    private func restartGraph() {
        guard graph != nil else { return }
        if state != .paused { pause() }
        settleNow()
        stopGraph(restoreSession: !isOpen)
        if isOpen { ensureEngine() }
    }

    private func schedule(running: Bool, start: Int64, loop: Range<Int64>?, stopAt: Int64?, mute: (lane: UUID, from: Int64)? = nil,
                          newGeneration: Bool = true) {
        guard let transport, let project else { return }
        current = (running, start, loop, stopAt, mute)
        let (lanes, data) = renderLanes(project.state, mute: mute)
        let program = StudioProgram(generation: newGeneration ? generation : nil, running: running, start: start, loop: loop,
                                    stopAt: stopAt, lanes: lanes, clips: data)
        transport.schedule(program)
        retired.append(program)
        if retired.count > 8 { retired.removeFirst(retired.count - 8) }
    }

    /// The same playback with the lanes as they are now: a volume, a take or a loop that changed while it plays.
    private func reschedule() {
        guard state != .paused, let current else { return }
        schedule(running: current.running, start: current.start, loop: state == .playing ? loopFrames : current.loop,
                 stopAt: current.stopAt, mute: current.mute, newGeneration: false)
    }

    private func stopTransport(at time: TimeInterval? = nil) {
        generation += 1
        schedule(running: false, start: frame(time ?? position), loop: nil, stopAt: nil)
    }

    /// The lanes as the transport and Save play them, with the files mapped.
    func renderLanes(_ state: ProjectState, mute: (lane: UUID, from: Int64)? = nil) -> ([RenderLane], [ClipData]) {
        var lanes: [RenderLane] = []
        var used: [ClipData] = []
        for lane in state.lanes {
            var pieces: [RenderPiece] = []
            for piece in state.pieces(of: lane) {
                guard let data = clipData(piece.file, frames: piece.offset + piece.frames), let samples = data.samples else { continue }
                pieces.append(RenderPiece(start: piece.start, frames: piece.frames, samples: samples + Int(piece.offset)))
                used.append(data)
            }
            lanes.append(RenderLane(volume: lane.volume, muteFrom: mute?.lane == lane.id ? mute!.from : .max, pieces: pieces))
        }
        return (lanes, used)
    }

    private func clipData(_ file: String, frames: Int64) -> ClipData? {
        if let data = clips[file], data.frames >= frames { return data }
        guard let folder = projectFolder, let data = ClipData(url: folder.appendingPathComponent(file)), data.frames >= frames else { return nil }
        clips[file] = data
        return data
    }

    private var loopFrames: Range<Int64>? {
        guard let loop, loop.upperBound > loop.lowerBound else { return nil }
        return frame(loop.lowerBound) ..< frame(loop.upperBound)
    }

    private func frame(_ seconds: TimeInterval) -> Int64 { Int64((max(0, seconds) * rate).rounded()) }

    private func loopChanged() {
        guard project != nil else { return }
        project?.state.loop = loop
        persist()
        if state == .playing { reschedule() }
    }

    // MARK: The ticker

    private func startTicker() {
        guard output == .device, ticker == nil else { return }
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
    }

    private func stopTicker() {
        ticker?.cancel()
        ticker = nil
    }

    /// Follows the render thread: the end of the pre-roll, and the end of playback.
    private func tick() {
        guard let transport else { return }
        let at = transport.position
        guard at.generation == generation else { return }
        switch state {
        case .preRoll:
            if let arm = activeArm, at.frame >= arm.plan.start { state = .recording }
        case .playing:
            if at.ended {
                anchor = Double(at.frame) / transport.rate
                state = .paused
                inputMeter?.tunerOn = true
                stopTicker()
            }
        default:
            break
        }
    }

    // MARK: The recorder's news

    private func drainEvents() {
        guard let events else { return }
        for event in events.take() { handle(event) }
    }

    private func handle(_ event: StudioRecorder.Event) {
        switch event {
        case let .started(arm, clip, lane):
            guard arm == activeArm?.id, var file = project, let i = file.state.lane(lane) else { return }
            file.state.lanes[i].clips.append(clip)
            if let group = clip.takes, let take = clip.take, let g = file.state.takes.firstIndex(where: { $0.id == group }) {
                file.state.takes[g].count = max(file.state.takes[g].count, take + 1)
                file.state.takes[g].chosen = take
            }
            file.modified = Date()
            project = file
            persist(force: true)
            publish()
        case let .finished(_, id, frames, peaks):
            guard var file = project else { return }
            for i in file.state.lanes.indices {
                guard let j = file.state.lanes[i].clips.firstIndex(where: { $0.id == id }) else { continue }
                let clip = file.state.lanes[i].clips[j]
                clipPeaks[clip.file] = peaks
                clips[clip.file] = nil
                if frames > 0 {
                    file.state.lanes[i].clips[j].frames = frames
                    file.state.lanes[i].clips[j].open = false
                    // A part kept or left out where the clip was recorded was a choice about the audio under it.
                    if let edits = file.state.lanes[i].edits, !edits.isEmpty {
                        let rate = file.rate
                        file.state.lanes[i].edits = StudioSound.cutting(edits, Double(clip.start) / rate ... Double(clip.start + frames) / rate)
                    }
                } else {
                    file.state.lanes[i].clips.remove(at: j)
                }
            }
            project = file
            persist(force: true)
            publish()
        case let .ended(arm):
            guard arm == activeArm?.id, let plan = activeArm?.plan else { return }
            activeArm = nil
            finishing = nil
            tidy(after: plan)
            persist(force: true)
            publish()
            analyzeMix()
            refreshList()
            if state == .recording || state == .preRoll {
                // The recorder stopped without a pause, because the microphone went away.
                state = .paused
                stopTicker()
            }
        }
    }

    /// After a recording: a lane made for it that got nothing goes, and so do takes that got nothing. A last take
    /// shorter than a quarter of a second was a pause right after the loop started over, so the take before it stays
    /// chosen.
    private func tidy(after plan: RecordPlan) {
        guard var file = project else { return }
        if let group = plan.takes, let g = file.state.takes.firstIndex(where: { $0.id == group }), let i = file.state.lane(plan.lane) {
            var clips = file.state.lanes[i].clips.filter { $0.takes == group }.sorted { ($0.take ?? 0) < ($1.take ?? 0) }
            if clips.count > 1, let last = clips.last, Double(last.frames) / file.rate < 0.25 {
                file.state.lanes[i].clips.removeAll { $0.id == last.id }
                clips.removeLast()
            }
            if clips.isEmpty {
                file.state.takes.remove(at: g)
            } else {
                // Takes are numbered by the passes that got audio.
                for (n, clip) in clips.enumerated() {
                    if let j = file.state.lanes[i].clips.firstIndex(where: { $0.id == clip.id }) { file.state.lanes[i].clips[j].take = n }
                }
                file.state.takes[g].count = clips.count
                file.state.takes[g].chosen = clips.count - 1
            }
        }
        if plan.newLane, let i = file.state.lane(plan.lane), file.state.lanes[i].clips.allSatisfy({ $0.frames == 0 }) {
            file.state.lanes.remove(at: i)
            file.state.takes.removeAll { $0.lane == plan.lane }
            if file.state.selectedLane == plan.lane { file.state.selectedLane = file.state.lanes.first?.id }
        }
        project = file
    }

    /// Waits for the last samples of a recording that was paused, at most 0.6 seconds, then ends it.
    private func settleRecorder() async {
        guard let recorder else { return }
        if output == .device {
            for _ in 0 ..< 12 where recorder.armed != nil {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        settleNow()
    }

    /// Ends a recording with the samples that arrived.
    private func settleNow() {
        guard let recorder, let pipeline else { return }
        if recorder.armed != nil { pipeline.runAndWait { recorder.end() } }
        drainEvents()
    }

    // MARK: Key and tempo

    private func makeListener() {
        listener?.stop()
        guard let file = project else { return }
        let listener = StudioListener(rate: file.rate > 0 ? file.rate : StudioAudioGraph.sessionRate, musicSeconds: file.state.musicSeconds)
        let id = file.id
        listener.onMusic = { [weak self] seconds in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.project?.id == id else { return }
                    self.project?.state.musicSeconds = seconds
                }
            }
        }
        listener.onReading = { [weak self] key, bpm in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.heard(key: key, bpm: bpm, in: id) } }
        }
        self.listener = listener
        recorder?.listener = listener
    }

    func heard(key: String?, bpm: Double?, in id: UUID) {
        guard project?.id == id, key != nil || bpm != nil else { return }
        if let key { project?.state.key = key }
        if let bpm { project?.state.bpm = bpm }
        persist()
        publish()
    }

    /// The key and tempo of the mix of the kept parts, after each recording.
    private func analyzeMix() {
        readKeySoon(after: .zero)
    }

    // MARK: State for the screen

    /// Copies the project into the observed properties. `all` also copies what the screen sets: the loop, the trim
    /// and the selected lane.
    func publish(all: Bool = false) {
        publishing = true
        defer { publishing = false }
        guard let file = project else {
            clearPublished()
            return
        }
        let rate = file.rate > 0 ? file.rate : Self.manualRate
        let live = recorder?.live
        let shown = file.state.lanes.map { lane in
            let pieces = file.state.pieces(of: lane, live: live?.lane == lane.id ? live?.clip : nil)
            return StudioLane(id: lane.id, name: lane.name, volume: lane.volume,
                              spans: Self.merge(pieces.map { Double($0.start) / rate ... Double($0.end) / rate }),
                              fresh: Self.merge(pieces.filter(\.fresh).map { Double($0.start) / rate ... Double($0.end) / rate }))
        }
        if shown != lanes { lanes = shown }
        let groups = file.state.takes.map { StudioTakes(id: $0.id, lane: $0.lane, range: Double($0.start) / rate ... Double($0.end) / rate,
                                                        count: $0.count, chosen: $0.chosen) }
        if groups != takes { takes = groups }
        let id = file.id.uuidString
        if recordingID != id { recordingID = id }
        let shownName = file.name ?? file.suggestedName
        if name != shownName { name = shownName }
        if key != file.state.key { key = file.state.key }
        if bpm != file.state.bpm { bpm = file.state.bpm }
        if unsaved != file.unsaved { unsaved = file.unsaved }
        let length = Double(file.state.endFrame(live: live.map { ($0.lane, $0.clip) })) / rate
        if storedDuration != length { storedDuration = length }
        if selectedLane != file.state.selectedLane { selectedLane = file.state.selectedLane }
        // A recording from before the sound kinds hears as the last one did.
        let shownSensitivity = file.state.sensitivity ?? Self.lastSensitivity
        if sensitivity != shownSensitivity {
            sensitivity = shownSensitivity
            updateHearing()
        }
        classifier?.sensitivity = shownSensitivity
        if all {
            if loop != file.state.loop { loop = file.state.loop }
            if trim != file.state.trim { trim = file.state.trim }
        }
    }

    private func clearPublished() {
        if recordingID != nil { recordingID = nil }
        if !lanes.isEmpty { lanes = [] }
        if !takes.isEmpty { takes = [] }
        key = nil
        bpm = nil
        unsaved = false
        storedDuration = 0
        selectedLane = nil
        loop = nil
        trim = nil
    }

    /// Nothing open: after Discard, or after deleting the open recording.
    private func clearOpen() {
        project = nil
        clips = [:]
        clipPeaks = [:]
        forgetSound()
        anchor = 0
        finishing = nil
        deletedLane = nil
        current = nil
        state = .paused
        publish(all: true)
    }

    /// A change of the lanes or takes: saved, shown and heard. A take or a lane that comes or goes changes the parts
    /// that are kept, so the key and tempo are read again.
    private func changed(soon: Bool = false) {
        persist(soon: soon)
        publish()
        reschedule()
        if !soon { readKeySoon() }
    }

    static func merge(_ spans: [ClosedRange<TimeInterval>]) -> [ClosedRange<TimeInterval>] {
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

    // MARK: Files

    /// Writes project.json. A new recording gets its folder with the first take. `soon` waits a moment, for a volume
    /// that changes while a finger slides.
    func persist(force: Bool = false, soon: Bool = false) {
        guard var file = project else { return }
        let folder = folders.project(file.id)
        guard force || !file.state.lanes.isEmpty || FileManager.default.fileExists(atPath: folder.path) else { return }
        if soon {
            saveTask?.cancel()
            saveTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                self?.persist()
            }
            return
        }
        let end = Double(file.state.endFrame()) / max(1, file.rate)
        let range = file.state.trim ?? 0 ... max(end, 0.001)
        file.rowPeaks = StudioWaveform.peaks(file.state, rate: max(1, file.rate), clipPeaks: clipPeaks, lane: nil, columns: 48, range: range,
                                             end: end).map { max(0, $0) }
        project = file
        do { try file.write(to: folder) } catch {
            log.error("studio: project.json couldn't be written: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Clip files that neither the recording nor its last save use: takes that weren't chosen and deleted lanes.
    private func removeUnusedFiles() {
        guard let file = project else { return }
        let folder = folders.project(file.id)
        let used = file.state.files.union(file.saved?.files ?? [])
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasSuffix(".pcm") && !used.contains(name) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            try? FileManager.default.removeItem(at: StudioPeaks.url(folder.appendingPathComponent(name)))
            try? FileManager.default.removeItem(at: StudioSound.url(folder.appendingPathComponent(name)))
            clips[name] = nil
            clipPeaks[name] = nil
            clipSounds[name] = nil
        }
    }

    /// Before another recording opens: the open one stays as a draft, or goes when nothing was recorded.
    private func leaveCurrent() {
        if state != .paused { pause() }
        settleNow()
        guard let file = project else { return }
        if file.state.lanes.isEmpty, file.savedFile == nil {
            try? FileManager.default.removeItem(at: folders.project(file.id))
        } else {
            persist()
        }
        project = nil
        clips = [:]
        clipPeaks = [:]
        forgetSound()
        deletedLane = nil
        current = nil
        finishing = nil
    }

    /// The number of a new "Recording N", one that no recording's name uses.
    private func nextNumber() -> Int {
        let names = Set(recordings.map(\.name))
        var number = recordings.count + 1
        while names.contains("Recording \(number)") { number += 1 }
        return number
    }

    /// A name that the file system takes: no slashes or colons, no dot at the start.
    static func fileName(_ requested: String, fallback: String) -> String {
        var name = requested.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while name.hasPrefix(".") { name.removeFirst() }
        if name.isEmpty { name = fallback.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") }
        return String(name.prefix(200))
    }

    /// A recording from before the recording screen, read into a project of its own. Also returns the clip that was made
    /// from the file, whose sound kinds are read from the file.
    private func importRecording(named name: String) async throws -> (RecordingProjectFile, (clip: String, url: URL)?) {
        let url = folders.recordings.appendingPathComponent(name)
        // A project that saved this file already is the one to open.
        let projects = folders.projects
        if let existing = await Task.detached(priority: .userInitiated, operation: { StudioLibrary.project(savedAs: name, in: projects) }).value {
            return (existing, nil)
        }
        let id = UUID()
        let folder = folders.project(id)
        let imported = try await Task.detached(priority: .userInitiated) { try StudioMixdown.importFile(url, into: folder) }.value
        var file = RecordingProjectFile(id: id, rate: imported.rate, number: nextNumber())
        file.name = url.deletingPathExtension().lastPathComponent
        file.savedFile = name
        file.unsaved = false
        file.modified = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date) ?? Date()
        let lane = ProjectLane(id: UUID(), name: "First take", clips: [ProjectClip(id: UUID(), file: imported.file, start: 0, frames: imported.frames)])
        file.state.lanes = [lane]
        file.state.selectedLane = lane.id
        if folders.inLibrary, let entry = SongAnalysisStore.shared.entry(forID: StudioFolders.analysisID(url)) {
            file.state.key = entry.key
            file.state.bpm = entry.bpm
        }
        file.state.sensitivity = Self.lastSensitivity
        file.saved = file.state
        try file.write(to: folder)
        return (file, (imported.file, url))
    }

    @discardableResult
    func refreshList() -> Task<Void, Never> {
        listGeneration += 1
        let generation = listGeneration
        let folders = folders
        let skip = project?.id
        return Task { @MainActor [weak self] in
            var list = await Task.detached(priority: .userInitiated) { StudioLibrary.scan(folders, skipping: skip) }.value
            guard let self, generation == self.listGeneration else { return }
            self.recordings = self.withOpenProject(self.withAnalysis(list))
            let missing = list.filter { $0.peaks.isEmpty }.compactMap(\.file)
            guard !missing.isEmpty else { return }
            await Task.detached(priority: .utility) { StudioLibrary.computeRowPeaks(missing) }.value
            guard generation == self.listGeneration else { return }
            list = await Task.detached(priority: .utility) { StudioLibrary.scan(folders, skipping: skip, recover: false) }.value
            guard generation == self.listGeneration else { return }
            self.recordings = self.withOpenProject(self.withAnalysis(list))
        }
    }

    /// The key and tempo of the recordings without a project, as the library knows them.
    private func withAnalysis(_ list: [StudioRecording]) -> [StudioRecording] {
        guard folders.inLibrary else { return list }
        return list.map { recording in
            guard recording.id.hasPrefix("file:"), recording.key == nil, let file = recording.file,
                  let entry = SongAnalysisStore.shared.entry(forID: StudioFolders.analysisID(file)) else { return recording }
            var recording = recording
            recording.key = entry.key
            recording.bpm = entry.bpm
            return recording
        }
    }

    /// The open recording as it is in memory, which is newer than its file while it records.
    private func withOpenProject(_ list: [StudioRecording]) -> [StudioRecording] {
        guard let file = project, !file.state.lanes.isEmpty || file.savedFile != nil else { return list }
        var list = list.filter { $0.id != file.id.uuidString && $0.id != file.savedFile.map { "file:" + $0 } }
        list.append(StudioLibrary.row(file, folders: folders))
        return list.sorted { $0.date > $1.date }
    }

    private func purgeTrash() {
        deletedRecording = nil
        try? FileManager.default.removeItem(at: folders.trash)
    }

    // MARK: The library

    /// The saved file in the songs, without reading the whole folder again.
    private func addToLibrary(_ url: URL, replacing old: URL?) {
        guard folders.inLibrary, let library = AppModel.shared?.library else { return }
        Task { @MainActor in
            let rel = "Recordings/" + url.lastPathComponent
            let song = await Library.readTags(url, id: "local:" + rel, source: .local(path: rel))
            let oldID = old.map { "local:Recordings/" + $0.lastPathComponent }
            library.localSongs.removeAll { $0.id == song.id || $0.id == oldID }
            library.localSongs.append(contentsOf: SongAnalysisStore.shared.apply(to: [song]))
        }
    }

    private func removeFromLibrary(_ url: URL) {
        guard folders.inLibrary, let library = AppModel.shared?.library else { return }
        let id = "local:Recordings/" + url.lastPathComponent
        library.localSongs.removeAll { $0.id == id }
    }

    // MARK: Audio session

    private func observeSession() {
        let center = NotificationCenter.default
        // A call or an alarm: the recording pauses and keeps what it has, and the microphone comes back after it.
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            MainActor.assumeIsolated {
                guard let self, self.graph != nil else { return }
                switch type {
                case .began:
                    if self.state != .paused { self.pause() }
                case .ended:
                    if self.isOpen, self.graph?.isRunning != true {
                        self.settleNow()
                        self.ensureEngine()
                    }
                default:
                    break
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            MainActor.assumeIsolated {
                guard let self, self.graph != nil else { return }
                // Headphones unplugged: the playback doesn't go on out of the speaker.
                if reason == .oldDeviceUnavailable, self.state == .playing { self.pause() }
                self.refreshRoute()
            }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let engine = note.object as? AVAudioEngine, engine === self.graph?.engine else { return }
                // Another microphone or rate: the engine stopped, the recording keeps what it has, and the engine
                // starts again with the new input.
                if self.state != .paused { self.pause() }
                self.settleNow()
                self.stopGraph(restoreSession: !self.isOpen)
                if self.isOpen { self.ensureEngine() }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.graph != nil else { return }
                if self.state != .paused { self.pause() }
                self.settleNow()
                self.graph = nil
                if self.isOpen { self.ensureEngine() }
            }
        })
    }

    // MARK: Tests

    /// Renders `count` frames of the transport, as the output would, and moves the clock past them. Returns the host
    /// time of the first frame and the mix.
    func manualRender(_ count: Int) -> (host: UInt64, samples: [Float]) {
        guard output == .manual, let transport else { return (clock.now(), []) }
        let host = clock.now()
        var out = [Float](repeating: 0, count: count)
        out.withUnsafeMutableBufferPointer { transport.render($0.baseAddress!, count: count, host: host) }
        clock.advance(UInt64(Double(count) * transport.ticksPerFrame))
        if state == .playing { out.withUnsafeBufferPointer { outputMeter?.take($0, host: host, now: clock.now()) } }
        tick()
        return (host, out)
    }

    /// Feeds samples as the microphone would, the first one captured at `host`.
    func manualFeed(_ samples: [Float], host: UInt64) {
        guard output == .manual, let pipeline else { return }
        pipeline.take(samples, rate: pipeline.rate, host: host)
    }
}

/// The recorder's news, collected on its queue and taken on the main actor, also right after the recorder was ended
/// by a call that waited for it.
private final class EventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [StudioRecorder.Event] = []

    func add(_ event: StudioRecorder.Event) { lock.withLock { events.append(event) } }

    func take() -> [StudioRecorder.Event] {
        lock.withLock {
            defer { events = [] }
            return events
        }
    }
}

/// The list of recordings, read from the folders away from the main actor.
enum StudioLibrary {
    /// Saved recordings and drafts, newest first. Drafts that a crash left get the length of their clips, and projects
    /// that nothing is left of are removed: a draft with no audio, or a saved recording whose file was deleted in Files.
    static func scan(_ folders: StudioFolders, skipping skip: UUID?, recover: Bool = true) -> [StudioRecording] {
        let fm = FileManager.default
        var rows: [StudioRecording] = []
        var claimed = Set<String>()
        let names = (try? fm.contentsOfDirectory(atPath: folders.projects.path)) ?? []
        for name in names where !name.hasPrefix(".") {
            guard let id = UUID(uuidString: name), id != skip else { continue }
            let folder = folders.project(id)
            guard var file = RecordingProjectFile.load(folder) else { continue }
            if recover, file.recover(in: folder) {
                var peaks: [String: [Float]] = [:]
                for clip in file.state.files { peaks[clip] = StudioPeaks.read(for: folder.appendingPathComponent(clip), rate: file.rate) }
                let end = Double(file.state.endFrame()) / file.rate
                file.rowPeaks = StudioWaveform.peaks(file.state, rate: file.rate, clipPeaks: peaks, lane: nil, columns: 48,
                                                     range: 0 ... max(end, 0.001), end: end).map { max(0, $0) }
                try? file.write(to: folder)
            }
            let saved = file.savedFile.map { folders.recordings.appendingPathComponent($0) }
            let savedExists = saved.map { fm.fileExists(atPath: $0.path) } ?? false
            if file.state.lanes.isEmpty, file.savedFile == nil || !savedExists {
                try? fm.removeItem(at: folder)
                continue
            }
            if file.savedFile != nil, !savedExists, !file.unsaved {
                try? fm.removeItem(at: folder)
                continue
            }
            if let savedFile = file.savedFile { claimed.insert(savedFile) }
            rows.append(row(file, folders: folders))
        }
        if let skip, let file = RecordingProjectFile.load(folders.project(skip)), let savedFile = file.savedFile { claimed.insert(savedFile) }
        let cache = RowPeaksCache.load()
        let files = (try? fm.contentsOfDirectory(at: folders.recordings, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
        for url in files where url.pathExtension.lowercased() == "m4a" && !claimed.contains(url.lastPathComponent) {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let duration = (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
            rows.append(StudioRecording(id: "file:" + url.lastPathComponent, name: url.deletingPathExtension().lastPathComponent, key: nil, bpm: nil,
                                        duration: duration, date: values?.contentModificationDate ?? Date(), unsaved: false, file: url,
                                        peaks: cache[RowPeaksCache.key(url, values)] ?? []))
        }
        return rows.sorted { $0.date > $1.date }
    }

    static func row(_ file: RecordingProjectFile, folders: StudioFolders) -> StudioRecording {
        let end = Double(file.state.endFrame()) / max(1, file.rate)
        let saved = file.savedFile.map { folders.recordings.appendingPathComponent($0) }
        let savedURL = saved.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        return StudioRecording(id: file.id.uuidString, name: file.name ?? file.suggestedName, key: file.state.key, bpm: file.state.bpm,
                               duration: file.state.trim.map { $0.upperBound - $0.lowerBound } ?? end, date: file.modified,
                               unsaved: file.unsaved || savedURL == nil, file: savedURL, peaks: file.rowPeaks ?? [])
    }

    static func project(savedAs name: String, in projects: URL) -> RecordingProjectFile? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []
        for folder in names where !folder.hasPrefix(".") {
            if let file = RecordingProjectFile.load(projects.appendingPathComponent(folder)), file.savedFile == name { return file }
        }
        return nil
    }

    static func computeRowPeaks(_ files: [URL]) {
        var cache = RowPeaksCache.load()
        for url in files {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            cache[RowPeaksCache.key(url, values)] = StudioMixdown.rowPeaks(of: url)
        }
        RowPeaksCache.save(cache)
    }
}

/// The small waveforms of the recordings that have no project, kept in Caches by file name, size and date.
enum RowPeaksCache {
    static var url: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("recording-rows.json") }

    static func key(_ url: URL, _ values: URLResourceValues?) -> String {
        "\(url.lastPathComponent)|\(values?.fileSize ?? 0)|\(Int(values?.contentModificationDate?.timeIntervalSince1970 ?? 0))"
    }

    static func load() -> [String: [Float]] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: [Float]].self, from: $0) } ?? [:]
    }

    static func save(_ cache: [String: [Float]]) {
        try? JSONEncoder().encode(cache).write(to: url, options: .atomic)
    }
}
