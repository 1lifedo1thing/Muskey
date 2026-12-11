import CarPlay
import MediaPlayer
@testable import Muskey
import SwiftUI
import XCTest

@MainActor
final class CarPlayTests: XCTestCase {
    var model: AppModel!
    var navigation: OffscreenCarPlayNavigation!
    var controller: CarPlayController!

    override func setUp() async throws {
        model = MockServices.model(scenario: "idle")
        model.settings.lyricsScreen = true
        // The screens' tests read the albums in A–Z; the Smart and Random tests pick their order.
        model.settings.carPlayAlbums = .alphabetical
        // The mock memory file outlives a test and a run, and a remembered shift would start the song shifted.
        for song in songs { model.player.memory.save(SongMemory(), for: song) }
        navigation = OffscreenCarPlayNavigation()
        controller = CarPlayController(model: model, navigation: navigation)
        controller.start()
    }

    override func tearDown() async throws {
        controller.invalidate()
    }

    private var songs: [Song] { MockServices.songs }

    private func waitFor(_ what: String, timeout: TimeInterval = 3, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Plays Paper Lanterns, waits for its lyrics, pauses and moves to `time`.
    private func playPaperLanterns(at time: TimeInterval) async throws {
        await model.player.play(songs[0], context: .album(id: songs[0].albumID))
        try await waitFor("lyrics") { !model.lyrics.lines.isEmpty }
        if model.player.isPlaying { model.player.togglePlay() }
        model.player.seek(to: time)
        controller.playerChanged()
    }

    // MARK: Now Playing texts

    func testAlbumLine() {
        XCTAssertEqual(NowPlayingText.albumLine(album: "Low Tide", semitones: 0, shiftedKey: MusicKey("E")), "Low Tide")
        XCTAssertEqual(NowPlayingText.albumLine(album: "Low Tide", semitones: 2, shiftedKey: MusicKey("D")?.transposed(2)), "+2 · E major")
        XCTAssertEqual(NowPlayingText.albumLine(album: "Low Tide", semitones: -3, shiftedKey: MusicKey("C#m")?.transposed(-3)), "−3 · B♭ minor")
        XCTAssertEqual(NowPlayingText.albumLine(album: "Low Tide", semitones: 1, shiftedKey: nil), "+1")
    }

    func testAlbumLineFollowsTheKey() async throws {
        await model.player.play(songs[0], context: .album(id: songs[0].albumID))
        XCTAssertEqual(NowPlayingText.albumLine(model.player), "Low Tide")
        controller.perform(.keyUp)
        controller.perform(.keyUp)
        XCTAssertEqual(NowPlayingText.albumLine(model.player), "+2 · F♯ major")
    }

    func testInfoDictionary() {
        let playing = NowPlayingText.info(title: "Paper Lanterns", artist: "Ada Vale", albumLine: "+2 · F♯ major",
                                          duration: 197, elapsed: 12.5, playing: true, speed: 0.9)
        XCTAssertEqual(playing[MPMediaItemPropertyTitle] as? String, "Paper Lanterns")
        XCTAssertEqual(playing[MPMediaItemPropertyArtist] as? String, "Ada Vale")
        XCTAssertEqual(playing[MPMediaItemPropertyAlbumTitle] as? String, "+2 · F♯ major")
        XCTAssertEqual(playing[MPMediaItemPropertyPlaybackDuration] as? Double, 197)
        XCTAssertEqual(playing[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double, 12.5)
        XCTAssertEqual(playing[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0.9)
        XCTAssertEqual(playing[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double, 1)
        let paused = NowPlayingText.info(title: "", artist: "", albumLine: "", duration: 1, elapsed: 0, playing: false, speed: 0.9)
        XCTAssertEqual(paused[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
    }

    func testNowPlayingCenterWritesTheSystemInfo() async throws {
        let center = NowPlayingCenter()
        await model.player.play(songs[4], context: .album(id: songs[4].albumID))
        model.player.setSemitones(-2)
        center.update(model)
        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Copper Sky")
        XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, "The Wending")
        XCTAssertEqual(info[MPMediaItemPropertyAlbumTitle] as? String, "−2 · F major")
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double, model.player.isPlaying ? 1 : 0)
        center.detach()
    }

    // MARK: Lyrics texts

    func testLyricsRows() {
        let lines = [LyricLine(time: 0, text: "One"), LyricLine(time: 5, text: " "), LyricLine(time: 8, text: "Two"), LyricLine(time: 12, text: "Three")]
        let rows = LyricsScreen.rows(lines)
        XCTAssertEqual(rows.map(\.text), ["One", "Two", "Three"])
        XCTAssertEqual(rows.map(\.line), [0, 2, 3])
        XCTAssertEqual(LyricsScreen.firstRow(rows, current: nil), 0)
        XCTAssertEqual(LyricsScreen.firstRow(rows, current: 0), 0)
        XCTAssertEqual(LyricsScreen.firstRow(rows, current: 1), 0, "a break keeps the row of the line before it")
        XCTAssertEqual(LyricsScreen.firstRow(rows, current: 2), 0)
        XCTAssertEqual(LyricsScreen.firstRow(rows, current: 3), 1)
    }

    // MARK: Screens

    /// The titles of the home grid's tiles, row by row.
    private func homeTitles(_ controller: CarPlayController) -> [[String]] {
        controller.home.sections.flatMap(\.items).map { item in
            (item as! CPListImageRowItem).elements.compactMap { ($0 as? CPListImageRowItemImageGridElement)?.title }
        }
    }

    func testHome() {
        let sections = controller.home.sections
        XCTAssertEqual(sections.count, 1, "one grid, with no artist headers")
        XCTAssertNil(sections[0].header)
        let row = try! XCTUnwrap(sections[0].items.first as? CPListImageRowItem)
        XCTAssertTrue(row.allowsMultipleLines)
        XCTAssertEqual(homeTitles(controller), [["Recents", "Queue", "Artists", "Albums", "Low Tide", "Quiet Engines", "Field Notes"]])
        XCTAssertTrue(row.elements[0].isEnabled)
        XCTAssertFalse(row.elements[1].isEnabled, "the Queue tile is off while the Queue is empty")
        XCTAssertEqual(row.elements[4].accessibilityLabel, "Low Tide, Ada Vale")
        print(CarPlayDump.describe(controller.home))
    }

    /// Every album is in the grid, in rows of as many tiles as CarPlay takes in one row, and a tile plays its album.
    func testHomeGridHoldsEveryAlbum() async throws {
        let many = (1 ... 60).map { n in
            Song(id: "local:Many/\(n).m4a", source: .local(path: "Many/\(n).m4a"), title: "Song \(n)", artist: String(format: "Artist %02d", n),
                 album: String(format: "Album %02d", n), trackNumber: 1, discNumber: 1, duration: 200, size: 1)
        }
        model.library.localSongs.append(contentsOf: many)
        try await waitFor("the new albums") { homeTitles(controller).joined().contains("Album 60") }
        let rows = homeTitles(controller)
        let perRow = Int(CPMaximumNumberOfGridImages)
        XCTAssertEqual(rows.joined().count, 4 + 3 + 60)
        XCTAssertEqual(rows.dropLast().map(\.count), Array(repeating: perRow, count: rows.count - 1))
        XCTAssertEqual(Array(rows.joined().prefix(4)), ["Recents", "Queue", "Artists", "Albums"])

        let second = try XCTUnwrap(controller.home.sections[0].items[1] as? CPListImageRowItem)
        let title = try XCTUnwrap((second.elements[0] as? CPListImageRowItemImageGridElement)?.title)
        second.listImageRowHandler?(second, 0) {}
        XCTAssertTrue(navigation.topTemplate === controller.nowPlaying)
        try await waitFor("\(title) to play") { model.player.song?.album == title }
    }

    // MARK: Album order

    private func manyAlbums(_ count: Int) -> [Song] {
        (1 ... count).map { n in
            Song(id: "local:Many/\(n).m4a", source: .local(path: "Many/\(n).m4a"), title: "Song \(n)", artist: String(format: "Artist %03d", n),
                 album: String(format: "Album %03d", n), trackNumber: 1, discNumber: 1, duration: 200, size: 1)
        }
    }

    /// A–Z shows a page of albums at a time, and the arrows go to the next and previous pages, round from the last.
    func testAlphabeticalPagesThroughTheAlbums() async throws {
        let size = controller.albumsPerGrid
        model.library.localSongs.append(contentsOf: manyAlbums(size + 10))
        try await waitFor("the new albums") { controller.albumPages == 2 && homeTitles(controller).joined().count == 4 + size }
        let first = Array(homeTitles(controller).joined().dropFirst(4))
        XCTAssertEqual(controller.home.leadingNavigationBarButtons.map(\.title), ["A–Z"])
        XCTAssertEqual(controller.home.trailingNavigationBarButtons.count, 2, "previous and next")
        controller.turnAlbumPage(1)
        let second = Array(homeTitles(controller).joined().dropFirst(4))
        XCTAssertEqual(second.count, 13, "the 3 albums and 10 more that didn't fit")
        XCTAssertTrue(Set(second).isDisjoint(with: first))
        controller.turnAlbumPage(1)
        XCTAssertEqual(Array(homeTitles(controller).joined().dropFirst(4)), first)
        controller.turnAlbumPage(-1)
        XCTAssertEqual(Array(homeTitles(controller).joined().dropFirst(4)), second)
    }

    /// The left button goes from A–Z to Smart to Random, and the shuffle button draws another grid.
    func testOrderButtonAndShuffle() async throws {
        model.library.localSongs.append(contentsOf: manyAlbums(60))
        try await waitFor("the new albums") { homeTitles(controller).joined().count == 4 + 63 }
        controller.changeAlbumOrder()
        XCTAssertEqual(model.settings.carPlayAlbums, .smart)
        XCTAssertEqual(controller.home.leadingNavigationBarButtons.map(\.title), ["Smart"])
        XCTAssertEqual(controller.home.trailingNavigationBarButtons.count, 1, "shuffle")
        controller.changeAlbumOrder()
        XCTAssertEqual(controller.home.leadingNavigationBarButtons.map(\.title), ["Random"])
        let before = Array(homeTitles(controller).joined())
        controller.drawAlbumsAgain()
        let after = Array(homeTitles(controller).joined())
        XCTAssertNotEqual(before, after)
        XCTAssertEqual(Set(before), Set(after))
        XCTAssertEqual(Array(after.prefix(4)), ["Recents", "Queue", "Artists", "Albums"])
        controller.changeAlbumOrder()
        XCTAssertEqual(model.settings.carPlayAlbums, .alphabetical)
    }

    /// Smart takes albums played often and albums never played in turns, and an album played much more often than
    /// the others comes first in most draws.
    func testSmartMixesPlayedAndNeverPlayedAlbums() {
        let albums = (0 ..< 40).map { Album(id: "a\($0)", title: "A\($0)", artist: "X", songs: []) }
        let plays = Dictionary(uniqueKeysWithValues: (0 ..< 10).map { ("a\($0)", $0 == 0 ? 50 : 1) })
        var random = SplitMix(seed: 7)
        let order = AlbumOrder.smart(albums, plays: { plays[$0.id] ?? 0 }, using: &random)
        XCTAssertEqual(Set(order.map(\.id)), Set(albums.map(\.id)))
        for i in 0 ..< 20 { XCTAssertEqual(plays[order[i].id] != nil, i % 2 == 0, "turns at \(i)") }
        XCTAssertTrue(order.dropFirst(20).allSatisfy { plays[$0.id] == nil }, "the never played fill the rest")
        let firsts = (0 ..< 200).filter { seed in
            var random = SplitMix(seed: UInt64(seed))
            return AlbumOrder.smart(albums, plays: { plays[$0.id] ?? 0 }, using: &random).first?.id == "a0"
        }.count
        XCTAssertGreaterThan(firsts, 140)
    }

    /// A cover on Home plays its album at once; a second tap on the album that plays only shows Now Playing.
    func testCoverOnHomePlaysTheAlbum() async throws {
        let row = try XCTUnwrap(controller.home.sections[0].items.first as? CPListImageRowItem)
        row.listImageRowHandler?(row, 4) {}
        XCTAssertTrue(navigation.topTemplate === controller.nowPlaying)
        XCTAssertEqual(navigation.templates.count, 2)
        try await waitFor("Low Tide to play") { model.player.song?.title == "Paper Lanterns" }
        XCTAssertEqual(model.player.context, .album(id: songs[0].albumID))
        await model.player.play(songs[1], context: .album(id: songs[1].albumID))
        navigation.pop(to: controller.home, animated: false, completion: nil)
        row.listImageRowHandler?(row, 4) {}
        XCTAssertTrue(navigation.topTemplate === controller.nowPlaying)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.player.song?.title, "Salt and Cedar", "the album that plays isn't started over")
    }

    /// The Artists tile lists every artist, and a tap plays all of the artist's albums.
    func testArtistsPlayTheArtist() async throws {
        let row = try XCTUnwrap(controller.home.sections[0].items.first as? CPListImageRowItem)
        row.listImageRowHandler?(row, 2) {}
        let artists = try XCTUnwrap(navigation.topTemplate as? CPListTemplate)
        XCTAssertEqual(artists.title, "Artists")
        let items = artists.sections[0].items.compactMap { $0 as? CPListItem }
        XCTAssertEqual(items.map(\.text), ["Ada Vale", "Mira Os", "The Wending"])
        XCTAssertEqual(items.map(\.detailText), ["1 album", "1 album", "1 album"])
        items[2].handler?(items[2]) {}
        XCTAssertTrue(navigation.topTemplate === controller.nowPlaying)
        try await waitFor("The Wending to play") { model.player.song?.title == "Copper Sky" }
        XCTAssertEqual(model.player.context, .artist(name: "The Wending"))
        controller.playerChanged()
        XCTAssertEqual(items.map(\.isPlaying), [false, false, true])
    }

    /// Covers arrive three at a time and stay in the grid, however many albums ask for one at once.
    func testCoversLoadForEveryAlbum() async throws {
        controller.invalidate()
        let many = (1 ... 40).map { n in
            Song(id: "local:Many/\(n).m4a", source: .local(path: "Many/\(n).m4a"), title: "Song \(n)", artist: "Artist",
                 album: String(format: "Album %02d", n), trackNumber: 1, discNumber: 1, duration: 200, size: 1)
        }
        model.library.localSongs.append(contentsOf: many)
        let cover = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        var running = 0, most = 0, loads = 0
        controller = CarPlayController(model: model, navigation: OffscreenCarPlayNavigation())
        controller.loadCover = { @MainActor song in
            running += 1
            loads += 1
            most = max(most, running)
            try? await Task.sleep(for: .milliseconds(5))
            running -= 1
            return song.album == "Quiet Engines" ? nil : cover
        }
        controller.start()
        try await waitFor("every cover", timeout: 10) {
            controller.coversPending == 0 && covered(controller) == 3 + 40 - 1
        }
        XCTAssertLessThanOrEqual(most, 3)
        XCTAssertEqual(loads, 3 + 40, "one load for each album, none again after a refresh")
    }

    /// Album tiles that show a cover: the test's covers are red, and the music note tile isn't.
    private func covered(_ controller: CarPlayController) -> Int {
        controller.home.sections.flatMap(\.items).flatMap { ($0 as! CPListImageRowItem).elements }.filter { element in
            var pixel = [UInt8](repeating: 0, count: 4)
            let drawn: Bool = pixel.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return false }
                UIGraphicsPushContext(context)
                element.image.draw(in: CGRect(x: 0, y: 0, width: 1, height: 1))
                UIGraphicsPopContext()
                return true
            }
            return drawn && pixel[0] > 200 && pixel[1] < 60 && pixel[2] < 60
        }.count
    }

    func testAlbumPlaysAndShowsNowPlaying() async throws {
        let row = try XCTUnwrap(controller.home.sections[0].items.first as? CPListImageRowItem)
        row.listImageRowHandler?(row, 3) {}
        let albums = try XCTUnwrap(navigation.topTemplate as? CPListTemplate)
        XCTAssertEqual(albums.title, "Albums")
        let covers = try XCTUnwrap(albums.sections[0].items.first as? CPListImageRowItem)
        XCTAssertEqual(covers.elements.compactMap { ($0 as? CPListImageRowItemImageGridElement)?.title }, ["Low Tide", "Quiet Engines", "Field Notes"])
        covers.listImageRowHandler?(covers, 0) {}
        XCTAssertEqual(navigation.templates.count, 3)
        let album = try XCTUnwrap(navigation.topTemplate as? CPListTemplate)
        XCTAssertEqual(album.listHeader?.title, "Low Tide")
        XCTAssertEqual(album.listHeader?.subtitle, "Ada Vale")
        let items = album.sections[0].items.compactMap { $0 as? CPListItem }
        XCTAssertEqual(items.map(\.text), ["Paper Lanterns", "Salt and Cedar", "Northbound", "Glass Orchard"])
        items[1].handler?(items[1]) {}
        XCTAssertTrue(navigation.topTemplate === controller.nowPlaying)
        XCTAssertEqual(navigation.templates.count, 4)
        try await waitFor("Salt and Cedar to play") { model.player.song?.title == "Salt and Cedar" }
        XCTAssertEqual(model.player.context, .album(id: songs[1].albumID))
        controller.playerChanged()
        XCTAssertEqual(items.map(\.isPlaying), [false, true, false, false])
        print(navigation.templates.map(CarPlayDump.describe).joined(separator: "\n"))
    }

    /// The Vocals button shows the separation's progress in a ring, and after a failure a tap starts it again.
    func testVocalsButtonShowsProgressAndRetries() async throws {
        // CarPlay runs only from an iPhone, and on an iPad CarPlay's largest button image has another size.
        guard await UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("CarPlay runs only from an iPhone") }
        await model.player.play(songs[0], context: .album(id: songs[0].albumID))
        controller.playerChanged()
        let np = controller.nowPlaying
        /// The Vocals button's label, or "ring" while it shows the drawn ring (CarPlay copies that image without its label).
        func vocals() -> String {
            model.player.refresh()
            controller.playerChanged()
            guard let image = (np.nowPlayingButtons[2] as? CPNowPlayingImageButton)?.image else { return "" }
            if !image.isSymbolImage, image.renderingMode == .alwaysTemplate {
                XCTAssertEqual(image.size.width, CPNowPlayingButtonMaximumImageSize.width, accuracy: 0.5)
                return "ring"
            }
            return image.accessibilityLabel ?? ""
        }
        let engine = try XCTUnwrap(model.player.engine as? MockEngine)
        engine.failNextSeparation = true
        controller.perform(.vocals)
        try await waitFor("a ring on Vocals") { vocals() == "ring" }
        XCTAssertEqual(CarPlayController.vocalsBadge(.separating(progress: 0.47)), .progress(45))
        try await waitFor("the failure on Vocals") { vocals() == "Vocals failed, try again" }
        XCTAssertTrue(np.nowPlayingButtons[2].isEnabled)
        XCTAssertTrue(model.player.vocalsOff)
        controller.perform(.vocals)
        XCTAssertTrue(model.player.vocalsOff, "a retry keeps the vocals off")
        try await waitFor("a ring again") { vocals() == "ring" }
        try await waitFor("the stems") { vocals() == "Vocals" }
        XCTAssertEqual(model.player.stemsState, .ready)
    }

