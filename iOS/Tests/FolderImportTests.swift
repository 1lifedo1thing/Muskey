@testable import Muskey
import XCTest

/// Choose Folder in Setup: which files are copied, where they go, and that a second copy adds nothing.
final class FolderImportTests: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("folder-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    private func write(_ path: String, _ text: String = "song") throws {
        let url = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func files(in folder: URL) -> [String] {
        let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return all.filter { !$0.hasDirectoryPath }
            .map { String($0.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count + 1)) }
            .sorted()
    }

    func testCopiesSongsWithTheirFolders() throws {
        try write("Picked/One.mp3")
        try write("Picked/Album/Two.M4A")
        try write("Picked/notes.txt")
        try write("Picked/.Hidden.mp3")
        let root = base.appendingPathComponent("Muskey")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var last: FolderImport.Progress?
        let count = try FolderImport.copy(base.appendingPathComponent("Picked"), into: root) { last = $0 }
        XCTAssertEqual(count, 2)
        XCTAssertEqual(last, FolderImport.Progress(done: 2, total: 2))
        XCTAssertEqual(files(in: root), ["Picked/Album/Two.M4A", "Picked/One.mp3"])

        // The same songs again are found by their content, and nothing is copied twice.
        XCTAssertEqual(try FolderImport.copy(base.appendingPathComponent("Picked"), into: root), 2)
        XCTAssertEqual(files(in: root), ["Picked/Album/Two.M4A", "Picked/One.mp3"])

        // Another song of the same name takes the next free name, and the first one stays.
        try write("Picked/One.mp3", "another take")
        _ = try FolderImport.copy(base.appendingPathComponent("Picked"), into: root)
        XCTAssertEqual(files(in: root).count, 3)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Picked/One.mp3"), encoding: .utf8), "song")
    }

    func testFolderWithoutSongs() throws {
        try write("Empty/readme.txt")
        let root = base.appendingPathComponent("Muskey")
        XCTAssertThrowsError(try FolderImport.copy(base.appendingPathComponent("Empty"), into: root)) { error in
            XCTAssertEqual(error as? FolderImport.Failure, .noSongs("Empty"))
        }
    }

    func testFolderInsideTheMuskeyFolderIsOnlyCounted() throws {
        try write("Muskey/Inside/One.mp3")
        let root = base.appendingPathComponent("Muskey")
        XCTAssertEqual(try FolderImport.copy(root.appendingPathComponent("Inside"), into: root), 1)
        XCTAssertEqual(files(in: root), ["Inside/One.mp3"])
    }
}
