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

    func testLyricsRowsAndHeader() {
        let lines = [LyricLine(time: 0, text: "One"), LyricLine(time: 5, text: " "), LyricLine(time: 8, text: "Two"), LyricLine(time: 12, text: "Three")]
        XCTAssertEqual(LyricsScreen.rows(lines).map(\.text), ["One", "Two", "Three"])
        XCTAssertEqual(LyricsScreen.rows(lines).map(\.line), [0, 2, 3])
        func body(_ t: TimeInterval) -> [String] { LyricsScreen.headerBody(LyricsCursor(lines: lines, time: t)).map(\.string) }
        XCTAssertEqual(body(-1), ["One"])
        XCTAssertEqual(body(1), ["One\nTwo", "One"])
        XCTAssertEqual(body(6), ["Two"])
        XCTAssertEqual(body(20), ["Three"])
        XCTAssertEqual(LyricsScreen.headerBody(.none), [])
    }

    // MARK: Screens

    func testHome() {
        let sections = controller.home.sections
        let tiles = try! XCTUnwrap(sections.first?.items.first as? CPListImageRowItem)
        XCTAssertEqual(tiles.elements.compactMap { ($0 as? CPListImageRowItemImageGridElement)?.title }, ["Recents", "Queue"])
        XCTAssertTrue(tiles.elements[0].isEnabled)
        XCTAssertFalse(tiles.elements[1].isEnabled, "the Queue tile is off while the Queue is empty")
        XCTAssertEqual(sections.dropFirst().map(\.header), ["Ada Vale", "Mira Os", "The Wending"])
        let albums = sections.dropFirst().map { section in
            section.items.flatMap { ($0 as! CPListImageRowItem).elements.compactMap { ($0 as? CPListImageRowItemImageGridElement)?.title } }
        }
        XCTAssertEqual(albums, [["Low Tide"], ["Quiet Engines"], ["Field Notes"]])
        print(CarPlayDump.describe(controller.home))
    }

    func testAlbumPlaysAndShowsNowPlaying() async throws {
        let row = try XCTUnwrap(controller.home.sections[1].items.first as? CPListImageRowItem)
        row.listImageRowHandler?(row, 0) {}
        XCTAssertEqual(navigation.templates.count, 2)
        let album = try XCTUnwrap(navigation.topTemplate as? CPListTemplate)
        XCTAssertEqual(album.listHeader?.title, "Low Tide")
        XCTAssertEqual(album.listHeader?.subtitle, "Ada Vale")
        let items = album.sections[0].items.compactMap { $0 as? CPListItem }
        XCTAssertEqual(items.map(\.text), ["Paper Lanterns", "Salt and Cedar", "Northbound", "Glass Orchard"])
        items[1].handler?(items[1]) {}
        XCTAssertTrue(navigation.topTemplate === controller.nowPlaying)
        XCTAssertEqual(navigation.templates.count, 3)
        try await waitFor("Salt and Cedar to play") { model.player.song?.title == "Salt and Cedar" }
        XCTAssertEqual(model.player.context, .album(id: songs[1].albumID))
        controller.playerChanged()
        XCTAssertEqual(items.map(\.isPlaying), [false, true, false, false])
        print(navigation.templates.map(CarPlayDump.describe).joined(separator: "\n"))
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
        XCTAssertEqual(lyrics.listHeader?.title, "Paper Lanterns")
        XCTAssertEqual(lyrics.listHeader?.subtitle, "Ada Vale")
        XCTAssertEqual(lyrics.listHeader?.bodyVariants.map(\.string),
                       ["Drifting where the river bends\nEvery light a little promise", "Drifting where the river bends"])
        let items = lyrics.sections[0].items.compactMap { $0 as? CPListItem }
        XCTAssertEqual(items.count, 8)
        XCTAssertEqual(items.firstIndex(where: \.isPlaying), 1)

        model.player.seek(to: 18)
        controller.playerChanged()
        XCTAssertEqual(items.firstIndex(where: \.isPlaying), 2)
        XCTAssertEqual(lyrics.listHeader?.bodyVariants.first?.string, "Every light a little promise\nEvery promise someone sends")

        items[5].handler?(items[5]) {}
        XCTAssertEqual(model.player.time, MockServices.lyrics[5].time, accuracy: 0.2)
        XCTAssertEqual(items.firstIndex(where: \.isPlaying), 5)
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
        XCTAssertEqual(lyrics.listHeader?.title, "Northbound")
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

    func testDepthStaysWithinFive() async throws {
        try await playPaperLanterns(at: 13)
        let row = try XCTUnwrap(controller.home.sections[1].items.first as? CPListImageRowItem)
        row.listImageRowHandler?(row, 0) {}
        let album = try XCTUnwrap(navigation.topTemplate as? CPListTemplate)
        let item = try XCTUnwrap(album.sections[0].items.first as? CPListItem)
        item.handler?(item) {}
        controller.showLyrics()
        XCTAssertEqual(navigation.templates.count, 4, "Home, Album, Now Playing, Lyrics")
        controller.showLyrics()
        controller.showNowPlaying()
        XCTAssertLessThanOrEqual(navigation.templates.count, 5)
        XCTAssertTrue(navigation.topTemplate === controller.nowPlaying)
    }

    func testListsFollowTheLibrary() async throws {
        let extra = Song(id: "local:New/Album/1 Fresh.m4a", source: .local(path: "New/Album/1 Fresh.m4a"), title: "Fresh", artist: "Nadia Lark",
                         album: "Open Water", trackNumber: 1, discNumber: 1, duration: 200, size: 1, key: "A", bpm: 100)
        model.library.localSongs.append(extra)
        try await waitFor("the new artist") { controller.home.sections.contains { $0.header == "Nadia Lark" } }
    }

    // MARK: Live Activity

    func testLiveActivityState() async throws {
        try await playPaperLanterns(at: 13)
        model.player.setSemitones(2)
        var state = DashboardActivity.state(model)
        XCTAssertEqual(state.line, "Drifting where the river bends")
        XCTAssertEqual(state.next, "Every light a little promise")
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
    }

    func testLiveActivityThrottle() {
        let now = Date()
        XCTAssertEqual(DashboardActivity.delay(since: nil, now: now), 0)
        XCTAssertEqual(DashboardActivity.delay(since: now.addingTimeInterval(-0.3), now: now), 0.7, accuracy: 0.001)
        XCTAssertEqual(DashboardActivity.delay(since: now.addingTimeInterval(-2), now: now), 0)
    }

    /// Draws the Live Activity's layouts to PNG files, since the CarPlay Dashboard can't be shown in the simulator.
    func testRenderLiveActivity() throws {
        let folder = ProcessInfo.processInfo.environment["MUSKEY_RENDER_DIR"].map(URL.init(fileURLWithPath:))
            ?? FileManager.default.temporaryDirectory
        let states: [(String, LiveLyricsAttributes.ContentState)] = [
            ("line", .init(line: "Drifting where the river bends", next: "Every light a little promise", shift: "+2", playing: true,
                           title: "Paper Lanterns", artist: "Ada Vale")),
            ("short", .init(line: "Hold the line", next: "Until it ends", shift: "−3", playing: true, title: "Paper Lanterns", artist: "Ada Vale")),
            ("title", .init(line: "", next: "Paper lanterns on the water", shift: "", playing: false, title: "Paper Lanterns", artist: "Ada Vale")),
        ]
        for (name, state) in states {
            for scheme in [ColorScheme.dark, .light] {
                for size in [LiveLyricsSize.small, .medium] {
                    let frame = size == .small ? CGSize(width: 170, height: 84) : CGSize(width: 370, height: 100)
                    let view = LiveLyricsView(state: state, size: size)
                        .padding(size == .small ? 10 : 0)
                        .frame(width: frame.width, height: frame.height)
                        .background(LivePalette.background)
                        .environment(\.colorScheme, scheme)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 3
                    let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
                    var data: Data?
                    traits.performAsCurrent { data = renderer.uiImage?.pngData() }
                    let url = folder.appendingPathComponent("live-\(name)-\(size)-\(scheme == .dark ? "dark" : "light").png")
                    try XCTUnwrap(data).write(to: url)
                    print("rendered \(url.path)")
                }
            }
        }
    }
}
