import SwiftUI

/// The fingers on the dock's waveform of the recording. A tap keeps or leaves out the part under the finger on the lane
/// that it lands on, as a click does on the Mac's recording strip. A slide moves the playhead there when the finger
/// lifts, a hold of 400 ms and then a slide makes a loop, and the loop's A and B tabs move its ends. A slide that starts
/// within 12 points of an edge of a kept part moves that edge. Nothing changes while the recording runs.
@MainActor @Observable
final class StudioWaveModel {
    enum LoopEnd { case start, end }

    /// An end of a part that a lane keeps.
    struct Edge: Equatable {
        let lane: UUID
        let part: ClosedRange<TimeInterval>
        let start: Bool
    }

    /// A finger that is down and hasn't moved: the time under it on its lane, and the edge of a kept part near it.
    struct Press: Equatable {
        let lane: UUID
        let time: TimeInterval
        let edge: Edge?
    }

    /// Where a sliding finger shows the playhead, until it lifts and the playhead moves there.
    var scrub: TimeInterval?
    /// The part that a held finger covers, in points, before it lifts and becomes the loop.
    var selection: ClosedRange<CGFloat>?
    /// The end of the loop that a finger moves.
    var movingEnd: LoopEnd?
    /// What a tap would change, shown while the finger is down and still.
    var press: Press?
    /// The edge of a kept part that a finger moves, and where the finger has it.
    var dragged: (edge: Edge, to: TimeInterval)?
    /// Bumped after every seek, so the views that show the playhead read it again: the studio's playhead is read on
    /// every frame and isn't observed.
    private(set) var seeks = 0
    /// Bumped after every tap and edge drag, so the waveform draws the kept parts again while nothing plays.
    private(set) var edits = 0
    /// Called after a tap or an edge drag changed what a lane keeps.
    @ObservationIgnored var onEdit: (() -> Void)?

    /// The waveform's size in points, the length of time that it shows, and its rows: the lanes, or one row for the
    /// mix (nil), under a strip at the top for the loop's tabs.
    @ObservationIgnored var width: CGFloat = 1
    @ObservationIgnored var span: TimeInterval = 30
    @ObservationIgnored private var rows: [UUID?] = [nil]
    @ObservationIgnored private var rowHeight: CGFloat = 1
    @ObservationIgnored private var gap: CGFloat = 0
    @ObservationIgnored private var top: CGFloat = 0

    static let holdToLoop = 0.4
    /// How far from an edge of a kept part a finger can start to move it.
    static let edgeReach: CGFloat = 12

    private struct Touch {
        enum Mode { case tap, scrub, select, end, edge }
        let x: CGFloat
        var mode: Mode
        var end: LoopEnd?
        /// The lane under the finger, and the edge of a kept part that a slide would move.
        var lane: UUID?
        var edge: Edge?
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

    /// The view's size, the length of time it shows and its rows, read on every frame for the fingers.
    func layout(width: CGFloat, height: CGFloat, span: TimeInterval, rows: [UUID?], top: CGFloat, gap: CGFloat) {
        self.width = width
        self.span = span
        self.rows = rows.isEmpty ? [nil] : rows
        self.top = top
        self.gap = gap
        let count = CGFloat(self.rows.count)
        rowHeight = max(1, (height - top - gap * (count - 1)) / count)
    }

    func time(at x: CGFloat) -> TimeInterval { span * Double(min(1, max(0, x / max(1, width)))) }
    func x(of time: TimeInterval) -> CGFloat { CGFloat(time / max(0.001, span)) * width }

    func seek(_ studio: RecordingStudio, to time: TimeInterval) {
        studio.seek(to: min(studio.duration, max(0, time)))
        seeks += 1
    }

    /// The lane of a row: its own, or the only lane for the row of the mix.
    static func lane(of row: UUID?, _ studio: RecordingStudio) -> UUID? {
        row ?? studio.lanes.first?.id
    }

