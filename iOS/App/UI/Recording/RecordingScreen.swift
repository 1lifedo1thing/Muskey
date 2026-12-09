import SwiftUI
import UIKit

/// A pill at the bottom of the recording screen after an action that can't be seen otherwise: Lane deleted and
/// Recording deleted with Undo, Saved in Recordings.
struct RecordingToast: Identifiable {
    let id = UUID()
    var text: String
    var actionLabel: String?
    /// Lane deleted: the studio can undo it only until the next change to the recording, so the pill goes then.
    var endsWithChange = false
    var action: (@MainActor () -> Void)?
}

/// How the recording screen opens next: on the field, or turned over to the recordings after a long press on Record.
/// Mock launches can also open the Done sheet or the Input sheet with it (`RecordingHooks`).
@MainActor
enum RecordingEntry {
    static var onList = false
    static var opensDone = false
    static var opensInput = false
    static var armsDiscard = false
}

extension AppModel {
    /// Record on the songs face: the player pauses, the screen opens and a new recording starts at once. A long press
    /// opens the screen paused, with the field turned over to the recordings.
    func openRecordingScreen(onList: Bool) {
        guard let studio, !recordingScreen else { return }
        // The studio leaves the player alone, and the microphone would hear the song.
        player.pause()
        RecordingEntry.onList = onList
        if onList {
            if studio.recordingID == nil { studio.newRecording() }
        } else {
            studio.newRecording()
            studio.record()
        }
        recordingScreen = true
    }
}

/// What the recording screen shows and does, apart from the studio's own state.
@MainActor @Observable
final class RecordingScreenState {
    let model: AppModel
    let studio: RecordingStudio
    let wave = StudioWaveModel()

    /// The field is turned over to the recordings.
    var flipped: Bool
    var showDone = false
    var showInput = false
    /// ✕ turned into the Discard pill, for three seconds.
    var discardArmed = false
    var toast: RecordingToast?
    var saving = false
    /// The lane whose volume ring a finger slides, which shows its volume in place of its name.
    var adjustingLane: UUID?
    /// How the recording that runs started: over earlier audio with Overdub or Replace, or at the end (nil).
    private(set) var over: StudioMode?

    @ObservationIgnored private var discardTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    init(model: AppModel, studio: RecordingStudio, onList: Bool) {
        self.model = model
        self.studio = studio
        flipped = onList
        if studio.state != .paused { stateChanged(from: .paused, to: studio.state) }
        // A tap or an edge drag on the waveform is a change to the recording, like a volume change.
        wave.onEdit = { [weak self] in self?.recordingChanged() }
    }

    /// The recording has something that Discard would throw away.
    var hasChanges: Bool { studio.unsaved && !studio.lanes.isEmpty }

    var recording: Bool { studio.state == .recording || studio.state == .preRoll }

    /// A Record that failed: the microphone isn't allowed or didn't start. A failed save shows on Save instead.
    var recordFailure: StudioFailure? {
        guard let failure = studio.failure else { return nil }
        if case .saveFailed = failure { return nil }
        return failure
    }

    /// The takes that the chips pick from: those over the loop, or the newest.
    var takes: StudioTakes? {
        let takes = studio.takes
        if let loop = studio.loop, let group = takes.last(where: { $0.range == loop }) { return group }
        return takes.last
    }

    /// Notes how a recording started, whether from the screen or from the Live Activity.
    func stateChanged(from old: StudioState, to new: StudioState) {
        switch new {
        case .preRoll:
            over = studio.mode
            recordingChanged()
        case .recording:
            recordingChanged()
            if old != .preRoll {
                over = studio.loop != nil || studio.position < studio.duration - 0.05 ? studio.mode : nil
            }
        case .paused, .playing:
            over = nil
        }
    }

    // MARK: Transport

    /// The big red button: records from the playhead, or pauses the recording.
    func record() {
        Haptics.tap()
        if recording {
            studio.pause()
            return
        }
        studio.dismissFailure()
        if studio.recordingID == nil { studio.newRecording() }
        if flipped { flip(false) }
        studio.record()
    }

