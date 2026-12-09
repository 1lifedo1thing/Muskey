import Foundation

// What the mock studio's made-up sound would sound like to Apple's sound classifier: each lane talks, pauses, plays and
// makes noise by a script, and its analysis is worked out from that script cell by cell, growing while it records. The
// taps, edge drags and sensitivity go through the shared `RecordingAnalysis`, as in the engine.
extension MockRecordingStudio {
    // MARK: What was heard

    func analysis(of id: UUID) -> RecordingAnalysis? {
        guard let lane = lanes.first(where: { $0.id == id }) else { return nil }
        let spans = spans(of: lane)
        guard !spans.isEmpty else { return nil }
        let seed = seeds[id] ?? 1, origin = origins[id] ?? spans[0].lowerBound
        // The classifier hears windows of 1.5 seconds and scores their middle half, so it is about a second behind.
        let scoredUntil = state == .recording && active?.lane == id ? position - 1 : .infinity
        let count = Int(duration / RecordingAnalysis.cell)
        var analysis = RecordingAnalysis(rate: 48000)
        analysis.sensitivity = tuning
        analysis.edits = laneEdits[id] ?? []
        analysis.levels.reserveCapacity(count)
        analysis.music.reserveCapacity(count)
        analysis.speech.reserveCapacity(count)
        analysis.silence.reserveCapacity(count)
        for i in 0 ..< count {
            let t = (Double(i) + 0.5) * RecordingAnalysis.cell
            // Where the lane has no audio, it is silent.
            guard spans.contains(where: { $0.contains(t) }) else {
                analysis.levels.append(-100)
                analysis.music.append(0)
                analysis.speech.append(0)
                analysis.silence.append(1)
                continue
            }
            let heard = Self.heard(Self.kind(t - origin, seed: seed), at: t, seed: seed)
            let scored = t < scoredUntil
            analysis.levels.append(heard.level)
            analysis.music.append(scored ? heard.music : -1)
            analysis.speech.append(scored ? heard.speech : -1)
            analysis.silence.append(scored ? heard.silence : -1)
        }
        return analysis
    }

    func togglePart(of lane: UUID, at time: TimeInterval) {
        guard var analysis = analysis(of: lane) else { return }
        analysis.toggle(at: time)
        laneEdits[lane] = analysis.edits
        unsaved = true
    }

    func moveEdge(of lane: UUID, part: ClosedRange<TimeInterval>, start: Bool, to time: TimeInterval) {
        guard var analysis = analysis(of: lane) else { return }
        analysis.moveEdge(of: part, start: start, to: time)
        laneEdits[lane] = analysis.edits
        unsaved = true
    }

    var sensitivity: RecordingSensitivity {
        get { tuning }
        set {
            guard newValue != tuning else { return }
            tuning = newValue
            unsaved = true
        }
    }

    /// The time where any lane keeps a part, inside the trim.
    var kept: [ClosedRange<TimeInterval>] {
        let parts = merge(lanes.compactMap { analysis(of: $0.id)?.regions() }.flatMap { $0 })
        guard let trim else { return parts }
        return parts.compactMap { part in
            let from = max(part.lowerBound, trim.lowerBound), to = min(part.upperBound, trim.upperBound)
            return from < to ? from ... to : nil
        }
    }

    /// The kind that the microphone hears now and where it sits on each sensitivity bar, as the Mac's `MicState`
    /// works them out: what the lane being recorded has at the playhead a window ago, or the room while paused, which
    /// is quiet, then talks, then makes noise. Nothing while playing.
    func heardNow() -> (kind: SoundKind?, marks: [SoundKind: Double]) {
        let values: (level: Float, music: Float, speech: Float, silence: Float)?
        let now = Date().timeIntervalSinceReferenceDate
        switch state {
        case .playing:
            values = nil
        case .recording:
            if let pinned = Self.pinnedHearing {
                values = Self.heard(pinned, at: now, seed: 7)
            } else if let active {
                let t = max(active.from, position - 0.75)
                values = Self.heard(Self.kind(t - (origins[active.lane] ?? active.from), seed: seeds[active.lane] ?? 1), at: t,
                                    seed: seeds[active.lane] ?? 1)
            } else {
                values = nil
            }
        case .paused, .preRoll:
            let kind = Self.pinnedHearing ?? (heldNote ? .music : Self.room(now))
            values = Self.heard(kind, at: now, seed: 7)
        }
        guard let values else { return (nil, [:]) }
        var cell = RecordingAnalysis(rate: 48000)
        cell.sensitivity = tuning
        cell.addCell(level: values.level)
        cell.score(from: 0, to: RecordingAnalysis.cell, music: values.music, speech: values.speech, silence: values.silence)
        let clamp = { (value: Double) in min(1, max(0, value)) }
        // The inverse of the thresholds in RecordingSensitivity.
        let marks: [SoundKind: Double] = [
            .silence: clamp((Double(values.level) + 60) / 30),
            .noise: clamp((Double(values.music) - 0.3) / 0.5),
            .speech: clamp((0.8 - Double(values.speech)) / 0.6),
        ]
        return (cell.kind(at: 0), marks)
    }

