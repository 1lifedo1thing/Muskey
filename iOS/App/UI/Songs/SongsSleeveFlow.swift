import CoreImage
import QuartzCore
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

// MARK: Motion

/// How the sleeves of the flow move, in albums from the first one: the finger's travel turned into albums with a gain
/// that rises with its speed, the momentum after a flick, which always ends on a sleeve, the soft detent that keeps
/// the nearest sleeve in front while the finger rests, and the rubber band at both ends.
struct SleeveFlowMotion {
    enum Mode { case idle, drag, decay, spring }

    /// Points of slow travel for each album.
    static let pointsPerAlbum: Double = 32
    /// Finger speeds, in points a second, where the gain starts to rise and where it reaches its top.
    static let slowSpeed: Double = 280
    static let fastSpeed: Double = 2000
    /// Seconds that the finger's speed is smoothed over, so the gain doesn't jitter from one event to the next.
    static let speedSmoothing: Double = 0.045
    /// The share of the screen's length that one fast swipe needs to cross every album, whatever their number.
    static let reach: Double = 0.6
    /// The time constant of the momentum after a flick, in seconds.
    static let momentum: Double = 0.48
    /// How strongly the nearest sleeve holds the front while the finger rests, from 0 to 1.
    static let detent: Double = 0.5

    private(set) var count: Int
    /// The length of the screen along the flick, which sets the top gain.
    var screenLength: Double = 844

    private(set) var pos: Double = 0
    private(set) var vel: Double = 0
    private(set) var mode: Mode = .idle
    private(set) var target: Double = 0
    /// The finger's speed in points a second, smoothed, and the gain that it gives.
    private(set) var speed: Double = 0
    private(set) var gain: Double = 1
    private var tau = Self.momentum
    private var omega: Double = 13
    private var bounded = false
    private var raw: Double = 0
    private var lastTime: Double = 0
    private var pending: Double = 0
    private var samples: [(time: Double, pos: Double)] = []

    init(count: Int) {
        self.count = count
    }

    var front: Int { count == 0 ? 0 : min(max(Int(pos.rounded()), 0), count - 1) }
    var moving: Bool { mode == .decay || mode == .spring }
    var topGain: Double { Self.topGain(count: count, screenLength: screenLength) }
    private var last: Double { Double(max(count - 1, 0)) }

    /// The gain at the top of the curve: enough for a fast swipe over `reach` of the screen to cross every album.
    static func topGain(count: Int, screenLength: Double) -> Double {
        max(1, Double(count) * pointsPerAlbum / (reach * max(screenLength, 1)))
    }

    /// One album per `pointsPerAlbum` below `slowSpeed`, `top` from `fastSpeed` on, and an eased curve between them
    /// that stays low for medium speeds, like pointer acceleration.
    static func gain(speed: Double, top: Double) -> Double {
        let s = min(max((speed - slowSpeed) / (fastSpeed - slowSpeed), 0), 1)
        let eased = s * s * (3 - 2 * s)
        return 1 + (max(top, 1) - 1) * pow(eased, 1.5)
    }

    // The detent bends the finger's position toward whole albums, and the rubber band past the ends gives less and
    // less. Each has its inverse, so a drag picks up from wherever the flow stands.
    static func shape(_ x: Double) -> Double {
        let whole = floor(x), f = x - whole
        return whole + f - detent * sin(2 * .pi * f) / (2 * .pi)
    }

    static func unshape(_ y: Double) -> Double {
        var x = y
        for _ in 0 ..< 5 {
            let f = x - floor(x)
            x -= (shape(x) - y) / (1 - detent * cos(2 * .pi * f))
        }
        return x
    }

    static func rub(_ x: Double) -> Double { x / (1 + x * 1.8) }
    static func unrub(_ y: Double) -> Double { y / max(0.05, 1 - y * 1.8) }

    private func fromRaw(_ r: Double) -> Double {
        if r < 0 { return -Self.rub(-r) }
        if r > last { return last + Self.rub(r - last) }
        return Self.shape(r)
    }

    private func toRaw(_ p: Double) -> Double {
        if p < 0 { return -Self.unrub(-p) }
        if p > last { return last + Self.unrub(p - last) }
        return Self.unshape(p)
    }

    /// A new number of albums. The flow stays where it is, or at the last album when it stood further.
    mutating func setCount(_ n: Int) {
        count = max(n, 0)
        guard count > 0 else {
            pos = 0; target = 0; vel = 0; mode = .idle
            return
        }
        if target > last { target = last }
        if mode == .idle || pos > last + 0.6 { pos = min(pos, last); target = pos.rounded(); vel = 0; mode = .idle }
    }

