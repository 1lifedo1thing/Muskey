import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Work")

/// Where the notes of an instrument are transcribed and where lyrics are timed: on the iPhone, or on a paired Mac that
/// gives the result sooner (WorkPlanner). The iPhone does the work itself, as before, when no Mac is paired, when
/// the planner picks the iPhone, and when the Mac fails or stops moving.
extension AppModel {
    /// The last choices of the planner, for the self-test.
    static var lastNotesPlan: String?
    static var lastLyricsPlan: String?
    static var lastWritePlan: String?
    /// What the lyrics face showed after the last lyrics written by ear, for the self-test.
    static var lastWriteResult: LyricsState?
    /// `--work-on=mac` makes a Mac do the work whenever one can, whatever the planner chose, for testing.
    private static let forcedWork = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--work-on=") }.map { String($0.dropFirst(10)) }

    /// The notes of one instrument from a Mac, with its progress across the upload, the separation and the
    /// transcription. The iPhone transcribes them when no Mac took the job (the planner picked the iPhone, or no Mac
    /// can do it) and when the Mac failed. A song of a Mac's folders without a file on the iPhone (`audio` is nil)
    /// goes to a Mac that has the song, whenever one can do the job.
    func notesFromMac(_ song: Song, stem: Stem, range: ClosedRange<TimeInterval>?, audio: URL?,
                      progress: @escaping @MainActor (Double) -> Void) async -> MacWork<[Note]> {
        guard let link = macLink, !link.macs.isEmpty, audio != nil || Self.inMacFolders(song) else { return .notTaken }
        let duration = player.duration > 0 ? player.duration : song.duration
        let heard = range.map { max(0, $0.lowerBound - LiveNotesTranscriber.context) ... min(duration, $0.upperBound + LiveNotesTranscriber.context) }
        let hash = await hash(of: song, file: audio)
        // A Mac that answered a while ago is asked again first, for two seconds at most (AppModel+Stems.swift).
        await link.freshen(within: StemsPlanner.freshenWait)
        let bytes = audio.flatMap { Self.bytes(of: $0) } ?? song.size
        let job = WorkPlanner.Job(kind: .notes, duration: duration, heard: heard.map { $0.upperBound - $0.lowerBound } ?? duration, bytes: bytes,
                                  phoneHasFile: audio != nil)
        var stemsWait = TimeInterval.infinity
        if let audio {
            let onDisk = (heard.map { StemsLookup.file(for: audio, covering: $0) } ?? StemsLookup.file(for: audio)) != nil
            stemsWait = onDisk ? 0 : await self.stemsWait(for: song, needed: job.heard, hash: hash, bytes: bytes)
        }
        let phone = WorkPlanner.Phone(speed: Dettato.installed ? PhoneWorkSpeed.load().notesSpeed : 0, stemsWait: stemsWait)
        let candidates = link.workCandidates(for: song, hash: hash, kind: .notes)
        let plan = Self.forced(WorkPlanner.plan(job, phone: phone, macs: candidates.map(\.planner)))
        Self.lastNotesPlan = Self.describe(plan, .notes)
        log.info("notes: \(Self.describe(plan, .notes), privacy: .public)")
        guard case let .mac(id) = plan.device, let candidate = candidates.first(where: { $0.mac.id == id }), !Task.isCancelled else { return .notTaken }

        var body: [String: Any] = ["stem": stem.name.lowercased()]
        if let range {
            body["from"] = range.lowerBound
            body["to"] = range.upperBound
        }
        let began = Date()
        do {
            let data = try await link.work("/api/notes", body, with: candidate, file: audio, progress: Self.weighted(plan.estimate(.mac(id)), progress))
            let notes = try JSONDecoder().decode(MacNotes.self, from: data).notes
            log.info("notes: \(notes.count) from \(candidate.mac.name, privacy: .public) in \(Date().timeIntervalSince(began), format: .fixed(precision: 1)) s, \(plan.estimate(.mac(id))?.total ?? 0, format: .fixed(precision: 1)) s expected")
            return .done(notes)
        } catch {
            if !Task.isCancelled { log.error("notes: \(candidate.mac.name, privacy: .public) didn't transcribe them: \(error.localizedDescription, privacy: .public)") }
            return .failed
        }
    }

