import CarPlay
import UIKit

/// Muskey's CarPlay screens: Home (one grid of tiles: Recents, Queue, Artists, Albums, then every album's cover, which
/// plays the album), Artists (a tap plays the artist), Albums (the same covers, which open an album's songs), an album's
/// songs, Recents, Queue, Now Playing with the five Muskey buttons, and Lyrics behind Now Playing's Up Next button.
/// The deepest path is Home, Albums, Album, Now Playing, Lyrics: the five screens CarPlay allows an audio app.
@MainActor
final class CarPlayController: NSObject {
    let model: AppModel
    let navigation: CarPlayNavigation
    let nowPlaying: CPNowPlayingTemplate

    private(set) var home: CPListTemplate!
    private(set) var albumsTemplate: CPListTemplate?
    /// Albums in the order of the last Smart or Random draw, by id, kept until the next draw.
    private var drawnAlbums: [String] = []
    /// The page of A–Z that the grids show.
    private(set) var albumPage = 0
    private(set) var artistsTemplate: CPListTemplate?
    private(set) var albumTemplate: CPListTemplate?
    private(set) var recentsTemplate: CPListTemplate?
    private(set) var queueTemplate: CPListTemplate?
    private(set) var lyricsTemplate: CPListTemplate?
    private var album: Album?
    /// The Queue screen's state: rows that a tap removes, and the songs of the last Clear, for Undo.
    private var queueRemoving = false
    private var queueCleared: [String]?
    private var lyricsItems: [(line: Int, item: CPListItem)] = []
    private var lyricsSongID: String?
    private var lyricsState: LyricsState?
    private var lyricsFirstRow = 0

    private var shown: Shown?
    private var watchers: [ChangeWatcher] = []
    private var refreshTask: Task<Void, Never>?
    /// Covers drawn at the sizes that the screens asked for, by album and size.
    private var covers: [String: UIImage] = [:]
    /// Covers asked for and not drawn yet, by the same key, and the loads waiting for a turn.
    private var coverLoads: Set<String> = []
    private var coverQueue: [(key: String, song: Song, size: CGSize)] = []
    private var coversLoading = 0
    /// Albums whose songs have no cover, which show the music note tile.
    private var noCover: Set<String> = []
    /// Reads a song's cover: the artwork store's 400 pixel cover, which fits CarPlay's largest tile on a 3x screen.
    var loadCover: (Song) async -> UIImage?

    /// What the screens show from the player, to update only what changed (the player reports ten times a second).
    private struct Shown: Equatable {
        var songID: String?
        var buttons: [Bool]
        var vocals: VocalsBadge
        var upNext: Bool
        var lyricLine: Int?
        var cursor: LyricsCursor
    }

    init(model: AppModel, navigation: CarPlayNavigation, nowPlaying: CPNowPlayingTemplate? = nil) {
        self.model = model
        self.navigation = navigation
        self.nowPlaying = nowPlaying ?? .shared
        loadCover = { [artwork = model.artwork] song in await artwork.thumbnail(for: song) }
        super.init()
    }

