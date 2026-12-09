import SwiftUI

/// The top of the songs face in one row: Search on the left two thirds, then Record and Settings. Record opens the
/// recording screen. The Mac, its output and pairing live in Settings, and the gear gets a red dot while the Mac
/// doesn't answer or refuses the pairing key.
struct SongsTopBar: View {
    @Bindable var state: SongsState
    @Environment(AppModel.self) private var model
    /// A long press on Record just opened the recordings, so the tap that UIKit sends when the finger lifts does nothing.
    @State private var pressedLong = false

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                SongsSearchBar(text: $state.query)
                if model.studio != nil { recordButton }
                settingsButton
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    /// A red dot like a recorder's button. A tap pauses the player, opens the recording screen and starts a new
    /// recording; a long press opens the screen paused, on the recordings.
    private var recordButton: some View {
        Button {
            if pressedLong {
                pressedLong = false
                return
            }
            Haptics.tap()
            model.openRecordingScreen(onList: false)
        } label: {
            Circle()
                .fill(Theme.failed)
                .frame(width: 16, height: 16)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                pressedLong = true
                Haptics.flip()
                model.openRecordingScreen(onList: true)
            }
        )
        .accessibilityLabel("Record")
        .accessibilityAction(named: "Recordings") { model.openRecordingScreen(onList: true) }
        .accessibilityIdentifier("songs-record")
    }

    private var settingsButton: some View {
        let failure = state.macReminder
        return Button {
            Haptics.tap()
            state.showSettings = true
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 44, height: 44)
                .overlay(alignment: .topTrailing) {
                    if failure != nil {
                        Circle()
                            .fill(Theme.failed)
                            .frame(width: 9, height: 9)
                            .padding(1.5)
                            .background(Theme.background, in: .circle)
                            .offset(x: -6, y: 6)
                            .transition(.scale.combined(with: .opacity))
                            .accessibilityIdentifier("settings-badge")
                    }
                }
                .contentShape(.circle)
                .animation(.spring(duration: 0.35), value: failure)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Settings")
        .accessibilityValue(failure?.text ?? "")
    }
}
