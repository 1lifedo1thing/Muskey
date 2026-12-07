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
    /// Region loop. Nil clears it.
    func setLoop(_ range: ClosedRange<TimeInterval>?)
    /// Bars of the whole song for the waveform, 0…1 each.
    func waveform(bins: Int) async -> [Float]
    /// Bars of one instrument, once stems exist.
    func waveform(of stem: Stem, bins: Int) async -> [Float]
    /// The rewind effect of the Mac's karaoke start-over: a backspin to 0, then play.
    func rewindToStart()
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
}

/// Finds and times lyrics: LRCLIB, lrc.red, NetEase and AMLL at once, Apple's speech transcriber and the aligner.
protocol LyricsService: Sendable {
    func lyrics(for song: Song, audio: URL?) async -> LyricsState
}

/// Separates whole songs into stems with the Core ML models, in the Mac's stems cache format.
protocol StemSeparator: Sendable {
    func cachedStems(for song: Song) -> URL?
    func separate(_ url: URL, song: Song, progress: @Sendable @escaping (Double) -> Void) async throws -> URL
}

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
}

/// Talks to paired Macs: songs of their folders, copies and streams, links, folder sync and stems.
@MainActor
protocol MacService: AnyObject {
    var macs: [MacInfo] { get }
    var current: MacInfo? { get set }
    func status(of mac: MacInfo) -> MacStatus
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
    /// Sends a link to the Mac, which downloads it with yt-dlp and returns the file.
    func download(link: URL, progress: @Sendable @escaping (Double) -> Void) async throws -> URL
    /// Two-way sync of the Mac's Synced folder with the iPhone's Muskey folder.
    func sync() async throws
    var onChange: (() -> Void)? { get set }
}
