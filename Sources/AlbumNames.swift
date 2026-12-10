import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The tags of a song of an album that Add Album writes, the same on the Mac and on the iPhone.
struct AlbumTags: Codable, Equatable, Sendable {
    var title: String
    var artist: String?
    var album: String
    var albumArtist: String
    /// The song's place in the album, from 1.
    var track: Int
    var tracks: Int
    var disc = 1
    var discs = 1
    var year: Int?
}

/// Names, numbers, file names and covers for Add Album, which downloads every song of an album from a link into the
/// synced folder. The Mac and the iPhone name the files the same way, so an album added on either lands at the same
/// paths, the way the albums already in the folder are laid out: `Artist/Album/01 Title.m4a`.
enum AlbumNames {
    // MARK: Links

    enum LinkKind: Equatable, Sendable {
        /// An album of YouTube Music: `music.youtube.com/browse/MPREb_…`, or its playlist `list=OLAK5uy_…`.
        case youtubeMusicAlbum
        /// Any other YouTube playlist, which is taken as an album in its own order.
        case youtubePlaylist
        case spotifyAlbum
    }

    /// The kind of album that a link names, or nil for a link that isn't an album or a playlist. A YouTube Mix
    /// (`list=RD…`) has no end, so it isn't one.
    static func kind(of link: String) -> LinkKind? {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if let uri = SpotifyLinks.uri(from: text) { return uri.hasPrefix("spotify:album:") ? .spotifyAlbum : nil }
        let full = text.contains("://") ? text : "https://" + text
        guard let components = URLComponents(string: full), let host = components.host?.lowercased() else { return nil }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        guard ["youtube.com", "m.youtube.com", "music.youtube.com"].contains(bare) else { return nil }
        if components.path.hasPrefix("/browse/MPREb_") { return .youtubeMusicAlbum }
        guard let list = components.queryItems?.first(where: { $0.name == "list" })?.value, !list.isEmpty else { return nil }
        if list.hasPrefix("OLAK5uy_") { return .youtubeMusicAlbum }
        // A song opened from a playlist is the song, and a Mix, Liked and Watch Later aren't albums.
        if components.path.hasPrefix("/watch") || list.hasPrefix("RD") || list == "LL" || list == "WL" { return nil }
        return components.path.hasPrefix("/playlist") ? .youtubePlaylist : nil
    }

    // MARK: Names

    /// An album's title without what YouTube Music puts before it.
    static func albumTitle(_ title: String) -> String {
        var title = title.trimmingCharacters(in: .whitespaces)
        for prefix in ["Album - ", "EP - ", "Single - "] where title.hasPrefix(prefix) { title = String(title.dropFirst(prefix.count)) }
        return title
    }

