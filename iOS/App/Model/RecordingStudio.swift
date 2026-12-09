import Foundation

// The contract of the recording screen (Record on the songs face). The engine side (`LiveRecordingStudio` in Engine/)
// records the microphone into lanes, plays them back, mixes and saves them. The screen (App/UI/Recording/) and the
// Live Activity read and drive it through this protocol only, and `MockRecordingStudio` (App/Mocks/) stands in for
// it in UI tests and screenshots.

/// What the transport does at the moment.
enum StudioState: Equatable, Sendable {
    /// Nothing plays or records. The microphone stays open while the screen is up, for the level, the dots and the
    /// tuner.
    case paused
    /// The part before the playhead plays before recording starts (the Pre-roll setting).
    case preRoll
    case recording
    case playing
}

/// How a recording that starts inside earlier audio treats what was there.
enum StudioMode: String, Codable, Sendable {
    /// A new lane over the earlier audio, which stays and plays along.
    case overdub
    /// The selected lane is recorded over from the playhead for as long as the recording lasts. The other lanes play
    /// along.
    case replace
}

/// One lane of a recording: the first take, or one overdub.
struct StudioLane: Identifiable, Equatable, Sendable {
    let id: UUID
    /// "First take", "Overdub 1", "Overdub 2"…
    var name: String
    /// 0…1.5, 1 by default.
    var volume: Float
    /// Where the lane has audio, in seconds from the start of the recording, sorted.
    var spans: [ClosedRange<TimeInterval>]
    /// The parts recorded since the recording was opened in the screen, drawn in red on the waveform.
    var fresh: [ClosedRange<TimeInterval>]
}

/// Takes recorded over a loop. One of them plays; the others stay until Save, which drops them.
struct StudioTakes: Identifiable, Equatable, Sendable {
    let id: UUID
    /// The lane that the takes belong to: a new lane for Overdub, the selected lane for Replace.
    let lane: UUID
    var range: ClosedRange<TimeInterval>
    var count: Int
    /// 0-based index of the take that plays.
    var chosen: Int
}

/// A saved recording or a draft, for the list on the back of the field.
struct StudioRecording: Identifiable, Equatable, Sendable {
    /// A project's id, or `file:<file name>` for a recording in Muskey/Recordings that has no project (made before
    /// the recording screen existed). Opening one of those makes a project for it.
    let id: String
    var name: String
    var key: String?
    var bpm: Double?
    var duration: TimeInterval
    /// When it was last recorded or saved.
    var date: Date
    /// There are changes since the last Save, or it was never saved.
    var unsaved: Bool
    /// The saved file in Muskey/Recordings, nil for a draft that was never saved.
    var file: URL?
    /// 48 levels from 0 to 1 for the row's small waveform.
    var peaks: [Float]
}

/// A microphone that the recording can use.
struct StudioInput: Identifiable, Equatable, Sendable {
    /// AVAudioSessionPortDescription.uid
    let id: String
    /// As iOS names it: "iPhone Microphone", "AirPods Pro"…
    let name: String
}

/// A held note heard while paused.
struct TunerReading: Equatable, Sendable {
    /// "A", "F♯", "B♭": spelled the ring's way.
    var note: String
    var octave: Int
    /// How far off the note is, −50…50.
    var cents: Double
    var frequency: Double
}

/// Why something on the recording screen didn't work. Shown as a red pill on the control that was pressed.
enum StudioFailure: Equatable, Sendable {
    /// The microphone permission was refused. Recovery: Open Settings.
    case microphoneDenied
    /// The microphone couldn't start. Recovery: Retry.
    case noInput
    /// Save couldn't write the file. Recovery: Retry.
    case saveFailed(String)
}

/// The recording screen's engine. Every property that the screen draws is observable, except the live values
/// marked as read on every frame, which change too often to be observed: the screen reads those in a TimelineView.
@MainActor
protocol RecordingStudio: AnyObject, Observable {
    // MARK: The open recording

    /// The id of the open recording (see `StudioRecording.id`), nil before one is opened.
    var recordingID: String? { get }
    /// Its saved name, or the name that Save suggests: the key and tempo heard ("A minor · 92 BPM") or "Recording 4".
    var name: String { get }
    var state: StudioState { get }
    var mode: StudioMode { get set }
    var lanes: [StudioLane] { get }
    /// The lane that Replace records over. The first lane while nothing else was picked.
    var selectedLane: UUID? { get set }
    var takes: [StudioTakes] { get }
    /// A region that playback repeats and that a recording fills with takes, one per pass.
    var loop: ClosedRange<TimeInterval>? { get set }
    /// The length of the recording. It grows while the recording runs, and is read on every frame then.
    var duration: TimeInterval { get }
    /// The key heard so far as a Muskey key name ("F#m", "E"), nil until enough music was heard. Only the parts that
    /// the lanes keep count, as on the Mac.
    var key: String? { get }
    var bpm: Double? { get }
    /// There are changes since the last Save, or the recording was never saved.
    var unsaved: Bool { get }
    var failure: StudioFailure? { get }

    // MARK: Live values, read on every frame

