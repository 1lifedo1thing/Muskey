import Foundation

// The contracts between the parts of the app. Each part is built and tested on its own against these protocols:
// the engine (Engine/), the Mac link (App/Mac/), lyrics and analysis (App/Lyrics/), CarPlay (CarPlay/) and the UI (App/UI/).
// `Services.live` wires the real implementations; `Services.mock` (App/Mocks) drives the UI in previews and UI tests.

/// State of the instrument separation of the song that plays.
enum StemsState: Equatable, Sendable {
    /// Nothing separated, and nothing asked for yet.
    case none
    /// Separation runs; `progress` is the part of the song that is ready, 0…1.
    case separating(progress: Double)
    /// Every instrument of the whole song is ready.
    case ready
    /// The models aren't downloaded, or separation failed.
    case failed(String)
}

/// How loud the output plays at the moment that is heard, which moves the waveform in time with the song.
struct OutputMeter: Equatable, Sendable {
    /// Loudness from 0 (−48 dBFS or quieter) to 1 (full scale), rising at once and falling over about 250 ms.
    var level: Float = 0
    /// From 0 to 1: jumps on a beat or a hit, by how much louder it is than the last half second of the song, then falls
    /// to a third every 120 ms.
    var pulse: Float = 0

    static let silent = OutputMeter()
}

/// Plays one song with key, tempo and instrument changes. Implemented in Engine/ with Rubber Band R3 and varispeed,
/// exactly like Muskey Player on the Mac: varispeed changes speed and pitch together, and Rubber Band corrects the
/// pitch by −12·log2(speed) semitones on top of the key shift.
@MainActor
protocol AudioEngine: AnyObject {
    /// Opens a local file. Returns its duration.
    func load(_ url: URL) async throws -> TimeInterval
    /// Opens a live AAC or PCM stream from the Mac (songs that only play there). Seeking is done by the Mac.
    func loadStream(_ url: URL, headers: [String: String]) async throws
    /// Switches from the stream to a downloaded copy of the same song at the same position, without a gap.
    func switchToFile(_ url: URL, at time: TimeInterval) async throws
    func play()
    func pause()
    func seek(to time: TimeInterval)
    var currentTime: TimeInterval { get }
    var duration: TimeInterval { get }
    var isPlaying: Bool { get }
    /// Key shift in semitones, −12…+12.
    func setSemitones(_ semitones: Double)
    /// Playback speed, 0.5…1.5.
    func setSpeed(_ speed: Double)
    /// Volume of each instrument, 0…1.5. Only applies once stems exist for the song.
    func setStemVolumes(_ volumes: [Stem: Float])
    /// Starts separating the current song's instruments (the first time any instrument changes).
    func separateStems()
    var stemsState: StemsState { get }
    /// Current level of each instrument, 0…1, for the volume rings.
    func stemLevel(_ stem: Stem) -> Float
    /// How loud the iPhone's output plays at the moment that is heard: a song of the iPhone or a Mac's sound that
    /// streams to it. Silent while the song plays on the Mac's speakers.
    var outputMeter: OutputMeter { get }
    /// Region loop. Nil clears it.
    func setLoop(_ range: ClosedRange<TimeInterval>?)
    /// Bars of the whole song for the waveform, 0…1 each.
    func waveform(bins: Int) async -> [Float]
    /// Bars of some instruments mixed at full volume, once stems exist, on the scale of the song's bars.
    func waveform(of instruments: [Stem], bins: Int) async -> [Float]
    /// The rewind effect of the Mac's karaoke start-over: a backspin to 0, then play.
    func rewindToStart()
    /// The moment that played when the instruments were first changed, once its stems are there and the song still
    /// plays as it was: the player fades out and starts again from it. Nil otherwise.
    var stemsArrivedAt: TimeInterval? { get }
    /// The output plays the stems, so a change of the instruments is heard.
    var stemsHeard: Bool { get }
    /// Where the song starts again with its stems once they arrived for the moment `asked`: a few seconds before the
    /// moment that plays, or earlier, where the separation stays ahead of the song until its end. Nil while the stems
    /// separated after `asked` would run out before the end of the song.
    func stemsRestart(from asked: TimeInterval) -> TimeInterval?
    /// While the song waits to start again with its stems: how much of the stems that the restart waits for are
    /// separated, from 0 to 1. Nil when nothing waits.
    var stemsWaitProgress: Double? { get }
    /// Volume of the whole output, 0…1, for the fade of From the start.
    func setOutputVolume(_ volume: Float)
    /// Uses stems that came from the Mac (the stems cache format of the Mac's StemsCache.swift) for the loaded song.
    func useStems(at url: URL)
    /// The loaded song's stems are on the iPhone, separated here before or copied from a Mac.
    func stemsOnDisk() async -> Bool
    /// The loaded song's file, which goes to a Mac that separates it.
    var songFile: URL? { get }
    /// The lowest and highest sung MIDI notes of the vocals, ignoring the outer 5%, once the stems exist (My voice).
    func melodyRange() async -> (low: Double, high: Double)?
    /// Writes the loaded song with the current key, tempo and instrument volumes to an M4A file (Share).
    func render(to url: URL, progress: @Sendable @escaping (Double) -> Void) async throws
    /// Called on the main actor when the song reaches its end (not called while looping or repeating).
    var onEnd: (() -> Void)? { get set }
    /// Called when anything above changes, so observers can refresh.
    var onChange: (() -> Void)? { get set }
}

