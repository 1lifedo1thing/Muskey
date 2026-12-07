import SwiftUI

/// The top of the songs face: the Mac pill, the microphone and the gear, then the recording pill while it records.
struct SongsTopBar: View {
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 10) {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    SongsMacPill(state: state)
                    Spacer(minLength: 0)
                    if state.micFailed {
                        SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText, height: 32) {
                            state.toggleRecording()
                        }
                        SongsDismissButton { state.micFailed = false }
                    }
                    if model.recorder != nil { micButton }
                    GlassCircleButton(systemImage: "gearshape", label: "Settings") {
                        Haptics.tap()
                        state.showSettings = true
                    }
                }
            }
            // Under the Mac pill rather than beside it: the top row has no width left for a pill and two buttons on a
            // small iPhone.
            if let failure = state.macPillFailure {
                HStack(spacing: 8) {
                    Pill(text: failure.text, tint: Theme.redTint, textColor: Theme.redText)
                        .accessibilityIdentifier("mac-failure")
                    if failure == .pairAgain {
                        SongsCapsuleButton(title: "Scan", tint: Theme.fill, textColor: Theme.ink) {
                            Haptics.tap()
                            state.showPairing = true
                        }
                        .accessibilityIdentifier("mac-scan")
                    } else {
                        SongsCapsuleButton(title: "Retry", tint: Theme.fill, textColor: Theme.ink) { state.retryMac() }
                            .accessibilityIdentifier("mac-retry")
                    }
                    SongsDismissButton { state.dismissMacFailure() }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 4)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            if state.isRecording, let recorder = model.recorder {
                SongsRecordingPill(recorder: recorder) { state.stopRecording() }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .animation(.spring(duration: 0.35), value: state.isRecording)
        .animation(.spring(duration: 0.35), value: state.micFailed)
        .animation(.spring(duration: 0.35), value: state.macPillFailure)
    }

    private var micButton: some View {
        Button { state.toggleRecording() } label: {
            Image(systemName: state.isRecording ? "mic.fill" : "mic")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(state.micFailed ? Theme.failedText : state.isRecording ? Theme.failed : Theme.ink)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(state.micFailed ? .regular.tint(Theme.failed.opacity(0.3)).interactive() : .regular.interactive(), in: .circle)
        .accessibilityLabel("Record")
        .accessibilityAddTraits(state.isRecording ? .isSelected : [])
    }
}

/// The current Mac's name with a status dot. Its menu switches to another paired Mac, pairs a new one, and picks
/// where Mac songs are heard.
struct SongsMacPill: View {
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        let _ = state.version
        if let mac = model.mac, let current = mac.current {
            Menu {
                let others = mac.macs.filter { $0.id != current.id }
                if !others.isEmpty {
                    Section {
                        ForEach(others) { other in
                            Button { state.select(other) } label: { Label(other.name, systemImage: "macbook") }
                        }
                    }
                }
                Button { state.showPairing = true } label: { Label("Pair a Mac…", systemImage: "plus") }
                // Toggles rather than an inline Picker: the Picker makes a section of its own and the menu drops the
                // Output title.
                Section("Output") {
                    outputToggle("Mac", systemImage: "macbook", output: .mac, mac: mac)
                    outputToggle("iPhone", systemImage: "iphone", output: .iPhone, mac: mac)
                }
            } label: {
                label(name: current.name, status: mac.status(of: current), failed: state.macPillFailure != nil)
            }
            .accessibilityLabel(current.name)
            .accessibilityValue(statusText(mac.status(of: current)))
            .accessibilityIdentifier("mac-pill")
        } else {
            Button { state.showPairing = true } label: {
                HStack(spacing: 7) {
                    Image(systemName: "plus").font(.system(size: 13, weight: .bold))
                    Text("Pair a Mac").font(Theme.font(15, .semibold)).lineLimit(1)
                }
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 14)
                .frame(height: 44)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityIdentifier("mac-pill")
        }
    }

    private func outputToggle(_ title: String, systemImage: String, output: MacOutput, mac: any MacService) -> some View {
        Toggle(isOn: Binding(get: { mac.output == output }, set: { on in
            guard on else { return }
            Haptics.tick()
            mac.output = output
            state.version += 1
        })) {
            Label(title, systemImage: systemImage)
        }
    }

    private func label(name: String, status: MacStatus, failed: Bool) -> some View {
        HStack(spacing: 7) {
            Circle().fill(dot(status)).frame(width: 8, height: 8)
            Text(name).font(Theme.font(15, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.muted.opacity(0.6))
        }
        .padding(.leading, 14)
        .padding(.trailing, 13)
        .frame(height: 44)
        .contentShape(.capsule)
        .glassEffect(failed ? .regular.tint(Theme.failed.opacity(0.3)).interactive() : .regular.interactive(), in: .capsule)
    }

    private func dot(_ status: MacStatus) -> Color {
        switch status {
        case .connected: SongsPalette.connected
        case .connecting: SongsPalette.honey
        case .unreachable, .refused: Theme.failed
        }
    }

    private func statusText(_ status: MacStatus) -> String {
        switch status {
        case .connected: "Connected"
        case .connecting: "Connecting"
        case .unreachable: "Not reachable"
        case .refused: "Pair again"
        }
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
