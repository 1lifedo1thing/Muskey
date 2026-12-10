import os
import SwiftUI
import UIKit

/// How the waveform draws its columns, in the Metal shader `waveBars`. Only the default (phosphor: thin lines one pixel
/// apart) shows in a release build; mock launches and debug builds can pick another
/// with `--wave-style=phosphor|matrix|segments`.
enum WaveStyle: Float {
    case phosphor = 0, matrix = 1, segments = 2

    static let current: WaveStyle = {
        let arguments = ProcessInfo.processInfo.arguments
        guard testable, let name = arguments.first(where: { $0.hasPrefix("--wave-style=") })?.dropFirst(13)
        else { return .phosphor }
        return switch name {
        case "segments": .segments
        case "matrix": .matrix
        default: .phosphor
        }
    }()

    /// Test flags work in mock launches, and in debug builds so the styles can be compared on real songs.
    nonisolated static var testable: Bool {
        #if DEBUG
            true
        #else
            ProcessInfo.processInfo.arguments.contains("--mock")
        #endif
    }

    /// The distance between two columns, a whole number of pixels: hairlines for the phosphor, dots for the matrix.
    func pitch(scale: CGFloat) -> CGFloat {
        let points: CGFloat = switch self {
        case .phosphor: 1.34
        case .matrix: 2.34
        case .segments: 1.67
        }
        return max(2, (points * scale).rounded()) / scale
    }
}

/// Counts the frames that the waveform draws and logs them once a second, for `--wave-fps` in mock launches and
/// debug builds.
@MainActor
enum WaveFrames {
    private static let enabled = WaveStyle.testable && ProcessInfo.processInfo.arguments.contains("--wave-fps")
    private static let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Waveform")
    private static var frames = 0
    private static var since = Date()

    static func count(_ date: Date) {
        guard enabled else { return }
        frames += 1
        let elapsed = date.timeIntervalSince(since)
        guard elapsed >= 1 else { return }
        log.info("waveform \(frames) frames in \(String(format: "%.2f", elapsed)) s")
        frames = 0
        since = date
    }
}

/// The waveform's bars, its close-up and the fingers on it. The waveform takes the place of a seek bar: a tap or a
/// slide moves the song there when the finger lifts, a hold of 400 ms and then a slide makes a loop, the A and B tabs
/// move the loop's ends, and two fingers zoom in or out. A close-up follows the playhead, and holds still around a
/// loop that fits in it.
@MainActor @Observable
final class WaveModel {
    /// A row of the waveform: one instrument, or the instruments that play mixed together.
    struct Lane: Equatable {
        let stems: [Stem]
        let levels: [Float]
    }

    enum LoopEnd { case start, end }

    /// The whole song's bars.
    var levels: [Float] = []
    /// The instruments that still play, while others are turned off: one or two or three get a row each, and more
    /// share one row of their mix. Empty while the whole song shows.
    var lanes: [Lane] = []
    /// The rows that showed before the instruments changed, and when they changed: the new rows grow out of them
    /// over `laneChange` seconds instead of replacing them at once.
    @ObservationIgnored private var lastRows: (rows: [[Float]], at: Date)?
    /// True while the rows change, so the waveform draws every frame of it, even while the song is paused.
    private(set) var lanesChanging = false
    @ObservationIgnored private var laneSettle: Task<Void, Never>?
    /// The bars of each choice of instruments in the song, so turning one off and on again shows it at once.
    @ObservationIgnored private var laneCache: [String: [Float]] = [:]
    /// The columns of the last two sets of rows that were drawn. They stay the same from frame to frame until the rows,
    /// the width or the part of the song in view change, so a song that isn't zoomed works them out once instead of 30
    /// times a second. Two, for the old and the new rows while the instruments change.
    @ObservationIgnored private var columnCache: [(key: ColumnKey, grid: WaveformView.Columns)] = []

    private struct ColumnKey: Equatable {
        let rows: [[Float]]
        let width: CGFloat
        let from: TimeInterval
        let span: TimeInterval
        let duration: TimeInterval
        let pitch: CGFloat
    }