    /// Times lyrics that wait to be timed by ear on a Mac, when the planner picks one. Nil when the iPhone times them:
    /// the planner picked it, the Mac failed, or the Mac found too few lines. A song of a Mac's folders without a file
    /// on the iPhone (`audio` is nil) goes to a Mac that has the song, whenever one can time it.
    func timeLyricsOnMac(_ song: Song, audio: URL?) async -> LyricsState? {
        guard let link = macLink, !link.macs.isEmpty, let lyricsService, audio != nil || Self.inMacFolders(song),
              let untimed = lyricsService.untimed(for: song) else { return nil }
        // The Mac fits the lyrics on the vocals, which gives the same lines as an earlier fit on the vocals.
        guard !untimed.tried.contains("fit-vocals"), macLyricsTiming.insert(song.id).inserted else { return nil }
        defer { macLyricsTiming.remove(song.id) }
        let duration = song.duration > 0 ? song.duration : player.duration
        let hash = await hash(of: song, file: audio)
        await link.freshen(within: StemsPlanner.freshenWait)
        let bytes = audio.flatMap { Self.bytes(of: $0) } ?? song.size
        let job = WorkPlanner.Job(kind: .lyrics, duration: duration, heard: duration, bytes: bytes, phoneHasFile: audio != nil)
        let phone = audio.map { Self.lyricsPhone(stems: StemsLookup.file(for: $0) != nil, tried: untimed.tried) }
            ?? WorkPlanner.Phone(speed: 0, stemsWait: .infinity, method: .heard)
        let candidates = link.workCandidates(for: song, hash: hash, kind: .lyrics)
        let plan = Self.forced(WorkPlanner.plan(job, phone: phone, macs: candidates.map(\.planner)))
        Self.lastLyricsPlan = Self.describe(plan, .lyrics)
        log.info("lyrics: \(Self.describe(plan, .lyrics), privacy: .public)")
        guard case let .mac(id) = plan.device, let candidate = candidates.first(where: { $0.mac.id == id }) else { return nil }

        let began = Date()
        do {
            // The fit shows no progress, and a long song takes a while on a slow Mac.
            let quiet = max(60, 2 * (plan.estimate(.mac(id))?.work ?? 0))
            let data = try await link.work("/api/lyrics", ["lines": untimed.lines], with: candidate, file: audio, quiet: quiet) { _, _ in }
            let fitted = try JSONDecoder().decode(FittedLyrics.self, from: data)
            log.info("lyrics: \(fitted.lines.count) of \(fitted.sung) lines found by \(candidate.mac.name, privacy: .public) in \(Date().timeIntervalSince(began), format: .fixed(precision: 1)) s, \(plan.estimate(.mac(id))?.total ?? 0, format: .fixed(precision: 1)) s expected")
            return lyricsService.timed(for: song, fitted: fitted)
        } catch {
            if !Task.isCancelled { log.error("lyrics: \(candidate.mac.name, privacy: .public) didn't time them: \(error.localizedDescription, privacy: .public)") }
            return nil
        }
    }

    /// Writes the lyrics of a song that no source has, from its vocals: with Whisper on a paired Mac whenever one can,
    /// since Whisper detects the language of each phrase, and with the iPhone's speech transcriber when no Mac can or
    /// the Mac failed. The lyrics face shows the progress meanwhile, the lines once they are written, Lyrics unavailable
    /// when nothing was sung or nothing can write them, and a failure with Retry when every device that tried failed. A
    /// song of a Mac's folders without a file on the iPhone (`audio` is nil) goes to a Mac that has the song.
    func writeLyrics(_ song: Song, audio: URL?) async {
        // A write stopped before it began, by a song change or a Retry, leaves the lyrics face as it is.
        guard !Task.isCancelled, let lyricsService, lyricsService.unwritten(for: song) else { return }
        // Progress that reaches the main actor after the result, or after the write was stopped, doesn't replace it.
        let run = WriteRun()
        await withTaskCancellationHandler {
            await writeLyrics(song, audio: audio, service: lyricsService, run: run)
        } onCancel: {
            run.done = true
        }
        run.done = true
    }