/// Reads the key and tempo of a local file (Essentia, as the Mac's `KeyAnalyzer.read`).
protocol SongAnalyzer: Sendable {
    func analyze(_ url: URL) async -> (key: String?, bpm: Double?)
}

/// One timed lyrics line.
struct LyricLine: Hashable, Codable, Sendable {
    var time: TimeInterval
    var text: String
}

enum LyricsState: Equatable, Sendable {
    case none
    case loading
    case ready(lines: [LyricLine], credit: String?, estimated: Bool)
    case unavailable
    /// No source has the song's lyrics, and a Mac's Whisper or the iPhone's speech transcriber writes them from the
    /// vocals: the fraction done, nil until it is known.
    case writing(Double?)
    /// Writing them failed on every device that tried.
    case writeFailed
}

/// Finds and times lyrics: LRCLIB, lrc.red, NetEase and AMLL at once, Apple's speech transcriber and the aligner.
protocol LyricsService: Sendable {
    func lyrics(for song: Song, audio: URL?) async -> LyricsState
    /// Times lyrics that `lyrics(for:audio:)` gave as estimated by ear, which takes from seconds to a minute, so the
    /// estimate shows meanwhile. Nil when they can't be timed better.
    func timed(for song: Song, audio: URL?) async -> LyricsState?
    /// Lyrics that wait to be timed by ear, for a Mac that times them. Nil when they don't wait.
    func untimed(for song: Song) -> UntimedLyrics?
    /// Times the lyrics by the lines that a Mac's lyrics timing model found in the vocals. Nil when it found too few.
    func timed(for song: Song, fitted: FittedLyrics) -> LyricsState?

    /// No source had the song's lyrics, and none were written by ear yet. False for an instrumental, and for a lookup
    /// that failed, which Retry asks again.
    func unwritten(for song: Song) -> Bool
    /// The iPhone has a speech model for the language that it guesses for the song.
    func canWrite(_ song: Song) async -> Bool
    /// Writes the lyrics by ear on the iPhone and keeps them: the lines, or `.unavailable` when nothing was sung. Nil
    /// when it failed.
    func write(for song: Song, audio: URL, progress: @escaping @Sendable (Double) -> Void) async -> LyricsState?
    /// Keeps the lines that a Mac's Whisper wrote: the lines, or `.unavailable` when nothing was sung.
    func written(for song: Song, lines: [LyricLine]) -> LyricsState
    /// Forgets that no source had the song, or that it is instrumental, so the sources are asked again.
    func forget(_ song: Song)
}

extension LyricsService {
    func timed(for song: Song, audio: URL?) async -> LyricsState? { nil }
    func untimed(for song: Song) -> UntimedLyrics? { nil }
    func timed(for song: Song, fitted: FittedLyrics) -> LyricsState? { nil }
    func unwritten(for song: Song) -> Bool { false }
    func canWrite(_ song: Song) async -> Bool { false }
    func write(for song: Song, audio: URL, progress: @escaping @Sendable (Double) -> Void) async -> LyricsState? { nil }
    func written(for song: Song, lines: [LyricLine]) -> LyricsState { .unavailable }
    func forget(_ song: Song) {}
}

/// The lines of lyrics that wait to be timed by ear, and the ways of timing them that were tried (`fit-vocals`,
/// `heard-song` and the others of `LyricsCache.Entry.timedBy`).
struct UntimedLyrics: Equatable, Sendable {
    var lines: [String]
    var tried: [String]
}

