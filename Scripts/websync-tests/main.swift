import Darwin
import Foundation

// Checks WebSync, the Mac's side of the folder sync with the iPhone app, on folders made in a temporary folder. What
// would go to the Trash goes to a folder next to them instead. Run with `make sync-test`.

var failures = 0
func check(_ condition: Bool, _ what: String, line: Int = #line) {
    if !condition {
        failures += 1
        print("FAIL line \(line): \(what)")
    }
}

func throwsError(_ body: () throws -> Void) -> Bool {
    do { try body() } catch { return true }
    return false
}

let fm = FileManager.default
let base = fm.temporaryDirectory.appendingPathComponent("websync-\(UUID().uuidString)").resolvingSymlinksInPath()
let synced = base.appendingPathComponent("Synced")
let outside = base.appendingPathComponent("Outside")
let bin = base.appendingPathComponent("Bin")
for folder in [synced, outside, bin] { try! fm.createDirectory(at: folder, withIntermediateDirectories: true) }

WebSync.testFolder = synced
WebSync.testStateFile = base.appendingPathComponent("sync.json")
var trashed: [String] = []
WebSync.moveToTrash = { url in
    let target = bin.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
    try fm.moveItem(at: url, to: target)
    trashed.append(url.lastPathComponent)
    return target
}

@discardableResult
func write(_ path: String, _ text: String, in root: URL = synced) -> URL {
    let url = root.appendingPathComponent(path)
    try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data(text.utf8).write(to: url)
    return url
}

func read(_ path: String) -> String? { (try? Data(contentsOf: synced.appendingPathComponent(path))).flatMap { String(data: $0, encoding: .utf8) } }

/// A file in a folder of its own, as the web server writes an upload.
func upload(_ text: String) -> URL {
    let folder = base.appendingPathComponent("Uploads/\(UUID().uuidString)")
    try! fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("sync-upload")
    try! Data(text.utf8).write(to: url)
    return url
}

func hash(_ text: String) -> String {
    let url = base.appendingPathComponent("hash-\(UUID().uuidString)")
    try! Data(text.utf8).write(to: url)
    defer { try? fm.removeItem(at: url) }
    return ContentHash.of(url)!
}

func listing(now: Date = Date()) -> WebSync.Listing { try! WebSync.list(now: now) }
func files(_ listing: WebSync.Listing) -> [String: String] { Dictionary(uniqueKeysWithValues: listing.files.map { ($0.path, $0.hash) }) }

// MARK: Paths that never resolve

write("Song.mp3", "song")
write("Outside.mp3", "secret", in: outside)
try! fm.createSymbolicLink(at: synced.appendingPathComponent("Link"), withDestinationURL: outside)
try! fm.createSymbolicLink(at: synced.appendingPathComponent("link.mp3"), withDestinationURL: outside.appendingPathComponent("Outside.mp3"))
for path in [
    "", "/etc/passwd", "../Outside/Outside.mp3", "Sub/../../Outside/Outside.mp3", "./Song.mp3", "Sub//Song.mp3", ".hidden.mp3",
    "Sub/.hidden/a.mp3", "Link/Outside.mp3", "Link/New.mp3", "link.mp3", "Song.mp3\0.m4a", String(repeating: "a", count: 256) + ".mp3",
    String(repeating: "a/", count: 600) + "b.mp3",
] {
    check(WebSync.resolve(path) == nil, "refuses \(path.debugDescription.prefix(60))")
}
check(WebSync.resolve("Song.mp3")?.path == synced.appendingPathComponent("Song.mp3").path, "resolves a file")
check(WebSync.resolve("New/Folder/a.mp3") != nil, "resolves a path whose folders don't exist yet")
check(WebSync.resolve("~/a.mp3")?.path == synced.appendingPathComponent("~/a.mp3").path, "keeps ~ as a name inside the folder")
check(WebSync.resolve("A:B.mp3") != nil, "a colon is a name")
check(throwsError { _ = try WebSync.receive(upload("x"), at: "Link/New.mp3", modified: nil, hash: hash("x"), replaces: "none") },
      "never writes through a link")
