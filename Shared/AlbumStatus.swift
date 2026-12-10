import Foundation

// Compiled into the Mac app, the `muskey` tool and the iPhone app, which all read the status of Add Album.

/// One song of an album that is being added, in the album's order.
struct AlbumTrack: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case waiting, downloading, done, skipped, failed
    }

    var title: String
    /// The page that the song downloads from, when it is known, which the iPhone matches with the rows of the link.
    var link: String?
    var state: State = .waiting
    /// The part downloaded, while it downloads, and the part kept on disk after the add stopped during it.
    var progress: Double?
    /// It downloads, and its progress hasn't moved for `AlbumTrack.slowAfter` seconds.
    var slow: Bool?
    /// When its progress last moved, in seconds since 1970, on the device that downloads it.
    var moved: Double?
    /// Where the song was written, as a path inside the synced folder (or the iPhone's Muskey folder), like
    /// `Daft Punk/Homework/01 Daftendirekt.m4a`. Nil until it is written, and for a song left out.
    var file: String?

    /// Seconds without progress after which a song that downloads counts as slow.
    static let slowAfter = 20.0

    init(title: String, link: String? = nil) {
        self.title = title
        self.link = link
    }
}

/// What `/api/album` answers about an album that is being added, and about one that was. `muskey --add --json`
/// prints the same fields.
struct AlbumStatus: Codable, Equatable, Sendable {
    var id: String
    var link: String
    var title: String?
    var artist: String?
    var done = false
    var error: String?
    /// Songs that are done: added, left out because the library has them, or failed.
    var completed = 0
    var total = 0
    /// The part done, from 0 to 1, once the songs are known.
    var progress: Double?
    var added = 0
    var skipped = 0
    var failed = 0
    /// The album went into the synced folder, which carries it to the iPhone. False when no folder syncs, and the
    /// album went into the Downloads folder.
    var synced = false
    /// The album's folder: its path inside the synced folder, like `Daft Punk/Homework`, or its name in Downloads.
    var folder: String?
    /// The titles of the songs that couldn't be downloaded or written, in the album's order.
    var failedSongs: [String]?
    /// Each song in the album's order, once the songs are known. Missing from older Macs.
    var tracks: [AlbumTrack]?
    /// The add stopped before every song was tried: it was stopped, the network went away, or the disk was full. The
    /// songs that are done stay, and adding the album again goes on from the first song that isn't.
    var stopped: Bool?
}

// MARK: Songs of the album

/// The bookkeeping of each song of an album, the same on the Mac and on the iPhone, so both report the same states.
extension AlbumStatus {
    /// Starts the songs of a new add: every song waits, and the ones that the library has are skipped.
    mutating func list(_ songs: [(title: String, link: String?)], skipped: Set<Int> = []) {
        tracks = songs.enumerated().map { index, song in
            var track = AlbumTrack(title: song.title, link: song.link)
            if skipped.contains(index) { track.state = .skipped }
            return track
        }
        total = songs.count
        recount()
    }

    /// Starts the songs of an add that may go on from an earlier one that stopped. A song whose file the album has was
    /// added by `previous` when it says so, and is in the library otherwise, as is a song that `known` has. A song
    /// that waits shows the part of it that `kept` finds on disk.
    mutating func start(_ songs: [(title: String, link: String?)], places: [String], previous: AlbumStatus?,
                        written: (String) -> Bool, known: (Int) -> Bool, kept: (Int) -> Double?) {
        var skipped = Set<Int>(), added = Set<Int>()
        for index in songs.indices {
            let exists = places.indices.contains(index) && written(places[index])
            let before = previous?.tracks.flatMap { $0.indices.contains(index) ? $0[index].state : nil }
            if exists, before == .done {
                added.insert(index)
            } else if exists || known(index) {
                skipped.insert(index)
            }
        }
        list(songs, skipped: skipped)
        for index in added.sorted() { finished(index, file: places[index]) }
        for index in remaining { waiting(index, kept: kept(index)) }
    }

