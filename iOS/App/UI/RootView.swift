import SwiftUI

/// The one screen: the player face, which turns over to the songs face.
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            PlayerFace()
                .opacity(model.face == .player ? 1 : 0)
                .rotation3DEffect(.degrees(model.face == .player ? 0 : -180), axis: (x: 1, y: 0, z: 0), perspective: 0.4)
                .allowsHitTesting(model.face == .player)
            SongsFace()
                .opacity(model.face == .songs ? 1 : 0)
                .rotation3DEffect(.degrees(model.face == .songs ? 0 : 180), axis: (x: 1, y: 0, z: 0), perspective: 0.4)
                .allowsHitTesting(model.face == .songs)
        }
        .animation(.spring(duration: 0.5, bounce: 0.15), value: model.face)
    }
}
