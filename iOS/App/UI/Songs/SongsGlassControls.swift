import SwiftUI

/// The songs face's controls in one Liquid Glass button at the bottom right, beside the playing record. A tap grows
/// Search, Record and Settings out of it, and over the vinyl cabinet the album order (with Shuffle in Smart and Random)
/// above them, with the glass morphing between the shapes. Search turns into the search bar at the bottom, which rides
/// over the keyboard.
/// The Mac, its output and pairing live in Settings, and the button gets a red dot while the Mac doesn't answer or
/// refuses the pairing key.
struct SongsFloatingControls: View {
    @Bindable var state: SongsState
    /// The vinyl cabinet fills the face with sleeves, and the controls carry the album order and Shuffle.
    let riffle: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Beside Now Playing, no record floats beside the controls.
    @Environment(\.padMode) private var padMode
    @Namespace private var glass
    @FocusState private var focused: Bool
    /// A long press on Record just opened the recordings, so the tap that UIKit sends when the finger lifts does nothing.
    @State private var pressedLong = false

    /// The side of a round control, and the space between two of them.
    static let size: CGFloat = 48
    static let spacing: CGFloat = 10
    /// Room under the last rows of a list for the glass button, while no record floats beside it.
    static let room: CGFloat = size + 32

    private var morph: Animation { reduceMotion ? .easeInOut(duration: 0.2) : .bouncy(duration: 0.42, extraBounce: 0.05) }