    func columns(_ rows: [[Float]], width: CGFloat, range: (from: TimeInterval, span: TimeInterval), duration: TimeInterval,
                 pitch: CGFloat) -> WaveformView.Columns {
        // Arrays that share their storage compare at once, and the rows are the stored arrays themselves.
        let key = ColumnKey(rows: rows, width: width, from: range.from, span: range.span, duration: duration, pitch: pitch)
        if let hit = columnCache.first(where: { $0.key == key }) { return hit.grid }
        let grid = WaveformView.columnLevels(rows, width: width, range: range, duration: duration, pitch: pitch)
        columnCache = [(key, grid)] + columnCache.prefix(1)
        return grid
    }
    static let laneChange = 0.3
    /// How many times the waveform is magnified, 1 for the whole song.
    private(set) var zoom: Double = 1
    @ObservationIgnored private var zoomAnimation: (from: Double, at: Date)?
    /// Where a sliding finger shows the song, until it lifts and the song moves there.
    var scrub: TimeInterval?
    /// The part that a held finger covers, before it lifts and becomes the loop.
    var selection: (from: CGFloat, to: CGFloat)?
    /// A loop started with the Loop button, which has no end yet.
    var loopStart: TimeInterval?
    /// The end that a finger moves.
    var movingEnd: LoopEnd?
    /// Where the close-up stays while a finger works on the waveform, so the bars don't slide under it.
    @ObservationIgnored private var frozenFrom: TimeInterval?
    @ObservationIgnored private var released: (from: TimeInterval, at: Date)?
    /// The zoom came from a loop made here, and clearing the loop shows the whole song again.
    @ObservationIgnored private var autoZoomed = false

    @ObservationIgnored weak var player: Player?
    /// Width of the waveform in points, and the height of its bars.
    @ObservationIgnored var width: CGFloat = 1
    @ObservationIgnored var height: CGFloat = 64

    static let shortestView = 2.0
    static let holdToLoop = 0.4

    // MARK: Data

    /// Bins of the song and of each lane: about 60 ms each for a song of four minutes, so that a close-up still shows
    /// the beats.
    static let bins = 4000

    func load(player: Player) async {
        self.player = player
        reset()
        levels = await player.engine.waveform(bins: Self.bins)
    }

    /// The instruments that the waveform shows, in the order of the instruments row: those that still play while some
    /// are turned off. Nil shows the whole song: every instrument plays, none does, or the stems aren't separated.
    static func shownStems(of player: Player) -> [Stem]? {
        guard player.stemsState == .ready else { return nil }
        let playing = Stem.displayOrder.filter { (player.volumes[$0] ?? 1) > 0.01 }
        return playing.isEmpty || playing.count == Stem.allCases.count ? nil : playing
    }

    func loadLanes(player: Player) async {
        self.player = player
        guard let stems = Self.shownStems(of: player), let song = player.song?.id else { return show([]) }
        let groups = stems.count <= 3 ? stems.map { [$0] } : [stems]
        var next: [Lane] = []
        for group in groups {
            let key = "\(song) \(group.map(\.name).joined(separator: ","))"
            let levels: [Float]
            if let cached = laneCache[key] {
                levels = cached
            } else {
                levels = await player.engine.waveform(of: group, bins: Self.bins)
                if !levels.isEmpty { laneCache[key] = levels }
            }
            next.append(Lane(stems: group, levels: levels))
        }
        // Another choice came while the bars were read, and loads its own.
        guard !Task.isCancelled, Self.shownStems(of: player) == stems, player.song?.id == song else { return }
        show(next)
    }

    /// The rows that the shader draws: the lanes, or the whole song.
    var rows: [[Float]] { lanes.isEmpty ? [levels] : lanes.map(\.levels) }