    func testNowPlayingButtons() async throws {
        await model.player.play(songs[0], context: .album(id: songs[0].albumID))
        controller.playerChanged()
        let np = controller.nowPlaying
        func labels() -> [String] { np.nowPlayingButtons.map { ($0 as? CPNowPlayingImageButton)?.image?.accessibilityLabel ?? "" } }
        func selected() -> [Bool] { np.nowPlayingButtons.map(\.isSelected) }
        XCTAssertEqual(labels(), ["Key down", "Key up", "Vocals", "Repeat song", "From the start"])
        XCTAssertEqual(selected(), [false, false, false, false, false])
        XCTAssertTrue(np.allowsMiniPlayer)

        controller.perform(.keyUp)
        XCTAssertEqual(model.player.semitones, 1)
        controller.perform(.keyDown)
        controller.perform(.keyDown)
        XCTAssertEqual(model.player.semitones, -1)

        controller.perform(.vocals)
        XCTAssertTrue(model.player.vocalsOff)
        XCTAssertEqual(model.player.volumes[.vocals], 0)
        XCTAssertEqual(selected(), [false, false, true, false, false])

        controller.perform(.repeatSong)
        XCTAssertTrue(model.player.repeatSong)
        XCTAssertEqual(selected(), [false, false, true, true, false])

        model.player.seek(to: 60)
        controller.perform(.fromTheStart)
        // The song fades out for 2 seconds and plays from its start at the third.
        XCTAssertTrue(model.player.startingOver)
        XCTAssertGreaterThanOrEqual(model.player.time, 59)
        try await waitFor("the start over", timeout: 5) { !model.player.startingOver }
        XCTAssertLessThan(model.player.time, 1)
        XCTAssertTrue(model.player.isPlaying)
        XCTAssertEqual((model.player.engine as? MockEngine)?.outputVolume, 1)

        controller.perform(.vocals)
        controller.perform(.repeatSong)
        XCTAssertFalse(model.player.vocalsOff)
        XCTAssertEqual(selected(), [false, false, false, false, false])

        model.player.setSemitones(12)
        controller.playerChanged()
        XCTAssertEqual(np.nowPlayingButtons.map(\.isEnabled), [true, false, true, true, true], "Key up stops at +12")
    }