    /// The lane whose row is under `y`.
    private func lane(atY y: CGFloat, _ studio: RecordingStudio) -> UUID? {
        let index = min(rows.count - 1, max(0, Int((y - top) / max(1, rowHeight + gap))))
        return Self.lane(of: rows[index], studio)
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

    /// The edge of a kept part nearest to `x` on a lane, within reach of a finger.
    private func edge(at x: CGFloat, lane: UUID, analysis: RecordingAnalysis) -> Edge? {
        var best: (distance: CGFloat, edge: Edge)?
        for part in analysis.regions() {
            for start in [true, false] {
                let distance = abs(self.x(of: start ? part.lowerBound : part.upperBound) - x)
                if distance <= Self.edgeReach, distance < best?.distance ?? .infinity { best = (distance, Edge(lane: lane, part: part, start: start)) }
            }
        }
        return best?.edge
    }

    /// The part that a lane keeps, as it shows while a finger moves one of its edges.
    func draggedPart(duration: TimeInterval) -> ClosedRange<TimeInterval>? {
        guard let dragged else { return nil }
        let part = dragged.edge.part, to = min(duration, max(0, dragged.to))
        return dragged.edge.start ? min(to, part.upperBound - RecordingAnalysis.cell) ... part.upperBound
            : part.lowerBound ... max(to, part.lowerBound + RecordingAnalysis.cell)
    }

    /// The parts that a lane keeps, with the edge that a finger moves where the finger has it.
    func shownRegions(_ analysis: RecordingAnalysis, lane: UUID?) -> [ClosedRange<TimeInterval>] {
        var regions = analysis.regions()
        guard let dragged, dragged.edge.lane == lane, let index = regions.firstIndex(of: dragged.edge.part),
              let part = draggedPart(duration: analysis.duration) else { return regions }
        regions[index] = part
        return regions
    }

    func changed(_ value: DragGesture.Value, studio: RecordingStudio) {
        guard studio.state != .recording, studio.state != .preRoll, studio.duration > 0 else { return }
        let x = value.location.x
        guard var current = touch else {
            let start = value.startLocation
            let grabbed = end(at: start.x, loop: studio.loop)
            var next = Touch(x: start.x, mode: grabbed == nil ? .tap : .end, end: grabbed)
            if let grabbed {
                movingEnd = grabbed
                Haptics.tick()
            } else {
                // The loop's tabs come first, then the edges of the kept parts on the lane under the finger.
                if let lane = lane(atY: start.y, studio), let analysis = studio.analysis(of: lane) {
                    next.lane = lane
                    next.edge = edge(at: start.x, lane: lane, analysis: analysis)
                    let time = time(at: start.x)
                    if next.edge != nil || analysis.piece(at: time) != nil { press = Press(lane: lane, time: time, edge: next.edge) }
                }
                next.hold = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(Self.holdToLoop))
                    guard let self, !Task.isCancelled, self.touch?.mode == .tap else { return }
                    self.touch?.mode = .select
                    self.touch?.edge = nil
                    self.press = nil
                    self.selection = start.x ... start.x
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
            press = nil
            if let edge = current.edge {
                current.mode = .edge
                dragged = (edge, time(at: x))
                Haptics.tick()
            } else {
                current.mode = .scrub
                scrub = time(at: x)
            }
        case .edge:
            if let edge = current.edge { dragged = (edge, time(at: x)) }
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
            press = nil
            dragged = nil
        }
        let recording = studio.state == .recording || studio.state == .preRoll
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
        case .edge:
            guard !recording, let edge = current.edge else { return }
            studio.moveEdge(of: edge.lane, part: edge.part, start: edge.start, to: time(at: x))
            edited()
            Haptics.tick()
        case .tap:
            let time = time(at: current.x)
            guard !recording, let lane = current.lane, studio.analysis(of: lane)?.piece(at: time) != nil else { return }
            studio.togglePart(of: lane, at: time)
            edited()
            Haptics.tap()
        case .scrub:
            seek(studio, to: time(at: x))
        }
    }

    /// Shows a still finger at `time` on a lane, for screenshots (`--recording-press`).
    func showPress(lane: UUID, time: TimeInterval, studio: RecordingStudio) {
        guard let analysis = studio.analysis(of: lane) else { return }
        press = Press(lane: lane, time: time, edge: edge(at: x(of: time), lane: lane, analysis: analysis))
    }

    /// Keeps or leaves out the part at the playhead on a lane, for VoiceOver.
    func togglePart(of lane: UUID, studio: RecordingStudio) {
        guard studio.state != .recording, studio.state != .preRoll else { return }
        studio.togglePart(of: lane, at: studio.position)
        edited()
    }

