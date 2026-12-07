import CarPlay
import UIKit

/// Muskey's CarPlay screens: Home (Recents and Queue tiles, then album covers under artist names), an album's songs,
/// Recents, Queue, Now Playing with the five Muskey buttons, and Lyrics behind Now Playing's Up Next button.
/// The deepest path is Home, Album, Now Playing, Lyrics: four of the five screens CarPlay allows an audio app.
@MainActor
final class CarPlayController: NSObject {
    let model: AppModel
    let navigation: CarPlayNavigation
    let nowPlaying: CPNowPlayingTemplate

    private(set) var home: CPListTemplate!
    private(set) var albumTemplate: CPListTemplate?
    private(set) var recentsTemplate: CPListTemplate?
    private(set) var queueTemplate: CPListTemplate?
    private(set) var lyricsTemplate: CPListTemplate?
    private var album: Album?
    private var lyricsItems: [(line: Int, item: CPListItem)] = []
    private var lyricsSongID: String?
    private var lyricsState: LyricsState?

    private var shown: Shown?
    private var watchers: [ChangeWatcher] = []
    private var refreshTask: Task<Void, Never>?
    private var coverLoads: Set<String> = []
    private var covers: [String: UIImage] = [:]

    /// What the screens show from the player, to update only what changed (the player reports ten times a second).
    private struct Shown: Equatable {
        var songID: String?
        var buttons: [Bool]
        var upNext: Bool
        var lyricLine: Int?
        var cursor: LyricsCursor
    }

    init(model: AppModel, navigation: CarPlayNavigation, nowPlaying: CPNowPlayingTemplate? = nil) {
        self.model = model
        self.navigation = navigation
        self.nowPlaying = nowPlaying ?? .shared
        super.init()
    }

    func start() {
        home = CPListTemplate(title: nil, sections: homeSections())
        navigation.setRootTemplate(home, animated: false, completion: nil)
        nowPlaying.upNextTitle = "Lyrics"
        nowPlaying.isAlbumArtistButtonEnabled = false
        nowPlaying.allowsMiniPlayer = true
        nowPlaying.add(self)
        let library = model.library, settings = model.settings, player = model.player
        watchers = [
            ChangeWatcher({ _ = library.localSongs; _ = library.macSongs; _ = library.recentIDs; _ = library.queueIDs }) { [weak self] in self?.scheduleRefresh() },
            ChangeWatcher({ _ = settings.lyricsScreen }) { [weak self] in self?.lyricsSettingChanged() },
            ChangeWatcher({ [weak self] in _ = self?.model.lyrics }) { [weak self] in self?.lyricsChanged() },
            ChangeWatcher({ _ = player.repeatSong; _ = player.volumes; _ = player.stemsState }) { [weak self] in self?.playerChanged() },
        ]
        playerChanged()
    }

    func invalidate() {
        watchers.forEach { $0.cancel() }
        watchers = []
        refreshTask?.cancel()
        nowPlaying.remove(self)
    }

    // MARK: Player

    /// Called on every change of the player (`AppModel.observers`) and of the settings that the screens show.
    func playerChanged() {
        let player = model.player
        let cursor = model.lyricsCursor
        let now = Shown(songID: player.song?.id,
                        buttons: CarPlayAction.allCases.flatMap { [$0.isEnabled(player), $0.isSelected(player)] } + [player.semitones == 0],
                        upNext: model.settings.lyricsScreen && player.song != nil,
                        lyricLine: cursor.lineIndex, cursor: cursor)
        let before = shown
        shown = now
        if before?.buttons != now.buttons || before?.songID != now.songID { updateButtons() }
        if before?.upNext != now.upNext { nowPlaying.isUpNextButtonEnabled = now.upNext }
        if before?.songID != now.songID {
            markPlaying()
            if lyricsTemplate != nil { reloadLyrics() }
        } else if before?.cursor != now.cursor {
            updateLyricsLine()
        }
    }

