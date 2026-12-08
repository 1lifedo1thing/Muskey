import os
import SwiftUI

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Notes")

/// Transcribe, at the bottom of the open dock: a staff (or a tab for guitar and bass) behind the label, whose notes light
/// up as the transcription passes them. It writes the notes of the one instrument that plays alone, so with several
/// playing it waits for a long press on one. While the instrument is still being separated it waits for it, and when
/// something it needs is missing, a red pill on the button says what, with the button that gets it.
struct TranscribeButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let ui: PlayerUI

    /// The instrument that Transcribe writes: the only one that plays, since its stem is already separated. Drums have
    /// no notes.
    private var target: Stem? {
        let playing = Stem.allCases.filter { (model.player.volumes[$0] ?? 1) > 0.01 }
        guard playing.count == 1, let stem = playing.first, stem != .drums else { return nil }
        return stem
    }

    var body: some View {
        let target = target
        let looped = model.player.loop != nil
        let state = ui.transcribe
        let tab = target == .guitar || target == .bass
        ZStack(alignment: .topTrailing) {
            if case let .failed(failure) = state {
                failed(failure, tab: tab)
            } else {
                Button { tapped(target: target) } label: {
                    ZStack {
                        // While it waits for the stems or the model, the notes light in a sweep, as before the first progress.
                        TranscribeArt(tab: tab, state: state.busy && !isWorking(state) ? .working(0) : state, dark: scheme == .dark)
                        VStack(spacing: 1) {
                            Text(label(target: target, looped: looped, state: state))
                                .font(Theme.font(17, .heavy))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                            if let sub = subtitle(target: target, state: state) {
                                Text(sub)
                                    .font(Theme.font(12.5, .semibold))
                                    .foregroundStyle(Theme.muted.opacity(0.85))
                            }
                        }
                        .padding(.horizontal, 30)
                        .padding(.vertical, 8)
                        .background {
                            // A soft patch of the background behind the words, which fades the staff under them.
                            Ellipse()
                                .fill(Theme.background.opacity(0.55))
                                .blur(radius: 10)
                        }
                    }
                    .foregroundStyle(Theme.ink)
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .background(Theme.fill, in: .rect(cornerRadius: 18, style: .continuous))
                    .clipShape(.rect(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(PressStyle())
                .disabled(target == nil && !state.busy)
                .opacity(target != nil || state.busy ? 1 : 0.5)
                .accessibilityLabel(label(target: target, looped: looped, state: state))
                .accessibilityHint(subtitle(target: target, state: state) ?? "")
                .accessibilityIdentifier("transcribe")
            }

            if case .failed = state {
                Button {
                    ui.transcribe = .idle
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 20, height: 20)
                        .background(Theme.card, in: .circle)
                        .overlay(Circle().strokeBorder(Theme.cardLine, lineWidth: 1))
                        .padding(12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: 12, y: -12)
                .accessibilityLabel("Dismiss")
                .accessibilityIdentifier("transcribeDismiss")
            }
        }
        .animation(.snappy(duration: 0.2), value: state)
    }

    /// The button after a failure: the staff faded, the reason in a red pill and the button that recovers from it.
    private func failed(_ failure: TranscribeFailure, tab: Bool) -> some View {
        ZStack {
            TranscribeArt(tab: tab, state: .idle, dark: scheme == .dark)
                .opacity(0.25)
            HStack(spacing: 8) {
                Pill(text: failure.text, tint: Theme.redTint, textColor: Theme.redText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("transcribeFailure")
                if let action = failure.action {
                    SongsCapsuleButton(title: action, systemImage: failure == .modelMissing ? "arrow.down" : nil,
                                       tint: Theme.honeyTint, textColor: Theme.honeyText) { recover(failure) }
                        .accessibilityIdentifier("transcribeRecover")
                }
            }
            .padding(.horizontal, 30)
        }
        .frame(maxWidth: .infinity, minHeight: 60)
        .background(Theme.fill, in: .rect(cornerRadius: 18, style: .continuous))
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("transcribe")
    }

    private func isWorking(_ state: TranscribeState) -> Bool {
        if case .working = state { return true }
        return false
    }

    private func label(target: Stem?, looped: Bool, state: TranscribeState) -> String {
        switch state {
        case let .working(progress):
            return progress > 0 ? "\(Int((progress * 100).rounded()))%" : "Transcribing \((target?.name ?? "").lowercased())"
        case let .separating(progress):
            return "Separating \(Int((progress * 100).rounded()))%"
        case let .downloading(progress):
            return "Downloading \(Int((progress * 100).rounded()))%"
        case let .failed(failure):
            return failure.text
        case .idle:
            let what = target.map { "Transcribe \($0.name.lowercased())" } ?? "Transcribe"
            guard looped else { return what }
            return target == nil ? "Transcribe loop" : "\(what) in loop"
        }
    }

    private func subtitle(target: Stem?, state: TranscribeState) -> String? {
        switch state {
        case .working, .separating, .downloading: "tap to stop"
        case .failed: nil
        case .idle: target == nil ? "long press an instrument to transcribe" : nil
        }
    }

    private func tapped(target: Stem?) {
        if ui.transcribe.busy {
            ui.transcribeTask?.cancel()
            ui.transcribeTask = nil
            ui.transcribe = .idle
            Haptics.tick()
            return
        }
        guard let target else {
            ui.transcribe = .idle
            return
        }
        start(target)
    }

    private func recover(_ failure: TranscribeFailure) {
        Haptics.tap()
        switch failure {
        case .modelMissing, .downloadFailed:
            download(then: target)
        case .notSeparated:
            model.player.separateStems()
            if let target { start(target) } else { ui.transcribe = .idle }
        case .notCopied, .other:
            if let target { start(target) } else { ui.transcribe = .idle }
        }
    }

    private func start(_ stem: Stem) {
        let player = model.player
        guard let song = player.song else { return }
        // A song of a Mac's folders has no file on the iPhone while it plays on the Mac or streams ahead of its copy: a
        // Mac that has it transcribes it. A song of another app on the Mac has no file anywhere.
        let audio = model.fileOnPhone(of: song)
        if audio == nil {
            guard case .mac = song.source, model.macLink?.macs.isEmpty == false else { return fail(.notCopied, stem: stem) }
        }
        guard let transcriber = model.notes else { return fail(.other("Notes unavailable"), stem: stem) }
        let range = player.loop
        let ui = ui
        let model = model
        ui.transcribe = .working(0)
        Haptics.tap()
        ui.transcribeTask = Task { @MainActor in
            @MainActor func show(_ notes: [Note]) {
                guard !Task.isCancelled, model.player.song?.id == song.id else { return }
                ui.transcribeTask = nil
                ui.transcribe = .idle
                withAnimation(.snappy(duration: 0.3)) { ui.notes = NotesSheet(stem: stem, notes: notes) }
                model.dockOpen = false
                Haptics.flip()
            }
            // A paired Mac transcribes the notes when it gives them sooner, with its progress across the upload, the
            // separation and the transcription. When it fails, the iPhone transcribes them.
            let fromMac = await model.notesFromMac(song, stem: stem, range: range, audio: audio, progress: { progress in
                if ui.transcribe.busy { ui.transcribe = .working(progress) }
            })
            if case let .done(notes) = fromMac { return show(notes) }
            guard !Task.isCancelled else { return }
            // Without a file the iPhone can't hear the song, unless the copy arrived while the Mac worked.
            guard let audio = audio ?? model.fileOnPhone(of: song) else {
                guard model.player.song?.id == song.id else { return }
                return fail(Self.failureWithoutFile(macFailed: fromMac.failed), stem: stem)
            }
            if ui.transcribe.busy { ui.transcribe = .working(0) }
            var askedForStems = false
            var stalled = 0
            while !Task.isCancelled {
                do {
                    let notes = try await transcriber.transcribe(audio, stem: stem, range: range) { progress in
                        Task { @MainActor in
                            if ui.transcribe.busy { ui.transcribe = .working(progress) }
                        }
                    }
                    return show(notes)
                } catch NotesError.notSeparated {
                    // The instrument isn't separated for what Transcribe hears yet: wait while the separation runs (a loop
                    // is heard as soon as its part is there), and start it when nothing asked for it.
                    guard !Task.isCancelled, model.player.song?.id == song.id else { return }
                    switch model.player.stemsState {
                    case let .separating(progress):
                        stalled = 0
                        ui.transcribe = .separating(progress)
                    case .none where !askedForStems:
                        askedForStems = true
                        model.player.separateStems()
                        ui.transcribe = .separating(0)
                    case .failed:
                        return fail(.notSeparated, stem: stem, error: NotesError.notSeparated)
                    case .none, .ready:
                        // Finished stems are found within a moment of the separation's end, so ten tries are enough.
                        stalled += 1
                        if stalled > 10 { return fail(.notSeparated, stem: stem, error: NotesError.notSeparated) }
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                } catch {
                    guard !Task.isCancelled else { return }
                    return fail(Self.failure(for: error), stem: stem, error: error)
                }
            }
        }
    }

    /// Downloads the Notes model with its progress on the button, then transcribes.
    private func download(then stem: Stem?) {
        guard let store = model.models else { return }
        let ui = ui
        ui.transcribe = .downloading(store.downloading[.notes] ?? 0)
        ui.transcribeTask = Task { @MainActor in
            let watch = Task { @MainActor in
                while !Task.isCancelled {
                    if let progress = store.downloading[.notes], ui.transcribe.busy { ui.transcribe = .downloading(progress) }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            defer { watch.cancel() }
            do {
                try await store.download(.notes)
            } catch {
                guard !Task.isCancelled else { return }
                return fail(.downloadFailed, stem: stem, error: error)
            }
            guard !Task.isCancelled else { return }
            if let stem { start(stem) } else {
                ui.transcribeTask = nil
                ui.transcribe = .idle
            }
        }
    }

    private func fail(_ failure: TranscribeFailure, stem: Stem?, error: Error? = nil) {
        let what = stem?.name ?? "song"
        let detail = error.map { String(describing: $0) } ?? "nothing thrown"
        log.error("transcribe \(what, privacy: .public): \(failure.text, privacy: .public) (\(detail, privacy: .public))")
        ui.transcribeTask = nil
        ui.transcribe = .failed(failure)
        Haptics.tick()
    }

    /// The pill for a song that has no file on the iPhone: Retry after a Mac failed, and the wait for the copy when no
    /// Mac could transcribe it.
    static func failureWithoutFile(macFailed: Bool) -> TranscribeFailure {
        macFailed ? .other("Transcribe failed") : .notCopied
    }

    /// The reason for the pill: a known one, or the error's text without its full stop.
    static func failure(for error: Error) -> TranscribeFailure {
        switch error {
        case NotesError.modelMissing: return .modelMissing
        case NotesError.notSeparated: return .notSeparated
        default:
            var text = (error as? TranscriptionError)?.message ?? error.localizedDescription
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasSuffix(".") { text.removeLast() }
            return .other(text.isEmpty ? "Transcribe failed" : text)
        }
    }
}

/// The made-up notes on the button, lit as the transcription passes them, with a glow that fades behind the front.
private struct TranscribeArt: View {
    let tab: Bool
    let state: TranscribeState
    let dark: Bool

    private struct ArtNote {
        var x: Double
        var place: Int
        var string: Int
        var fret: Int
    }

    /// The same seeded notes as the web remote's button.
    private static let notes: [ArtNote] = {
        var seed: UInt64 = 7
        func next() -> Double {
            seed = (seed &* 1_103_515_245 &+ 12345) % 2_147_483_648
            return Double(seed) / 2_147_483_648
        }
        return (0 ..< 30).map { i in
            let x = (Double(i) + 0.5 + (next() - 0.5) * 0.4) / 30
            let place = Int(next() * 9)
            let string = Int(next() * 6)
            let fret = Int(next() * 13)
            return ArtNote(x: x, place: place, string: string, fret: fret)
        }
    }()

    var body: some View {
        let working = if case .working = state { true } else { false }
        TimelineView(.animation(paused: !working)) { timeline in
            Canvas { context, size in
                draw(in: &context, size: size, at: timeline.date)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, at date: Date) {
        let edge: CGFloat = 18
        let span = size.width - 2 * edge
        var progress: Double?
        if case let .working(value) = state { progress = value }
        let unknown = progress.map { $0 <= 0 } ?? false
        let sweep = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.6) / 2.6
        let front: CGFloat = progress.map { edge + CGFloat($0) * span } ?? -1
        let tint = Color(dark ? Theme.oklch(0.66, 0.13, 74, 0.2) : Theme.oklch(0.74, 0.13, 74, 0.2))
        if unknown {
            let x = edge + CGFloat(sweep) * span
            context.fill(Path(CGRect(x: x - 90, y: 0, width: 90, height: size.height)),
                         with: .linearGradient(Gradient(colors: [.clear, tint]), startPoint: CGPoint(x: x - 90, y: 0), endPoint: CGPoint(x: x, y: 0)))
        } else if progress != nil {
            context.fill(Path(CGRect(x: 0, y: 0, width: front, height: size.height)), with: .color(tint))
        }

        let lines = tab ? 6 : 5
        let gap = min(tab ? 7 : 8, (size.height - 14) / CGFloat(lines - 1))
        let top = (size.height - gap * CGFloat(lines - 1)) / 2
        var staff = Path()
        for line in 0 ..< lines {
            let y = (top + CGFloat(line) * gap).rounded() + 0.5
            staff.move(to: CGPoint(x: edge, y: y))
            staff.addLine(to: CGPoint(x: size.width - edge, y: y))
        }
        context.stroke(staff, with: .color(Theme.ink.opacity(0.12)), lineWidth: 1)

        let accent = dark ? (l: 0.76, c: 0.18, h: 62.0) : (l: 0.58, c: 0.24, h: 16.0)
        let glow = dark ? (l: 0.78, c: 0.19, h: 60.0) : (l: 0.7, c: 0.2, h: 16.0)
        for note in Self.notes {
            let x = edge + 6 + CGFloat(note.x) * (span - 12)
            let y = tab ? top + CGFloat(note.string) * gap : top + gap * 4 - CGFloat(note.place) * gap / 2
            let reached = unknown || (progress != nil && x <= front)
            // A note lights as the front passes it and fades to a faint ember behind it; with no progress known, a
            // sweep lights each note in turn.
            var flash = 0.0
            if reached {
                let behind = unknown ? ((sweep - Double((x - edge) / span) + 1).truncatingRemainder(dividingBy: 1)) * 2.6 : Double(front - x) / 60
                flash = min(1.35, exp(-behind / 0.7) * (1 + 0.45 * exp(-behind / 0.09)))
            }
            let color: Color = reached
                ? Color(Theme.oklch(accent.l, accent.c, accent.h, unknown ? min(1, 0.2 + flash) : 1))
                : Theme.ink.opacity(0.2)
            if flash > 0.02 {
                let radius = gap * 2.4
                let alpha = (dark ? 0.34 : 0.3) * flash
                context.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                             with: .radialGradient(Gradient(stops: [
                                 .init(color: Color(Theme.oklch(glow.l, glow.c, glow.h, min(1, alpha * 1.8))), location: 0),
                                 .init(color: Color(Theme.oklch(glow.l, glow.c, glow.h, alpha * 0.7)), location: 0.3),
                                 .init(color: Color(Theme.oklch(glow.l, glow.c, glow.h, 0)), location: 1),
                             ]), center: CGPoint(x: x, y: y), startRadius: 0, endRadius: radius))
            }
            if tab {
                let text = context.resolve(Text("\(note.fret)").font(Theme.font(gap * 1.35, .bold)).foregroundStyle(color))
                let textSize = text.measure(in: size)
                context.blendMode = .destinationOut
                context.fill(Path(CGRect(x: x - textSize.width / 2 - 1.5, y: y - gap * 0.45, width: textSize.width + 3, height: gap * 0.9)), with: .color(.black))
                context.blendMode = .normal
                context.draw(text, at: CGPoint(x: x, y: y + 0.5))
            } else {
                var head = Path(ellipseIn: CGRect(x: -gap * 0.62, y: -gap * 0.44, width: gap * 1.24, height: gap * 0.88))
                head = head.applying(CGAffineTransform(rotationAngle: -0.35).concatenating(CGAffineTransform(translationX: x, y: y)))
                context.fill(head, with: .color(color))
                var stem = Path()
                stem.move(to: CGPoint(x: x + gap * 0.56, y: y - 0.5))
                stem.addLine(to: CGPoint(x: x + gap * 0.56, y: y - gap * 2.6))
                context.stroke(stem, with: .color(color), lineWidth: 1.2)
            }
        }
    }
}
