import SwiftUI

/// Full Album: finds the whole album of an album that holds songs downloaded one at a time, and adds the songs that it
/// misses, as Add Album does for a pasted album.
///
/// YouTube Music is searched with the iPhone's yt-dlp for the album's artist and title, and its first few albums are
/// read until one holds the album's songs. That one fills the search bar and is added at once. When none of them holds
/// the songs, the closest one fills the search bar without an add, so a wrong album of a dozen songs is never
/// downloaded without a look at it first.
@MainActor @Observable
final class FullAlbums {
    static let shared = FullAlbums()

    /// Albums whose whole album is searched for, by album id.
    private(set) var finding: Set<String> = []
    /// Why the last search for an album failed, by album id.
    private(set) var failures: [String: SongsFailure] = [:]
    /// The search that runs for each album, which a ✕ of its failure or another search ends.
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    /// The most albums of a search that are read before giving up on a match.
    static let candidates = 3

    /// Full Album shows on an album of the tags that holds a song that a link downloaded alone: a file at the top of
    /// the iPhone's files, which is where those land, with no track number. Whole albums whose files have no track
    /// numbers are left alone, and so are albums with some of their tracks left out on purpose. It needs the iPhone's
    /// yt-dlp, which searches for the album.
    static func misses(_ album: Album, hints: [String: Int]) -> Bool {
        guard album.shelf == nil, !album.untagged else { return false }
        return album.songs.contains { song in
            song.isLocal && song.source.path?.contains("/") == false && song.trackNumber == 0
                && hints[AlbumNames.matchKey(song.title, artist: song.artist)] == nil
        }
    }

    /// The album that a search found holds the album's songs: two of them, or one when it also has the album's title.
    static func matches(_ details: MacWire.LinkDetails, album: Album) -> Bool {
        guard details.kind == .list, let entries = details.entries, !entries.isEmpty else { return false }
        let found = AlbumNames.Known(entries.map { (title: $0.title, artist: $0.artist ?? details.artist) })
        let shared = album.songs.filter { found.contains((title: $0.title, artist: $0.artist)) }.count
        let sameTitle = LyricsFinder.normalized(AlbumNames.albumTitle(details.title)) == LyricsFinder.normalized(album.title)
        return shared >= 2 || (shared >= 1 && sameTitle)
    }

    /// The track number of each song of the album that a search found, by match key, for the songs that the library
    /// has without a number.
    static func hints(_ details: MacWire.LinkDetails) -> [String: Int] {
        var hints: [String: Int] = [:]
        for (index, entry) in (details.entries ?? []).enumerated() {
            let key = AlbumNames.matchKey(entry.title, artist: entry.artist ?? details.artist ?? "")
            if !key.isEmpty, hints[key] == nil { hints[key] = index + 1 }
        }
        return hints
    }

    func find(_ album: Album, state: SongsState) {
        guard let links = state.model.links, !finding.contains(album.id) else { return }
        Haptics.tap()
        tasks[album.id]?.cancel()
        failures[album.id] = nil
        finding.insert(album.id)
        tasks[album.id] = Task { [weak self] in
            defer {
                self?.finding.remove(album.id)
                self?.tasks[album.id] = nil
            }
            do {
                let found = try await links.albumLinks(searching: "\(album.artist) \(album.title)")
                guard !Task.isCancelled else { return }
                guard !found.isEmpty else {
                    self?.failures[album.id] = .albumNotFound
                    return
                }
                var closest: URL?
                for url in found.prefix(Self.candidates) {
                    let details = try await links.details(of: url)
                    guard !Task.isCancelled else { return }
                    if Self.matches(details, album: album) {
                        state.model.library.trackHints[album.id] = Self.hints(details)
                        state.showFullAlbum(url)
                        // The iPhone adds it, because it skips the songs that the album already has there. A Mac would
                        // download them again, and they would show twice.
                        state.addAlbum(details, from: url, onIPhone: true)
                        return
                    }
                    if closest == nil, details.artist.map({ LyricsFinder.sameArtist($0, album.artist) }) == true { closest = url }
                }
                state.showFullAlbum(closest ?? found[0])
            } catch {
                guard !Task.isCancelled else { return }
                self?.failures[album.id] = SongsFailure.of(error) ?? .readFailed
            }
        }
    }

    /// The ✕ of a failed search.
    func dismiss(_ album: Album) {
        tasks[album.id]?.cancel()
        failures[album.id] = nil
    }
}

extension SongsState {
    func canFindFullAlbum(_ album: Album) -> Bool {
        model.links != nil && FullAlbums.misses(album, hints: library.trackHints[album.id] ?? [:])
    }

    /// Full Album shows in the heading of the album, as the pill or its search or its failure.
    func showsFullAlbum(_ album: Album) -> Bool {
        let albums = FullAlbums.shared
        return albums.failures[album.id] != nil || albums.finding.contains(album.id) || canFindFullAlbum(album)
    }

    /// An album that a search found fills the search bar, which shows it as a pasted album.
    func showFullAlbum(_ url: URL) {
        query = url.absoluteString
        searching = true
    }
}

/// Full Album in an open album's heading, a spinner while the album is searched for, and the red pill of a search that
/// failed.
struct SongsFullAlbumButton: View {
    let album: Album
    let state: SongsState

    var body: some View {
        let albums = FullAlbums.shared
        if let failure = albums.failures[album.id] {
            SongsControlFailure(failure: SongsRowFailure(pill: failure, retry: { albums.find(album, state: state) })) {
                albums.dismiss(album)
            }
        } else if albums.finding.contains(album.id) {
            ProgressView().controlSize(.small)
                .frame(width: 26, height: 26)
                .accessibilityLabel("Searching for the full album")
        } else if state.canFindFullAlbum(album) {
            Button {
                albums.find(album, state: state)
            } label: {
                Text("Full Album")
                    .font(Theme.font(12, .semibold))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Theme.fill, in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Download full album")
            .accessibilityIdentifier("album-full")
        }
    }
}