    private func writeLyrics(_ song: Song, audio: URL?, service lyricsService: LyricsService, run: WriteRun) async {
        func finish(_ state: LyricsState) {
            run.done = true
            Self.lastWriteResult = state
            showWriting(state, of: song)
        }
        showWriting(.writing(nil), of: song)
        let duration = song.duration > 0 ? song.duration : player.duration
        let phoneCan = await lyricsService.canWrite(song)
        var macFailed = false
        if let link = macLink, !link.macs.isEmpty, audio != nil || Self.inMacFolders(song) {
            let hash = await hash(of: song, file: audio)
            await link.freshen(within: StemsPlanner.freshenWait)
            let bytes = audio.flatMap { Self.bytes(of: $0) } ?? song.size
            let job = WorkPlanner.Job(kind: .write, duration: duration, heard: duration, bytes: bytes, phoneHasFile: audio != nil)
            let phone = WorkPlanner.Phone(speed: phoneCan ? PhoneWorkSpeed.load().heardSpeed : 0, stemsWait: 0, method: .heard)
            let candidates = link.workCandidates(for: song, hash: hash, kind: .write)
            let plan = Self.forced(WorkPlanner.plan(job, phone: phone, macs: candidates.map(\.planner)))
            Self.lastWritePlan = Self.describe(plan, .write)
            log.info("written lyrics: \(Self.describe(plan, .write), privacy: .public)")
            if case let .mac(id) = plan.device, let candidate = candidates.first(where: { $0.mac.id == id }), !Task.isCancelled {
                let began = Date()
                do {
                    // A Mac whose stems model is cold loads it first, and the separation doesn't move meanwhile.
                    let data = try await link.work("/api/lyrics", ["write": true], with: candidate, file: audio, quiet: 120,
                                                   progress: Self.weighted(plan.estimate(.mac(id))) { [weak self] value in
                                                       guard !run.done else { return }
                                                       self?.showWriting(.writing(value), of: song)
                                                   })
                    let written = try JSONDecoder().decode(MacWire.WrittenLyrics.self, from: data)
                    log.info("written lyrics: \(written.lines.count) lines, \(written.words) words in \(written.language ?? "-", privacy: .public) by \(candidate.mac.name, privacy: .public) in \(Date().timeIntervalSince(began), format: .fixed(precision: 1)) s, \(plan.estimate(.mac(id))?.total ?? 0, format: .fixed(precision: 1)) s expected")
                    finish(lyricsService.written(for: song, lines: written.lines))
                    return
                } catch {
                    if Task.isCancelled { return }
                    log.error("written lyrics: \(candidate.mac.name, privacy: .public) didn't write them: \(error.localizedDescription, privacy: .public)")
                    macFailed = true
                }
            }
        }
        guard !Task.isCancelled else { return }
        // The copy of a Mac's song can arrive while a Mac writes them.
        guard phoneCan, let file = audio ?? fileOnPhone(of: song) else {
            finish(macFailed ? .writeFailed : .unavailable)
            return
        }
        // The iPhone's progress starts again from the start.
        lyricsWriteProgress = nil
        showWriting(.writing(nil), of: song)
        let result = await lyricsService.write(for: song, audio: file) { [weak self] value in
            Task { @MainActor in
                guard !run.done else { return }
                self?.showWriting(.writing(value), of: song)
            }
        }
        guard !Task.isCancelled else { return }
        finish(result ?? .writeFailed)
    }

    /// Whether a write ended or was stopped, which a cancellation sets from any thread.
    private final class WriteRun: @unchecked Sendable {
        private let lock = NSLock()
        private var ended = false
        var done: Bool {
            get { lock.withLock { ended } }
            set { lock.withLock { ended = newValue } }
        }
    }

    /// Retry beside Transcribe failed on the lyrics face. Lyrics that were kept meanwhile show from the cache.
    func retryWritingLyrics() {
        guard let song = player.song else { return }
        guard lyricsService?.unwritten(for: song) == true else { return fetchLyrics(song, audio: fileOnPhone(of: song)) }
        startWritingLyrics(song, audio: fileOnPhone(of: song))
    }

    /// The state of lyrics written by ear, for the song that plays. Progress moves in whole percents, which is as fine
    /// as the lyrics face shows it.
    private func showWriting(_ state: LyricsState, of song: Song) {
        var state = state
        if case let .writing(value?) = state {
            let percent = (min(1, max(0, value)) * 100).rounded(.down) / 100
            guard percent >= lyricsWriteProgress ?? 0 else { return }
            state = .writing(percent)
        }
        if case let .writing(value) = state { lyricsWriteProgress = value }
        guard player.song?.id == song.id, lyrics != state else { return }
        // A progress that arrives after the lines doesn't hide them.
        if case .writing = state, case .ready = lyrics { return }
        lyrics = state
    }

