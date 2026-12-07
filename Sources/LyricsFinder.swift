import Foundation

/// The lyrics of a song, one entry per line, with the second in the song where each line starts.
struct Lyrics: Hashable, Sendable {
    struct Line: Hashable, Sendable {
        let time: Double
        /// Empty for a break between verses.
        let text: String
    }

    enum Timing: Hashable, Sendable {
        /// The times come with the lyrics.
        case synced
        /// Estimated from the length of each line, and the panel scrolls by them without marking a line as the one
        /// sung now.
        case estimated
        /// From the words that Muskey heard in the song.
        case heard
        /// Written by Whisper from what it heard, for a song that LRCLIB doesn't have.
        case written
    }

    var lines: [Line]
    var timing: Timing
    /// The service that the lyrics came from, for the credit under them. Nil for lyrics added by hand or written by
    /// Whisper.
    var source: LyricsSource? = nil
    /// The times come from a version of the song of another length, like a music video with an intro. The lines keep
    /// their spacing, and the song is heard to find where they start.
    var otherVersion = false

    /// The lyrics as text for editing: LRC when they come with times, plain otherwise.
    var text: String {
        timing == .synced || timing == .written ? lrc : lines.map(\.text).joined(separator: "\n")
    }

    var lrc: String {
        lines.map { line in
            let minutes = Int(line.time) / 60
            let seconds = line.time - Double(minutes * 60)
            return String(format: "[%02d:%05.2f] %@", minutes, seconds, line.text)
        }.joined(separator: "\n")
    }

    /// The same lyrics with every line `offset` seconds later.
    func moved(by offset: Double) -> Lyrics {
        var moved = self
        moved.lines = lines.map { Line(time: max(0, $0.time + offset), text: $0.text) }
        return moved
    }

    /// The line sung at `position`, or nil before the first line.
    func line(at position: Double) -> Int? {
        var low = 0, high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].time <= position { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : low - 1
    }

    /// LRC lines like `[01:23.45] text`. A line can carry several times, for a chorus that repeats, and tags like
    /// `[ar: …]` carry no time and are skipped.
    static func parse(lrc: String) -> Lyrics? {
        var lines: [Line] = []
        for raw in lrc.split(whereSeparator: \.isNewline) {
            var rest = Substring(raw)
            var times: [Double] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let stamp = rest[rest.index(after: rest.startIndex) ..< close]
                let parts = stamp.split(separator: ":")
                guard parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]) else { break }
                times.append(minutes * 60 + seconds)
                rest = rest[rest.index(after: close)...]
            }
            // Word-timed LRC puts a stamp like `<00:31.41>` before each word.
            let text = rest.replacing(Self.wordStamp, with: "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            lines += times.map { Line(time: $0, text: text) }
        }
        guard lines.contains(where: { !$0.text.isEmpty }) else { return nil }
        return Lyrics(lines: lines.sorted { $0.time < $1.time }, timing: .synced)
    }

    private static let wordStamp = try! Regex(#"<\d+:\d+(?:[.:]\d+)?>"#)

    /// Times for lyrics that come without them: the lines are spread over the part of the song that most likely
    /// has vocals, each one taking time in proportion to its syllables, with a pause at each break between verses.
    static func estimate(plain: String, duration: Double) -> Lyrics? {
        // Lines of a pasted text can come with spaces, and blank lines in a row are one break between verses.
        var texts: [String] = []
        for raw in plain.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty, texts.last?.isEmpty != false { continue }
            texts.append(text)
        }
        while texts.last?.isEmpty == true { texts.removeLast() }
        guard !texts.isEmpty else { return nil }
        let times = LyricsAligner.estimate(texts, duration: duration)
        return Lyrics(lines: zip(times, texts).map { Line(time: $0, text: $1) }, timing: .estimated)
    }
}

/// What a lookup of a song's lyrics answered, and the state of the lyrics panel on the Mac.
enum LyricsAnswer: Equatable, Sendable {
    case none
    case loading
    case found(Lyrics)
    case instrumental
    case notFound
    case failed
}

#if os(macOS)
    /// The iPhone app has a `LyricsState` of its own for its lyrics face, so the shared name is the Mac's alone.
    typealias LyricsState = LyricsAnswer
#endif

