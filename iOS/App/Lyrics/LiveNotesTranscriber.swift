import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Notes")

/// Transcribes notes with Dettato in Core ML, as the Mac's notes window does (Dettato.swift, with its GRUs on
/// Accelerate). One instrument is heard from the song's stems; without an instrument, the whole song is. Drums have no
/// notes. With a range, Dettato hears two more seconds on each side of it, so the notes at its edges are found as they
/// are in the whole song.
struct LiveNotesTranscriber: NotesTranscriber {
    /// The seconds on each side of a range that Dettato hears with it (the Mac's `NotesPipeline.regionContext`).
    static let context = 2.0

    func transcribe(_ audio: URL, stem: Stem?, range: ClosedRange<TimeInterval>?, progress: @Sendable @escaping (Double) -> Void) async throws -> [Note] {
        guard Dettato.installed else { throw NotesError.modelMissing }
        if stem == .drums { return [] }
        let heard = range.map { max(0, $0.lowerBound - Self.context) ... $0.upperBound + Self.context }
        let started = Date()
        let (found, length) = try await Task.detached(priority: .userInitiated) { () throws -> ([TranscribedNote], TimeInterval) in
            let samples: [Float]
            if let stem {
                // A loop is heard from the stems as soon as its part of the song is separated.
                let lookup = heard.map { StemsLookup.file(for: audio, covering: $0) } ?? StemsLookup.file(for: audio)
                guard let stems = lookup else { throw NotesError.notSeparated }
                samples = try Dettato.resample(StemsFile(url: stems).mono(stem, range: heard), from: StemsFile.rate)
            } else {
                samples = try SongAudio.mono(audio, rate: Dettato.rate, range: heard)
            }
            try Task.checkCancellation()
            return try (Dettato.transcribe(samples, program: stem?.program ?? 0, progress: progress), Double(samples.count) / Dettato.rate)
        }.value
        let offset = heard?.lowerBound ?? 0
        let notes = Self.notes(found, offset: offset, in: range)
        let seconds = Date().timeIntervalSince(started)
        // The planner weighs this speed against a Mac's.
        PhoneWorkSpeed.record(.notes, audio: length, seconds: seconds)
        log.notice("notes: \(notes.count) of the \(stem?.name ?? "song", privacy: .public) in \(String(format: "%.1f", seconds), privacy: .public) s")
        return notes
    }

    /// Notes moved to the song's time. With a range, the notes that start in it, with their ends cut at its end; a
    /// note that starts a moment before the range stays, since a loop set by hand can start just after the attack of its
    /// first note.
    static func notes(_ found: [TranscribedNote], offset: Double, in range: ClosedRange<TimeInterval>?) -> [Note] {
        found.compactMap { note -> Note? in
            // Dettato's onsets are refined between frames, which can put the first note a few milliseconds before 0.
            let start = max(0, note.start + offset)
            var end = note.end + offset
            if let range {
                guard start >= range.lowerBound - 0.05, start < range.upperBound else { return nil }
                end = min(end, range.upperBound)
            }
            // Dettato hears no velocity.
            return Note(pitch: note.pitch, start: start, duration: max(0, end - start), velocity: 1)
        }
    }
}
