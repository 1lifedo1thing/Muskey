@testable import Muskey
import XCTest

/// yt-dlp's answers read the way the Mac reads them, and the files that its update writes.
final class YTDLPParseTests: XCTestCase {
    private func page(_ json: String) throws -> YTDLPPage {
        try JSONDecoder().decode(YTDLPPage.self, from: Data(json.utf8))
    }

    func testVideoNamesTheArtistInItsTitle() throws {
        let video = try page("""
        {"_type": "video", "id": "abc", "title": "Rick Astley - Never Gonna Give You Up (Official Video)", "uploader": "Rick Astley",
         "duration": 213, "webpage_url": "https://www.youtube.com/watch?v=abc",
         "thumbnails": [{"url": "https://i.ytimg.com/a.jpg", "width": 120}, {"url": "https://i.ytimg.com/b.jpg", "width": 480},
                        {"url": "https://i.ytimg.com/c.jpg", "width": 1280}]}
        """)
        let details = try XCTUnwrap(YTDLPParse.details(video, link: "https://youtu.be/abc"))
        XCTAssertEqual(details.kind, .song)
        XCTAssertEqual(details.site, "YouTube")
        XCTAssertEqual(details.artist, "Rick Astley")
        XCTAssertTrue(details.title.hasPrefix("Never Gonna Give You Up"), details.title)
        XCTAssertEqual(details.duration, 213)
        XCTAssertEqual(details.cover, "https://i.ytimg.com/b.jpg", "the smallest cover at least 300 wide")
        XCTAssertEqual(details.link, "https://www.youtube.com/watch?v=abc")
    }

    func testMusicSiteNamesTrackAndArtist() throws {
        let song = try page("""
        {"title": "Forss - Flickermood", "track": "Flickermood", "artist": "Forss, Someone Else", "uploader": "Forss", "duration": 214}
        """)
        let named = YTDLPParse.song(song)
        XCTAssertEqual(named.title, "Flickermood")
        XCTAssertEqual(named.artist, "Forss")
    }

