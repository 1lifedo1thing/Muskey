import CryptoKit
import Foundation
import NaturalLanguage
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Lyrics")

/// Lyrics with the Mac's code: LRCLIB, lrc.red, NetEase and AMLL asked at once (LyricsSources.swift), synced lyrics
/// shown as they are, and lyrics without times timed by ear. The lyrics timing model fits the text onto the vocals
/// (or the whole song when it isn't separated), and Apple's speech transcriber times the lines by the words it hears
/// when the model isn't downloaded or makes out too few lines. Until then, or when neither can time them, the lines
/// are spread over the song by their syllables and shown as estimated.
///
/// A song that no source has gets its lyrics written by ear: by a Mac's Whisper (`written(for:lines:)`), or by the
/// iPhone's speech transcriber (`write(for:audio:progress:)`).
///
/// Each song asks the sources once: what they answered, the times found by ear and the lyrics written by ear are kept
/// in Application Support.
final class LiveLyricsService: LyricsService, @unchecked Sendable {
    let cache: LyricsCache
    let finder: LyricsFinder
    /// Songs whose lyrics are being timed, so a second play of the song doesn't time them again at the same time.
    private let timing = OSAllocatedUnfairLock(initialState: Set<String>())
    /// Songs whose lyrics the iPhone writes by ear now.
    private let writing = OSAllocatedUnfairLock(initialState: Set<String>())
    /// The longest that the speech transcriber gets for a song, including a download of its language.
    var hearingLimit: Duration = .seconds(240)
    /// Songs shorter than this get no lyrics written by ear: jingles, intros and sound effects.
    static let shortestWritten: TimeInterval = 30

    init(cache: LyricsCache = LyricsCache(), finder: LyricsFinder = LyricsFinder()) {
        self.cache = cache
        self.finder = finder
    }

    func lyrics(for song: Song, audio: URL?) async -> LyricsState {
        let query = Self.query(song)
        let key = LyricsCache.key(query)
        let earlier = cache[key]
        if let earlier, earlier.isCurrent { return earlier.state }
        let answer = await finder.lookup(title: query.title, artist: query.artist, album: query.album, duration: query.duration)
        switch answer {
        case let .found(lyrics):
            let entry = LyricsCache.Entry(lyrics)
            cache[key] = entry
            log.info("lyrics of \(song.title, privacy: .public) from \(entry.credit ?? "nowhere", privacy: .public), \(entry.synced ? "synced" : "to time", privacy: .public)")
            return entry.state
        case .instrumental:
            cache[key] = LyricsCache.Entry(kind: .instrumental)
            return .unavailable
        case .notFound:
            var entry = LyricsCache.Entry(kind: .notFound)
            // Lyrics written by ear for the song stay until a source has it, so they aren't written again.
            if earlier?.kind == .notFound {
                entry.written = earlier?.written
                entry.writtenBy = earlier?.writtenBy
            }
            cache[key] = entry
            log.info("lyrics of \(song.title, privacy: .public): no source has them\(entry.written == nil ? "" : ", written by ear before", privacy: .public)")
            return entry.state
        default:
            // A failed request is asked again by Retry, so it isn't kept, and lyrics written by ear before still show.
            log.notice("lyrics of \(song.title, privacy: .public): every source failed")
            return earlier?.state ?? .unavailable
        }
    }

    // MARK: Lyrics written by ear

    func unwritten(for song: Song) -> Bool {
        guard song.duration <= 0 || song.duration >= Self.shortestWritten else { return false }
        // Only an answer of this week: an older one is asked again first, and a failed lookup isn't an answer.
        guard let entry = cache[LyricsCache.key(Self.query(song))], entry.isCurrent else { return false }
        return entry.kind == .notFound && entry.written == nil
    }

    func canWrite(_ song: Song) async -> Bool { await Self.writingLocale(for: song) != nil }

