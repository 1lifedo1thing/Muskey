import SwiftUI

/// The songs face: Search, Record and the gear, then the Mac's song from another app, the Queue, Recents, the albums
/// as sleeves and the folders. A tap on a song plays it and turns the page back.
struct SongsFace: View {
    @Environment(AppModel.self) private var model
    @State private var state: SongsState?

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if let state {
                SongsFaceContent(state: state)
            }
        }
        .onAppear {
            guard state == nil else { return }
            let state = SongsState(model: model)
            // With mocks, `--sheet=settings|pairing`, `--query=text` and `--queue-select=0,2` (Select on, with those rows
            // picked) open a screen for a screenshot without a UI test.
            if SongsTestProbe.enabled {
                let args = ProcessInfo.processInfo.arguments
                let sheet = args.first { $0.hasPrefix("--sheet=") }?.dropFirst(8)
                state.showSettings = sheet == "settings"
                state.showPairing = sheet == "pairing"
                if let query = args.first(where: { $0.hasPrefix("--query=") })?.dropFirst(8) { state.query = String(query) }
                if let picked = args.first(where: { $0.hasPrefix("--queue-select=") })?.dropFirst(15) {
                    state.queueSelecting = true
                    state.queueSelection = Set(picked.split(separator: ",").compactMap { Int($0) })
                }
            }
            self.state = state
        }
    }
}

private struct SongsFaceContent: View {
    @Bindable var state: SongsState
    @Environment(AppModel.self) private var model

    /// The current Mac, read with `version` since the Mac isn't observable.
    private var macID: String {
        _ = state.version
        return model.mac?.current?.id ?? ""
    }

