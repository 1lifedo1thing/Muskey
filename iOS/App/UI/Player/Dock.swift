import SwiftUI

/// The dock: the floating glass transport at the bottom, which its handle opens into the sheet of tempo, instruments
/// and Transcribe. A tap on the handle opens or closes it, and a drag follows the finger from the handle, the strip
/// across its top, or the room around the clocks and the buttons. The waveform and the buttons keep their own gestures.
struct Dock: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let safeBottom: CGFloat
    /// Height of the face between the top of the safe area and its bottom, for the room that the open sheet gets.
    let available: CGFloat
    @State private var naturalMore: CGFloat = 340
    @State private var transportHeight: CGFloat = 160
    @State private var drag: HandleDrag?
    /// A wide window with room for the open sheet keeps it open, without the handle (PadPlayer).
    @Environment(\.padPlayer) private var padPlayer

    private struct HandleDrag {
        var startOpen: CGFloat
        var lastY: CGFloat
        var lastTime: Date
        var velocity: CGFloat = 0
        var moved = false
    }

    /// The sheet's height: all of it, or the room between the top row and the transport, where it then scrolls.
    private var moreRoom: CGFloat {
        max(160, min(naturalMore, available - transportHeight - 124))
    }

    var body: some View {
        let open = ui.dock
        // Beside the rail, the open dock keeps floating with its corners round, as the rail does.
        let floating: CGFloat = padPlayer?.rail != nil ? 1 : 1 - open
        let pad = 12 + 16 * open
        let corner = 34 * floating
        let shape = UnevenRoundedRectangle(topLeadingRadius: 34, bottomLeadingRadius: corner, bottomTrailingRadius: corner,
                                           topTrailingRadius: 34, style: .continuous)
        VStack(spacing: 4) {
            ScrollView(.vertical) {
                DockSheet(ui: ui)
                    .padding(.horizontal, pad)
                    .padding(.top, 4)
                    .padding(.bottom, 22)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { naturalMore = $0 }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: open * moreRoom)
            .opacity(Double(open))
            .padding(.horizontal, -pad)
            .allowsHitTesting(open > 0.5)
            .accessibilityHidden(open < 0.5)

            Transport(ui: ui, drag: backgroundDrag)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { transportHeight = $0 }
        }
        .padding(.top, 24)
        .padding(.horizontal, pad)
        .padding(.bottom, 12 + (18 + safeBottom * (1 - floating)) * open)
        .background(Theme.background.opacity(0.6 * open), in: shape)
        .glassEffect(.regular, in: shape)
        .overlay(alignment: .top) {
            if padPlayer?.pinsDock != true { handle }
        }
        .padding(.horizontal, 10 * floating)
        .padding(.bottom, (14 + safeBottom * 0.6) * floating)
    }

    private var handle: some View {
        Capsule()
            .fill(Theme.ink.opacity(0.3))
            .frame(width: 40, height: 5)
            .frame(height: 26)
            // The whole strip across the top of the dock, above the waveform, takes the drag, not only the handle.
            .frame(maxWidth: .infinity)
            .padding(.bottom, 10)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged(dragChanged)
                    .onEnded { dragEnded($0) }
            )
            .accessibilityElement()
            .accessibilityLabel("Tempo, instruments and notes")
            .accessibilityValue(model.dockOpen ? "Open" : "Closed")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("dockHandle")
            .accessibilityAction { setOpen(!model.dockOpen) }
    }

    private func dragChanged(_ value: DragGesture.Value) {
        if padPlayer?.pinsDock == true { return }
        if drag == nil { drag = HandleDrag(startOpen: ui.dock, lastY: value.location.y, lastTime: value.time) }
        guard var current = drag else { return }
        let travel = -value.translation.height
        if !current.moved, abs(travel) < 4 { return }
        current.moved = true
        let elapsed = value.time.timeIntervalSince(current.lastTime)
        if elapsed > 0 { current.velocity = (current.lastY - value.location.y) / elapsed }
        current.lastY = value.location.y
        current.lastTime = value.time
        drag = current
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { ui.dock = max(0, min(1, current.startOpen + travel / moreRoom)) }
    }

    /// A drag that starts on the dock's background, away from the handle: a few points of travel before it takes
    /// over, and no tap, so the buttons and clocks around it keep their taps.
    private var backgroundDrag: DockDrag {
        DockDrag(changed: dragChanged, ended: { dragEnded($0, tap: false) })
    }

    private func dragEnded(_ value: DragGesture.Value, tap: Bool = true) {
        guard let current = drag else { return }
        drag = nil
        if !current.moved {
            if tap { setOpen(!model.dockOpen) }
            return
        }
        let open = abs(current.velocity) > 400 ? current.velocity > 0 : ui.dock > 0.5
        setOpen(open)
    }

    private func setOpen(_ open: Bool) {
        Haptics.tap()
        model.dockOpen = open
        withAnimation(.timingCurve(0.3, 0.7, 0.2, 1, duration: 0.34)) { ui.dock = open ? 1 : 0 }
    }
}