    func write(for song: Song, audio: URL, progress: @escaping @Sendable (Double) -> Void) async -> LyricsState? {
        let key = LyricsCache.key(Self.query(song))
        guard unwritten(for: song) else { return cache[key]?.state }
        guard writing.withLock({ $0.insert(key).inserted }) else { return nil }
        defer { writing.withLock { _ = $0.remove(key) } }
        guard let locale = await Self.writingLocale(for: song) else { return nil }
        let stems = StemsLookup.file(for: audio)
        let started = Date()
        let limit = max(hearingLimit, .seconds(song.duration))
        guard let words = await listen(stems: stems, file: audio, locale: locale, duration: song.duration, limit: limit, progress: progress) else {
            return nil
        }
        let seconds = Date().timeIntervalSince(started)
        PhoneWorkSpeed.record(.heard, audio: song.duration, seconds: seconds)
        let lines = HeardLyrics.lines(HeardLyrics.phrases(words)).map { LyricLine(time: $0.time, text: $0.text) }
        log.notice("lyrics: \(lines.count) lines, \(words.count) words written by ear in \(locale.identifier, privacy: .public) on the \(stems == nil ? "song" : "vocals", privacy: .public) in \(String(format: "%.1f", seconds), privacy: .public) s")
        return keepWritten(lines, by: "speech", key: key)
    }

    func written(for song: Song, lines: [LyricLine]) -> LyricsState {
        let key = LyricsCache.key(Self.query(song))
        guard let entry = cache[key], entry.kind == .notFound else { return cache[key]?.state ?? .unavailable }
        return keepWritten(lines, by: "whisper", key: key)
    }

    func forget(_ song: Song) {
        let key = LyricsCache.key(Self.query(song))
        if let entry = cache[key], entry.kind != .lyrics { cache[key] = nil }
    }

    /// Keeps the lines that were written by ear, or that nothing was sung when they are too few to be lyrics, so the
    /// song isn't heard again.
    private func keepWritten(_ lines: [LyricLine], by writer: String, key: String) -> LyricsState {
        let sung = HeardLyrics.sung(lines.map { HeardLyrics.Line(time: $0.time, text: $0.text) })
        if !sung { log.notice("lyrics: \(lines.count) lines heard, too few to be lyrics") }
        cache.update(key) { entry in
            entry.written = sung ? lines : []
            entry.writtenBy = writer
        }
        return cache[key]?.state ?? .unavailable
    }

    /// The language that the speech transcriber listens for in a song without lyrics, since it can't tell the language
    /// by itself: the language of the title, artist and album when the recognizer is sure of it, or else the first of
    /// the iPhone's languages that a speech model knows. Nil when no speech model knows any of them.
    static func writingLocale(for song: Song) async -> Locale? {
        let query = query(song)
        let text = [query.title, query.artist, query.album ?? ""].joined(separator: " ")
        if text.count(where: \.isLetter) >= 12 {
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(text)
            if let (language, probability) = recognizer.languageHypotheses(withMaximum: 1).first, probability >= 0.8,
               let locale = await LyricsListener.locale(language: language.rawValue) {
                return locale
            }
        }
        for identifier in Locale.preferredLanguages {
            guard let language = Locale(identifier: identifier).language.languageCode?.identifier else { continue }
            if let locale = await LyricsListener.locale(language: language) { return locale }
        }
        return nil
    }

