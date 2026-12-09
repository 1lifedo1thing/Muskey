@testable import Muskey
import XCTest

/// The Mac's WebSync, compiled into the tests from the Mac's sources, logs under this subsystem.
let LOG_SUBSYSTEM = "com.lowtechguys.Muskey.tests"

// MARK: Planner

final class SyncGuardTests: XCTestCase {
    private func entry(_ path: String, _ hash: String) -> SyncEntry { SyncEntry(path: path, size: 10, modified: 0, hash: hash) }
    private func tomb(_ path: String, _ hash: String? = nil) -> SyncTombstone { SyncTombstone(path: path, deleted: 1000, hash: hash) }

    private func plan(local: [SyncEntry], remote: [SyncEntry], localTombs: [SyncTombstone] = [], remoteTombs: [SyncTombstone] = [],
                      base: [String: String] = [:], held: [String] = []) -> [SyncAction] {
        SyncPlanner.plan(local: local, remote: remote, localTombstones: localTombs, remoteTombstones: remoteTombs, base: base, macName: "Studio Mac",
                         held: held)
    }

    func testHeldPathsAreLeftAlone() {
        let base = ["Locked/a.mp3": "1", "b.mp3": "2"]
        // The Mac couldn't read a folder: its files aren't listed, and no tombstone comes with them.
        XCTAssertEqual(plan(local: [entry("Locked/a.mp3", "1"), entry("b.mp3", "2")], remote: [entry("b.mp3", "2")], base: base, held: ["Locked"]), [])
        // A held file that the other side removed stays too.
        XCTAssertEqual(plan(local: [entry("Locked/a.mp3", "1")], remote: [], remoteTombs: [tomb("Locked/a.mp3")], base: base, held: ["Locked/a.mp3"]), [])
        XCTAssertTrue(SyncHeld(["A/B"]).holds("A/B/c.mp3"))
        XCTAssertFalse(SyncHeld(["A/B"]).holds("A/Bc.mp3"))
    }

    func testNamesThatDifferOnlyByCase() {
        // Two files on the iPhone are one file on the Mac's disk: neither goes up, so neither replaces the other.
        XCTAssertEqual(plan(local: [entry("song.mp3", "1"), entry("Song.mp3", "2")], remote: []), [])
        // The one that the Mac has under the same name still syncs.
        XCTAssertEqual(plan(local: [entry("song.mp3", "1"), entry("Song.mp3", "2")], remote: [entry("Song.mp3", "3")], base: ["Song.mp3": "3"]),
                       [.upload("Song.mp3")])
        // A rename that changes only the case on one side touches neither file.
        XCTAssertEqual(plan(local: [entry("song.mp3", "1")], remote: [entry("Song.mp3", "1")], remoteTombs: [tomb("song.mp3")], base: ["song.mp3": "1"]), [])
    }

    func testAccentsWrittenTwoWaysAreOneName() {
        let composed = "Caf\u{00E9}.mp3", decomposed = "Cafe\u{0301}.mp3"
        XCTAssertEqual(plan(local: [entry(composed, "1")], remote: [entry(decomposed, "1")]), [])
        XCTAssertEqual(plan(local: [entry(composed, "1")], remote: [entry(decomposed, "2")], base: [decomposed: "1"]), [.download(composed)])
    }

    func testConflictNameAvoidsNamesTakenByCase() {
        XCTAssertEqual(SyncPlanner.conflictName("a.mp3", macName: "Studio Mac", taken: ["A (STUDIO MAC).mp3"]), "a (Studio Mac 2).mp3")
        let actions = plan(local: [entry("a.mp3", "x"), entry("A (studio mac).mp3", "z")], remote: [entry("a.mp3", "y")])
        XCTAssertTrue(actions.contains(.conflict("a.mp3", keptAs: "a (Studio Mac 2).mp3")), "\(actions)")
        // A name that would pass 255 bytes gives up the end of its stem.
        let long = String(repeating: "ş", count: 120) + ".mp3"
        let name = SyncPlanner.conflictName(long, macName: "Studio Mac", taken: [])
        XCTAssertLessThanOrEqual(name.utf8.count, 255)
        XCTAssertTrue(name.hasSuffix(" (Studio Mac).mp3"))
    }

    func testTombstonesSkipHeldFiles() {
        let now = Date(timeIntervalSince1970: 10_000_000)
        let previous = ["Locked/a.mp3": entry("Locked/a.mp3", "1"), "b.mp3": entry("b.mp3", "2")]
        let tombs = SyncPlanner.tombstones(previous: previous, current: [], held: ["Locked"], tombstones: [:], now: now)
        XCTAssertEqual(Set(tombs.keys), ["b.mp3"])
    }