/// What a drag on the dock's background does, handed to the transport so the room around its controls takes it.
struct DockDrag {
    let changed: (DragGesture.Value) -> Void
    let ended: (DragGesture.Value) -> Void

    /// For a transport without a sheet to open.
    static var none: DockDrag { DockDrag(changed: { _ in }, ended: { _ in }) }
}

/// The open part of the dock: Tempo, Instruments and Transcribe. A wide window puts Tempo and Instruments side by side
/// where the dock is wide enough for both.
struct DockSheet: View {
    let ui: PlayerUI
    @Environment(\.padPlayer) private var pad
    @Environment(\.padToolsRow) private var toolsRow

    var body: some View {
        VStack(spacing: 14) {
            if let toolsRow {
                if toolsRow { row } else { stack }
            } else if pad != nil {
                ViewThatFits(in: .horizontal) {
                    row.frame(minWidth: PadDockRow.narrowest)
                    stack
                }
            } else {
                TempoSection()
                InstrumentsSection(ui: ui)
            }
            if ui.transcribeWide {
                TranscribeButton(ui: ui)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            }
        }
        .animation(.snappy(duration: 0.28), value: ui.transcribeWide)
    }

    private var row: some View {
        PadDockRow {
            TempoSection()
            InstrumentsSection(ui: ui)
        }
    }

    private var stack: some View {
        VStack(spacing: 14) {
            TempoSection()
            InstrumentsSection(ui: ui)
        }
    }
}

/// A section's name in the open dock, like "Tempo".
struct SectionLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Theme.font(13, .semibold))
            .foregroundStyle(Theme.muted.opacity(0.8))
    }
}

/// The waveform, the clocks and the five buttons.
struct Transport: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let drag: DockDrag
    @State private var dismissedFailure = false
    @Environment(\.padPlayer) private var pad
    /// How far the two skip buttons have turned, in degrees: a half turn for each flip between the pairs.
    @State private var skipTurn: Double?

    var body: some View {
        let player = model.player
        let wave = ui.wave
        VStack(spacing: 4) {
            // Over the full screen lyrics the waveform is a thin strip, which leaves the lyrics more of the height.
            WaveformView(wave: wave, compact: ui.lyricsFull && model.discFace == .lyrics && ui.dock < 0.5)
                .padding(.top, 18)
            controls
        }
        .task(id: player.song?.id) { await wave.load(player: player) }
        .task(id: laneKey) { await wave.loadLanes(player: player) }
        .onChange(of: "\(singing) \(model.settings.skipButtons.rawValue)") {
            // A choice made in Settings turns the buttons too, unless a swipe already did, and so does the lyrics face
            // with its 30 second buttons coming or going.
            let pair = skipPair
            guard let turn = skipTurn, SkipButton.pair(at: turn) != pair else { return }
            withAnimation(SkipButton.flip) { skipTurn = turn + 180 }
        }
    }

    /// The lyrics face has Back 30 seconds and Forward 30 seconds under the disc, so the skip buttons change to the
    /// songs while it shows, whatever Skip buttons says.
    /// A wide window that shows the lyrics beside the record has no 30 second buttons, so the skip buttons stay.
    private var singing: Bool { model.discFace == .lyrics && !ui.lyricsFull && ui.notes == nil && pad?.lyricsBeside != true }

    private var skipPair: SkipButtons { singing ? .songs : model.settings.skipButtons }

    /// The clocks and the five buttons. The room between them drags the dock open or closed.
    private var controls: some View {
        let player = model.player
        let wave = ui.wave
        return VStack(spacing: 4) {
            Clocks(wave: wave)
            HStack {
                LoopButton(wave: wave)
                Spacer()
                SkipButton(forward: false, pair: skipPair, keeps: !singing, turn: $skipTurn)
                Spacer()
                Button {
                    player.togglePlay()
                    Haptics.tap()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(Color(Theme.honeyInk))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 56, height: 56)
                }
                // Busy while a Mac's song is copied before it can play.
                .buttonStyle(OrbStyle(color: Color(Theme.honey), busy: player.activity.map { !$0.failed } ?? false))
                .disabled(player.song == nil)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                .accessibilityIdentifier("playButton")
                Spacer()
                SkipButton(forward: true, pair: skipPair, keeps: !singing, turn: $skipTurn)
                Spacer()
                VocalsButton(dismissedFailure: $dismissedFailure, ui: ui)
            }
            .padding(.horizontal, 4)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .onChanged(drag.changed)
                .onEnded(drag.ended)
        )
    }

    /// The lanes change with the stems and with the volumes of the instruments.
    /// The waveform's rows change with the instruments that play, not with their volumes, so a slide on an instrument
    /// reads the bars again only when it turns the instrument off or back on.
    private var laneKey: String {
        let player = model.player
        let shown = WaveModel.shownStems(of: player)?.map(\.name).joined(separator: ",") ?? "song"
        return "\(player.song?.id ?? "") \(shown)"
    }
}

