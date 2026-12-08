@testable import Muskey
import XCTest

@MainActor
final class TranscribeTests: XCTestCase {
    func testSkipButtonsAreRemembered() {
        let suite = "skip-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(AppSettings(defaults: defaults).skipButtons, .seconds)
        AppSettings(defaults: defaults).skipButtons = .songs
        XCTAssertEqual(AppSettings(defaults: defaults).skipButtons, .songs)
    }

    func testFailuresKeepTheirReason() {
        XCTAssertEqual(TranscribeButton.failure(for: NotesError.modelMissing), .modelMissing)
        XCTAssertEqual(TranscribeButton.failure(for: NotesError.notSeparated), .notSeparated)
        XCTAssertEqual(TranscribeButton.failure(for: TranscriptionError(message: "The song can't be decoded.")), .other("The song can't be decoded"))
        XCTAssertEqual(TranscribeFailure.modelMissing.action, "Download")
        XCTAssertNil(TranscribeFailure.notCopied.action)
        XCTAssertEqual(TranscribeFailure.other("Dettato returned no maps").text, "Dettato returned no maps")
    }

    /// A Mac's song without a file on the iPhone: Retry after a Mac failed, the wait for the copy when no Mac took it.
    func testFailuresWithoutAFile() {
        XCTAssertEqual(TranscribeButton.failureWithoutFile(macFailed: true), .other("Transcribe failed"))
        XCTAssertEqual(TranscribeButton.failureWithoutFile(macFailed: true).action, "Retry")
        XCTAssertEqual(TranscribeButton.failureWithoutFile(macFailed: false), .notCopied)
    }

    /// A loop is heard from stems that are still being separated once its part is there; the whole song needs them all.
    func testStemsOfALoopAreFoundBeforeTheWholeSong() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "stems-part-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let song = folder.appending(path: "song.m4a"), partial = folder.appending(path: "song.stems.partial")
        try Data("not audio".utf8).write(to: song)
        try Data("MSKSTEMS".utf8).write(to: partial)
        let find = StemsLookup.find, findPart = StemsLookup.findPart
        defer { StemsLookup.find = find; StemsLookup.findPart = findPart }
        StemsLookup.find = { _ in nil }
        // Separated from 0 s to 30 s.
        StemsLookup.findPart = { _, from, to in from >= 0 && to <= Int(30 * StemsFile.rate) ? partial : nil }

        XCTAssertNil(StemsLookup.file(for: song))
        XCTAssertEqual(StemsLookup.file(for: song, covering: 8 ... 24), partial)
        XCTAssertNil(StemsLookup.file(for: song, covering: 20 ... 40))
    }
}