    func testStopsBeforeRemovingEverythingForAnEmptySide() {
        let files = (1 ... 2).map { entry("\($0).mp3", "\($0)") }
        let base = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.hash) })
        // The Mac lists nothing and has tombstones for both files: even two files stop the sync.
        let actions = plan(local: files, remote: [], remoteTombs: files.map { tomb($0.path) }, base: base)
        XCTAssertEqual(actions.count, 2)
        XCTAssertEqual(SyncPlanner.stop(actions, localCount: 2, remoteCount: 0), SyncStop(onIPhone: ["1.mp3", "2.mp3"], onMac: []))
        // The iPhone's folder is empty: the same for the Mac's files.
        let remote = plan(local: [], remote: files, localTombs: files.map { tomb($0.path) }, base: base)
        XCTAssertEqual(SyncPlanner.stop(remote, localCount: 0, remoteCount: 2), SyncStop(onIPhone: [], onMac: ["1.mp3", "2.mp3"]))
    }

    func testStopsBeforeRemovingAShareOfTheFiles() {
        let removals = (1 ... 30).map { SyncAction.deleteLocal("\($0).mp3") }
        XCTAssertNotNil(SyncPlanner.stop(removals, localCount: 100, remoteCount: 70))
        // An album out of a big library goes through.
        XCTAssertNil(SyncPlanner.stop(Array(removals.prefix(12)), localCount: 1000, remoteCount: 988))
        // So do one or two files.
        XCTAssertNil(SyncPlanner.stop(Array(removals.prefix(2)), localCount: 5, remoteCount: 3))
        XCTAssertNotNil(SyncPlanner.stop(Array(removals.prefix(3)), localCount: 5, remoteCount: 2))
        let stop = SyncStop(onIPhone: ["a", "b"], onMac: ["c"])
        XCTAssertTrue(stop.covers(SyncStop(onIPhone: ["a"], onMac: ["c"])))
        XCTAssertFalse(stop.covers(SyncStop(onIPhone: ["a", "d"], onMac: [])))
    }
}

// MARK: The iPhone's folder