/// Back 5 seconds or Forward 5 seconds, or Previous song or Next song, as Skip buttons says, and the songs while the
/// lyrics face shows its 30 second buttons. A swipe up or down on either one flips both to the other pair, a half turn
/// around their horizontal middle, and Skip buttons keeps the choice, except over the lyrics.
private struct SkipButton: View {
    @Environment(AppModel.self) private var model
    let forward: Bool
    /// The pair that shows before any swipe.
    let pair: SkipButtons
    /// A swipe saves its pair in Skip buttons.
    let keeps: Bool
    @Binding var turn: Double?

    static let flip = Animation.spring(duration: 0.32, bounce: 0)

    /// The pair that shows at a turn: the 5 seconds at 0, 360…, the songs at 180, 540….
    static func pair(at turn: Double) -> SkipButtons {
        let angle = abs(turn.truncatingRemainder(dividingBy: 360))
        return angle > 90 && angle < 270 ? .songs : .seconds
    }

    var body: some View {
        let player = model.player
        let angle = turn ?? (pair == .songs ? 180 : 0)
        RoundButton(systemImage: forward ? "goforward.5" : "gobackward.5", label: forward ? "Forward 5 seconds" : "Back 5 seconds",
                    identifier: forward ? "forward5" : "back5") {
            player.skip(forward ? 5 : -5)
            Haptics.tick()
        }
        .accessibilityAction(named: "Songs") { flip(up: true) }
        .modifier(FlipFaces(angle: angle, back: RoundButton(systemImage: forward ? "forward.end" : "backward.end",
                                                             label: forward ? "Next song" : "Previous song",
                                                             identifier: forward ? "nextSong" : "previousSong") {
                // Next on the last song does nothing, so the button stays quiet too.
                if forward, !player.hasNext { return }
                Task { forward ? await player.next() : await player.previous() }
                Haptics.tick()
            }
            .accessibilityAction(named: "5 seconds") { flip(up: true) }))
        // Wins over the button's tap once the finger moves, so a swipe flips the pair without skipping.
        .highPriorityGesture(
            DragGesture(minimumDistance: 14)
                .onEnded { value in
                    let dx = value.translation.width, dy = value.translation.height
                    let predicted = value.predictedEndTranslation.height
                    guard abs(dy) > abs(dx) * 1.2, abs(dy) > 22 || abs(predicted) > 60 else { return }
                    flip(up: dy < 0)
                }
        )
        .onAppear { if turn == nil { turn = angle } }
    }

    /// A swipe up turns the top of the buttons away, a swipe down turns it towards the eye.
    private func flip(up: Bool) {
        let from = turn ?? (pair == .songs ? 180 : 0)
        let to = from + (up ? 180 : -180)
        Haptics.tap()
        withAnimation(Self.flip) { turn = to }
        if keeps { model.settings.skipButtons = Self.pair(at: to) }
    }
}