/// Where a Mac's lyrics timing model found lines in the vocals.
struct FittedLyrics: Decodable, Equatable, Sendable {
    /// The index of each line that was found, and the second at which its first word is sung.
    var lines: [Int]
    var starts: [Double]
    /// Lines with words to sing.
    var sung: Int
    /// Enough lines were found to time the others by.
    var usable: Bool

    var fitted: [Int: Double] { Dictionary(zip(lines, starts), uniquingKeysWith: { first, _ in first }) }
}

/// Separates whole songs into stems with the Core ML models, in the Mac's stems cache format.
protocol StemSeparator: Sendable {
    func cachedStems(for song: Song) -> URL?
    func separate(_ url: URL, song: Song, progress: @Sendable @escaping (Double) -> Void) async throws -> URL
}

/// A command for a song that plays on the Mac and streams to the iPhone: the Mac changes its sound, not the iPhone.
enum RemoteCommand: Sendable, Equatable {
    case play, pause, fromTheStart
    case seek(TimeInterval)
    case semitones(Int)
    case speed(Double)
    case volumes([Stem: Float])
    case loop(ClosedRange<TimeInterval>?)
}

/// Where a song that plays on the Mac is heard: the Mac's speakers, or the iPhone through the stream.
enum MacOutput: String, Codable, Sendable { case mac, iPhone }

/// A paired Mac as the songs face and Settings show it.
struct MacInfo: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var name: String
    /// Addresses to try, in order: local network, then the tailnet name.
    var addresses: [String]
    var port: Int
    var key: String
    var https: Bool
}

enum MacStatus: Equatable, Sendable {
    case connected
    case connecting
    case unreachable
    /// The Mac answers, but not to this pairing key: it was paired again with another iPhone or its key changed.
    case refused
}

