import SwiftUI

/// The rail's place beside Now Playing, upright: its side, its width and whether it shows the lyrics.
struct PadRailPlacement: Equatable {
    var trailing: Bool
    var width: CGFloat
    var lyrics: Bool

    /// The room that Now Playing leaves for the rail: the rail with its room from the edge of the screen. Now Playing's
    /// own margin keeps it clear of the rail.
    var room: CGFloat { width + PadRailState.inset }
}

/// What the rail shows and where, kept across launches: its side, narrow or wide, the albums or the lyrics, and the
/// Recents and folders section open or closed.
@MainActor @Observable
final class PadRailState {
    static let shared = PadRailState()

    var trailing: Bool { didSet { save(trailing, "trailing") } }
    var wide: Bool { didSet { save(wide, "wide") } }
    var lyrics: Bool { didSet { save(lyrics, "lyrics") } }
    var more: Bool { didSet { save(more, "more") } }

    /// The flow of the rail's sleeves, apart from the songs face's, which lays them out larger.
    @ObservationIgnored let flow = SleeveFlowModel()

    static let narrow: CGFloat = 112
    /// The room between the rail and the edge of the screen.
    static let inset: CGFloat = 10

    /// With mocks, `--rail=trailing,wide,lyrics,more` sets the rail up for a screenshot, and nothing is kept.
    private static let mocked = SongsTestProbe.enabled
    private static let key = "padRail."

    private init() {
        if Self.mocked {
            let parts = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--rail=") }?.dropFirst(7).split(separator: ",") ?? []
            trailing = parts.contains("trailing")
            wide = parts.contains("wide")
            lyrics = parts.contains("lyrics")
            more = parts.contains("more")
        } else {
            let defaults = UserDefaults.standard
            trailing = defaults.bool(forKey: Self.key + "trailing")
            wide = defaults.bool(forKey: Self.key + "wide")
            lyrics = defaults.bool(forKey: Self.key + "lyrics")
            more = defaults.bool(forKey: Self.key + "more")
        }
    }

    private func save(_ value: Bool, _ name: String) {
        guard !Self.mocked else { return }
        UserDefaults.standard.set(value, forKey: Self.key + name)
    }

    /// The lyrics need the wide rail, which they make wide for as long as they show.
    var showsWide: Bool { wide || lyrics }

    func placement(in faceWidth: CGFloat) -> PadRailPlacement {
        let width = showsWide ? min(380, max(280, (faceWidth * 0.36).rounded())) : Self.narrow
        return PadRailPlacement(trailing: trailing, width: width, lyrics: lyrics)
    }
}

