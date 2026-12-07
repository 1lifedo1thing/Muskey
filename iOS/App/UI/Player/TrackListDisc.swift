import SwiftUI

/// Turns the whole disc, the record with the ring around it, over around its horizontal middle to show the songs that
/// the song plays among on its back. A slide down on the record turns it over; a pull down past the top of the list,
/// a swipe left or right on it, or a tap on a song turns it back.
struct DiscTracks: ViewModifier {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let size: CGFloat

    func body(content: Content) -> some View {
        let progress = Self.frozenProgress ?? (model.discFace == .tracks ? 1.0 : 0.0)
        content.modifier(DiscFlip(progress: progress, back: TrackListDisc(ui: ui, size: size)))
    }

    /// A turn held at one point for screenshots: `--flip=0.4` (mock launches only).
    static let frozenProgress: Double? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--mock") else { return nil }
        return arguments.first { $0.hasPrefix("--flip=") }.flatMap { Double($0.dropFirst(7)) }
    }()
}

/// The turn itself, drawn frame by frame: the top edge comes down towards the eye, as the finger pulled it.
private struct DiscFlip<Back: View>: ViewModifier, Animatable {
    var progress: Double
    let back: Back

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let angle = progress * 180
        let front = angle <= 90
        ZStack {
            content
                .rotation3DEffect(.degrees(-angle), axis: (x: 1, y: 0, z: 0), perspective: 0.35)
                .opacity(front ? 1 : 0)
                .allowsHitTesting(front)
                .accessibilityHidden(!front)
            // The list is only built while the disc turns or shows it.
            if progress > 0.001 {
                back
                    .rotation3DEffect(.degrees(180 - angle), axis: (x: 1, y: 0, z: 0), perspective: 0.35)
                    .opacity(front ? 0 : 1)
                    .allowsHitTesting(!front)
                    .accessibilityHidden(front)
            }
        }
        // Drawn from `progress` alone, so the scroll view inside the list doesn't animate on its own (RootView).
        .transaction { $0.animation = nil }
    }
}

/// The songs of the album, the artist, the queue, Recents or the folder that the song was started from, in the
/// circle of the disc. The song that plays is in honey and sits in the middle.
struct TrackListDisc: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let size: CGFloat

    var body: some View {
        let player = model.player
        let list = TrackList(player: player, library: model.library)
        let current = player.song?.id
        ZStack {
            Background(glow: ui.glow, size: size)
            ScrollViewReader { reader in
                ScrollView(.vertical) {
                    VStack(spacing: 2) {
                        ForEach(list.songs) { song in
                            row(song, current: song.id == current, artist: list.showsArtist) {
                                choose(song, in: list)
                            }
                            .id(song.id)
                        }
                    }
                    .padding(.vertical, size * 0.36)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.always, axes: .vertical)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, top in
                    // A pull down past the top of the list turns the disc back, as the slide down turned it over.
                    if top < -56 { ui.showTracks(false, of: model) }
                }
                .onAppear {
                    if let current { reader.scrollTo(current, anchor: .center) }
                }
                .onChange(of: current) {
                    guard let current else { return }
                    withAnimation(.smooth(duration: 0.4)) { reader.scrollTo(current, anchor: .center) }
                }
            }
            .mask {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0.12),
                    .init(color: .black, location: 0.3),
                    .init(color: .black, location: 0.72),
                    .init(color: .clear, location: 0.9),
                ], startPoint: .top, endPoint: .bottom)
            }
            .clipShape(.circle)
            VStack {
                Text(list.name)
                    .font(Theme.font(12, .bold))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(.ultraThinMaterial, in: .capsule)
                    .frame(maxWidth: size * 0.5)
                    .padding(.top, size * 0.08)
                    .accessibilityIdentifier("tracksName")
                Spacer()
            }
        }
        .frame(width: size, height: size)
        .contentShape(.circle)
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    let dx = value.translation.width, dy = value.translation.height
                    guard abs(dx) > abs(dy) * 1.3, abs(dx) > 50 || abs(value.predictedEndTranslation.width) > 120 else { return }
                    ui.showTracks(false, of: model)
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tracks")
        .accessibilityIdentifier("tracks")
        .accessibilityAction(named: "Record") { ui.showTracks(false, of: model) }
    }

    private func row(_ song: Song, current: Bool, artist: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 1) {
                // One size for every row, so a title never wraps differently when it becomes the one that plays.
                Text(song.title)
                    .font(Theme.font(16, current ? .heavy : .semibold))
                    .foregroundStyle(current ? Theme.honeyText : Theme.ink.opacity(0.72))
                if artist {
                    Text(song.artist)
                        .font(Theme.font(12, .medium))
                        .foregroundStyle(Theme.muted.opacity(current ? 0.9 : 0.6))
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, size * 0.15)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current ? [.isSelected] : [])
        .accessibilityIdentifier("track-\(song.title)")
    }

    /// Plays the song from the same list and turns the disc back to the record.
    private func choose(_ song: Song, in list: TrackList) {
        let player = model.player
        if song.id != player.song?.id {
            Task { await player.play(song, context: list.context) }
        }
        ui.showTracks(false, of: model)
    }
}

/// What the back of the disc lists: the list that the song was started from, or the song's album when it was played
/// on its own or from a search.
private struct TrackList {
    var name: String
    var songs: [Song]
    var context: PlaybackContext
    /// The rows carry the artist too, where the songs come from different artists.
    var showsArtist: Bool

    @MainActor
    init(player: Player, library: Library) {
        context = player.context
        songs = player.contextSongs
        showsArtist = false
        switch player.context {
        case let .album(id):
            name = library.album(id: id)?.title ?? player.song?.album ?? ""
        case let .artist(artist):
            name = artist
        case .queue:
            name = "Queue"
            showsArtist = true
        case .recents:
            name = "Recents"
            showsArtist = true
        case let .folder(id):
            let path = id.split(separator: ":").last.map(String.init) ?? ""
            name = (path as NSString).lastPathComponent
            showsArtist = true
        case .search, .single:
            if let song = player.song, let album = library.album(id: song.albumID) {
                name = album.title
                songs = album.songs
                context = .album(id: album.id)
            } else {
                name = player.song?.album ?? ""
            }
        }
    }
}

/// The back of the disc: the card colour with the cover's glow inside it.
private struct Background: View {
    let glow: (vivid: Color, average: Color)?
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            Circle().fill(Theme.card)
            Circle().fill(Theme.fill)
            if let glow {
                Circle()
                    .fill(RadialGradient(stops: [
                        .init(color: glow.average.opacity(dark ? 0.3 : 0.34), location: 0),
                        .init(color: glow.vivid.opacity(dark ? 0.26 : 0.2), location: 0.55),
                        .init(color: .clear, location: 1),
                    ], center: .center, startRadius: 0, endRadius: size * 0.6))
                    .blur(radius: 18)
                    .clipShape(.circle)
            }
            Circle().strokeBorder(Theme.cardLine, lineWidth: 1)
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