    func testLyricsScreen() async throws {
        try await playPaperLanterns(at: 13)
        let np = controller.nowPlaying
        XCTAssertTrue(np.isUpNextButtonEnabled)
        XCTAssertEqual(np.upNextTitle, "Lyrics")

        controller.showNowPlaying()
        controller.nowPlayingTemplateUpNextButtonTapped(np)
        let lyrics = try XCTUnwrap(navigation.topTemplate as? CPListTemplate)
        XCTAssertEqual(lyrics.title, "Lyrics")
        XCTAssertEqual(navigation.templates.count, 3)
        XCTAssertNil(lyrics.listHeader, "no header, so more lines fit")
        func rows() -> [CPListItem] { lyrics.sections.first?.items.compactMap { $0 as? CPListItem } ?? [] }
        XCTAssertEqual(rows().count, 8, "the line being sung is the second row, so every row shows")
        XCTAssertEqual(rows().firstIndex(where: \.isPlaying), 1)

        model.player.seek(to: 18)
        controller.playerChanged()
        XCTAssertEqual(rows().first?.text, "Drifting where the river bends", "the list moved on by one line")
        XCTAssertEqual(rows().firstIndex(where: \.isPlaying), 1)
        XCTAssertEqual(rows().count, 7)

        let tapped = rows()[4]
        tapped.handler?(tapped) {}
        XCTAssertEqual(model.player.time, MockServices.lyrics[5].time, accuracy: 0.2)
        XCTAssertEqual(rows().firstIndex(where: \.isPlaying), 1)
        XCTAssertEqual(rows().first?.text, MockServices.lyrics[4].text)
        print(navigation.templates.map(CarPlayDump.describe).joined(separator: "\n"))

        model.settings.lyricsScreen = false
        try await waitFor("the Lyrics screen to close") { !navigation.templates.contains { $0 === lyrics } }
        XCTAssertFalse(np.isUpNextButtonEnabled)
        XCTAssertTrue(navigation.topTemplate === np)
    }