    var body: some View {
        let song = model.player.song != nil && padMode?.columns != true
        let toast = state.toast != nil
        let searchShown = state.searching || !state.query.isEmpty
        // Beside the record and on its middle line, or over the keyboard, where the record doesn't follow.
        let beside = song && !focused ? SongsMiniPlayer.outer + Self.spacing : 0
        let lift = (SongsMiniPlayer.outer - Self.size) / 2
        GlassEffectContainer(spacing: Self.spacing) {
            if searchShown {
                searchBar
            } else if state.openSwipes.isEmpty {
                // Taken out while a row's swipe buttons show, like the record beside it.
                controls
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 16 + beside)
        .padding(.bottom, focused ? 8 : SongsMiniPlayer.bottom(toast: toast) + lift)
        .animation(.spring(duration: 0.35), value: toast)
        .animation(.spring(duration: 0.35), value: song)
        .animation(.spring(duration: 0.4, bounce: 0.1), value: focused)
        .songsFadeForSwipes(state)
    }

    // MARK: Controls

    private var controls: some View {
        let open = state.controlsOpen
        return VStack(alignment: .trailing, spacing: Self.spacing) {
            if open, riffle, state.path.isEmpty {
                HStack(spacing: Self.spacing) {
                    orderMenu
                    if model.settings.songsAlbums != .alphabetical { shuffleButton }
                }
            }
            HStack(spacing: Self.spacing) {
                if open {
                    searchButton
                    if model.studio != nil { recordButton }
                    settingsButton
                }
                toggle
            }
        }
    }

    private func setOpen(_ open: Bool) {
        withAnimation(morph) { state.controlsOpen = open }
    }

    private var toggle: some View {
        let open = state.controlsOpen
        let reminder = state.macReminder
        let album = state.albumReminder
        return Button {
            Haptics.tap()
            setOpen(!open)
        } label: {
            Image(systemName: open ? "xmark" : "ellipsis")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Self.size, height: Self.size)
                .overlay(alignment: .topTrailing) {
                    if reminder != nil || album != nil, !open {
                        SongsReminderDot()
                            .accessibilityIdentifier("controls-badge")
                    }
                }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .glassEffectID("toggle", in: glass)
        .accessibilityLabel(open ? "Close controls" : "Controls")
        .accessibilityValue(open ? "" : reminder?.text ?? album?.failure ?? "")
        .accessibilityIdentifier("songs-controls")
    }

    /// Search, with a red dot while an album that was added stopped or failed: Search brings its link back.
    private var searchButton: some View {
        let album = state.albumReminder
        return Button {
            Haptics.tap()
            withAnimation(morph) { state.openSearch() }
        } label: {
            glyph("magnifyingglass")
                .overlay(alignment: .topTrailing) {
                    if album != nil {
                        SongsReminderDot()
                            .accessibilityIdentifier("search-badge")
                    }
                }
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .glassEffectID("search", in: glass)
        .accessibilityLabel("Search")
        .accessibilityValue(album?.failure ?? "")
        .accessibilityIdentifier("songs-search")
    }

    /// A red dot like a recorder's button. A tap pauses the player, opens the recording screen and starts a new
    /// recording; a long press opens the screen paused, on the recordings.
    private var recordButton: some View {
        Button {
            if pressedLong {
                pressedLong = false
                return
            }
            Haptics.tap()
            setOpen(false)
            model.openRecordingScreen(onList: false)
        } label: {
            Circle()
                .fill(Theme.failed)
                .frame(width: 16, height: 16)
                .frame(width: Self.size, height: Self.size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .glassEffectID("record", in: glass)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                pressedLong = true
                Haptics.flip()
                setOpen(false)
                model.openRecordingScreen(onList: true)
            }
        )
        .accessibilityLabel("Record")
        .accessibilityAction(named: "Recordings") {
            setOpen(false)
            model.openRecordingScreen(onList: true)
        }
        .accessibilityIdentifier("songs-record")
    }

    private var settingsButton: some View {
        let failure = state.macReminder
        return Button {
            Haptics.tap()
            setOpen(false)
            state.showSettings = true
        } label: {
            glyph("gearshape")
                .overlay(alignment: .topTrailing) {
                    if failure != nil {
                        SongsReminderDot()
                            .accessibilityIdentifier("settings-badge")
                    }
                }
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .glassEffectID("settings", in: glass)
        .accessibilityLabel("Settings")
        .accessibilityValue(failure?.text ?? "")
    }

    /// The album order, as on the first heading of the list in A–Z.
    private var orderMenu: some View {
        let order = model.settings.songsAlbums
        return Menu {
            Picker("Album order", selection: Binding(get: { order }, set: { new in
                setOpen(false)
                withAnimation(.snappy(duration: 0.3)) { state.setAlbumOrder(new) }
            })) {
                ForEach(AlbumOrder.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        } label: {
            HStack(spacing: 5) {
                Text(order.title).font(Theme.font(16, .bold))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 18)
            .frame(height: Self.size)
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .glassEffect(.regular.interactive(), in: .capsule)
        .glassEffectID("order", in: glass)
        .accessibilityLabel("Album order")
        .accessibilityValue(order.title)
        .accessibilityIdentifier("albums-order")
    }

    /// Another Smart or Random order, which the sleeves riffle back to the start of. Smart draws familiar and new albums
    /// in turns rather than a plain shuffle, so its button carries a star instead of the shuffle arrows.
    private var shuffleButton: some View {
        let smart = model.settings.songsAlbums == .smart
        return Button {
            Haptics.tick()
            setOpen(false)
            withAnimation(.snappy(duration: 0.3)) { state.drawAlbumsAgain() }
        } label: {
            glyph(smart ? "sparkle" : "shuffle")
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .glassEffectID("shuffle", in: glass)
        .accessibilityLabel(smart ? "Smart shuffle" : "Shuffle albums")
        .accessibilityIdentifier("albums-shuffle")
    }

    private func glyph(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Theme.ink)
            .frame(width: Self.size, height: Self.size)
            .contentShape(.circle)
    }

    // MARK: Search bar

    /// The search bar at the bottom, which Search morphs into. Its close button clears it and goes back to the
    /// controls, and so does the keyboard going down while it has no text.
    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.muted.opacity(0.6))
            TextField("Search", text: $state.query)
                .font(Theme.font(17))
                .foregroundStyle(Theme.ink)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .onSubmit {
                    if state.query.isEmpty { withAnimation(morph) { state.closeSearch() } }
                }
                .accessibilityIdentifier("search")
            Button {
                withAnimation(morph) { state.closeSearch() }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 36, height: 36)
                    .background(Theme.fill, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close search")
            .accessibilityIdentifier("search-close")
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(height: Self.size)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular.interactive(), in: .capsule)
        .glassEffectID("search", in: glass)
        .task {
            // Search opens with the keyboard up. A link from the Share sheet fills the bar without it.
            guard state.searching, state.query.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(60))
            focused = true
        }
        .onChange(of: focused) { _, now in
            if !now, state.query.isEmpty, state.searching { withAnimation(morph) { state.searching = false } }
        }
    }
}

/// The red dot on the gear, and on the glass button while it is closed, while the Mac doesn't answer or refuses the
/// pairing key. Search and the glass button have it too while an album that was added stopped or failed.
private struct SongsReminderDot: View {
    var body: some View {
        Circle()
            .fill(Theme.failed)
            .frame(width: 9, height: 9)
            .padding(1.5)
            .background(Theme.background, in: .circle)
            .offset(x: -6, y: 6)
            .transition(.scale.combined(with: .opacity))
    }
}

/// While the glass controls are open, a tap or a drag anywhere else on the songs face closes them.
struct SongsControlsCatcher: View {
    let state: SongsState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if state.controlsOpen {
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture { close() }
                .gesture(DragGesture(minimumDistance: 6).onChanged { _ in close() })
                .accessibilityHidden(true)
        }
    }

    private func close() {
        guard state.controlsOpen else { return }
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .bouncy(duration: 0.42, extraBounce: 0.05)) { state.controlsOpen = false }
    }
}
