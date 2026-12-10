import Accelerate
import AppKit
import AVFoundation
import CryptoKit
import dnssd
import Foundation
import os
import SystemConfiguration

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "WebLibrary")

// What the iPhone app reads from the Mac besides the web remote: the songs of the folders in Settings > Remote with
// their tags, covers by album, the files themselves with a content hash, the stems that the Mac separated, and the
// melody range that it read from their vocals. The app finds the Mac through Bonjour and pairs with the same key as the
// web remote, which it sends in a header.

/// What the Mac remembers about a song from listening to it, by title, artist and album.
struct KnownSong: Sendable {
    var key: String?
    var bpm: Double?
    var melodyLow: Double?
    var melodyHigh: Double?
}

/// The songs of the folders in Settings > Remote with their tags, for the iPhone app. Tags are read once per file with
/// AVFoundation and kept in the cache by path, size and date, so a library of thousands of songs is listed at once after
/// the first walk. Files that weren't read yet are listed by their name until they are, and the answer counts them.
actor WebLibrary {
    static let shared = WebLibrary()

    /// One song as the iPhone app reads it.
    struct Song: Encodable, Sendable {
        let id: String
        /// The folder of Settings > Remote by its name, then the path inside it.
        let path: String
        let title: String
        let artist: String?
        let album: String?
        let track: Int
        let disc: Int
        let duration: Double
        let size: Int64
        let modified: Double
        let hash: String?
        let cover: Bool
        /// The Mac separated the song's instruments, and sends them with `/api/stems`.
        let stems: Bool
        let key: String?
        let bpm: Double?
        let melodyLow: Double?
        let melodyHigh: Double?
    }

    struct Listing: Encodable, Sendable {
        let mac: String
        let id: String
        let folders: [String]
        let songs: [Song]
        /// Files whose tags aren't read yet, which are listed by their names until they are.
        let pending: Int
        /// The folders hold more songs than the index takes.
        let full: Bool
        /// The name of the folder that is also Settings > Remote > Synced folder, whose songs the iPhone has as its own,
        /// or empty when none of the folders is.
        let synced: String
    }

    /// What is read from a file once, and kept until its size or date changes.
    private struct Tags: Codable {
        var size: Int64
        var modified: Double
        var title: String?
        var artist: String?
        var album: String?
        var track = 0
        var disc = 0
        var duration = 0.0
        var hash: String?
        var cover = false
        /// The key and tempo of a short listen, for songs that Muskey never heard whole.
        var key: String?
        var bpm: Double?
        var analysed = false
        var melodyLow: Double?
        var melodyHigh: Double?
        /// The stems file that the melody range was read from, so new stems are read again.
        var melodyFrom: String?
    }

    private var tags: [String: Tags] = [:]
    /// Songs whose key Muskey doesn't remember, which get a short listen once their tags are read.
    private var unknownKeys: Set<String> = []
    private var loaded = false
    private var dirty = false
    private var waiting: [URL] = []
    private var worker: Task<Void, Never>?
    private var covers: [String: Data] = [:]

    private static var file: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Muskey/Library/tags.json")
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: Self.file), let decoded = try? JSONDecoder().decode([String: Tags].self, from: data) { tags = decoded }
    }

    private func save() {
        guard dirty else { return }
        dirty = false
        let data = try? JSONEncoder().encode(tags)
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data?.write(to: Self.file, options: .atomic)
    }

    /// The songs of `index`. Waits up to two seconds for files that weren't read yet, which a small library needs once.
    func listing(_ index: FolderIndex, known: @Sendable ([[String?]]) async -> [KnownSong?]) async -> Listing {
        load()
        let roots = Self.rootNames(index)
        var fresh: [URL] = []
        var stats: [(size: Int64, modified: Double)?] = []
        for song in index.songs {
            let values = try? song.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let stat = values.map { (Int64($0.fileSize ?? 0), $0.contentModificationDate?.timeIntervalSince1970 ?? 0) }
            stats.append(stat)
            if let stat, tags[song.url.path].map({ $0.size != stat.0 || $0.modified != stat.1 }) ?? true { fresh.append(song.url) }
        }
        if !fresh.isEmpty {
            let current = Set(waiting.map(\.path))
            waiting.append(contentsOf: fresh.filter { !current.contains($0.path) })
            startWorker()
            let deadline = Date().addingTimeInterval(2)
            while Date() < deadline, worker != nil, fresh.contains(where: { tags[$0.path] == nil }) {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let read = index.songs.map { tags[$0.url.path] }
        let names: [[String?]] = index.songs.indices.map { i in
            [read[i]?.title ?? SongName.title(index.songs[i].url.deletingPathExtension().lastPathComponent), read[i]?.artist, read[i]?.album]
        }
        let knowns = await known(names)
        var pending = 0
        var songs: [Song] = []
        songs.reserveCapacity(index.songs.count)
        for (i, song) in index.songs.enumerated() {
            let tag = read[i]
            let current = tag.map { t in stats[i].map { t.size == $0.size && t.modified == $0.modified } ?? false } ?? false
            if !current { pending += 1 }
            let known = i < knowns.count ? knowns[i] : nil
            if known?.key == nil, tag?.analysed != true { unknownKeys.insert(song.url.path) }
            let stems = StemsCache.url(for: song.url.path).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            songs.append(Song(
                id: song.id, path: Self.path(of: song, in: index, roots: roots),
                title: tag?.title ?? song.name, artist: tag?.artist, album: tag?.album, track: tag?.track ?? 0, disc: tag?.disc ?? 0,
                duration: tag?.duration ?? 0, size: stats[i]?.size ?? 0, modified: stats[i]?.modified ?? 0, hash: tag?.hash,
                cover: tag?.cover ?? false, stems: stems, key: known?.key ?? tag?.key, bpm: known?.bpm ?? tag?.bpm,
                melodyLow: known?.melodyLow ?? tag?.melodyLow, melodyHigh: known?.melodyHigh ?? tag?.melodyHigh
            ))
        }
        if fresh.isEmpty, worker == nil { Task { await analyse() } }
        let syncedPath = WebSync.folder.map { realPath($0.path) }
        let synced = index.roots.first { index.folders[$0].path == syncedPath }.map { roots[$0] ?? index.folders[$0].name } ?? ""
        return Listing(mac: WebRemote.computerName, id: WebRemote.macID, folders: index.roots.map { roots[$0] ?? index.folders[$0].name },
                       songs: songs, pending: pending, full: index.full, synced: synced)
    }

    /// The folders of Settings > Remote by their names in the listing, which the iPhone's paths start with.
    static func roots(of index: FolderIndex) -> [WebTrash.Root] {
        let names = rootNames(index)
        return index.roots.map { WebTrash.Root(name: names[$0] ?? index.folders[$0].name, path: index.folders[$0].path) }
    }

    /// The names of the folders of Settings > Remote, numbered when two share a name.
    private static func rootNames(_ index: FolderIndex) -> [Int: String] {
        var names: [Int: String] = [:]
        var used: [String: Int] = [:]
        for root in index.roots {
            let name = index.folders[root].name
            used[name, default: 0] += 1
            names[root] = used[name]! > 1 ? "\(name) \(used[name]!)" : name
        }
        return names
    }

    private static func path(of song: FolderIndex.Song, in index: FolderIndex, roots: [Int: String]) -> String {
        var folder = song.folder
        while let parent = index.folders[folder].parent { folder = parent }
        let root = index.folders[folder].path
        let inside = String(song.url.path.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return "\(roots[folder] ?? index.folders[folder].name)/\(inside)"
    }

    /// Reads the files that wait, one at a time: tags first, then the short listens for keys and the melody ranges,
    /// which take longer.
    private func startWorker() {
        guard worker == nil else { return }
        worker = Task(priority: .utility) { [weak self] in
            while let self, let url = await self.next() {
                let tags = await Self.read(url)
                await self.keep(tags, for: url)
            }
            await self?.workerEnded()
        }
    }

    private func next() -> URL? {
        guard !waiting.isEmpty else { return nil }
        return waiting.removeFirst()
    }

    private func keep(_ tags: Tags?, for url: URL) {
        guard let tags else { return }
        var kept = tags
        // A song that changed keeps what was learned about it only while its content is the same.
        if let old = self.tags[url.path], old.hash == tags.hash {
            kept.key = old.key
            kept.bpm = old.bpm
            kept.analysed = old.analysed
            kept.melodyLow = old.melodyLow
            kept.melodyHigh = old.melodyHigh
            kept.melodyFrom = old.melodyFrom
        }
        self.tags[url.path] = kept
        dirty = true
        if self.tags.count % 200 == 0 { save() }
    }

    private func workerEnded() async {
        worker = nil
        save()
        await analyse()
    }

    private var analysing = false

    /// Short listens for the keys of songs that Muskey never heard, and the melody ranges of songs whose stems the Mac
    /// keeps, after the tags of every song were read.
    private func analyse() async {
        guard !analysing else { return }
        analysing = true
        defer { analysing = false }
        let paths = tags.keys.sorted()
        var analysed = 0
        for path in paths {
            guard waiting.isEmpty, !Task.isCancelled else { break }
            guard var tag = tags[path], FileManager.default.fileExists(atPath: path) else { continue }
            let url = URL(fileURLWithPath: path)
            let stems = StemsCache.url(for: path).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            guard unknownKeys.contains(path) && !tag.analysed || stems != nil && stems?.lastPathComponent != tag.melodyFrom else { continue }
            // A melody range is kept next to a key, so a song with new stems gets its key too.
            if unknownKeys.contains(path) || stems != nil, !tag.analysed {
                let found = await QueueItem.analyse(url, duration: tag.duration > 0 ? tag.duration : nil)
                tag.key = found.key?.code
                tag.bpm = found.bpm
                tag.analysed = true
            }
            if let stems, stems.lastPathComponent != tag.melodyFrom {
                let range = await Task.detached(priority: .utility) { MelodyRange.read(stems) }.value
                tag.melodyFrom = stems.lastPathComponent
                tag.melodyLow = range?.low
                tag.melodyHigh = range?.high
                if let range {
                    let song: [String?] = [tag.title ?? SongName.title(url.deletingPathExtension().lastPathComponent), tag.artist, tag.album]
                    let key = tag.key.flatMap { DetectedKey(name: $0) }
                    await MainActor.run { WebRemote.shared.storeMelody(song, range.low, range.high, key) }
                    log.info("library: melody range \(range.low, format: .fixed(precision: 1)) to \(range.high, format: .fixed(precision: 1)) for a song with stems")
                }
            }
            // The file may have been read again while the listen ran.
            guard tags[path]?.hash == tag.hash else { continue }
            tags[path] = tag
            dirty = true
            // A large library takes hours of listens, which a quit would otherwise lose.
            analysed += 1
            if analysed % 50 == 0 { save() }
        }
        save()
    }

    /// Keys that Analyze found for songs outside the folders, such as Recents songs that played too briefly for a key,
    /// until Muskey quits.
    private var listened: [String: (key: String?, bpm: Double?)] = [:]

    /// The keys that Analyze found for these files, so Recents lists them.
    func analysedKeys(_ paths: [String]) -> [String: (key: String?, bpm: Double?)] {
        var keys: [String: (key: String?, bpm: Double?)] = [:]
        for path in paths {
            if let found = listened[path] {
                keys[path] = found
            } else if let tag = tags[path], tag.analysed, tag.key != nil {
                keys[path] = (tag.key, tag.bpm)
            }
        }
        return keys
    }

    /// The key and tempo of one song, for Analyze on the iPhone and the web remote: the ones that Muskey heard or a
    /// short listen found before, or else a short listen now, ahead of the listens that run in the background.
    func key(of path: String, known: @Sendable ([[String?]]) async -> [KnownSong?]) async -> (key: String?, bpm: Double?) {
        load()
        let url = URL(fileURLWithPath: path)
        let tag = tags[path]
        let names: [String?] = [tag?.title ?? SongName.title(url.deletingPathExtension().lastPathComponent), tag?.artist, tag?.album]
        if let heard = await known([names]).first ?? nil, let key = heard.key { return (key, heard.bpm ?? tag?.bpm) }
        if let tag, tag.analysed { return (tag.key, tag.bpm) }
        if let found = listened[path] { return found }
        let found = await QueueItem.analyse(url, duration: (tag?.duration ?? 0) > 0 ? tag?.duration : nil)
        listened[path] = (found.key?.code, found.bpm)
        // The tags may have been read again while the listen ran, or not at all yet: the background listen keeps it then.
        if var current = tags[path], current.hash == tag?.hash {
            current.key = found.key?.code
            current.bpm = found.bpm
            current.analysed = true
            tags[path] = current
            dirty = true
            save()
        }
        log.info("library: key \(found.key?.code ?? "none", privacy: .public) for a song that the iPhone asked about")
        return (found.key?.code, found.bpm)
    }

    /// The tags of one file, the hash of its content, and whether it carries a cover. The title, artist and album are
    /// read as Recents reads them, so the keys that Muskey remembers by them match.
    private static func read(_ url: URL) async -> Tags? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
        var tags = Tags(size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0)
        tags.hash = ContentHash.of(url)
        let asset = AVURLAsset(url: url)
        let common = (try? await asset.load(.commonMetadata)) ?? []
        func string(_ key: AVMetadataKey) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: common, withKey: key, keySpace: .common).first,
                  let value = try? await item.load(.stringValue), !value.isEmpty
            else { return nil }
            return value
        }
        tags.title = await string(.commonKeyTitle).map(SongName.title)
        tags.artist = await string(.commonKeyArtist)
        tags.album = await string(.commonKeyAlbumName)
        tags.cover = !AVMetadataItem.metadataItems(from: common, withKey: AVMetadataKey.commonKeyArtwork, keySpace: .common).isEmpty
        if tags.title == nil {
            let named = SongName.split(url.deletingPathExtension().lastPathComponent)
            if tags.artist == nil, let artist = named.artist {
                tags.artist = artist
                tags.title = named.title
            }
        }
        for item in (try? await asset.load(.metadata)) ?? [] {
            guard let identifier = item.identifier else { continue }
            let track = [AVMetadataIdentifier.iTunesMetadataTrackNumber, .id3MetadataTrackNumber].contains(identifier)
            let disc = [AVMetadataIdentifier.iTunesMetadataDiscNumber, .id3MetadataPartOfASet].contains(identifier)
            guard track || disc else { continue }
            var number = 0
            if let data = try? await item.load(.dataValue), data.count >= 4, identifier.rawValue.hasPrefix("itsk") {
                // iTunes keeps the number and the count as big-endian 16-bit values after two bytes of padding.
                number = Int(data[data.startIndex + 2]) << 8 | Int(data[data.startIndex + 3])
            } else if let n = try? await item.load(.numberValue) {
                number = n.intValue
            } else if let text = try? await item.load(.stringValue) {
                number = Int(text.split(separator: "/").first?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
            }
            if track { tags.track = number } else { tags.disc = number }
        }
        if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 { tags.duration = seconds }
        return tags
    }

    /// The cover of an album, from the first of its songs that carries one, as a JPEG of at most 1000 pixels.
    func cover(artist: String, album: String, index: FolderIndex) async -> Data? {
        load()
        let key = "\(artist.lowercased())\u{1F}\(album.lowercased())"
        if let data = covers[key] { return data }
        let candidates = index.songs.filter { song in
            guard let tag = tags[song.url.path], tag.cover else { return false }
            // Songs without tags are grouped under their folder's name on the iPhone.
            let songArtist = tag.artist ?? song.url.deletingLastPathComponent().lastPathComponent
            let songAlbum = tag.album ?? song.url.deletingLastPathComponent().lastPathComponent
            return songArtist.lowercased() == artist.lowercased() && songAlbum.lowercased() == album.lowercased()
        }
        for song in candidates.prefix(4) {
            guard let image = await QueueItem.cover(of: song.url), let jpeg = SongTags.jpeg(image) else { continue }
            if covers.count >= 300 { covers.removeAll() }
            covers[key] = jpeg
            return jpeg
        }
        return nil
    }
}