    /// How the iPhone would time lyrics: the lyrics timing model on the vocals when they are separated, or on the whole
    /// song, and Apple's speech transcriber without the model. A way that was tried already isn't tried again.
    static func lyricsPhone(stems: Bool, tried: [String], aligner: Bool = AlignerModel.installed, speeds: PhoneWorkSpeed = .load()) -> WorkPlanner.Phone {
        let on = stems ? "vocals" : "song"
        if aligner, !tried.contains("fit-\(on)") {
            return WorkPlanner.Phone(speed: speeds.fitSpeed, stemsWait: 0, method: stems ? .fitVocals : .fitSong)
        }
        if !tried.contains("heard-\(on)") { return WorkPlanner.Phone(speed: speeds.heardSpeed, stemsWait: 0, method: .heard) }
        return WorkPlanner.Phone(speed: 0, stemsWait: .infinity, method: .heard)
    }

    /// Seconds until the iPhone has the stems for `needed` seconds of the song: from a separation that runs, or from
    /// the separation that the stems planner would start, on the iPhone or on a Mac.
    private func stemsWait(for song: Song, needed: TimeInterval, hash: String?, bytes: Int64) async -> TimeInterval {
        let phone = stemsPhone(hasStems: false)
        let duration = player.duration > 0 ? player.duration : song.duration
        let job = StemsPlanner.Job(duration: duration, position: player.time, speed: player.speed, bytes: bytes)
        let macs = macLink?.stemsCandidates(for: song, hash: hash).map(\.planner) ?? []
        let plan = StemsPlanner.plan(job, phone: phone, macs: macs)
        let whole: TimeInterval = switch plan.device {
        case .iPhone: phone.speed > 0 ? phone.firstStems + needed / phone.speed : .infinity
        case let .mac(id): plan.estimate(.mac(id))?.firstStems ?? .infinity
        }
        if case let .separating(done) = player.stemsState { return whole * max(0, 1 - done) }
        return whole
    }

    private func hash(of song: Song, file: URL?) async -> String? {
        if let hash = song.contentHash { return hash }
        // A song of a Mac's folders is named by its id there, and needs no hash.
        guard let file, !Self.inMacFolders(song) else { return nil }
        return await Task.detached(priority: .userInitiated) { ContentHash.of(file) }.value
    }

    private static func inMacFolders(_ song: Song) -> Bool {
        if case .mac = song.source { true } else { false }
    }

    private static func bytes(of file: URL) -> Int64? {
        (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
    }

    /// The Mac's progress across its steps, weighed by the seconds that the planner expected for each.
    static func weighted(_ estimate: WorkPlanner.Estimate?, _ progress: @escaping @MainActor (Double) -> Void)
        -> @MainActor (MacLink.WorkStep, Double) -> Void {
        let steps = (upload: estimate?.upload ?? 0, separation: estimate?.separation ?? 0, work: estimate?.work ?? 1, download: estimate?.download ?? 0)
        let total = max(0.001, steps.upload + steps.separation + steps.work + steps.download)
        let seen = SeenSteps()
        return { step, value in
            let done: Double
            switch step {
            case .upload: done = steps.upload * value
            case .separation:
                seen.separation = true
                done = steps.upload + steps.separation * value
            case .work where steps.separation > 0 && !seen.separation && value <= 0:
                // The Mac names the work before it starts the separation that the work waits for.
                done = steps.upload
            case .work: done = steps.upload + steps.separation + steps.work * value
            case .download: done = total
            }
            progress(min(0.99, done / total))
        }
    }

    private final class SeenSteps {
        var separation = false
    }

    private static func forced(_ plan: WorkPlanner.Plan) -> WorkPlanner.Plan {
        guard forcedWork == "mac", plan.device == .iPhone, let mac = plan.estimates.first(where: { $0.device != .iPhone }) else { return plan }
        return WorkPlanner.Plan(device: mac.device, estimates: plan.estimates)
    }

    static func describe(_ plan: WorkPlanner.Plan, _ kind: WorkPlanner.Kind) -> String {
        let estimates = plan.estimates.map { estimate in
            let method = kind == .notes ? "" : " by \(estimate.method)"
            return "\(estimate.device) " + String(format: "%.1f s", estimate.total) + method
                + String(format: " (upload %.1f, separation %.1f, work %.1f, download %.1f)", estimate.upload, estimate.separation, estimate.work,
                         estimate.download)
        }
        return "on \(plan.device): " + estimates.joined(separator: "; ")
    }
}

/// What a Mac did with a job that the iPhone asked for.
enum MacWork<Result> {
    /// No Mac took it: the planner picked the iPhone, or no Mac can do it.
    case notTaken
    /// A Mac took it and failed, or its job stopped moving.
    case failed
    case done(Result)

    var failed: Bool {
        if case .failed = self { true } else { false }
    }
}

/// The notes that a Mac sends.
private struct MacNotes: Decodable {
    var notes: [Note]
}