    /// A song starts downloading, or downloads `part` more of itself. The time is when the part came, which tells
    /// whether the song is slow.
    mutating func downloading(_ index: Int, part: Double? = nil, at now: Date = Date()) {
        guard var track = trackAt(index), track.state != .done, track.state != .skipped else { return }
        let moved = track.state != .downloading || part.map { $0 > (track.progress ?? 0) + 0.0005 } ?? false
        track.state = .downloading
        if let part { track.progress = min(1, max(0, part)) } else if track.progress == nil { track.progress = 0 }
        if moved || track.moved == nil {
            track.moved = now.timeIntervalSince1970
            track.slow = nil
        }
        tracks?[index] = track
        recount()
    }

    mutating func finished(_ index: Int, file: String?) {
        guard var track = trackAt(index) else { return }
        track.state = .done
        track.progress = nil
        track.slow = nil
        track.moved = nil
        track.file = file
        tracks?[index] = track
        recount()
    }

    mutating func failed(_ index: Int) {
        guard var track = trackAt(index) else { return }
        track.state = .failed
        track.progress = nil
        track.slow = nil
        track.moved = nil
        tracks?[index] = track
        recount()
    }

    /// A song that downloaded when the add stopped waits again, with the part that is kept on disk.
    mutating func paused(_ index: Int, kept: Double?) {
        guard var track = trackAt(index), track.state == .downloading else { return }
        track.state = .waiting
        track.progress = kept.flatMap { $0 > 0 ? $0 : nil }
        track.slow = nil
        track.moved = nil
        tracks?[index] = track
    }

    /// A song that waits, with the part of it that an earlier add left on disk.
    mutating func waiting(_ index: Int, kept: Double?) {
        guard var track = trackAt(index), track.state == .waiting else { return }
        track.progress = kept.flatMap { $0 > 0 ? $0 : nil }
        tracks?[index] = track
    }

    /// The add stopped: the songs that download wait again, keeping what they have on disk.
    mutating func stop(kept: [Int: Double] = [:]) {
        for index in tracks?.indices ?? 0 ..< 0 where tracks?[index].state == .downloading {
            paused(index, kept: kept[index] ?? tracks?[index].progress)
        }
        stopped = true
        done = true
        recount()
    }

    /// Marks the songs that download with no progress for `AlbumTrack.slowAfter` seconds as slow. The device that
    /// downloads marks them as it reports, since a phone that asks a Mac can't tell a slow song from a late answer.
    func marked(at now: Date = Date()) -> AlbumStatus {
        guard var marked = tracks, marked.contains(where: { $0.state == .downloading }) else { return self }
        for index in marked.indices where marked[index].state == .downloading {
            let still = now.timeIntervalSince1970 - (marked[index].moved ?? now.timeIntervalSince1970)
            marked[index].slow = still >= AlbumTrack.slowAfter ? true : nil
        }
        var status = self
        status.tracks = marked
        return status
    }

    private func trackAt(_ index: Int) -> AlbumTrack? {
        guard let tracks, tracks.indices.contains(index) else { return nil }
        return tracks[index]
    }

    /// The counts and the part done, from the songs.
    private mutating func recount() {
        guard let tracks else { return }
        added = tracks.count(where: { $0.state == .done })
        skipped = tracks.count(where: { $0.state == .skipped })
        failed = tracks.count(where: { $0.state == .failed })
        completed = added + skipped + failed
        total = tracks.count
        let parts = tracks.reduce(0.0) { $0 + ($1.state == .downloading ? $1.progress ?? 0 : 0) }
        progress = total == 0 ? nil : min(1, (Double(completed) + parts) / Double(total))
        let failedTitles = tracks.filter { $0.state == .failed }.map(\.title)
        failedSongs = failedTitles.isEmpty ? nil : failedTitles
    }

    /// The songs that an add of the same album would still download: the ones that aren't done or skipped.
    var remaining: [Int] {
        (tracks ?? []).indices.filter { tracks?[$0].state != .done && tracks?[$0].state != .skipped }
    }

    /// The song of the album that a link's song is: the one with the same page, or the one at the same place when the
    /// titles agree, which a Spotify album needs, since its songs download from pages that a search found.
    func track(for link: String, at index: Int, title: String) -> AlbumTrack? {
        guard let tracks else { return nil }
        if let same = tracks.first(where: { $0.link == link }) { return same }
        guard tracks.indices.contains(index) else { return nil }
        let a = Self.letters(tracks[index].title), b = Self.letters(title)
        guard !a.isEmpty, !b.isEmpty, a.contains(b) || b.contains(a) else { return nil }
        return tracks[index]
    }

    private static func letters(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
    }
}