/// The lowest and highest notes sung in a song, read from the vocals of its stems: the pitch of each voiced moment
/// with YIN, then the 5th and 95th percentiles, so a few slides and breaths don't stretch the range.
enum MelodyRange {
    static func read(_ stems: URL) -> (low: Double, high: Double)? {
        guard let cache = try? StemsCache(url: stems), cache.frames > 0 else { return nil }
        let vocals = Stem.vocals.rawValue * 2
        // A quarter of the model's rate still holds every sung fundamental, and makes the search four times shorter.
        let step = 4
        let rate = StemsCache.rate / Double(step)
        let count = cache.frames / step
        guard count > 4096 else { return nil }
        var mono = [Float](repeating: 0, count: count)
        let chunk = 65536
        var buffer = [Float](repeating: 0, count: chunk * 2)
        var start = 0
        while start < cache.frames {
            let length = min(chunk, cache.frames - start)
            buffer.withUnsafeMutableBufferPointer { cache.copy([vocals, vocals + 1], from: start, count: length, into: $0.baseAddress!) }
            for j in stride(from: 0, to: length - step + 1, by: step) where (start + j) / step < count {
                var sum: Float = 0
                for k in 0 ..< step { sum += buffer[j + k] + buffer[length + j + k] }
                mono[(start + j) / step] = sum / Float(step * 2)
            }
            start += length
        }
        return notes(mono, rate: rate)
    }