    /// The playhead, in seconds from the start of the recording.
    var position: TimeInterval { get }
    /// The microphone's level from 0 (−60 dBFS) to 1 (0 dBFS), or the output's while playing.
    var level: Float { get }
    /// The input reached full scale in the last 0.6 seconds.
    var clipping: Bool { get }
    /// 16 bands from 80 Hz to 8 kHz, each 0…1: of the microphone while recording or paused, of the output while playing.
    var bands: [Float] { get }
    /// A steady note, while paused and nothing plays.
    var tuner: TunerReading? { get }
    /// `columns` levels from 0 to 1 over `range`: of one lane, or of the mix when `lane` is nil. A column with no audio
    /// is 0; a column after the end is −1.
    func peaks(lane: UUID?, columns: Int, in range: ClosedRange<TimeInterval>) -> [Float]

    // MARK: What was heard

    /// What a lane sounds like, quarter second by quarter second, in the recording's time, from Apple's sound
    /// classifier as the Mac's microphone recording hears it: the kind of each cell (music, speech, noise, silence),
    /// the cells that the classifier hasn't reached yet (a music score of −1), the edits, and so the parts that the
    /// lane keeps (`regions()`) and the pieces that a tap changes (`pieces()`). Cells where the lane has no audio are
    /// silent. Nil for a lane with no audio yet. While the recording runs it grows, and it is read on every frame then.
    func analysis(of lane: UUID) -> RecordingAnalysis?
    /// A tap on a lane's waveform: a part that the lane keeps is left out, and a run of one kind that it leaves out is
    /// kept, as `RecordingAnalysis.toggle(at:)` does.
    func togglePart(of lane: UUID, at time: TimeInterval)
    /// A drag of an edge of a part that a lane keeps, as `RecordingAnalysis.moveEdge(of:start:to:)` does.
    func moveEdge(of lane: UUID, part: ClosedRange<TimeInterval>, start: Bool, to time: TimeInterval)
    /// How readily silence, noise and speech are heard, for every lane of the open recording. A change sorts what was
    /// already recorded again at once. A new recording starts with the last one's.
    var sensitivity: RecordingSensitivity { get set }
    /// The kind that the microphone hears now, while recording or paused. Nil while playing, and before the
    /// classifier's first window.
    var hearing: SoundKind? { get }
    /// Where the sound heard now sits on each of the three sensitivity bars, 0…1, as the Mac's sensitivity row marks
    /// it: a bar filled past its mark takes that sound as its kind. Empty while `hearing` is nil.
    var marks: [SoundKind: Double] { get }
    /// What Save keeps, inside the trim: the time where any lane keeps a part. Empty when no lane keeps a part, and
    /// Save then keeps the whole trim.
    var kept: [ClosedRange<TimeInterval>] { get }

    // MARK: Transport

    /// Opens a new, empty recording. It records nothing until `record()`.
    func newRecording()
    /// Opens a saved recording or a draft. The one that was open stays as a draft when it has unsaved changes.
    func open(_ id: String) async throws
    /// Records from the playhead: at the end of the recording it continues the selected lane; inside earlier audio it
    /// records as `mode` says, after the pre-roll; with a loop, it records takes over the loop until `pause()`.
    func record()
    /// Stops recording or playing. The playhead stays where it was.
    func pause()
    /// Plays the mix from the playhead (from the start when the playhead is at the end).
    func play()
    func seek(to time: TimeInterval)
    func chooseTake(_ takes: UUID, _ index: Int)
    func setVolume(_ volume: Float, of lane: UUID)
    /// Removes a lane. `undoDeleteLane()` brings back the last one removed until another change is made.
    func deleteLane(_ lane: UUID)
    func undoDeleteLane()
    /// Clears `failure`.
    func dismissFailure()

    // MARK: Saving

    /// The part that Save keeps, nil for all of it.
    var trim: ClosedRange<TimeInterval>? { get set }
    /// The part from just before the first sound to just after the last one.
    func autoTrim() -> ClosedRange<TimeInterval>?
    /// Mixes the lanes, as set, into an Apple Lossless file in Muskey/Recordings named `name` (replacing the earlier
    /// save of this recording), drops the takes that weren't chosen, and stores the key and tempo for the library.
    /// Only `kept` is saved, its parts joined with 15 ms fades, as the Mac's Save Song does with a recording; inside
    /// it, the parts that a lane leaves out are muted with 15 ms fades. With nothing kept, the whole trim is saved.
    func save(name: String) async throws -> URL
    /// Drops the changes since the last Save. A recording that was never saved is deleted.
    func discard()
    /// Stops the microphone and playback when the screen closes. A recording with unsaved changes stays as a draft.
    func close()

    // MARK: The list

    /// Saved recordings and drafts, newest first.
    var recordings: [StudioRecording] { get }
    /// Deletes a recording: its file and its project. `undoDelete()` brings back the last one until another delete.
    func delete(_ id: String)
    func undoDelete()

    // MARK: Input

    var inputs: [StudioInput] { get }
    /// The id of the microphone in use, nil for iOS's choice.
    var input: String? { get set }
    /// Input gain in decibels, −12…+12, 0 by default.
    var gain: Float { get set }
    /// The microphone plays in the headphones while recording.
    var monitor: Bool { get set }
    /// Headphones are connected, so Monitor can play without feedback.
    var canMonitor: Bool { get }
    /// iOS's voice processing on the microphone: noise suppression and echo cancellation.
    var voiceIsolation: Bool { get set }
    /// Seconds played before a recording that starts inside earlier audio: 0, 1, 2 or 4. 2 by default.
    var preRoll: TimeInterval { get set }
}
