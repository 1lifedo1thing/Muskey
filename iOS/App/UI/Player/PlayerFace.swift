import SwiftUI

/// The player face: top row, disc (ring and record or lyrics), song title and dock.
struct PlayerFace: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 12) {
            Text(model.player.song?.title ?? "Nothing playing").font(Theme.font(22, .semibold)).foregroundStyle(Theme.ink)
            Text(model.player.shiftedKey?.shortName ?? "").font(Theme.font(17)).foregroundStyle(Theme.honeyText)
            Button("Songs") { model.face = .songs }
        }
    }
}