    /// The MIDI notes of the voiced frames, between C2 and C6, and their 5th and 95th percentiles.
    static func notes(_ samples: [Float], rate: Double) -> (low: Double, high: Double)? {
        let window = 512, hop = 256
        let lowest = 65.4, highest = 1046.5
        let minLag = max(2, Int(rate / highest)), maxLag = min(window - 1, Int(rate / lowest) + 1)
        guard samples.count > window * 2 else { return nil }
        // Frames quieter than a tenth of the loud ones hold no voice: the vocals stem is near silence between lines.
        var levels: [Float] = []
        for start in stride(from: 0, to: samples.count - window * 2, by: hop) {
            var rms: Float = 0
            samples.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress! + start, 1, &rms, vDSP_Length(window)) }
            levels.append(rms)
        }
        let loud = levels.sorted()[Int(Double(levels.count - 1) * 0.9)]
        guard loud > 1e-4 else { return nil }
        var midi: [Double] = []
        var correlation = [Float](repeating: 0, count: maxLag + 1)
        var difference = [Double](repeating: 0, count: maxLag + 1)
        samples.withUnsafeBufferPointer { s in
            for (f, start) in stride(from: 0, to: samples.count - window * 2, by: hop).enumerated() where levels[f] > loud * 0.1 {
                let x = s.baseAddress! + start
                vDSP_conv(x, 1, x, 1, &correlation, 1, vDSP_Length(maxLag + 1), vDSP_Length(window))
                var energy0: Float = 0
                vDSP_svesq(x, 1, &energy0, vDSP_Length(window))
                var energy = energy0
                difference[0] = 0
                var running = 0.0
                var found: Int?
                for lag in 1 ... maxLag {
                    energy += x[lag + window - 1] * x[lag + window - 1] - x[lag - 1] * x[lag - 1]
                    let d = Double(energy0 + energy - 2 * correlation[lag])
                    running += d
                    difference[lag] = running > 0 ? d * Double(lag) / running : 1
                    if found == nil, lag >= minLag, difference[lag] < 0.15 { found = lag }
                }
                guard var lag = found else { continue }
                while lag + 1 <= maxLag, difference[lag + 1] < difference[lag] { lag += 1 }
                var exact = Double(lag)
                if lag > 1, lag < maxLag {
                    let a = difference[lag - 1], b = difference[lag], c = difference[lag + 1]
                    let curve = a - 2 * b + c
                    if curve > 0 { exact += max(-0.5, min(0.5, 0.5 * (a - c) / curve)) }
                }
                let frequency = rate / exact
                guard frequency >= lowest, frequency <= highest else { continue }
                midi.append(69 + 12 * log2(frequency / 440))
            }
        }
        guard midi.count >= 40 else { return nil }
        midi.sort()
        let low = midi[Int(Double(midi.count - 1) * 0.05)], high = midi[Int(Double(midi.count - 1) * 0.95)]
        return ((low * 10).rounded() / 10, (high * 10).rounded() / 10)
    }
}

