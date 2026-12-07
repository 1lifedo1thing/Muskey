import SwiftUI
import UIKit

/// The waveform's bars, its close-up and the fingers on it. The waveform takes the place of a seek bar: a tap or a
/// slide moves the song there when the finger lifts, a hold of 400 ms and then a slide makes a loop, the A and B tabs
/// move the loop's ends, and two fingers zoom in or out. A close-up follows the playhead, and holds still around a
/// loop that fits in it.
@MainActor @Observable
final class WaveModel {
    struct Lane: Equatable {
        let stem: Stem
        let levels: [Float]
    }

    enum LoopEnd { case start, end }

    var levels: [Float] = []
    /// One waveform per instrument while some instruments are changed: up to three of those that play, the ones
    /// with the most sound.
    var lanes: [Lane] = []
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

    func load(player: Player) async {
        self.player = player
        reset()
        levels = await player.engine.waveform(bins: 1600)
    }

    func loadLanes(player: Player) async {
        self.player = player
        let changed = Stem.allCases.contains { abs((player.volumes[$0] ?? 1) - 1) > 0.001 }
        guard player.stemsState == .ready, changed else {
            if !lanes.isEmpty { withAnimation(.easeInOut(duration: 0.25)) { lanes = [] } }
            return
        }
        var found: [(stem: Stem, levels: [Float], energy: Float)] = []
        for stem in Stem.displayOrder where (player.volumes[stem] ?? 1) > 0.01 {
            let levels = await player.engine.waveform(of: stem, bins: 800)
            found.append((stem, levels, levels.reduce(0, +)))
        }
        let loudest = found.sorted { $0.energy > $1.energy }.prefix(3).map(\.stem)
        let next = found.filter { loudest.contains($0.stem) }.map { Lane(stem: $0.stem, levels: $0.levels) }
        if next != lanes { withAnimation(.easeInOut(duration: 0.25)) { lanes = next } }
    }

    func reset() {
        zoom = 1
        zoomAnimation = nil
        autoZoomed = false
        loopStart = nil
        scrub = nil
        selection = nil
        lanes = []
    }

    // MARK: Range

    private static func easeOut(_ t: Double) -> Double { 1 - pow(1 - t, 3) }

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

/// The waveform as bars, the part played in ink and the rest faded, the loop in honey, with the playhead, the loop's
/// A and B tabs and, while zoomed, the strip of the whole song under it.
struct WaveformView: View {
    @Environment(AppModel.self) private var model
    let wave: WaveModel

