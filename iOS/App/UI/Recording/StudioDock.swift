import SwiftUI

/// The dock of the recording screen, a glass card at the bottom like the player's: the take chips and the waveform of
/// the recording (one row per lane once there are two), the times, Overdub or Replace, and Play, Record and Done. Its
/// height never changes: the chips take their room from the waveform, and a failed Record shows its pill in place of
/// Overdub and Replace.
struct StudioDock: View {
    let state: RecordingScreenState

    var body: some View {
        VStack(spacing: 10) {
            DockWave(state: state)
                .frame(height: 108)
            TimesRow(state: state)
                .frame(height: 26)
            ZStack {
                if let failure = state.recordFailure {
                    RecordFailurePill(state: state, failure: failure)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                } else {
                    ModePicker(studio: state.studio, enabled: !state.recording)
                        .transition(.opacity)
                }
            }
            .frame(height: 34)
            .animation(.snappy(duration: 0.25), value: state.studio.failure)
            DockButtons(state: state)
                .frame(height: 64)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 34, style: .continuous))
    }
}

/// The take chips over the waveform and the waveform itself: one row for the mix, or a row per lane with its name on
/// the left and its volume ring on the right. The loop's A and B tabs sit in the strip over the rows.
private struct DockWave: View {
    let state: RecordingScreenState

    static let tabRoom: CGFloat = StudioLoopTab.tab
    static let gap: CGFloat = 4

    var body: some View {
        let studio = state.studio
        let lanes = studio.lanes
        let multi = lanes.count >= 2
        VStack(spacing: 6) {
            if let takes = state.takes {
                TakeChips(state: state, takes: takes)
                    .frame(height: 26)
                    .transition(.opacity)
            }
            GeometryReader { box in
                let rows = max(1, multi ? lanes.count : 1)
                let rowHeight = max(10, (box.size.height - Self.tabRoom - Self.gap * CGFloat(rows - 1)) / CGFloat(rows))
                HStack(spacing: 8) {
                    if multi {
                        LaneNames(state: state, rowHeight: rowHeight)
                            .frame(width: 86)
                    }
                    WaveArea(state: state, rows: multi ? lanes.map { Optional($0.id) } : [nil], rowHeight: rowHeight)
                    if multi {
                        LaneRings(state: state, rowHeight: rowHeight)
                            .frame(width: 30)
                    }
                }
                .background(alignment: .topLeading) {
                    // The selected lane, the one that Replace records over, on a faint band across its whole row.
                    if multi, let index = lanes.firstIndex(where: { $0.id == studio.selectedLane }) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Theme.fill)
                            .frame(height: rowHeight + 2)
                            .offset(y: Self.tabRoom + CGFloat(index) * (rowHeight + Self.gap) - 1)
                            .padding(.horizontal, -6)
                            .animation(.snappy(duration: 0.2), value: index)
                    }
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: state.takes?.id)
        .animation(.snappy(duration: 0.25), value: lanes.count)
    }
}