/// Tells devices on the local network that this Mac's remote listens, as `_muskey._tcp` with the Mac's name, so the
/// iPhone app finds a paired Mac without the address in its pairing code. The TXT record carries the Mac's id, which
/// the app matches, since the name can change.
@MainActor final class WebBonjour {
    static let shared = WebBonjour()
    private var service: DNSServiceRef?
    private var advertised: (name: String, id: String)?

    func update(on: Bool) {
        let name = WebRemote.computerName
        let id = WebRemote.macID
        if on, advertised?.name == name, advertised?.id == id, service != nil { return }
        stop()
        guard on else { return }
        var txt = Data()
        for entry in ["id=\(id)", "v=1"] {
            let bytes = Array(entry.utf8.prefix(255))
            txt.append(UInt8(bytes.count))
            txt.append(contentsOf: bytes)
        }
        var ref: DNSServiceRef?
        let error = txt.withUnsafeBytes { raw in
            DNSServiceRegister(&ref, 0, 0, name, "_muskey._tcp", nil, nil, WebLinks.port.bigEndian, UInt16(raw.count), raw.baseAddress, { _, _, error, name, _, _, _ in
                if error != kDNSServiceErr_NoError { log.error("bonjour: registration failed with \(error)") }
                else if let name { log.info("bonjour: advertised as \(String(cString: name), privacy: .public)") }
            }, nil)
        }
        guard error == kDNSServiceErr_NoError, let ref else {
            log.error("bonjour: no registration (\(error))")
            return
        }
        DNSServiceSetDispatchQueue(ref, .main)
        service = ref
        advertised = (name, id)
    }

