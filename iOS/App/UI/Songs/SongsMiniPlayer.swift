import SwiftUI

/// The record of the song that is loaded, floating at the bottom right of the songs face and its folders. It turns
/// while the song plays and rests while it is paused, and a tap turns the page back to the player.
struct SongsMiniPlayer: View {
    let state: SongsState
    @Environment(AppModel.self) private var model
    @Environment(\.turnPage) private var turnPage

    static let size: CGFloat = 60
    /// The record with its glass rim.
    static let outer: CGFloat = size + 10
    /// Room under the last rows of a list, so nothing stays hidden under the record.
    static let room: CGFloat = size + 30

    /// Room under the last rows of a list for the record, or for the glass button of the controls without one.
    static func room(_ song: Song?) -> CGFloat { song == nil ? SongsFloatingControls.room : room }

    /// The space under the record. A toast at the bottom pushes it up instead of sliding under it.
    static func bottom(toast: Bool) -> CGFloat { toast ? 66 : 8 }

    var body: some View {
        ZStack {
            // Taken out rather than only faded while a row's swipe buttons show: a glass button keeps its place in
            // VoiceOver and stays hittable at opacity 0.
            if let song = model.player.song, state.openSwipes.isEmpty {
                Button {
                    Haptics.tap()
                    turnPage(.down)
                } label: {
                    SongsRecord(song: song, size: Self.size, spinning: model.player.isPlaying)
                        .padding(5)
                        .contentShape(.circle)
                }
                .buttonStyle(SongsPressStyle())
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Now Playing")
                .accessibilityValue(song.title)
                .accessibilityIdentifier("miniPlayer")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.trailing, 16)
        .padding(.bottom, Self.bottom(toast: state.toast != nil))
        .songsFadeForSwipes(state)
        .animation(.spring(duration: 0.35), value: model.player.song?.id)
        .animation(.spring(duration: 0.35), value: state.toast == nil)
    }
}

extension View {
    /// Fades out the bottom right corner while a row's swipe buttons show, and brings it back once they close.
    func songsFadeForSwipes(_ state: SongsState) -> some View {
        let open = !state.openSwipes.isEmpty
        return opacity(open ? 0 : 1)
            .allowsHitTesting(!open)
            .animation(.easeOut(duration: 0.18), value: open)
    }

    /// Room at the bottom of a list of the songs face for the glass controls and the record of a loaded song.
    func songsMiniPlayerRoom(_ song: Song?) -> some View {
        contentMargins(.bottom, SongsMiniPlayer.room(song), for: .scrollContent)
    }
}