    func togglePlay() {
        Haptics.tap()
        studio.state == .playing ? studio.pause() : studio.play()
    }

    func openDone() {
        Haptics.tap()
        if studio.state != .paused { studio.pause() }
        studio.dismissFailure()
        withAnimation(.snappy(duration: 0.3)) { showDone = true }
    }

    func retry() {
        studio.dismissFailure()
        record()
    }

    func openSettings() {
        studio.dismissFailure()
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    func deleteLane(_ lane: UUID) {
        Haptics.tap()
        withAnimation(.snappy(duration: 0.25)) { studio.deleteLane(lane) }
        show(RecordingToast(text: "Lane deleted", actionLabel: "Undo", endsWithChange: true) { [weak self] in
            withAnimation(.snappy(duration: 0.25)) { self?.studio.undoDeleteLane() }
        })
    }

    func chooseTake(_ group: UUID, _ index: Int) {
        recordingChanged()
        studio.chooseTake(group, index)
    }

    func setVolume(_ volume: Float, of lane: UUID) {
        recordingChanged()
        studio.setVolume(volume, of: lane)
    }

    /// Takes away the Lane deleted pill once its Undo can't work any more: the studio forgets the deleted lane at the
    /// next recording, take, volume change, Save, or when another recording opens. A tap or an edge drag on the
    /// waveform counts as a change too, since the engine may forget it then.
    func recordingChanged() {
        guard toast?.endsWithChange == true else { return }
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { toast = nil }
    }

    // MARK: The field

    /// Turns the field over to the recordings, or back. A recording that runs pauses first, as the list is no place to
    /// record from.
    func flip(_ toList: Bool) {
        guard toList != flipped else { return }
        if toList, recording { studio.pause() }
        Haptics.flip()
        withAnimation(.spring(duration: 0.5, bounce: 0)) { flipped = toList }
    }

    // MARK: Closing

    /// ✕: closes at once without changes, or turns into Discard for three seconds.
    func cancel() {
        Haptics.tap()
        guard hasChanges else { return close() }
        withAnimation(.snappy(duration: 0.25)) { discardArmed = true }
        discardTask?.cancel()
        guard !RecordingEntry.armsDiscard else { return }
        discardTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled else { return }
            withAnimation(.snappy(duration: 0.25)) { self.discardArmed = false }
        }
    }

    /// Drops the changes since the last Save (a recording never saved is deleted) and closes the screen.
    func discard() {
        Haptics.flip()
        discardTask?.cancel()
        studio.discard()
        close()
    }

    func close() {
        toastTask?.cancel()
        discardTask?.cancel()
        studio.close()
        model.recordingScreen = false
    }

    // MARK: Saving

    func save(name: String) async {
        guard !saving else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        saving = true
        defer { saving = false }
        recordingChanged()
        studio.dismissFailure()
        do {
            // The studio puts the file in the songs itself, with its key and tempo, and takes out an earlier save
            // under another name. A name that another recording has gets a number, which `studio.name` then shows.
            _ = try await studio.save(name: trimmed.isEmpty ? studio.name : trimmed)
            Haptics.flip()
            withAnimation(.snappy(duration: 0.3)) { showDone = false }
            flip(true)
            show(RecordingToast(text: "Saved in Recordings"))
        } catch {
            // The studio's failure turns Save red, with Retry.
        }
    }

    // MARK: The list

    func open(_ recording: StudioRecording) {
        Haptics.tap()
        if recording.id == studio.recordingID { return flip(false) }
        recordingChanged()
        Task { @MainActor in
            // A recording from before the screen opens as a new project, so `studio.recordingID` and the list's row
            // for it change to that project's id once it is read.
            try? await studio.open(recording.id)
            wave.seek(studio, to: studio.position)
            flip(false)
        }
    }

