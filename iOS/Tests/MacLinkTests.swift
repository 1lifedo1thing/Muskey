@testable import Muskey
import XCTest

final class MacPairingTests: XCTestCase {
    private let key = "0123456789abcdef0123456789abcdef"

    func testFullLink() throws {
        let url = URL(string: "https://mac.example.ts.net:25471/pair/\(key)?id=a1b2c3d4e5f60718&name=Studio%20Mac&addr=192.168.1.5,10.0.0.7&ts=mac.example.ts.net&https=1")!
        let mac = try MacPairing.parse(url)
        XCTAssertEqual(mac.id, "a1b2c3d4e5f60718")
        XCTAssertEqual(mac.name, "Studio Mac")
        XCTAssertEqual(mac.key, key)
        XCTAssertEqual(mac.port, 25471)
        XCTAssertTrue(mac.https)
        // The local addresses first, then the Tailscale name, which the link's host is too.
        XCTAssertEqual(mac.addresses, ["192.168.1.5", "10.0.0.7", "mac.example.ts.net"])
    }

    func testLinkWithoutQuery() throws {
        let mac = try MacPairing.parse(URL(string: "http://192.168.1.5:25471/pair/\(key)")!)
        XCTAssertEqual(mac.id, "link:192.168.1.5")
        XCTAssertEqual(mac.name, "192.168.1.5")
        XCTAssertEqual(mac.addresses, ["192.168.1.5"])
        XCTAssertFalse(mac.https)
    }

    func testAddressHostGoesFirst() throws {
        let mac = try MacPairing.parse(URL(string: "http://10.0.0.9:25471/pair/\(key)?id=x&name=M&addr=192.168.1.5")!)
        XCTAssertEqual(mac.addresses, ["10.0.0.9", "192.168.1.5"])
    }

    func testAppScheme() throws {
        let inner = "https://mac.example.ts.net:25471/pair/\(key)?id=abc&name=Mac&ts=mac.example.ts.net&https=1"
        var components = URLComponents(string: "muskey://pair")!
        components.queryItems = [URLQueryItem(name: "link", value: inner)]
        let mac = try MacPairing.parse(components.url!)
        XCTAssertEqual(mac.id, "abc")
        XCTAssertEqual(mac.addresses, ["mac.example.ts.net"])
        XCTAssertTrue(mac.https)
    }

    func testRejects() {
        for text in [
            "https://example.com/",
            "https://mac.example.ts.net:25471/pair/short",
            "https://mac.example.ts.net:25471/pair/\(key.uppercased())",
            "https://mac.example.ts.net:25471/other/\(key)",
            "ftp://mac.example.ts.net/pair/\(key)",
            "muskey://pair",
            "muskey://pair?link=muskey%3A%2F%2Fpair",
        ] {
            XCTAssertThrowsError(try MacPairing.parse(URL(string: text)!), text)
        }
    }

    func testBase() {
        let mac = MacInfo(id: "x", name: "M", addresses: [], port: 25471, key: key, https: true)
        XCTAssertEqual(MacPairing.base("mac.example.ts.net", mac: mac)?.absoluteString, "https://mac.example.ts.net:25471")
        XCTAssertEqual(MacPairing.base("192.168.1.5", mac: mac)?.absoluteString, "http://192.168.1.5:25471")
        XCTAssertEqual(MacPairing.base("fe80::1", mac: mac)?.absoluteString, "http://[fe80::1]:25471")
    }

    func testLocalAddresses() {
        XCTAssertTrue(MacLink.isLocal("192.168.1.5"))
        XCTAssertTrue(MacLink.isLocal("10.1.2.3"))
        XCTAssertTrue(MacLink.isLocal("172.20.0.1"))
        XCTAssertTrue(MacLink.isLocal("studio.local"))
        XCTAssertFalse(MacLink.isLocal("100.101.102.103"))
        XCTAssertFalse(MacLink.isLocal("172.32.0.1"))
        XCTAssertFalse(MacLink.isLocal("mac.example.ts.net"))
    }

    /// The Mac's two 403 answers: an address it doesn't serve on, and a key it doesn't know.
    func testUnknownHostIsNotARefusedKey() {
        XCTAssertTrue(MacLink.unknownHost(Data("Unknown host".utf8)))
        XCTAssertFalse(MacLink.unknownHost(Data("This device isn't paired".utf8)))
        XCTAssertFalse(MacLink.unknownHost(Data()))
    }