check(!fm.fileExists(atPath: outside.appendingPathComponent("New.mp3").path), "nothing written outside")
try! fm.removeItem(at: synced.appendingPathComponent("Link"))
try! fm.removeItem(at: synced.appendingPathComponent("link.mp3"))

// MARK: Listing

var first = listing()
check(files(first) == ["Song.mp3": hash("song")], "lists the file with its hash")
check(!first.id.isEmpty, "names the folder with an id")
check(listing().id == first.id, "keeps the id of a folder")

write("Album/1 One.mp3", "one")
write("Album/2 Two.mp3", "two")
write(".DS_Store", "hidden")
first = listing()
check(Set(files(first).keys) == ["Song.mp3", "Album/1 One.mp3", "Album/2 Two.mp3"], "lists files in folders, not hidden ones")
try! fm.removeItem(at: synced.appendingPathComponent("Album/2 Two.mp3"))
var next = listing()
check(next.tombstones.map(\.path) == ["Album/2 Two.mp3"], "a removed file gets a tombstone")
check(next.tombstones.first?.hash == hash("two"), "the tombstone keeps the hash of the removed file")
check(listing(now: Date().addingTimeInterval(31 * 24 * 3600)).tombstones.isEmpty, "tombstones go after 30 days")

// A folder inside that can't be read: its files are held, never tombstoned.
write("Locked/a.mp3", "a")
write("Locked/b.mp3", "b")
_ = listing()
chmod(synced.appendingPathComponent("Locked").path, 0)
next = listing()
check(next.tombstones.isEmpty, "an unreadable folder gives no tombstones")
check(next.held.contains("Locked"), "an unreadable folder is held")
check(files(next)["Locked/a.mp3"] == nil, "files of an unreadable folder aren't listed")
chmod(synced.appendingPathComponent("Locked").path, 0o755)
next = listing()
check(files(next)["Locked/a.mp3"] == hash("a") && next.tombstones.isEmpty, "the folder lists again once readable")

// A file that can't be read is held.
chmod(synced.appendingPathComponent("Locked/b.mp3").path, 0)
next = listing()
check(next.held == ["Locked/b.mp3"] && next.tombstones.isEmpty, "an unreadable file is held, not tombstoned")
chmod(synced.appendingPathComponent("Locked/b.mp3").path, 0o644)

// A file that Finder is still copying is held.
let copying = write("Copying.mp3", "part")
try! fm.setAttributes([.creationDate: WebSync.busyDate], ofItemAtPath: copying.path)
next = listing()
check(next.held.contains("Copying.mp3") && files(next)["Copying.mp3"] == nil, "a file that Finder copies is held")
try! fm.setAttributes([.creationDate: Date()], ofItemAtPath: copying.path)
check(files(listing())["Copying.mp3"] == hash("part"), "listed once the copy ends")

// The whole folder unreadable or gone: the listing fails instead of reading every file as removed.
chmod(synced.path, 0)
check(throwsError { _ = try WebSync.list() }, "an unreadable folder fails to list")
chmod(synced.path, 0o755)
let moved = base.appendingPathComponent("Unplugged")
try! fm.moveItem(at: synced, to: moved)
check(throwsError { _ = try WebSync.list() }, "a folder that isn't there fails to list")
try! fm.moveItem(at: moved, to: synced)
check(listing().tombstones.isEmpty, "no tombstones after the folder came back")

// A file changed by a tag editor that keeps the date and the size: the hash still changes.
let tagged = synced.appendingPathComponent("Song.mp3")
let date = (try! fm.attributesOfItem(atPath: tagged.path))[.modificationDate] as! Date
_ = listing()
try! Data("SONG".utf8).write(to: tagged)
try! fm.setAttributes([.modificationDate: date], ofItemAtPath: tagged.path)
check(files(listing())["Song.mp3"] == hash("SONG"), "a change that keeps the size and the date is seen")