    private func show(_ next: [Lane]) {
        guard next != lanes else { return }
        lastRows = (rows, .now)
        lanesChanging = true
        // The names and the height of the rows change with the bars.
        withAnimation(.easeInOut(duration: 0.25)) { lanes = next }
        laneSettle?.cancel()
        laneSettle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.laneChange))
            guard !Task.isCancelled else { return }
            self?.lanesChanging = false
        }
    }

    /// The rows that showed before the instruments changed, and how far the new rows have grown out of them, from 0
    /// to 1. Nil once the change is over.
    func laneTransition(at date: Date) -> (rows: [[Float]], progress: Double)? {
        guard let lastRows else { return nil }
        let t = date.timeIntervalSince(lastRows.at) / Self.laneChange
        guard t < 1 else {
            self.lastRows = nil
            return nil
        }
        return (lastRows.rows, Self.easeInOut(max(0, t)))
    }

    func reset() {
        zoom = 1
        zoomAnimation = nil
        autoZoomed = false
        loopStart = nil
        scrub = nil
        selection = nil
        lanes = []
        lastRows = nil
        laneCache = [:]
    }

    // MARK: Range

    private static func easeOut(_ t: Double) -> Double { 1 - pow(1 - t, 3) }
    private static func easeInOut(_ t: Double) -> Double { t * t * (3 - 2 * t) }

    func currentZoom(at date: Date) -> Double {
        guard let animation = zoomAnimation else { return zoom }
        let t = date.timeIntervalSince(animation.at) / 0.3
        if t >= 1 { return zoom }
        // On a logarithmic scale, so that each doubling takes the same time.
        return exp(log(animation.from) + (log(zoom) - log(animation.from)) * Self.easeOut(t))
    }

    var animating: Bool {
        zoomAnimation.map { Date().timeIntervalSince($0.at) < 0.3 } ?? false
            || released.map { Date().timeIntervalSince($0.at) < 0.35 } ?? false
            || lanesChanging
    }

    func setZoom(_ value: Double, animated: Bool) {
        let duration = player?.duration ?? 0
        let next = min(max(1, duration / Self.shortestView), max(1, value))
        if animated, abs(next - zoom) > 0.01 { zoomAnimation = (currentZoom(at: .now), .now) }
        zoom = next
    }

    /// The part of the song that the waveform shows: its start and its length, in seconds.
    func viewRange(at date: Date, position: TimeInterval) -> (from: TimeInterval, span: TimeInterval) {
        let duration = player?.duration ?? 0
        let factor = currentZoom(at: date)
        guard factor > 1.001, duration > 0 else { return (0, max(duration, 0.001)) }
        let span = duration / factor
        var from: TimeInterval
        if let frozenFrom {
            from = frozenFrom
        } else {
            if let loop = player?.loop, loop.upperBound - loop.lowerBound <= span * 0.9 {
                from = (loop.lowerBound + loop.upperBound) / 2 - span / 2
            } else {
                from = position - span / 2
            }
            if let released {
                let t = date.timeIntervalSince(released.at) / 0.35
                if t >= 1 { self.released = nil } else { from = released.from + (from - released.from) * Self.easeOut(t) }
            }
        }
        return (min(max(0, from), duration - span), span)
    }

    var position: TimeInterval { player?.engine.currentTime ?? 0 }

    func time(at x: CGFloat) -> TimeInterval {
        let range = viewRange(at: .now, position: position)
        return min(player?.duration ?? 0, range.from + Double(min(1, max(0, x / max(1, width)))) * range.span)
    }

    func x(of time: TimeInterval) -> CGFloat {
        let range = viewRange(at: .now, position: position)
        return CGFloat((time - range.from) / range.span) * width
    }

    /// A loop of 2 seconds or more made here fills most of the waveform, since a loop that long was made on purpose.
    func zoomToLoop(_ loop: ClosedRange<TimeInterval>) {
        let duration = player?.duration ?? 0
        guard duration > 0, loop.upperBound - loop.lowerBound >= 2 else { return }
        let target = duration / ((loop.upperBound - loop.lowerBound) / 0.8)
        guard target >= 1.25 else { return }
        autoZoomed = true
        setZoom(target, animated: true)
    }

    // MARK: Loop button

    /// Starts the loop where the song is, ends it, then clears it.
    func pressLoop(player: Player) {
        self.player = player
        let position = player.engine.currentTime
        if let start = loopStart {
            let loop = start ... max(position, start + 0.25)
            loopStart = nil
            player.setLoop(loop)
            zoomToLoop(loop)
        } else if player.loop != nil {
            player.setLoop(nil)
            if autoZoomed {
                autoZoomed = false
                setZoom(1, animated: true)
            }
        } else {
            loopStart = position
        }
    }

    // MARK: Fingers

    private struct Gesture {
        enum Mode { case tap, scrub, select, end, strip }
        let id: ObjectIdentifier
        let x: CGFloat
        var mode: Mode
        var end: LoopEnd?
        var moved = false
        var hold: Task<Void, Never>?
    }

    @ObservationIgnored private var fingers: [ObjectIdentifier: CGPoint] = [:]
    @ObservationIgnored private var gesture: Gesture?
    @ObservationIgnored private var pinch: (distance: CGFloat, zoom: Double)?

    private var fingerDistance: CGFloat {
        let points = Array(fingers.values)
        guard points.count >= 2 else { return 24 }
        return max(24, hypot(points[0].x - points[1].x, points[0].y - points[1].y))
    }

    /// Which end of the loop a touch at `x` grabs: the A tab ends at its line and the B tab starts at its line, each
    /// on a strip as wide as a finger, so a short loop still shows both.
    private func end(at x: CGFloat) -> LoopEnd? {
        guard let loop = player?.loop else { return nil }
        let a = self.x(of: loop.lowerBound), b = self.x(of: loop.upperBound)
        if x >= b - 6, x <= b + 38 { return .end }
        if x >= a - 38, x <= a + 6 { return .start }
        return nil
    }

    /// The moment of the song under `x` on the strip of the whole song.
    private func stripTime(at x: CGFloat) -> TimeInterval {
        (player?.duration ?? 0) * Double(min(1, max(0, x / max(1, width))))
    }

    func fingerDown(_ id: ObjectIdentifier, at point: CGPoint, onStrip: Bool) {
        guard let player, player.duration > 0 else { return }
        fingers[id] = point
        if fingers.count == 2 {
            gesture?.hold?.cancel()
            gesture = nil
            scrub = nil
            selection = nil
            frozenFrom = nil
            released = nil
            zoomAnimation = nil
            pinch = (fingerDistance, zoom)
            return
        }
        guard fingers.count == 1, pinch == nil else { return }
        if onStrip, zoom > 1.001 {
            gesture = Gesture(id: id, x: point.x, mode: .strip)
            scrub = stripTime(at: point.x)
            return
        }
        let grabbed = end(at: point.x)
        if zoom > 1.001 { frozenFrom = viewRange(at: .now, position: position).from }
        var next = Gesture(id: id, x: point.x, mode: grabbed == nil ? .tap : .end, end: grabbed)
        if grabbed == nil {
            next.hold = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.holdToLoop))
                guard let self, !Task.isCancelled, self.gesture?.id == id, self.gesture?.mode == .tap else { return }
                self.gesture?.mode = .select
                self.selection = (point.x, point.x)
                Haptics.tap()
            }
        } else {
            movingEnd = grabbed
            Haptics.tick()
        }
        gesture = next
    }

    func fingerMoved(_ id: ObjectIdentifier, to point: CGPoint) {
        guard fingers[id] != nil else { return }
        fingers[id] = point
        if let pinch {
            guard fingers.count >= 2 else { return }
            autoZoomed = false
            setZoom(pinch.zoom * fingerDistance / pinch.distance, animated: false)
            return
        }
        guard var current = gesture, current.id == id else { return }
        if current.mode == .strip {
            scrub = stripTime(at: point.x)
            return
        }
        if !current.moved, abs(point.x - current.x) < 6 { return }
        current.moved = true
        switch current.mode {
        case .end:
            if let which = current.end { moveEnd(which, to: time(at: point.x)) }
        case .tap:
            current.hold?.cancel()
            current.mode = .scrub
            scrub = time(at: point.x)
        case .select:
            selection = (current.x, point.x)
        case .scrub:
            scrub = time(at: point.x)
        case .strip:
            break
        }
        gesture = current
    }

    func fingerUp(_ id: ObjectIdentifier, at point: CGPoint, cancelled: Bool) {
        guard fingers.removeValue(forKey: id) != nil else { return }
        if pinch != nil {
            if fingers.count < 2 {
                pinch = nil
                // A pinch that barely zoomed shows the whole song.
                if zoom < 1.1 { setZoom(1, animated: true) }
            }
            return
        }
        guard let current = gesture, current.id == id else { return }
        gesture = nil
        current.hold?.cancel()
        if let frozenFrom {
            released = (frozenFrom, .now)
            self.frozenFrom = nil
        }
        scrub = nil
        selection = nil
        movingEnd = nil
        guard !cancelled, let player else { return }
        switch current.mode {
        case .end:
            if current.moved, let which = current.end {
                moveEnd(which, to: time(at: point.x))
                Haptics.tick()
            }
        case .select:
            let a = time(at: min(current.x, point.x)), b = time(at: max(current.x, point.x))
            guard b - a >= 0.25 else { return }
            loopStart = nil
            player.setLoop(a ... b)
            zoomToLoop(a ... b)
            Haptics.flip()
        case .strip:
            player.seek(to: stripTime(at: point.x))
        case .tap, .scrub:
            player.seek(to: time(at: point.x))
        }
    }

    /// Moves an end, keeping a quarter of a second between the two, and snaps it with a tick on every bar it crosses.
    private func moveEnd(_ which: LoopEnd, to time: TimeInterval) {
        guard let player, let loop = player.loop else { return }
        let duration = player.duration
        let next: ClosedRange<TimeInterval> = switch which {
        case .start: max(0, min(time, loop.upperBound - 0.25)) ... loop.upperBound
        case .end: loop.lowerBound ... min(duration, max(time, loop.lowerBound + 0.25))
        }
        let bar = viewRange(at: .now, position: position).span / Double(max(1, Int(width / 3)))
        let before = which == .start ? loop.lowerBound : loop.upperBound
        let after = which == .start ? next.lowerBound : next.upperBound
        if Int(before / bar) != Int(after / bar) { Haptics.tick() }
        player.setLoop(next)
    }
}

