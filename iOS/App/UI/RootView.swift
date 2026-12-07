import SwiftUI

/// The one screen: the player face, which turns over to the songs face.
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 12) {
                Text(model.player.song?.title ?? "Nothing playing").font(Theme.font(22, .semibold)).foregroundStyle(Theme.ink)
                Text(model.player.shiftedKey?.shortName ?? "").font(Theme.font(17)).foregroundStyle(Theme.honeyText)
            }
        }
    }
}
