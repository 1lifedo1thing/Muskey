import SwiftUI

/// Turns the whole disc, the record with the ring around it, over around its horizontal middle to show the songs that
/// the song plays among on its back. A slide up on the record turns it over. A slide down on the list's heading, a
/// pull down past the top of the list, a swipe left or right on it, or a tap on a song turns it back.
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

/// The turn itself, drawn frame by frame: the bottom edge comes up towards the eye, as the finger pushed it, and a
/// turn back brings the top edge down again, as the pull down past the top of the list does. The recording screen's
/// field turns over to its recordings the same way.
struct DiscFlip<Back: View>: ViewModifier, Animatable {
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
                .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), perspective: 0.35)
                .opacity(front ? 1 : 0)
                .allowsHitTesting(front)
                .accessibilityHidden(!front)
            // The list is only built while the disc turns or shows it.
            if progress > 0.001 {
                back
                    .rotation3DEffect(.degrees(angle - 180), axis: (x: 1, y: 0, z: 0), perspective: 0.35)
                    .opacity(front ? 0 : 1)
                    .allowsHitTesting(!front)
                    .accessibilityHidden(front)
            }
        }
        // Drawn from `progress` alone, so the scroll view inside the list doesn't animate on its own (RootView).
        .transaction { $0.animation = nil }
    }
}