final class LocalFolderTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("localfolder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for path in (FileManager.default.subpaths(atPath: root.path) ?? []) { chmod(root.appendingPathComponent(path).path, 0o755) }
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func write(_ path: String, _ text: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    func testScanLeavesOutHiddenTrashAndInbox() throws {
        try write("a.mp3", "a")
        try write(".Trash/old.mp3", "old")
        try write(".muskey-sync-1234", "part")
        try write("Inbox/opened.mp3", "opened")
        let listing = try XCTUnwrap(LocalFolder.scan(root, known: [:]))
        XCTAssertEqual(listing.files.map(\.path), ["a.mp3"])
    }

    func testUnreadableFilesAndFoldersAreHeld() throws {
        try write("a.mp3", "a")
        let locked = try write("Locked/b.mp3", "b")
        try write("c.mp3", "c")
        chmod(root.appendingPathComponent("c.mp3").path, 0)
        chmod(locked.deletingLastPathComponent().path, 0)
        let listing = try XCTUnwrap(LocalFolder.scan(root, known: [:]))
        XCTAssertEqual(listing.files.map(\.path), ["a.mp3"])
        XCTAssertTrue(SyncHeld(listing.held).holds("c.mp3"))
        XCTAssertTrue(SyncHeld(listing.held).holds("Locked/b.mp3"))
    }

    func testAFolderThatIsGoneListsAsNothingRatherThanEmpty() {
        XCTAssertNil(LocalFolder.scan(root.appendingPathComponent("missing"), known: [:]))
    }

    func testAChangeThatKeepsTheSizeAndTheDateIsSeen() throws {
        let file = try write("a.mp3", "aaaa")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let first = try XCTUnwrap(LocalFolder.scan(root, known: [:])).files[0]
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data("bbbb".utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let second = try XCTUnwrap(LocalFolder.scan(root, known: ["a.mp3": first])).files[0]
        XCTAssertEqual(second.size, first.size)
        XCTAssertEqual(second.modified, first.modified)
        XCTAssertNotEqual(second.hash, first.hash)
        // Unchanged, the hash of the last listing is kept.
        XCTAssertEqual(try XCTUnwrap(LocalFolder.scan(root, known: ["a.mp3": second])).files[0], second)
    }

    func testPathsWithLinksNeverResolve() throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Link"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.mp3"), withDestinationURL: outside.appendingPathComponent("x.mp3"))
        XCTAssertNil(LocalFolder.resolve("Link/a.mp3", in: root))
        XCTAssertNil(LocalFolder.resolve("link.mp3", in: root))
        XCTAssertNil(LocalFolder.resolve("a\0.mp3", in: root))
        XCTAssertNil(LocalFolder.resolve(String(repeating: "a", count: 256), in: root))
        XCTAssertNotNil(LocalFolder.resolve("~/a.mp3", in: root))
        XCTAssertEqual(LocalFolder.resolve("~/a.mp3", in: root)?.path, root.appendingPathComponent("~/a.mp3").path)
    }

    func testPlaceChecksTheDownloadAndKeepsTheOldFile() throws {
        let target = try write("a.mp3", "old")
        let bin = root.appendingPathComponent(".Bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let recycle: (URL) throws -> URL? = { url in
            let moved = bin.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: moved)
            return moved
        }
        func download(_ text: String) throws -> URL {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try Data(text.utf8).write(to: url)
            return url
        }
        let new = try download("new!")
        let newHash = try XCTUnwrap(ContentHash.of(new))
        let oldHash = try XCTUnwrap(ContentHash.of(target))
        // Arrived in part.
        XCTAssertThrowsError(try LocalFolder.place(try download("ne"), at: target, size: 4, hash: newHash, modified: 0, replacing: oldHash, recycle: recycle))
        // The file at the target changed since the listing.
        XCTAssertThrowsError(try LocalFolder.place(new, at: target, size: 4, hash: newHash, modified: 0, replacing: "other", recycle: recycle))
        // A file is there that the listing didn't see.
        XCTAssertThrowsError(try LocalFolder.place(new, at: target, size: 4, hash: newHash, modified: 0, replacing: nil, recycle: recycle))
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "old")
        // A folder in its place.
        try write("Folder.mp3/inside.mp3", "inside")
        XCTAssertThrowsError(try LocalFolder.place(new, at: root.appendingPathComponent("Folder.mp3"), size: 4, hash: newHash, modified: 0, replacing: nil,
                                                   recycle: recycle))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Folder.mp3/inside.mp3"), encoding: .utf8), "inside")
        // The right one.
        try LocalFolder.place(new, at: target, size: 4, hash: newHash, modified: 1_000_000, replacing: oldHash, recycle: recycle)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "new!")
        let kept = try FileManager.default.contentsOfDirectory(at: bin, includingPropertiesForKeys: nil).map { try String(contentsOf: $0, encoding: .utf8) }
        XCTAssertEqual(kept, ["old"])
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".muskey-sync") })
    }

    func testTrashIsEmptiedOfItemsOlderThanThirtyDays() throws {
        let trash = root.appendingPathComponent(".Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let song = try write("old.mp3", "old")
        // A song last changed long ago counts from the move into the Trash, not from its own date.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -400 * 24 * 3600)], ofItemAtPath: song.path)
        try FileManager.default.moveItem(at: song, to: trash.appendingPathComponent("old.mp3"))

        XCTAssertEqual(LocalFolder.emptyTrash(trash, now: Date(timeIntervalSinceNow: 29 * 24 * 3600)), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash.appendingPathComponent("old.mp3").path))
        XCTAssertEqual(LocalFolder.emptyTrash(trash, now: Date(timeIntervalSinceNow: 31 * 24 * 3600)), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: trash.appendingPathComponent("old.mp3").path))
        XCTAssertEqual(LocalFolder.emptyTrash(root.appendingPathComponent("no such folder")), 0)
    }

    func testRecycleOnTheIPhoneKeepsTheFile() throws {
        let file = try write("a.mp3", "a")
        // In the app's container the Trash is the Muskey folder's own, which the Files app shows in Recently Deleted.
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let inDocuments = documents.appendingPathComponent("recycle-\(UUID().uuidString).mp3")
        try FileManager.default.moveItem(at: file, to: inDocuments)
        let moved = try XCTUnwrap(try LocalFolder.recycle(inDocuments))
        defer { try? FileManager.default.removeItem(at: moved) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: inDocuments.path))
        XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "a")
        XCTAssertTrue(moved.path.contains("/.Trash/"))
    }
}

// MARK: Both sides

/// The Mac's side of a sync, answered by the Mac's own WebSync on a temporary folder instead of over the network. A
/// test can make any request fail before or after the Mac acts on it, or send half a file.
@MainActor
final class LoopbackRemote: SyncRemote {
    enum Kind { case list, download, upload, delete, move }
    enum Fault { case before, after, truncated }

    var now: () -> Date = { Date() }
    /// Runs before each request, where a test changes the folders as a person would while a sync runs.
    var before: ((Kind) -> Void)?
    var fault: ((Kind) -> Fault?)?
    let uploads: URL