    /// The finger touches the flow, which stops under it. Returns whether it caught the flow while it still moved.
    mutating func touchDown(at time: Double) -> Bool {
        guard count > 0 else { return false }
        let caught = moving && abs(vel) > 0.8
        raw = toRaw(pos)
        mode = .drag
        vel = 0
        speed = 0
        gain = 1
        pending = 0
        lastTime = time
        samples = [(time, pos)]
        return caught
    }

    /// The pan starts once the finger has moved `travel` points since it touched down. That distance isn't applied,
    /// so the flow doesn't jump, but it counts for the finger's speed, so a fast flick has its gain from the start.
    mutating func start(after travel: Double, at time: Double) {
        guard mode == .drag else { return }
        let dt = time - lastTime
        guard dt > 0.001 else { return }
        speed = abs(travel) / dt
        lastTime = time
    }

    /// The finger moved `travel` points along the flow at `time`, positive toward the last album.
    mutating func drag(_ travel: Double, at time: Double) {
        guard mode == .drag, count > 0 else { return }
        // Distance over time since the last event, smoothed. Events less than a millisecond apart count with the next.
        let dt = time - lastTime
        pending += abs(travel)
        if dt > 0.001 {
            speed += (pending / dt - speed) * (1 - exp(-dt / Self.speedSmoothing))
            pending = 0
            lastTime = time
        }
        gain = Self.gain(speed: speed, top: topGain)
        raw += travel * gain / Self.pointsPerAlbum
        pos = fromRaw(raw)
        samples.append((time, pos))
        while samples.count > 2, time - samples[0].time > 0.1 {
            samples.removeFirst()
        }
    }

    /// The finger lifts at `time`. A flick carries on with the speed that the gain gave it, in albums.
    mutating func release(at time: Double) {
        var v = 0.0
        if samples.count >= 2, let end = samples.last, time - end.time < 0.07 {
            let dt = end.time - samples[0].time
            if dt > 0.008 { v = (end.pos - samples[0].pos) / dt }
        }
        release(velocity: v)
    }

    mutating func release(velocity v: Double) {
        guard count > 0 else {
            mode = .idle
            return
        }
        let limit = 70 * topGain
        let v = min(max(v, -limit), limit)
        if pos < 0 || pos > last {
            target = pos < 0 ? 0 : last
            vel = v * 0.4
            omega = 12
            mode = .spring
            return
        }
        if abs(v) < 1 {
            target = pos.rounded()
            vel = v
            omega = 13
            mode = .spring
            return
        }
        let end = pos + v * Self.momentum
        if end < -0.45 || end > last + 0.45 {
            target = end
            tau = Self.momentum
            bounded = true
            vel = v
            mode = .decay
            return
        }
        bounded = false
        target = min(max(end.rounded(), 0), last)
        let t = (target - pos) / v
        vel = v
        if t < 0.08 {
            omega = 13
            mode = .spring
        } else {
            tau = min(t, 1)
            mode = .decay
        }
    }

    /// Moves on by `dt` seconds. Returns whether the flow still moves.
    @discardableResult
    mutating func step(_ dt: Double) -> Bool {
        switch mode {
        case .decay:
            let rem = (target - pos) * exp(-dt / tau)
            pos = target - rem
            vel = rem / tau
            if bounded, pos < 0 || pos > last {
                // A fast flick can pass an end by several sleeves in one frame, so it stops at the rubber band.
                pos = pos < 0 ? -Self.rub(-pos) : last + Self.rub(pos - last)
                target = pos < 0 ? 0 : last
                vel = min(max(vel, -6), 6)
                omega = 11
                mode = .spring
            } else if !bounded, abs(rem) < 0.1 {
                omega = 13
                mode = .spring
            }
        case .spring:
            var left = dt
            while left > 0 {
                let h = min(left, 1.0 / 240)
                vel += (-omega * omega * (pos - target) - 2 * omega * vel) * h
                pos += vel * h
                left -= h
            }
            if abs(pos - target) < 5e-4, abs(vel) < 0.02 {
                pos = target
                vel = 0
                mode = .idle
            }
        case .idle, .drag:
            break
        }
        return moving
    }

    /// Springs to an album, as a tap on a sleeve that isn't in front does.
    mutating func goTo(_ index: Int, omega: Double = 10) {
        guard count > 0 else { return }
        target = Double(min(max(index, 0), count - 1))
        self.omega = omega
        mode = .spring
    }