// MARK: Receive

trashed = []
_ = listing()
// Replaces nothing, but a file is there now.
check(throwsError { _ = try WebSync.receive(upload("new"), at: "Song.mp3", modified: nil, hash: hash("new"), replaces: "none") },
      "refuses to write over a file that the iPhone didn't see")
check(read("Song.mp3") == "SONG" && trashed.isEmpty, "the file stays as it was")
// Replaces a file that changed after the listing.
check(throwsError { _ = try WebSync.receive(upload("new"), at: "Song.mp3", modified: nil, hash: hash("new"), replaces: hash("song")) },
      "refuses to write over a file that changed")
check(read("Song.mp3") == "SONG", "the changed file stays")
// Arrived in part.
check(throwsError { _ = try WebSync.receive(upload("ne"), at: "Song.mp3", modified: nil, hash: hash("new"), replaces: hash("SONG")) },
      "refuses a file that didn't arrive whole")
check(read("Song.mp3") == "SONG", "the file stays after a partial upload")
// The right one.
var received = try! WebSync.receive(upload("new"), at: "Song.mp3", modified: 1_000_000, hash: hash("new"), replaces: hash("SONG"))
check(read("Song.mp3") == "new" && received.hash == hash("new"), "writes the new file")
check(trashed == ["Song.mp3"], "the replaced file goes to the Trash")
check((try? fm.contentsOfDirectory(atPath: bin.path))?.contains { (try? String(contentsOf: bin.appendingPathComponent($0), encoding: .utf8)) == "SONG" } == true,
      "the Trash holds the old content")
check(abs(((try! fm.attributesOfItem(atPath: tagged.path))[.modificationDate] as! Date).timeIntervalSince1970 - 1_000_000) < 1, "keeps the date sent")
check((try! fm.contentsOfDirectory(atPath: synced.path)).allSatisfy { !$0.hasPrefix(".muskey-sync") }, "no hidden file left behind")
// A new file.
received = try! WebSync.receive(upload("fresh"), at: "New/Fresh.mp3", modified: nil, hash: hash("fresh"), replaces: "none")
check(read("New/Fresh.mp3") == "fresh", "writes a new file in a new folder")
// A folder where the file would go is never replaced.
write("Folder.mp3/inside.mp3", "inside")
for replaces in ["none", hash("x"), nil] as [String?] {
    check(throwsError { _ = try WebSync.receive(upload("x"), at: "Folder.mp3", modified: nil, hash: hash("x"), replaces: replaces) },
          "never writes over a folder (\(replaces ?? "nil"))")
}
check(read("Folder.mp3/inside.mp3") == "inside", "the folder keeps its files")
// From an iPhone app made before the checks: written whole, the old file in the Trash.
trashed = []
received = try! WebSync.receive(upload("legacy"), at: "New/Fresh.mp3", modified: nil)
check(read("New/Fresh.mp3") == "legacy" && trashed == ["Fresh.mp3"], "an old iPhone app's upload still keeps the old file in the Trash")

// Names that differ by case, or by how an accent is written, are one file on a Mac disk.
let caseInsensitive = fm.fileExists(atPath: synced.appendingPathComponent("SONG.MP3").path)
if caseInsensitive {
    check(throwsError { _ = try WebSync.receive(upload("other"), at: "song.mp3", modified: nil, hash: hash("other"), replaces: "none") },
          "refuses a name that differs only by case")
    check(read("Song.mp3") == "new", "the file with the other case stays")
}
let composed = "Caf\u{00E9} \u{015E}tefan \u{00C4}\u{00D6}\u{00DC}.mp3"
let decomposed = composed.decomposedStringWithCanonicalMapping
check(composed.unicodeScalars.count != decomposed.unicodeScalars.count, "the two forms differ")
try! Data("accent".utf8).write(to: URL(fileURLWithPath: synced.path + "/" + decomposed))
let accents = listing()
check(accents.files.filter { $0.path == composed }.count == 1, "one file for both forms of a name")
check(throwsError { _ = try WebSync.receive(upload("other"), at: composed, modified: nil, hash: hash("other"), replaces: "none") },
      "refuses the composed form of a name that is there decomposed")