    init(uploads: URL) { self.uploads = uploads }

    private func start(_ kind: Kind) throws -> Fault? {
        before?(kind)
        let fault = fault?(kind)
        if fault == .before { throw URLError(.networkConnectionLost) }
        return fault
    }

    func list() async throws -> MacWire.SyncListing {
        if try start(.list) != nil { throw URLError(.timedOut) }
        let listing = try WebSync.list(now: now())
        return try JSONDecoder().decode(MacWire.SyncListing.self, from: JSONEncoder().encode(listing))
    }

    func download(_ path: String, to destination: URL) async throws {
        let fault = try start(.download)
        guard let url = WebSync.resolve(path), FileManager.default.fileExists(atPath: url.path) else { throw URLError(.fileDoesNotExist) }
        var data = try Data(contentsOf: url)
        // A transfer cut short that the network didn't notice.
        if fault == .truncated { data = data.prefix(data.count / 2) }
        try data.write(to: destination)
        if fault == .after { throw URLError(.networkConnectionLost) }
    }

    func upload(_ path: String, from file: URL, modified: Double, hash: String, replaces: String?) async throws {
        let fault = try start(.upload)
        let folder = uploads.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let body = folder.appendingPathComponent("sync-upload")
        var data = try Data(contentsOf: file)
        if fault == .truncated { data = data.prefix(data.count / 2) }
        try data.write(to: body)
        _ = try WebSync.receive(body, at: path, modified: modified, hash: hash, replaces: replaces)
        if fault == .after { throw URLError(.networkConnectionLost) }
    }

    func delete(_ path: String, hash: String) async throws {
        let fault = try start(.delete)
        try WebSync.delete(path, hash: hash)
        if fault == .after { throw URLError(.networkConnectionLost) }
    }

    func move(_ path: String, to: String, hash: String) async throws {
        let fault = try start(.move)
        _ = try WebSync.move(path, to: to, hash: hash)
        if fault == .after { throw URLError(.networkConnectionLost) }
    }
}

/// An iPhone folder and a Mac folder in a temporary folder, each with a Trash of its own, synced through the Mac's
/// WebSync.
@MainActor
final class SyncWorld {
    let base: URL
    let phone: URL
    var mac: URL
    let phoneTrash: URL
    let macTrash: URL
    var state = SyncState()
    let remote: LoopbackRemote
    var phoneNow = Date(timeIntervalSince1970: 2_000_000_000)

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("syncworld-\(UUID().uuidString)")
        phone = base.appendingPathComponent("iPhone/Muskey")
        mac = base.appendingPathComponent("Mac/Music")
        phoneTrash = base.appendingPathComponent("iPhone Trash")
        macTrash = base.appendingPathComponent("Mac Trash")
        for folder in [phone, mac, phoneTrash, macTrash] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        remote = LoopbackRemote(uploads: base.appendingPathComponent("Uploads"))
        WebSync.testFolder = mac
        WebSync.testStateFile = base.appendingPathComponent("mac-sync.json")
        let macTrash = macTrash
        WebSync.moveToTrash = { url in
            let moved = macTrash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: moved)
            return moved
        }
    }

    func cleanUp() {
        WebSync.testFolder = nil
        WebSync.testStateFile = nil
        try? FileManager.default.removeItem(at: base)
    }

    @discardableResult
    func sync(_ answer: SyncAnswer? = nil) async throws -> SyncReport {
        let trash = phoneTrash
        var state = state
        defer { self.state = state }
        return try await SyncRun.run(root: phone, remote: remote, state: &state, macID: "mac", macName: "Studio Mac", answer: answer, now: phoneNow) { url in
            let moved = trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: moved)
            return moved
        }
    }

    func write(_ side: URL, _ path: String, _ text: String) {
        let url = side.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
    }

    /// The files of a folder by path, without hidden ones unless `hidden`.
    func contents(_ folder: URL, hidden: Bool = false) -> [String: String] {
        var result: [String: String] = [:]
        for path in (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? [] {
            if !hidden, path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
            let url = folder.appendingPathComponent(path)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue,
                  let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8)
            else { continue }
            result[path] = text
        }
        return result
    }
}

@MainActor
final class FolderSyncTests: XCTestCase {
    private var world: SyncWorld!

    override func setUp() async throws {
        world = try SyncWorld()
    }

    override func tearDown() async throws {
        world.cleanUp()
    }