    func testLyricsScreenWithoutLyrics() async throws {
        await model.player.play(songs[2], context: .album(id: songs[2].albumID))
        try await waitFor("lyrics to fail") { model.lyrics == .unavailable }
        controller.playerChanged()
        controller.showLyrics()
        let lyrics = try XCTUnwrap(navigation.topTemplate as? CPListTemplate)
        XCTAssertEqual(lyrics.itemCount, 0)
        XCTAssertEqual(lyrics.emptyViewTitleVariants, ["Lyrics unavailable"])
    }

    func testRecentsAndQueue() async throws {
        await model.player.play(songs[7], context: .album(id: songs[7].albumID))
        model.library.enqueue([songs[5], songs[6]])
        try await waitFor("the Queue tile") {
            ((controller.home.sections.first?.items.first as? CPListImageRowItem)?.elements[1].isEnabled) == true
        }
        controller.showRecents()
        let recents = try XCTUnwrap(navigation.topTemplate as? CPListTemplate)
        XCTAssertEqual(recents.title, "Recents")
        XCTAssertEqual(recents.sections[0].items.compactMap { ($0 as? CPListItem)?.text }, ["Harbour Lights"])
        XCTAssertEqual((recents.sections[0].items.first as? CPListItem)?.detailText, "Mira Os")
        navigation.popTemplate(animated: false, completion: nil)

        let tiles = try XCTUnwrap(controller.home.sections.first?.items.first as? CPListImageRowItem)
        tiles.listImageRowHandler?(tiles, 1) {}
        let queue = try XCTUnwrap(navigation.topTemplate as? CPListTemplate)
        XCTAssertEqual(queue.title, "Queue")
        let items = queue.sections[0].items.compactMap { $0 as? CPListItem }
        XCTAssertEqual(items.map(\.text), ["Small Hours", "Wireless"])
        items[0].handler?(items[0]) {}
        try await waitFor("Small Hours to play") { model.player.song?.title == "Small Hours" }
        XCTAssertEqual(model.player.context, .queue)
        XCTAssertTrue(navigation.topTemplate === controller.nowPlaying)
    }

