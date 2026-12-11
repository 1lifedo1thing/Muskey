import Foundation
import os

/// Where Analyze finds the key of a song, cheapest first.
enum AnalyzeSource: Equatable {
    /// Another copy of the song has a key: the Mac's copy of a synced song, or the iPhone's copy of a Mac song.
    case copy(key: String, bpm: Double?)
    /// Essentia reads the song's file on the iPhone: an iPhone song, or a Mac song with a copy in the cache.
    case file(URL)
    /// The Mac that has the song listens to it.
    case mac

    /// The lane that reads the key: copies take none, since their key is known at once.
    var lane: KeyQueue.Lane? {
        switch self {
        case .copy: nil
        case .file: .iPhone
        case .mac: .mac
        }
    }
}

/// The part of Analyze that only decides: which songs need a key, where each key comes from, which song goes next and
/// how far a list got.
enum KeyPlanner {
    /// What is known about a song when Analyze looks at it.
    struct Facts {
        var copy: (key: String, bpm: Double?)?
        var file: URL?
        var macAnswers = false
        /// A listen found no key in the song before.
        var tried = false
    }

    /// Where the key of a song comes from: nil when it has one, when a listen found none before, or when neither the
    /// iPhone nor a Mac that answers has the song. Whole albums are never downloaded only to read their keys.
    static func source(of song: Song, facts: Facts) -> AnalyzeSource? {
        guard song.key == nil, !facts.tried else { return nil }
        if let copy = facts.copy { return .copy(key: copy.key, bpm: copy.bpm) }
        if let file = facts.file { return .file(file) }
        if case .mac = song.source, facts.macAnswers { return .mac }
        return nil
    }

    /// The songs of a list that Analyze goes through, in the list's order, with the song that plays first.
    static func order(_ ids: [String], playing: String?) -> [String] {
        guard let playing, let index = ids.firstIndex(of: playing) else { return ids }
        var ordered = ids
        ordered.remove(at: index)
        ordered.insert(playing, at: 0)
        return ordered
    }

    /// The song that a lane reads next: the song that plays when it waits for that lane, else the first one that does.
    static func next(_ waiting: [String], playing: String?, in lane: (String) -> Bool) -> String? {
        if let playing, waiting.contains(playing), lane(playing) { return playing }
        return waiting.first(where: lane)
    }

    /// How far Analyze got in a list: the songs that have a key or were tried, of those and the songs that it can
    /// still read. A song that nothing can reach now counts in neither.
    static func progress(of songs: [Song], tried: (Song) -> Bool, open: (Song) -> Bool) -> (done: Int, total: Int) {
        var done = 0, total = 0
        for song in songs {
            if song.key != nil || tried(song) {
                done += 1
                total += 1
            } else if open(song) {
                total += 1
            }
        }
        return (done, total)
    }
}

/// Analyze in a list of songs: reads the keys of the songs that have none, at most one on the iPhone and one on a Mac
/// at a time, and keeps them where the songs read their keys from, so they show in every list and after a launch.
/// It goes on while the list is closed, and ends when Muskey quits. Another Analyze goes on from the songs that have
/// no key yet.
@MainActor @Observable
final class KeyQueue {
    enum Lane: Hashable { case iPhone, mac }

    /// Songs that wait for their key, in the order that Analyze goes through them.
    private(set) var waiting: [String] = []
    /// Songs whose key is read now.
    private(set) var working: Set<String> = []

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var queued: [String: (song: Song, source: AnalyzeSource)] = [:]
    @ObservationIgnored private var lanes: [Lane: Task<Void, Never>] = [:]
    /// Keys of the songs that have one, by content hash and by file name and size, which find the other copy of a song.
    @ObservationIgnored private var copies: (generation: Int, hashes: [String: (String, Double?)], files: [String: (String, Double?)])?

    /// Reads the key of a song's file: Essentia on the iPhone, a stand-in in mocks.
    @ObservationIgnored var readFile: (Song, URL) async -> (key: String?, bpm: Double?) = { _, _ in (nil, nil) }
    /// Asks the Mac that has the song for its key.
    @ObservationIgnored var askMac: (Song) async throws -> (key: String?, bpm: Double?) = { _ in (nil, nil) }

    // MARK: Lists

    /// Where the key of a song would come from now.
    func source(of song: Song) -> AnalyzeSource? {
        KeyPlanner.source(of: song, facts: facts(for: song))
    }

    /// Analyze shows on a list while some of its songs wait, or have no key that Analyze can read now.
    func canAnalyze(_ songs: [Song]) -> Bool {
        songs.contains { isQueued($0.id) || source(of: $0) != nil }
    }

    /// Some songs of the list wait for their keys, or are read now.
    func isRunning(_ songs: [Song]) -> Bool { songs.contains { isQueued($0.id) } }

    func isQueued(_ id: String) -> Bool { working.contains(id) || waiting.contains(id) }

    /// `3 of 12`: the songs of the list that have a key, of those and the ones that Analyze can still read.
    func progress(of songs: [Song]) -> (done: Int, total: Int) {
        KeyPlanner.progress(of: songs, tried: tried, open: { isQueued($0.id) || source(of: $0) != nil })
    }

    /// Queues the songs of a list that have no key, with the song that plays first. Copies give their keys at once.
    func analyze(_ songs: [Song]) {
        guard let model else { return }
        let ids = KeyPlanner.order(songs.map(\.id), playing: model.player.song?.id)
        let byID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var added = 0
        for id in ids where !isQueued(id) {
            guard let song = byID[id], let source = source(of: song) else { continue }
            if case let .copy(key, bpm) = source {
                found(song, key: key, bpm: bpm)
                continue
            }
            queued[id] = (song, source)
            waiting.append(id)
            added += 1
        }
        log.info("Analyze: \(added) songs queued, \(self.waiting.count) waiting")
        pump()
    }

