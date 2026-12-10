import SwiftUI

/// The gear's sheet: Macs, Synced folder, Mac songs, Hidden, Song title, Album view, Models, My voice, Lyrics in the
/// car, and Help with Setup and Gestures.
struct SettingsSheet: View {
    let state: SongsState
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var pairing = false
    @State private var answeringSync = false

    static let sizeLimits = [5, 10, 25, 50, 100]

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                macsSection
                syncedSection
                Section {
                    MacSongsPicker()
                        .listRowBackground(Theme.card)
                    // Mac songs up to this size are copied before they play, bigger ones stream while they copy. Stream
                    // copies none.
                    if settings.macSongs == .download {
                        LabeledContent("Copy size limit") {
                            Picker("Copy size limit", selection: $settings.sizeLimitMB) {
                                ForEach(sizeChoices, id: \.self) { mb in Text("\(mb) MB").tag(mb) }
                            }
                            .labelsHidden()
                            .fixedSize()
                            .accessibilityIdentifier("size-limit")
                        }
                        .listRowBackground(Theme.card)
                    }
                } header: {
                    SongsHeader("Mac songs")
                }
                hiddenSection
                Section {
                    SongTitleTiles(selection: $settings.songTitle)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .id("title")
                } header: {
                    SongsHeader("Song title")
                }
                Section {
                    AlbumViewTiles(state: state)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .id("albums")
                } header: {
                    SongsHeader("Album view")
                } footer: {
                    Text(AlbumViewTiles.line(settings.albumView))
                        .font(Theme.font(13))
                        .foregroundStyle(Theme.muted.opacity(0.7))
                        .accessibilityIdentifier("album-view-line")
                }
                Section {
                    LabeledContent("Page turn") {
                        Picker("Page turn", selection: $settings.pageTurn) {
                            ForEach(PageTurnStyle.allCases) { style in Text(style.name).tag(style) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityIdentifier("page-turn")
                    }
                    .listRowBackground(Theme.card)
                    LabeledContent("Skip buttons") {
                        Picker("Skip buttons", selection: $settings.skipButtons) {
                            ForEach(SkipButtons.allCases) { pair in Text(pair.name).tag(pair) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityIdentifier("skip-buttons")
                    }
                    .listRowBackground(Theme.card)
                }
                modelsSection
                Section {
                    LabeledContent("Range") {
                        Pill(text: model.voice.rangeText)
                            .accessibilityIdentifier("voice-range")
                    }
                    .listRowBackground(Theme.card)
                    .id("voice")
                } header: {
                    SongsHeader("My voice")
                }
                Section {
                    Toggle("Lyrics screen", isOn: $settings.lyricsScreen)
                        .listRowBackground(Theme.card)
                        .accessibilityIdentifier("toggle.lyrics")
                    Toggle("Dashboard Live Activity", isOn: $settings.dashboardLiveActivity)
                        .listRowBackground(Theme.card)
                        .accessibilityIdentifier("toggle.live")
                } header: {
                    SongsHeader("Lyrics in the car")
                }
                Section {
                    NavigationLink { HelpSetupPage(state: state) } label: { Text("Setup") }
                        .listRowBackground(Theme.card)
                        .accessibilityIdentifier("help-setup-row")
                    NavigationLink { GesturesPage() } label: { Text("Gestures") }
                        .listRowBackground(Theme.card)
                        .accessibilityIdentifier("help-gestures-row")
                        .id("help")
                } header: {
                    SongsHeader("Help")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .listSectionSpacing(14)
            .font(Theme.font(16, .medium))
            .foregroundStyle(Theme.ink)
            .tint(Theme.honeyText)
            .toggleStyle(SwitchToggleStyle(tint: SongsPalette.honey))
            .background(Theme.background)
            .task {
                // Shifts saved since the last song change count towards the range.
                model.voice.refresh()
                // With mocks, `--settings-scroll=title|voice` shows the lower sections for a screenshot.
                guard SongsTestProbe.enabled,
                      let id = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--settings-scroll=") })?.dropFirst(18)
                else { return }
                try? await Task.sleep(for: .milliseconds(300))
                proxy.scrollTo(String(id), anchor: .top)
            }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .sheet(isPresented: $pairing) {
            PairingSheet(state: state).environment(model).testAnimationsOff()
        }
        .presentationBackground(Theme.background)
        .presentationDragIndicator(.visible)
    }

    private var sizeChoices: [Int] {
        let current = model.settings.sizeLimitMB
        return Self.sizeLimits.contains(current) ? Self.sizeLimits : (Self.sizeLimits + [current]).sorted()
    }

    // MARK: Macs

    @ViewBuilder private var macsSection: some View {
        Section {
            if let mac = model.mac {
                let _ = state.version
                ForEach(mac.macs) { info in
                    // The List builds each row apart from the section, so every row reads `version` too. A row that
                    // read nothing observable kept its old checkmark and buttons after another Mac was picked.
                    let _ = state.version
                    let current = mac.current?.id == info.id
                    SettingsMacRow(info: info, current: current, status: mac.status(of: info),
                                   reminder: current ? state.macReminder : nil, select: { state.select(info) }) { failure in
                        failureActions(failure)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) { forget(info, from: mac) } label: {
                            Label("Forget", systemImage: "trash")
                        }
                        .tint(SongsTints.remove)
                    }
                    .listRowBackground(Theme.card)
                }
                if mac.current != nil {
                    // Where the songs of the Mac are heard.
                    LabeledContent("Output") {
                        Picker("Output", selection: Binding(get: { mac.output }, set: { output in
                            Haptics.tick()
                            mac.output = output
                            state.version += 1
                        })) {
                            Text("Mac").tag(MacOutput.mac)
                            Text("iPhone").tag(MacOutput.iPhone)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityIdentifier("output-picker")
                    }
                    .listRowBackground(Theme.card)
                }
            }
            Button { pairing = true } label: {
                Label("Pair a Mac", systemImage: "plus")
                    .font(Theme.font(16, .semibold))
                    .foregroundStyle(Theme.honeyText)
                    .frame(minHeight: 40)
            }
            .buttonStyle(SongsPressStyle())
            .listRowBackground(Theme.card)
        } header: {
            SongsHeader("Macs")
        }
    }

    /// Retry while the Mac doesn't answer, Scan once it refuses the pairing key, and ✕ to put the reminder away.
    private func failureActions(_ failure: SongsFailure) -> some View {
        HStack(spacing: 8) {
            if failure == .pairAgain {
                SongsCapsuleButton(title: "Scan", tint: Theme.redTint, textColor: Theme.redText) {
                    Haptics.tap()
                    pairing = true
                }
                .accessibilityIdentifier("mac-scan")
            } else {
                SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText) { state.retryMac() }
                    .accessibilityIdentifier("mac-retry")
            }
            SongsDismissButton { state.dismissMacFailure() }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 4)
    }

    private func forget(_ info: MacInfo, from mac: MacService) {
        Haptics.tap()
        mac.forget(info)
        if mac.current?.id == info.id { mac.current = mac.macs.first }
        state.version += 1
    }

    // MARK: Synced folder

    private var syncedSection: some View {
        Section {
            let stop = syncStop
            LabeledContent {
                Text(syncedValue)
                    .font(Theme.font(16))
                    .foregroundStyle(Theme.muted.opacity(0.8))
                    .lineLimit(1)
            } label: {
                HStack(spacing: 8) {
                    Text("Folder")
                    if stop != nil { Pill(text: "Sync stopped", tint: Theme.redTint, textColor: Theme.redText) }
                }
            }
            .listRowBackground(Theme.card)
            if let stop { syncStopRow(stop) }
        } header: {
            SongsHeader("Synced folder")
        } footer: {
            Text("Chosen in the Mac's Settings > Remote")
                .font(Theme.font(13))
                .foregroundStyle(Theme.muted.opacity(0.7))
        }
    }

    private var syncStop: SyncStop? {
        _ = state.version
        return model.mac?.syncStop
    }

    /// A sync that would delete many files stopped before doing anything: how many it would delete on each side, and
    /// the answers that run it again.
    private func syncStopRow(_ stop: SyncStop) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent("Files to delete") {
                HStack(spacing: 6) {
                    if !stop.onIPhone.isEmpty { Pill(text: "\(spacedCount(stop.onIPhone.count)) on iPhone") }
                    if !stop.onMac.isEmpty { Pill(text: "\(spacedCount(stop.onMac.count)) on \(model.mac?.current?.name ?? "Mac")") }
                }
            }
            HStack(spacing: 8) {
                SongsCapsuleButton(title: stop.count == 1 ? "Delete 1 File" : "Delete \(spacedCount(stop.count)) Files", tint: Theme.redTint,
                                   textColor: Theme.redText) { answerSyncStop(remove: true) }
                    .accessibilityIdentifier("sync-delete")
                SongsCapsuleButton(title: "Keep Files") { answerSyncStop(remove: false) }
                    .accessibilityIdentifier("sync-keep")
                SongsDismissButton {
                    Haptics.tap()
                    model.mac?.dismissSyncStop()
                    state.version += 1
                }
                Spacer(minLength: 0)
            }
            .disabled(answeringSync)
            .padding(.bottom, 4)
        }
        .listRowBackground(Theme.card)
    }

    private func answerSyncStop(remove: Bool) {
        guard let mac = model.mac, !answeringSync else { return }
        Haptics.tap()
        answeringSync = true
        Task {
            try? await mac.answerSyncStop(remove: remove)
            answeringSync = false
            state.version += 1
        }
    }

    private var syncedValue: String {
        _ = state.version
        guard let folder = model.settings.syncedFolder, !folder.isEmpty else { return "None" }
        let name = (folder as NSString).lastPathComponent
        guard let mac = model.mac?.current?.name else { return name }
        return "\(name) on \(mac)"
    }

    // MARK: Hidden

    /// What the songs face and CarPlay leave out, newest first, while anything is hidden. Show, or a swipe left, puts
    /// it back.
    @ViewBuilder private var hiddenSection: some View {
        let items = Array(model.settings.hidden.reversed())
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    SettingsHiddenRow(item: item) { state.unhide(item) }
                        .listRowBackground(Theme.card)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button { state.unhide(item) } label: { Label("Show", systemImage: "eye") }
                                .tint(SongsTints.keep)
                        }
                }
            } header: {
                SongsHeader("Hidden") { Pill(text: spacedCount(items.count)).accessibilityIdentifier("hidden-count") }
            }
        }
    }

    // MARK: Models

    private var modelsSection: some View {
        Section {
            ForEach(ModelKind.allCases) { kind in
                SettingsModelRow(kind: kind, state: state)
                    .listRowBackground(Theme.card)
            }
        } header: {
            SongsHeader("Models")
        }
    }
}