    var body: some View {
        NavigationStack(path: $state.path) {
            VStack(spacing: 0) {
                SongsTopBar(state: state)
                SongsList(state: state)
            }
            .toolbar(.hidden, for: .navigationBar)
            .containerBackground(Theme.background, for: .navigation)
            .navigationDestination(for: FolderRef.self) { folder in
                SongsFolderView(folder: folder, state: state)
            }
        }
        .songsEdgeSwipes(left: state.path.isEmpty, enabled: model.player.song != nil)
        .overlay(alignment: .topLeading) { SongsTestProbe(state: state) }
        .overlay(alignment: .bottom) { SongsToastView(state: state) }
        .overlay(alignment: .bottomTrailing) {
            // Over the face and every folder, and under the keyboard rather than riding on top of it.
            SongsMiniPlayer(state: state).ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .sheet(isPresented: $state.showSettings) {
            SettingsSheet(state: state).environment(model)
        }
        .sheet(isPresented: $state.showPairing) {
            PairingSheet(state: state).environment(model)
        }
        .task(id: macID) { await state.loadMacSongs() }
        .task(id: model.face) {
            guard model.face == .songs else { return }
            // Saved shifts and kept songs may have changed while the record was up.
            state.version += 1
            await state.watchNowPlaying()
        }
        .onChange(of: model.face) { _, face in
            // The keyboard of the search bar would otherwise stay up over the record.
            if face == .player { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        }
        .accessibilityAction(.escape) { state.flipToPlayer() }
        .tint(Theme.honeyText)
    }
}

/// The scrolling part of the songs face.
private struct SongsList: View {
    let state: SongsState
    @Environment(AppModel.self) private var model
    /// The width of a row of the list, which sets how many sleeves fit in a row. A row of sleeves measures it.
    @State private var rowWidth: CGFloat = 0

    private var library: Library { model.library }

    /// The index of letters on the right edge, while the albums are split under letters.
    private var indexed: Bool {
        state.query.isEmpty && library.artists.reduce(0) { $0 + $1.albums.count } > SongsAlbumGroup.unlettered
    }

    var body: some View {
        ScrollViewReader { proxy in
            list
                .onChange(of: state.scrollTarget) { _, target in
                    guard let target else { return }
                    state.scrollTarget = nil
                    // A frame later, the open album's songs are laid out, and an album that closed above it is gone.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(50))
                        withAnimation(.snappy(duration: 0.35)) { proxy.scrollTo(target, anchor: .top) }
                    }
                }
        }
    }

    private var list: some View {
        List {
            if !state.query.isEmpty {
                SongsSearchSections(state: state)
            } else if library.allSongs.isEmpty, state.nowPlaying == nil {
                Section {
                    Text("Add songs to On My iPhone › Muskey in the Files app")
                        .font(Theme.font(15))
                        .foregroundStyle(Theme.muted.opacity(0.7))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                        .accessibilityIdentifier("empty-line")
                }
                .listRowBackground(Color.clear)
            } else {
                nowPlayingSection
                queueSection
                recentsSection
                SongsAlbumGrid(state: state, width: $rowWidth)
                foldersSection
            }
        }
        .listSectionIndexVisibility(indexed ? .visible : .hidden)
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listSectionSpacing(14)
        .environment(\.defaultMinListRowHeight, 40)
        .scrollDismissesKeyboard(.immediately)
        .songsMiniPlayerRoom(model.player.song)
        .songsPullToFlip(song: model.player.song)
        .animation(.snappy(duration: 0.3), value: library.queueIDs)
        .animation(.snappy(duration: 0.25), value: state.queueSelecting)
        .animation(.snappy(duration: 0.3), value: state.expandedAlbumID)
    }

    @ViewBuilder private var nowPlayingSection: some View {
        if let song = state.nowPlaying {
            Section {
                SongsRow(song: song, context: .single, subtitle: song.artist, pill: state.macName(song.macID),
                         state: state, testID: "nowplaying")
                    .listRowBackground(Theme.card)
            } header: {
                SongsHeader("Now playing")
            }
        }
    }

    @ViewBuilder private var queueSection: some View {
        let queue = library.queue
        if !queue.isEmpty {
            Section {
                ForEach(Array(queue.enumerated()), id: \.offset) { index, song in
                    SongsRow(song: song, context: .queue, subtitle: song.artist, state: state, testID: "queue",
                             selected: state.queueSelecting ? state.queueSelection.contains(index) : nil,
                             select: state.queueSelecting ? { state.toggleQueueSelection(index) } : nil)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) { state.removeFromQueue(at: index) } label: {
                                Label("Remove", systemImage: "minus.circle")
                            }
                            .tint(SongsTints.remove)
                        }
                        .listRowBackground(Theme.card)
                }
                .onMove { state.moveQueue(from: $0, to: $1) }
            } header: {
                SongsQueueHeader(count: queue.count, state: state)
            }
        }
    }

    @ViewBuilder private var recentsSection: some View {
        let recents = Array(library.recents.prefix(20))
        if !recents.isEmpty {
            Section {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(recents) { song in
                            SongsRecentRecord(song: song, state: state)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .contentMargins(.horizontal, 20, for: .scrollContent)
                .scrollIndicators(.hidden)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } header: {
                SongsHeader("Recents")
            }
        }
    }

    @ViewBuilder private var foldersSection: some View {
        Section {
            NavigationLink(value: FolderRef.iPhone) {
                SongsFolderLabel(icon: "iphone", name: "iPhone", count: library.localSongs.count)
            }
            .accessibilityIdentifier("folder.iPhone")
            .listRowBackground(Theme.card)
            if let mac = model.mac, let current = mac.current {
                let _ = state.version
                ForEach(library.macFolders(macID: current.id), id: \.root) { folder in
                    NavigationLink(value: FolderRef.mac(macID: current.id, root: folder.root)) {
                        SongsFolderLabel(icon: "folder", name: "\(folder.root) (\(current.name))", count: folder.count)
                    }
                    .accessibilityIdentifier("folder.\(folder.root)")
                    .listRowBackground(Theme.card)
                }
            }
        } header: {
            SongsHeader("Folders")
        }
    }
}