    /// Another album clears the Queue when it starts. The next song of the same album, and a song from search, keep it.
    func testANewAlbumClearsTheQueue() async throws {
        model.library.queueIDs = []
        await model.player.play(songs[0], context: .album(id: songs[0].albumID))
        model.library.enqueue([songs[5], songs[6]])
        XCTAssertEqual(songs[1].albumID, songs[0].albumID)
        await model.player.play(songs[1], context: .album(id: songs[1].albumID))
        XCTAssertEqual(model.library.queueIDs.count, 2, "the same album keeps the Queue")
        await model.player.play(songs[2], context: .search)
        XCTAssertEqual(model.library.queueIDs.count, 2, "a song from search keeps the Queue")
        XCTAssertNotEqual(songs[7].albumID, songs[0].albumID)
        await model.player.play(songs[7], context: .album(id: songs[7].albumID))
        XCTAssertEqual(model.library.queueIDs, [])
        model.library.enqueue([songs[5]])
        await model.player.play(songs[0], context: .artist(name: songs[0].artist))
        XCTAssertEqual(model.library.queueIDs, [], "an artist clears it too")
    }

    /// A song played from further down the Queue skips the songs before it, so the song after it plays next.
    func testPlayingFromTheQueueSkipsTheSongsBeforeIt() async throws {
        model.library.queueIDs = []
        model.library.enqueue([songs[4], songs[5], songs[6], songs[7]])
        await model.player.play(songs[7], context: .queue)
        XCTAssertEqual(model.library.queueIDs, [songs[7].id])
        await model.player.next()
        XCTAssertEqual(model.library.queueIDs, [songs[7].id], "Next on the last song does nothing")
        await model.player.next(ended: true)
        XCTAssertEqual(model.library.queueIDs, [], "the last song leaves the Queue when it ends")

        model.library.enqueue([songs[4], songs[5], songs[6]])
        controller.showQueue()
        let queue = try XCTUnwrap(navigation.topTemplate as? CPListTemplate)
        let rows = queue.sections[0].items.compactMap { $0 as? CPListItem }
        rows[1].handler?(rows[1]) {}
        try await waitFor("the second song of the Queue") { model.player.song?.id == songs[5].id }
        XCTAssertEqual(model.library.queueIDs, [songs[5].id, songs[6].id])
        await model.player.next()
        XCTAssertEqual(model.player.song?.id, songs[6].id)
    }