    func timed(for song: Song, audio: URL?) async -> LyricsState? {
        let key = LyricsCache.key(Self.query(song))
        guard let audio, let entry = cache[key], entry.kind == .lyrics, !entry.synced, entry.timed == nil else { return nil }
        guard timing.withLock({ $0.insert(key).inserted }) else { return nil }
        defer { timing.withLock { _ = $0.remove(key) } }

        let lyrics = entry.lyrics
        let texts = lyrics.lines.map(\.text)
        let aligner = LyricsAligner(texts: texts, estimate: lyrics.lines.map(\.time), keepsSpacing: lyrics.otherVersion)
        let stems = StemsLookup.file(for: audio)
        let on = stems == nil ? "song" : "vocals"
        var tried = entry.tried ?? []

        // The lyrics timing model, which finds the lines in the singing itself.
        if AlignerModel.installed, !tried.contains("fit-\(on)") {
            let started = Date()
            let fitted = await Task.detached(priority: .utility) { () -> Result<LyricsFit.Outcome?, Error> in
                Result {
                    if let stems { return try LyricsFit.fit(texts, vocals: StemsFile(url: stems).mono(.vocals), rate: StemsFile.rate) }
                    return try LyricsFit.fit(texts, vocals: SongAudio.mono(audio, rate: AlignerModel.rate), rate: AlignerModel.rate)
                }
            }.value
            tried.append("fit-\(on)")
            if case .success = fitted { PhoneWorkSpeed.record(.fit, audio: song.duration, seconds: Date().timeIntervalSince(started)) }
            switch fitted {
            case let .success(outcome?) where outcome.usable:
                let times = aligner.times(aligner.alignment(fitted: outcome.starts))
                log.notice("lyrics: \(outcome.starts.count) of \(outcome.sung) lines timed on the \(on, privacy: .public) in \(String(format: "%.1f", Date().timeIntervalSince(started)), privacy: .public) s")
                return save(times, by: "fit-\(on)", tried: tried, key: key)
            case let .success(outcome?):
                log.notice("lyrics: the fit found \(outcome.starts.count) of \(outcome.sung) lines, too few to time them by")
            case let .failure(error):
                log.error("lyrics: the fit failed: \(error, privacy: .public)")
            default: break
            }
            cache.update(key) { $0.tried = tried }
        }

        // Apple's speech transcriber, as the Mac does without the model.
        if !tried.contains("heard-\(on)") {
            let started = Date()
            let heard = await hear(stems: stems, file: audio, text: texts.joined(separator: "\n"))
            // A word heard alone can be chance, so a line or two that match aren't enough to time the rest by.
            if let heard {
                tried.append("heard-\(on)")
                PhoneWorkSpeed.record(.heard, audio: song.duration, seconds: Date().timeIntervalSince(started))
                let alignment = aligner.align(heard)
                if alignment.anchored >= 2 {
                    log.notice("lyrics: \(alignment.anchored) lines timed by \(heard.count) heard words in \(String(format: "%.1f", Date().timeIntervalSince(started)), privacy: .public) s")
                    return save(aligner.times(alignment), by: "heard-\(on)", tried: tried, key: key)
                }
                log.notice("lyrics: \(heard.count) heard words matched \(alignment.anchored) lines, too few to time them by")
            }
            cache.update(key) { $0.tried = tried }
        }
        return nil
    }

    func untimed(for song: Song) -> UntimedLyrics? {
        let key = LyricsCache.key(Self.query(song))
        guard let entry = cache[key], entry.kind == .lyrics, !entry.synced, entry.timed == nil else { return nil }
        return UntimedLyrics(lines: entry.lines.map(\.text), tried: entry.tried ?? [])
    }

    func timed(for song: Song, fitted: FittedLyrics) -> LyricsState? {
        let key = LyricsCache.key(Self.query(song))
        guard let entry = cache[key], entry.kind == .lyrics, !entry.synced, entry.timed == nil else { return nil }
        // The same model on the same vocals finds the same lines, so the iPhone doesn't fit them again.
        var tried = entry.tried ?? []
        if !tried.contains("fit-vocals") { tried.append("fit-vocals") }
        let starts = fitted.fitted.filter { $0.key >= 0 && $0.key < entry.lines.count && $0.value.isFinite }
        guard fitted.usable, !starts.isEmpty else {
            log.notice("lyrics: the Mac's fit found \(starts.count) of \(fitted.sung) lines, too few to time them by")
            cache.update(key) { $0.tried = tried }
            return nil
        }
        let lyrics = entry.lyrics
        let aligner = LyricsAligner(texts: lyrics.lines.map(\.text), estimate: lyrics.lines.map(\.time), keepsSpacing: lyrics.otherVersion)
        log.notice("lyrics: \(starts.count) of \(fitted.sung) lines timed on the vocals by a Mac")
        return save(aligner.times(aligner.alignment(fitted: starts)), by: "fit-vocals", tried: tried, key: key)
    }

    private func save(_ times: [Double], by method: String, tried: [String], key: String) -> LyricsState? {
        cache.update(key) { entry in
            entry.timed = times
            entry.timedBy = method
            entry.tried = tried
        }
        return cache[key]?.state
    }

