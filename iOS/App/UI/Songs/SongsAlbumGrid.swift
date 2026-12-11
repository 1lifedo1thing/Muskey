import SwiftUI

/// The albums as vinyl sleeves in a grid that fills the width. In A–Z they are sorted by artist, and a library of more
/// than 24 albums is split under the first letters of its artists, which the index on the right edge jumps to, with
/// folders of songs without tags last. Smart and Random show one Albums section in the order of the last draw. The
/// first heading picks the order, as in CarPlay. A tap on a sleeve plays the album, and a long press opens its songs
/// under its row, which the list then scrolls to the top so they start on screen. The Album view setting can show the
/// vinyl cabinet in place of the grid, in any order.
struct SongsAlbumGrid: View {
    let state: SongsState
    /// The width of a row of the list, which the first row measures.
    @Binding var width: CGFloat
    @Environment(AppModel.self) private var model

    var body: some View {
        let layout = SongsSleeveLayout(width: width)
        let groups = model.settings.songsAlbums == .alphabetical
            ? SongsAlbumGroup.groups(model.library.artists)
            : SongsAlbumGroup.drawn(state.orderedAlbums())
        let first = groups.first?.id
        ForEach(groups) { group in
            let rows = group.rows(of: layout.columns)
            let open = rows.firstIndex { row in row.albums.contains { $0.id == state.expandedAlbumID } }
            Section {
                sleeveRows(rows.prefix(open.map { $0 + 1 } ?? rows.count), layout: layout)
            } header: {
                SongsHeader(group.title) {
                    if group.id == first { SongsAlbumOrderControls(state: state) }
                }
            }
            .sectionIndexLabel(group.indexLabel)
            .listSectionSpacing(.compact)
            // The open album's songs go under the row that holds its sleeve, and the rows after it follow them.
            if let open, let album = rows[open].albums.first(where: { $0.id == state.expandedAlbumID }) {
                openAlbumSongs(album)
                if open + 1 < rows.count {
                    Section {
                        sleeveRows(rows.suffix(from: open + 1), layout: layout)
                    }
                }
            }
        }
    }

    /// The id of the row of sleeves that holds an album, for a list `width` wide.
    @MainActor static func row(of albumID: String, state: SongsState, model: AppModel, width: CGFloat) -> String? {
        let layout = SongsSleeveLayout(width: width)
        let groups = model.settings.songsAlbums == .alphabetical
            ? SongsAlbumGroup.groups(model.library.artists)
            : SongsAlbumGroup.drawn(state.orderedAlbums())
        for group in groups {
            if let row = group.rows(of: layout.columns).first(where: { $0.albums.contains { $0.id == albumID } }) { return row.id }
        }
        return nil
    }

    /// The songs of the open album, under the row of sleeves that holds it.
    private func openAlbumSongs(_ album: Album) -> some View {
        Section {
            SongsAlbumSongs(album: album, state: state, rowBackground: Theme.card)
        } header: {
            SongsOpenAlbumHeader(album: album, state: state)
        }
    }

    /// The rows of one section. The list rounds the corners of a section's first and last rows, so those get more
    /// room above or below, which keeps the sleeves and the titles clear of the rounding.
    private func sleeveRows(_ rows: ArraySlice<SongsSleeveRowItems>, layout: SongsSleeveLayout) -> some View {
        ForEach(rows) { row in
            SongsSleeveRow(row: row, layout: layout, state: state, width: $width,
                           top: row.id == rows.first?.id ? 14 : 5, bottom: row.id == rows.last?.id ? 18 : 5)
                .id(SongsSleeveRowItems.scrollID(row.id))
        }
    }
}

/// The albums under one heading of the grid: a letter, Untagged, or Albums for a small library.
struct SongsAlbumGroup: Identifiable {
    var title: String
    var indexLabel: String?
    var albums: [Album]

    var id: String { title }

    /// Up to this many albums show under one Albums heading, without letters.
    static let unlettered = 24