    private func updateButtons() {
        let player = model.player
        let buttons = CarPlayAction.allCases.map { action in
            let button = CPNowPlayingImageButton(image: CarPlayArt.button(symbol: action.symbol, label: action.label)) { [weak self] _ in
                MainActor.assumeIsolated { self?.perform(action) }
            }
            button.isEnabled = action.isEnabled(player)
            button.isSelected = action.isSelected(player)
            return button
        }
        nowPlaying.updateNowPlayingButtons(buttons)
    }

    func perform(_ action: CarPlayAction) {
        action.perform(on: model.player)
        playerChanged()
    }

    /// Marks the song that plays in the lists that are open.
    private func markPlaying() {
        let id = model.player.song?.id
        for template in [albumTemplate, recentsTemplate, queueTemplate].compactMap({ $0 }) {
            for section in template.sections {
                for case let item as CPListItem in section.items { item.isPlaying = (item.userInfo as? String) == id && id != nil }
            }
        }
    }

    // MARK: Home

    func homeSections() -> [CPListSection] {
        let size = CPListImageRowItemImageGridElement.maximumImageSize
        let recents = CPListImageRowItemImageGridElement(image: CarPlayArt.tile(symbol: "clock.arrow.circlepath", size: size, scale: scale),
                                                         imageShape: .roundedRectangle, title: "Recents", accessorySymbolName: nil)
        let queue = CPListImageRowItemImageGridElement(image: CarPlayArt.tile(symbol: "list.bullet", size: size, scale: scale),
                                                       imageShape: .roundedRectangle, title: "Queue", accessorySymbolName: nil)
        queue.isEnabled = !model.library.queue.isEmpty
        let tiles = CPListImageRowItem(text: nil, imageGridElements: [recents, queue], allowsMultipleLines: false)
        tiles.listImageRowHandler = { [weak self] _, index, done in
            MainActor.assumeIsolated {
                if index == 0 { self?.showRecents() } else { self?.showQueue() }
            }
            done()
        }
        var sections = [CPListSection(items: [tiles])]
        let perRow = max(1, Int(CPMaximumNumberOfGridImages))
        for artist in model.library.artists {
            let rows = stride(from: 0, to: artist.albums.count, by: perRow).map { start in
                let albums = Array(artist.albums[start ..< min(start + perRow, artist.albums.count)])
                let row = CPListImageRowItem(text: nil, imageGridElements: albums.map(albumElement), allowsMultipleLines: true)
                row.listImageRowHandler = { [weak self] _, index, done in
                    MainActor.assumeIsolated {
                        if albums.indices.contains(index) { self?.showAlbum(albums[index]) }
                    }
                    done()
                }
                return row as any CPListTemplateItem
            }
            sections.append(CPListSection(items: rows, header: artist.name, sectionIndexTitle: artist.name.first.map { String($0).uppercased() }))
        }
        return Array(sections.prefix(max(1, Int(CPListTemplate.maximumSectionCount))))
    }

    private func albumElement(_ album: Album) -> CPListImageRowItemImageGridElement {
        let size = CPListImageRowItemImageGridElement.maximumImageSize
        return CPListImageRowItemImageGridElement(image: cover(for: album.coverSong, size: size), imageShape: .roundedRectangle,
                                                  title: album.title, accessorySymbolName: nil)
    }

    // MARK: Lists

    func showAlbum(_ album: Album) {
        self.album = album
        let template = CPListTemplate(title: nil, listHeader: albumHeader(album), sections: [albumSection(album)], assistantCellConfiguration: nil)
        albumTemplate = template
        push(template)
    }

    private func albumHeader(_ album: Album) -> CPListTemplateDetailsHeader {
        let thumbnail = CPThumbnailImage(image: cover(for: album.coverSong, size: thumbnailSize))
        return CPListTemplateDetailsHeader(thumbnail: thumbnail, title: album.title, subtitle: album.artist, actionButtons: [])
    }