    /// The Queue in the car has Remove and Clear in its title bar, Done while a tap removes a row, and Undo after Clear.
    /// CarPlay doesn't let a test press a title bar button, so the test calls what each button calls.
    func testQueueRemoveAndClearInTheCar() async throws {
        model.library.queueIDs = []
        model.library.enqueue([songs[4], songs[5], songs[6]])
        controller.showQueue()
        let queue = try XCTUnwrap(navigation.topTemplate as? CPListTemplate)
        func titles() -> [String] { queue.trailingNavigationBarButtons.compactMap(\.title) }
        func rows() -> [CPListItem] { queue.sections.first?.items.compactMap { $0 as? CPListItem } ?? [] }
        XCTAssertEqual(titles(), ["Remove", "Clear"])

        controller.setQueueRemoving(true)
        XCTAssertEqual(titles(), ["Done"])
        XCTAssertNotNil(rows()[1].accessoryImage)
        rows()[1].handler?(rows()[1]) {}
        XCTAssertEqual(model.library.queueIDs, [songs[4].id, songs[6].id], "a tap removes the row and plays nothing")
        XCTAssertNotEqual(model.player.song?.id, songs[5].id)
        XCTAssertEqual(rows().map(\.text), [songs[4].title, songs[6].title])
        controller.setQueueRemoving(false)
        XCTAssertEqual(titles(), ["Remove", "Clear"])

        controller.clearQueue()
        XCTAssertEqual(model.library.queueIDs, [])
        XCTAssertEqual(titles(), ["Undo"])
        XCTAssertEqual(queue.emptyViewTitleVariants, ["Queue empty"])
        controller.undoClearQueue()
        XCTAssertEqual(model.library.queueIDs, [songs[4].id, songs[6].id])
        XCTAssertEqual(titles(), ["Remove", "Clear"])
    }