    /// Stands at an album at once, for VoiceOver and Reduce Motion.
    mutating func jump(to index: Int) {
        guard count > 0 else { return }
        pos = Double(min(max(index, 0), count - 1))
        target = pos
        vel = 0
        mode = .idle
    }
}

// MARK: Geometry

/// Where each sleeve stands, as in the Spine riffle mockup: the front sleeve faces the eye, its first neighbours stand
/// almost edge-on 0.57 sleeves away and 0.32 sleeves deeper, and the rest stack 0.05 sleeves apart behind them. One
/// vanishing point at the centre of the flow lets the stacked sleeves show a strip of their covers.
struct SleeveFlowGeometry {
    /// The side of a sleeve.
    let side: CGFloat
    /// A column, or a row in landscape.
    let vertical: Bool

    /// Sleeves drawn on each side of the one in front.
    static let range = 10.0
    /// The record shows beside the front sleeve only.
    static let recordRange = 0.55

    struct Placement {
        var transform: CATransform3D
        var zIndex: Double
        var opacity: Double
        var shade: Double
    }

    /// The side of a sleeve for a flow of this size.
    static func side(for size: CGSize, vertical: Bool) -> CGFloat {
        let side = vertical ? min(size.width * 0.64, size.height * 0.42, 380) : min(size.height * 0.74, size.width * 0.3, 380)
        return max(40, side.rounded())
    }

    /// The sleeve `d` albums after the one in front, or before it for a negative `d`.
    func place(_ d: Double) -> Placement {
        let a = abs(d), f = min(max(d, -1), 1), s: Double = d < 0 ? -1 : 1
        let side = Double(side)
        let along = f * 0.57 * side + s * max(0, a - 1) * 0.05 * side
        let depth = -0.32 * side * min(a, 1)
        let tilt = 84 * f * .pi / 180
        let fade = a <= 8 ? 1 : a >= 10 ? 0 : 1 - (a - 8) / 2
        return Placement(transform: transform(along: along, depth: depth, tilt: tilt), zIndex: 1000 - (a * 10).rounded(),
                         opacity: fade, shade: min(a, 1) * 0.5 + max(0, a - 1) * 0.012)
    }

    /// The projection of a sleeve laid out at the centre of the flow, in its own coordinates: tilted about its centre,
    /// moved along the flow and into depth, then seen through a perspective whose vanishing point is the flow's centre.
    func transform(along: Double, depth: Double, tilt: Double) -> CATransform3D {
        let half = Double(side) / 2
        var m = CATransform3DMakeTranslation(-half, -half, 0)
        m = CATransform3DConcat(m, vertical ? CATransform3DMakeRotation(tilt, 1, 0, 0) : CATransform3DMakeRotation(-tilt, 0, 1, 0))
        m = CATransform3DConcat(m, vertical ? CATransform3DMakeTranslation(0, along, depth) : CATransform3DMakeTranslation(along, 0, depth))
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / (2.8 * Double(side))
        m = CATransform3DConcat(m, perspective)
        return CATransform3DConcat(m, CATransform3DMakeTranslation(half, half, 0))
    }

    /// Where a point of a sleeve shows, both in the sleeve's own coordinates.
    static func project(_ p: CGPoint, _ m: CATransform3D) -> CGPoint {
        let x = Double(p.x), y = Double(p.y)
        let w = x * m.m14 + y * m.m24 + m.m44
        return CGPoint(x: (x * m.m11 + y * m.m21 + m.m41) / w, y: (x * m.m12 + y * m.m22 + m.m42) / w)
    }

    /// Whether a point in the sleeve's own coordinates falls on the sleeve once projected. `width` reaches past the
    /// sleeve for the record of the front one.
    static func contains(_ point: CGPoint, _ m: CATransform3D, width: CGFloat, height: CGFloat) -> Bool {
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: width, y: 0), CGPoint(x: width, y: height), CGPoint(x: 0, y: height)].map { project($0, m) }
        var sign = 0.0
        for i in 0 ..< 4 {
            let a = corners[i], b = corners[(i + 1) % 4]
            let cross = Double((b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x))
            if cross == 0 { continue }
            if sign == 0 { sign = cross } else if (sign > 0) != (cross > 0) { return false }
        }
        return true
    }
}

// MARK: Model