    func delete(_ recording: StudioRecording) {
        Haptics.tap()
        // The studio takes the file out of the songs and puts it back on Undo. Its Undo works until the screen closes
        // or another recording is deleted, which is when this pill goes too.
        withAnimation(.snappy(duration: 0.25)) { studio.delete(recording.id) }
        show(RecordingToast(text: "Recording deleted", actionLabel: "Undo") { [weak self] in
            withAnimation(.snappy(duration: 0.25)) { self?.studio.undoDelete() }
        })
    }

    func share(_ recording: StudioRecording) {
        guard let file = recording.file else { return }
        Haptics.tap()
        ShareSheet.present([file])
    }

    /// What happens in the player after a saved recording starts there.
    enum AfterPlay { case nothing, notes, stems }

    /// Closes the screen and plays a saved recording in the player, then opens the dock where Transcribe is, or starts
    /// separating its instruments.
    func play(_ recording: StudioRecording, then after: AfterPlay) {
        guard let file = recording.file else { return }
        let model = self.model
        close()
        Task { @MainActor in
            let library = model.library
            var song = library.song(atFile: file)
            if song == nil { song = await library.importFile(file) }
            guard let song else { return }
            model.face = .player
            await model.player.play(song, context: .folder(id: model.player.folderID(of: song)))
            switch after {
            case .nothing: break
            case .notes: model.dockOpen = true
            case .stems: model.player.separateStems()
            }
        }
    }

    // MARK: Pills

    func show(_ next: RecordingToast) {
        toastTask?.cancel()
        withAnimation(.spring(duration: 0.35)) { toast = next }
        let id = next.id
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, !Task.isCancelled, self.toast?.id == id else { return }
            withAnimation(.easeOut(duration: 0.25)) { self.toast = nil }
        }
    }

    func runToastAction() {
        guard let toast else { return }
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.25)) { self.toast = nil }
        toast.action?()
    }
}

/// The recording screen, full screen over the songs and the player: the top row, the field of dots that turns over to
/// the recordings, the clock, and the dock with the recording's waveform and the transport.
struct RecordingScreen: View {
    @Environment(AppModel.self) private var model
    let studio: RecordingStudio
    @State private var state: RecordingScreenState?

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if let state {
                RecordingContent(state: state)
            }
        }
        .onAppear {
            guard state == nil else { return }
            let state = RecordingScreenState(model: model, studio: studio, onList: RecordingEntry.onList)
            if RecordingEntry.opensDone { state.showDone = true }
            if RecordingEntry.opensInput { state.showInput = true }
            if RecordingEntry.armsDiscard { state.cancel() }
            self.state = state
            if let press = RecordingHooks.frozenPress {
                // Once the dock has laid out its waveform, which the finger's place is read against.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(600))
                    let lanes = studio.lanes
                    guard press.lane >= 1, press.lane <= lanes.count else { return }
                    state.wave.showPress(lane: lanes[press.lane - 1].id, time: press.time, studio: studio)
                }
            }
        }
    }
}

private struct RecordingContent: View {
    @Bindable var state: RecordingScreenState

    var body: some View {
        GeometryReader { space in
            let safeBottom = space.safeAreaInsets.bottom
            VStack(spacing: 0) {
                RecordingTopRow(state: state)
                    .padding(.horizontal, 16)
                FieldStage(state: state)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                RecordingClock(state: state)
                    .frame(height: 92)
                StudioDock(state: state)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 12 + safeBottom * 0.6)
                    .overlay(alignment: .top) {
                        RecordingToastView(state: state)
                            .offset(y: -58)
                    }
            }
            .frame(maxHeight: .infinity)
            .ignoresSafeArea(edges: .bottom)
        }
        // Done keeps the screen in view behind its card, blurred, so the take that is about to be saved stays visible.
        .blur(radius: state.showDone ? 10 : 0)
        .allowsHitTesting(!state.showDone)
        .accessibilityHidden(state.showDone)
        .overlay {
            if state.showDone {
                RecordingDoneSheet(state: state)
                    .transition(.opacity)
            }
        }
        .sheet(isPresented: $state.showInput) {
            RecordingInputSheet(studio: state.studio).testAnimationsOff()
        }
        .onChange(of: state.studio.state) { old, new in state.stateChanged(from: old, to: new) }
        .accessibilityAction(.escape) { state.cancel() }
        .tint(Theme.honeyText)
    }
}

