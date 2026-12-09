import Foundation

// The sound kinds of the recording screen: what the classifier heard in each lane, the parts that each lane keeps, the
// taps and edge drags that change them, the sensitivity, the kind that the microphone hears now, and what Save keeps.
// RecordingHearing.swift hears the microphone and the clips, RecordingSound.swift puts a lane together from its clips.

/// What a lane's analysis was made from: the cache holds while none of it changes.
struct LaneSoundKey: Equatable {
    var pieces: [LanePiece]
    var edits: [RecordingAnalysis.Edit]
    var sensitivity: RecordingSensitivity
    var cells: Int
    var revision: Int
    var heard: Int
}

/// What the key and tempo are read from, which is what Save writes: the kept parts of the lanes, at their volumes.
struct KeySource: Equatable {
    /// Nil for the whole trim, when no lane keeps a part.
    var cut: StudioCut?
    var pieces: [[LanePiece]]
    var volumes: [Float]
}

/// What Save writes, and whether the key and tempo are read from it.
struct SoundPlan {
    var source: KeySource
    var keptSeconds: Double
    /// The classifier scored some of the recording, so what the lanes keep says what is music.
    var scored: Bool

    /// Enough music is kept for a key: only the kept parts count, as on the Mac.
    var readsKey: Bool { scored && keptSeconds >= StudioListener.enough }
}

extension LiveRecordingStudio {
    static let sensitivityKey = "studioSensitivity"

