import SwiftUI

/// The title and the artist below the record or in the top row. The title follows a finger that slides it sideways.
/// Released towards the left, it plays the next song, and released towards the right, the previous one. The title
/// then flies off that way and smears into a blur at the edge of the screen, and the next song's title comes in from
/// the other side and settles (`SkipFlight`). Released after a short slide, it springs back. The title on the
/// cover and along the grooves is drawn by the record.
struct SongTitle: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let place: SongTitlePlace
    @ScaledMetric(relativeTo: .title) private var largeSize: CGFloat = 26
    @ScaledMetric(relativeTo: .body) private var largeArtist: CGFloat = 16
    /// Smaller under the lyrics, which need the room more than the title.
    @ScaledMetric(relativeTo: .title) private var lyricsSize: CGFloat = 21
    @ScaledMetric(relativeTo: .body) private var lyricsArtist: CGFloat = 14
    @ScaledMetric(relativeTo: .headline) private var barSize: CGFloat = 16
    @ScaledMetric(relativeTo: .footnote) private var barArtist: CGFloat = 13
    /// How far the finger moved the title.
    @State private var dragged: CGFloat = 0
    /// The title springs back after a slide that was too short. The spring is an animation on the title's offset, on
    /// only while it springs back, so that the offset follows the finger without one while it drags.
    @State private var springing = false
    @State private var width: CGFloat = 400

    /// The longest smear on each side of the title, in points.
    private static let smear: CGFloat = 70

    var body: some View {
        let song = model.player.song
        let flight = ui.flight
        TimelineView(.animation(paused: flight == nil)) { context in
            let pose = flight?.pose(of: .title, at: context.date, distance: width * 0.6, smear: Self.smear) ?? .rest
            // While it leaves, the title keeps the song that it showed, which already changed.
            let leaving = pose.leaving ? flight : nil
            ZStack {
                names(title: leaving?.title ?? song?.title ?? "Nothing playing", artist: leaving.map(\.artist) ?? song?.artist)
                    .id(leaving.map { AnyHashable("flight-\($0.id)") } ?? song.map { AnyHashable($0.id) })
                    // A song that changes without a swipe, after the last one ended or from the list of songs, slides
                    // in calmly. A skip has its own flight.
                    .transition(flight == nil ? .asymmetric(insertion: .push(from: .trailing), removal: .opacity) : .identity)
            }
            .animation(flight == nil ? .snappy(duration: 0.3) : nil, value: song?.id)
            .modifier(FlightEffect(pose: pose, reach: Self.smear))
        }
        .offset(x: dragged)
        .animation(springing ? .spring(duration: 0.25, bounce: 0) : nil, value: dragged)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .contentShape(Rectangle())
        .gesture(swipe)
        .accessibilityElement(children: .ignore)
        // The song that plays, also while the old title is still on its way out.
        .accessibilityLabel([song?.title ?? "Nothing playing", song?.artist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityIdentifier(place == .below ? "title" : "topTitle")
    }

    private func names(title: String, artist: String?) -> some View {
        let large = place == .below
        let lyrics = large && model.discFace == .lyrics
        // A title or an artist too long for the width scrolls, so it can be read whole.
        return VStack(spacing: 2) {
            Marquee {
                Text(title)
                    .font(Theme.font(lyrics ? lyricsSize : large ? largeSize : barSize, large ? .heavy : .bold))
                    .tracking(large ? -0.26 : 0)
                    .foregroundStyle(Theme.ink)
            }
            if let artist, !artist.isEmpty {
                Marquee {
                    Text(artist)
                        .font(Theme.font(lyrics ? lyricsArtist : large ? largeArtist : barArtist, large ? .semibold : .medium))
                        .foregroundStyle(Theme.muted.opacity(0.8))
                }
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .multilineTextAlignment(.center)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private var swipe: some Gesture {
        // A short start distance, so that the title moves with the finger almost from the moment it moves.
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                let dx = value.translation.width
                springing = false
                // On the last song there is no next one, so the title gives only a little to the left.
                dragged = dx < 0 && !model.player.hasNext ? dx * 0.25 : dx
            }
            .onEnded { value in
                let dx = value.predictedEndTranslation.width
                let horizontal = abs(value.translation.width) > abs(value.translation.height)
                let forward = dx < 0
                guard horizontal, abs(dx) > 60 || abs(value.translation.width) > 50, !forward || model.player.hasNext else {
                    springing = true
                    dragged = 0
                    // Under the lyrics, a swipe up or down on the title sends them away and brings the record back, as
                    // one from the credit above it does. The lines scroll with a swipe up or down on them.
                    let dy = value.translation.height
                    if !horizontal, model.discFace == .lyrics, abs(dy) > 40 || abs(value.predictedEndTranslation.height) > 100 {
                        ui.showDiscFace(.record, of: model)
                    }
                    return
                }
                Haptics.tap()
                // The flight starts where the finger left the title, in the same update that takes the drag away, and
                // as fast as the finger was moving the way of the skip.
                let speed = value.velocity.width
                ui.skip(forward: forward, of: model, titleFrom: dragged, speed: max(0, forward ? -speed : speed))
                dragged = 0
            }
    }
}