    func testTwoWaySync() async throws {
        world.write(world.phone, "Phone.mp3", "phone")
        world.write(world.mac, "Album/Mac.mp3", "mac")
        let report = try await world.sync()
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(world.contents(world.phone), ["Phone.mp3": "phone", "Album/Mac.mp3": "mac"])
        XCTAssertEqual(world.contents(world.mac), world.contents(world.phone))
        // Changed on one side, then removed on the other.
        world.write(world.mac, "Phone.mp3", "phone 2")
        try await world.sync()
        XCTAssertEqual(world.contents(world.phone)["Phone.mp3"], "phone 2")
        XCTAssertEqual(world.contents(world.phoneTrash).values.sorted(), ["phone"])
        try FileManager.default.removeItem(at: world.phone.appendingPathComponent("Album/Mac.mp3"))
        try await world.sync()
        XCTAssertNil(world.contents(world.mac)["Album/Mac.mp3"])
        XCTAssertEqual(world.contents(world.macTrash).values.sorted(), ["mac"])
    }

    func testAnEmptyMacFolderStopsTheSync() async throws {
        for i in 1 ... 10 { world.write(world.mac, "\(i).mp3", "song \(i)") }
        try await world.sync()
        XCTAssertEqual(world.contents(world.phone).count, 10)
        // The folder is empty, as one whose disk is gone with an empty folder left at its path.
        let away = world.base.appendingPathComponent("Away")
        try FileManager.default.moveItem(at: world.mac, to: away)
        try FileManager.default.createDirectory(at: world.mac, withIntermediateDirectories: true)
        let report = try await world.sync()
        XCTAssertEqual(report.stop?.onIPhone.count, 10)
        XCTAssertTrue(report.actions.isEmpty)
        XCTAssertEqual(world.contents(world.phone).count, 10, "nothing removed on the iPhone")
        XCTAssertEqual(world.contents(world.mac).count, 0, "nothing sent to the empty folder")
        // The disk comes back: the files are there again and the sync goes on.
        try FileManager.default.removeItem(at: world.mac)
        try FileManager.default.moveItem(at: away, to: world.mac)
        let back = try await world.sync()
        XCTAssertNil(back.stop)
        XCTAssertEqual(world.contents(world.phone).count, 10)
    }

    func testRemoveAnswerRemovesAndKeepAnswerCopiesBack() async throws {
        for i in 1 ... 10 { world.write(world.mac, "\(i).mp3", "song \(i)") }
        try await world.sync()
        for i in 1 ... 6 { try FileManager.default.removeItem(at: world.mac.appendingPathComponent("\(i).mp3")) }
        let stopped = try await world.sync()
        let stop = try XCTUnwrap(stopped.stop)
        XCTAssertEqual(stop.onIPhone.count, 6)
        // Keep Files: the iPhone's copies go back to the Mac.
        let kept = try await world.sync(.keep(stop))
        XCTAssertNil(kept.stop)
        XCTAssertEqual(world.contents(world.mac).count, 10)
        XCTAssertEqual(world.contents(world.phone).count, 10)
        // Removed again, and this time Delete Files: the iPhone's copies go to its Trash.
        for i in 1 ... 6 { try FileManager.default.removeItem(at: world.mac.appendingPathComponent("\(i).mp3")) }
        let againReport = try await world.sync()
        let again = try XCTUnwrap(againReport.stop)
        let removed = try await world.sync(.remove(again))
        XCTAssertNil(removed.stop)
        XCTAssertEqual(world.contents(world.phone).count, 4)
        XCTAssertEqual(world.contents(world.phoneTrash).count, 6)
    }

    func testAnAnswerDoesNotCoverOtherFiles() async throws {
        for i in 1 ... 10 { world.write(world.mac, "\(i).mp3", "song \(i)") }
        try await world.sync()
        for i in 1 ... 5 { try FileManager.default.removeItem(at: world.mac.appendingPathComponent("\(i).mp3")) }
        let stopReport = try await world.sync()
        let stop = try XCTUnwrap(stopReport.stop)
        // More files go before the answer comes: the answer covers only the files it was given for.
        for i in 6 ... 8 { try FileManager.default.removeItem(at: world.mac.appendingPathComponent("\(i).mp3")) }
        let report = try await world.sync(.remove(stop))
        XCTAssertEqual(report.stop?.onIPhone.count, 8)
        XCTAssertEqual(world.contents(world.phone).count, 10)
    }