/// A face that turns around its horizontal middle by `angle`, with `back` on its other side: the face shows until a
/// quarter turn, then the back, upright.
private struct FlipFaces<Back: View>: ViewModifier, Animatable {
    var angle: Double
    let back: Back

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        let showsBack = SkipButton.pair(at: angle) == .songs
        ZStack {
            content
                .opacity(showsBack ? 0 : 1)
                .allowsHitTesting(!showsBack)
                .accessibilityHidden(showsBack)
            back
                .rotation3DEffect(.degrees(180), axis: (x: 1, y: 0, z: 0))
                .opacity(showsBack ? 1 : 0)
                .allowsHitTesting(showsBack)
                .accessibilityHidden(!showsBack)
        }
        .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
    }
}

/// The elapsed time, the loop and the time left, under the waveform.
private struct Clocks: View {
    @Environment(AppModel.self) private var model
    let wave: WaveModel

    var body: some View {
        let player = model.player
        let position = wave.scrub ?? player.time
        HStack(alignment: .firstTextBaseline) {
            Text(timeText(position))
                .frame(minWidth: 44, alignment: .leading)
            Spacer()
            if let loop = player.loop {
                Text("\(timeText(loop.lowerBound)) to \(timeText(loop.upperBound))")
                    .font(Theme.font(12, .bold))
                    .foregroundStyle(Theme.honeyText)
            }
            Spacer()
            Text("−" + timeText(max(0, player.duration - position)))
                .frame(minWidth: 44, alignment: .trailing)
        }
        .font(Theme.font(12, .semibold))
        .monospacedDigit()
        .foregroundStyle(Theme.muted.opacity(0.8))
        .accessibilityHidden(true)
    }
}

/// A 48-point round button of the transport.
struct RoundButton: View {
    let systemImage: String
    let label: String
    let identifier: String
    var size: CGFloat = 24
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.86, weight: .medium))
                .foregroundStyle(Theme.ink)
                .frame(width: 48, height: 48)
                .contentShape(.circle)
        }
        .buttonStyle(PressStyle(fill: true))
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// Darkens a control a little while a finger is on it, as the web remote's `:active` does.
struct PressStyle: ButtonStyle {
    var fill = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Circle().fill(fill && configuration.isPressed ? Theme.fill : .clear))
            .brightness(configuration.isPressed && !fill ? -0.05 : 0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// Loop: starts a loop where the song is, ends it, then clears it, as R does on the Mac. A long press turns Repeat
/// song on or off, as a long press on the record does.
private struct LoopButton: View {
    @Environment(AppModel.self) private var model
    let wave: WaveModel
    @State private var pulse = false

    var body: some View {
        let player = model.player
        let started = wave.loopStart != nil
        let on = player.loop != nil
        Image(systemName: player.repeatSong ? "repeat.1" : "repeat")
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(on ? Color(Theme.honeyInk) : started || player.repeatSong ? Theme.honeyText : Theme.ink)
            .frame(width: 48, height: 48)
            .background {
                Circle().fill(on ? Color(Theme.honey) : player.repeatSong ? Theme.honeyTint : .clear)
                if started {
                    Circle().strokeBorder(Color(Theme.honey), lineWidth: 2)
                        .opacity(pulse ? 0.35 : 1)
                        .animation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true), value: pulse)
                        .onAppear { pulse = true }
                        .onDisappear { pulse = false }
                }
            }
            .contentShape(.circle)
            .onTapGesture {
                wave.pressLoop(player: player)
                Haptics.tick()
            }
            .onLongPressGesture(minimumDuration: 0.5) {
                withAnimation(.snappy(duration: 0.25)) { player.repeatSong.toggle() }
                Haptics.flip()
            }
            .disabled(player.song == nil)
            .accessibilityElement()
            .accessibilityLabel("Loop")
            .accessibilityValue(on ? "On" : started ? "Started" : "")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("loopButton")
            .accessibilityAction { wave.pressLoop(player: player) }
            .accessibilityAction(named: "Repeat song") { player.repeatSong.toggle() }
    }
}

