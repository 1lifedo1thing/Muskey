import SwiftUI

/// The fingers on the dock's waveform of the recording, as the player's waveform takes them: a tap or a slide moves the
/// playhead there when the finger lifts, a hold of 400 ms and then a slide makes a loop, and the A and B tabs move the
/// loop's ends. Nothing moves while the recording runs.
@MainActor @Observable
final class StudioWaveModel {
    enum LoopEnd { case start, end }

    /// Where a sliding finger shows the playhead, until it lifts and the playhead moves there.
    var scrub: TimeInterval?
    /// The part that a held finger covers, in points, before it lifts and becomes the loop.
    var selection: ClosedRange<CGFloat>?
    /// The end of the loop that a finger moves.
    var movingEnd: LoopEnd?
    /// Bumped after every seek, so the views that show the playhead read it again: the studio's playhead is read on
    /// every frame and isn't observed.
    private(set) var seeks = 0

    /// The waveform's width in points, and the length of time that it shows.
    @ObservationIgnored var width: CGFloat = 1
    @ObservationIgnored var span: TimeInterval = 30

    static let holdToLoop = 0.4

    private struct Touch {
        enum Mode { case tap, scrub, select, end }
        let x: CGFloat
        var mode: Mode
        var end: LoopEnd?
        var moved = false
        var hold: Task<Void, Never>?
    }

    @ObservationIgnored private var touch: Touch?

    /// The playhead as the screen shows it: under the finger while it slides.
    func position(_ studio: RecordingStudio) -> TimeInterval {
        _ = seeks
        return scrub ?? studio.position
    }

    /// The length of time that the waveform shows: the recording and a little room after it for what comes next, and
    /// at least 30 seconds, so a new recording grows across the dock rather than filling it from the first second.
    static func span(of duration: TimeInterval) -> TimeInterval {
        max(30, duration + max(2, duration * 0.04))
    }

    /// The view's size and the length of time it shows, read on every frame for the fingers.
    func layout(width: CGFloat, span: TimeInterval) {
        self.width = width
        self.span = span
    }

    func time(at x: CGFloat) -> TimeInterval { span * Double(min(1, max(0, x / max(1, width)))) }
    func x(of time: TimeInterval) -> CGFloat { CGFloat(time / max(0.001, span)) * width }

    func seek(_ studio: RecordingStudio, to time: TimeInterval) {
        studio.seek(to: min(studio.duration, max(0, time)))
        seeks += 1
    }

    /// Which end of the loop a touch at `x` grabs: the A tab sits left of its line and the B tab right of its line,
    /// each on a strip as wide as a finger.
    private func end(at x: CGFloat, loop: ClosedRange<TimeInterval>?) -> LoopEnd? {
        guard let loop else { return nil }
        let a = self.x(of: loop.lowerBound), b = self.x(of: loop.upperBound)
        if x >= b - 6, x <= b + 34 { return .end }
        if x >= a - 34, x <= a + 6 { return .start }
        return nil
    }

    func changed(_ value: DragGesture.Value, studio: RecordingStudio) {
        guard studio.state != .recording, studio.state != .preRoll, studio.duration > 0 else { return }
        let x = value.location.x
        guard var current = touch else {
            let grabbed = end(at: value.startLocation.x, loop: studio.loop)
            var next = Touch(x: value.startLocation.x, mode: grabbed == nil ? .tap : .end, end: grabbed)
            if let grabbed {
                movingEnd = grabbed
                Haptics.tick()
            } else {
                let start = value.startLocation.x
                next.hold = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(Self.holdToLoop))
                    guard let self, !Task.isCancelled, self.touch?.mode == .tap else { return }
                    self.touch?.mode = .select
                    self.selection = start ... start
                    Haptics.tap()
                }
            }
            touch = next
            return
        }
        if !current.moved, abs(x - current.x) < 6 { return }
        current.moved = true
        switch current.mode {
        case .end:
            if let which = current.end { moveEnd(which, to: time(at: x), studio: studio) }
        case .tap:
            current.hold?.cancel()
            current.mode = .scrub
            scrub = time(at: x)
        case .select:
            selection = min(current.x, x) ... max(current.x, x)
        case .scrub:
            scrub = time(at: x)
        }
        touch = current
    }

    func ended(_ value: DragGesture.Value, studio: RecordingStudio) {
        guard let current = touch else { return }
        touch = nil
        current.hold?.cancel()
        let x = value.location.x
        defer {
            scrub = nil
            selection = nil
            movingEnd = nil
        }
        switch current.mode {
        case .end:
            if current.moved, let which = current.end {
                moveEnd(which, to: time(at: x), studio: studio)
                Haptics.tick()
            }
        case .select:
            let a = time(at: min(current.x, x)), b = min(studio.duration, time(at: max(current.x, x)))
            guard b - a >= 0.25 else { return }
            studio.loop = a ... b
            Haptics.flip()
        case .tap, .scrub:
            seek(studio, to: time(at: x))
        }
    }

    /// Moves an end, keeping a quarter of a second between the two.
    private func moveEnd(_ which: LoopEnd, to time: TimeInterval, studio: RecordingStudio) {
        guard let loop = studio.loop else { return }
        let next: ClosedRange<TimeInterval> = switch which {
        case .start: max(0, min(time, loop.upperBound - 0.25)) ... loop.upperBound
        case .end: loop.lowerBound ... min(studio.duration, max(time, loop.lowerBound + 0.25))
        }
        if next != loop { studio.loop = next }
    }
}