/// The flow's position, moved by the finger and by a display link while it coasts or springs, with a selection tick
/// for each sleeve that passes the front. Kept by the songs face, so the flow stays where it was after the list
/// scrolls it away or the page turns.
@MainActor @Observable
final class SleeveFlowModel {
    /// Where the flow stands, which the sleeves read on every frame.
    private(set) var pos: Double = 0
    /// The album in front, which the title, the artist and VoiceOver read when it changes.
    private(set) var front = 0
    @ObservationIgnored private(set) var motion = SleeveFlowMotion(count: 0)
    /// The draw of the albums that the flow last stood for, so a new draw starts at its first album.
    @ObservationIgnored var draw = -1
    /// The last touch caught the flow while it moved, so letting go only lets it settle.
    @ObservationIgnored private(set) var caught = false
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var lastFrame: CFTimeInterval = 0
    @ObservationIgnored private var lastTick: CFTimeInterval = 0

    /// Ticks at most this often, so a fast riffle doesn't buzz.
    static let tickInterval: CFTimeInterval = 0.04

    var count: Int { motion.count }

    func setCount(_ n: Int) {
        guard n != motion.count else { return }
        motion.setCount(n)
        sync(tick: false)
    }

    func touchDown(at time: TimeInterval, screenLength: Double) {
        motion.screenLength = screenLength
        caught = motion.touchDown(at: time)
        sync()
        run()
    }

    func start(after travel: Double, at time: TimeInterval) {
        motion.start(after: travel, at: time)
    }

    func drag(_ travel: Double, at time: TimeInterval) {
        motion.drag(travel, at: time)
        sync()
    }

    func release(at time: TimeInterval) {
        motion.release(at: time)
        sync()
        run()
    }

    /// After a touch that didn't riffle: the flow settles on the nearest sleeve.
    func settle() {
        guard motion.mode == .drag else { return }
        motion.release(velocity: 0)
        run()
    }

    func goTo(_ index: Int, omega: Double = 10) {
        motion.goTo(index, omega: omega)
        run()
    }

    func jump(to index: Int) {
        stop()
        motion.jump(to: index)
        sync(tick: false)
    }

    /// Riffles back to the first album of a new draw, from a few sleeves in when the flow stands near the start.
    func riffleToStart(reduceMotion: Bool) {
        guard motion.count > 1, !reduceMotion else { return jump(to: 0) }
        if motion.pos < 4 { motion.jump(to: min(motion.count - 1, 10)) }
        sync(tick: false)
        goTo(0, omega: 7)
    }

    private func sync(tick: Bool = true) {
        pos = motion.pos
        let now = motion.front
        guard now != front else { return }
        front = now
        guard tick, motion.mode != .idle else { return }
        let time = CACurrentMediaTime()
        guard time - lastTick >= Self.tickInterval else { return }
        lastTick = time
        Haptics.tick()
    }

    private func run() {
        guard link == nil else { return }
        let link = CADisplayLink(target: SleeveFlowTicker { [weak self] link in self?.frame(link) }, selector: #selector(SleeveFlowTicker.fire))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        lastFrame = CACurrentMediaTime()
    }

    private func stop() {
        link?.invalidate()
        link = nil
    }

    private func frame(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = min(0.05, max(0, now - lastFrame))
        lastFrame = now
        let moving = motion.step(dt)
        sync()
        // The link keeps running while the finger is down, which keeps the screen at its highest rate.
        if !moving, motion.mode != .drag { stop() }
    }
}

/// The display link's target, which holds the model weakly, since a display link holds its target.
private final class SleeveFlowTicker: NSObject {
    let tick: @MainActor (CADisplayLink) -> Void

    init(_ tick: @escaping @MainActor (CADisplayLink) -> Void) {
        self.tick = tick
    }

    @objc func fire(_ link: CADisplayLink) {
        MainActor.assumeIsolated { tick(link) }
    }
}

// MARK: Flow

/// The albums of Smart and Random as a column of vinyl sleeves standing almost edge-on, one in front with its record
/// showing. A vertical drag that starts on the band riffles through them, slowly one sleeve at a time and fast to an
/// end in one swipe, and the list scrolls from everywhere else. A tap on the front sleeve plays its album, a tap on
/// another sleeve brings it to the front, and a long press on the front sleeve opens its songs under the band.
struct SongsSleeveFlow: View {
    let albums: [Album]
    let state: SongsState
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var width: CGFloat = 0

