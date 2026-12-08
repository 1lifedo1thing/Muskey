import SwiftUI

/// The title and the artist below the record or in the top row. A swipe left plays the next song and a swipe right
/// the previous one. The title on the cover and along the grooves is drawn by the record.
struct SongTitle: View {
    @Environment(AppModel.self) private var model
    let place: SongTitlePlace
    @ScaledMetric(relativeTo: .title) private var largeSize: CGFloat = 26
    @ScaledMetric(relativeTo: .body) private var largeArtist: CGFloat = 16
    /// Smaller under the lyrics, which need the room more than the title.
    @ScaledMetric(relativeTo: .title) private var lyricsSize: CGFloat = 21
    @ScaledMetric(relativeTo: .body) private var lyricsArtist: CGFloat = 14
    @ScaledMetric(relativeTo: .headline) private var barSize: CGFloat = 16
    @ScaledMetric(relativeTo: .footnote) private var barArtist: CGFloat = 13
    @State private var dragged: CGFloat = 0
    /// The edge that the next title comes in from, after a swipe.
    @State private var from: Edge = .trailing

    var body: some View {
        let song = model.player.song
        let large = place == .below
        let lyrics = large && model.discFace == .lyrics
        ZStack {
            VStack(spacing: 2) {
                Text(song?.title ?? "Nothing playing")
                    .font(Theme.font(lyrics ? lyricsSize : large ? largeSize : barSize, large ? .heavy : .bold))
                    .tracking(large ? -0.26 : 0)
                    .foregroundStyle(Theme.ink)
                if let artist = song?.artist, !artist.isEmpty {
                    Text(artist)
                        .font(Theme.font(lyrics ? lyricsArtist : large ? largeArtist : barArtist, large ? .semibold : .medium))
                        .foregroundStyle(Theme.muted.opacity(0.8))
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .multilineTextAlignment(.center)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .id(song?.id)
            .transition(.asymmetric(insertion: .push(from: from), removal: .opacity))
        }
        .animation(.snappy(duration: 0.3), value: song?.id)
        .offset(x: dragged)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .gesture(swipe)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(place == .below ? "title" : "topTitle")
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                dragged = value.translation.width * 0.5
            }
            .onEnded { value in
                let dx = value.predictedEndTranslation.width
                let horizontal = abs(value.translation.width) > abs(value.translation.height)
                withAnimation(.spring(duration: 0.3)) { dragged = 0 }
                guard horizontal, abs(dx) > 60 || abs(value.translation.width) > 50 else { return }
                let player = model.player
                // On the last song, the title only springs back.
                if dx < 0, !player.hasNext { return }
                Haptics.tap()
                from = dx < 0 ? .trailing : .leading
                Task {
                    if dx < 0 { await player.next() } else { await player.previous() }
                }
            }
    }
}