    /// The sensitivity of the last recording, which a new one starts with.
    static var lastSensitivity: RecordingSensitivity {
        get {
            UserDefaults.standard.data(forKey: sensitivityKey).flatMap { try? JSONDecoder().decode(RecordingSensitivity.self, from: $0) }
                ?? RecordingSensitivity()
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: sensitivityKey) }
    }

    /// Where the scores come from: Apple's classifier, or nothing for the manual output of tests unless they set a source.
    var soundSource: WindowScorer.Source { WindowScorer.override ?? (output == .manual ? .none : .classifier) }

    // MARK: What was heard

    func analysis(of lane: UUID) -> RecordingAnalysis? {
        // The screen draws again when any of these change.
        _ = soundRevision
        _ = lanes
        _ = takes
        guard let file = project, rate > 0, let index = file.state.lane(lane) else { return nil }
        let live = recorder?.live
        let liveClip = live?.lane == lane ? live?.clip : nil
        let pieces = file.state.pieces(of: file.state.lanes[index], live: liveClip)
        guard !pieces.isEmpty else { return nil }
        var edits = file.state.lanes[index].edits ?? []
        if let liveClip, liveClip.frames > 0, !edits.isEmpty {
            edits = StudioSound.cutting(edits, Double(liveClip.start) / rate ... Double(liveClip.end) / rate)
        }
        let key = LaneSoundKey(pieces: pieces, edits: edits, sensitivity: sensitivity, cells: StudioSound.cells(duration), revision: soundRevision,
                               heard: classifier?.version ?? 0)
        if let cached = soundCache[lane], cached.key == key { return cached.analysis }
        let classifier = classifier, sounds = clipSounds
        let analysis = StudioSound.lane(pieces, rate: rate, cells: key.cells, sensitivity: sensitivity, edits: edits) { file in
            classifier?.analysis(of: file) ?? sounds[file]
        }
        soundCache[lane] = (key, analysis)
        return analysis
    }

    var kept: [ClosedRange<TimeInterval>] {
        guard let file = project else { return [] }
        return StudioSound.kept(file.state.lanes.compactMap { analysis(of: $0.id) }, in: keptBounds)
    }

    /// The trim, inside the recording.
    private var keptBounds: ClosedRange<Double> {
        let end = max(0, duration)
        guard let trim else { return 0 ... end }
        let lower = min(end, max(0, trim.lowerBound))
        return lower ... max(lower, min(end, trim.upperBound))
    }

    func togglePart(of lane: UUID, at time: TimeInterval) {
        edit(lane) { $0.toggle(at: time) }
    }

    func moveEdge(of lane: UUID, part: ClosedRange<TimeInterval>, start: Bool, to time: TimeInterval) {
        edit(lane) { $0.moveEdge(of: part, start: start, to: time) }
    }

    /// A tap or a drag on a lane's waveform, which changes nothing while recording.
    private func edit(_ lane: UUID, _ change: (inout RecordingAnalysis) -> Void) {
        guard state == .paused || state == .playing, var analysis = analysis(of: lane), var file = project, let i = file.state.lane(lane)
        else { return }
        let before = analysis.edits
        change(&analysis)
        guard analysis.edits != before else { return }
        file.state.lanes[i].edits = analysis.edits
        file.unsaved = true
        project = file
        soundChanged()
    }

    /// From the setter of `sensitivity`: kept for the next recording, and in the open one.
    func sensitivityChanged() {
        Self.lastSensitivity = sensitivity
        classifier?.sensitivity = sensitivity
        updateHearing()
        guard var file = project else { return }
        file.state.sensitivity = sensitivity
        file.unsaved = true
        project = file
        soundChanged(soon: true)
    }

    /// An edit or a new sensitivity: saved, shown, the end of Undo for a deleted lane, and the key and tempo read again
    /// from what is kept now.
    private func soundChanged(soon: Bool = false) {
        deletedLane = nil
        persist(soon: soon)
        publish()
        soundRevision += 1
        readKeySoon()
    }

    // MARK: The microphone now

    /// The microphone's newest scored quarter second.
    func heardMicrophone(_ heard: StudioClassifier.Heard) {
        guard state != .playing else { return }
        micHeard = heard
        updateHearing()
    }

    /// The kind heard now and the marks on the sensitivity bars, worked out as the Mac's MicState does from the last
    /// scored quarter second of a recording. Only while recording or paused.
    func updateHearing() {
        guard state == .paused || state == .recording, let heard = micHeard else {
            if hearing != nil { hearing = nil }
            if !marks.isEmpty { marks = [:] }
            return
        }
        var cell = RecordingAnalysis(rate: rate)
        cell.sensitivity = sensitivity
        cell.addCell(level: heard.level)
        cell.score(from: 0, to: RecordingAnalysis.cell, music: heard.music, speech: heard.speech, silence: heard.silence)
        let kind = cell.kind(at: 0)
        // The inverse of the thresholds in RecordingSensitivity.
        let clamp = { (value: Double) in min(1, max(0, value)) }
        let level = Double(heard.level), music = Double(heard.music), speech = Double(heard.speech)
        let now: [SoundKind: Double] = [.silence: clamp((level + 60) / 30), .noise: clamp((music - 0.3) / 0.5), .speech: clamp((0.8 - speech) / 0.6)]
        if hearing != kind { hearing = kind }
        if marks != now { marks = now }
    }

    // MARK: Clips

    /// The analyses of clips that stopped recording, from the classifier.
    func drainSound() {
        guard let finished = classifier?.takeFinished(), !finished.isEmpty else { return }
        clipSounds.merge(finished) { _, new in new }
        soundRevision += 1
    }

    /// Waits until the classifier heard everything that was recorded.
    func settleSound() async {
        await classifier?.settle()
        drainSound()
    }

    /// Nothing open, or another recording opens.
    func forgetSound() {
        clipSounds = [:]
        soundCache = [:]
        keyTask?.cancel()
        keyTask = nil
        keyRead = nil
        soundRevision += 1
    }

    /// The analyses saved beside the clips of a recording that opens. Those that are missing, or behind their samples
    /// after a crash, are heard again in the background: from the samples, or for a clip made from an older recording,
    /// from its file with `RecordingAnalysis.analyze`.
    func loadSound(_ file: RecordingProjectFile, imported: (clip: String, url: URL)?) async {
        let folder = folders.project(file.id), rate = file.rate, names = Array(file.state.files)
        let loaded = await Task.detached(priority: .userInitiated) {
            names.compactMap { name in StudioSound.saved(for: folder.appendingPathComponent(name), rate: rate).map { (name, $0) } }
        }.value
        guard project?.id == file.id else { return }
        clipSounds = Dictionary(loaded) { first, _ in first }
        soundCache = [:]
        soundRevision += 1
        let missing = names.filter { clipSounds[$0] == nil }
        guard !missing.isEmpty else { return }
        let source = soundSource, id = file.id
        Task { @MainActor [weak self] in
            for name in missing {
                let url = folder.appendingPathComponent(name)
                let analysis = await Task.detached(priority: .utility) { () -> RecordingAnalysis in
                    if case .classifier = source, let imported, imported.clip == name, let heard = RecordingAnalysis.analyze(imported.url, keeping: nil) {
                        StudioSound.save(heard, for: url)
                        return heard
                    }
                    return ClipSound.hear(url, rate: rate, source: source)
                }.value
                guard let self, self.project?.id == id else { return }
                self.clipSounds[name] = analysis
                self.soundRevision += 1
            }
        }
    }

    // MARK: Key and tempo

    /// The frames of the trim, or of the whole recording.
    static func trimFrames(_ file: RecordingProjectFile) -> Range<Int64> {
        let rate = file.rate, end = file.state.endFrame()
        if let trim = file.state.trim {
            let lower = max(0, Int64(trim.lowerBound * rate)), upper = min(end, Int64(trim.upperBound * rate))
            if upper > lower { return lower ..< upper }
        }
        return 0 ..< end
    }

    /// What Save writes inside `bounds`: the parts that any lane keeps, with the parts that a lane leaves out muted, or
    /// everything when no lane keeps a part.
    func soundPlan(within bounds: ClosedRange<Double>) -> SoundPlan {
        guard let file = project else { return SoundPlan(source: KeySource(cut: nil, pieces: [], volumes: []), keptSeconds: 0, scored: false) }
        let analyses = file.state.lanes.map { analysis(of: $0.id) }
        let kept = StudioSound.kept(analyses.compactMap { $0 }, in: bounds)
        let cut = kept.isEmpty ? nil : StudioCut(kept: kept, lanes: analyses.map { $0?.regions() ?? [] }, rate: file.rate)
        let source = KeySource(cut: cut, pieces: file.state.lanes.map { file.state.pieces(of: $0) }, volumes: file.state.lanes.map(\.volume))
        let scored = file.state.files.contains { name in
            (classifier?.analysis(of: name) ?? clipSounds[name])?.music.contains { $0 >= 0 } == true
        }
        return SoundPlan(source: source, keptSeconds: kept.reduce(0) { $0 + $1.upperBound - $1.lowerBound }, scored: scored)
    }

    /// Reads the key and tempo again from the kept parts, a moment after the last change.
    func readKeySoon(after delay: Duration = .milliseconds(600)) {
        keyTask?.cancel()
        keyTask = Task { @MainActor [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            await self?.readKey()
        }
    }

    /// The key and tempo of the mix of the kept parts, once enough is kept. With too little kept there is no key; with
    /// nothing scored yet they stay as they are. While recording, the listener reads them from what the microphone hears
    /// as music, and the end of the recording reads them again from here.
    func readKey() async {
        await settleSound()
        guard !Task.isCancelled, state != .recording, state != .preRoll, let file = project, file.rate > 0 else { return }
        let range = Self.trimFrames(file)
        let plan = soundPlan(within: Double(range.lowerBound) / file.rate ... Double(range.upperBound) / file.rate)
        guard plan.scored else { return }
        guard plan.readsKey, let cut = plan.source.cut else {
            keyRead = nil
            if file.state.key != nil || file.state.bpm != nil {
                project?.state.key = nil
                project?.state.bpm = nil
                persist()
                publish()
            }
            return
        }
        guard keyRead != plan.source else { return }
        let (lanes, data) = renderLanes(file.state)
        let rate = file.rate, id = file.id
        let result = await Task.detached(priority: .utility) { () -> (key: String?, bpm: Double?) in
            withExtendedLifetime(data) { EssentiaAnalyzer.analyze(StudioMixdown.mono(lanes, cut: cut, rate: rate), rate: rate) }
        }.value
        guard !Task.isCancelled, project?.id == id else { return }
        keyRead = plan.source
        heard(key: result.key, bpm: result.bpm, in: id)
    }
}