check(read(decomposed) == "accent", "the decomposed file stays")
_ = try! WebSync.receive(upload("accent 2"), at: composed, modified: nil, hash: hash("accent 2"), replaces: hash("accent"))
check(read(decomposed) == "accent 2", "replaces it by its composed name with the right hash")
check((try! fm.contentsOfDirectory(atPath: synced.path)).filter { $0.precomposedStringWithCanonicalMapping == composed }.count == 1, "still one file")

// MARK: Delete

trashed = []
check(throwsError { try WebSync.delete("New/Fresh.mp3", hash: hash("fresh")) }, "refuses to remove a file that changed")
check(read("New/Fresh.mp3") == "legacy" && trashed.isEmpty, "the changed file stays")
try! WebSync.delete("New/Fresh.mp3", hash: hash("legacy"))
check(read("New/Fresh.mp3") == nil && trashed == ["Fresh.mp3"], "removes to the Trash")
check(listing().tombstones.contains { $0.path == "New/Fresh.mp3" }, "keeps the tombstone")
check(throwsError { try WebSync.delete("Folder.mp3") }, "never removes a folder")
check(read("Folder.mp3/inside.mp3") == "inside", "the folder stays")
try! WebSync.delete("Gone.mp3", hash: hash("x"))
check(listing().tombstones.contains { $0.path == "Gone.mp3" }, "a file that is gone already gets its tombstone")

// MARK: Move

write("Both.mp3", "mac")
write("Both (Studio Mac).mp3", "taken")
check(throwsError { _ = try WebSync.move("Both.mp3", to: "Both (Studio Mac).mp3", hash: hash("mac")) }, "never moves over a file")
if caseInsensitive {
    check(throwsError { _ = try WebSync.move("Both.mp3", to: "BOTH (STUDIO MAC).mp3", hash: hash("mac")) }, "never moves over a name that differs by case")
}
check(throwsError { _ = try WebSync.move("Both.mp3", to: "Both (Studio Mac 2).mp3", hash: hash("other")) }, "refuses to move a file that changed")
check(throwsError { _ = try WebSync.move("Nothing.mp3", to: "Nothing (Studio Mac).mp3", hash: hash("x")) }, "refuses to move what isn't there")
_ = try! WebSync.move("Both.mp3", to: "Both (Studio Mac 2).mp3", hash: hash("mac"))
check(read("Both.mp3") == nil && read("Both (Studio Mac 2).mp3") == "mac" && read("Both (Studio Mac).mp3") == "taken", "moves to the free name")

// MARK: State

check(fm.fileExists(atPath: base.appendingPathComponent("sync.json").path), "the state is saved")
let id = listing().id
let other = base.appendingPathComponent("Other")
try! fm.createDirectory(at: other, withIntermediateDirectories: true)
WebSync.testFolder = other
let otherListing = listing()
check(otherListing.id != id && otherListing.tombstones.isEmpty, "another folder gets its own id and no tombstones")

let left = (try? fm.subpathsOfDirectory(atPath: base.path)) ?? []
check(!left.contains { $0.contains(".muskey-sync") }, "no hidden file left anywhere")

// Folders that a check left unreadable are made readable again, so the whole temporary folder goes.
chmod(synced.path, 0o755)
try? fm.removeItem(at: base)
if failures == 0 { print("websync: all checks passed") }
exit(failures == 0 ? 0 : 1)