/// The waveform as columns drawn by a Metal shader: the part played in ink and the rest faded, the loop in honey,
/// a loop without an end yet marked from its start to the playhead, and the glow that the playhead leaves behind it.
/// Over it sit the playhead, the loop's A and B tabs and, while zoomed, the strip of the whole song under it.
struct WaveformView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The songs face covers the player: the waveform stops redrawing until it shows again.
    @Environment(\.pageCovered) private var covered
    @Environment(\.self) private var environment
    /// The dock that a wide window keeps open leaves the waveform its closed height, for the record above it.
    @Environment(\.padPlayer) private var pad
    let wave: WaveModel
    /// A thin strip, under the full screen lyrics.
    var compact = false

    var body: some View {
        let player = model.player
        let rows = max(1, wave.lanes.count)
        // In the open dock the waveform keeps its tallest height: rows that came and went with the instruments moved
        // the Tempo and Instruments rows above it, and the next tap on an instrument landed beside it.
        let height: CGFloat = compact ? 26 : (model.dockOpen && pad?.pinsDock != true) || rows >= 3 ? 124 : rows == 2 ? 96 : 64
        let touched = wave.scrub != nil || wave.selection != nil || wave.movingEnd != nil || wave.animating
        let moving = (player.isPlaying && !covered) || touched
        // The glow behind the playhead pulses with the song's beats, which needs about 30 frames a second while the
        // song plays. With Reduce Motion the whole song moves the playhead about two points a second, so a few frames
        // a second are enough. Zoomed in, or under a finger, every frame counts.
        let smooth = touched || wave.zoom > 1.001
        let interval: Double? = smooth ? nil : reduceMotion ? 1 / 12 : 1 / 30
        TimelineView(.animation(minimumInterval: interval, paused: !moving)) { context in
            let position = wave.scrub ?? player.engine.currentTime
            let range = wave.viewRange(at: context.date, position: position)
            let zoomed = range.span < player.duration - 0.01
            let _ = WaveFrames.count(context.date)
            VStack(spacing: 7) {
                GeometryReader { box in
                    let width = box.size.width
                    let xOf = { (t: TimeInterval) in CGFloat((t - range.from) / range.span) * width }
                    ZStack(alignment: .topLeading) {
                        columns(size: box.size, range: range, position: position, player: player, date: context.date)
                        if let start = wave.loopStart, player.loop == nil {
                            LoopTab(end: .start, x: xOf(start), width: width, height: box.size.height, selected: false)
                        }
                        if let selection = wave.selection {
                            let a = min(selection.from, selection.to), b = max(selection.from, selection.to)
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Theme.honeyTint)
                                .strokeBorder(Color(Theme.honey), lineWidth: 1.5)
                                .frame(width: max(2, b - a), height: box.size.height)
                                .offset(x: a)
                        }
                        laneNames(height: box.size.height)
                        let head = xOf(min(position, player.duration))
                        if head >= -1, head <= width + 1 {
                            Capsule()
                                .fill(Theme.ink)
                                .frame(width: 2, height: box.size.height + 6)
                                .offset(x: head - 1, y: -3)
                        }
                        if let loop = player.loop {
                            LoopTab(end: .start, x: xOf(loop.lowerBound), width: width, height: box.size.height,
                                    selected: wave.movingEnd == .start)
                            LoopTab(end: .end, x: xOf(loop.upperBound), width: width, height: box.size.height,
                                    selected: wave.movingEnd == .end)
                        }
                    }
                    .onAppear { wave.width = width }
                    .onChange(of: width) { wave.width = width }
                }
                .frame(height: height)
                // Drawn only while zoomed: hidden by its opacity, the strip still drew every column 30 times a second.
                Group {
                    if zoomed {
                        ZoomStrip(range: range, position: position, levels: wave.levels, pending: wave.loopStart, player: player)
                    } else {
                        Color.clear
                    }
                }
                .frame(height: 10)
            }
        }
        .overlay {
            WaveTouch(wave: wave, waveHeight: height)
                .padding(.top, -20)
        }
        .animation(.easeInOut(duration: 0.25), value: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position")
        .accessibilityValue(accessibilityValue)
        .accessibilityIdentifier("waveform")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: player.skip(5)
            case .decrement: player.skip(-5)
            @unknown default: break
            }
        }
    }

    private var accessibilityValue: String {
        let player = model.player
        var value = "\(timeText(player.time)) of \(timeText(player.duration))"
        if let loop = player.loop {
            value += ", loop \(timeText(loop.lowerBound)) to \(timeText(loop.upperBound))"
        } else if let start = wave.loopStart {
            value += ", loop from \(timeText(start))"
        }
        if wave.zoom > 1.05 { value += ", \(String(format: "%.0f", wave.zoom))x" }
        let names = wave.lanes.flatMap(\.stems).map(\.name)
        if let last = names.last {
            value += ", showing " + (names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last)
        }
        return value
    }

    /// Each instrument's name on its row. The mix of more than three instruments has no name: the instruments row
    /// under it shows which ones play.
    @ViewBuilder
    private func laneNames(height: CGFloat) -> some View {
        let lanes = wave.lanes
        if !lanes.isEmpty {
            let rowHeight = (height - CGFloat(lanes.count - 1) * 4) / CGFloat(lanes.count)
            ForEach(Array(lanes.enumerated()), id: \.element.stems) { index, lane in
                if lane.stems.count == 1 {
                    LanePill(stem: lane.stems[0])
                        .offset(x: 4, y: CGFloat(index) * (rowHeight + 4) + 2)
                }
            }
        }
    }

    /// The columns, through the shader in Waveform.metal.
    private func columns(size: CGSize, range: (from: TimeInterval, span: TimeInterval), position: TimeInterval,
                         player: Player, date: Date) -> some View {
        let style = WaveStyle.current
        let pitch = style.pitch(scale: scale)
        let duration = player.duration
        let rows = wave.rows
        var grid = wave.columns(rows, width: size.width, range: range, duration: duration, pitch: pitch)
        // Right after the instruments change, the new bars grow out of the old ones: with as many rows as before, each
        // column glides to its new height; with more or fewer rows, the old rows fade out under the new ones.
        var fading: (levels: [Float], rows: Int, opacity: Double)?
        if let change = wave.laneTransition(at: date) {
            let old = wave.columns(change.rows, width: size.width, range: range, duration: duration, pitch: pitch)
            if change.rows.count == rows.count, old.levels.count == grid.levels.count {
                let t = Float(change.progress)
                grid.levels = zip(old.levels, grid.levels).map { a, b in a < 0 || b < 0 ? b : a + (b - a) * t }
            } else {
                fading = (old.levels, change.rows.count, 1 - change.progress)
            }
        }
        let xOf = { (t: TimeInterval) in Float((t - range.from) / max(0.001, range.span) * size.width) }
        let head: Float = duration > 0 ? xOf(min(position, duration)) : -1000
        var marks = SIMD4<Float>(head, 0, 0, 0)
        if let loop = player.loop {
            marks = SIMD4(head, xOf(loop.lowerBound), xOf(loop.upperBound), 1)
        } else if let start = wave.loopStart {
            // The loop has a start and no end yet: it covers what the playhead went through since.
            marks = SIMD4(head, xOf(min(start, position)), xOf(max(start, position)), 2)
        }
        // The light around the playhead and the columns next to it move with the sound that is heard, read once a frame
        // from the engine's meter of its output.
        let moves = player.isPlaying && !reduceMotion
        let meter = moves ? player.engine.outputMeter : .silent
        let motion = SIMD4<Float>(meter.level, meter.pulse, moves ? 1 : 0, scheme == .dark ? 1 : 0)
        func bars(_ levels: [Float], rows: Int) -> some View {
            let shader = ShaderLibrary.waveBars(
                .float2(size.width, size.height),
                .floatArray(levels),
                .float4(Float(grid.columns), Float(rows), Float(pitch), Float(grid.offset)),
                .float4(marks.x, marks.y, marks.z, marks.w),
                .float4(motion.x, motion.y, motion.z, motion.w),
                .float(style.rawValue),
                .float(scale),
                .color(Color(Theme.ink.resolve(in: environment))),
                .color(Color(Theme.muted.resolve(in: environment))),
                .color(Color(Theme.honey))
            )
            return Rectangle()
                .fill(.white)
                .colorEffect(shader)
        }
        // The stack around it is taller than the waveform, by the loop's tabs, so the frame is set here.
        return ZStack {
            if let fading {
                bars(fading.levels, rows: fading.rows)
                    .opacity(fading.opacity)
            }
            bars(grid.levels, rows: rows.count)
                .opacity(1 - (fading?.opacity ?? 0))
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }

    /// The level of each column, row after row, for columns `pitch` points apart that each stand for the same moment
    /// of the song while a close-up slides: the first column starts at a multiple of a column's length of time, at
    /// `offset` points from the left edge. Columns past the end of the song are −1.
    typealias Columns = (levels: [Float], columns: Int, offset: CGFloat)

    static func columnLevels(_ rows: [[Float]], width: CGFloat, range: (from: TimeInterval, span: TimeInterval),
                             duration: TimeInterval, pitch: CGFloat) -> Columns {
        guard width > 0, duration > 0, range.span > 0 else { return ([-1], 1, 0) }
        let columns = Int(width / pitch) + 2
        let slot = range.span * Double(pitch / width)
        let first = (range.from / slot).rounded(.down)
        let offset = CGFloat((first * slot - range.from) / range.span) * width
        var levels: [Float] = []
        levels.reserveCapacity(columns * rows.count)
        for row in rows {
            for k in 0 ..< columns {
                let start = (first + Double(k)) * slot
                levels.append(start >= duration || start < 0 ? -1 : level(row, from: start / duration, to: (start + slot) / duration))
            }
        }
        return (levels, columns, offset)
    }

    /// The loudest bin between two shares of the song.
    static func level(_ levels: [Float], from a: Double, to b: Double) -> Float {
        guard !levels.isEmpty else { return 0 }
        let n = levels.count
        let from = min(n - 1, max(0, Int(a * Double(n))))
        let to = min(n, max(from + 1, Int(b * Double(n))))
        var loudest: Float = 0
        for i in from ..< to { loudest = max(loudest, levels[i]) }
        return loudest
    }
}