    /// The row's id, which the list scrolls to the top once an album opens.
    static let rowID = "flow"
    /// The height of the sleeves' part of the band, about three rows of the grid.
    static let columnHeight: CGFloat = 340
    static let rowHeight: CGFloat = 220
    /// With mocks, `--sleeve-flow-row` lays the flow out as a row, as landscape would.
    private static let forcedRow = SongsTestProbe.enabled && ProcessInfo.processInfo.arguments.contains("--sleeve-flow-row")
    /// With mocks, `--sleeve-flow-scroll` scrolls the band to the top of the list once it shows, for screenshots and tests.
    @MainActor private static var scrollOnce = SongsTestProbe.enabled && ProcessInfo.processInfo.arguments.contains("--sleeve-flow-scroll")

    private var flow: SleeveFlowModel { state.albumFlow }

    var body: some View {
        let vertical = !Self.forcedRow && verticalSizeClass != .compact
        let height = vertical ? Self.columnHeight : Self.rowHeight
        let size = CGSize(width: width > 0 ? width : 350, height: height)
        let geometry = SleeveFlowGeometry(side: SleeveFlowGeometry.side(for: size, vertical: vertical), vertical: vertical)
        let front = albums.indices.contains(flow.front) ? albums[flow.front] : albums.first
        VStack(spacing: 8) {
            SleeveFlowStage(albums: albums, flow: flow, geometry: geometry, expandedID: state.expandedAlbumID,
                            playingID: model.player.song?.albumID, spinning: model.player.isPlaying,
                            waitingID: front.flatMap { waiting($0) ? $0.id : nil })
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .transaction { $0.animation = nil }
            if let front { caption(front) }
        }
        .padding(.top, 6)
        .padding(.bottom, 14)
        .contentShape(Rectangle())
        .gesture(SleeveFlowGesture(vertical: vertical, flow: flow,
                                   tap: { tap(at: $0, geometry: geometry, height: height) },
                                   longPress: { longPress(at: $0, geometry: geometry, height: height) }))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
            if abs(newWidth - width) > 0.5 { width = newWidth }
        }
        .onAppear {
            flow.setCount(albums.count)
            if flow.draw != state.draws {
                flow.draw = state.draws
                flow.jump(to: 0)
            }
            if Self.scrollOnce {
                Self.scrollOnce = false
                state.scrollTarget = SongsSleeveRowItems.scrollID(Self.rowID)
            }
        }
        .onChange(of: albums.count) { _, count in flow.setCount(count) }
        .onChange(of: state.draws) { _, draws in
            flow.draw = draws
            flow.setCount(albums.count)
            flow.riffleToStart(reduceMotion: reduceMotion)
        }
        .modifier(SleeveFlowVoiceOver(front: front, value: front.map(value) ?? "", flow: flow, state: state, rowID: Self.rowID))
        .accessibilityIdentifier("sleeve-flow")
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func caption(_ album: Album) -> some View {
        VStack(spacing: 1) {
            Text(album.title)
                .font(Theme.font(17, .bold))
                .foregroundStyle(Theme.ink)
                .accessibilityIdentifier("sleeve-flow-title")
            Text(Self.subtitle(album))
                .font(Theme.font(15, .medium))
                .foregroundStyle(Theme.muted.opacity(0.8))
        }
        .lineLimit(1)
        .opacity(waiting(album) ? SongsRow.waitingOpacity : 1)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
    }

    /// The artist, or for a folder of songs without tags (named after the folder, like its artist), its song count.
    static func subtitle(_ album: Album) -> String {
        guard album.untagged else { return album.artist }
        return album.songs.count == 1 ? "1 song" : "\(spacedCount(album.songs.count)) songs"
    }

    /// Every song of the album waits for a Mac that doesn't answer.
    private func waiting(_ album: Album) -> Bool {
        _ = state.version
        return !album.songs.contains(where: model.canPlay)
    }

    private func value(_ album: Album) -> String {
        let place = "\(spacedCount(flow.front + 1)) of \(spacedCount(albums.count))"
        return waiting(album) ? "\(album.title), \(Self.subtitle(album)), Not reachable, \(place)"
            : "\(album.title), \(Self.subtitle(album)), \(place)"
    }

    private func play(_ album: Album) {
        state.playAlbum(album, row: Self.rowID)
    }

