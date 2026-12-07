import SwiftUI

/// The top of the songs face in one row: Search on the left two thirds, then Record and Settings. The recording pill
/// shows under it while the microphone records. The Mac, its output and pairing live in Settings, and the gear gets a
/// red dot while the Mac doesn't answer or refuses the pairing key.
struct SongsTopBar: View {
    @Bindable var state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 10) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    SongsSearchBar(text: $state.query)
                    if state.micFailed {
                        SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText, height: 32) {
                            state.toggleRecording()
                        }
                        SongsDismissButton { state.micFailed = false }
                    }
                    if model.recorder != nil { recordButton }
                    settingsButton
                }
            }
            if state.isRecording, let recorder = model.recorder {
                SongsRecordingPill(recorder: recorder) { state.stopRecording() }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .animation(.spring(duration: 0.35), value: state.isRecording)
        .animation(.spring(duration: 0.35), value: state.micFailed)
    }

    /// A red dot like a recorder's button, a red square while it records.
    private var recordButton: some View {
        Button { state.toggleRecording() } label: {
            RoundedRectangle(cornerRadius: state.isRecording ? 3 : 8, style: .continuous)
                .fill(state.micFailed ? Theme.failedText : Theme.failed)
                .frame(width: state.isRecording ? 14 : 16, height: state.isRecording ? 14 : 16)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
                .animation(.snappy(duration: 0.2), value: state.isRecording)
        }
        .buttonStyle(.plain)
        .glassEffect(state.micFailed ? .regular.tint(Theme.failed.opacity(0.3)).interactive() : .regular.interactive(), in: .circle)
        .accessibilityLabel("Record")
        .accessibilityAddTraits(state.isRecording ? .isSelected : [])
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

/// The red pill while the microphone records: a pulsing dot, the elapsed time, a level meter and Stop.
struct SongsRecordingPill: View {
    let recorder: MicRecorder
    let stop: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            TimelineView(.animation(minimumInterval: 1 / 20)) { context in
                let pulse = reduceMotion ? 1 : 0.6 + 0.4 * abs(sin(context.date.timeIntervalSinceReferenceDate * 2.6))
                HStack(spacing: 12) {
                    Circle().fill(Theme.failed).frame(width: 9, height: 9).opacity(pulse)
                    Text(timeText(recorder.elapsed))
                        .font(Theme.font(17, .bold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.ink)
                        .accessibilityIdentifier("recording-time")
                    meter(level: CGFloat(recorder.level))
                }
            }
            SongsCapsuleButton(title: "Stop", systemImage: "stop.fill", tint: SongsPalette.honey, textColor: SongsPalette.honeyInk, height: 36, action: stop)
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(height: 48)
        .background(Theme.redTint, in: .capsule)
    }

    /// The web remote's `.rec-meter`: a short bar that fills with the input level, red when it's close to clipping.
    private func meter(level: CGFloat) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fill)
                Capsule()
                    .fill(level > 0.9 ? Theme.failed : Theme.honeyText)
                    .frame(width: max(8, proxy.size.width * min(1, level)))
            }
        }
        .frame(height: 8)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }
}
