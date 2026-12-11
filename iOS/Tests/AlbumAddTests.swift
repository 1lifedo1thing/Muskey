@testable import Muskey
import XCTest

/// The songs of Add Album: their states and progress, slow songs, a stop, and going on from where an add stopped.
final class AlbumAddTests: XCTestCase {
    private let songs: [(title: String, link: String?)] = [
        ("Slow Signal", "https://www.youtube.com/watch?v=a"), ("Tail Lights", "https://www.youtube.com/watch?v=b"),
        ("Midnight Static", "https://www.youtube.com/watch?v=c"), ("Motorway Hymn", "https://www.youtube.com/watch?v=d"),
    ]

    private func status() -> AlbumStatus {
        AlbumStatus(id: "x", link: "https://www.youtube.com/playlist?list=PLx", title: "Night Drive", synced: true, folder: "Coastal Radio/Night Drive")
    }

    func testCountsAndProgressComeFromTheSongs() {
        var status = status()
        status.list(songs, skipped: [1])
        XCTAssertEqual(status.total, 4)
        XCTAssertEqual(status.skipped, 1)
        XCTAssertEqual(status.completed, 1)
        XCTAssertEqual(status.remaining, [0, 2, 3])

        status.downloading(0, part: 0.5)
        XCTAssertEqual(status.tracks?[0].state, .downloading)
        XCTAssertEqual(status.progress ?? 0, 1.5 / 4, accuracy: 0.0001)

        status.finished(0, file: "Coastal Radio/Night Drive/01 Slow Signal.m4a")
        status.failed(2)
        XCTAssertEqual(status.added, 1)
        XCTAssertEqual(status.failed, 1)
        XCTAssertEqual(status.completed, 3)
        XCTAssertEqual(status.failedSongs, ["Midnight Static"])
        XCTAssertEqual(status.tracks?[0].file, "Coastal Radio/Night Drive/01 Slow Signal.m4a")
        XCTAssertNil(status.tracks?[0].progress)
        // A failed song is tried again by the next add, and a song that is done or in the library is not.
        XCTAssertEqual(status.remaining, [2, 3])
    }

    func testASongWithoutProgressForTwentySecondsIsSlow() {
        var status = status()
        status.list(songs)
        let start = Date(timeIntervalSince1970: 1000)
        status.downloading(1, part: 0.2, at: start)
        XCTAssertNil(status.marked(at: start.addingTimeInterval(10)).tracks?[1].slow)
        XCTAssertEqual(status.marked(at: start.addingTimeInterval(21)).tracks?[1].slow, true)
        // The same part again isn't progress, and a larger one is.
        status.downloading(1, part: 0.2, at: start.addingTimeInterval(22))
        XCTAssertEqual(status.marked(at: start.addingTimeInterval(23)).tracks?[1].slow, true)
        status.downloading(1, part: 0.3, at: start.addingTimeInterval(24))
        XCTAssertNil(status.marked(at: start.addingTimeInterval(30)).tracks?[1].slow)
        // A song that waits is never slow.
        XCTAssertNil(status.marked(at: start.addingTimeInterval(100)).tracks?[2].slow)
    }

    func testAStopKeepsThePartOfTheSongThatDownloaded() {
        var status = status()
        status.list(songs)
        status.finished(0, file: "a.m4a")
        status.downloading(1, part: 0.42)
        status.stop()
        XCTAssertEqual(status.stopped, true)
        XCTAssertTrue(status.done)
        XCTAssertEqual(status.tracks?[1].state, .waiting)
        XCTAssertEqual(status.tracks?[1].progress ?? 0, 0.42, accuracy: 0.0001)
        XCTAssertEqual(status.completed, 1)
        XCTAssertEqual(status.remaining, [1, 2, 3])

        // Nothing kept on disk: the song waits from the start.
        var other = self.status()
        other.list(songs)
        other.downloading(1, part: 0.42)
        other.stop(kept: [1: 0])
        XCTAssertNil(other.tracks?[1].progress)
    }

    func testAnAddGoesOnFromWhereTheLastOneStopped() {
        var previous = status()
        previous.list(songs)
        previous.finished(0, file: "Coastal Radio/Night Drive/01 Slow Signal.m4a")
        previous.downloading(1, part: 0.42)
        previous.stop()

        let places = songs.indices.map { "Coastal Radio/Night Drive/0\($0 + 1) \(songs[$0].title).m4a" }
        // The first song was written by that add, the third one is in the library from before, and the second one
        // has a part kept on disk.
        var next = status()
        next.start(songs, places: places, previous: previous, written: { $0 == places[0] || $0 == places[2] }, known: { _ in false },
                   kept: { $0 == 1 ? 0.45 : nil })
        XCTAssertEqual(next.tracks?.map(\.state), [.done, .waiting, .skipped, .waiting])
        XCTAssertEqual(next.tracks?[0].file, places[0])
        XCTAssertEqual(next.tracks?[1].progress ?? 0, 0.45, accuracy: 0.0001)
        XCTAssertNil(next.tracks?[3].progress)
        XCTAssertEqual(next.completed, 2)
        XCTAssertEqual(next.remaining, [1, 3])

        // Without an earlier add, a song whose file is there is in the library.
        var fresh = status()
        fresh.start(songs, places: places, previous: nil, written: { $0 == places[0] }, known: { $0 == 3 }, kept: { _ in nil })
        XCTAssertEqual(fresh.tracks?.map(\.state), [.skipped, .waiting, .waiting, .skipped])
    }