    private func albumSection(_ album: Album) -> CPListSection {
        CPListSection(items: album.songs.map { songItem($0, detail: nil, image: nil, context: .album(id: album.id)) })
    }

    func showRecents() {
        let template = CPListTemplate(title: "Recents", sections: [songsSection(model.library.recents, context: .recents)])
        recentsTemplate = template
        push(template)
    }

    func showQueue() {
        let template = CPListTemplate(title: "Queue", sections: [songsSection(model.library.queue, context: .queue)])
        queueTemplate = template
        push(template)
    }

    private func songsSection(_ songs: [Song], context: PlaybackContext) -> CPListSection {
        let size = CPListItem.maximumImageSize
        let items = songs.prefix(Int(CPListTemplate.maximumItemCount)).map { song in
            songItem(song, detail: song.artist, image: cover(for: song, size: size), context: context)
        }
        return CPListSection(items: items)
    }

    private func songItem(_ song: Song, detail: String?, image: UIImage?, context: PlaybackContext) -> CPListItem {
        let item = CPListItem(text: song.title, detailText: detail, image: image)
        item.userInfo = song.id
        item.isPlaying = song.id == model.player.song?.id
        item.playingIndicatorLocation = .trailing
        item.handler = { [weak self] _, done in
            MainActor.assumeIsolated { self?.play(song, context: context) }
            done()
        }
        return item
    }

    func play(_ song: Song, context: PlaybackContext) {
        let player = model.player
        Task { await player.play(song, context: context) }
        showNowPlaying()
    }

    func showNowPlaying() {
        if navigation.topTemplate === nowPlaying { return }
        if navigation.templates.contains(where: { $0 === nowPlaying }) {
            navigation.pop(to: nowPlaying, animated: true, completion: nil)
        } else {
            push(nowPlaying)
        }
    }

    private func push(_ template: CPTemplate) {
        // CarPlay raises an exception past five screens for audio apps; every path here stays at four.
        guard navigation.templates.count < 5 else { return }
        navigation.pushTemplate(template, animated: true, completion: nil)
    }

    // MARK: Lyrics

    func showLyrics() {
        guard model.settings.lyricsScreen, model.player.song != nil else { return }
        if let lyricsTemplate, navigation.templates.contains(where: { $0 === lyricsTemplate }) { return }
        let template = CPListTemplate(title: "Lyrics", listHeader: lyricsHeader(), sections: [], assistantCellConfiguration: nil)
        template.emptyViewTitleVariants = ["Lyrics unavailable"]
        lyricsTemplate = template
        reloadLyrics()
        push(template)
    }

    private func lyricsHeader() -> CPListTemplateDetailsHeader {
        let song = model.player.song
        let header = CPListTemplateDetailsHeader(thumbnail: CPThumbnailImage(image: cover(for: song, size: thumbnailSize)),
                                                 title: song?.title, subtitle: song?.artist,
                                                 bodyVariants: LyricsScreen.headerBody(model.lyricsCursor), actionButtons: [])
        return header
    }

    /// Rebuilds the rows for the song's lyrics (a new song, or its lyrics arrived).
    private func reloadLyrics() {
        guard let template = lyricsTemplate else { return }
        let lines = model.lyrics.lines
        let current = model.lyricsCursor.lineIndex
        lyricsItems = LyricsScreen.rows(lines).prefix(Int(CPListTemplate.maximumItemCount)).map { row in
            let item = CPListItem(text: row.text, detailText: nil)
            item.isPlaying = row.line == current
            item.playingIndicatorLocation = .leading
            let time = row.time
            item.handler = { [weak self] _, done in
                MainActor.assumeIsolated { self?.seek(to: time) }
                done()
            }
            return (row.line, item)
        }
        lyricsSongID = model.player.song?.id
        lyricsState = model.lyrics
        template.showsSpinnerWhileEmpty = model.lyrics == .loading
        template.updateSections(lyricsItems.isEmpty ? [] : [CPListSection(items: lyricsItems.map(\.item))])
        template.listHeader = lyricsHeader()
    }