/// Take 1, Take 2… for the takes over the loop. The take that plays is tinted red, and a tap picks another.
private struct TakeChips: View {
    let state: RecordingScreenState
    let takes: StudioTakes

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(0 ..< takes.count, id: \.self) { index in
                    let chosen = index == takes.chosen
                    Button {
                        Haptics.tick()
                        state.chooseTake(takes.id, index)
                    } label: {
                        Text("Take \(index + 1)")
                            .font(Theme.font(12, .heavy))
                            .foregroundStyle(chosen ? Theme.redText : Theme.muted)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(chosen ? Theme.redTint : Theme.fill, in: .capsule)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .accessibilityIdentifier("rec-take-\(index + 1)")
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// The names of the lanes, one per row: a tap selects the lane, and the selected one has a small ✕ that deletes it.
private struct LaneNames: View {
    let state: RecordingScreenState
    let rowHeight: CGFloat

    var body: some View {
        let studio = state.studio
        let _ = (studio.sensitivity, state.wave.edits)
        VStack(alignment: .leading, spacing: DockWave.gap) {
            ForEach(Array(studio.lanes.enumerated()), id: \.element.id) { index, lane in
                let selected = lane.id == studio.selectedLane
                let adjusting = state.adjustingLane == lane.id
                HStack(spacing: 4) {
                    if selected {
                        Button { state.deleteLane(lane.id) } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .heavy))
                                .foregroundStyle(Theme.muted)
                                .frame(width: 18, height: 18)
                                .background(Theme.fill, in: .circle)
                                .frame(width: 22, height: max(22, rowHeight))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Delete lane")
                        .accessibilityIdentifier("rec-lane-delete")
                        .transition(.scale.combined(with: .opacity))
                    }
                    Button {
                        Haptics.tick()
                        studio.selectedLane = lane.id
                    } label: {
                        Text(adjusting ? RecordingText.percent(lane.volume) : lane.name)
                            .font(Theme.font(11, .heavy))
                            .monospacedDigit()
                            .foregroundStyle(adjusting ? Theme.honeyText : selected ? Theme.ink : Theme.muted.opacity(0.8))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(lane.name)
                    // The part of this lane at the playhead, which the waveform's actions keep or leave out.
                    .accessibilityValue(studio.analysis(of: lane.id)?.partDescription(at: state.wave.position(studio)) ?? "")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("rec-lane-\(index + 1)")
                }
                .frame(height: rowHeight)
                .animation(.snappy(duration: 0.2), value: selected)
            }
        }
        .padding(.top, DockWave.tabRoom)
    }
}

/// The volume rings of the lanes, one per row.
private struct LaneRings: View {
    let state: RecordingScreenState
    let rowHeight: CGFloat

    var body: some View {
        VStack(spacing: DockWave.gap) {
            ForEach(Array(state.studio.lanes.enumerated()), id: \.element.id) { index, lane in
                LaneVolumeRing(state: state, lane: lane, index: index, size: min(28, rowHeight))
                    .frame(height: rowHeight)
            }
        }
        .padding(.top, DockWave.tabRoom)
    }
}

/// A lane's volume as a ring like the player's instrument rings: a slide up or down sets it from 0 to 150%, with a
/// catch at 100%, and a double tap sets 100%. The mark on the ring is 100%.
private struct LaneVolumeRing: View {
    let state: RecordingScreenState
    let lane: StudioLane
    let index: Int
    let size: CGFloat
    @State private var press: (y: CGFloat, volume: Float, sliding: Bool)?
    @State private var tappedAt: Date?

    var body: some View {
        let volume = lane.volume
        let sliding = press?.sliding == true
        ZStack {
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(Theme.ink.opacity(0.12), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(135))
            Circle()
                .trim(from: 0, to: 0.75 * CGFloat(min(1.5, volume) / 1.5))
                .stroke(volume < 0.01 ? Theme.muted.opacity(0.3) : Theme.redText,
                        style: StrokeStyle(lineWidth: sliding ? 4 : 3, lineCap: .round))
                .rotationEffect(.degrees(135))
                .animation(.snappy(duration: 0.15), value: volume)
            HundredMark()
                .stroke(Theme.ink.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
        .padding(2)
        .frame(width: size, height: size)
        .scaleEffect(sliding ? 1.12 : 1)
        .animation(.snappy(duration: 0.15), value: sliding)
        .frame(width: 30)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged(changed).onEnded(ended))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Volume")
        .accessibilityValue(RecordingText.percent(volume))
        .accessibilityIdentifier("rec-volume-\(index + 1)")
        .accessibilityAdjustableAction { direction in
            state.setVolume(volume + (direction == .increment ? 0.1 : -0.1), of: lane.id)
        }
    }

    private func changed(_ value: DragGesture.Value) {
        if press == nil { press = (value.startLocation.y, lane.volume, false) }
        guard var current = press else { return }
        if !current.sliding {
            guard abs(value.translation.height) >= 6 else { return }
            current.sliding = true
            current.y = value.location.y
            press = current
            state.adjustingLane = lane.id
        }
        // 150 points of travel for 100%, and a catch at 100% on the way through.
        var next = (max(0, min(1.5, current.volume + Float(current.y - value.location.y) / 150)) * 100).rounded() / 100
        if abs(next - 1) < 0.03 { next = 1 }
        guard abs(next - lane.volume) > 0.001 else { return }
        let crossed = Int((lane.volume * 20).rounded(.down)) != Int((next * 20).rounded(.down)) || next == 1
        state.setVolume(next, of: lane.id)
        if crossed { Haptics.tick() }
    }

    private func ended(_ value: DragGesture.Value) {
        let tapped = press.map { !$0.sliding } ?? false
        press = nil
        if state.adjustingLane == lane.id { state.adjustingLane = nil }
        guard tapped else { return }
        if let tappedAt, Date().timeIntervalSince(tappedAt) < 0.35 {
            self.tappedAt = nil
            state.setVolume(1, of: lane.id)
            Haptics.tick()
        } else {
            tappedAt = Date()
        }
    }
}

/// The mark at 100% on a volume ring.
private struct HundredMark: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = rect.width / 2
        let angle = (135 + 270 / 1.5) * Double.pi / 180
        var path = Path()
        path.move(to: CGPoint(x: center.x + cos(angle) * (radius - 2.5), y: center.y + sin(angle) * (radius - 2.5)))
        path.addLine(to: CGPoint(x: center.x + cos(angle) * (radius + 2.5), y: center.y + sin(angle) * (radius + 2.5)))
        return path
    }
}

/// The waveform's rows, the loop with its tabs, the playhead and the fingers on them.
private struct WaveArea: View {
    let state: RecordingScreenState
    let rows: [UUID?]
    let rowHeight: CGFloat