/// A folder row: its symbol, its name and how many songs it holds, as the web remote's `.folder-row`.
struct SongsFolderLabel: View {
    let icon: String
    let name: String
    let count: Int

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.honeyText)
                .frame(width: 24)
            Text(name)
                .font(Theme.font(16, .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Spacer(minLength: 6)
            Pill(text: spacedCount(count))
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

/// A recent song as a small record, with its title under it. The record of the song that plays spins.
struct SongsRecentRecord: View {
    let song: Song
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        let current = model.player.song?.id == song.id
        Button { state.play(song, .recents) } label: {
            VStack(spacing: 7) {
                SongsRecord(song: song, size: 76, spinning: current && model.player.isPlaying)
                    .padding(.top, 2)
                Text(song.title)
                    .font(Theme.font(12, .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .frame(width: 84)
            }
        }
        .buttonStyle(SongsPressStyle())
        .contextMenu {
            Button { state.enqueue([song]) } label: { Label("Queue", systemImage: "text.line.last.and.arrowtriangle.forward") }
            if song.isLocal {
                Button(role: .destructive) { state.remove(song) } label: { Label("Remove", systemImage: "trash") }
            } else if case .mac = song.source, !state.isKept(song) {
                Button { state.keep(song) } label: { Label("Keep on iPhone", systemImage: "arrow.down.circle") }
            }
        }
        .accessibilityLabel(song.title)
        .accessibilityValue(song.artist)
        .accessibilityAction(named: "Queue") { state.enqueue([song]) }
        .accessibilityIdentifier("recent.\(song.title)")
    }
}

/// Search results, and a row that downloads a pasted link through the Mac.
private struct SongsSearchSections: View {
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        let link = state.linkInQuery
        if let link, let mac = model.mac, let current = mac.current {
            Section {
                SongsLinkRow(url: link, macName: current.name, state: state)
            }
        }
        let results = link == nil ? model.library.search(state.query) : []
        if results.isEmpty {
            if link == nil {
                Section {
                    Text("No songs match")
                        .font(Theme.font(15))
                        .foregroundStyle(Theme.muted.opacity(0.7))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .listRowBackground(Color.clear)
            }
        } else {
            Section {
                ForEach(results.prefix(300)) { song in
                    SongsRow(song: song, context: .search, subtitle: "\(song.artist) · \(song.album)", state: state, testID: "search")
                        .songsSwipes(song, state: state)
                        .listRowBackground(Theme.card)
                }
            } header: {
                SongsHeader("Songs")
            }
        }
    }
}

/// "Download on Studio Mac": the Mac downloads the pasted link, sends the file back, and it plays. The progress fills the
/// row, as the web remote's `.working`; a failure turns the row red with Retry and an ✕.
private struct SongsLinkRow: View {
    let url: URL
    let macName: String
    let state: SongsState

    var body: some View {
        let job = state.link?.url == url ? state.link : nil
        let failed = job?.failed == true
        HStack(spacing: 8) {
            Button { state.download(url) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(failed ? Theme.failedText : Theme.honeyText)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Download on \(macName)")
                            .font(Theme.font(16, .semibold))
                            .foregroundStyle(failed ? Theme.failedText : Theme.ink)
                            .lineLimit(2)
                        // The red pill takes the site's place, so the title keeps its width beside Retry and the ✕.
                        if failed {
                            Pill(text: SongsFailure.downloadFailed.text, tint: Theme.redTint, textColor: Theme.redText)
                                .accessibilityIdentifier("link-failure")
                        } else {
                            Text(url.host() ?? url.absoluteString)
                                .font(Theme.font(14))
                                .foregroundStyle(Theme.muted.opacity(0.8))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    if let progress = job?.progress {
                        Pill(text: "\(Int((progress * 100).rounded()))%", tint: Theme.honeyTint, textColor: Theme.honeyText)
                            .accessibilityIdentifier("link-progress")
                    }
                }
                .frame(minHeight: 48)
            }
            .buttonStyle(SongsPressStyle())
            .disabled(job != nil)
            .accessibilityIdentifier("link-row")
            if failed {
                SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText) { state.download(url) }
                SongsDismissButton { state.link = nil }
            }
        }
        .listRowBackground(
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    failed ? Theme.redTint.opacity(0.4) : Theme.card
                    if let progress = job?.progress {
                        Theme.honeyTint.frame(width: proxy.size.width * progress)
                            .animation(.linear(duration: 0.2), value: progress)
                    }
                }
            }
        )
    }
}