    var body: some View {
        let player = model.player
        let rows = max(1, wave.lanes.count)
        let height: CGFloat = rows >= 3 ? 124 : rows == 2 ? 96 : 64
        let touched = wave.scrub != nil || wave.selection != nil || wave.movingEnd != nil || wave.animating
        let moving = player.isPlaying || touched
        // The whole song moves the playhead about two points a second, so a few frames a second are enough and the
        // bars aren't drawn 60 times a second for nothing. Zoomed in, or under a finger, every frame counts.
        let smooth = touched || wave.zoom > 1.001
        TimelineView(.animation(minimumInterval: smooth ? nil : 1 / 12, paused: !moving)) { context in
            let position = wave.scrub ?? player.engine.currentTime
            let range = wave.viewRange(at: context.date, position: position)
            let zoomed = range.span < player.duration - 0.01
            VStack(spacing: 7) {
                GeometryReader { box in
                    let width = box.size.width
                    let xOf = { (t: TimeInterval) in CGFloat((t - range.from) / range.span) * width }
                    ZStack(alignment: .topLeading) {
                        Canvas { context, size in
                            drawBars(context, size: size, range: range, position: position, player: player)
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
                ZoomStrip(range: range, position: position, levels: wave.levels, player: player)
                    .frame(height: 10)
                    .opacity(zoomed ? 1 : 0)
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
        if let loop = player.loop { value += ", loop \(timeText(loop.lowerBound)) to \(timeText(loop.upperBound))" }
        if wave.zoom > 1.05 { value += ", \(String(format: "%.0f", wave.zoom))x" }
        return value
    }

    @ViewBuilder
    private func laneNames(height: CGFloat) -> some View {
        let lanes = wave.lanes
        if lanes.count > 1 || (lanes.count == 1) {
            let rowHeight = (height - CGFloat(lanes.count - 1) * 4) / CGFloat(lanes.count)
            ForEach(Array(lanes.enumerated()), id: \.element.stem) { index, lane in
                LanePill(stem: lane.stem)
                    .offset(x: 4, y: CGFloat(index) * (rowHeight + 4) + 2)
            }
        }
    }

    private func drawBars(_ context: GraphicsContext, size: CGSize, range: (from: TimeInterval, span: TimeInterval),
                          position: TimeInterval, player: Player) {
        let duration = player.duration
        guard duration > 0, size.width > 0 else { return }
        let count = max(1, Int(size.width / 3))
        let slot = range.span / Double(count)
        let played = Int((position / slot).rounded(.down))
        let first = Int((range.from / slot).rounded(.down)), last = Int(((range.from + range.span) / slot).rounded(.up))
        let loop = player.loop
        let xOf = { (t: TimeInterval) in CGFloat((t - range.from) / range.span) * size.width }
        if let loop {
            let a = max(0, xOf(loop.lowerBound)), b = min(size.width, xOf(loop.upperBound))
            if b > a { context.fill(Path(CGRect(x: a, y: 0, width: b - a, height: size.height)), with: .color(Color(Theme.honey).opacity(0.16))) }
        }
        let rows: [[Float]] = wave.lanes.isEmpty ? [wave.levels] : wave.lanes.map(\.levels)
        let gap: CGFloat = rows.count > 1 ? 4 : 0
        let rowHeight = (size.height - gap * CGFloat(rows.count - 1)) / CGFloat(rows.count)
        let ink = Theme.ink, muted = Theme.muted, honey = Color(Theme.honey)
        for (index, levels) in rows.enumerated() {
            let top = CGFloat(index) * (rowHeight + gap)
            for k in first ..< max(first, last) {
                let start = Double(k) * slot
                if start >= duration { break }
                let level = Self.level(levels, from: start / duration, to: (start + slot) / duration)
                let bar = level > 0.001 ? max(2, CGFloat(level) * rowHeight) : 0
                let middle = start + slot / 2
                let inLoop = loop.map { middle >= $0.lowerBound && middle <= $0.upperBound } ?? false
                let shown = bar > 0 ? bar : 1.5
                let color: Color = inLoop ? honey : k < played ? ink : muted
                let alpha: Double = bar == 0 ? 0.18 : inLoop ? (k < played ? 1 : 0.6) : k < played ? 0.85 : loop != nil ? 0.18 : 0.3
                let rect = CGRect(x: ((start - range.from) / range.span) * size.width, y: top + (rowHeight - shown) / 2, width: 2, height: shown)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(color.opacity(alpha)))
            }
        }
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
        Text(stem.name)
            .font(Theme.font(10, .bold))
            .foregroundStyle(Color(dark ? Theme.oklch(0.92, 0.07, stem.hue) : Theme.oklch(0.42, 0.11, stem.hue)))
            .padding(.horizontal, 6)
            .frame(height: 15)
            .background(Color(dark ? Theme.oklch(0.42, 0.085, stem.hue, 0.62) : Theme.oklch(0.9, 0.07, stem.hue, 0.62)), in: .capsule)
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
    let player: Player

    var body: some View {
        Canvas { context, size in
            let duration = player.duration
            guard duration > 0 else { return }
            let count = max(1, Int(size.width / 2))
            for k in 0 ..< count {
                let a = Double(k) / Double(count), b = Double(k + 1) / Double(count)
                let level = WaveformView.level(levels, from: a, to: b)
                let bar = max(1, CGFloat(level) * size.height)
                let played = a * duration < position
                let inLoop = player.loop.map { a * duration >= $0.lowerBound && a * duration <= $0.upperBound } ?? false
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