/// An end of the loop: a line through the waveform with a tab above it. The A tab ends at its line and the B tab
/// starts at its line; at an edge of the waveform the tab goes to the inner side, where the screen has room for it.
private struct LoopTab: View {
    let end: WaveModel.LoopEnd
    let x: CGFloat
    let width: CGFloat
    let height: CGFloat
    let selected: Bool

    var body: some View {
        let flipped = end == .start ? x < 24 : x > width - 24
        let tabOnRight = (end == .end) != flipped
        let tabWidth: CGFloat = selected ? 28 : 22, tabHeight: CGFloat = selected ? 20 : 18
        if x >= -2, x <= width + 2 {
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Color(Theme.honey))
                    .frame(width: selected ? 3 : 2, height: height + 3 + tabHeight)
                    .offset(x: -(selected ? 1.5 : 1))
                Text(end == .start ? "A" : "B")
                    .font(Theme.font(11, .heavy))
                    .foregroundStyle(Color(Theme.honeyInk))
                    .frame(width: tabWidth, height: tabHeight)
                    .background(Color(Theme.honey), in: UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: tabOnRight ? 0 : 6,
                                                                       bottomTrailingRadius: tabOnRight ? 6 : 0, topTrailingRadius: 6))
                    .shadow(color: selected ? Theme.honeyTint : .clear, radius: 3)
                    .offset(x: tabOnRight ? 0 : -tabWidth)
                    .accessibilityLabel(end == .start ? "Loop start" : "Loop end")
            }
            .offset(x: x, y: -tabHeight - 1)
            .allowsHitTesting(false)
        }
    }
}