    /// `Artist - Topic`, `ArtistVEVO` and `Artist Official` name the artist.
    static func artistName(_ channel: String) -> String {
        var name = channel.trimmingCharacters(in: .whitespaces)
        for suffix in [" - Topic", "VEVO", " Official", " official"] where name.hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
        }
        return name.trimmingCharacters(in: .whitespaces)
    }

    /// A song's title without what video sites add to it: `(Official Video)`, `[HD]`, `(Lyrics)`. Versions like
    /// `(feat. X)`, `(Live)` and `(Remastered 2011)` stay part of the title, as they are in the library's albums.
    static func cleanTitle(_ title: String) -> String {
        let junk: Set<String> = ["official", "video", "audio", "lyric", "lyrics", "visualizer", "visualiser", "videoclip", "hd", "hq", "4k", "mv"]
        var kept = ""
        var rest = Substring(title)
        while let range = rest.range(of: #"\s*[\(\[][^\(\)\[\]]*[\)\]]"#, options: .regularExpression) {
            let found = rest[range]
            let words = found.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            kept += rest[..<range.lowerBound]
            if !words.contains(where: junk.contains) { kept += found }
            rest = rest[range.upperBound...]
        }
        kept += rest
        let trimmed = kept.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "-|–")))
        return trimmed.isEmpty ? title.trimmingCharacters(in: .whitespaces) : trimmed
    }

    /// The title and the artist of a video in a playlist: `Artist - Title (Official Video)` on a video site, or the
    /// title and the channel. An album of YouTube Music names its songs plainly, with the artist as the channel, and
    /// its titles are kept as they are (`plain`), since a dash there belongs to the title.
    static func song(title: String, channel: String?, plain: Bool = false) -> (title: String, artist: String?) {
        let owner = channel.map(artistName).flatMap { $0.isEmpty ? nil : $0 }
        if !plain, let dash = title.range(of: " - ") ?? title.range(of: " – ") {
            let before = title[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
            let after = title[dash.upperBound...].trimmingCharacters(in: .whitespaces)
            // `Title - Artist` on the artist's channel gives itself away by the channel's name after the dash.
            if let owner, LyricsFinder.sameArtist(after, owner), !LyricsFinder.sameArtist(before, owner) {
                return (cleanTitle(before), after)
            }
            if !before.isEmpty, !after.isEmpty { return (cleanTitle(after), before) }
        }
        return (cleanTitle(title), owner)
    }

    // MARK: Files

    /// A name for a file or a folder: the characters that a Mac or another system can't hold in a name become `_`,
    /// as in the library's albums (`The 20_20 Experience`), and a name never starts with a dot, which would hide it.
    static func safeName(_ name: String) -> String {
        var safe = String(name.map { "/\\:*?\"<>|".contains($0) || $0.isNewline ? "_" : $0 })
        safe = safe.trimmingCharacters(in: .whitespaces)
        if safe.hasPrefix(".") { safe = "_" + safe.dropFirst() }
        if safe.isEmpty { return "_" }
        // A name holds at most 255 bytes, and the number and the extension come with it.
        while safe.utf8.count > 200 { safe.removeLast() }
        return safe.trimmingCharacters(in: .whitespaces)
    }

    /// `01 Title.m4a`, `1-01 Title.m4a` on an album of several discs, or `Title.m4a` without a number.
    static func fileName(title: String, track: Int?, disc: Int = 1, discs: Int = 1, ext: String = "m4a") -> String {
        var number = ""
        if let track, track > 0 {
            number = discs > 1 ? "\(disc)-" + String(format: "%02d ", track) : String(format: "%02d ", track)
        }
        return safeName(number + title) + "." + ext
    }

    /// The folder of an album inside the synced folder: `Artist/Album`.
    static func folder(albumArtist: String, album: String) -> String {
        safeName(albumArtist.isEmpty ? "Unknown Artist" : albumArtist) + "/" + safeName(album.isEmpty ? "Unknown Album" : album)
    }

    /// The folder of an album in the Downloads folder, where a Mac without a synced folder puts it: `Artist - Album`.
    static func downloadsFolder(albumArtist: String, album: String) -> String {
        safeName([albumArtist, album].filter { !$0.isEmpty }.joined(separator: " - "))
    }

    /// The album's artist: the one that at least half of the songs share, the owner of the list otherwise (a channel
    /// without its ` - Topic`), and Various Artists for a playlist of many artists without an owner.
    static func albumArtist(_ artists: [String?], owner: String?) -> String {
        var counts: [String: (count: Int, name: String)] = [:]
        for artist in artists.compactMap({ $0 }) where !artist.isEmpty {
            let key = LyricsFinder.normalized(artist)
            counts[key] = ((counts[key]?.count ?? 0) + 1, counts[key]?.name ?? artist)
        }
        if let top = counts.values.max(by: { $0.count < $1.count }), top.count * 2 >= artists.count { return top.name }
        if let owner = owner.map(artistName), !owner.isEmpty { return owner }
        return "Various Artists"
    }

    /// The year that most songs of the album were released in.
    static func year(_ years: [Int?]) -> Int? {
        let counts = Dictionary(years.compactMap { $0 }.filter { $0 > 1800 }.map { ($0, 1) }, uniquingKeysWith: +)
        return counts.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key
    }

    // MARK: Matching

    /// A song's title in letters and digits only, without what streaming sites add to it, for telling whether the
    /// library has the song already.
    static func matchKey(_ title: String, artist: String) -> String {
        let cleaned = LyricsFinder.clean(title, artist: artist).title
        return LyricsFinder.normalized(cleaned.isEmpty ? title : cleaned)
    }

    /// The same song: the same cleaned title and the same first artist. A song without an artist matches by title.
    static func sameSong(_ a: (title: String, artist: String?), _ b: (title: String, artist: String?)) -> Bool {
        let x = matchKey(a.title, artist: a.artist ?? ""), y = matchKey(b.title, artist: b.artist ?? "")
        guard !x.isEmpty, x == y else { return false }
        guard let first = a.artist, !first.isEmpty, let second = b.artist, !second.isEmpty else { return true }
        return LyricsFinder.sameArtist(first, second)
    }

    /// The songs of a library by their match keys, so that each song of an album is looked up once, as `sameSong`
    /// tells it, instead of being compared with every song of the library: a playlist of hundreds of songs against a
    /// library of thousands would clean up millions of titles.
    struct Known: Sendable {
        private var artists: [String: [String?]] = [:]

        init(_ songs: [(title: String, artist: String?)]) {
            for song in songs {
                let key = matchKey(song.title, artist: song.artist ?? "")
                if !key.isEmpty { artists[key, default: []].append(song.artist) }
            }
        }

        func contains(_ song: (title: String, artist: String?)) -> Bool {
            let key = matchKey(song.title, artist: song.artist ?? "")
            guard !key.isEmpty, let known = artists[key] else { return false }
            return known.contains { artist in
                guard let artist, !artist.isEmpty, let other = song.artist, !other.isEmpty else { return true }
                return LyricsFinder.sameArtist(artist, other)
            }
        }
    }

    /// A video that a search found for a song.
    struct Candidate: Equatable, Sendable {
        var title: String
        var channel: String?
        var duration: Double?
        var link: String
    }

    /// Words that mark another recording of a song, unless the song's own title has them too.
    private static let otherVersions = ["live", "cover", "remix", "karaoke", "instrumental", "sped", "slowed", "reverb", "acoustic", "8d", "nightcore",
                                        "extended", "edit", "mix", "lyrics"]

    /// The search result that is the same recording as a song of known length: no more than `tolerance` seconds
    /// longer or shorter, with the song's title in its title. Among those, an upload of the artist (`Artist - Topic`,
    /// the artist's channel) and the closest length come first, and a live take, a cover or a remix that the song's
    /// title doesn't name come last.
    static func pick(_ candidates: [Candidate], title: String, artist: String?, duration: Double?, tolerance: Double = 4) -> Candidate? {
        let wanted = LyricsFinder.normalized(LyricsFinder.clean(title, artist: artist ?? "").title)
        let words = Set(title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        let firstArtist = artist ?? ""
        var best: (score: Double, candidate: Candidate)?
        for candidate in candidates {
            let seen = LyricsFinder.normalized(candidate.title)
            guard !wanted.isEmpty, seen.contains(wanted) else { continue }
            var score = 0.0
            if let duration {
                guard let length = candidate.duration else { continue }
                let off = abs(length - duration)
                guard off <= tolerance else { continue }
                score += off
            }
            let theirs = Set(candidate.title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
            if otherVersions.contains(where: { theirs.contains($0) && !words.contains($0) }) { score += 20 }
            let official = candidate.channel.map { $0.hasSuffix(" - Topic") || (!firstArtist.isEmpty && LyricsFinder.sameArtist(artistName($0), firstArtist)) } ?? false
            if !official { score += 2 }
            if best == nil || score < best!.score { best = (score, candidate) }
        }
        return best?.candidate
    }

    /// For each song of a Spotify album, the song of a YouTube Music album with the same title and length, by
    /// index. Nil when fewer than half of the songs are found there, so that album is another one.
    static func matchAlbum(_ songs: [(title: String, duration: Double?)], to entries: [Candidate], tolerance: Double = 4) -> [Int: Candidate]? {
        var found: [Int: Candidate] = [:]
        var used = Set<String>()
        for (index, song) in songs.enumerated() {
            let wanted = LyricsFinder.normalized(LyricsFinder.clean(song.title, artist: "").title)
            let matches = entries.filter { entry in
                guard !used.contains(entry.link) else { return false }
                let seen = LyricsFinder.normalized(LyricsFinder.clean(entry.title, artist: "").title)
                guard !wanted.isEmpty, seen == wanted || seen.contains(wanted) || wanted.contains(seen) else { return false }
                guard let duration = song.duration, let length = entry.duration else { return true }
                return abs(length - duration) <= tolerance
            }
            let closest = matches.min { abs(($0.duration ?? 0) - (song.duration ?? 0)) < abs(($1.duration ?? 0) - (song.duration ?? 0)) }
            if let closest {
                found[index] = closest
                used.insert(closest.link)
            }
        }
        return found.count * 2 >= songs.count ? found : nil
    }

    // MARK: Covers

    /// The side of the covers that Add Album writes, as the covers of the albums in the library.
    static let coverSide = 800

    /// Spotify names its sizes of a cover by the start of the picture's ID: 640 points for `ab67616d0000b273`.
    static func largeSpotifyCover(_ address: String) -> String {
        address.replacingOccurrences(of: "ab67616d00001e02", with: "ab67616d0000b273").replacingOccurrences(of: "ab67616d00004851", with: "ab67616d0000b273")
    }

    /// The cover that tags hold: the square in the middle of the picture (a video's thumbnail is 16:9, with the
    /// album's cover in its middle), at most `coverSide` pixels on a side, as JPEG.
    static func coverJPEG(_ data: Data, side: Int = coverSide) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        let square = min(width, height)
        let crop = CGRect(x: (width - square) / 2, y: (height - square) / 2, width: square, height: square)
        guard let cropped = image.cropping(to: crop) else { return nil }
        let target = min(square, side)
        guard let context = CGContext(data: nil, width: target, height: target, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: target, height: target))
        guard let scaled = context.makeImage() else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, scaled, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }

    // MARK: Tags

    /// The tags of an M4A for a song of an album, as iTunes writes them, so Music, Finder and Muskey read the same
    /// track numbers.
    static func metadata(_ tags: AlbumTags, cover: Data?) -> [AVMetadataItem] {
        func item(_ identifier: AVMetadataIdentifier, _ value: (any NSCopying & NSObjectProtocol)?, type: CFString? = nil) -> AVMetadataItem? {
            guard let value else { return nil }
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value
            if let type { item.dataType = type as String }
            return item
        }
        // A number and a count as big-endian 16-bit values after two bytes of padding.
        func pair(_ number: Int, _ count: Int, length: Int) -> NSData {
            var bytes = [UInt8](repeating: 0, count: length)
            bytes[2] = UInt8(clamping: number >> 8)
            bytes[3] = UInt8(clamping: number & 0xFF)
            bytes[4] = UInt8(clamping: count >> 8)
            bytes[5] = UInt8(clamping: count & 0xFF)
            return Data(bytes) as NSData
        }
        let text = { (value: String?) in value.flatMap { $0.isEmpty ? nil : $0 as NSString } }
        return [
            item(.iTunesMetadataSongName, text(tags.title)),
            item(.iTunesMetadataArtist, text(tags.artist ?? tags.albumArtist)),
            item(.iTunesMetadataAlbumArtist, text(tags.albumArtist)),
            item(.iTunesMetadataAlbum, text(tags.album)),
            item(.iTunesMetadataReleaseDate, tags.year.map { String($0) as NSString }),
            item(.iTunesMetadataTrackNumber, pair(tags.track, tags.tracks, length: 8), type: kCMMetadataBaseDataType_RawData),
            item(.iTunesMetadataDiscNumber, pair(tags.disc, tags.discs, length: 6), type: kCMMetadataBaseDataType_RawData),
            item(.iTunesMetadataCoverArt, cover as NSData?, type: kCMMetadataBaseDataType_JPEG),
        ].compactMap { $0 }
    }

    // MARK: Writing

    /// Writes the audio into an M4A at `target` with the album's tags and cover, without encoding it again: the DASH
    /// M4A from YouTube reads as twice its length until it is written again. The audio of a video is converted to AAC.
    /// The file is written under a hidden name next to `target` and then renamed, so the folder sync never sends half
    /// a file.
    static func write(_ source: URL, tags: AlbumTags, cover: Data?, to target: URL) async -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hidden = target.deletingLastPathComponent().appending(path: ".muskey-\(UUID().uuidString).m4a")
        defer { try? fm.removeItem(at: hidden) }
        let asset = AVURLAsset(url: source)
        let video = ((try? await asset.loadTracks(withMediaType: .video)) ?? []).isEmpty == false
        // An M4A takes AAC as it is. Other audio, like the MP3 that yt-dlp downloads without ffmpeg, can't be copied
        // into one and is encoded instead.
        var written = false
        for preset in video ? [AVAssetExportPresetAppleM4A] : [AVAssetExportPresetPassthrough, AVAssetExportPresetAppleM4A] where !written {
            guard let export = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            export.metadata = metadata(tags, cover: cover)
            try? fm.removeItem(at: hidden)
            written = (try? await export.export(to: hidden, as: .m4a)) != nil
        }
        guard written else { return nil }
        let final = unique(target)
        do { try fm.moveItem(at: hidden, to: final) } catch { return nil }
        return final
    }

    /// `01 Song.m4a`, or `01 Song 2.m4a` when that is taken.
    static func unique(_ url: URL) -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        let folder = url.deletingLastPathComponent(), stem = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        for number in 2 ... 999 {
            let candidate = folder.appending(path: "\(stem) \(number).\(ext)")
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return folder.appending(path: "\(stem) \(UUID().uuidString.prefix(6)).\(ext)")
    }
}
