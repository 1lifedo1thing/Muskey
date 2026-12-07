import Foundation

/// The songs of one folder inside a folder that the songs face opens, in the order that the player plays them.
struct FolderGroup: Identifiable {
    /// The player's folder ID, which a song played from this group passes as its `PlaybackContext`.
    var id: String
    /// The folder's path inside the opened folder, like "Ada Vale › Low Tide", or nil for the opened folder itself.
    var name: String?
    var songs: [Song]
}

extension Library {
    /// Text without case or accents, which a search is checked against.
    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Songs whose title, artist or album has every word of the query, without case or accents.
    func search(_ query: String) -> [Song] {
        let words = Self.folded(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        return artists.flatMap { $0.albums.flatMap(\.songs) }.filter { song in
            let text = Self.folded("\(song.title) \(song.artist) \(song.album)")
            return words.allSatisfy { text.contains($0) }
        }
    }

    /// The folder of a Mac's Settings > Remote that holds a Mac song: the first part of its path.
    static func macRoot(of song: Song) -> String? {
        guard case let .mac(_, songID) = song.source else { return nil }
        return songID.split(separator: "/", omittingEmptySubsequences: true).first.map(String.init)
    }

    /// The current Mac's folders, by name, with their song counts.
    func macFolders(macID: String) -> [(root: String, count: Int)] {
        let roots = macSongs.filter { $0.macID == macID }.compactMap(Self.macRoot)
        return Dictionary(grouping: roots, by: { $0 })
            .map { (root: $0.key, count: $0.value.count) }
            .sorted { $0.root.localizedStandardCompare($1.root) == .orderedAscending }
    }

    func songs(in folder: FolderRef) -> [Song] {
        switch folder {
        case .iPhone: localSongs
        case let .mac(macID, root): macSongs.filter { $0.macID == macID && Self.macRoot(of: $0) == root }
        }
    }

    /// The songs of an opened folder, a section for each folder inside it, each sorted by file name like the
    /// player's folder order.
    func groups(in folder: FolderRef, player: Player) -> [FolderGroup] {
        let songs = songs(in: folder)
        let byFolder = Dictionary(grouping: songs) { player.folderID(of: $0) }
        return byFolder.map { id, songs in
            let sorted = songs.sorted { Self.pathOrder($0, $1) }
            return FolderGroup(id: id, name: Self.groupName(sorted[0], in: folder), songs: sorted)
        }
        .sorted { a, b in
            switch (a.name, b.name) {
            case (nil, _): true
            case (_, nil): false
            case let (x?, y?): x.localizedStandardCompare(y) == .orderedAscending
            }
        }
    }

    static func pathOrder(_ a: Song, _ b: Song) -> Bool {
        (a.source.path ?? a.title).localizedStandardCompare(b.source.path ?? b.title) == .orderedAscending
    }

    private static func groupName(_ song: Song, in folder: FolderRef) -> String? {
        var parts = (song.source.path ?? "").split(separator: "/").map(String.init).dropLast()
        if case .mac = folder { parts = parts.dropFirst() }
        return parts.isEmpty ? nil : parts.joined(separator: " › ")
    }

    /// The first letter of a file name without its accents, or # for a digit or a symbol, for the letter headings.
    static func letter(of song: Song) -> String {
        let name = ((song.source.path ?? song.title) as NSString).lastPathComponent
        let first = Self.folded(String(name.prefix(1))).uppercased()
        return first.count == 1 && "ABCDEFGHIJKLMNOPQRSTUVWXYZ".contains(first) ? first : "#"
    }
}