/// ✕ on the left, or the Discard pill in its place for three seconds; the status in the middle; Input and Recordings
/// on the right.
private struct RecordingTopRow: View {
    let state: RecordingScreenState

    var body: some View {
        ZStack {
            RecordingStatus(state: state.studio.state)
            HStack(spacing: 10) {
                ZStack(alignment: .leading) {
                    if state.discardArmed {
                        Button(action: state.discard) {
                            Text("Discard")
                                .font(Theme.font(15, .heavy))
                                .foregroundStyle(Theme.redText)
                                .padding(.horizontal, 16)
                                .frame(height: 44)
                                .background(Theme.redTint, in: .capsule)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("rec-discard")
                        .transition(.scale(scale: 0.6, anchor: .leading).combined(with: .opacity))
                    } else {
                        GlassRoundButton(systemImage: "xmark", label: "Cancel") { state.cancel() }
                            .accessibilityIdentifier("rec-cancel")
                            .transition(.opacity)
                    }
                }
                Spacer(minLength: 0)
                GlassRoundButton(systemImage: "mic", label: "Input") {
                    Haptics.tap()
                    state.showInput = true
                }
                .accessibilityIdentifier("rec-input")
                GlassRoundButton(systemImage: "list.bullet", label: "Recordings",
                                 tint: state.flipped ? Theme.honeyTint : nil) {
                    state.flip(!state.flipped)
                }
                .accessibilityAddTraits(state.flipped ? .isSelected : [])
                .accessibilityIdentifier("rec-list")
            }
        }
        .frame(height: 52)
    }
}

/// Recording with a pulsing red dot, or Paused, Playing, Pre-roll.
private struct RecordingStatus: View {
    let state: StudioState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let recording = state == .recording
        HStack(spacing: 7) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !recording || reduceMotion)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                Circle()
                    .fill(Theme.failed)
                    .frame(width: 9, height: 9)
                    .opacity(recording ? (reduceMotion ? 1 : 0.3 + 0.7 * (0.5 + 0.5 * cos(t * 2 * .pi / 1.1))) : 0.3)
            }
            .frame(width: 9, height: 9)
            Text(text)
                .font(Theme.font(14, .heavy))
                .foregroundStyle(recording ? Theme.redText : Theme.muted)
                .contentTransition(.opacity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityIdentifier("rec-status")
    }

    private var text: String {
        switch state {
        case .recording: "Recording"
        case .paused: "Paused"
        case .playing: "Playing"
        case .preRoll: "Pre-roll"
        }
    }
}

/// The field, which a slide up or the Recordings button turns over to the recordings like the player's disc.
private struct FieldStage: View {
    let state: RecordingScreenState

    var body: some View {
        let progress = RecordingHooks.frozenFlip ?? (state.flipped ? 1.0 : 0.0)
        StudioField(studio: state.studio, live: progress < 0.5)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 20)
                    .onEnded { value in
                        let dx = value.translation.width, dy = value.translation.height
                        guard dy < 0, abs(dy) > abs(dx) * 1.2, -dy > 40 || -value.predictedEndTranslation.height > 120 else { return }
                        state.flip(true)
                    }
            )
            .accessibilityAction(named: "Recordings") { state.flip(true) }
            .modifier(DiscFlip(progress: progress, back: RecordingsList(state: state)))
    }
}

/// The playhead's time, large, with the tenths smaller after it, and under it the pill of what the recording does:
/// Overdub or Replace over earlier audio, or Take 3 over a loop. The pill's room is kept, so nothing moves when it
/// shows.
private struct RecordingClock: View {
    let state: RecordingScreenState