    /// The sleeve under a point of the band, the nearest to the eye where several overlap.
    private func sleeve(at point: CGPoint, geometry: SleeveFlowGeometry, height: CGFloat) -> Int? {
        let count = albums.count
        guard count > 0, point.y >= 0, point.y <= height else { return nil }
        let side = geometry.side
        let origin = CGPoint(x: (width > 0 ? width : 350) / 2 - side / 2, y: height / 2 - side / 2)
        let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        let pos = flow.pos
        let lo = max(0, Int((pos - SleeveFlowGeometry.range).rounded(.up)))
        let hi = min(count - 1, Int((pos + SleeveFlowGeometry.range).rounded(.down)))
        guard lo <= hi else { return nil }
        let front = flow.front
        var best: (index: Int, z: Double)?
        for i in lo ... hi {
            let placement = geometry.place(Double(i) - pos)
            // The front sleeve's record is part of it, as in the grid.
            let reach = i == front ? side * (1 + SongsSleeveLayout.pulledPeek) : side
            guard SleeveFlowGeometry.contains(local, placement.transform, width: reach, height: side) else { continue }
            if best == nil || placement.zIndex > best!.z { best = (i, placement.zIndex) }
        }
        return best?.index
    }

    private func tap(at point: CGPoint, geometry: SleeveFlowGeometry, height: CGFloat) {
        guard !flow.caught, let index = sleeve(at: point, geometry: geometry, height: height) else { return flow.settle() }
        if index != flow.front { return flow.goTo(index) }
        flow.settle()
        if abs(flow.pos - Double(index)) < 0.12 { play(albums[index]) }
    }

    private func longPress(at point: CGPoint, geometry: SleeveFlowGeometry, height: CGFloat) {
        flow.settle()
        guard let index = sleeve(at: point, geometry: geometry, height: height), index == flow.front else { return }
        state.toggleAlbum(albums[index].id, row: Self.rowID)
    }
}

/// The sleeves near the front, drawn on every frame of a riffle with transforms, opacity and order only.
private struct SleeveFlowStage: View {
    let albums: [Album]
    let flow: SleeveFlowModel
    let geometry: SleeveFlowGeometry
    let expandedID: String?
    let playingID: String?
    let spinning: Bool
    /// The front album, when every one of its songs waits for a Mac that doesn't answer.
    let waitingID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pos = flow.pos
        let count = albums.count
        let side = geometry.side
        let lo = max(0, Int((pos - SleeveFlowGeometry.range).rounded(.up)))
        let hi = min(count - 1, Int((pos + SleeveFlowGeometry.range).rounded(.down)))
        ZStack {
            if lo <= hi {
                ForEach(Array(albums[lo ... hi].enumerated()), id: \.element.id) { offset, album in
                    let placement = geometry.place(Double(lo + offset) - pos)
                    SleeveFlowFace(album: album, side: side, open: album.id == expandedID, waiting: album.id == waitingID)
                        .equatable()
                        .overlay { RoundedRectangle(cornerRadius: SongsSleeve.radius, style: .continuous).fill(.black.opacity(placement.shade)) }
                        .projectionEffect(ProjectionTransform(placement.transform))
                        .opacity(placement.opacity)
                        .zIndex(placement.zIndex)
                }
                let front = min(max(Int(pos.rounded()), 0), count - 1)
                let placement = geometry.place(Double(front) - pos)
                let album = albums[front]
                let record = side * 0.92
                let peek = album.id == expandedID || album.id == playingID ? SongsSleeveLayout.pulledPeek : SongsSleeveLayout.restingPeek
                // One record for whichever sleeve is in front, behind it, so the records don't pile up in the stacks.
                SongsRecord(song: album.coverSong, size: record, spinning: spinning && album.id == playingID, shadow: false)
                    .background { SleeveFlowShadow(width: record, height: record, circle: true, blur: side * 0.025, y: side * 0.02) }
                    .offset(x: side * (1 + peek) - record)
                    .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.2), value: peek)
                    .frame(width: side, height: side, alignment: .leading)
                    .opacity(album.id == waitingID ? SongsRow.waitingOpacity : 1)
                    .projectionEffect(ProjectionTransform(placement.transform))
                    .zIndex(placement.zIndex - 0.5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The flow as one VoiceOver element: swipes up and down step through the albums, and its actions are the ones that
/// a tap, a long press and the grid's sleeves give.
private struct SleeveFlowVoiceOver: ViewModifier {
    let front: Album?
    let value: String
    let flow: SleeveFlowModel
    let state: SongsState
    let rowID: String

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Albums")
            .accessibilityValue(value)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: flow.jump(to: flow.front + 1)
                case .decrement: flow.jump(to: flow.front - 1)
                @unknown default: break
                }
            }
            .accessibilityAction { play() }
            .accessibilityAction(named: "Play") { play() }
            .accessibilityAction(named: front?.id == state.expandedAlbumID ? "Close songs" : "Songs") {
                if let front { state.toggleAlbum(front.id, row: rowID) }
            }
            .accessibilityAction(named: "Queue") { if let front { state.queueAlbum(front) } }
            // The same as the grid's sleeves. The open album's heading has them in its More menu too.
            .accessibilityAction(named: "Hide album") { if let front { state.hide(.album(front)) } }
            .accessibilityAction(named: "Delete album") { deleteAlbum() }
    }