/// A hidden song, album, artist or folder: its name, what it is and where, and Show.
private struct SettingsHiddenRow: View {
    let item: HiddenItem
    let show: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.muted.opacity(0.7))
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(Theme.font(16, .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(detail)
                    .font(Theme.font(13))
                    .foregroundStyle(Theme.muted.opacity(0.8))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            SongsCapsuleButton(title: "Show", height: 28, action: show)
                .accessibilityLabel("Show \(item.name)")
                .accessibilityIdentifier("hidden-show.\(item.name)")
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hidden.\(item.name)")
    }

    private var detail: String {
        let kind = switch item.kind {
        case .song: "Song"
        case .album: "Album"
        case .artist: "Artist"
        case .folder: "Folder"
        }
        return [kind, item.detail].compactMap { $0 }.joined(separator: " · ")
    }

    private var icon: String {
        switch item.kind {
        case .song: "music.note"
        case .album: "square.stack"
        case .artist: "music.mic"
        case .folder: "folder"
        }
    }
}

/// A model with its size, and Download, its progress, or Remove. A model installed from an earlier hosted file shows
/// Update in place of Remove, and keeps working until the update replaces it.
private struct SettingsModelRow: View {
    let kind: ModelKind
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        let _ = state.version
        HStack(spacing: 10) {
            Text(kind.name)
                .font(Theme.font(16, .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            // The failed Download, Retry and ✕ need the row's width on a small iPhone, so the size steps aside.
            if !state.failedModels.contains(kind) {
                Pill(text: "\(Int((Double(kind.size) / 1_000_000).rounded())) MB").fixedSize()
            }
            Spacer(minLength: 6)
            control
        }
        .frame(minHeight: 40)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("model.\(kind.rawValue)")
    }

    @ViewBuilder private var control: some View {
        if let store = model.models {
            if let progress = store.downloading[kind] {
                // The fill grows from the left edge and only the pill's outline rounds it, so 1% is a sliver and not
                // a circle. The percentage is honey over the empty part and dark over the filled part.
                let label = Text("\(Int((progress * 100).rounded()))%")
                    .font(Theme.font(14, .bold))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Theme.honeyTint
                        label.foregroundStyle(Theme.honeyText)
                        ZStack {
                            SongsPalette.honey
                            label.foregroundStyle(SongsPalette.honeyInk)
                        }
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: proxy.size.width * min(1, max(0, progress)))
                        }
                    }
                }
                .frame(width: 78, height: 30)
                .clipShape(.capsule)
                .animation(.linear(duration: 0.15), value: progress)
                .accessibilityIdentifier("model-progress.\(kind.rawValue)")
            } else if state.failedModels.contains(kind) {
                Pill(text: "Download failed", tint: Theme.redTint, textColor: Theme.redText)
                SongsCapsuleButton(title: "Retry", tint: Theme.fill, textColor: Theme.ink) { download(store) }
                SongsDismissButton { state.failedModels.remove(kind) }
            } else if store.outdated(kind) {
                SongsCapsuleButton(title: "Update", systemImage: "arrow.down", tint: Theme.honeyTint, textColor: Theme.honeyText) {
                    download(store)
                }
            } else if store.url(of: kind) != nil {
                SongsCapsuleButton(title: "Remove", tint: Theme.redTint, textColor: Theme.redText) {
                    Haptics.tap()
                    store.remove(kind)
                }
            } else {
                SongsCapsuleButton(title: "Download", systemImage: "arrow.down", tint: Theme.honeyTint, textColor: Theme.honeyText) {
                    download(store)
                }
            }
        }
    }

    private func download(_ store: ModelStore) {
        Haptics.tap()
        state.failedModels.remove(kind)
        Task {
            do {
                try await store.download(kind)
            } catch {
                state.failedModels.insert(kind)
            }
            state.version += 1
        }
    }
}

