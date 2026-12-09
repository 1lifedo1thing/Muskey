import SwiftUI

/// The Input button's sheet: the microphone, its gain and level, how readily silence, noise and speech are heard,
/// Monitor, Voice isolation and Pre-roll.
struct RecordingInputSheet: View {
    let studio: RecordingStudio
    @Environment(\.dismiss) private var dismiss

    static let preRolls: [(seconds: TimeInterval, name: String)] = [(0, "Off"), (1, "1 s"), (2, "2 s"), (4, "4 s")]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Microphone") {
                        Picker("Microphone", selection: microphone) {
                            ForEach(studio.inputs) { input in Text(input.name).tag(input.id) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityIdentifier("rec-input-mic")
                    }
                    LabeledContent("Gain") {
                        HStack(spacing: 10) {
                            Slider(value: gain, in: -12 ... 12, step: 1)
                                .frame(minWidth: 110)
                                .accessibilityLabel("Gain")
                                .accessibilityValue(RecordingText.decibels(studio.gain))
                                .accessibilityIdentifier("rec-gain")
                            Pill(text: RecordingText.decibels(studio.gain))
                                .frame(minWidth: 62, alignment: .trailing)
                                .accessibilityIdentifier("rec-gain-value")
                        }
                    }
                    LabeledContent("Level") {
                        LevelMeter(studio: studio)
                            .frame(width: 150)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Sensitivity")
                        SensitivityBars(studio: studio)
                    }
                    .padding(.vertical, 4)
                    Toggle(isOn: monitor) {
                        HStack(spacing: 8) {
                            Text("Monitor")
                            if !studio.canMonitor {
                                Pill(text: "Headphones only")
                                    .accessibilityIdentifier("rec-monitor-pill")
                            }
                        }
                    }
                    .disabled(!studio.canMonitor)
                    .accessibilityIdentifier("rec-monitor")
                    Toggle("Voice isolation", isOn: voiceIsolation)
                        .accessibilityIdentifier("rec-isolation")
                    LabeledContent("Pre-roll") {
                        Picker("Pre-roll", selection: preRoll) {
                            ForEach(Self.preRolls, id: \.seconds) { choice in Text(choice.name).tag(choice.seconds) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityIdentifier("rec-preroll")
                    }
                }
                .listRowBackground(Theme.card)
            }
            .listStyle(.insetGrouped)
            .contentMargins(.top, 4, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .font(Theme.font(16, .medium))
            .foregroundStyle(Theme.ink)
            .tint(Theme.honeyText)
            .toggleStyle(SwitchToggleStyle(tint: SongsPalette.honey))
            .background(Theme.background)
            .navigationTitle("Input")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                        .accessibilityIdentifier("rec-input-close")
                }
            }
        }
        // Tall enough for every row with the Sensitivity bars, and low enough that the kind heard now stays in view
        // at the top of the field.
        .presentationDetents([.height(640), .large])
        .presentationBackground(Theme.background)
        .presentationDragIndicator(.visible)
    }

    /// The microphone in use, or the first one while iOS picks.
    private var microphone: Binding<String> {
        Binding(get: { studio.input ?? studio.inputs.first?.id ?? "" }, set: { studio.input = $0 })
    }

    private var gain: Binding<Float> {
        Binding(get: { studio.gain }, set: { studio.gain = $0 })
    }

    /// Off without headphones, where the microphone would hear itself.
    private var monitor: Binding<Bool> {
        Binding(get: { studio.monitor && studio.canMonitor }, set: { studio.monitor = $0 })
    }

    private var voiceIsolation: Binding<Bool> {
        Binding(get: { studio.voiceIsolation }, set: { studio.voiceIsolation = $0 })
    }

    private var preRoll: Binding<TimeInterval> {
        Binding(get: { studio.preRoll }, set: { studio.preRoll = $0 })
    }
}

/// The microphone's level as a bar, red while it clips.
private struct LevelMeter: View {
    let studio: RecordingStudio

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let _ = context.date
            let level = CGFloat(min(1, max(0, studio.level)))
            let clipping = studio.clipping
            GeometryReader { box in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.fill)
                    Capsule()
                        .fill(clipping ? Theme.failed : Theme.honeyText)
                        .frame(width: max(8, box.size.width * level))
                }
            }
            .frame(height: 8)
            .accessibilityElement()
            .accessibilityLabel("Level")
            .accessibilityValue(RecordingText.percent(Float(level)))
            .accessibilityIdentifier("rec-level")
        }
    }
}
