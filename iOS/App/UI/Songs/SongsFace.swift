import SwiftUI

/// The songs face: Mac pill and gear, Search, Queue, Recents, albums by artist and folders.
struct SongsFace: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List(model.library.allSongs) { song in
            Button(song.title) {
                model.face = .player
                Task { await model.player.play(song, context: .single) }
            }
        }
    }
}
