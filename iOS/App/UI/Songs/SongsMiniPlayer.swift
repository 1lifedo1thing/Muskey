import SwiftUI

/// The record of the song that is loaded, floating at the bottom right of the songs face and its folders. It turns
/// while the song plays and rests while it is paused, and a tap turns the page back to the player.
struct SongsMiniPlayer: View {
    let state: SongsState
    @Environment(AppModel.self) private var model
    @Environment(\.turnPage) private var turnPage

    static let size: CGFloat = 60
    /// Room under the last rows of a list, so nothing stays hidden under the record.
    static let room: CGFloat = size + 30

    var body: some View {
        ZStack {
            if let song = model.player.song {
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
        // A toast at the bottom pushes the record up instead of sliding under it.
        .padding(.bottom, state.toast == nil ? 8 : 66)
        .animation(.spring(duration: 0.35), value: model.player.song?.id)
        .animation(.spring(duration: 0.35), value: state.toast == nil)
    }
}

extension View {
    /// Room at the bottom of a list of the songs face for the mini player, while a song is loaded.
    func songsMiniPlayerRoom(_ song: Song?) -> some View {
        contentMargins(.bottom, song == nil ? 0 : SongsMiniPlayer.room, for: .scrollContent)
    }
}