    /// Stops the songs of a list: the ones that wait leave the queue, and the ones read now are given up.
    func stop(_ songs: [Song]) {
        let ids = Set(songs.map(\.id))
        waiting.removeAll { ids.contains($0) }
        for lane in Lane.allCases {
            if let current = lanes[lane], working.contains(where: { ids.contains($0) && queued[$0]?.source.lane == lane }) {
                current.cancel()
                lanes[lane] = nil
            }
        }
        working.subtract(ids)
        for id in ids { queued[id] = nil }
        pump()
    }

    // MARK: Lanes

    /// Starts each lane that has a song to read and isn't reading one.
    func pump() {
        guard let model else { return }
        // A song that got its key another way, such as from the listen that runs when it plays, needs no reading.
        waiting.removeAll { id in
            let current = model.library.song(id: id)
            if current?.key != nil || current.map(tried) == true {
                queued[id] = nil
                return true
            }
            return false
        }
        for lane in Lane.allCases where lanes[lane] == nil {
            let playing = model.player.song?.id
            let busy = model.analysing
            guard let id = KeyPlanner.next(waiting, playing: playing, in: { self.queued[$0]?.source.lane == lane && !busy.contains($0) }),
                  let item = queued[id] else { continue }
            waiting.removeAll { $0 == id }
            working.insert(id)
            lanes[lane] = Task { @MainActor [weak self] in
                await self?.read(item.song, from: item.source, lane: lane)
            }
        }
    }

    private func read(_ song: Song, from source: AnalyzeSource, lane: Lane) async {
        defer {
            if !Task.isCancelled {
                working.remove(song.id)
                queued[song.id] = nil
                lanes[lane] = nil
                pump()
            }
        }
        // A stop that came after the lane was started, but before this task ran, reads nothing.
        guard !Task.isCancelled else { return }
        switch source {
        case let .file(url):
            let result = await readFile(song, url)
            guard !Task.isCancelled else { return }
            found(song, key: result.key, bpm: result.bpm)
        case .mac:
            do {
                let result = try await askMac(song)
                guard !Task.isCancelled else { return }
                found(song, key: result.key, bpm: result.bpm)
            } catch {
                guard !Task.isCancelled else { return }
                // A Mac that stopped answering, or one too old to listen for a key: its songs wait for another Analyze.
                log.info("Analyze: the Mac didn't give a key (\(error.localizedDescription, privacy: .public)), its songs are skipped")
                let mac = song.macID
                waiting.removeAll { id in
                    guard queued[id]?.source == .mac, queued[id]?.song.macID == mac else { return false }
                    queued[id] = nil
                    return true
                }
            }
        case .copy:
            break
        }
    }

    /// Keeps the key in the store that the songs read their keys from, and fills it in the library's song. A listen
    /// that found no key is kept too, so Analyze doesn't read the song again.
    private func found(_ song: Song, key: String?, bpm: Double?) {
        guard let model else { return }
        let library = model.library
        let current = library.song(id: song.id) ?? song
        SongAnalysisStore.shared.store(.init(key: key, bpm: bpm, none: key == nil ? true : nil), for: current)
        guard key != nil || bpm != nil else { return }
        func fill(_ songs: inout [Song]) -> Song? {
            guard let index = songs.firstIndex(where: { $0.id == song.id }) else { return nil }
            var updated = songs[index]
            if updated.key == nil { updated.key = key }
            if updated.bpm == nil { updated.bpm = bpm }
            if updated != songs[index] { songs[index] = updated }
            return updated
        }
        let updated = current.isLocal ? fill(&library.localSongs) : fill(&library.macSongs)
        if let updated, model.player.song?.id == updated.id {
            model.player.songChanged(updated)
            model.playerChanged()
        }
    }

    // MARK: Facts

    private func tried(_ song: Song) -> Bool {
        song.key == nil && SongAnalysisStore.shared.entry(for: song)?.none == true
    }

    private func facts(for song: Song) -> KeyPlanner.Facts {
        guard let model, song.key == nil else { return .init() }
        var facts = KeyPlanner.Facts(tried: tried(song))
        guard !facts.tried else { return facts }
        facts.copy = copy(of: song)
        switch song.source {
        case let .local(path):
            facts.file = Library.folder.appendingPathComponent(path)
        case .mac:
            facts.file = model.mac?.cachedFile(for: song)
            facts.macAnswers = model.macAnswers(song.macID)
        case .macStream:
            break
        }
        return facts
    }

    /// The key of the song's other copy: the Mac's copy of an iPhone song, or the iPhone's copy of a Mac song.
    private func copy(of song: Song) -> (key: String, bpm: Double?)? {
        guard let model else { return nil }
        let library = model.library
        if copies?.generation != library.generation {
            var hashes: [String: (String, Double?)] = [:], files: [String: (String, Double?)] = [:]
            for other in library.allSongs {
                guard let key = other.key else { continue }
                if let hash = other.contentHash { hashes[hash] = (key, other.bpm) }
                if let file = Self.fileKey(other) { files[file] = (key, other.bpm) }
            }
            copies = (library.generation, hashes, files)
        }
        if let hash = song.contentHash, let found = copies?.hashes[hash] { return found }
        if let file = Self.fileKey(song), let found = copies?.files[file] { return found }
        return nil
    }

    /// The file name and size of a song, which match between a Mac song and its synced copy.
    private static func fileKey(_ song: Song) -> String? {
        guard song.size > 0, let path = song.source.path else { return nil }
        return "\((path as NSString).lastPathComponent)\u{1F}\(song.size)"
    }
}

extension KeyQueue.Lane: CaseIterable {}

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Analyze")