    static func groups(_ artists: [(name: String, albums: [Album])]) -> [SongsAlbumGroup] {
        let albums = artists.flatMap(\.albums)
        guard albums.count > unlettered else { return albums.isEmpty ? [] : [SongsAlbumGroup(title: "Albums", albums: albums)] }
        var groups: [SongsAlbumGroup] = []
        for artist in artists {
            let untagged = artist.albums.allSatisfy(\.untagged)
            let title = untagged ? "Untagged" : letter(of: artist.name)
            if let last = groups.indices.last, groups[last].title == title {
                groups[last].albums += artist.albums
            } else {
                groups.append(SongsAlbumGroup(title: title, indexLabel: untagged ? nil : title, albums: artist.albums))
            }
        }
        return groups
    }

    /// The first letter of a name without its accent, as the index shows it: Ș is under S, and digits under #.
    static func letter(of name: String) -> String {
        guard let first = name.trimmingCharacters(in: .whitespaces).first else { return "#" }
        let letter = String(first).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).uppercased()
        return letter.first?.isLetter == true ? letter : "#"
    }

    /// Smart and Random: every album under one heading, in the order of the draw.
    static func drawn(_ albums: [Album]) -> [SongsAlbumGroup] {
        albums.isEmpty ? [] : [SongsAlbumGroup(title: "Albums", albums: albums)]
    }

    func rows(of columns: Int) -> [SongsSleeveRowItems] {
        stride(from: 0, to: albums.count, by: columns).map { SongsSleeveRowItems(albums: Array(albums[$0 ..< min($0 + columns, albums.count)])) }
    }
}

/// The albums of one row of the grid.
struct SongsSleeveRowItems: Identifiable {
    var albums: [Album]
    var id: String { albums.first?.id ?? "" }

    /// The id that the list scrolls to, for the row whose first album has this id.
    static func scrollID(_ id: String) -> String { "sleeve-row." + id }
}

/// The size of the sleeves: as many columns as fit, at least three, and each sleeve as wide as its column allows once
/// the room for the record beside it is left.
struct SongsSleeveLayout {
    let columns: Int
    let tile: CGFloat
    let sleeve: CGFloat

    static let gutter: CGFloat = 10
    static let smallestTile: CGFloat = 112
    /// The share of a sleeve's width that the record shows beside it, resting and pulled out.
    static let restingPeek: CGFloat = 0.08
    static let pulledPeek: CGFloat = 0.18

    /// `width` is the width of a row of the list, the same as its cards, or 0 before a row measured it.
    init(width: CGFloat) {
        let room = width > 0 ? width : 3 * Self.smallestTile + 2 * Self.gutter
        columns = max(3, Int((room + Self.gutter) / (Self.smallestTile + Self.gutter)))
        tile = (room - Self.gutter * CGFloat(columns - 1)) / CGFloat(columns)
        sleeve = tile / (1 + Self.pulledPeek)
    }
}

/// One row of sleeves, as wide as the cards of the list, so the grid lines up with the rows above and below it.
private struct SongsSleeveRow: View {
    let row: SongsSleeveRowItems
    let layout: SongsSleeveLayout
    let state: SongsState
    @Binding var width: CGFloat
    var top: CGFloat = 5
    var bottom: CGFloat = 5