    func testAnEmptiedIPhoneFolderStopsTheSync() async throws {
        for i in 1 ... 10 { world.write(world.phone, "\(i).mp3", "song \(i)") }
        try await world.sync()
        XCTAssertEqual(world.contents(world.mac).count, 10)
        // A restore that brought the state back without the songs.
        for i in 1 ... 10 { try FileManager.default.removeItem(at: world.phone.appendingPathComponent("\(i).mp3")) }
        let report = try await world.sync()
        XCTAssertEqual(report.stop?.onMac.count, 10)
        XCTAssertEqual(world.contents(world.mac).count, 10, "nothing removed on the Mac")
        // Keep Files brings them back.
        let stop = try XCTUnwrap(report.stop)
        try await world.sync(.keep(stop))
        XCTAssertEqual(world.contents(world.phone).count, 10)
    }

    func testAFolderThatCantBeReadChangesNothing() async throws {
        for i in 1 ... 3 { world.write(world.mac, "\(i).mp3", "song \(i)") }
        try await world.sync()
        chmod(world.mac.path, 0)
        defer { chmod(world.mac.path, 0o755) }
        do {
            try await world.sync()
            XCTFail("a sync with an unreadable Mac folder went on")
        } catch {}
        XCTAssertEqual(world.contents(world.phone).count, 3)
        chmod(world.mac.path, 0o755)
        // A subfolder that can't be read is held on the Mac: no tombstones, nothing removed on the iPhone.
        for i in 1 ... 3 { world.write(world.mac, "Locked/\(i).mp3", "locked \(i)") }
        try await world.sync()
        chmod(world.mac.appendingPathComponent("Locked").path, 0)
        defer { chmod(world.mac.appendingPathComponent("Locked").path, 0o755) }
        let report = try await world.sync()
        XCTAssertNil(report.stop)
        XCTAssertTrue(report.actions.isEmpty)
        XCTAssertEqual(world.contents(world.phone).count, 6)
    }

    func testTheIPhoneFolderGoneChangesNothing() async throws {
        world.write(world.mac, "a.mp3", "a")
        try await world.sync()
        try FileManager.default.removeItem(at: world.phone)
        do {
            try await world.sync()
            XCTFail("a sync without the iPhone's folder went on")
        } catch {}
        XCTAssertEqual(world.contents(world.mac), ["a.mp3": "a"])
    }

    func testAnotherFolderWithTheSameNameIsNotTheSameFolder() async throws {
        world.write(world.phone, "a.mp3", "a")
        world.write(world.phone, "b.mp3", "b")
        try await world.sync()
        // The setting points at another folder named Music, with another version of a.mp3.
        let other = world.base.appendingPathComponent("Other/Music")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        world.write(other, "a.mp3", "other a")
        WebSync.testFolder = other
        world.mac = other
        let report = try await world.sync()
        XCTAssertTrue(report.failures.isEmpty)
        // Neither a.mp3 replaces the other: both are kept.
        let phone = world.contents(world.phone)
        XCTAssertEqual(Set(phone.values), ["a", "b", "other a"])
        XCTAssertEqual(world.contents(other), phone)
    }

    func testFilesThatChangeDuringTheSyncAreLeftAlone() async throws {
        world.write(world.phone, "up.mp3", "up")
        world.write(world.mac, "down.mp3", "down")
        try await world.sync()
        world.write(world.phone, "up.mp3", "up 2")
        world.write(world.mac, "down.mp3", "down 2")
        // While the sync runs, the Mac's up.mp3 and the iPhone's down.mp3 change too.
        world.remote.before = { [world] kind in
            guard let world, kind == .upload || kind == .download else { return }
            world.write(world.mac, "up.mp3", "up on the Mac")
            world.write(world.phone, "down.mp3", "down on the iPhone")
        }
        let report = try await world.sync()
        world.remote.before = nil
        XCTAssertEqual(report.failures.count, 2)
        XCTAssertEqual(world.contents(world.mac)["up.mp3"], "up on the Mac")
        XCTAssertEqual(world.contents(world.phone)["down.mp3"], "down on the iPhone")
        // The next sync sees both changes and keeps both copies of each.
        try await world.sync()
        let all = Set(world.contents(world.phone).values)
        XCTAssertTrue(all.isSuperset(of: ["up 2", "up on the Mac", "down 2", "down on the iPhone"]))
        XCTAssertEqual(world.contents(world.mac), world.contents(world.phone))
    }

    func testTruncatedTransfersNeverLandUnderTheRealName() async throws {
        world.write(world.phone, "up.mp3", "a song from the iPhone")
        world.write(world.mac, "down.mp3", "a song from the Mac")
        world.remote.fault = { kind in kind == .upload || kind == .download ? .truncated : nil }
        let report = try await world.sync()
        world.remote.fault = nil
        XCTAssertEqual(report.failures.count, 2)
        XCTAssertNil(world.contents(world.mac)["up.mp3"])
        XCTAssertNil(world.contents(world.phone)["down.mp3"])
        XCTAssertEqual(world.state.bases.values.first?["up.mp3"], nil, "no base for a file that didn't arrive")
        try await world.sync()
        XCTAssertEqual(world.contents(world.mac)["up.mp3"], "a song from the iPhone")
        XCTAssertEqual(world.contents(world.phone)["down.mp3"], "a song from the Mac")
    }