    private func play() {
        if let front { state.playAlbum(front, row: rowID) }
    }

    private func deleteAlbum() {
        guard let front else { return }
        state.askDelete(front.songs, name: front.title, from: .album(front.id))
    }
}

/// A sleeve of the flow, which keeps its cover while only its place changes.
private struct SleeveFlowFace: View, Equatable {
    let album: Album
    let side: CGFloat
    let open: Bool
    let waiting: Bool

    static func == (a: Self, b: Self) -> Bool {
        a.album.id == b.album.id && a.album.coverSong?.id == b.album.coverSong?.id && a.side == b.side && a.open == b.open
            && a.waiting == b.waiting
    }

    var body: some View {
        ZStack {
            SleeveFlowShadow(width: side, height: side, corner: SongsSleeve.radius, blur: side * 0.035, y: side * 0.025)
            SongsSleeve(song: album.coverSong, side: side, open: open, shadow: false)
                .overlay {
                    // Faded toward the page like a dimmed sleeve of the grid, without showing the sleeves behind it.
                    if waiting { Theme.background.opacity(1 - SongsRow.waitingOpacity) }
                }
        }
        .frame(width: side, height: side)
    }
}

/// A soft shadow under a sleeve or a record, blurred once into a picture that then moves with its sleeve like the
/// cover does. A live shadow would be drawn offscreen again on every frame of a riffle.
private struct SleeveFlowShadow: View {
    let width: CGFloat
    let height: CGFloat
    var corner: CGFloat = 0
    var circle = false
    /// The blur's standard deviation and the shadow's drop, in points.
    let blur: CGFloat
    let y: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var scale

    @MainActor private static var cache: [String: UIImage] = [:]

    var body: some View {
        let pad = blur * 3 + y
        if let image = Self.image(width: width, height: height, corner: corner, circle: circle, blur: blur, y: y, pad: pad, scale: scale) {
            Image(uiImage: image)
                .resizable()
                .frame(width: width + pad * 2, height: height + pad * 2)
                // Theme.shadow's two strengths, on a shadow drawn at full strength.
                .opacity(colorScheme == .dark ? 0.4 : 0.14)
                .allowsHitTesting(false)
        }
    }

    @MainActor private static func image(width: CGFloat, height: CGFloat, corner: CGFloat, circle: Bool, blur: CGFloat, y: CGFloat,
                                         pad: CGFloat, scale: CGFloat) -> UIImage? {
        let key = "\(Int(width * 4))x\(Int(height * 4))|\(circle)|\(Int(blur * 4))|\(Int(y * 4))|\(Int(scale))"
        if let image = cache[key] { return image }
        let size = CGSize(width: width + pad * 2, height: height + pad * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let shape = CGRect(x: pad, y: pad + y, width: width, height: height)
        let solid = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor.black.setFill()
            (circle ? UIBezierPath(ovalIn: shape) : UIBezierPath(roundedRect: shape, cornerRadius: corner)).fill()
        }
        guard let source = CIImage(image: solid) else { return nil }
        let blurred = source.clampedToExtent().applyingGaussianBlur(sigma: Double(blur * scale)).cropped(to: source.extent)
        guard let cg = CIContext().createCGImage(blurred, from: source.extent) else { return nil }
        let image = UIImage(cgImage: cg, scale: scale, orientation: .up)
        cache[key] = image
        return image
    }
}

// MARK: Gesture