    var body: some View {
        let studio = state.studio
        let wave = state.wave
        let touched = wave.scrub != nil || wave.selection != nil || wave.movingEnd != nil || wave.press != nil || wave.dragged != nil
        // Read here, so that a tap, an edge drag or a change of sensitivity in the Input sheet draws the kinds again
        // while nothing plays.
        let _ = (studio.sensitivity, wave.edits)
        GeometryReader { box in
            let width = box.size.width
            let rowsHeight = box.size.height - DockWave.tabRoom
            TimelineView(.animation(paused: studio.state == .paused && !touched)) { context in
                let span = StudioWaveModel.span(of: studio.duration)
                let _ = wave.layout(width: width, height: box.size.height, span: span, rows: rows, top: DockWave.tabRoom, gap: DockWave.gap)
                let position = wave.position(studio)
                let lanes = rows.map { StudioWaveModel.lane(of: $0, studio) }
                let analyses = lanes.map { $0.flatMap(studio.analysis(of:)) }
                let kinds = zip(analyses, lanes).map { analysis, lane in
                    analysis.map { KindRow([$0], regions: wave.shownRegions($0, lane: lane)) }
                }
                ZStack(alignment: .topLeading) {
                    if let loop = studio.loop {
                        Rectangle()
                            .fill(Theme.honeyTint)
                            .frame(width: max(2, wave.x(of: loop.upperBound) - wave.x(of: loop.lowerBound)), height: rowsHeight)
                            .offset(x: wave.x(of: loop.lowerBound), y: DockWave.tabRoom)
                    }
                    if let selection = wave.selection {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Theme.honeyTint)
                            .strokeBorder(Color(Theme.honey), lineWidth: 1.5)
                            .frame(width: max(2, selection.upperBound - selection.lowerBound), height: rowsHeight)
                            .offset(x: selection.lowerBound, y: DockWave.tabRoom)
                    }
                    // A recording with no audio yet has nothing to seek in, so it gets no playhead until Record starts.
                    StudioWaveCanvas(studio: studio, rows: rows, kinds: kinds, span: span, position: position,
                                     gap: DockWave.gap, date: context.date, marks: marks(lanes: lanes, analyses: analyses),
                                     showsPlayhead: !studio.lanes.isEmpty || studio.state != .paused)
                        .frame(width: width, height: rowsHeight)
                        .offset(y: DockWave.tabRoom)
                    if let loop = studio.loop {
                        StudioLoopTab(end: .start, x: wave.x(of: loop.lowerBound), height: rowsHeight, selected: wave.movingEnd == .start)
                        StudioLoopTab(end: .end, x: wave.x(of: loop.upperBound), height: rowsHeight, selected: wave.movingEnd == .end)
                    }
                }
                .frame(width: width, height: box.size.height, alignment: .topLeading)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { wave.changed($0, studio: studio) }
                .onEnded { wave.ended($0, studio: studio) }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position")
        .accessibilityValue(accessibilityValue)
        .accessibilityIdentifier("rec-wave")
        .accessibilityAdjustableAction { direction in
            wave.seek(studio, to: studio.position + (direction == .increment ? 5 : -5))
        }
        .accessibilityActions {
            ForEach(partActions, id: \.lane) { action in
                Button(action.name) { wave.togglePart(of: action.lane, studio: studio) }
            }
        }
    }

    /// The outline of what a tap would change on the lane under a still finger, and the edge of a kept part that a
    /// slide moves.
    private func marks(lanes: [UUID?], analyses: [RecordingAnalysis?]) -> WaveMarks {
        let wave = state.wave
        var marks = WaveMarks()
        if let press = wave.press, let row = lanes.firstIndex(of: press.lane), let piece = analyses[row]?.piece(at: press.time) {
            marks.outline = (row, piece.range, !piece.included)
        }
        if let edge = wave.dragged?.edge ?? wave.press?.edge, let row = lanes.firstIndex(of: edge.lane) {
            let part = wave.draggedPart(duration: analyses[row]?.duration ?? state.studio.duration) ?? edge.part
            marks.edge = (row, edge.start ? part.lowerBound : part.upperBound)
        }
        return marks
    }

    /// Keep part or Leave out part for the part at the playhead, on each lane, for VoiceOver.
    private var partActions: [(lane: UUID, name: String)] {
        let studio = state.studio
        guard !state.recording else { return [] }
        let lanes = studio.lanes
        let position = state.wave.position(studio)
        return lanes.compactMap { lane in
            guard let piece = studio.analysis(of: lane.id)?.piece(at: position) else { return nil }
            let name = piece.included ? "Leave out part" : "Keep part"
            return (lane.id, lanes.count > 1 ? "\(name) in \(lane.name)" : name)
        }
    }

    private var accessibilityValue: String {
        let studio = state.studio
        let position = state.wave.position(studio)
        var value = "\(timeText(position)) of \(timeText(studio.duration))"
        if let loop = studio.loop { value += ", loop \(timeText(loop.lowerBound)) to \(timeText(loop.upperBound))" }
        // With one lane, the part at the playhead; with more, each lane's name says its own.
        if studio.lanes.count == 1, let part = studio.analysis(of: studio.lanes[0].id)?.partDescription(at: position) {
            value += ", " + part
        }
        return value
    }
}

/// The playhead's time on the left, the length on the right, and the loop in the middle with ✕ to clear it.
private struct TimesRow: View {
    let state: RecordingScreenState