/// What the songs face plays and queues, for UI tests with mocks only: the current song, its context, the Queue and
/// the output, as the label of an element that is too small and faint to see.
struct SongsTestProbe: View {
    let state: SongsState
    @Environment(AppModel.self) private var model

    static let enabled = ProcessInfo.processInfo.arguments.contains("--mock")

    var body: some View {
        if Self.enabled {
            let _ = state.version
            let context: String = switch model.player.context {
            case let .album(id): "album:\(id)"
            case let .artist(name): "artist:\(name)"
            case .recents: "recents"
            case let .folder(id): "folder:\(id)"
            case .queue: "queue"
            case .search: "search"
            case .single: "single"
            }
            let text = "song=\(model.player.song?.title ?? "")|context=\(context)|queue=\(model.library.queue.map(\.title).joined(separator: ","))|output=\(model.mac?.output.rawValue ?? "")|mac=\(model.mac?.current?.name ?? "")|title=\(model.settings.songTitle.rawValue)|limit=\(model.settings.sizeLimitMB)|skip=\(model.settings.skipButtons.rawValue)|lyrics=\(model.settings.lyricsScreen)|live=\(model.settings.dashboardLiveActivity)|local=\(model.library.localSongs.count)"
            Text(verbatim: text)
                .font(.system(size: 1))
                .frame(width: 2, height: 2)
                .clipped()
                .opacity(0.02)
                .allowsHitTesting(false)
                .accessibilityLabel(Text(verbatim: text))
                .accessibilityIdentifier("probe")
        }
    }
}

/// The Queue's heading with its count, Select and Clear. While Select is on, Remove takes away the picked rows and
/// Done ends it.
private struct SongsQueueHeader: View {
    let count: Int
    let state: SongsState

    var body: some View {
        // The count stays beside the title, and the buttons go to the right.
        HStack(spacing: 8) {
            Text("Queue")
                .font(Theme.font(13, .semibold))
                .foregroundStyle(Theme.muted.opacity(0.8))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("queue-heading")
            Pill(text: spacedCount(count)).accessibilityIdentifier("queue-count")
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                if state.queueSelecting {
                    let picked = state.queueSelection.count
                    SongsCapsuleButton(title: picked == 0 ? "Remove" : "Remove \(spacedCount(picked))", tint: picked == 0 ? Theme.fill : Theme.redTint,
                                       textColor: picked == 0 ? Theme.muted.opacity(0.5) : Theme.redText, height: 26) {
                        state.removeSelectedFromQueue()
                    }
                    .disabled(picked == 0)
                    .accessibilityIdentifier("queue-remove")
                    SongsCapsuleButton(title: "Done", height: 26) { state.toggleQueueSelecting() }
                        .accessibilityIdentifier("queue-done")
                } else {
                    SongsCapsuleButton(title: "Select", height: 26) { state.toggleQueueSelecting() }
                        .accessibilityIdentifier("queue-select")
                    SongsCapsuleButton(title: "Clear", height: 26) { state.clearQueue() }
                        .accessibilityIdentifier("queue-clear")
                }
            }
        }
        .textCase(nil)
        .frame(minHeight: 28)
    }
}