    func testDepthStaysWithinFive() async throws {
        try await playPaperLanterns(at: 13)
        controller.showAlbums()
        let covers = try XCTUnwrap((navigation.topTemplate as? CPListTemplate)?.sections[0].items.first as? CPListImageRowItem)
        covers.listImageRowHandler?(covers, 0) {}
        let album = try XCTUnwrap(navigation.topTemplate as? CPListTemplate)
        let item = try XCTUnwrap(album.sections[0].items.first as? CPListItem)
        item.handler?(item) {}
        controller.showLyrics()
        XCTAssertEqual(navigation.templates.count, 5, "Home, Albums, Album, Now Playing, Lyrics")
        controller.showLyrics()
        controller.showNowPlaying()
        XCTAssertLessThanOrEqual(navigation.templates.count, 5)
        XCTAssertTrue(navigation.topTemplate === controller.nowPlaying)
    }

    func testListsFollowTheLibrary() async throws {
        let extra = Song(id: "local:New/Album/1 Fresh.m4a", source: .local(path: "New/Album/1 Fresh.m4a"), title: "Fresh", artist: "Nadia Lark",
                         album: "Open Water", trackNumber: 1, discNumber: 1, duration: 200, size: 1, key: "A", bpm: 100)
        model.library.localSongs.append(extra)
        try await waitFor("the new album") { homeTitles(controller).joined().contains("Open Water") }
    }

    func testHiddenAlbumLeavesTheCar() async throws {
        try await waitFor("Quiet Engines") { homeTitles(controller).joined().contains("Quiet Engines") }
        let album = try XCTUnwrap(model.library.album(id: songs[7].albumID))
        model.hide(.album(album))
        try await waitFor("Quiet Engines to go") { !homeTitles(controller).joined().contains("Quiet Engines") }
        model.unhide(.album(album))
        try await waitFor("Quiet Engines to come back") { homeTitles(controller).joined().contains("Quiet Engines") }
    }

    // MARK: Live Activity

    func testLiveActivityState() async throws {
        try await playPaperLanterns(at: 13)
        model.player.setSemitones(2)
        var state = DashboardActivity.state(model)
        XCTAssertEqual(state.line, "Drifting where the river bends")
        XCTAssertEqual(state.next, "Every light a little promise")
        XCTAssertEqual(state.later, ["Every promise someone sends", "Hold the line until the morning"])
        XCTAssertEqual(LiveLyricsLines(state).coming.count, 3)
        XCTAssertEqual(state.shift, "+2")
        XCTAssertFalse(state.playing)
        XCTAssertEqual(LiveLyricsText(state).primary, "Drifting where the river bends")

        model.player.seek(to: 2)
        model.player.setSemitones(0)
        state = DashboardActivity.state(model)
        XCTAssertEqual(state.line, "")
        XCTAssertEqual(state.shift, "")
        XCTAssertEqual(LiveLyricsText(state).primary, "Paper Lanterns")
        XCTAssertEqual(LiveLyricsText(state).secondary, "Ada Vale")
        // Before the first line, the title leads the first lines of the song.
        XCTAssertEqual(LiveLyricsLines(state).lead, "Paper Lanterns")
        XCTAssertEqual(LiveLyricsLines(state).coming.first, "Paper lanterns on the water")
        XCTAssertEqual(LiveLyricsLines(.init(line: "", next: "", shift: "", playing: true, title: "Paper Lanterns", artist: "Ada Vale")).coming,
                       ["Ada Vale"])
    }