    private func edited() {
        edits += 1
        onEdit?()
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

/// The rows of the waveform drawn on one canvas: the mix, or one row per lane. Each column takes the colour of the kind
/// heard there (grey where the classifier hasn't reached yet), fully opaque before the playhead and fainter after it,
/// and each part that a row keeps has a faint honey background with an edge at each end, as on the Mac. Columns are two
/// points wide with a point between them; the playhead is a line through every row, with a knob at the top while
/// nothing records.
struct StudioWaveCanvas: View {
    let studio: RecordingStudio
    /// The lanes drawn, one row each; a single nil row draws the mix.
    let rows: [UUID?]
    /// The kinds of each row, nil for a row with nothing heard yet.
    let kinds: [KindRow?]
    let span: TimeInterval
    let position: TimeInterval
    let gap: CGFloat
    /// The timeline's date, so the canvas draws again on every frame of the timeline around it.
    let date: Date
    var trim: ClosedRange<TimeInterval>?
    /// What Save keeps, in the Done sheet: the columns outside it are dimmed while it isn't empty.
    var kept: [ClosedRange<TimeInterval>]?
    var marks = WaveMarks()
    /// The edges at the ends of the kept parts, which a finger moves in the dock.
    var edges = true
    var showsPlayhead = true
    @Environment(\.colorScheme) private var scheme

    static let pitch: CGFloat = 3

    var body: some View {
        Canvas { context, size in
            _ = date
            let state = studio.state
            let columns = max(1, Int(size.width / Self.pitch))
            let step = span / Double(columns)
            let rowHeight = (size.height - gap * CGFloat(max(0, rows.count - 1))) / CGFloat(max(1, rows.count))
            let x = { (time: TimeInterval) in CGFloat(time / max(0.001, span)) * size.width }
            let honey = Color(Theme.honey)
            let playing = state == .playing || state == .preRoll
            let kept = kept ?? []
            for (index, lane) in rows.enumerated() {
                let top = CGFloat(index) * (rowHeight + gap)
                let mid = top + rowHeight / 2
                let row = index < kinds.count ? kinds[index] : nil
                let regions = row?.regions ?? []
                for region in regions {
                    let rect = CGRect(x: x(region.lowerBound), y: top, width: max(2, x(region.upperBound) - x(region.lowerBound)), height: rowHeight)
                    context.fill(Path(roundedRect: rect, cornerRadius: min(5, rowHeight / 4)), with: .color(honey.opacity(scheme == .dark ? 0.22 : 0.2)))
                }
                let peaks = studio.peaks(lane: lane, columns: columns, in: 0 ... span)
                for c in 0 ..< min(columns, peaks.count) {
                    let from = Double(c) * step, t = from + step / 2
                    let cx = CGFloat(c) * Self.pitch
                    let level = peaks[c]
                    // After the end, and where the lane has no audio: a dot on the middle line.
                    if level <= 0 {
                        context.fill(Path(roundedRect: CGRect(x: cx, y: mid - 1, width: 2, height: 2), cornerRadius: 1),
                                     with: .color(Theme.ink.opacity(level < 0 ? 0.1 : 0.22)))
                        continue
                    }
                    let kind = row?.kind(from: from, to: from + step)
                    let base = kind?.color ?? Theme.ink.opacity(0.3)
                    let color: Color = if trim.map({ !$0.contains(t) }) ?? false {
                        Theme.ink.opacity(0.1)
                    } else if !kept.isEmpty, !kept.contains(where: { $0.contains(t) }) {
                        base.opacity(0.3)
                    } else if showsPlayhead, t > position, state != .recording {
                        base.opacity(0.55)
                    } else {
                        base
                    }
                    // Tall enough for the colour to read on the quietest parts, which are silence.
                    let height = max(3, CGFloat(level) * rowHeight * 0.92)
                    context.fill(Path(roundedRect: CGRect(x: cx, y: mid - height / 2, width: 2, height: height), cornerRadius: 1),
                                 with: .color(color))
                }
                // What a tap would change: a part that would be kept outlined in honey, one that would be left out
                // dashed in red.
                if let outline = marks.outline, outline.row == index {
                    let rect = CGRect(x: x(outline.range.lowerBound), y: top + 0.75, width: max(3, x(outline.range.upperBound) - x(outline.range.lowerBound)),
                                      height: rowHeight - 1.5)
                    let color = outline.keeps ? honey : SoundKind.noise.color
                    let shape = Path(roundedRect: rect, cornerRadius: min(4, rowHeight / 4))
                    context.fill(shape, with: .color(color.opacity(0.16)))
                    context.stroke(shape, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: outline.keeps ? [] : [3, 2]))
                }
                if edges {
                    for region in regions {
                        for edge in [region.lowerBound, region.upperBound] {
                            let rect = CGRect(x: x(edge) - 1.5, y: top + 2, width: 3, height: max(2, rowHeight - 4))
                            context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(honey))
                        }
                    }
                }
                // The edge that a slide moves, wider, as the Mac shows it under the pointer.
                if let edge = marks.edge, edge.row == index {
                    let rect = CGRect(x: x(edge.time) - 2.5, y: top, width: 5, height: rowHeight)
                    context.fill(Path(roundedRect: rect, cornerRadius: 2.5), with: .color(honey))
                }
            }
            guard showsPlayhead else { return }
            // Kept a knob's radius inside the canvas, which clips, so the knob stays whole at the start and the end.
            let px = min(size.width - 5, max(5, CGFloat(min(position, span) / span) * size.width))
            let color: Color = state == .recording ? Theme.failed : playing ? honey : Theme.ink
            context.fill(Path(roundedRect: CGRect(x: px - 1, y: 0, width: 2, height: size.height), cornerRadius: 1), with: .color(color))
            if state != .recording {
                context.fill(Path(ellipseIn: CGRect(x: px - 5, y: 0, width: 10, height: 10)), with: .color(color))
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