/// Finds lyrics on LRCLIB (lrclib.net), lrc.red, NetEase Cloud Music and the AMLL TTML DB at once
/// (LyricsSources.swift). Only the title,
/// artist, album and length of the song are sent, and only while the lyrics panel is open. Each song is asked for
/// once: lyrics, a song without lyrics and a failed request are kept until the app quits, and a failed request is
/// asked again only by Retry. Main thread only, apart from the requests. The iPhone app compiles the lookup and keeps
/// its own cache of the answers.
final class LyricsFinder: @unchecked Sendable {
    #if os(macOS)
        private var results: [String: LyricsAnswer] = [:]
        private var waiting: [String: [(LyricsAnswer) -> Void]] = [:]
    #endif
    let session: URLSession

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        configuration.httpAdditionalHeaders = [
            "User-Agent": "Muskey/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1") (https://lowtechguys.com/muskey)",
        ]
        return configuration
    }

    /// Tests pass a configuration that answers with recorded responses.
    init(configuration: URLSessionConfiguration = LyricsFinder.configuration()) {
        session = URLSession(configuration: configuration)
    }

    static let maxBytes = 1_000_000

    #if os(macOS)
        /// The key that a song's lyrics are kept under.
        static func id(_ track: NowPlaying.Track) -> String? {
            guard let title = track.title, !title.isEmpty else { return nil }
            let length: String = track.duration.map { String(Int($0.rounded())) } ?? ""
            let parts: [String] = track.song.map { $0 ?? "" } + [length]
            return parts.joined(separator: "\u{1F}")
        }

        /// The lyrics known for the song, if it was asked for already.
        func known(_ track: NowPlaying.Track) -> LyricsState? { Self.id(track).flatMap { results[$0] } }

        func forget(_ track: NowPlaying.Track) {
            if let id = Self.id(track) { results[id] = nil }
        }

        /// Lyrics that came from elsewhere, for a test with a made-up song.
        func keep(_ state: LyricsState, for track: NowPlaying.Track) {
            if let id = Self.id(track) { results[id] = state }
        }

        func find(_ track: NowPlaying.Track, done: @escaping (LyricsAnswer) -> Void) {
            guard let id = Self.id(track), let title = track.title else { return done(.notFound) }
            if let result = results[id] { return done(result) }
            if waiting[id] != nil { waiting[id]?.append(done); return }
            waiting[id] = [done]
            let artist = track.artist ?? ""
            let album = track.album, duration = track.duration
            Task { [self] in
                let result = await lookup(title: title, artist: artist, album: album, duration: duration)
                DispatchQueue.main.async { [self] in
                    results[id] = result
                    for callback in waiting.removeValue(forKey: id) ?? [] { callback(result) }
                }
            }
        }
    #endif

    struct Record: Decodable {
        let trackName: String?
        let artistName: String?
        let duration: Double?
        let instrumental: Bool?
        let plainLyrics: String?
        let syncedLyrics: String?
    }

    /// A 404 means LRCLIB has no such song, which is an answer and not a failure.
    func get<T: Decodable>(_ path: String, _ query: [String: String]) async throws -> T? {
        var components = URLComponents(string: "https://lrclib.net/api/\(path)")!
        components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let (data, response) = try await session.data(from: components.url!)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200, data.count <= Self.maxBytes else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// The title without what streaming and video sites add to it (`Song - Remastered 2011`, `Song (feat. X)`,
    /// `Artist - Song (Official Video)`), and the artist, taken from the title when a video site puts it there.
    static func clean(_ title: String, artist: String) -> (title: String, artist: String) {
        var title = title
        var artist = artist
        if let dash = title.range(of: " - ") {
            let before = title[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
            let after = title[dash.upperBound...].trimmingCharacters(in: .whitespaces)
            let named = normalized(artist), first = normalized(before)
            // `Artist - Song` on a video site, where the artist field holds a channel like `Artist Official`.
            if !first.isEmpty, !named.isEmpty, named.contains(first) || first.contains(named) {
                title = after
                artist = before
            } else {
                title = before
            }
        }
        // Brackets that name a version or a video go, and the rest, like `(Remix)`, stay part of the title.
        let original = title
        title = title.replacing(Self.brackets) { match in
            let inside = original[match.range].lowercased().trimmingCharacters(in: .whitespaces)
            let version = ["(feat", "[feat", "(ft.", "(with "].contains { inside.hasPrefix($0) }
                || ["remaster", "official", "video", "audio", "lyric", "visualizer", "live"].contains { inside.contains($0) }
            return version ? "" : String(original[match.range])
        }
        return (title.trimmingCharacters(in: .whitespaces), artist)
    }

    /// The first artist of each, one inside the other: `Daft Punk` and `Daft Punk, Pharrell Williams` match.
    static func sameArtist(_ a: String, _ b: String) -> Bool {
        func first(_ text: String) -> String {
            let cut = [",", "&", " feat", " ft.", " x ", " and "].compactMap { text.range(of: $0, options: .caseInsensitive)?.lowerBound }.min()
            return normalized(cut.map { String(text[..<$0]) } ?? text)
        }
        let x = first(a), y = first(b)
        return !x.isEmpty && !y.isEmpty && (x.contains(y) || y.contains(x))
    }

    private static let brackets = try! Regex(#"\s*[\(\[][^\)\]]*[\)\]]"#)

    /// Letters and digits only, in lowercase and without accents, for comparing titles and artists.
    static func normalized(_ text: String) -> String {
        text.lowercased().folding(options: .diacriticInsensitive, locale: nil).filter { $0.isLetter || $0.isNumber }
    }
}