    func testTitleThenArtistWhenTheChannelIsTheArtist() throws {
        let video = try page(#"{"title": "Slow Signal - June Harlow", "channel": "June Harlow - Topic"}"#)
        let named = YTDLPParse.song(video)
        XCTAssertEqual(named.title, "Slow Signal")
        XCTAssertEqual(named.artist, "June Harlow")
    }

    func testPlaylistKeepsItsSongsAndDropsHiddenOnes() throws {
        let list = try page("""
        {"_type": "playlist", "title": "Album - Night Drive", "uploader": "Coastal RadioVEVO", "playlist_count": 40,
         "entries": [
           {"url": "https://www.youtube.com/watch?v=1", "title": "Coastal Radio - Slow Signal", "duration": 201},
           {"url": "https://www.youtube.com/watch?v=2", "title": "[Private video]"},
           {"url": "ytsearch:nothing", "title": "Not a link"},
           {"url": "https://www.youtube.com/watch?v=3", "title": "Tail Lights", "channel": "Coastal Radio"}
         ]}
        """)
        let details = try XCTUnwrap(YTDLPParse.details(list, link: "https://music.youtube.com/playlist?list=x"))
        XCTAssertEqual(details.kind, .list)
        XCTAssertEqual(details.site, "YouTube Music")
        XCTAssertEqual(details.title, "Night Drive")
        XCTAssertEqual(details.artist, "Coastal Radio")
        XCTAssertEqual(details.entries?.map(\.link), ["https://www.youtube.com/watch?v=1", "https://www.youtube.com/watch?v=3"])
        XCTAssertEqual(details.entries?.first?.title, "Slow Signal")
        XCTAssertEqual(details.count, 40, "the site lists only part of the list")
    }

    func testEmptyListReadsAsNothing() throws {
        let list = try page(#"{"_type": "playlist", "title": "Empty", "entries": [{"url": "https://x.com/1", "title": "[Deleted video]"}]}"#)
        XCTAssertNil(YTDLPParse.details(list, link: "https://www.youtube.com/playlist?list=x"))
    }

    func testSiteNames() {
        XCTAssertEqual(YTDLPParse.siteName("https://m.youtube.com/watch?v=1"), "YouTube")
        XCTAssertEqual(YTDLPParse.siteName("soundcloud.com/forss/flickermood"), "SoundCloud")
        XCTAssertEqual(YTDLPParse.siteName("https://artist.bandcamp.com/track/x"), "Bandcamp")
        XCTAssertEqual(YTDLPParse.siteName("https://www.example.org/a"), "example.org")
    }

    func testPlainTitle() {
        XCTAssertEqual(YTDLPParse.plainTitle("concert.mp4"), "concert")
        XCTAssertEqual(YTDLPParse.plainTitle("Radio.fm"), "Radio.fm")
        XCTAssertEqual(YTDLPParse.plainTitle(".mp3"), ".mp3")
    }

    func testAudioOfASongAndOfAStream() throws {
        let song = try page("""
        {"title": "x", "audio": {"format_id": "140", "ext": "m4a", "url": "https://r.googlevideo.com/v", "protocol": "https",
         "headers": {"User-Agent": "Mozilla/5.0"}, "filesize": 3449447, "chunk": 10485760, "available_at": 1700000006}}
        """)
        let audio = try XCTUnwrap(song.audio)
        XCTAssertTrue(audio.isFile)
        XCTAssertEqual(audio.formatID, "140")
        XCTAssertEqual(audio.chunk, 10_485_760)
        XCTAssertEqual(audio.availableAt, 1_700_000_006)
        XCTAssertEqual(audio.headers["User-Agent"], "Mozilla/5.0")

        let stream = try page(#"{"title": "x", "audio": {"url": "https://cf.sndcdn.com/p.m3u8", "protocol": "m3u8_native", "headers": {}}}"#)
        XCTAssertFalse(try XCTUnwrap(stream.audio).isFile, "only yt-dlp downloads a stream")
    }

    func testFailureKinds() throws {
        func answer(_ kind: String) throws -> YTDLPAnswer {
            try JSONDecoder().decode(YTDLPAnswer.self, from: Data(#"{"error": "e", "kind": "\#(kind)"}"#.utf8))
        }
        XCTAssertEqual(YTDLP.Failure.of(try answer("unsupported")), .unsupported("e"))
        XCTAssertEqual(YTDLP.Failure.of(try answer("network")), .network("e"))
        XCTAssertEqual(YTDLP.Failure.of(try answer("cancelled")), .cancelled)
        XCTAssertEqual(YTDLP.Failure.of(try answer("python")), .failed("e"))
        XCTAssertNil(YTDLP.Failure.of(YTDLPAnswer()))
    }

    func testPillsForFailuresOnTheiPhone() {
        XCTAssertEqual(SongsFailure.of(YTDLP.Failure.unsupported("x")), .noSongs)
        XCTAssertEqual(SongsFailure.of(YTDLP.Failure.network("x")), .siteNotReachable)
        XCTAssertEqual(SongsFailure.of(YTDLP.Failure.failed("x")), .readFailed)
        XCTAssertNil(SongsFailure.of(YTDLP.Failure.cancelled))
    }

    @MainActor
    func testTheiPhoneTakesOverOnlyWhenTheMacIsAway() {
        XCTAssertTrue(SongsState.macAway(MacLink.Failure.unreachable("Studio Mac")))
        XCTAssertTrue(SongsState.macAway(MacLink.Failure.noMac))
        XCTAssertTrue(SongsState.macAway(MacLink.Failure.needsDownloader))
        XCTAssertFalse(SongsState.macAway(MacLink.Failure.refused), "Pair again shows instead")
        XCTAssertFalse(SongsState.macAway(MacLink.Failure.mac("the link has no song")))
        XCTAssertFalse(SongsState.macAway(URLError(.cannotConnectToHost)))
    }

    func testFileNames() {
        XCTAssertEqual(LinkFile.baseName(.init(title: "Never Gonna Give You Up", artist: "Rick Astley")), "Rick Astley - Never Gonna Give You Up")
        XCTAssertEqual(LinkFile.baseName(.init(title: "AC/DC: Live", artist: " ")), "AC-DC- Live")
        XCTAssertEqual(LinkFile.baseName(.init(title: "...", artist: nil)), "Song")
        XCTAssertEqual(LinkFile.baseName(.init(title: String(repeating: "a", count: 300), artist: nil)).count, 120)
    }
}

final class YTDLPUpdateTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ytdlp-update-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testVersions() {
        XCTAssertEqual(YTDLPUpdate.versionParts("2026.12.06"), [2026, 12, 6])
        XCTAssertTrue(YTDLPUpdate.isNewer("2026.12.10", than: "2026.12.06"))
        XCTAssertTrue(YTDLPUpdate.isNewer("2026.12.06.1", than: "2026.12.06"))
        XCTAssertFalse(YTDLPUpdate.isNewer("2026.12.6", than: "2026.12.06"))
        XCTAssertFalse(YTDLPUpdate.isNewer("2026.11.30", than: "2026.12.06"))
    }

    func testTagFromTheRedirect() {
        XCTAssertEqual(YTDLPUpdate.tag(from: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/tag/2026.12.06")!), "2026.12.06")
        XCTAssertNil(YTDLPUpdate.tag(from: URL(string: "https://github.com/yt-dlp/yt-dlp/releases")!))
        XCTAssertNil(YTDLPUpdate.tag(from: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/tag/nightly")!))
    }

    func testChecksumOfTheZipapp() {
        let hex = String(repeating: "ab", count: 32)
        let other = String(repeating: "cd", count: 32)
        let sums = "\(other)  yt-dlp.exe\n\(hex)  yt-dlp\n\(other)  yt-dlp_macos\n"
        XCTAssertEqual(YTDLPUpdate.checksum(of: "yt-dlp", in: sums), hex)
        XCTAssertNil(YTDLPUpdate.checksum(of: "yt-dlp", in: "\(other)  yt-dlp_linux\n"))
        XCTAssertNil(YTDLPUpdate.checksum(of: "yt-dlp", in: "short  yt-dlp\n"))
    }

    func testInstallRefusesAFileThatDoesNotMatch() {
        let data = Data("zipapp".utf8)
        let sums = "\(String(repeating: "0", count: 64))  yt-dlp\n"
        XCTAssertThrowsError(try YTDLPUpdate.install(data, version: "2026.12.10", sums: sums, in: folder)) { error in
            XCTAssertEqual(error as? YTDLPUpdate.Failure, .checksumMismatch)
        }
        XCTAssertNil(YTDLPUpdate.installed(in: folder))
        XCTAssertThrowsError(try YTDLPUpdate.install(data, version: "2026.12.10", sums: "", in: folder)) { error in
            XCTAssertEqual(error as? YTDLPUpdate.Failure, .noChecksum)
        }
    }

    func testInstallKeepsOnlyTheNewCopy() throws {
        let old = Data("old".utf8), new = Data("new".utf8)
        _ = try YTDLPUpdate.install(old, version: "2026.12.06", sums: "\(YTDLPUpdate.sha256(of: old))  yt-dlp\n", in: folder)
        let installed = try YTDLPUpdate.install(new, version: "2026.12.10", sums: "\(YTDLPUpdate.sha256(of: new))  yt-dlp\n", in: folder)
        XCTAssertEqual(installed.version, "2026.12.10")
        XCTAssertEqual(try Data(contentsOf: installed.file), new)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["yt-dlp-2026.12.10.zip"])
        XCTAssertEqual(YTDLPUpdate.installed(in: folder)?.version, "2026.12.10")
    }

    /// An app's container sits under /var, which is a link to /private/var, so listing the folder names its files under
    /// another path than the one the copy was written to.
    func testInstallKeepsTheNewCopyBelowALink() throws {
        let real = folder.appending(path: "real"), link = folder.appending(path: "link")
        try FileManager.default.createDirectory(at: real.appending(path: "yt-dlp"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: real.path)
        let updates = link.appending(path: "yt-dlp")
        let old = Data("old".utf8), new = Data("new".utf8)
        _ = try YTDLPUpdate.install(old, version: "2026.12.06", sums: "\(YTDLPUpdate.sha256(of: old))  yt-dlp\n", in: updates)
        let installed = try YTDLPUpdate.install(new, version: "2026.12.10", sums: "\(YTDLPUpdate.sha256(of: new))  yt-dlp\n", in: updates)
        XCTAssertEqual(try Data(contentsOf: installed.file), new)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: updates.path), ["yt-dlp-2026.12.10.zip"])
        XCTAssertEqual(YTDLPUpdate.installed(in: updates)?.version, "2026.12.10")
    }

    func testInstalledPicksTheNewest() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for version in ["2026.11.30", "2026.12.10", "2026.12.06"] {
            try Data().write(to: folder.appending(path: "yt-dlp-\(version).zip"))
        }
        try Data().write(to: folder.appending(path: "notes.txt"))
        XCTAssertEqual(YTDLPUpdate.installed(in: folder)?.version, "2026.12.10")
    }

    func testOldPlayersArePruned() throws {
        let solver = folder.appending(path: "challenge-solver")
        try FileManager.default.createDirectory(at: solver, withIntermediateDirectories: true)
        let old = solver.appending(path: "old.json"), recent = solver.appending(path: "recent.json")
        try Data("{}".utf8).write(to: old)
        try Data("{}".utf8).write(to: recent)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-15 * 86400)], ofItemAtPath: old.path)
        YTDLPUpdate.pruneCache(folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path))
    }
}

/// The interpreter inside the app: it starts, imports yt-dlp, and runs JavaScript for its challenges. Nothing here
/// reaches the network.
final class PythonBridgeTests: XCTestCase {
    func testYTDLPStartsInsideTheApp() async throws {
        let started = try await YTDLP.shared.start()
        XCTAssertTrue(started.python.hasPrefix("3."), started.python)
        XCTAssertGreaterThanOrEqual(YTDLPUpdate.versionParts(started.version).count, 3, started.version)
        XCTAssertNotNil(started.ejs)
    }

    func testJavaScriptCoreRunsAScript() throws {
        let answer = JavaScript.run("console.log(JSON.stringify({sum: 1 + 2})); console.warn('ignored')")
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any])
        XCTAssertEqual(json["output"] as? String, #"{"sum":3}"#)
        XCTAssertTrue(json["error"] is NSNull)

        let failed = JavaScript.run("throw new Error('nope')")
        let failure = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(failed.utf8)) as? [String: Any])
        XCTAssertTrue((failure["error"] as? String ?? "").contains("nope"))
    }

    func testPythonErrorsComeBackAsAnswers() async throws {
        _ = try await YTDLP.shared.start()
        let answer = try await YTDLP.call("no_such_function", [:])
        XCTAssertNotNil(answer.error)
    }
}