/// Talks to paired Macs: songs of their folders, copies and streams, links, folder sync and stems.
@MainActor
protocol MacService: AnyObject {
    var macs: [MacInfo] { get }
    var current: MacInfo? { get set }
    func status(of mac: MacInfo) -> MacStatus
    /// Asks the Mac whether it answers now, also right after it didn't, and waits for its answer.
    func check(_ mac: MacInfo) async -> MacStatus
    /// Pairs from the URL in the Mac's QR code.
    func pair(with url: URL) async throws -> MacInfo
    func forget(_ mac: MacInfo)
    /// Songs of the current Mac's folders, with album and artist tags.
    func songs() async throws -> [Song]
    /// Copies a Mac song (and its cached stems, if the Mac has them) into the cache. Reports progress 0…1.
    func copy(_ song: Song, progress: @Sendable @escaping (Double) -> Void) async throws -> URL
    /// The stream URL and headers that play a Mac song or a Mac-only song on the iPhone.
    func stream(_ song: Song) async throws -> (url: URL, headers: [String: String])
    /// Seconds that a copy of `bytes` should take, from the speed of the last transfers.
    func estimatedSeconds(forBytes bytes: Int64) -> Double
    /// What a link holds, read by the Mac: a song, or the songs of a playlist or an album.
    func linkDetails(_ link: URL) async throws -> MacWire.LinkDetails
    /// Sends a link to the Mac, which downloads it with yt-dlp and returns the file, tagged with `names` when given.
    func download(link: URL, names: MacWire.LinkNames?, progress: @Sendable @escaping (Double) -> Void) async throws -> URL
    /// Two-way sync of the Mac's Synced folder with the iPhone's Muskey folder.
    func sync() async throws
    /// A sync that stopped before removing many files, while its reminder shows.
    var syncStop: SyncStop? { get }
    /// Runs the stopped sync again: `remove` removes the files that it named, otherwise they are copied back to the side
    /// that lacks them.
    func answerSyncStop(remove: Bool) async throws
    /// Puts the reminder of a stopped sync away, until a sync stops for other files.
    func dismissSyncStop()
    /// Add Album: the Mac downloads every song of an album or a playlist into its synced folder, tagged and with the
    /// album's cover, and the folder sync brings them over. `progress` gets each status until the album is added.
    func addAlbum(link: URL, progress: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus
    /// Follows an album that the Mac adds, by the status that the Mac gave when it started, until it is added.
    func watchAlbum(_ started: AlbumStatus, progress: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus
    /// Analyze: the key and tempo that the Mac knows for one of its songs, or that a short listen on the Mac finds now.
    func key(of song: Song) async throws -> (key: String?, bpm: Double?)
    /// Where songs that play on the Mac are heard.
    var output: MacOutput { get set }
    /// Sends a change to the Mac while a song streams from it.
    func send(_ command: RemoteCommand) async
    /// The song that the Mac plays from another app (Spotify, Music), which can only stream.
    func nowPlaying() async -> Song?
    /// Cover art of a Mac song's album.
    func cover(for song: Song) async -> Data?
    /// Copies the stems that the Mac already separated for a song, if it has them.
    func stems(for song: Song) async -> URL?
    /// Keeps the cached copy of a Mac song on the iPhone (swipe left), so it never expires from the cache.
    func keep(_ song: Song) async throws
    func isKept(_ song: Song) -> Bool
    /// The cached copy of a Mac song, if it was copied before.
    func cachedFile(for song: Song) -> URL?
    /// The folder of a Mac's last listing that is also its Synced folder: empty when none is, nil when the Mac doesn't
    /// say, as an older Mac doesn't.
    func syncedRoot(of macID: String) -> String?
    /// Delete: the current Mac moves its songs among `songs` to its Trash, and the files of its Synced folder at the
    /// paths of the iPhone songs among them. Gives the paths that the Mac moved or had no file at.
    func trash(_ songs: [Song]) async throws -> [String]
    /// Remove on a folder: the current Mac stops listing the songs of one of its folders, by its name in the listing.
    /// No file is deleted.
    func unshare(root: String) async throws
    var onChange: (() -> Void)? { get set }
}

extension MacService {
    func download(link: URL, progress: @Sendable @escaping (Double) -> Void) async throws -> URL {
        try await download(link: link, names: nil, progress: progress)
    }

    /// The paired Mac with this id.
    func mac(id: String?) -> MacInfo? { macs.first { $0.id == id } }
}

/// The downloadable Core ML models.
enum ModelKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case instruments, lyricsTiming, winds, notes
    var id: String { rawValue }
    var name: String {
        switch self {
        case .instruments: "Instruments"
        case .lyricsTiming: "Lyrics timing"
        case .winds: "Winds"
        case .notes: "Notes"
        }
    }

    /// Download size in bytes, of the files that the Mac downloads too.
    var size: Int64 {
        switch self {
        case .instruments: 328_096_464
        case .lyricsTiming: 289_322_828
        case .winds: 82_776_494
        case .notes: 33_437_377
        }
    }
}

/// Downloads, finds and removes the models (the Mac's ModelDownload.swift, from the same hosted files).
@MainActor
protocol ModelStore: AnyObject {
    /// Folder or file of a downloaded model, nil when it isn't downloaded.
    func url(of model: ModelKind) -> URL?
    /// The downloaded model came from an earlier hosted file. It still works, and a download replaces it.
    func outdated(_ model: ModelKind) -> Bool
    /// Progress 0…1 of the models that download now.
    var downloading: [ModelKind: Double] { get }
    func download(_ model: ModelKind) async throws
    func remove(_ model: ModelKind)
    var onChange: (() -> Void)? { get set }
}

/// One transcribed note.
struct Note: Hashable, Codable, Sendable {
    /// MIDI pitch.
    var pitch: Int
    var start: TimeInterval
    var duration: TimeInterval
    var velocity: Float
}

/// Transcribes the notes of one instrument (Dettato in Core ML, as on the Mac).
/// Why Transcribe can't start yet: something it needs isn't on the iPhone.
enum NotesError: Error, Equatable {
    /// The Notes model isn't downloaded.
    case modelMissing
    /// The instrument isn't separated for the part of the song that Transcribe hears.
    case notSeparated
}

protocol NotesTranscriber: Sendable {
    func transcribe(_ audio: URL, stem: Stem?, range: ClosedRange<TimeInterval>?, progress: @Sendable @escaping (Double) -> Void) async throws -> [Note]
}

/// Records from the microphone into the Muskey folder's Recordings, and finds the key of what was recorded.
@MainActor
protocol MicRecorder: AnyObject {
    var isRecording: Bool { get }
    var elapsed: TimeInterval { get }
    /// Input level 0…1, for a meter.
    var level: Float { get }
    func start() throws
    /// Stops and returns the recorded file in Muskey/Recordings.
    func stop() async throws -> URL
}

extension AudioEngine {
    var stemsArrivedAt: TimeInterval? { nil }
    var stemsHeard: Bool { stemsState == .ready }
}