/// The rail that floats beside Now Playing in a window taller than wide: the albums as a riffle of sleeves, with Recents
/// and the folders in a section above them that opens and closes, or the lyrics as tall as the screen. A drag on the
/// grabber at its top moves it to the other side, and the button at its foot makes it wider for larger sleeves.
struct PadRail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.turnPage) private var turnPage
    let ui: PlayerUI
    let placement: PadRailPlacement
    /// The width of the face that the rail floats over, which a drag crosses to reach the other side.
    let faceWidth: CGFloat
    /// How far a finger has moved the rail from its side.
    @State private var drag: CGFloat = 0

    private var rail: PadRailState { .shared }

    var body: some View {
        let state = SongsState.shared(model: model)
        VStack(spacing: 10) {
            grabber
            PadRailSwitch(lyrics: rail.lyrics, wide: rail.showsWide) { lyrics in
                withAnimation(Self.spring) { rail.lyrics = lyrics }
            }
            if rail.lyrics {
                lyrics
            } else {
                PadRailMore(state: state, wide: rail.showsWide, open: rail.more) {
                    withAnimation(Self.spring) { rail.more.toggle() }
                }
                albums(state: state)
                widthButton
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 10)
        .frame(width: placement.width)
        .frame(maxHeight: .infinity)
        .background { PadRailTint(glow: ui.glow, trailing: rail.trailing) }
        .clipShape(.rect(cornerRadius: Self.corner, style: .continuous))
        .glassEffect(.regular, in: .rect(cornerRadius: Self.corner, style: .continuous))
        .offset(x: drag)
        .padding(.vertical, PadRailState.inset)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rail")
    }

    static let corner: CGFloat = 26
    static let spring = Animation.spring(duration: 0.42, bounce: 0.12)

    /// The grabber at the top: a drag past a third of the face moves the rail to the other side, as a quick flick does.
    private var grabber: some View {
        Capsule()
            .fill(Theme.ink.opacity(0.3))
            .frame(width: 36, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .onChanged { drag = $0.translation.width }
                    .onEnded { value in
                        // A flick counts as far as it would have carried the rail.
                        let moved = rail.trailing ? min(value.translation.width, value.predictedEndTranslation.width)
                            : max(value.translation.width, value.predictedEndTranslation.width)
                        let across = (faceWidth - placement.width) / 3
                        let crosses = rail.trailing ? moved < -across : moved > across
                        withAnimation(Self.spring) {
                            if crosses { rail.trailing.toggle() }
                            drag = 0
                        }
                        if crosses { Haptics.tick() }
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("Move rail")
            .accessibilityIdentifier("railGrabber")
            .accessibilityAction(named: rail.trailing ? "Move to the left side" : "Move to the right side") {
                withAnimation(Self.spring) { rail.trailing.toggle() }
            }
    }

    @ViewBuilder private func albums(state: SongsState) -> some View {
        let albums = state.orderedAlbums()
        if albums.isEmpty {
            Spacer(minLength: 0)
        } else {
            SongsSleeveFlow(albums: albums, state: state,
                            rail: SleeveFlowRail(flow: rail.flow, captions: rail.showsWide))
                // The sleeves of the stacks reach the ends of the riffle, under a blur.
                .clipShape(.rect(cornerRadius: 18, style: .continuous))
                .frame(maxHeight: .infinity)
        }
    }

    private var lyrics: some View {
        GeometryReader { space in
            LyricsContent(ui: ui, width: space.size.width, height: space.size.height)
                .environment(\.lyricsCurve, nil)
                .environment(\.lyricsFont, 22)
                .contentShape(Rectangle())
                .onTapGesture { playPause(model.player) }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("railLyrics")
        }
    }

    /// Wider for larger sleeves with their titles over them, or narrower again.
    private var widthButton: some View {
        Button {
            withAnimation(Self.spring) { rail.wide.toggle() }
            Haptics.tick()
        } label: {
            Image(systemName: rail.wide ? "arrow.right.and.line.vertical.and.arrow.left" : "arrow.left.and.line.vertical.and.arrow.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 40, height: 40)
                .background(Theme.fill, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(rail.wide ? "Narrower" : "Wider")
        .accessibilityIdentifier("railWidth")
    }
}

/// The tint of the rail: the complement of the cover's glow beside the record, washed out, brightest on the edge that
/// faces the record and fading toward the far one.
struct PadRailTint: View {
    let glow: (vivid: Color, average: Color)?
    let trailing: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            if let glow {
                let tint = Self.complement(of: glow.vivid, dark: scheme == .dark)
                let strength = scheme == .dark ? 1.3 : 1.0
                LinearGradient(stops: [
                    .init(color: tint.opacity(0.24 * strength), location: 0),
                    .init(color: tint.opacity(0.1 * strength), location: 0.45),
                    .init(color: tint.opacity(0.2 * strength), location: 1),
                ], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [tint.opacity(0.3 * strength), tint.opacity(0)],
                               center: UnitPoint(x: trailing ? 0 : 1, y: 0.4), startRadius: 0, endRadius: 420)
            }
        }
        .animation(.easeInOut(duration: 0.6), value: glow.map { "\($0.vivid)" })
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The hue across the painter's colour wheel from the glow's, with little of its colour left. The painter's wheel
    /// (red, yellow, blue) pairs violet with yellow, blue with orange and red with green. The screen's wheel (red,
    /// green, blue) would pair violet with a yellow-green that reads as green once it is washed out.
    static func complement(of color: Color, dark: Bool) -> Color {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        let opposite = (painterHue(of: hue * 360) + 180).truncatingRemainder(dividingBy: 360)
        return Color(hue: screenHue(of: opposite) / 360, saturation: min(0.32, saturation * 0.45),
                     brightness: dark ? 0.75 : 0.82)
    }

    /// Hues in degrees on the screen's wheel, and where the same colours sit on the painter's wheel: red, orange,
    /// yellow, green, blue, violet and red again.
    private static let wheels: [(screen: CGFloat, painter: CGFloat)] = [
        (0, 0), (30, 60), (60, 120), (120, 180), (240, 240), (280, 300), (360, 360),
    ]

    static func painterHue(of screen: CGFloat) -> CGFloat {
        convert(screen, from: \.screen, to: \.painter)
    }

    static func screenHue(of painter: CGFloat) -> CGFloat {
        convert(painter, from: \.painter, to: \.screen)
    }

    private static func convert(_ hue: CGFloat, from: KeyPath<(screen: CGFloat, painter: CGFloat), CGFloat>,
                                to: KeyPath<(screen: CGFloat, painter: CGFloat), CGFloat>) -> CGFloat {
        let hue = min(360, max(0, hue))
        for (low, high) in zip(wheels, wheels.dropFirst()) where hue <= high[keyPath: from] {
            let part = (hue - low[keyPath: from]) / (high[keyPath: from] - low[keyPath: from])
            return low[keyPath: to] + part * (high[keyPath: to] - low[keyPath: to])
        }
        return hue
    }
}

/// Albums and Lyrics at the top of the rail, in a capsule with the one that shows selected: each a glyph over its
/// name in the narrow rail, and beside it in the wide one.
private struct PadRailSwitch: View {
    let lyrics: Bool
    let wide: Bool
    let pick: (Bool) -> Void

    var body: some View {
        HStack(spacing: 2) {
            segment("square.stack", label: "Albums", selected: !lyrics, identifier: "railAlbums") { pick(false) }
            segment("quote.bubble", label: "Lyrics", selected: lyrics, identifier: "railLyricsButton") { pick(true) }
        }
        .padding(3)
        .background(Theme.fill, in: .rect(cornerRadius: wide ? 20 : 14, style: .continuous))
    }

    private func segment(_ glyph: String, label: String, selected: Bool, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if wide {
                    HStack(spacing: 6) {
                        Image(systemName: glyph)
                            .font(.system(size: 13, weight: .semibold))
                        Text(label)
                            .font(Theme.font(14, .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                } else {
                    VStack(spacing: 2) {
                        Image(systemName: glyph)
                            .font(.system(size: 13, weight: .semibold))
                        Text(label)
                            .font(Theme.font(10, .semibold))
                    }
                    .frame(width: 44, height: 40)
                }
            }
            .lineLimit(1)
            .foregroundStyle(selected ? Theme.ink : Theme.muted.opacity(0.75))
            .background(selected ? Theme.card : .clear, in: .rect(cornerRadius: wide ? 17 : 11, style: .continuous))
            .shadow(color: selected ? Theme.shadow : .clear, radius: 3, y: 1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(identifier)
    }
}

/// Recents and the folders, in a section above the albums that opens and closes. A recent song plays, and a folder
/// opens on the songs face.
private struct PadRailMore: View {
    @Environment(AppModel.self) private var model
    @Environment(\.turnPage) private var turnPage
    let state: SongsState
    let wide: Bool
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 14, weight: .semibold))
                    if wide {
                        Text("Recents and folders")
                            .font(Theme.font(14, .semibold))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 12)
                .frame(maxWidth: wide ? .infinity : nil)
                .frame(height: 36)
                .background(Theme.fill, in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Recents and folders")
            .accessibilityValue(open ? "Open" : "Closed")
            .accessibilityIdentifier("railMore")
            if open {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 12) {
                        recents
                        folders
                    }
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.hidden)
                .frame(maxHeight: 320)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    @ViewBuilder private var recents: some View {
        let songs = Array(model.library.recents.prefix(wide ? 20 : 8))
        if !songs.isEmpty {
            header("Recents")
            if wide {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(songs) { SongsRecentRecord(song: $0, state: state) }
                    }
                }
                .scrollIndicators(.hidden)
            } else {
                VStack(spacing: 10) {
                    ForEach(songs) { song in
                        Button { state.play(song, .recents) } label: {
                            SongsRecord(song: song, size: 64, spinning: model.player.song?.id == song.id && model.player.isPlaying)
                        }
                        .buttonStyle(SongsPressStyle())
                        .accessibilityLabel(song.title)
                        .accessibilityValue(song.artist)
                        .accessibilityIdentifier("railRecent.\(song.title)")
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private var folders: some View {
        let library = model.library
        let _ = state.version
        let current = model.mac?.current
        let macFolders = current.map { library.macFolders(macID: $0.id, synced: model.syncedRoot(macID: $0.id)) } ?? []
        if !library.hidesIPhone || !macFolders.isEmpty {
            header("Folders")
            VStack(spacing: 4) {
                if !library.hidesIPhone {
                    folder(.iPhone, icon: "iphone", name: "iPhone", count: library.visibleLocalSongs.count, muted: false)
                }
                if let current {
                    let away = !model.macAnswers(current.id)
                    ForEach(macFolders, id: \.root) { item in
                        folder(.mac(macID: current.id, root: item.root), icon: "folder", name: "\(item.root) (\(current.name))",
                               count: item.count, muted: away)
                    }
                }
            }
        }
    }

    private func header(_ text: String) -> some View {
        Text(text)
            .font(Theme.font(12, .semibold))
            .foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, alignment: wide ? .leading : .center)
            .padding(.horizontal, wide ? 6 : 0)
    }

    /// A folder opens on the songs face, with the page turned to it.
    private func folder(_ ref: FolderRef, icon: String, name: String, count: Int, muted: Bool) -> some View {
        Button {
            state.closeSearch()
            state.path = [ref]
            turnPage(.down)
        } label: {
            Group {
                if wide {
                    SongsFolderLabel(icon: icon, name: name, count: count, muted: muted)
                        .padding(.horizontal, 10)
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: icon)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(muted ? Theme.muted.opacity(0.45) : Theme.honeyText)
                        Text(name)
                            .font(Theme.font(11, .semibold))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
            }
            .background(Theme.card, in: .rect(cornerRadius: 14, style: .continuous))
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(SongsPressStyle())
        .accessibilityLabel(name)
        .accessibilityValue(muted ? "Not reachable" : spacedCount(count))
        .accessibilityIdentifier("railFolder.\(name)")
    }
}