/// UIKit's pan on the band, which riffles only for a drag along the flow that starts on it. The list's own pan waits
/// until such a drag turns out to go across, and a touch that stops the coasting list stays the list's.
private struct SleeveFlowGesture: UIGestureRecognizerRepresentable {
    let vertical: Bool
    let flow: SleeveFlowModel
    /// A point of the band, in its own coordinates.
    let tap: (CGPoint) -> Void
    let longPress: (CGPoint) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(converter: converter) }

    func makeUIGestureRecognizer(context: Context) -> SleeveFlowRecognizer {
        let recognizer = SleeveFlowRecognizer()
        recognizer.delegate = context.coordinator
        recognizer.maximumNumberOfTouches = 1
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: SleeveFlowRecognizer, context: Context) {
        let coordinator = context.coordinator
        coordinator.vertical = vertical
        recognizer.onDown = { [flow] time, view in
            let window = view?.window?.bounds.size ?? CGSize(width: 390, height: 844)
            flow.touchDown(at: time, screenLength: Double(vertical ? window.height : window.width))
        }
        recognizer.onTap = { [tap] point in tap(coordinator.converter.convert(globalPoint: point)) }
        recognizer.onLongPress = { [longPress] point in longPress(coordinator.converter.convert(globalPoint: point)) }
        recognizer.onFinish = { [flow] in flow.settle() }
    }

    func handleUIGestureRecognizerAction(_ recognizer: SleeveFlowRecognizer, context: Context) {
        let translation = recognizer.translation(in: recognizer.view)
        let along = vertical ? translation.y : translation.x
        switch recognizer.state {
        case .began:
            // The pan starts once the finger has moved a little, which isn't applied, so the flow doesn't jump.
            context.coordinator.along = along
            let moved = recognizer.moved
            flow.start(after: Double(vertical ? moved.y : moved.x), at: recognizer.touchTime)
        case .changed:
            let delta = along - context.coordinator.along
            context.coordinator.along = along
            // A finger that moves up or left brings the next albums to the front.
            flow.drag(-Double(delta), at: recognizer.touchTime)
        case .ended:
            flow.release(at: recognizer.touchTime)
        case .cancelled, .failed:
            flow.settle()
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let converter: CoordinateSpaceConverter
        var vertical = true
        var along: CGFloat = 0

        init(converter: CoordinateSpaceConverter) {
            self.converter = converter
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? SleeveFlowRecognizer else { return true }
            let t = pan.moved
            return vertical ? abs(t.y) > abs(t.x) : abs(t.x) > abs(t.y)
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView else { return false }
            return other === scroll.panGestureRecognizer
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive _: UITouch) -> Bool {
            var view = recognizer.view?.superview
            while let current = view {
                if let scroll = current as? UIScrollView, scroll.isDecelerating { return false }
                view = current.superview
            }
            return true
        }
    }
}

/// A pan that also says when a finger touches down, taps, long presses and lets go, with the time of each touch, so
/// the flow can stop under the finger and measure its speed.
final class SleeveFlowRecognizer: UIPanGestureRecognizer {
    var onDown: ((TimeInterval, UIView?) -> Void)?
    /// A point in the window.
    var onTap: ((CGPoint) -> Void)?
    var onLongPress: ((CGPoint) -> Void)?
    /// After every touch, whatever it turned out to be.
    var onFinish: (() -> Void)?
    /// The time of the last touch event, in the same clock as `CACurrentMediaTime()`.
    private(set) var touchTime: TimeInterval = 0

    static let longPressDuration: TimeInterval = 0.45
    static let slop: CGFloat = 10

    /// How far the finger is from where it touched down, in the window. UIKit leaves the first few points out of a
    /// pan's translation, so the translation can still be zero when the pan asks whether to begin.
    private(set) var moved: CGPoint = .zero

    private var start: CGPoint = .zero
    private var travelled: CGFloat = 0
    private var pressed = false
    private var pressTimer: Timer?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard let touch = touches.first, (event.allTouches?.count ?? 1) == 1 else { return }
        start = touch.location(in: nil)
        moved = .zero
        travelled = 0
        pressed = false
        touchTime = touch.timestamp
        onDown?(touch.timestamp, view)
        pressTimer?.invalidate()
        pressTimer = Timer.scheduledTimer(withTimeInterval: Self.longPressDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.pressedLong() }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first {
            touchTime = touch.timestamp
            let p = touch.location(in: nil)
            moved = CGPoint(x: p.x - start.x, y: p.y - start.y)
            travelled = max(travelled, hypot(moved.x, moved.y))
            if travelled > Self.slop { cancelPress() }
        }
        super.touchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        cancelPress()
        if let touch = touches.first {
            touchTime = touch.timestamp
            if state == .possible, !pressed, travelled <= Self.slop { onTap?(touch.location(in: nil)) }
        }
        super.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        cancelPress()
        super.touchesCancelled(touches, with: event)
    }

    override func reset() {
        super.reset()
        cancelPress()
        onFinish?()
    }

    private func pressedLong() {
        pressTimer = nil
        guard state == .possible, travelled <= Self.slop, numberOfTouches > 0 else { return }
        pressed = true
        onLongPress?(location(in: nil))
        // The finger stays down after a long press, and moving it then scrolls the list rather than the flow.
        state = .failed
    }

    private func cancelPress() {
        pressTimer?.invalidate()
        pressTimer = nil
    }
}