    func testFileName() {
        let response = HTTPURLResponse(url: URL(string: "http://h/")!, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Disposition": "inline; filename*=UTF-8''Me%20at%20the%20zoo%2Em4a"])!
        XCTAssertEqual(MacLink.fileName(response), "Me at the zoo.m4a")
    }
}

final class MacCopyRuleTests: XCTestCase {
    private let song = SongSource.mac(macID: "m", songID: "Music/a.mp3")
    private let limit: Int64 = 10_000_000

    func testCopiesSmallFastSongs() {
        XCTAssertTrue(MacCopyRule.copiesFirst(size: 5_000_000, limit: limit, seconds: 1.5, output: .iPhone, source: song))
        XCTAssertTrue(MacCopyRule.copiesFirst(size: limit, limit: limit, seconds: 3, output: .iPhone, source: song))
    }

    func testStreamsOtherwise() {
        // Too big, too slow, size unknown, heard on the Mac, or a song of another app.
        XCTAssertFalse(MacCopyRule.copiesFirst(size: limit + 1, limit: limit, seconds: 1, output: .iPhone, source: song))
        XCTAssertFalse(MacCopyRule.copiesFirst(size: 5_000_000, limit: limit, seconds: 3.1, output: .iPhone, source: song))
        XCTAssertFalse(MacCopyRule.copiesFirst(size: 0, limit: limit, seconds: 0.3, output: .iPhone, source: song))
        XCTAssertFalse(MacCopyRule.copiesFirst(size: 5_000_000, limit: limit, seconds: 1, output: .mac, source: song))
        XCTAssertFalse(MacCopyRule.copiesFirst(size: 5_000_000, limit: limit, seconds: 1, output: .iPhone, source: .macStream(macID: "m")))
        XCTAssertFalse(MacCopyRule.copiesFirst(size: 5_000_000, limit: limit, seconds: 1, output: .iPhone, source: .local(path: "a.mp3")))
    }

    func testStreamSettingCopiesNothing() {
        XCTAssertFalse(MacCopyRule.copiesFirst(size: 5_000_000, limit: limit, seconds: 1, output: .iPhone, source: song, mode: .stream))
        XCTAssertFalse(MacCopyRule.copiesBehind(output: .iPhone, source: song, mode: .stream))
        XCTAssertTrue(MacCopyRule.copiesBehind(output: .iPhone, source: song, mode: .download))
        // Heard on the Mac, or a song of another app, which has no file to copy.
        XCTAssertFalse(MacCopyRule.copiesBehind(output: .mac, source: song, mode: .download))
        XCTAssertFalse(MacCopyRule.copiesBehind(output: .iPhone, source: .macStream(macID: "m"), mode: .download))
    }

    func testSpeeds() {
        var speeds = TransferSpeeds()
        // 0.25 s to start, then 4 MB a second on the same network before any transfer.
        XCTAssertEqual(speeds.seconds(forBytes: 8_000_000, local: true), 2.25, accuracy: 0.001)
        XCTAssertEqual(speeds.seconds(forBytes: 1_000_000, local: false), 1.25, accuracy: 0.001)
        speeds.add(bytes: 20_000_000, seconds: 2, local: true)
        speeds.add(bytes: 30_000_000, seconds: 2, local: true)
        speeds.add(bytes: 12_000_000, seconds: 2, local: true)
        XCTAssertEqual(speeds.bytesPerSecond(local: true), 10_000_000)
        XCTAssertEqual(speeds.bytesPerSecond(local: false), TransferSpeeds.defaultRemote)
        // A small file measures the round trip, not the speed.
        speeds.add(bytes: 1000, seconds: 1, local: true)
        XCTAssertEqual(speeds.local.count, 3)
        for _ in 0 ..< 10 { speeds.add(bytes: 2_000_000, seconds: 1, local: true) }
        XCTAssertEqual(speeds.local.count, 8)
    }
}

final class SyncPlannerTests: XCTestCase {
    private func entry(_ path: String, _ hash: String) -> SyncEntry { SyncEntry(path: path, size: 10, modified: 0, hash: hash) }
    private func tomb(_ path: String, _ hash: String? = nil) -> SyncTombstone { SyncTombstone(path: path, deleted: 1000, hash: hash) }