    func testConflictKeepsBothCopies() async throws {
        world.write(world.phone, "a.mp3", "base")
        try await world.sync()
        world.write(world.phone, "a.mp3", "phone")
        world.write(world.mac, "a.mp3", "mac")
        world.write(world.mac, "a (Studio Mac).mp3", "taken")
        try await world.sync()
        XCTAssertEqual(world.contents(world.phone), ["a.mp3": "phone", "a (Studio Mac 2).mp3": "mac", "a (Studio Mac).mp3": "taken"])
        XCTAssertEqual(world.contents(world.mac), world.contents(world.phone))
    }

    func testAccentsWrittenTwoWays() async throws {
        let composed = "\u{015E}tefan Caf\u{00E9} \u{00C4}\u{00D6}\u{00DC}.mp3"
        let decomposed = composed.decomposedStringWithCanonicalMapping
        world.write(world.mac, decomposed, "accents")
        world.write(world.phone, composed, "accents")
        let report = try await world.sync()
        XCTAssertTrue(report.actions.isEmpty)
        world.write(world.phone, composed, "accents 2")
        try await world.sync()
        XCTAssertEqual(world.contents(world.mac).count, 1)
        XCTAssertEqual(world.contents(world.mac).values.first, "accents 2")
        XCTAssertEqual(world.contents(world.macTrash).values.first, "accents")
    }

    // MARK: Random histories

    /// Random histories of edits, removals, renames and additions on both sides, some of them while a sync runs,
    /// with requests that fail before or after the Mac acts, transfers cut short, syncs whose state is lost as in a
    /// crash, and clocks that move apart. After every sync, every content that was ever written is still in one of the
    /// folders or one of the Trashes, and every file holds whole content. Once the changes stop, both folders end up
    /// the same. The `SYNC_SEED` and `SYNC_HISTORIES` variables (passed to xcodebuild as `TEST_RUNNER_SYNC_SEED` and
    /// `TEST_RUNNER_SYNC_HISTORIES`) run other or more histories.
    func testRandomHistoriesNeverLoseAFile() async throws {
        var seed: UInt64 = 0x5EED_0F51C
        if let text = ProcessInfo.processInfo.environment["SYNC_SEED"], let value = UInt64(text) { seed = value }
        let histories = Int(ProcessInfo.processInfo.environment["SYNC_HISTORIES"] ?? "") ?? 60
        for history in 0 ..< histories {
            world.cleanUp()
            world = try SyncWorld()
            var random = HistoryRandom(seed: seed &+ UInt64(history))
            try await runHistory(&random, label: "history \(history) of seed \(seed)")
        }
    }