    var body: some View {
        HStack(alignment: .top, spacing: SongsSleeveLayout.gutter) {
            ForEach(row.albums) { album in
                SongsSleeveTile(album: album, rowID: row.id, layout: layout, state: state)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measured in
            if abs(measured - width) > 0.5 { width = measured }
        }
        .padding(.top, top)
        .padding(.bottom, bottom)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

/// An album as a record in its sleeve: the cover printed on the sleeve and the record showing at its open side. The
/// record slides further out while the album is open or plays, and turns while it plays.
private struct SongsSleeveTile: View {
    let album: Album
    /// The row that holds the sleeve, which the list scrolls to once the album opens.
    let rowID: String
    let layout: SongsSleeveLayout
    let state: SongsState
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var longPressed = false

    private var expanded: Bool { state.expandedAlbumID == album.id }

    var body: some View {
        let playing = model.player.song.map(model.library.albumID(of:)) == album.id
        // Every song of the album waits for a Mac that doesn't answer: the sleeve is dimmed, and a tap opens its songs.
        let waiting = !album.songs.contains(where: model.canPlay)
        let side = layout.sleeve
        let record = side * 0.92
        let peek = expanded || playing ? SongsSleeveLayout.pulledPeek : SongsSleeveLayout.restingPeek
        Button {
            guard !longPressed else {
                longPressed = false
                return
            }
            state.playAlbum(album, row: rowID)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                ZStack(alignment: .leading) {
                    SongsRecord(song: album.coverSong, size: record, spinning: playing && model.player.isPlaying)
                        .offset(x: side * (1 + peek) - record)
                        .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.2), value: peek)
                    SongsSleeve(song: album.coverSong, side: side, open: expanded)
                }
                .frame(width: layout.tile, height: side, alignment: .leading)
                .padding(.bottom, 6)
                Text(album.title)
                    .font(Theme.font(13, .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(subtitle)
                    .font(Theme.font(12, .medium))
                    .foregroundStyle(Theme.muted.opacity(0.8))
                    .lineLimit(1)
            }
            .opacity(waiting ? SongsRow.waitingOpacity : 1)
            .frame(width: layout.tile, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SongsPressStyle())
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in
            // The tap that ends a long press doesn't play the album.
            longPressed = true
            state.toggleAlbum(album.id, row: rowID)
            Task {
                try? await Task.sleep(for: .seconds(1))
                longPressed = false
            }
        })
        .accessibilityLabel(album.title)
        .accessibilityValue(waiting ? "\(subtitle), Not reachable" : subtitle)
        .accessibilityAddTraits(expanded ? .isSelected : [])
        .accessibilityAction(named: expanded ? "Close songs" : "Songs") { state.toggleAlbum(album.id, row: rowID) }
        .accessibilityAction(named: "Queue") { state.queueAlbum(album) }
        .accessibilityAction(named: "Hide album") { state.hide(.album(album)) }
        .accessibilityAction(named: "Delete album") { state.askDelete(album.songs, name: album.title, from: .album(album.id)) }
        .accessibilityIdentifier("album-tile.\(album.title)")
    }

    /// The artist, or for a folder of songs without tags (named after the folder, like its artist), its song count.
    private var subtitle: String {
        guard album.untagged else { return album.artist }
        return album.songs.count == 1 ? "1 song" : "\(spacedCount(album.songs.count)) songs"
    }
}

/// A record sleeve: the cover printed on thin card, with a paper edge and a soft shadow. The sleeves of the flow go
/// without the shadow, since it would be drawn again on every frame that they move.
struct SongsSleeve: View {
    let song: Song?
    let side: CGFloat
    let open: Bool
    var shadow = true
    var radius = Self.radius
    /// The styles of the riffle's sleeves. The grid's sleeves stay clean.
    var wear: SleeveWear?

    static let radius: CGFloat = 3

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        SongsCover(song: song, size: side, radius: radius, wear: wear)
            // Card under the cover, so a sleeve without a cover hides its record like the others.
            .background { shape.fill(Theme.card) }
            .overlay {
                // The light on printed card. A dark shade by the open side read as a smudge on pale covers.
                LinearGradient(stops: [.init(color: .white.opacity(0.1), location: 0), .init(color: .clear, location: 0.45)],
                               startPoint: .leading, endPoint: .trailing)
                    .clipShape(shape)
                    .allowsHitTesting(false)
            }
            .overlay { shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.75) }
            .overlay { shape.strokeBorder(SongsPalette.honey, lineWidth: open ? 3 : 0) }
            .modifier(SongsShadow(on: shadow, radius: side * 0.035, y: side * 0.025))
    }
}

/// The soft shadow under a sleeve or a record, left out where it would be drawn on every frame of a motion.
struct SongsShadow: ViewModifier {
    let on: Bool
    let radius: CGFloat
    let y: CGFloat
    /// One shadow for the whole view, rather than one for each of its layers.
    var composite = true

    func body(content: Content) -> some View {
        if !on {
            content
        } else if composite {
            content.compositingGroup().shadow(color: Theme.shadow, radius: radius, y: y)
        } else {
            content.shadow(color: Theme.shadow, radius: radius, y: y)
        }
    }
}