    private func plan(local: [SyncEntry], remote: [SyncEntry], localTombs: [SyncTombstone] = [], remoteTombs: [SyncTombstone] = [],
                      base: [String: String] = [:]) -> [SyncAction] {
        SyncPlanner.plan(local: local, remote: remote, localTombstones: localTombs, remoteTombstones: remoteTombs, base: base, macName: "Studio Mac")
    }

    func testFirstSyncJoinsBothSides() {
        let actions = plan(local: [entry("a.mp3", "1"), entry("same.mp3", "s")], remote: [entry("b.mp3", "2"), entry("same.mp3", "s")])
        XCTAssertEqual(actions, [.upload("a.mp3"), .download("b.mp3")])
    }

    func testChangeOnOneSide() {
        let base = ["a.mp3": "1", "b.mp3": "2"]
        let actions = plan(local: [entry("a.mp3", "1new"), entry("b.mp3", "2")], remote: [entry("a.mp3", "1"), entry("b.mp3", "2new")], base: base)
        XCTAssertEqual(actions, [.upload("a.mp3"), .download("b.mp3")])
    }

    func testConflictKeepsBoth() {
        let actions = plan(local: [entry("Sub/a.mp3", "mine")], remote: [entry("Sub/a.mp3", "theirs")], base: ["Sub/a.mp3": "old"])
        XCTAssertEqual(actions, [.conflict("Sub/a.mp3", keptAs: "Sub/a (Studio Mac).mp3")])
        // Without a base, two different files at one path are a conflict too.
        XCTAssertEqual(plan(local: [entry("a.mp3", "x")], remote: [entry("a.mp3", "y")]), [.conflict("a.mp3", keptAs: "a (Studio Mac).mp3")])
    }

    func testConflictNameAvoidsTakenNames() {
        let taken: Set<String> = ["a.mp3", "a (Studio Mac).mp3", "a (Studio Mac 2).mp3"]
        XCTAssertEqual(SyncPlanner.conflictName("a.mp3", macName: "Studio Mac", taken: taken), "a (Studio Mac 3).mp3")
        XCTAssertEqual(SyncPlanner.conflictName("notes", macName: "A/B", taken: []), "notes (A-B)")
    }

    func testDeletionOnTheMac() {
        let actions = plan(local: [entry("a.mp3", "1")], remote: [], remoteTombs: [tomb("a.mp3", "1")], base: ["a.mp3": "1"])
        XCTAssertEqual(actions, [.deleteLocal("a.mp3")])
    }

    func testDeletionOnTheIPhone() {
        let actions = plan(local: [], remote: [entry("a.mp3", "1")], localTombs: [tomb("a.mp3", "1")], base: ["a.mp3": "1"])
        XCTAssertEqual(actions, [.deleteRemote("a.mp3")])
    }

    func testChangeBeatsDeletion() {
        // Changed on the iPhone after the Mac removed it: it goes back to the Mac.
        XCTAssertEqual(plan(local: [entry("a.mp3", "2")], remote: [], remoteTombs: [tomb("a.mp3", "1")], base: ["a.mp3": "1"]), [.upload("a.mp3")])
        XCTAssertEqual(plan(local: [], remote: [entry("a.mp3", "2")], localTombs: [tomb("a.mp3", "1")], base: ["a.mp3": "1"]), [.download("a.mp3")])
    }

    func testNoDeletionWithoutTombstone() {
        // Missing on the Mac but never removed there (its sync state was lost): sent again.
        XCTAssertEqual(plan(local: [entry("a.mp3", "1")], remote: [], base: ["a.mp3": "1"]), [.upload("a.mp3")])
    }

    func testNoDeletionOfAFileThatCameBack() {
        // The same file added again on the iPhone after the Mac removed it, with no sync in between that had it.
        XCTAssertEqual(plan(local: [entry("a.mp3", "1")], remote: [], remoteTombs: [tomb("a.mp3", "1")]), [.upload("a.mp3")])
    }

    func testRemovedOnBothSides() {
        XCTAssertEqual(plan(local: [], remote: [], localTombs: [tomb("a.mp3")], remoteTombs: [tomb("a.mp3")], base: ["a.mp3": "1"]), [])
    }