    func testARowFindsItsSongByLinkOrByPlace() {
        var status = status()
        status.list([("Slow Signal", "https://www.youtube.com/watch?v=found"), ("Tail Lights", nil)])
        XCTAssertEqual(status.track(for: "https://www.youtube.com/watch?v=found", at: 1, title: "Anything")?.title, "Slow Signal")
        // A Spotify song downloads from a page that a search found, so its row matches by place and title.
        XCTAssertEqual(status.track(for: "https://open.spotify.com/track/1", at: 1, title: "Tail Lights - 2011 Remaster")?.title, "Tail Lights")
        XCTAssertNil(status.track(for: "https://open.spotify.com/track/1", at: 1, title: "Another Song"))
        XCTAssertNil(status.track(for: "https://open.spotify.com/track/1", at: 5, title: "Tail Lights"))
    }

    func testAStatusFromAnOlderMacHasNoSongs() throws {
        let json = #"{"id":"ab","link":"https://x","done":false,"completed":2,"total":5,"added":2,"skipped":0,"failed":0,"synced":true}"#
        let status = try JSONDecoder().decode(AlbumStatus.self, from: Data(json.utf8))
        XCTAssertNil(status.tracks)
        XCTAssertNil(status.stopped)
        XCTAssertEqual(status.completed, 2)
        XCTAssertEqual(status.remaining, [])
    }

    func testAnAddStopsOnALostNetworkAFullDiskOrAStop() {
        XCTAssertEqual(PhoneLinks.stopReason(URLError(.notConnectedToInternet)), "the network went away")
        XCTAssertEqual(PhoneLinks.stopReason(URLError(.networkConnectionLost)), "the network went away")
        XCTAssertEqual(PhoneLinks.stopReason(YTDLP.Failure.network("offline")), "the network went away")
        XCTAssertEqual(PhoneLinks.stopReason(CancellationError()), "it was stopped")
        XCTAssertEqual(PhoneLinks.stopReason(URLError(.cancelled)), "it was stopped")
        XCTAssertEqual(PhoneLinks.stopReason(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))), "the disk is full")
        XCTAssertEqual(PhoneLinks.stopReason(CocoaError(.fileWriteOutOfSpace)), "the disk is full")
        // A song that fails on its own is counted as failed, and the add goes on.
        XCTAssertNil(PhoneLinks.stopReason(YTDLP.Failure.unsupported("no audio")))
        XCTAssertNil(PhoneLinks.stopReason(LinkFetch.Failure.status(403)))
        XCTAssertNil(PhoneLinks.stopReason(URLError(.badServerResponse)))
    }

    func testAPartOfASongIsKeptOnlyForTheSameFile() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "kept-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "audio.m4a")
        try Data(count: 100).write(to: file)
        let audio = YTDLPAudio(formatID: "140", ext: "m4a", url: "https://example.com/a", headers: [:], filesize: 400)
        try JSONEncoder().encode(try XCTUnwrap(LinkFetch.Part(audio))).write(to: LinkFetch.Part.url(of: file))

        XCTAssertEqual(LinkFetch.kept(file, as: audio)?.bytes, 100)
        XCTAssertEqual(LinkFetch.kept(file, as: audio)?.share ?? 0, 0.25, accuracy: 0.0001)
        // A new address of the song gives another format or size: the part is of another file.
        XCTAssertNil(LinkFetch.kept(file, as: YTDLPAudio(formatID: "251", ext: "webm", url: "https://example.com/b", headers: [:], filesize: 400)))
        XCTAssertNil(LinkFetch.kept(file, as: YTDLPAudio(formatID: "140", ext: "m4a", url: "https://example.com/b", headers: [:], filesize: 500)))
        // The share of the song's progress: reading the page is its first tenth.
        XCTAssertEqual(PhoneLinks.keptPart(in: folder) ?? 0, 0.1 + 0.25 * 0.85, accuracy: 0.0001)
    }

    @MainActor
    func testTheKeptAddSaysWhereItStoppedAndWhereItRuns() throws {
        var status = status()
        status.list(songs)
        status.finished(0, file: "a.m4a")
        status.finished(1, file: "b.m4a")
        status.downloading(2, part: 0.4)
        var adding = AlbumAdding(url: URL(string: "https://www.youtube.com/playlist?list=PLx")!, status: status, mac: "Studio Mac", place: .mac)
        XCTAssertTrue(adding.running)
        XCTAssertEqual(adding.placeLine, "Downloading on Studio Mac · safe to close Muskey")
        adding.place = .iPhoneBackground
        XCTAssertEqual(adding.placeLine, "Downloading on this iPhone · safe to switch apps")
        adding.place = .iPhoneOpen
        XCTAssertEqual(adding.placeLine, "Downloading on this iPhone · keep Muskey open")

        adding.status?.stop()
        adding.status?.error = "Stopped"
        adding.failed = true
        XCTAssertTrue(adding.stopped)
        XCTAssertFalse(adding.running)
        XCTAssertEqual(adding.failure, "Stopped at 2 of 4")

        // It is kept in a file and read back the same after a launch.
        let read = try JSONDecoder().decode(AlbumAdding.self, from: JSONEncoder().encode(adding))
        XCTAssertEqual(read, adding)
    }
}