    private func runHistory(_ random: inout HistoryRandom, label: String) async throws {
        let world = world!
        // The same name with its accent written two ways is one file, as on both devices.
        let names = ["a.mp3", "b.mp3", "c.m4a", "Album/d.m4a", "Album/e.m4a", "Album/Disc 2/f.flac", "Caf\u{00E9}.mp3", "Cafe\u{0301}.mp3",
                     "\u{015E}tefan \u{00C4}\u{00D6}\u{00DC}.mp3", "g.mp3"]
        let bin = world.base.appendingPathComponent("Person's Trash")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let fm = FileManager.default
        var created: Set<String> = []
        var counter = 0
        var macSkew: TimeInterval = 0
        func fresh(_ random: inout HistoryRandom) -> String {
            counter += 1
            // Some contents are long enough that the hash reads only their ends.
            let long = random.next(10) == 0
            return "content \(counter) " + (long ? String(repeating: "x", count: 600 * 1024) + " \(counter)" : "")
        }
        /// A person keeps what they write over in their Trash.
        func keepOld(_ url: URL) {
            if fm.fileExists(atPath: url.path) { try? fm.copyItem(at: url, to: bin.appendingPathComponent(UUID().uuidString)) }
        }
        func put(_ side: URL, _ path: String, _ text: String) {
            let url = side.appendingPathComponent(path)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            keepOld(url)
            if (try? Data(text.utf8).write(to: url)) != nil { created.insert(text) }
        }
        /// A person changes one side: adds, edits (sometimes keeping the size and the date), removes or renames a
        /// file. What they replace or remove goes to their Trash.
        func act(_ random: inout HistoryRandom) {
            let side = random.next(2) == 0 ? world.phone : world.mac
            let present = world.contents(side).keys.sorted()
            switch random.next(4) {
            case 1 where !present.isEmpty:
                let path = present[random.next(present.count)]
                let url = side.appendingPathComponent(path)
                let date = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
                var text = fresh(&random)
                if random.next(3) == 0, let old = world.contents(side)[path], old.utf8.count < 1000 {
                    // A tag editor that keeps the size and the date.
                    text = String(text.prefix(old.utf8.count)).padding(toLength: old.utf8.count, withPad: "#", startingAt: 0)
                }
                keepOld(url)
                guard let handle = try? FileHandle(forWritingTo: url) else { return }
                if (try? handle.truncate(atOffset: 0)) != nil, (try? handle.write(contentsOf: Data(text.utf8))) != nil { created.insert(text) }
                try? handle.close()
                if let date, random.next(2) == 0 { try? fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
            case 2 where !present.isEmpty:
                let url = side.appendingPathComponent(present[random.next(present.count)])
                try? fm.moveItem(at: url, to: bin.appendingPathComponent(UUID().uuidString))
            case 3 where !present.isEmpty:
                let url = side.appendingPathComponent(present[random.next(present.count)])
                let target = side.appendingPathComponent(names[random.next(names.count)])
                try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.moveItem(at: url, to: target)
            default:
                put(side, names[random.next(names.count)], fresh(&random))
            }
        }

        func check(_ step: String) {
            var everywhere: Set<String> = []
            for folder in [world.phone, world.mac] { everywhere.formUnion(world.contents(folder).values) }
            for folder in [world.phoneTrash, world.macTrash, bin] { everywhere.formUnion(world.contents(folder, hidden: true).values) }
            let lost = created.subtracting(everywhere)
            XCTAssertTrue(lost.isEmpty, "\(label), \(step): lost \(lost.map { String($0.prefix(30)) })")
            for folder in [world.phone, world.mac, world.phoneTrash, world.macTrash] {
                for (path, text) in world.contents(folder, hidden: true) where !created.contains(text) {
                    XCTFail("\(label), \(step): \(folder.lastPathComponent)/\(path) holds part of a file: \(text.prefix(30))")
                }
            }
            for folder in [world.phone, world.mac] {
                let leftovers = world.contents(folder, hidden: true).keys.filter { $0.contains(".muskey-sync") }
                XCTAssertTrue(leftovers.isEmpty, "\(label), \(step): left \(leftovers)")
            }
        }

        var answer: SyncAnswer?
        for step in 0 ..< 14 {
            for _ in 0 ..< random.next(4) { act(&random) }
            check("step \(step) before the sync")
            var faults = HistoryRandom(seed: random.nextValue())
            var during = HistoryRandom(seed: random.nextValue())
            let failing = random.next(3) == 0
            world.remote.fault = { _ in
                guard failing else { return nil }
                switch faults.next(8) {
                case 0: return .before
                case 1: return .after
                case 2: return .truncated
                default: return nil
                }
            }
            world.remote.before = { _ in
                if during.next(8) == 0 { act(&during) }
            }
            // Clocks move on, now and then by more than the 30 days that tombstones last, and apart.
            world.phoneNow += TimeInterval(random.next(3 * 24)) * 3600 + (random.next(12) == 0 ? 31 * 24 * 3600 : 0)
            if random.next(6) == 0 { macSkew = TimeInterval(Int(random.next(4 * 24)) - 2 * 24) * 3600 }
            let macNow = world.phoneNow + macSkew
            world.remote.now = { macNow }
            let saved = world.state
            do {
                let report = try await world.sync(answer)
                answer = nil
                if let stop = report.stop { answer = random.next(2) == 0 ? .remove(stop) : .keep(stop) }
            } catch {}
            // A crash before the state was saved.
            if random.next(10) == 0 { world.state = saved }
            world.remote.fault = nil
            world.remote.before = nil
            check("step \(step) after the sync")
        }

        // The changes stop: a few syncs bring both sides to the same files.
        for _ in 0 ..< 6 {
            let report = try await world.sync(answer)
            answer = report.stop.map { .keep($0) }
            if report.actions.isEmpty, report.stop == nil { break }
        }
        check("at the end")
        XCTAssertEqual(world.contents(world.phone), world.contents(world.mac), "\(label): the folders differ at the end")
    }
}

/// A random number generator that gives the same numbers for the same seed, so a failing history can run again.
struct HistoryRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func nextValue() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func next(_ bound: Int) -> Int { Int(nextValue() % UInt64(max(1, bound))) }
}