    func testTombstones() {
        let now = Date(timeIntervalSince1970: 10_000_000)
        let previous = ["a.mp3": entry("a.mp3", "1"), "b.mp3": entry("b.mp3", "2")]
        var tombs = SyncPlanner.tombstones(previous: previous, current: [entry("b.mp3", "2")], tombstones: [:], now: now)
        XCTAssertEqual(tombs["a.mp3"]?.hash, "1")
        XCTAssertNil(tombs["b.mp3"])
        // A file that came back loses its tombstone.
        tombs = SyncPlanner.tombstones(previous: [:], current: [entry("a.mp3", "1")], tombstones: tombs, now: now)
        XCTAssertNil(tombs["a.mp3"])
        // Tombstones go after 30 days.
        let old = ["c.mp3": SyncTombstone(path: "c.mp3", deleted: now.timeIntervalSince1970 - 31 * 24 * 3600, hash: nil)]
        XCTAssertTrue(SyncPlanner.tombstones(previous: [:], current: [], tombstones: old, now: now).isEmpty)
    }

    func testLocalPaths() {
        let root = URL(fileURLWithPath: "/tmp/root")
        XCTAssertEqual(LocalFolder.resolve("Sub/a.mp3", in: root)?.path, "/tmp/root/Sub/a.mp3")
        for path in ["", "/etc/passwd", "../a.mp3", "Sub/../../a.mp3", ".hidden", "Sub//a.mp3"] {
            XCTAssertNil(LocalFolder.resolve(path, in: root), path)
        }
    }
}

@MainActor
final class MacCacheTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("MacCacheTests-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func song(_ name: String, hash: String? = nil) -> Song {
        Song(id: "mac:m:Music/\(name)", source: .mac(macID: "m", songID: "Music/\(name)"), title: name, artist: "A", album: "B", trackNumber: 1,
             discNumber: 1, duration: 10, size: 4, contentHash: hash)
    }

    func testExpiry() {
        let now = Date()
        let fresh = MacCache.Entry(song: "a", mac: "m", file: "a", hash: nil, size: 1, copied: now, used: now.addingTimeInterval(-6 * 24 * 3600))
        let stale = MacCache.Entry(song: "b", mac: "m", file: "b", hash: nil, size: 1, copied: now, used: now.addingTimeInterval(-8 * 24 * 3600))
        var kept = stale
        kept.song = "c"
        kept.kept = true
        XCTAssertEqual(MacCache.expired([fresh, stale, kept], now: now).map(\.song), ["b"])
    }

    func testAddKeepAndSweep() throws {
        let cache = MacCache(cacheRoot: folder.appendingPathComponent("Caches"), keptRoot: folder.appendingPathComponent("Kept"))
        let one = song("one.mp3", hash: "h1"), two = song("two.mp3", hash: "h2")
        for item in [one, two] {
            let file = cache.folder(for: item).appendingPathComponent(item.title)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("song".utf8).write(to: file)
            cache.add(item, at: file, hash: item.contentHash)
        }
        XCTAssertNotNil(cache.file(for: one))
        // A song that changed on the Mac isn't played from the old copy.
        XCTAssertNil(cache.file(for: song("one.mp3", hash: "other")))

        try cache.keep(one)
        XCTAssertTrue(cache.isKept(one))
        XCTAssertTrue(cache.file(for: one)!.path.hasPrefix(folder.appendingPathComponent("Kept").path))

        // A week and a day later, only the kept copy is left.
        XCTAssertEqual(cache.sweep(now: Date().addingTimeInterval(8 * 24 * 3600)), 1)
        XCTAssertNotNil(cache.file(for: one, touch: false))
        XCTAssertNil(cache.file(for: two, touch: false))

        // The index survives a new start.
        let again = MacCache(cacheRoot: folder.appendingPathComponent("Caches"), keptRoot: folder.appendingPathComponent("Kept"))
        XCTAssertTrue(again.isKept(one))
    }

    func testContentHash() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let small = folder.appendingPathComponent("small.bin")
        try Data("abc".utf8).write(to: small)
        // SHA-256 of "3\nabc", first 16 bytes, as the Mac computes it too.
        XCTAssertEqual(ContentHash.of(small), "b00c078ef550998002854805b6d1fac3")
        let big = folder.appendingPathComponent("big.bin")
        var data = Data(repeating: 1, count: 600 * 1024)
        try data.write(to: big)
        let before = ContentHash.of(big)
        // A byte in the middle, outside the two edges that the hash reads, leaves it the same; one at the end doesn't.
        data[300 * 1024] = 2
        try data.write(to: big)
        XCTAssertEqual(ContentHash.of(big), before)
        data[data.count - 1] = 2
        try data.write(to: big)
        XCTAssertNotEqual(ContentHash.of(big), before)
    }
}