/// An instrument's name at the top of its waveform, tinted like its circle.
private struct LanePill: View {
    let stem: Stem
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        // Vocals and Other share a hue and differ in chroma, so the pill keeps the instrument's chroma.
        let chroma = stem.tone.dark.c / 0.13
        Text(stem.name)
            .font(Theme.font(10, .bold))
            .foregroundStyle(Color(dark ? Theme.oklch(0.92, 0.07 * chroma, stem.hue) : Theme.oklch(0.42, 0.11 * chroma, stem.hue)))
            .padding(.horizontal, 6)
            .frame(height: 15)
            .background(Color(dark ? Theme.oklch(0.42, 0.085 * chroma, stem.hue, 0.62) : Theme.oklch(0.9, 0.07 * chroma, stem.hue, 0.62)), in: .capsule)
            .background(.ultraThinMaterial, in: .capsule)
            .allowsHitTesting(false)
    }
}

/// While the waveform is zoomed, the strip under it shows the whole song with a box around the close-up, the part
/// played in honey. A tap or a slide on it moves the song over its whole length.
private struct ZoomStrip: View {
    let range: (from: TimeInterval, span: TimeInterval)
    let position: TimeInterval
    let levels: [Float]
    /// The start of a loop that has no end yet.
    let pending: TimeInterval?
    let player: Player