/// Vocals turns the singing off or on. The first time, the instruments are separated, and a ring around the button
/// fills while that runs, on the iPhone or on a Mac; the song then fades out and plays again without the singing from
/// where the tap was. A long press does the same from the beginning of the song, once every instrument is separated,
/// and turns the record to the lyrics for singing along.
/// The button turns honey only once the singing really stops, so a tap that waits for the separation doesn't read as
/// done. A failure turns the button red, and a tap tries again. In the dock and under the lyrics.
struct VocalsButton: View {
    @Environment(AppModel.self) private var model
    @Binding var dismissedFailure: Bool
    /// The player face, which turns to the lyrics when a long press starts the song again without its vocals.
    var ui: PlayerUI?
    var size: CGFloat = 48
    var background: Color = .clear
    var identifier = "vocalsButton"
    /// A long press just ended, so the tap that UIKit sends when the finger lifts does nothing.
    @State private var pressedLong = false

    /// The long press: the vocals off, the song from its beginning, and the lyrics on the disc.
    private func singAlong() {
        model.player.vocalsOffFromBeginning()
        ui?.showDiscFace(.lyrics, of: model)
    }

    var body: some View {
        let player = model.player
        let off = player.vocalsOff
        let failed: Bool = if case .failed = player.stemsState { !dismissedFailure } else { false }
        let progress: Double? = if case let .separating(p) = player.shownStemsState { p } else { nil }
        // Honey only once the vocals are off for real: while the instruments are separated, the singing goes on.
        let lit = player.vocalsSilenced && !failed
        let pending = off && !lit && !failed
        ZStack(alignment: .topTrailing) {
            Button {
                if pressedLong {
                    pressedLong = false
                    return
                }
                if failed {
                    dismissedFailure = false
                    player.separateStems()
                } else {
                    player.toggleVocals()
                }
                Haptics.tick()
            } label: {
                Image(systemName: "music.mic")
                    .font(.system(size: 20 * size / 48, weight: .semibold))
                    .foregroundStyle(failed ? Theme.redText : lit ? Color(Theme.honeyInk) : Theme.ink)
                    .overlay {
                        if off && !failed {
                            Rectangle().fill(lit ? Color(Theme.honeyInk) : Theme.honeyText)
                                .frame(width: 2.2, height: 28 * size / 48).rotationEffect(.degrees(-45))
                        }
                    }
                    .frame(width: size, height: size)
                    .background(Circle().fill(failed ? Theme.redTint : lit ? Color(Theme.honey) : background))
                    .overlay {
                        if let progress, pending || !off {
                            // A faint full ring under the part that is done, as CarPlay's Vocals button draws it. The
                            // part that is done pulses slowly, so a separation that moves it slowly never looks stalled.
                            Circle()
                                .stroke(Theme.ink.opacity(0.14), lineWidth: 3)
                                .padding(1.5)
                            Circle()
                                .trim(from: 0, to: max(0.03, progress))
                                .stroke(Theme.honeyText, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .padding(1.5)
                                .phaseAnimator([false, true]) { arc, bright in
                                    arc.opacity(bright ? 1 : 0.45)
                                } animation: { _ in .easeInOut(duration: 1.4) }
                                .animation(.linear(duration: 0.15), value: progress)
                        }
                    }
                    .contentShape(.circle)
            }
            .buttonStyle(PressStyle(fill: !lit))
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                    guard !failed else { return }
                    pressedLong = true
                    singAlong()
                    Haptics.flip()
                }
            )
            .disabled(player.song == nil)
            .accessibilityLabel("Vocals")
            .accessibilityAction(named: "Vocals off from the beginning") { singAlong() }
            .accessibilityValue(progress.map { "\(Int($0 * 100))%" } ?? (off ? "Off" : ""))
            .accessibilityIdentifier(identifier)

            if failed {
                Button {
                    dismissedFailure = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .heavy))
                        .foregroundStyle(Theme.redText)
                        .frame(width: 18, height: 18)
                        .background(Theme.card, in: .circle)
                }
                .buttonStyle(.plain)
                .offset(x: 4, y: -2)
                .accessibilityLabel("Dismiss")
            }
        }
        .onChange(of: player.song?.id) { dismissedFailure = false }
    }
}