final class MacPlaybackTests: XCTestCase {
    func testHeardTime() {
        let at = Date(timeIntervalSince1970: 1000)
        let playing = MacPlayback(song: "s", title: nil, playing: true, position: 10, duration: 100, speed: 0.5, shift: 0, at: at)
        XCTAssertEqual(playing.heard(at: at.addingTimeInterval(2), output: .mac), 11, accuracy: 0.001)
        XCTAssertEqual(playing.heard(at: at.addingTimeInterval(2), output: .iPhone), 11 - MacPlayback.streamDelay * 0.5, accuracy: 0.001)
        var paused = playing
        paused.playing = false
        XCTAssertEqual(paused.heard(at: at.addingTimeInterval(20), output: .iPhone), 10)
        XCTAssertEqual(playing.heard(at: at.addingTimeInterval(1000), output: .mac), 100)
    }
}

@MainActor
final class LibraryOrderTests: XCTestCase {
    private func song(_ title: String, artist: String, album: String, untagged: Bool) -> Song {
        Song(id: "mac:m:\(album)/\(title)", source: .mac(macID: "m", songID: "\(album)/\(title)"), title: title, artist: artist, album: album,
             trackNumber: 0, discNumber: 1, duration: 200, size: 1, untagged: untagged)
    }

    /// Folders of files without tags, often named by a date, come after the artists from tags.
    func testUntaggedFoldersComeLast() {
        let library = Library()
        library.macSongs = [
            song("Take 1", artist: "2026-07-25_15-05-44", album: "2026-07-25_15-05-44", untagged: true),
            song("Lucky", artist: "Jason Mraz", album: "We Sing. We Dance. We Steal Things.", untagged: false),
            song("Say It Ain't So", artist: "Weezer", album: "Weezer", untagged: false),
            song("Demo", artist: "Suno", album: "Suno", untagged: true),
        ]
        XCTAssertEqual(library.artists.map(\.name), ["Jason Mraz", "Weezer", "2026-07-25_15-05-44", "Suno"])
    }

    private func copy(_ title: String, file: String, size: Int64, hash: String?, local: Bool) -> Song {
        let path = "Jason Mraz/We Sing/\(file)"
        return Song(id: local ? "local:\(path)" : "mac:m:Music/\(path)", source: local ? .local(path: path) : .mac(macID: "m", songID: "Music/\(path)"),
                    title: title, artist: "Jason Mraz", album: "We Sing", trackNumber: 0, discNumber: 1, duration: 200, size: size,
                    contentHash: hash, untagged: false)
    }

    /// A song of the Mac's Synced folder that is also in the iPhone's Muskey folder shows once, from the iPhone, matched
    /// by its content hash or, while the Mac hasn't hashed it yet, by its file name and size.
    func testSyncedSongsShowOnce() {
        let library = Library()
        library.localSongs = [
            copy("Lucky", file: "01 Lucky.m4a", size: 100, hash: "aa", local: true),
            copy("Butterfly", file: "02 Butterfly.m4a", size: 200, hash: "bb", local: true),
        ]
        library.macSongs = [
            copy("Lucky", file: "01 Lucky.m4a", size: 100, hash: "aa", local: false),
            copy("Butterfly", file: "02 Butterfly.m4a", size: 200, hash: nil, local: false),
            copy("Only on the Mac", file: "03 Only.m4a", size: 300, hash: "cc", local: false),
            // Same name but other content: a different file.
            copy("Lucky (edit)", file: "01 Lucky.m4a", size: 150, hash: "dd", local: false),
        ]
        let songs = library.artists.flatMap(\.albums).flatMap(\.songs)
        XCTAssertEqual(songs.count, 4)
        XCTAssertEqual(songs.filter(\.isLocal).map(\.title).sorted(), ["Butterfly", "Lucky"])
        XCTAssertEqual(songs.filter { !$0.isLocal }.map(\.title).sorted(), ["Lucky (edit)", "Only on the Mac"])
        XCTAssertEqual(library.search("lucky").count, 2)
        // The Mac's entry still answers by id, for Recents and the Queue.
        XCTAssertNotNil(library.song(id: "mac:m:Music/Jason Mraz/We Sing/01 Lucky.m4a"))
    }
}