/// The rows of the waveform drawn on one canvas: the mix, or one row per lane. Grey for earlier audio, red for the parts
/// recorded since the recording was opened, honey for the loop and for the part already played. Columns are two points
/// wide with a point between them; the playhead is a line through every row, with a knob at the top while nothing
/// records.
struct StudioWaveCanvas: View {
    let studio: RecordingStudio
    /// The lanes drawn, one row each; a single nil row draws the mix.
    let rows: [UUID?]
    let span: TimeInterval
    let position: TimeInterval
    /// The part being recorded now, and the lane it goes to, which the studio adds to the lane's fresh parts only once
    /// the pass ends.
    let recording: (lane: UUID?, from: TimeInterval)?
    let gap: CGFloat
    /// The timeline's date, so the canvas draws again on every frame of the timeline around it.
    let date: Date
    var trim: ClosedRange<TimeInterval>?
    var showsPlayhead = true

    static let pitch: CGFloat = 3

    var body: some View {
        Canvas { context, size in
            _ = date
            let state = studio.state
            let columns = max(1, Int(size.width / Self.pitch))
            let step = span / Double(columns)
            let rowHeight = (size.height - gap * CGFloat(max(0, rows.count - 1))) / CGFloat(max(1, rows.count))
            let lanes = studio.lanes
            let loop = studio.loop
            let playing = state == .playing || state == .preRoll
            for (index, lane) in rows.enumerated() {
                let top = CGFloat(index) * (rowHeight + gap)
                let mid = top + rowHeight / 2
                let peaks = studio.peaks(lane: lane, columns: columns, in: 0 ... span)
                let fresh = lane.map { id in lanes.first { $0.id == id }?.fresh ?? [] } ?? lanes.flatMap(\.fresh)
                let live: ClosedRange<TimeInterval>? = recording.flatMap { rec in
                    guard lane == nil || rec.lane == lane, position > rec.from else { return nil }
                    return rec.from ... position
                }
                for c in 0 ..< min(columns, peaks.count) {
                    let t = (Double(c) + 0.5) * step
                    let x = CGFloat(c) * Self.pitch
                    let level = peaks[c]
                    if level < 0 {
                        context.fill(Path(roundedRect: CGRect(x: x, y: mid - 1, width: 2, height: 2), cornerRadius: 1),
                                     with: .color(Theme.ink.opacity(0.1)))
                        continue
                    }
                    let isFresh = live?.contains(t) == true || fresh.contains { $0.contains(t) }
                    let trimmed = trim.map { !$0.contains(t) } ?? false
                    let color: Color = if trimmed {
                        Theme.ink.opacity(0.1)
                    } else if isFresh {
                        Theme.failed
                    } else if loop?.contains(t) == true || (playing && t < position) {
                        Color(Theme.honey).opacity(0.9)
                    } else {
                        Theme.ink.opacity(0.38)
                    }
                    let height = max(1.5, CGFloat(level) * rowHeight * 0.92)
                    context.fill(Path(roundedRect: CGRect(x: x, y: mid - height / 2, width: 2, height: height), cornerRadius: 1),
                                 with: .color(color))
                }
            }
            guard showsPlayhead else { return }
            // Kept a knob's radius inside the canvas, which clips, so the knob stays whole at the start and the end.
            let x = min(size.width - 5, max(5, CGFloat(min(position, span) / span) * size.width))
            let color: Color = state == .recording ? Theme.failed : playing ? Color(Theme.honey) : Theme.ink
            context.fill(Path(roundedRect: CGRect(x: x - 1, y: 0, width: 2, height: size.height), cornerRadius: 1), with: .color(color))
            if state != .recording {
                context.fill(Path(ellipseIn: CGRect(x: x - 5, y: 0, width: 10, height: 10)), with: .color(color))
            }
        }
    }
}

/// An end of the loop: a honey line down through the waveform with a tab above it, A left of its line and B right of
/// its line, as on the player's waveform.
struct StudioLoopTab: View {
    let end: StudioWaveModel.LoopEnd
    let x: CGFloat
    let height: CGFloat
    let selected: Bool

    static let tab: CGFloat = 16

    var body: some View {
        let width: CGFloat = selected ? 24 : 20
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color(Theme.honey))
                .frame(width: selected ? 3 : 2, height: height + Self.tab)
                .offset(x: selected ? -1.5 : -1)
            Text(end == .start ? "A" : "B")
                .font(Theme.font(10, .heavy))
                .foregroundStyle(Color(Theme.honeyInk))
                .frame(width: width, height: Self.tab)
                .background(Color(Theme.honey), in: UnevenRoundedRectangle(topLeadingRadius: 5, bottomLeadingRadius: end == .end ? 0 : 5,
                                                                         bottomTrailingRadius: end == .end ? 5 : 0, topTrailingRadius: 5))
                .offset(x: end == .end ? 0 : -width)
        }
        .offset(x: x)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