/// Queue's icon and name, or its icon alone in a crowded heading.
private struct QueueLabelStyle: LabelStyle {
    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        if compact {
            configuration.icon
        } else {
            Label(configuration)
        }
    }
}

/// The heading over an open album's songs: the artist, which plays all of the artist's albums on a tap, Queue, which
/// adds the album to the Queue, and the More menu, which hides or deletes the album or its artist. The sleeves keep
/// their long press for opening the album, so these actions live here. A Delete that failed shows its red pill here in
/// place of Queue and More.
struct SongsOpenAlbumHeader: View {
    let album: Album
    let state: SongsState
    @Environment(AppModel.self) private var model

    private var controls: [SongsControl] { [.album(album.id), .artist(album.artist)] }

    var body: some View {
        HStack(spacing: 8) {
            artistButton
            Spacer(minLength: 0)
            if let control = controls.first(where: { state.controlFailures[$0] != nil }), let failure = state.controlFailures[control] {
                SongsControlFailure(failure: failure) { state.clearFailure(control) }
            } else if controls.contains(where: state.working.contains) {
                ProgressView().controlSize(.small)
            } else if FullAlbums.shared.failures[album.id] != nil {
                // Like the failures above, a failed Full Album search takes the place of the other buttons.
                SongsFullAlbumButton(album: album, state: state)
            } else {
                SongsFullAlbumButton(album: album, state: state)
                SongsAnalyzeButton(songs: album.songs)
                if !queueInMore {
                    queueButton(compact: crowded)
                }
                SongsMoreMenu {
                    if queueInMore {
                        Button { state.queueAlbum(album) } label: {
                            Label("Queue Album", systemImage: "text.line.last.and.arrowtriangle.forward")
                        }
                        Divider()
                    }
                    Button { state.hide(.album(album)) } label: { Label("Hide Album", systemImage: "eye.slash") }
                    if !album.untagged {
                        Button { state.hide(.artist(album.artist)) } label: { Label("Hide Artist", systemImage: "eye.slash") }
                    }
                    Divider()
                    Button(role: .destructive) {
                        state.askDelete(album.songs, name: album.title, from: .album(album.id))
                    } label: { Label("Delete Album", systemImage: "trash") }
                    if !album.untagged {
                        Button(role: .destructive) {
                            state.askDelete(model.library.songs(ofArtist: album.artist), name: album.artist, from: .artist(album.artist))
                        } label: { Label("Delete Artist", systemImage: "trash") }
                    }
                }
                .accessibilityIdentifier("album-more")
            }
        }
        .textCase(nil)
        .frame(minHeight: 28)
    }

    /// Full Album beside Queue leaves no width for Queue's name on an iPhone, so Queue shows its icon alone.
    private var crowded: Bool { state.showsFullAlbum(album) }

    /// With Analyze beside Full Album as well, even Queue's icon leaves the artist's name a few letters on an iPhone, so
    /// Queue moves into the More menu until one of the two is done. A song downloaded one at a time usually has no key
    /// yet, so the two show together more often than not.
    private var queueInMore: Bool {
        crowded && (model.keys.isRunning(album.songs) || model.keys.canAnalyze(album.songs))
    }

