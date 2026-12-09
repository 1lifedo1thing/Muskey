import Foundation

// Checks WebTrash, which moves songs to the Trash for the iPhone app, on folders made in a temporary folder. The moves
// go to a folder next to them instead of the Trash. Run with `make trash-test`.

var failures = 0
func check(_ condition: Bool, _ what: String, line: Int = #line) {
    if !condition {
        failures += 1
        print("FAIL line \(line): \(what)")
    }
}

let fm = FileManager.default
let base = fm.temporaryDirectory.appendingPathComponent("webtrash-\(UUID().uuidString)").path

func file(_ path: String) {
    let full = base + "/" + path
    try! fm.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    fm.createFile(atPath: full, contents: Data("x".utf8))
}

func exists(_ path: String) -> Bool { fm.fileExists(atPath: base + "/" + path) }

file("Music/Ada Vale/Low Tide/1 Paper Lanterns.m4a")
file("Music/Ada Vale/Low Tide/2 Northbound.m4a")
file("Music/Ada Vale/Low Tide/.DS_Store")
file("Music/Ada Vale/Other/3 Kept.m4a")
file("Music/Single.mp3")
file("Music/notes.txt")
file("Music/.hidden/4 Hidden.m4a")
file("Outside/secret.m4a")
file("Outside/Folder/inner.m4a")
file("Synced/Ada Vale/5 Synced.flac")
try! fm.createSymbolicLink(atPath: base + "/Music/Link", withDestinationPath: base + "/Outside/Folder")
try! fm.createSymbolicLink(atPath: base + "/Music/link.m4a", withDestinationPath: base + "/Outside/secret.m4a")
// A root reached through a link, as a folder picked through a link in Settings > Remote.
try! fm.createSymbolicLink(atPath: base + "/Linked Synced", withDestinationPath: base + "/Synced")

let roots = [
    WebTrash.Root(name: "Music", path: WebTrash.real(base + "/Music")),
    WebTrash.Root(name: "Music 2", path: WebTrash.real(base + "/Linked Synced")),
]
let extensions: Set = ["m4a", "mp3", "flac"]

// MARK: Paths that never resolve

for path in [
    "", "/etc/passwd", "Music", "Music/", "Music//Single.mp3", "../Outside/secret.m4a", "Music/../Outside/secret.m4a",
    "Music/./Single.mp3", "Music/.hidden/4 Hidden.m4a", "Music/notes.txt", "Music/Link/inner.m4a", "Other/x.m4a",
    "Music/Single.mp3\0.m4a", "Music/" + String(repeating: "a", count: 256) + ".m4a",
] {
    check(WebTrash.resolve(path, in: roots, extensions: extensions) == nil, "refuses \(path.debugDescription)")
}
check(WebTrash.resolve("Music/Single.mp3", in: roots, extensions: extensions)?.path == roots[0].path + "/Single.mp3", "resolves a song")
check(WebTrash.resolve("Music 2/Ada Vale/5 Synced.flac", in: roots, extensions: extensions)?.path == roots[1].path + "/Ada Vale/5 Synced.flac",
      "resolves a song of a root reached through a link")
check(WebTrash.resolve("Music/New/Gone.m4a", in: roots, extensions: extensions) != nil, "resolves a path whose folder doesn't exist")

// MARK: Trash

let bin = base + "/Bin"
try! fm.createDirectory(atPath: bin, withIntermediateDirectories: true)
var movedURLs: [String] = []
func move(_ url: URL) throws {
    movedURLs.append(url.path)
    try fm.moveItem(atPath: url.path, toPath: bin + "/\(movedURLs.count)-" + url.lastPathComponent)
}

let result = WebTrash.trash([
    "Music/Ada Vale/Low Tide/1 Paper Lanterns.m4a",
    "Music/Ada Vale/Low Tide/2 Northbound.m4a",
    "Music/Ada Vale/Low Tide/2 Northbound.m4a",
    "Music/Single.mp3",
    "Music/Gone.m4a",
    "Music/link.m4a",
    "Music/Link/inner.m4a",
    "Music/notes.txt",
    "Music/../Outside/secret.m4a",
    "Music 2/Ada Vale/5 Synced.flac",
], in: roots, extensions: extensions, move: move)

check(result.moved == ["Music/Ada Vale/Low Tide/1 Paper Lanterns.m4a", "Music/Ada Vale/Low Tide/2 Northbound.m4a", "Music/Single.mp3",
                       "Music 2/Ada Vale/5 Synced.flac"], "moved \(result.moved)")
check(result.missing == ["Music/Gone.m4a"], "missing \(result.missing)")
check(result.refused == ["Music/link.m4a", "Music/Link/inner.m4a", "Music/notes.txt", "Music/../Outside/secret.m4a"], "refused \(result.refused)")
check(exists("Outside/secret.m4a") && exists("Outside/Folder/inner.m4a"), "the files outside stay")
check(fm.fileExists(atPath: base + "/Music/link.m4a"), "the link stays")
check(exists("Music/notes.txt"), "the text file stays")
check(!exists("Music/Ada Vale/Low Tide"), "the album's folder, with only .DS_Store left, moves")
check(exists("Music/Ada Vale/Other/3 Kept.m4a"), "the artist's other album stays")
check(exists("Music/Ada Vale"), "the artist's folder, which still holds an album, stays")
check(!exists("Synced/Ada Vale"), "the emptied folder of the linked root moves")
check(exists("Music") && exists("Synced"), "the roots stay")

// A move that fails is refused, and its folder stays.
file("Music/Locked/6 Locked.m4a")
let locked = WebTrash.trash(["Music/Locked/6 Locked.m4a"], in: roots, extensions: extensions) { _ in
    throw CocoaError(.fileWriteNoPermission)
}
check(locked.refused == ["Music/Locked/6 Locked.m4a"] && locked.moved.isEmpty, "a failed move is refused")
check(exists("Music/Locked/6 Locked.m4a"), "a failed move leaves the file")

// The request's limit.
let many = (0 ..< WebTrash.limit + 5).map { "Music/Many/\($0).m4a" }
let capped = WebTrash.trash(many, in: roots, extensions: extensions, move: move)
check(capped.missing.count == WebTrash.limit, "at most \(WebTrash.limit) paths, got \(capped.missing.count)")

try? fm.removeItem(atPath: base)
print(failures == 0 ? "WebTrash: all checks passed" : "WebTrash: \(failures) checks failed")
exit(failures == 0 ? 0 : 1)