    /// The words that the speech transcriber hears in the vocals, or in the whole song. Nil when it has no model for the
    /// language of the lyrics, or didn't finish in time.
    private func hear(stems: URL?, file: URL, text: String) async -> [LyricsAligner.Heard]? {
        guard let locale = await LyricsListener.locale(for: text) else { return nil }
        return await listen(stems: stems, file: file, locale: locale, duration: 0, limit: hearingLimit, progress: nil)
    }

    /// The words that the speech transcriber hears in a language, with the fraction of the song that it heard so far
    /// when `duration` is known. Nil when it failed or didn't finish within `limit`.
    private func listen(stems: URL?, file: URL, locale: Locale, duration: TimeInterval, limit: Duration,
                        progress: (@Sendable (Double) -> Void)?) async -> [LyricsAligner.Heard]? {
        await withTaskGroup(of: [LyricsAligner.Heard]?.self) { group in
            let words = HeardWords()
            let listener = LockedListener()
            group.addTask {
                do {
                    let samples: [Float]
                    let sampleRate: Double
                    if let stems {
                        samples = try StemsFile(url: stems).mono(.vocals)
                        sampleRate = StemsFile.rate
                    } else {
                        sampleRate = 16000
                        samples = try SongAudio.mono(file, rate: sampleRate)
                    }
                    let hearing = LyricsListener(locale: locale, inputRate: sampleRate)
                    listener.set(hearing)
                    var heardUntil = 0.0
                    hearing.onWords = { heard in
                        words.set(heard)
                        // The transcriber works through the song in order, so its last word tells how far it got.
                        guard let progress, duration > 0, let end = heard.last?.end, end > heardUntil else { return }
                        heardUntil = end
                        progress(min(0.99, end / duration))
                    }
                    try await hearing.start()
                    let second = Int(sampleRate)
                    for start in stride(from: 0, to: samples.count, by: second) {
                        if Task.isCancelled { return nil }
                        hearing.feed(Array(samples[start ..< min(samples.count, start + second)]))
                    }
                    try await hearing.finish()
                    // The last words come on the main thread just after the transcriber finishes.
                    await MainActor.run {}
                    return words.get()
                } catch {
                    log.notice("lyrics: the speech transcriber failed: \(error, privacy: .public)")
                    return nil
                }
            }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            listener.get()?.stop()
            return first
        }
    }

    /// The title, artist and album to look up. A song file without tags is named like `Artist - Title`, and the
    /// library then gives it its folder's name for both the artist and the album, which no service knows.
    static func query(_ song: Song) -> (title: String, artist: String, album: String?, duration: Double?) {
        let duration = song.duration > 1 ? song.duration : nil
        guard song.untagged ?? (song.artist == song.album && song.isLocal) else { return (song.title, song.artist, song.album.isEmpty ? nil : song.album, duration) }
        if let dash = song.title.range(of: " - ") {
            let artist = song.title[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
            let title = song.title[dash.upperBound...].trimmingCharacters(in: .whitespaces)
            if !artist.isEmpty, !title.isEmpty { return (title, artist, nil, duration) }
        }
        return (song.title, song.artist, nil, duration)
    }
}

/// The words heard so far, written on the main thread by the listener and read once it finished.
private final class HeardWords: @unchecked Sendable {
    private let words = OSAllocatedUnfairLock(initialState: [LyricsAligner.Heard]())
    func set(_ value: [LyricsAligner.Heard]) { words.withLock { $0 = value } }
    func get() -> [LyricsAligner.Heard] { words.withLock { $0 } }
}

private final class LockedListener: @unchecked Sendable {
    private let listener = OSAllocatedUnfairLock<LyricsListener?>(initialState: nil)
    func set(_ value: LyricsListener) { listener.withLock { $0 = value } }
    func get() -> LyricsListener? { listener.withLock { $0 } }
}

/// What the sources answered for each song, and the times found by ear, in Application Support/lyrics.json.
final class LyricsCache: @unchecked Sendable {
    struct Entry: Codable, Equatable {
        enum Kind: String, Codable { case lyrics, instrumental, notFound }