/// The songs of the album, the artist, the queue, Recents or the folder that the song was started from, on the back
/// of the disc: a square sleeve with rounded corners over the blurred cover, listed like the back of a record with
/// the number, the title, the key and the length of each song. The song that plays is in honey and scrolls to the
/// middle.
struct TrackListDisc: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let size: CGFloat

    /// The margin on every side of the sleeve, so the list sits in the square with the same space all around.
    private var inset: CGFloat { (size * 0.075).rounded() }
    /// The rows' highlight reaches this far past the text on each side.
    private static let rowPad: CGFloat = 8

    var body: some View {
        let player = model.player
        let list = TrackList(player: player, library: model.library)
        let current = player.song?.id
        let shape = RoundedRectangle(cornerRadius: size * 0.09, style: .continuous)
        let numbers = Self.numberWidth(list.songs.count)
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                header(list)
                    .padding(.horizontal, inset)
                    .padding(.top, inset)
                Rectangle()
                    .fill(Theme.ink.opacity(0.14))
                    .frame(height: 1)
                    .padding(.horizontal, inset)
                    .padding(.top, 10)
            }
            // The heading doesn't scroll, so a slide down that starts on it turns the disc back to the record without
            // the list having to reach its top first.
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onEnded { value in
                        let dx = value.translation.width, dy = value.translation.height
                        guard dy > abs(dx) * 1.3, dy > 40 || value.predictedEndTranslation.height > 120 else { return }
                        ui.showTracks(false, of: model)
                    }
            )
            ScrollViewReader { reader in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(Array(list.songs.enumerated()), id: \.element.id) { index, song in
                            row(song, number: index + 1, numbers: numbers, current: song.id == current, artist: list.showsArtist) {
                                choose(song, in: list)
                            }
                            .id(song.id)
                        }
                    }
                    .padding(.horizontal, inset - Self.rowPad)
                    .padding(.vertical, 8)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.always, axes: .vertical)
                // The pull that turns the disc back ends the scroll at once: a finger that kept scrolling the list
                // while it turns edge-on gives UIKit a NaN offset, and the app crashed.
                .scrollDisabled(model.discFace != .tracks)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, top in
                    // A pull down past the top of the list turns the disc back, the opposite way of the slide up that
                    // turned it over.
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
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.05),
                    .init(color: .black, location: 0.88),
                    .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
            .padding(.bottom, inset * 0.5)
        }
        .frame(width: size, height: size)
        .background { SleeveBackdrop(cover: ui.cover, glow: ui.glow, size: size) }
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.cardLine, lineWidth: 1) }
        .compositingGroup()
        .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
        .contentShape(shape)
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
        // A list that empties while it shows (the Queue cleared, an album removed) turns the disc back to the record.
        .onChange(of: list.songs.isEmpty, initial: true) { _, empty in
            if empty, model.discFace == .tracks { ui.showTracks(false, of: model) }
        }
    }

    /// The list on the back of the disc has songs to show.
    static func hasSongs(in model: AppModel) -> Bool {
        !TrackList(player: model.player, library: model.library).songs.isEmpty
    }

    /// Room for the widest number in the list, so every title starts at the same place.
    private static func numberWidth(_ count: Int) -> CGFloat {
        count >= 100 ? 26 : count >= 10 ? 18 : 10
    }

    /// The name of the list on the left, with the album's artist under it, and the length of the whole list on the
    /// right, over the column of lengths.
    private func header(_ list: TrackList) -> some View {
        let total = list.songs.reduce(0) { $0 + max(0, $1.duration) }
        return HStack(alignment: .lastTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(list.name)
                    .font(Theme.font(17, .heavy))
                    .foregroundStyle(Theme.ink)
                    .accessibilityIdentifier("tracksName")
                if let artist = list.artist {
                    Text(artist)
                        .font(Theme.font(13, .semibold))
                        .foregroundStyle(Theme.muted.opacity(0.85))
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if total > 0 {
                Text(timeText(total))
                    .font(Theme.font(12, .bold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.muted.opacity(0.8))
                    .accessibilityLabel("Total length \(timeText(total))")
            }
        }
    }

    private func row(_ song: Song, number: Int, numbers: CGFloat, current: Bool, artist: Bool,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(verbatim: "\(number)")
                    .font(Theme.font(12, .bold))
                    .monospacedDigit()
                    .foregroundStyle(current ? Theme.honeyText : Theme.muted.opacity(0.6))
                    .frame(width: numbers, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    // One size for every row, so a title never wraps differently when it becomes the one that plays.
                    Text(song.title)
                        .font(Theme.font(15, current ? .heavy : .semibold))
                        .foregroundStyle(current ? Theme.honeyText : Theme.ink.opacity(0.86))
                    if artist {
                        Text(song.artist)
                            .font(Theme.font(12, .medium))
                            .foregroundStyle(Theme.muted.opacity(0.75))
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                key(of: song, current: current)
                    .frame(width: 34, alignment: .trailing)
                Text(song.duration > 0 ? timeText(song.duration) : "")
                    .font(Theme.font(12, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.muted.opacity(0.75))
                    .frame(width: 36, alignment: .trailing)
            }
            .padding(.horizontal, Self.rowPad)
            .padding(.vertical, artist ? 6 : 8)
            .background(current ? Theme.honeyTint : .clear, in: .rect(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current ? [.isSelected] : [])
        .accessibilityIdentifier("track-\(song.title)")
    }

    /// The key that the song plays in: with the shift that plays for the current song, and the saved shift for the
    /// others, in honey when shifted.
    @ViewBuilder
    private func key(of song: Song, current: Bool) -> some View {
        if let key = song.key.flatMap(MusicKey.init) {
            let shift = current ? model.player.semitones : (model.player.memory[song]?.semitones ?? 0)
            SongsKeyName(key: key.transposed(shift))
                .font(Theme.font(13, .bold))
                .foregroundStyle(shift != 0 ? Theme.honeyText : Theme.ink)
                .lineLimit(1)
                .fixedSize()
        }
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
    /// The album's artist, under the name of an album.
    var artist: String?
    /// The rows carry the artist too, where the songs come from different artists.
    var showsArtist: Bool

    @MainActor
    init(player: Player, library: Library) {
        context = player.context
        songs = player.contextSongs
        showsArtist = false
        switch player.context {
        case let .album(id):
            let album = library.album(id: id)
            name = album?.title ?? player.song?.album ?? ""
            artist = album?.artist ?? player.song?.artist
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
                artist = album.artist
                songs = album.songs
                context = .album(id: album.id)
            } else {
                name = player.song?.album ?? ""
            }
        }
    }
}

/// Behind the list on the sleeve: the cover, blurred to its colours, under a veil of the background colour that keeps
/// the text readable over any cover. Without a cover, the card colour with the cover's glow.
private struct SleeveBackdrop: View {
    let cover: UIImage?
    let glow: (vivid: Color, average: Color)?
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            Theme.card
            if let cover {
                Image(uiImage: cover)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .blur(radius: size * 0.08, opaque: true)
                    // The blur darkens the edges; a little larger, they stay outside the sleeve.
                    .scaleEffect(1.15)
            } else if let glow {
                RadialGradient(stops: [
                    .init(color: glow.average.opacity(dark ? 0.3 : 0.34), location: 0),
                    .init(color: glow.vivid.opacity(dark ? 0.26 : 0.2), location: 0.55),
                    .init(color: .clear, location: 1),
                ], center: .center, startRadius: 0, endRadius: size * 0.7)
            }
            Theme.background.opacity(dark ? 0.58 : 0.64)
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