    var body: some View {
        Canvas { context, size in
            let duration = player.duration
            guard duration > 0 else { return }
            let count = max(1, Int(size.width / 2))
            let loop = player.loop ?? pending.map { min($0, position) ... max($0, position) }
            for k in 0 ..< count {
                let a = Double(k) / Double(count), b = Double(k + 1) / Double(count)
                let level = WaveformView.level(levels, from: a, to: b)
                let bar = max(1, CGFloat(level) * size.height)
                let played = a * duration < position
                let inLoop = loop.map { a * duration >= $0.lowerBound && a * duration <= $0.upperBound } ?? false
                let color: Color = played || inLoop ? Color(Theme.honey) : Theme.muted.opacity(0.3)
                context.fill(Path(CGRect(x: CGFloat(k) * 2, y: (size.height - bar) / 2, width: 1.2, height: bar)), with: .color(color))
            }
            let x = CGFloat(range.from / duration) * size.width, w = CGFloat(range.span / duration) * size.width
            context.stroke(Path(roundedRect: CGRect(x: x, y: -3, width: w, height: size.height + 6), cornerRadius: 4),
                           with: .color(Theme.ink.opacity(0.7)), lineWidth: 1.25)
        }
        .allowsHitTesting(false)
    }
}

/// The fingers on the waveform and on the strip under it, in UIKit, which reports each finger of a pinch on its own
/// and every lift, so a pinch never leaves a finger counted.
private struct WaveTouch: UIViewRepresentable {
    let wave: WaveModel
    let waveHeight: CGFloat

    func makeUIView(context: Context) -> WaveTouchView {
        let view = WaveTouchView()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .clear
        view.wave = wave
        view.waveHeight = waveHeight
        return view
    }

    func updateUIView(_ view: WaveTouchView, context: Context) {
        view.wave = wave
        view.waveHeight = waveHeight
    }
}

final class WaveTouchView: UIView {
    weak var wave: WaveModel?
    var waveHeight: CGFloat = 64
    /// The tabs of the loop sit in the 20 points above the waveform.
    private let tabRoom: CGFloat = 20

    private func local(_ touch: UITouch) -> CGPoint {
        let point = touch.location(in: self)
        return CGPoint(x: point.x, y: point.y - tabRoom)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let point = local(touch)
            wave?.fingerDown(ObjectIdentifier(touch), at: point, onStrip: point.y > waveHeight + 3)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { wave?.fingerMoved(ObjectIdentifier(touch), to: local(touch)) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { wave?.fingerUp(ObjectIdentifier(touch), at: local(touch), cancelled: false) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { wave?.fingerUp(ObjectIdentifier(touch), at: local(touch), cancelled: true) }
    }
}