        var kind: Kind
        /// The lines as they came: with their times when synced, spread by syllables otherwise.
        var lines: [LyricLine] = []
        var synced = false
        /// The times came from a version of another length, so the lines keep their spacing when timed by ear.
        var otherVersion = false
        /// The service, for the credit.
        var credit: String?
        /// The start of each line, found by ear.
        var timed: [Double]?
        /// `fit-vocals`, `fit-song`, `heard-vocals` or `heard-song`.
        var timedBy: String?
        /// The ways of timing by ear that were tried and found too few lines, so they aren't tried on every play.
        var tried: [String]?
        /// For a song that no source has: the lines written by ear from its vocals, empty when nothing was sung, and
        /// who wrote them, `whisper` on a Mac or `speech` on the iPhone.
        var written: [LyricLine]?
        var writtenBy: String?
        var date = Date()

        init(kind: Kind) { self.kind = kind }

        init(_ lyrics: Lyrics) {
            kind = .lyrics
            lines = lyrics.lines.map { LyricLine(time: $0.time, text: $0.text) }
            synced = lyrics.timing == .synced
            otherVersion = lyrics.otherVersion
            credit = lyrics.source?.name
        }

        /// Lyrics and instrumentals are kept for good. A song that no service had is asked again after a week, since
        /// people keep adding lyrics to LRCLIB, and lyrics written by ear for it show until a service has it.
        var isCurrent: Bool { kind != .notFound || date > Date().addingTimeInterval(-7 * 86400) }

        var lyrics: Lyrics {
            var lyrics = Lyrics(lines: lines.map { Lyrics.Line(time: $0.time, text: $0.text) }, timing: synced ? .synced : .estimated)
            lyrics.otherVersion = otherVersion
            return lyrics
        }

        /// The credit of lyrics written by ear, named as the Mac's Settings name the engines.
        static func credit(writtenBy writer: String?) -> String {
            writer == "speech" ? "Transcribed by Apple speech" : "Transcribed by Whisper"
        }

        var state: LyricsState {
            guard kind == .lyrics else {
                if kind == .notFound, let written, !written.isEmpty {
                    return .ready(lines: written, credit: Self.credit(writtenBy: writtenBy), estimated: false)
                }
                return .unavailable
            }
            if let timed, timed.count == lines.count {
                return .ready(lines: zip(timed, lines).map { LyricLine(time: $0, text: $1.text) }, credit: credit, estimated: false)
            }
            return .ready(lines: lines, credit: credit, estimated: !synced)
        }
    }

    private let url: URL
    /// Read from the file on first use. The lock also covers writing the file, so two changes can't write it out of
    /// order.
    private var entries: [String: Entry]?
    private let lock = NSLock()
    /// Songs kept, the oldest going first.
    static let limit = 3000

    init(url: URL = URL.applicationSupportDirectory.appending(path: "lyrics.json")) {
        self.url = url
    }

    /// The key of a song: its title, artist, album and length, the way the Mac keys a song's lyrics.
    static func key(_ query: (title: String, artist: String, album: String?, duration: Double?)) -> String {
        let length = query.duration.map { String(Int($0.rounded())) } ?? ""
        let identity = [query.title, query.artist, query.album ?? "", length].map { $0.lowercased() }.joined(separator: "\u{1F}")
        return SHA256.hash(data: Data(identity.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    subscript(_ key: String) -> Entry? {
        get { lock.withLock { load()[key] } }
        set { change { $0[key] = newValue } }
    }

    func update(_ key: String, _ body: (inout Entry) -> Void) {
        change { entries in
            guard var entry = entries[key] else { return }
            body(&entry)
            entries[key] = entry
        }
    }

    func removeAll() {
        lock.withLock {
            entries = [:]
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func change(_ body: (inout [String: Entry]) -> Void) {
        lock.withLock {
            var current = load()
            body(&current)
            if current.count > Self.limit {
                for (key, _) in current.sorted(by: { $0.value.date < $1.value.date }).prefix(current.count - Self.limit) { current[key] = nil }
            }
            entries = current
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(current).write(to: url, options: .atomic)
            } catch {
                log.error("lyrics: the cache can't be written: \(error, privacy: .public)")
            }
        }
    }

    private func load() -> [String: Entry] {
        if let entries { return entries }
        let read = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        entries = read
        return read
    }
}