    var body: some View {
        let studio = state.studio
        TimelineView(.animation(minimumInterval: 1 / 10, paused: studio.state == .paused)) { context in
            let _ = context.date
            ZStack {
                HStack {
                    Text(timeText(state.wave.position(studio)))
                        .accessibilityIdentifier("rec-time")
                    Spacer()
                    Text(timeText(studio.duration))
                        .accessibilityIdentifier("rec-length")
                }
                .font(Theme.font(12.5, .bold))
                .monospacedDigit()
                .foregroundStyle(Theme.muted.opacity(0.85))
                if let loop = studio.loop {
                    LoopPill(loop: loop) {
                        Haptics.tick()
                        studio.loop = nil
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
        }
        .animation(.snappy(duration: 0.2), value: studio.loop == nil)
    }
}

/// The loop's two times with a honey arrow between them, and ✕.
private struct LoopPill: View {
    let loop: ClosedRange<TimeInterval>
    let clear: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(timeText(loop.lowerBound))
            Image(systemName: "arrow.right")
                .font(.system(size: 9, weight: .heavy))
                .foregroundStyle(Theme.honeyText)
            Text(timeText(loop.upperBound))
            Button(action: clear) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .heavy))
                    .foregroundStyle(Theme.honeyText)
                    .frame(width: 26, height: 26)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear loop")
            .accessibilityIdentifier("rec-loop-clear")
        }
        .font(Theme.font(12, .heavy))
        .monospacedDigit()
        .foregroundStyle(Theme.ink)
        .padding(.leading, 10)
        .frame(height: 26)
        .background(Theme.honeyTint, in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rec-loop")
    }
}

/// Overdub or Replace: what a recording that starts inside earlier audio does with it.
private struct ModePicker: View {
    let studio: RecordingStudio
    let enabled: Bool