    private func stop() {
        if let service { DNSServiceRefDeallocate(service) }
        service = nil
        advertised = nil
    }
}

extension WebRemote {
    /// The Mac's name as Settings > General > Sharing shows it.
    nonisolated static var computerName: String { SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac" }

    /// A random id that names this Mac to the iPhone app, made once, which a new pairing key keeps.
    nonisolated static var macID: String {
        if let id = UserDefaults.standard.string(forKey: "remoteMacID") { return id }
        let id = String(randomHex().prefix(16))
        UserDefaults.standard.set(id, forKey: "remoteMacID")
        return id
    }

    /// What the pairing link carries for the iPhone app, after the key: the Mac's id and name, its addresses on the
    /// local network, and the Tailscale name that serves HTTPS. The page that the link opens in a browser ignores them.
    nonisolated static var pairingQuery: String {
        var items = [URLQueryItem(name: "id", value: macID), URLQueryItem(name: "name", value: computerName)]
        let secure = WebAddresses.secureHost
        // Tailscale's addresses serve only HTTPS for the name while the certificate is used, so they go as that name.
        let addresses = WebAddresses.current().filter { !$0.interface.hasPrefix("lo") && !$0.address.contains(":") && !($0.tailscale && secure != nil) }
        if !addresses.isEmpty { items.append(URLQueryItem(name: "addr", value: addresses.map(\.address).joined(separator: ","))) }
        if let secure, WebAddresses.current().contains(where: \.tailscale) {
            items.append(URLQueryItem(name: "ts", value: secure))
            items.append(URLQueryItem(name: "https", value: "1"))
        }
        var components = URLComponents()
        components.queryItems = items
        return components.percentEncodedQuery.map { "?" + $0 } ?? ""
    }

    /// The Mac as the iPhone app checks it: its id, name and version, and where it can be reached.
    struct Hello: Encodable {
        let id: String
        let name: String
        let version: String?
        let addresses: [String]
        let tailscale: String?
        let https: Bool
        let syncFolder: String?
        let compute: Compute
    }

    /// How fast the Mac separates a song and whether it separates one now, which the iPhone app weighs against its own
    /// speed and the network before it asks the Mac to separate a song.
    struct Compute: Encodable {
        /// Seconds of song separated in each second once the models run, learned from this Mac's last whole songs. Nil
        /// before the first.
        let stems: Double?
        /// How many separations that speed comes from.
        let runs: Int
        let busy: Bool
        /// The models are loaded, so a separation starts at once.
        let warm: Bool
        /// Seconds that loading the models took before a separation, when they weren't loaded. Nil before the first.
        let startup: Double?
        /// Seconds of audio heard in each second of work for the iPhone's notes, lyrics timing and lyrics written by
        /// Whisper, learned from the last jobs. Nil before the first.
        let notes: Double?
        let lyrics: Double?
        let writing: Double?
        /// The models are on the Mac: the separation, the notes and the lyrics timing.
        let stemsModel: Bool
        let notesModel: Bool
        let lyricsModel: Bool
        /// Whisper and the separation model are on the Mac, so it writes the lyrics of a song that no source has.
        let whisper: Bool
        /// The Mac transcribes notes, fits lyrics or writes lyrics for an iPhone now.
        let working: Bool
        /// The Mac encodes the stems that it sends as AAC when they are asked for with `packed=aac` (`StemsPack`).
        let packedStems: Bool
    }

    nonisolated static func hello() -> Hello {
        let secure = WebAddresses.secureHost
        let addresses = WebAddresses.current().filter { !$0.interface.hasPrefix("lo") && !$0.address.contains(":") && !($0.tailscale && secure != nil) }
        let tailscale = WebAddresses.current().contains(where: \.tailscale) ? secure : nil
        let learned = StemsSpeed.learned
        return Hello(id: macID, name: computerName, version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                     addresses: addresses.map(\.address), tailscale: tailscale, https: tailscale != nil, syncFolder: WebSync.folder?.lastPathComponent,
                     compute: Compute(stems: learned?.speed, runs: learned?.runs ?? 0, busy: StemsSpeed.busy, warm: StemsSpeed.warm,
                                      startup: StemsSpeed.coldStartup, notes: WorkSpeed.learned(.notes), lyrics: WorkSpeed.learned(.lyrics),
                                      writing: WorkSpeed.learned(.write), stemsModel: StemModel.installed, notesModel: Dettato.installed,
                                      lyricsModel: AlignerModel.installed, whisper: PhoneWork.write.installed, working: WorkSpeed.working,
                                      packedStems: true))
    }
}