    func testLiveActivityThrottle() {
        let now = Date()
        XCTAssertEqual(DashboardActivity.delay(since: nil, now: now), 0)
        XCTAssertEqual(DashboardActivity.delay(since: now.addingTimeInterval(-0.3), now: now), 0.7, accuracy: 0.001)
        XCTAssertEqual(DashboardActivity.delay(since: now.addingTimeInterval(-2), now: now), 0)
    }

    /// Draws the Live Activity's layouts to PNG files, since the CarPlay Dashboard can't be shown in the simulator.
    /// The Vocals button of Now Playing while the instruments are separated and after a failure, tinted white over a
    /// dark background the way a car draws it.
    func testRenderVocalsRing() throws {
        let folder = ProcessInfo.processInfo.environment["MUSKEY_RENDER_DIR"].map(URL.init(fileURLWithPath:))
            ?? FileManager.default.temporaryDirectory
        let images = [CarPlayArt.button(symbol: "music.mic", label: "Vocals", progress: 0.4, scale: 3),
                      CarPlayArt.button(symbol: "music.mic", label: "Vocals", progress: 0.85, scale: 3),
                      CarPlayArt.button(symbol: "exclamationmark.arrow.circlepath", label: "Vocals failed, try again"),
                      CarPlayArt.button(symbol: "music.mic", label: "Vocals")]
        let side: CGFloat = 60
        let format = UIGraphicsImageRendererFormat()
        format.scale = 4
        let strip = UIGraphicsImageRenderer(size: CGSize(width: side * CGFloat(images.count), height: side), format: format).image { _ in
            UIColor(white: 0.1, alpha: 1).setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: side * CGFloat(images.count), height: side))
            for (i, image) in images.enumerated() {
                let tinted = image.withTintColor(.white, renderingMode: .alwaysOriginal)
                let box = CGRect(x: side * CGFloat(i) + 10, y: 10, width: side - 20, height: side - 20)
                let fit = min(box.width / tinted.size.width, box.height / tinted.size.height)
                let size = CGSize(width: tinted.size.width * fit, height: tinted.size.height * fit)
                tinted.draw(in: CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height))
            }
        }
        let url = folder.appendingPathComponent("carplay-vocals-ring.png")
        try XCTUnwrap(strip.pngData()).write(to: url)
        print("rendered \(url.path)")
    }

    func testRenderLiveActivity() throws {
        let folder = ProcessInfo.processInfo.environment["MUSKEY_RENDER_DIR"].map(URL.init(fileURLWithPath:))
            ?? FileManager.default.temporaryDirectory
        let states: [(String, LiveLyricsAttributes.ContentState)] = [
            ("line", .init(line: "Drifting where the river bends", next: "Every light a little promise",
                           later: ["Every promise someone sends", "Hold the line until the morning"], shift: "+2", playing: true,
                           title: "Paper Lanterns", artist: "Ada Vale")),
            ("short", .init(line: "Hold the line", next: "Until it ends", later: ["Paper lanterns on the water", "Burning down to start again"],
                            shift: "−3", playing: true, title: "Paper Lanterns", artist: "Ada Vale")),
            ("long", .init(line: "And every light we left along the water is a promise that we made", next: "Somebody sends it back to us",
                           later: ["Hold on until the morning comes around again", "Burning down"], shift: "", playing: false,
                           title: "Paper Lanterns", artist: "Ada Vale")),
            ("title", .init(line: "", next: "Paper lanterns on the water", later: ["Drifting where the river bends", "Every light a little promise"],
                            shift: "", playing: false, title: "Paper Lanterns", artist: "Ada Vale")),
            ("nolyrics", .init(line: "", next: "", shift: "", playing: true, title: "Paper Lanterns", artist: "Ada Vale")),
        ]
        // The three sizes that the CarPlay Dashboard draws a Live Activity at, and the Lock Screen's.
        let sizes: [(String, LiveLyricsSize, CGSize)] = [("small-240x100", .small, CGSize(width: 240, height: 100)),
                                                         ("small-240x78", .small, CGSize(width: 240, height: 78)),
                                                         ("small-170x78", .small, CGSize(width: 170, height: 78)),
                                                         ("medium", .medium, CGSize(width: 370, height: 100))]
        for (name, state) in states {
            for scheme in [ColorScheme.dark, .light] {
                for (sizeName, size, frame) in sizes {
                    let view = LiveLyricsView(state: state, size: size)
                        .frame(width: frame.width, height: frame.height)
                        .background(LivePalette.background)
                        .environment(\.colorScheme, scheme)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 3
                    let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
                    var data: Data?
                    traits.performAsCurrent { data = renderer.uiImage?.pngData() }
                    let url = folder.appendingPathComponent("live-\(name)-\(sizeName)-\(scheme == .dark ? "dark" : "light").png")
                    try XCTUnwrap(data).write(to: url)
                    print("rendered \(url.path)")
                }
            }
        }
    }
}


/// A seeded generator, so a draw can be checked.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