    func start() {
        home = CPListTemplate(title: nil, sections: homeSections())
        setGridButtons(home)
        navigation.setRootTemplate(home, animated: false, completion: nil)
        nowPlaying.upNextTitle = "Lyrics"
        nowPlaying.isAlbumArtistButtonEnabled = false
        nowPlaying.allowsMiniPlayer = true
        nowPlaying.add(self)
        let library = model.library, settings = model.settings, player = model.player
        watchers = [
            // A Mac that stops or starts answering dims or brings back its songs that have no copy on the iPhone.
            ChangeWatcher({ [weak self] in _ = library.localSongs; _ = library.macSongs; _ = library.recentIDs; _ = library.queueIDs; _ = self?.model.macStatuses }) { [weak self] in self?.scheduleRefresh() },
            ChangeWatcher({ _ = settings.lyricsScreen }) { [weak self] in self?.lyricsSettingChanged() },
            ChangeWatcher({ [weak self] in _ = self?.model.lyrics }) { [weak self] in self?.lyricsChanged() },
            ChangeWatcher({ _ = player.repeatSong; _ = player.volumes; _ = player.stemsState; _ = player.separationProgress }) { [weak self] in self?.playerChanged() },
        ]
        playerChanged()
        // The app may have been in the background since the Macs were last asked, so the car's screen doesn't offer
        // songs of a Mac that went away, or hide those of one that came back.
        if let mac = model.mac {
            for info in mac.macs { Task { _ = await mac.check(info) } }
        }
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
                        vocals: Self.vocalsBadge(player.shownStemsState),
                        upNext: model.settings.lyricsScreen && player.song != nil,
                        lyricLine: cursor.lineIndex, cursor: cursor)
        let before = shown
        shown = now
        if before?.buttons != now.buttons || before?.vocals != now.vocals || before?.songID != now.songID { updateButtons() }
        if before?.upNext != now.upNext { nowPlaying.isUpNextButtonEnabled = now.upNext }
        if before?.songID != now.songID {
            markPlaying()
            if lyricsTemplate != nil { reloadLyrics() }
        } else if before?.cursor != now.cursor {
            updateLyricsLine()
        }
    }

    /// What the Vocals button shows besides its glyph: the separation's progress in steps of 5%, or a failure.
    enum VocalsBadge: Equatable {
        case none
        case progress(Int)
        case failed
    }

    static func vocalsBadge(_ state: StemsState) -> VocalsBadge {
        switch state {
        case let .separating(progress): .progress(Int((progress * 20).rounded(.down)) * 5)
        case .failed: .failed
        case .none, .ready: .none
        }
    }

    private func updateButtons() {
        let player = model.player
        let badge = Self.vocalsBadge(player.shownStemsState)
        let buttons = CarPlayAction.allCases.map { action in
            var image = CarPlayArt.button(symbol: action.symbol, label: action.label)
            if action == .vocals {
                switch badge {
                case let .progress(percent): image = CarPlayArt.button(symbol: action.symbol, label: action.label, progress: Double(percent) / 100, scale: scale)
                // A tap tries again, like the red Vocals button on the iPhone.
                case .failed: image = CarPlayArt.button(symbol: "exclamationmark.arrow.circlepath", label: "Vocals failed, try again")
                case .none: break
                }
            }
            let button = CPNowPlayingImageButton(image: image) { [weak self] _ in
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
        let artist: String? = if case let .artist(name) = model.player.context { name } else { nil }
        for section in artistsTemplate?.sections ?? [] {
            for case let item as CPListItem in section.items { item.isPlaying = artist != nil && item.text == artist }
        }
    }

    // MARK: Home

    /// Home is one grid: Recents, Queue, Artists and Albums, then as many albums as a car screen lists, in the order
    /// that the bar's left button picks. A cover here plays its album, since that is what a drive needs most; the
    /// Albums tile opens the same covers for picking a song.
    func homeSections() -> [CPListSection] {
        gridSections([.recents, .queue, .artists, .albums] + gridAlbums().map { .album($0) }) { [weak self] tile in
            self?.open(tile)
        }
    }

    /// The Albums screen: the same covers as Home, and a tap opens an album's songs.
    func albumsSections() -> [CPListSection] {
        gridSections(gridAlbums().map { .album($0) }) { [weak self] tile in
            if case let .album(album) = tile { self?.showAlbum(album) }
        }
    }

    // MARK: Album order

    /// How many covers a grid holds: as many rows as CarPlay lists, less the four tiles at the start of Home.
    var albumsPerGrid: Int { max(1, Int(CPListTemplate.maximumItemCount) * max(1, Int(CPMaximumNumberOfGridImages)) - 4) }

    var albumPages: Int {
        let count = model.library.artists.reduce(0) { $0 + $1.albums.count }
        return max(1, (count + albumsPerGrid - 1) / albumsPerGrid)
    }

    /// The albums that the grids show: a page of A–Z (artists by name, then their albums, as on the iPhone), or the
    /// start of the last Smart or Random draw, followed by the albums that came after it.
    func gridAlbums() -> [Album] {
        let all = model.library.artists.flatMap(\.albums)
        let size = albumsPerGrid
        switch model.settings.carPlayAlbums {
        case .alphabetical:
            if albumPage >= albumPages { albumPage = 0 }
            return Array(all.dropFirst(albumPage * size).prefix(size))
        case .smart, .random:
            if drawnAlbums.isEmpty { drawnAlbums = draw(all) }
            let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let drawn = Set(drawnAlbums)
            let shown = drawnAlbums.compactMap { byID[$0] } + all.filter { !drawn.contains($0.id) }
            return Array(shown.prefix(size))
        }
    }

    private func draw(_ albums: [Album]) -> [String] {
        var random = SystemRandomNumberGenerator()
        let library = model.library
        let order = model.settings.carPlayAlbums == .smart
            ? CarPlayAlbumOrder.smart(albums, plays: { library.plays(of: $0) }, using: &random)
            : albums.shuffled(using: &random)
        return order.map(\.id)
    }

    /// The bar of Home and Albums: the order of the albums on the left; on the right, the arrows that page through
    /// A–Z, or the button that draws another Smart or Random grid.
    private func setGridButtons(_ template: CPListTemplate?) {
        guard let template else { return }
        let order = model.settings.carPlayAlbums
        let orderButton = CPBarButton(title: order.title) { [weak self] _ in
            MainActor.assumeIsolated { self?.changeAlbumOrder() }
        }
        var trailing: [CPBarButton] = []
        switch order {
        case .alphabetical:
            if albumPages > 1 {
                trailing.append(CPBarButton(image: UIImage(systemName: "chevron.backward")!) { [weak self] _ in
                    MainActor.assumeIsolated { self?.turnAlbumPage(-1) }
                })
                trailing.append(CPBarButton(image: UIImage(systemName: "chevron.forward")!) { [weak self] _ in
                    MainActor.assumeIsolated { self?.turnAlbumPage(1) }
                })
            }
        case .smart, .random:
            trailing.append(CPBarButton(image: UIImage(systemName: "shuffle")!) { [weak self] _ in
                MainActor.assumeIsolated { self?.drawAlbumsAgain() }
            })
        }
        template.leadingNavigationBarButtons = [orderButton]
        template.trailingNavigationBarButtons = trailing
    }

    /// The next order: A–Z, Smart, Random, then A–Z again.
    func changeAlbumOrder() {
        model.settings.carPlayAlbums = model.settings.carPlayAlbums.next
        albumPage = 0
        drawnAlbums = []
        refreshGrids()
    }

    /// The next or previous page of A–Z, going round from the last page to the first.
    func turnAlbumPage(_ step: Int) {
        let pages = albumPages
        albumPage = ((albumPage + step) % pages + pages) % pages
        refreshGrids()
    }

    func drawAlbumsAgain() {
        drawnAlbums = []
        refreshGrids()
    }

    private func refreshGrids() {
        home.updateSections(homeSections())
        setGridButtons(home)
        albumsTemplate?.updateSections(albumsSections())
        setGridButtons(albumsTemplate)
    }

    /// CarPlay takes up to `CPMaximumNumberOfGridImages` tiles in one image row and wraps them over as many lines as its
    /// width needs, so a grid is made of rows of that many tiles with no headers between them.
    private func gridSections(_ tiles: [HomeTile], open: @escaping (HomeTile) -> Void) -> [CPListSection] {
        let perRow = max(1, Int(CPMaximumNumberOfGridImages))
        let rows = stride(from: 0, to: tiles.count, by: perRow).prefix(Int(CPListTemplate.maximumItemCount)).map { start in
            let slice = Array(tiles[start ..< min(start + perRow, tiles.count)])
            let row = CPListImageRowItem(text: nil, imageGridElements: slice.map(homeElement), allowsMultipleLines: true)
            row.listImageRowHandler = { _, index, done in
                MainActor.assumeIsolated {
                    if slice.indices.contains(index) { open(slice[index]) }
                }
                done()
            }
            return row as any CPListTemplateItem
        }
        return [CPListSection(items: rows)]
    }

    enum HomeTile {
        case recents, queue, artists, albums
        case album(Album)
    }

    private func homeElement(_ tile: HomeTile) -> CPListImageRowItemImageGridElement {
        let size = CPListImageRowItemImageGridElement.maximumImageSize
        switch tile {
        case .recents:
            return CPListImageRowItemImageGridElement(image: CarPlayArt.tile(symbol: "clock.arrow.circlepath", size: size, scale: scale),
                                                      imageShape: .roundedRectangle, title: "Recents", accessorySymbolName: nil)
        case .queue:
            let queue = CPListImageRowItemImageGridElement(image: CarPlayArt.tile(symbol: "list.bullet", size: size, scale: scale),
                                                           imageShape: .roundedRectangle, title: "Queue", accessorySymbolName: nil)
            queue.isEnabled = !model.library.queue.isEmpty
            return queue
        case .artists:
            return CPListImageRowItemImageGridElement(image: CarPlayArt.tile(symbol: "person.2", size: size, scale: scale),
                                                      imageShape: .roundedRectangle, title: "Artists", accessorySymbolName: nil)
        case .albums:
            return CPListImageRowItemImageGridElement(image: CarPlayArt.tile(symbol: "square.stack", size: size, scale: scale),
                                                      imageShape: .roundedRectangle, title: "Albums", accessorySymbolName: nil)
        case let .album(album):
            let element = albumElement(album)
            element.accessibilityLabel = "\(album.title), \(album.artist)"
            return element
        }
    }

    private func open(_ tile: HomeTile) {
        switch tile {
        case .recents: showRecents()
        case .queue: showQueue()
        case .artists: showArtists()
        case .albums: showAlbums()
        case let .album(album): playAlbum(album)
        }
    }

    /// Plays an album from its first song that can play. An album that already plays only shows Now Playing, as on the
    /// iPhone.
    func playAlbum(_ album: Album) {
        if model.player.song?.albumID == album.id {
            showNowPlaying()
            return
        }
        guard let first = album.songs.first(where: model.canPlay) else { return }
        play(first, context: .album(id: album.id))
    }

    /// Plays all of an artist's albums from the first song that can play. An artist that already plays only shows Now
    /// Playing.
    func playArtist(_ name: String) {
        if model.player.context == .artist(name: name), model.player.song != nil {
            showNowPlaying()
            return
        }
        guard let first = model.library.songs(ofArtist: name).first(where: model.canPlay) else { return }
        play(first, context: .artist(name: name))
    }

    /// An album, or a song, that only a Mac that doesn't answer can play shows dimmed, and a tap does nothing.
    private func albumElement(_ album: Album) -> CPListImageRowItemImageGridElement {
        let size = CPListImageRowItemImageGridElement.maximumImageSize
        let element = CPListImageRowItemImageGridElement(image: cover(for: album.coverSong, size: size), imageShape: .roundedRectangle,
                                                         title: album.title, accessorySymbolName: nil)
        element.isEnabled = album.songs.contains(where: model.canPlay)
        return element
    }

    // MARK: Lists

    func showAlbums() {
        let template = CPListTemplate(title: "Albums", sections: albumsSections())
        setGridButtons(template)
        albumsTemplate = template
        push(template)
    }

    func showArtists() {
        let template = CPListTemplate(title: "Artists", sections: [artistsSection()])
        artistsTemplate = template
        markPlaying()
        push(template)
    }

    private func artistsSection() -> CPListSection {
        let size = CPListItem.maximumImageSize
        let items = model.library.artists.prefix(Int(CPListTemplate.maximumItemCount)).map { artist in
            let count = artist.albums.count
            let item = CPListItem(text: artist.name, detailText: count == 1 ? "1 album" : "\(count) albums",
                                  image: cover(for: artist.albums.first?.coverSong, size: size))
            item.isEnabled = artist.albums.contains { $0.songs.contains(where: model.canPlay) }
            item.handler = { [weak self] _, done in
                MainActor.assumeIsolated { self?.playArtist(artist.name) }
                done()
            }
            return item
        }
        return CPListSection(items: Array(items))
    }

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
        queueRemoving = false
        queueCleared = nil
        let template = CPListTemplate(title: "Queue", sections: [])
        template.emptyViewTitleVariants = ["Queue empty"]
        queueTemplate = template
        updateQueue()
        push(template)
    }

    /// The Queue's rows and the buttons in its title bar: Remove and Clear, Done while a tap on a row removes it, and Undo
    /// right after a Clear, until something is queued again.
    private func updateQueue() {
        guard let template = queueTemplate else { return }
        let ids = model.library.queueIDs
        if !ids.isEmpty { queueCleared = nil }
        if ids.isEmpty { queueRemoving = false }
        template.updateSections(ids.isEmpty ? [] : [queueSection(ids)])
        func button(_ title: String, _ action: @escaping (CarPlayController) -> Void) -> CPBarButton {
            CPBarButton(title: title) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            }
        }
        let buttons: [CPBarButton]
        if queueCleared != nil {
            buttons = [button("Undo") { $0.undoClearQueue() }]
        } else if queueRemoving {
            buttons = [button("Done") { $0.setQueueRemoving(false) }]
        } else if ids.isEmpty {
            buttons = []
        } else {
            buttons = [button("Remove") { $0.setQueueRemoving(true) }, button("Clear") { $0.clearQueue() }]
        }
        template.trailingNavigationBarButtons = buttons
    }

    /// One row for each song of the Queue, by its place in the Queue, since a song can be queued twice.
    private func queueSection(_ ids: [String]) -> CPListSection {
        let size = CPListItem.maximumImageSize
        let rows = ids.enumerated().compactMap { index, id in model.library.song(id: id).map { (index, $0) } }
        let items = rows.prefix(Int(CPListTemplate.maximumItemCount)).map { index, song in
            let item = songItem(song, detail: song.artist, image: cover(for: song, size: size), context: .queue)
            let removing = queueRemoving
            if removing {
                item.setAccessoryImage(UIImage(systemName: "minus.circle"))
                // A song that waits for its Mac can still be taken out of the Queue.
                item.isEnabled = true
            }
            item.handler = { [weak self] _, done in
                MainActor.assumeIsolated {
                    if removing { self?.removeFromQueue(at: index, id: song.id) } else { self?.playFromQueue(at: index, song) }
                }
                done()
            }
            return item
        }
        return CPListSection(items: items)
    }

    /// Plays a song of the Queue. The songs before it are skipped and leave the Queue, except the ones that wait for a
    /// Mac that doesn't answer.
    func playFromQueue(at index: Int, _ song: Song) {
        let library = model.library
        if library.queueIDs.indices.contains(index), library.queueIDs[index] == song.id { model.player.dropQueue(before: index) }
        play(song, context: .queue)
    }

    func removeFromQueue(at index: Int, id: String) {
        let library = model.library
        guard library.queueIDs.indices.contains(index), library.queueIDs[index] == id else { return }
        library.queueIDs.remove(at: index)
        updateQueue()
    }

    func setQueueRemoving(_ on: Bool) {
        queueRemoving = on
        updateQueue()
    }

    func undoClearQueue() {
        guard let cleared = queueCleared else { return }
        queueCleared = nil
        model.library.queueIDs = cleared
        updateQueue()
    }

    func clearQueue() {
        let before = model.library.queueIDs
        guard !before.isEmpty else { return }
        model.library.queueIDs = []
        queueCleared = before
        queueRemoving = false
        updateQueue()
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
        item.isEnabled = model.canPlay(song)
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
        // CarPlay raises an exception past five screens for audio apps; the deepest path here is exactly five.
        guard navigation.templates.count < 5 else { return }
        navigation.pushTemplate(template, animated: true, completion: nil)
    }

    // MARK: Lyrics

    /// The song's lines, one row each, from the line before the one being sung. CarPlay gives an audio app no way to
    /// draw its own screen or to scroll a list, so the list is rebuilt from that row at each new line and moves on with
    /// the song. It has no header, which would leave room for only a few rows on a car screen.
    func showLyrics() {
        guard model.settings.lyricsScreen, model.player.song != nil else { return }
        if let lyricsTemplate, navigation.templates.contains(where: { $0 === lyricsTemplate }) { return }
        let template = CPListTemplate(title: "Lyrics", sections: [])
        template.emptyViewTitleVariants = ["Lyrics unavailable"]
        lyricsTemplate = template
        reloadLyrics()
        push(template)
    }

    /// Rebuilds the rows for the song's lyrics: a new song, its lyrics arrived, or a new line started.
    private func reloadLyrics() {
        guard let template = lyricsTemplate else { return }
        let current = model.lyricsCursor.lineIndex
        let rows = LyricsScreen.rows(model.lyrics.lines)
        let first = LyricsScreen.firstRow(rows, current: current)
        lyricsFirstRow = first
        lyricsItems = rows.dropFirst(first).prefix(Int(CPListTemplate.maximumItemCount)).map { row in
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
        // Lyrics that no source has show their progress while they are written by ear, in steps of 5%.
        if case let .writing(progress) = model.lyrics {
            template.emptyViewTitleVariants = ["Transcribing lyrics"]
            template.emptyViewSubtitleVariants = progress.map { ["\(Int(($0 * 20).rounded(.down)) * 5)%"] } ?? []
        } else {
            template.emptyViewTitleVariants = ["Lyrics unavailable"]
            template.emptyViewSubtitleVariants = []
        }
        template.updateSections(lyricsItems.isEmpty ? [] : [CPListSection(items: lyricsItems.map(\.item))])
    }

    /// A new line: the list starts again from the row before it.
    private func updateLyricsLine() {
        guard lyricsTemplate != nil else { return }
        let current = model.lyricsCursor.lineIndex
        if LyricsScreen.firstRow(LyricsScreen.rows(model.lyrics.lines), current: current) != lyricsFirstRow {
            reloadLyrics()
            return
        }
        for (line, item) in lyricsItems where item.isPlaying != (line == current) { item.isPlaying = line == current }
    }

    private func seek(to time: TimeInterval) {
        model.player.seek(to: time)
        playerChanged()
    }

    private func lyricsChanged() {
        if lyricsTemplate != nil, lyricsState != model.lyrics, Self.carPlayShows(model.lyrics) != Self.carPlayShows(lyricsState) {
            reloadLyrics()
        }
        playerChanged()
    }

    /// What the CarPlay lyrics screen shows for a state: the progress of written lyrics moves in steps of 5%, so a
    /// change of 1% doesn't rebuild the screen.
    private static func carPlayShows(_ state: LyricsState?) -> LyricsState? {
        guard case let .writing(progress?) = state else { return state }
        return .writing((progress * 20).rounded(.down) / 20)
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
        setGridButtons(home)
        albumsTemplate?.updateSections(albumsSections())
        setGridButtons(albumsTemplate)
        artistsTemplate?.updateSections([artistsSection()])
        if artistsTemplate != nil { markPlaying() }
        if let template = albumTemplate, let id = album?.id {
            if let album = model.library.album(id: id) {
                self.album = album
                template.updateSections([albumSection(album)])
                template.listHeader = albumHeader(album)
            }
        }
        recentsTemplate?.updateSections([songsSection(model.library.recents, context: .recents)])
        updateQueue()
    }

    private func dropClosedTemplates() {
        let open = navigation.templates
        func isOpen(_ t: CPTemplate?) -> Bool { t.map { t in open.contains { $0 === t } } ?? false }
        if !isOpen(albumsTemplate) { albumsTemplate = nil }
        if !isOpen(artistsTemplate) { artistsTemplate = nil }
        if !isOpen(albumTemplate) { albumTemplate = nil; album = nil }
        if !isOpen(recentsTemplate) { recentsTemplate = nil }
        if !isOpen(queueTemplate) { queueTemplate = nil }
        if !isOpen(lyricsTemplate) { lyricsTemplate = nil; lyricsItems = [] }
    }

    // MARK: Covers

    private var scale: CGFloat { max(1, navigation.carTraitCollection.displayScale) }
    private var thumbnailSize: CGSize { CPThumbnailImage.maximumImageSize(forAspectRatio: 1) }

    /// The song's album cover at `size`, or a placeholder while it loads (the lists refresh once it arrives).
    ///
    /// Each cover is drawn once per size and kept here, not read again from the artwork store's memory cache: that cache
    /// holds a dozen large covers, and a grid of every album asks for all of them at once.
    private func cover(for song: Song?, size: CGSize) -> UIImage {
        let placeholder = { CarPlayArt.tile(symbol: "music.note", size: size, scale: self.scale) }
        guard let song else { return placeholder() }
        let key = "\(song.albumID)@\(Int(size.width))x\(Int(size.height))"
        if let image = covers[key] { return image }
        if !noCover.contains(song.albumID), coverLoads.insert(key).inserted {
            coverQueue.append((key, song, size))
            loadCovers()
        }
        return placeholder()
    }

    /// Loads the waiting covers three at a time, so a grid of every album doesn't decode them all at once.
    private func loadCovers() {
        while coversLoading < 3, !coverQueue.isEmpty {
            let job = coverQueue.removeFirst()
            coversLoading += 1
            Task { [weak self, loadCover] in
                let image = await loadCover(job.song)
                guard let self else { return }
                coversLoading -= 1
                coverLoads.remove(job.key)
                if let image {
                    covers[job.key] = CarPlayArt.cover(image, size: job.size, scale: scale)
                    scheduleRefresh()
                } else if job.song.isLocal || model.macStatuses[job.song.macID ?? ""] == .connected {
                    // A Mac that doesn't answer wasn't asked, so its covers are asked again once it answers.
                    noCover.insert(job.song.albumID)
                }
                loadCovers()
            }
        }
    }

    /// Covers that are loading or waiting, for tests.
    var coversPending: Int { coverLoads.count }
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