    /// Moves the playing mark and the header to the line being sung.
    private func updateLyricsLine() {
        guard let template = lyricsTemplate else { return }
        let current = model.lyricsCursor.lineIndex
        for (line, item) in lyricsItems where item.isPlaying != (line == current) { item.isPlaying = line == current }
        template.listHeader = lyricsHeader()
    }

    private func seek(to time: TimeInterval) {
        model.player.seek(to: time)
        playerChanged()
    }

    private func lyricsChanged() {
        if lyricsTemplate != nil, lyricsState != model.lyrics { reloadLyrics() }
        playerChanged()
    }

    private func lyricsSettingChanged() {
        playerChanged()
        guard !model.settings.lyricsScreen, let lyricsTemplate,
              let i = navigation.templates.firstIndex(where: { $0 === lyricsTemplate }), i > 0 else { return }
        navigation.pop(to: navigation.templates[i - 1], animated: true, completion: nil)
        self.lyricsTemplate = nil
    }

    // MARK: Refresh

    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.refreshLists()
        }
    }

    /// Rebuilds the lists from the library: songs scanned or synced, Recents and the Queue changed, covers arrived.
    func refreshLists() {
        dropClosedTemplates()
        home.updateSections(homeSections())
        if let template = albumTemplate, let id = album?.id {
            if let album = model.library.album(id: id) {
                self.album = album
                template.updateSections([albumSection(album)])
                template.listHeader = albumHeader(album)
            }
        }
        recentsTemplate?.updateSections([songsSection(model.library.recents, context: .recents)])
        queueTemplate?.updateSections([songsSection(model.library.queue, context: .queue)])
        if lyricsTemplate != nil { lyricsTemplate?.listHeader = lyricsHeader() }
    }

    private func dropClosedTemplates() {
        let open = navigation.templates
        func isOpen(_ t: CPTemplate?) -> Bool { t.map { t in open.contains { $0 === t } } ?? false }
        if !isOpen(albumTemplate) { albumTemplate = nil; album = nil }
        if !isOpen(recentsTemplate) { recentsTemplate = nil }
        if !isOpen(queueTemplate) { queueTemplate = nil }
        if !isOpen(lyricsTemplate) { lyricsTemplate = nil; lyricsItems = [] }
    }

    // MARK: Covers

    private var scale: CGFloat { max(1, navigation.carTraitCollection.displayScale) }
    private var thumbnailSize: CGSize { CPThumbnailImage.maximumImageSize(forAspectRatio: 1) }

    /// The song's album cover at `size`, or a placeholder while it loads (the lists refresh once it arrives).
    private func cover(for song: Song?, size: CGSize) -> UIImage {
        let placeholder = { CarPlayArt.tile(symbol: "music.note", size: size, scale: self.scale) }
        guard let song else { return placeholder() }
        let key = "\(song.albumID)@\(Int(size.width))x\(Int(size.height))"
        if let image = covers[key] { return image }
        guard let image = model.artwork.cached(song) else {
            if coverLoads.insert(song.albumID).inserted {
                Task { [weak self] in
                    if await self?.model.artwork.image(for: song) != nil { self?.scheduleRefresh() }
                }
            }
            return placeholder()
        }
        let drawn = CarPlayArt.cover(image, size: size, scale: scale)
        covers[key] = drawn
        return drawn
    }
}

extension CarPlayController: CPNowPlayingTemplateObserver {
    nonisolated func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        MainActor.assumeIsolated { showLyrics() }
    }
}

extension CarPlayController: CPInterfaceControllerDelegate {
    nonisolated func templateDidDisappear(_ aTemplate: CPTemplate, animated: Bool) {
        MainActor.assumeIsolated { dropClosedTemplates() }
    }
}