    private func queueButton(compact: Bool) -> some View {
        Button {
            state.queueAlbum(album)
        } label: {
            Label("Queue", systemImage: "text.line.last.and.arrowtriangle.forward")
                .labelStyle(QueueLabelStyle(compact: compact))
                .font(Theme.font(12, .semibold))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Theme.fill, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Queue album")
        .accessibilityIdentifier("album-queue")
    }

    private var artistButton: some View {
        Button {
            state.playArtist(album.artist)
        } label: {
            HStack(spacing: 6) {
                Marquee {
                    Text(album.artist)
                        .font(Theme.font(13, .semibold))
                        .foregroundStyle(Theme.muted.opacity(0.8))
                }
                Image(systemName: "play.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 22, height: 22)
                    .background(Theme.fill, in: .circle)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Play \(album.artist)")
        .accessibilityIdentifier("artist-play.\(album.artist)")
    }
}

/// The ⋯ button of a heading, with its menu of Hide and Delete.
struct SongsMoreMenu<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu(content: content) {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.ink)
                .frame(width: 34, height: 26)
                .background(Theme.fill, in: .capsule)
                .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("More")
    }
}

/// The red pill of a heading or a folder row whose Delete or Remove failed, with Retry and the ✕.
struct SongsControlFailure: View {
    let failure: SongsRowFailure
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if let pill = failure.pill {
                Pill(text: pill.text, tint: Theme.redTint, textColor: Theme.redText)
                    .fixedSize()
                    .accessibilityIdentifier("control-failure")
            }
            if let retry = failure.retry {
                SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText, height: 26) { retry() }
                    .accessibilityIdentifier("control-retry")
            }
            SongsDismissButton(action: dismiss)
                .accessibilityIdentifier("control-dismiss")
        }
    }
}

/// The order of the albums, on the right of the grid's first heading: a pill that names the order and opens a menu of
/// the three, as CarPlay's bar has it, and in Smart and Random the button that draws another order. Over the vinyl
/// cabinet, the glass controls carry them.
struct SongsAlbumOrderControls: View {
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        let order = model.settings.songsAlbums
        HStack(spacing: 6) {
            if order != .alphabetical {
                // Smart draws familiar and new albums in turns rather than a plain shuffle, so it gets a star.
                Button {
                    Haptics.tick()
                    withAnimation(.snappy(duration: 0.3)) { state.drawAlbumsAgain() }
                } label: {
                    Image(systemName: order == .smart ? "sparkle" : "shuffle")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 34, height: 26)
                        .background(Theme.fill, in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(order == .smart ? "Smart shuffle" : "Shuffle albums")
                .accessibilityIdentifier("albums-shuffle")
                .transition(.scale.combined(with: .opacity))
            }
            Menu {
                Picker("Album order", selection: Binding(get: { order }, set: { new in
                    withAnimation(.snappy(duration: 0.3)) { state.setAlbumOrder(new) }
                })) {
                    ForEach(AlbumOrder.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(order.title).font(Theme.font(14, .bold))
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(Theme.fill, in: .capsule)
                .contentShape(.capsule)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Album order")
            .accessibilityValue(order.title)
            .accessibilityIdentifier("albums-order")
        }
        .textCase(nil)
    }
}

/// An album's songs in a sheet from the bottom, after a long press on the front sleeve of Smart and Random: its title,
/// the heading that the grid's open album has (the artist, Queue and More) and its songs. A song plays and turns the
/// page, which closes the sheet.
struct SongsAlbumSheet: View {
    let album: Album
    let state: SongsState

    var body: some View {
        List {
            Section {
                SongsAlbumSongs(album: album, state: state, rowBackground: Theme.card)
            } header: {
                SongsAlbumTitle(album: album, state: state, titleID: "album-sheet-title")
                    .padding(.top, 14)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 40)
        .overlay(alignment: .bottom) { SongsToastView(state: state) }
        .songsDeleteDialogs(state: state)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("album-sheet")
    }
}

/// The album's title over the heading that the grid's open album has: the artist, Queue and More. The album's sheet
/// and the back of the riffle's front cover show it over the songs.
struct SongsAlbumTitle: View {
    let album: Album
    let state: SongsState
    /// The title's identifier for UI tests, which tells the sheet from the back of the cover.
    let titleID: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(album.title)
                .font(Theme.font(24, .bold))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(titleID)
            SongsOpenAlbumHeader(album: album, state: state)
        }
        .textCase(nil)
    }
}

/// The album's songs as rows of a list, numbered by track, with the swipes of every song row. A song plays with the
/// album after it.
struct SongsAlbumSongs: View {
    let album: Album
    let state: SongsState
    let rowBackground: Color

    var body: some View {
        ForEach(album.songs) { song in
            SongsRow(song: song, context: .album(id: album.id), leading: .track, state: state, testID: "album")
                .songsSwipes(song, state: state)
                .listRowBackground(rowBackground)
        }
    }
}