    /// `--hearing=speech` holds the kind heard now on one kind, for screenshots.
    static let pinnedHearing: SoundKind? = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--hearing=") }
        .flatMap { SoundKind(rawValue: String($0.dropFirst(10))) }

    // MARK: The made-up sound

    /// The kinds of sound of a lane, by its seed, from where its sound starts: the first take talks for 6 seconds,
    /// pauses, and plays a song with a noisy bit, a few words and a breath in it. The overdubs start with the noise of
    /// a hand on the phone and pause in the middle, or talk in the middle and end in noise.
    static func script(_ seed: Double) -> [(kind: SoundKind, until: TimeInterval)] {
        switch seed {
        case 1: [(.speech, 6), (.silence, 8.5), (.music, 31), (.noise, 34.5), (.music, 57), (.speech, 60), (.music, 87), (.silence, 91.5),
                 (.music, .infinity)]
        case 5: [(.music, 12), (.speech, 15.5), (.music, 36), (.noise, .infinity)]
        default: [(.noise, 2.5), (.music, 16), (.silence, 20.5), (.music, .infinity)]
        }
    }

    static func kind(_ time: TimeInterval, seed: Double) -> SoundKind {
        script(seed).first { time < $0.until }?.kind ?? .music
    }

    /// The room while paused: quiet for 6 seconds, then talk for 4, then noise for 4.
    static func room(_ now: TimeInterval) -> SoundKind {
        switch now.truncatingRemainder(dividingBy: 14) {
        case ..<6: .silence
        case ..<10: .speech
        default: .noise
        }
    }

    /// What the classifier makes of a kind of sound: the level in dBFS and the scores of its window, near enough to the
    /// standard thresholds that the marks on the sensitivity bars sit inside them, and wobbling a little.
    static func heard(_ kind: SoundKind, at t: TimeInterval, seed: Double) -> (level: Float, music: Float, speech: Float, silence: Float) {
        let w = Float(sin(t * 2.3 + seed * 1.7)), v = Float(sin(t * 0.9 + seed))
        return switch kind {
        case .music: (-20 + 3 * w, 0.78 + 0.05 * v, 0.2 + 0.05 * w, 0)
        case .speech: (-30 + 3 * w, 0.15 + 0.04 * v, 0.65 + 0.05 * w, 0)
        case .noise: (-38 + 2.5 * w, 0.42 + 0.05 * v, 0.35 + 0.04 * w, 0)
        case .silence: (-52 + 3 * w, 0.05, 0.05, 0.3)
        }
    }

    /// The level of a lane at `t`, from 0 to 1, shaped like its kind of sound: the song's beat, words in bursts, a
    /// steady hiss, or almost nothing.
    func sound(of lane: UUID, at t: TimeInterval) -> Double {
        let seed = seeds[lane] ?? 1
        switch Self.kind(t - (origins[lane] ?? 0), seed: seed) {
        case .music:
            return Self.amplitude(t, seed: seed)
        case .speech:
            let syllable = abs(sin(t * 11 + seed)), word = max(0, sin(t * 2.1 + seed * 2))
            return 0.12 + 0.5 * syllable * (0.35 + 0.65 * word)
        case .noise:
            return 0.24 + 0.08 * sin(t * 37 + seed) * sin(t * 13)
        case .silence:
            return 0.025 + 0.01 * sin(t * 23)
        }
    }
}
