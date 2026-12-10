import SwiftUI

/// Settings > Help > Setup: the topics of the first launch's Setup on one page, each with what it does.
struct HelpSetupPage: View {
    let state: SongsState
    @Environment(AppModel.self) private var model

    private var paired: Bool {
        _ = state.version
        return model.mac?.current != nil
    }

    var body: some View {
        List {
            topic("Mac") { SetupMacTopic(state: state) }
            topic("Songs on this iPhone") { SetupPhoneTopic() }
            topic("Synced folder") {
                if paired {
                    SetupSyncedTopic(state: state)
                } else {
                    SetupText("Pair a Mac first")
                }
            }
            topic("Mac songs") {
                MacSongsPicker()
                SetupText("Output in Settings > Macs picks where Mac songs are heard. With Mac, the iPhone works as a remote.")
            }
            topic("Album view") {
                SetupText("Automatic shows the grid in A–Z and the vinyl cabinet in Smart and Random. Settings > Album view picks one for every order.")
            }
            topic("Links") {
                SetupText("A YouTube or Spotify link pasted in Search, or shared to Muskey, shows its songs. Add Album saves a whole album with its tags and cover.")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listSectionSpacing(14)
        .background(Theme.background)
        .font(Theme.font(16, .medium))
        .foregroundStyle(Theme.ink)
        .navigationTitle("Setup")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func topic(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 14) { content() }
                .padding(.vertical, 8)
                .listRowBackground(Theme.card)
        } header: {
            SongsHeader(title)
        }
    }
}