    var body: some View {
        HStack(spacing: 0) {
            segment("Overdub", .overdub)
            segment("Replace", .replace)
        }
        .padding(3)
        .background(Theme.fill, in: .capsule)
        .opacity(enabled ? 1 : 0.5)
        .disabled(!enabled)
        .animation(.snappy(duration: 0.2), value: studio.mode)
    }

    private func segment(_ title: String, _ mode: StudioMode) -> some View {
        let on = studio.mode == mode
        return Button {
            Haptics.tick()
            studio.mode = mode
        } label: {
            Text(title)
                .font(Theme.font(13, .heavy))
                .foregroundStyle(on ? Theme.ink : Theme.muted.opacity(0.8))
                .padding(.horizontal, 14)
                .frame(height: 28)
                .background {
                    if on {
                        Capsule().fill(Theme.card).shadow(color: .black.opacity(0.16), radius: 2, y: 1)
                    }
                }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("rec-mode-\(mode.rawValue)")
    }
}

/// A Record that failed: Open Settings while the microphone isn't allowed, or Retry, and ✕, on a red pill right over
/// the red button.
private struct RecordFailurePill: View {
    let state: RecordingScreenState
    let failure: StudioFailure

    var body: some View {
        HStack(spacing: 2) {
            if failure == .microphoneDenied {
                Button("Open Settings") { state.openSettings() }
                    .accessibilityIdentifier("rec-open-settings")
            } else {
                Button("Retry") { state.retry() }
                    .accessibilityIdentifier("rec-retry")
            }
            Button {
                state.studio.dismissFailure()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .heavy))
                    .frame(width: 30, height: 30)
                    .contentShape(.circle)
            }
            .accessibilityLabel("Dismiss")
            .accessibilityIdentifier("rec-dismiss")
        }
        .buttonStyle(.plain)
        .font(Theme.font(14, .heavy))
        .foregroundStyle(Theme.redText)
        .padding(.leading, 14)
        .padding(.trailing, 2)
        .frame(height: 34)
        .background(Theme.redTint, in: .capsule)
    }
}

/// Play or Pause on the left, the big red Record in the middle, Done on the right.
private struct DockButtons: View {
    let state: RecordingScreenState

    var body: some View {
        let studio = state.studio
        let recording = state.recording
        let failed = state.recordFailure != nil
        HStack {
            DockRoundButton(systemImage: studio.state == .playing ? "pause.fill" : "play.fill",
                            label: studio.state == .playing ? "Pause" : "Play", identifier: "rec-play") {
                state.togglePlay()
            }
            .disabled(recording || studio.lanes.isEmpty)
            Spacer()
            Button { state.record() } label: {
                ZStack {
                    Circle().fill(Theme.failed)
                    if recording {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).frame(width: 7, height: 22)
                            RoundedRectangle(cornerRadius: 2).frame(width: 7, height: 22)
                        }
                        .foregroundStyle(.white)
                        .transition(.scale.combined(with: .opacity))
                    } else {
                        Circle().fill(.white).frame(width: 26, height: 26)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .frame(width: 62, height: 62)
                .background {
                    // A failed start rings the button in red, under the pill with its recovery.
                    if failed { Circle().fill(Theme.redTint).padding(-6) }
                }
                .animation(.snappy(duration: 0.2), value: recording)
                .contentShape(.circle)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(recording ? "Pause" : "Record")
            .accessibilityIdentifier("rec-record")
            Spacer()
            DockRoundButton(systemImage: "checkmark", label: "Done", identifier: "rec-done") {
                state.openDone()
            }
            .disabled(studio.lanes.isEmpty)
        }
        .padding(.horizontal, 8)
    }
}

/// A 48-point round button of the dock, on a faint fill.
private struct DockRoundButton: View {
    let systemImage: String
    let label: String
    let identifier: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(Theme.ink)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 48, height: 48)
                .background(Theme.fill, in: .circle)
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(.circle)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