/// A paired Mac in Settings: its name, a checkmark on the current one and its status, with the reminder's buttons
/// under the current Mac while it doesn't answer or refused the pairing key.
private struct SettingsMacRow<Actions: View>: View {
    let info: MacInfo
    let current: Bool
    let status: MacStatus
    let reminder: SongsFailure?
    let select: () -> Void
    @ViewBuilder let actions: (SongsFailure) -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: select) {
                HStack(spacing: 10) {
                    Text(info.name)
                        .font(Theme.font(16, .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if current {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.honeyText)
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 6)
                    SettingsMacStatusPill(status: status)
                }
                .frame(minHeight: 40)
            }
            .buttonStyle(SongsPressStyle())
            .accessibilityAddTraits(current ? .isSelected : [])
            .accessibilityIdentifier("settings-mac.\(info.name)")
            if let reminder { actions(reminder) }
        }
    }
}

private struct SettingsMacStatusPill: View {
    let status: MacStatus

    var body: some View {
        switch status {
        case .connected: Pill(text: "Connected", tint: Theme.sageTint, textColor: Theme.sageText)
        case .connecting: Pill(text: "Connecting", tint: Theme.honeyTint, textColor: Theme.honeyText)
        case .unreachable: Pill(text: "Not reachable", tint: Theme.redTint, textColor: Theme.redText)
        case .refused: Pill(text: "Pair again", tint: Theme.redTint, textColor: Theme.redText)
        }
    }
}