    var body: some View {
        let studio = state.studio
        let wave = state.wave
        VStack(spacing: 6) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: studio.state == .paused)) { context in
                let _ = context.date
                let clock = RecordingText.clock(wave.position(studio))
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(clock.main)
                        .font(Theme.font(46, .heavy))
                        .foregroundStyle(Theme.ink)
                    Text(clock.tenths)
                        .font(Theme.font(24, .bold))
                        .foregroundStyle(Theme.muted.opacity(0.8))
                }
                .monospacedDigit()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(clock.main + clock.tenths)
                .accessibilityIdentifier("rec-clock")
            }
            ZStack {
                if let text = pill {
                    Text(text)
                        .font(Theme.font(13, .heavy))
                        .foregroundStyle(Theme.redText)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Theme.redTint, in: .capsule)
                        .accessibilityIdentifier("rec-over")
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .frame(height: 24)
            .animation(.snappy(duration: 0.2), value: pill)
        }
    }

    private var pill: String? {
        guard state.recording else { return nil }
        if state.studio.loop != nil, let takes = state.takes { return "Take \(takes.count)" }
        return switch state.over {
        case .overdub: "Overdub"
        case .replace: "Replace"
        case nil: nil
        }
    }
}

/// The pill over the top of the dock: Lane deleted and Recording deleted with Undo, Saved in Recordings.
private struct RecordingToastView: View {
    let state: RecordingScreenState

    var body: some View {
        ZStack {
            if let toast = state.toast {
                HStack(spacing: 14) {
                    Text(toast.text)
                        .font(Theme.font(15, .semibold))
                        .foregroundStyle(Theme.ink)
                        .accessibilityIdentifier("rec-toast")
                    if let label = toast.actionLabel {
                        Button(label) { state.runToastAction() }
                            .font(Theme.font(15, .bold))
                            .foregroundStyle(Theme.honeyText)
                            .buttonStyle(.plain)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .accessibilityIdentifier("rec-undo")
                    }
                }
                .padding(.horizontal, 20)
                .frame(height: 48)
                .glassEffect(.regular, in: .capsule)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(toast.id)
            }
        }
        .animation(.spring(duration: 0.35), value: state.toast?.id)
    }
}

/// With mocks, `--recording-screen` opens the recording screen at launch, on the studio's `--studio=` state, and
/// `--recording-list`, `--recording-done`, `--recording-input` and `--recording-discard` open it turned over to the
/// recordings, with the Done sheet, with the Input sheet, or with the Discard pill up. `--recording-record` presses
/// Record as it opens. `--recording-flip=0.4` holds the field's turn there for a screenshot, and
/// `--recording-press=45:2` holds a still finger at 0:45 on the second lane, which outlines what a tap would change.
@MainActor
enum RecordingHooks {
    private static let arguments = ProcessInfo.processInfo.arguments
    private static let mock = arguments.contains("--mock")

    static let frozenFlip: Double? = mock ? arguments.first { $0.hasPrefix("--recording-flip=") }.flatMap { Double($0.dropFirst(17)) } : nil

    static let frozenPress: (time: TimeInterval, lane: Int)? = {
        guard mock, let value = arguments.first(where: { $0.hasPrefix("--recording-press=") })?.dropFirst(18) else { return nil }
        let parts = value.split(separator: ":")
        guard let time = parts.first.flatMap({ Double($0) }) else { return nil }
        return (time, parts.count > 1 ? Int(parts[1]) ?? 1 : 1)
    }()

    static func apply(_ model: AppModel) async {
        guard mock, model.studio != nil else { return }
        let flags = ["--recording-screen", "--recording-list", "--recording-done", "--recording-input", "--recording-discard",
                     "--recording-record"]
        guard arguments.contains(where: flags.contains) || frozenFlip != nil else { return }
        RecordingEntry.onList = arguments.contains("--recording-list")
        RecordingEntry.opensDone = arguments.contains("--recording-done")
        RecordingEntry.opensInput = arguments.contains("--recording-input")
        RecordingEntry.armsDiscard = arguments.contains("--recording-discard")
        model.player.pause()
        // Presses Record as the screen opens, which shows a failure pill together with --fail=record or mic-denied.
        if arguments.contains("--recording-record") { model.studio?.record() }
        // The cover is presented once the root view is on screen.
        try? await Task.sleep(for: .milliseconds(300))
        model.recordingScreen = true
    }
}
