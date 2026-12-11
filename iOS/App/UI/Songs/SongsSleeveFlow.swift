import CoreImage
import CoreText
import QuartzCore
import SwiftUI
import Synchronization
import UIKit
import UIKit.UIGestureRecognizerSubclass

// MARK: Motion

/// How the sleeves of the flow move, in albums from the first one: the finger's travel turned into albums with a gain
/// that rises with its speed, the momentum after a flick, which always ends on a sleeve, the soft detent that keeps
/// the nearest sleeve in front while the finger rests, and the rubber band at both ends.
struct SleeveFlowMotion {
    enum Mode { case idle, drag, decay, spring }

    /// Points of slow travel for each album, for sleeves of `referenceSide` points. Bigger sleeves take more travel, so a
    /// slow drag moves them as fast against the finger as it moves small ones.
    static let basePointsPerAlbum: Double = 32
    static let referenceSide: Double = 143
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
    /// Points of slow travel for each album, from the side of the sleeves.
    var pointsPerAlbum: Double = basePointsPerAlbum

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
    var topGain: Double { Self.topGain(count: count, screenLength: screenLength, pointsPerAlbum: pointsPerAlbum) }
    private var last: Double { Double(max(count - 1, 0)) }

    /// The slow travel for each album with sleeves of this side, never less than for the sleeves it was tuned on.
    static func pointsPerAlbum(side: Double) -> Double {
        max(basePointsPerAlbum, basePointsPerAlbum * side / referenceSide)
    }

    /// The gain at the top of the curve: enough for a fast swipe over `reach` of the screen to cross every album.
    static func topGain(count: Int, screenLength: Double, pointsPerAlbum: Double = basePointsPerAlbum) -> Double {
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
        raw += travel * gain / pointsPerAlbum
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

    /// Stands still between two albums, for screenshots of a riffle in the middle.
    mutating func stand(at position: Double) {
        guard count > 0 else { return }
        pos = min(max(position, 0), last)
        target = pos
        vel = 0
        mode = .idle
    }
}

// MARK: Geometry

/// Where each sleeve stands, as in the Spine riffle mockup: the front sleeve faces the eye, its first neighbours stand
/// almost edge-on 0.57 sleeves away and 0.32 sleeves deeper, and the rest stack `step` sleeves apart behind them. One
/// vanishing point at the centre of the flow lets the stacked sleeves show a strip of their covers.
struct SleeveFlowGeometry {
    /// The side of a sleeve.
    let side: CGFloat
    /// A column, or a row in landscape.
    let vertical: Bool
    /// Sleeves drawn on each side of the one in front, of which the last two fade out.
    var range = Self.range
    /// The space between two stacked sleeves, as a share of the side.
    var step = 0.05

    /// As many as the Spine riffle mockup draws. Sleeves that fill the screen draw at least `screenRange` and at most
    /// `maxScreenRange`, as many as their stacks need to reach the edges of the screen.
    static let range = 10.0
    static let screenRange = 7.0
    static let maxScreenRange = 14.0

    struct Placement {
        var transform: CATransform3D
        var zIndex: Double
        var opacity: Double
        var shade: Double
    }

    /// The sleeve `d` albums after the one in front, or before it for a negative `d`.
    func place(_ d: Double) -> Placement {
        let a = abs(d), f = min(max(d, -1), 1), s: Double = d < 0 ? -1 : 1
        let side = Double(side)
        let along = f * 0.57 * side + s * max(0, a - 1) * step * side
        let depth = -0.32 * side * min(a, 1)
        let tilt = 84 * f * .pi / 180
        let fade = a <= range - 2 ? 1 : a >= range ? 0 : 1 - (a - range + 2) / 2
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

/// The side of the front sleeve that its title and artist float over: across from the finger, so the thumb doesn't
/// cover them. A row shows them under the cover instead.
enum SleeveFlowTextSide: String, Equatable {
    case left, right, below

    /// Touches closer to the middle than this share of the screen's width keep the side as it is.
    static let deadZone = 0.08

    /// The side for a drag whose touches lie at `averageX` on average, on a screen `width` points wide: the left part
    /// of the sleeve for a finger mostly on the right half, and the right part for one mostly on the left half.
    static func across(averageX: Double, width: Double, current: Self) -> Self {
        let middle = width / 2, margin = width * deadZone
        if averageX > middle + margin { return .left }
        if averageX < middle - margin { return .right }
        return current
    }
}

/// Where the flow stands on the screen. In portrait the front sleeve is as wide as the screen, in the middle of its
/// safe area. In a row it is almost as tall as the screen, with its title and artist under it. The stacks on both sides
/// reach the edges of the screen, where they go on under a blur.
struct SleeveFlowLayout: Equatable {
    let size: CGSize
    let vertical: Bool
    let side: CGFloat
    /// The centre of the front sleeve, in the flow's coordinates, which start at the top left corner of the screen.
    let centre: CGPoint
    /// The screen's safe area, which text keeps clear of.
    let insets: EdgeInsets
    /// The space between two stacked sleeves, as a share of the side, and the sleeves drawn on each side of the front.
    let step: Double
    let range: Double

    /// The space between the front sleeve and the sides of the screen in portrait.
    static let margin: CGFloat = 12
    /// The most space between two stacked sleeves, as a share of the side, before the stacks draw more sleeves instead.
    static let widestStep = 0.07
    /// The height under a row's front sleeve for its title and artist.
    static let rowCaption: CGFloat = 66
    /// Room under a row's front sleeve: its title, and the glass button beside the record, which sits lower and would
    /// otherwise cover the corner of the last sleeves.
    static let rowBottom: CGFloat = 78

    /// The most space between two stacked sleeves in the iPad's rail, and the most sleeves that its stack draws. The
    /// small sleeves would otherwise stack short of the rail's foot, since the front sleeve sits at its top.
    static let railStep = 0.8
    static let railRange = 22.0

    init(size: CGSize, vertical: Bool, insets: EdgeInsets = EdgeInsets(), rail: Bool = false) {
        let w = max(size.width, 120), h = max(size.height, 120)
        self.size = CGSize(width: w, height: h)
        self.vertical = vertical
        self.insets = insets
        let side: CGFloat, centre: CGPoint
        if vertical {
            side = max(40, min(w - 2 * Self.margin, h * 0.52).rounded())
            // In the iPad's rail the front sleeve sits at the top, as the first row of a list does, and the stack of
            // the albums after it fills the rail under it.
            centre = rail ? CGPoint(x: w / 2, y: (insets.top + Self.margin + side / 2).rounded())
                : CGPoint(x: w / 2, y: ((insets.top + h - insets.bottom) / 2).rounded())
        } else {
            let top = insets.top + 10, bottom = max(insets.bottom, 8) + Self.rowBottom
            // Even, so the rounded middle keeps the sleeve on whole points.
            side = max(40, (min(h - top - bottom, w * 0.45) / 2).rounded(.down) * 2)
            // Centred between the safe edges with its title under it, and left of the middle by half of the record beside it.
            let y = top + max(0, (h - top - bottom - side) / 2)
            centre = CGPoint(x: (w / 2 - side * SongsSleeveLayout.restingPeek / 2).rounded(), y: (y + side / 2).rounded())
        }
        self.side = side
        self.centre = centre
        // The farther edge of the screen from the front sleeve, along the flow.
        let reach = vertical ? max(centre.y - side / 2, h - centre.y - side / 2) : max(centre.x - side / 2, w - centre.x - side / 2)
        (step, range) = rail ? Self.stack(side: side, vertical: vertical, reach: reach, widest: Self.railStep, most: Self.railRange)
            : Self.stack(side: side, vertical: vertical, reach: reach)
    }

    /// The spacing and the number of stacked sleeves that make a stack end at `reach` points past the front sleeve:
    /// the sleeve before the last, half faded, ends at the edge of the screen, and the last one goes past it. Stacks
    /// that would spread wider than `widestStep` draw more sleeves instead.
    static func stack(side: CGFloat, vertical: Bool, reach: CGFloat, widest: Double = 0.12,
                      most: Double = SleeveFlowGeometry.maxScreenRange) -> (step: Double, range: Double) {
        var range = SleeveFlowGeometry.screenRange
        while true {
            let d = range - 1
            let none = end(side: side, vertical: vertical, step: 0, d: d)
            let tenth = end(side: side, vertical: vertical, step: 0.1, d: d)
            let step = tenth > none ? 0.1 * Double(reach - none) / Double(tenth - none) : 0.05
            if step <= widestStep || range >= most { return (min(max(step, 0.03), widest), range) }
            range += 1
        }
    }

    /// How far past the front sleeve the sleeve `d` albums away ends once projected, along the flow.
    private static func end(side: CGFloat, vertical: Bool, step: Double, d: Double) -> CGFloat {
        let m = SleeveFlowGeometry(side: side, vertical: vertical, step: step).place(d).transform
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: side, y: 0), CGPoint(x: side, y: side), CGPoint(x: 0, y: side)]
        let far = corners.map { SleeveFlowGeometry.project($0, m) }.map { vertical ? $0.y : $0.x }.max() ?? side
        return far - side
    }

    var geometry: SleeveFlowGeometry { SleeveFlowGeometry(side: side, vertical: vertical, range: range, step: step) }
    /// The length of the screen along the flow, of which one fast swipe crosses `SleeveFlowMotion.reach`.
    var screenLength: Double { Double(vertical ? size.height : size.width) }
    var pointsPerAlbum: Double { SleeveFlowMotion.pointsPerAlbum(side: Double(side)) }
    /// A record shows beside the front sleeve in a row. In portrait the sleeve fills the width, which leaves no room.
    var showsRecord: Bool { !vertical }
    /// How far a title moves for each album that the flow moves: further than the sleeves, so it floats in front of them.
    var parallax: CGFloat { side * 0.78 }
    /// The corners of the sleeves, rounder than the small sleeves of the grid since these fill the screen.
    var radius: CGFloat { (side * 0.025).rounded() }

    var front: CGRect { CGRect(x: centre.x - side / 2, y: centre.y - side / 2, width: side, height: side) }

    /// Where the title and artist of the front album stand. In a column, on the part of the sleeve for `textSide`,
    /// past its edge where the screen has room, or else inside it near that edge, and a little past its bottom. In a
    /// row, centred under it.
    func caption(_ textSide: SleeveFlowTextSide) -> CGRect {
        let sleeve = front
        guard vertical, textSide != .below else {
            let width = min(size.width - 32 - insets.leading - insets.trailing, max(side * 1.4, 280))
            return CGRect(x: (sleeve.midX - width / 2).rounded(), y: sleeve.maxY + 8, width: width, height: Self.rowCaption - 8)
        }
        let width = (side * 0.84).rounded()
        let height = (side * 0.5).rounded()
        let bottom = sleeve.maxY + (side * 0.035).rounded()
        // Text keeps 10 points from the screen's edge, and reaches past the sleeve only with 8 points of room for it.
        let room = sleeve.minX - 10
        let past = room >= 8 ? min(room, side * 0.06) : -18
        let x = textSide == .left ? sleeve.minX - past : sleeve.maxX + past - width
        return CGRect(x: x.rounded(), y: bottom - height, width: width, height: height)
    }
}

/// The rail's own flow, and whether its sleeves are large enough for the title and the artist over them.
struct SleeveFlowRail {
    let flow: SleeveFlowModel
    let captions: Bool
}

/// The flow of the songs face lays out under the status bar and the home indicator, which its stacks reach.
private struct FullScreenFlow: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        if on { content.ignoresSafeArea() } else { content }
    }
}

// MARK: Model

/// The flow's position, moved by the finger and by a display link while it coasts or springs, with a selection tick
/// for each sleeve that passes the front, and the side of the front sleeve that its title floats on. Kept by the songs
/// face, so the flow stays where it was while search results show or the page turns.
@MainActor @Observable
final class SleeveFlowModel {
    /// Where the flow stands, which the sleeves and the titles read on every frame.
    private(set) var pos: Double = 0
    /// The album in front, which VoiceOver reads when it changes.
    private(set) var front = 0
    /// The part of the front sleeve that its title sits on, across from where the last drag was.
    private(set) var textSide: SleeveFlowTextSide = .left
    /// The flow stands as a column, and not as a row. The songs face's probe reports it for UI tests.
    var vertical = true
    /// The album whose front cover is turned over to its songs, or on its way there or back.
    private(set) var flippedID: String?
    /// The turn of that cover in degrees, which the sleeves read on every frame of it: 0 for its front, 180 or -180 for
    /// its back.
    private(set) var turn: Double = 0
    /// The back of the turned cover has landed facing the eye, where its list scrolls and its songs play.
    private(set) var backReady = false
    /// The height of the heading on the back, where a swipe across the cover turns it back to its front.
    @ObservationIgnored var backHeading: CGFloat = 0
    @ObservationIgnored private(set) var flip = CoverFlipMotion()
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

    func touchDown(at time: TimeInterval, screenLength: Double, pointsPerAlbum: Double) {
        motion.screenLength = screenLength
        motion.pointsPerAlbum = pointsPerAlbum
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

    /// A drag whose touches lie at `averageX` on average, on a screen `width` points wide, moves the title across from
    /// the finger, with a spring that slides it over, or a fade with Reduce Motion.
    func noteDrag(averageX: Double, width: Double, reduceMotion: Bool) {
        let side = SleeveFlowTextSide.across(averageX: averageX, width: width, current: textSide)
        guard side != textSide else { return }
        withAnimation(reduceMotion ? .easeInOut(duration: 0.3) : .spring(duration: 0.55, bounce: 0.12)) { textSide = side }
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

    func stand(at position: Double) {
        stop()
        motion.stand(at: position)
        sync(tick: false)
    }

    /// Riffles back to the first album of a new draw, from a few sleeves in when the flow stands near the start.
    func riffleToStart(reduceMotion: Bool) {
        guard motion.count > 1, !reduceMotion else { return jump(to: 0) }
        if motion.pos < 4 { motion.jump(to: min(motion.count - 1, 10)) }
        sync(tick: false)
        goTo(0, omega: 7)
    }

    // MARK: Turning the front cover

    /// The cover shows its back, or more of its back than of its front mid-turn.
    var showsBack: Bool { flippedID != nil && cos(turn * .pi / 180) < 0 }

    /// The finger catches the front cover of `id` to turn it, or the turned cover to turn it back.
    func beginFlip(id: String, at time: TimeInterval) {
        if flippedID != id {
            flip.set(0)
            flippedID = id
        }
        flip.begin(at: time)
        syncFlip()
        run()
    }

    /// The finger moved `share` of the cover's side across it since it caught the cover.
    func dragFlip(_ share: Double, at time: TimeInterval) {
        flip.drag(share, at: time)
        syncFlip()
    }

    func releaseFlip(at time: TimeInterval) {
        flip.release(at: time)
        settleFlip()
    }

    func releaseFlip() {
        guard flip.dragging else { return }
        flip.release(velocity: 0)
        settleFlip()
    }

    /// Turns the front cover of `id` over to its songs, or back to its front, as VoiceOver's actions do.
    func showBack(_ back: Bool, id: String?) {
        if back {
            guard let id else { return }
            if flippedID != id {
                flip.set(0)
                flippedID = id
            }
        } else if flippedID == nil {
            return
        }
        flip.turn(toBack: back)
        settleFlip()
    }

    /// The front cover turns back at once, as when another album comes to the front, or with the spring.
    func unflip(animated: Bool = false) {
        guard flippedID != nil else { return }
        if animated { return showBack(false, id: nil) }
        flip.set(0)
        syncFlip()
    }

    /// Holds the front cover of `id` part of the way over, for screenshots: 1 shows its back.
    func holdFlip(id: String, at share: Double) {
        flippedID = id
        flip.set(min(max(share, 0), 1) * 180)
        syncFlip()
    }

    /// The spring takes the cover the rest of the way. With Reduce Motion the same spring drives a crossfade instead of
    /// the turn, since the sleeves are drawn without SwiftUI's animations.
    private func settleFlip() {
        syncFlip()
        run()
    }

    private func syncFlip() {
        if turn != flip.angle { turn = flip.angle }
        let ready = flippedID != nil && flip.landedOnBack
        if backReady != ready { backReady = ready }
        if flip.restsOnFront, flippedID != nil { flippedID = nil }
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
        let turning = flip.step(dt)
        sync()
        if flippedID != nil { syncFlip() }
        // The link keeps running while the finger is down, which keeps the screen at its highest rate.
        if !moving, !turning, motion.mode != .drag, !flip.dragging { stop() }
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

/// The albums of Smart and Random as vinyl sleeves that fill the songs face: a column of sleeves standing almost
/// edge-on, with the one in front facing the eye and its title and artist floating over it. A drag anywhere riffles
/// through them, slowly one sleeve at a time and fast to an end in one swipe. A tap on the front sleeve plays its
/// album, a tap on another sleeve brings it to the front, and a long press on the front sleeve opens its songs in a
/// sheet. In landscape the sleeves stand in a row, with the title under the front cover.
struct SongsSleeveFlow: View {
    let albums: [Album]
    let state: SongsState
    /// In the rail beside Now Playing on an iPad: a flow of its own, always a column, whose covers don't turn over.
    var rail: SleeveFlowRail?
    @Environment(AppModel.self) private var model
    @Environment(\.turnPage) private var turnPage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var size: CGSize = .zero
    @State private var insets = EdgeInsets()
    /// The window's safe area, for the blur behind the status bar and the home indicator. The faces lay out under both,
    /// so SwiftUI reports no safe area inside them.
    @State private var screenInsets = EdgeInsets()

    /// The id that playing and opening an album pass for the flow, where a list would pass the row of a sleeve.
    static let rowID = "flow"
    /// With mocks, `--sleeve-flow-row` lays the flow out as a row on a portrait screen, as landscape does.
    private static let forcedRow = SongsTestProbe.enabled && ProcessInfo.processInfo.arguments.contains("--sleeve-flow-row")

    private var flow: SleeveFlowModel { rail?.flow ?? state.albumFlow }

    /// With mocks, `--sleeve-flow-at=12.4` holds the flow between two sleeves, as in the middle of a riffle,
    /// `--caption=right` puts the title on the right, as after a drag on the left half, and `--cover-flipped` turns the
    /// front cover over to its songs, or `--cover-flipped=0.4` holds it that share of the way over.
    private static func holdForScreenshots(_ flow: SleeveFlowModel, albums: [Album]) {
        guard SongsTestProbe.enabled else { return }
        let args = ProcessInfo.processInfo.arguments
        if let at = args.first(where: { $0.hasPrefix("--sleeve-flow-at=") }).flatMap({ Double($0.dropFirst(17)) }) { flow.stand(at: at) }
        if args.contains("--caption=right") { flow.noteDrag(averageX: 0, width: 100, reduceMotion: true) }
        guard albums.indices.contains(flow.front) else { return }
        if args.contains("--cover-flipped") {
            flow.holdFlip(id: albums[flow.front].id, at: 1)
        } else if let share = args.first(where: { $0.hasPrefix("--cover-flipped=") }).flatMap({ Double($0.dropFirst(16)) }) {
            flow.holdFlip(id: albums[flow.front].id, at: share)
        }
    }

    var body: some View {
        let vertical = rail != nil || (!Self.forcedRow && verticalSizeClass != .compact)
        let layout = SleeveFlowLayout(size: size == .zero ? CGSize(width: 402, height: 874) : size, vertical: vertical, insets: insets,
                                      rail: rail != nil)
        let front = albums.indices.contains(flow.front) ? albums[flow.front] : albums.first
        let waitingID = front.flatMap { waiting($0) ? $0.id : nil }
        let flippedID = flow.flippedID
        let flipped = flippedID.flatMap { id in albums.firstIndex { $0.id == id } }
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                SleeveFlowStage(albums: albums, flow: flow, layout: layout, expandedID: state.expandedAlbumID,
                                playingID: model.player.song.map(model.library.albumID(of:)), spinning: model.player.isPlaying, waitingID: waitingID,
                                flippedID: flipped == nil ? nil : flippedID)
                    .transaction { $0.animation = nil }
                // In an overlay of a flexible view, so the layer effect never changes the size that the flow measures.
                Color.clear
                    .overlay(alignment: .topLeading) {
                        SleeveFlowEdges(albums: albums, flow: flow, layout: layout, screenInsets: rail == nil ? screenInsets : EdgeInsets())
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                // The search bar sits over the title while it is open, and the back of a turned cover has the title.
                // A narrow rail has no room for them on its small sleeves.
                SleeveFlowCaption(albums: albums, flow: flow, layout: layout, waitingID: waitingID)
                    .opacity((state.searching && rail == nil) || flippedID != nil || rail?.captions == false ? 0 : 1)
                    .animation(.easeOut(duration: 0.2), value: state.searching || flippedID != nil)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .modifier(SleeveFlowVoiceOver(front: front, value: front.map(value) ?? "", flow: flow, state: state, rowID: Self.rowID))
            .accessibilityIdentifier(rail == nil ? "sleeve-flow" : "rail-flow")
            // Outside the flow's one VoiceOver element, so the back's songs can be reached one by one.
            if let flipped {
                SleeveFlowBack(album: albums[flipped], index: flipped, flow: flow, layout: layout, state: state)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(SleeveFlowGesture(layout: layout, flow: flow, reduceMotion: reduceMotion,
                                   enabled: { rail != nil || (!state.controlsOpen && !state.searching) },
                                   zone: { zone(at: $0, layout: layout) },
                                   frontID: { albums.indices.contains(flow.front) ? albums[flow.front].id : nil },
                                   tap: { tap(at: $0, layout: layout) },
                                   longPress: { longPress(at: $0, layout: layout) }))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { new in
            if abs(new.width - size.width) > 0.5 || abs(new.height - size.height) > 0.5 { size = new }
            screenInsets = Self.windowInsets()
        }
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { new in
            // The rail floats inside the safe area, with none of its own.
            guard rail == nil else { return }
            // The keyboard of the search bar raises the bottom inset, and the sleeves stay where they are under it.
            insets = EdgeInsets(top: new.top, leading: new.leading, bottom: new.bottom > 80 ? insets.bottom : new.bottom, trailing: new.trailing)
        }
        .modifier(FullScreenFlow(on: rail == nil))
        .onAppear {
            flow.setCount(albums.count)
            if flow.draw != state.draws {
                flow.draw = state.draws
                flow.unflip()
                flow.jump(to: 0)
                if rail == nil { Self.holdForScreenshots(flow, albums: albums) }
            }
            unflipUnlessInFront()
        }
        .onChange(of: vertical, initial: true) { _, vertical in flow.vertical = vertical }
        .onChange(of: albums.count) { _, count in flow.setCount(count) }
        .onChange(of: state.draws) { _, draws in
            flow.draw = draws
            flow.unflip()
            flow.setCount(albums.count)
            flow.riffleToStart(reduceMotion: reduceMotion)
        }
        // Another album in front, or the turned one hidden or deleted: the new front shows its cover.
        .onChange(of: flow.front) { unflipUnlessInFront() }
        .onChange(of: flipped) { unflipUnlessInFront() }
        // The search bar's results take the place of the sleeves, so the cover turns back before they show.
        .onChange(of: state.searching) { _, searching in
            if searching { flow.unflip(animated: true) }
        }
        // An album that was just added comes to the front, a moment after the sleeves show in place of the results.
        .onChange(of: state.revealAlbumID, initial: true) { _, id in
            guard let id, rail == nil else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                guard state.revealAlbumID == id else { return }
                state.revealAlbumID = nil
                let albums = state.orderedAlbums()
                guard let index = albums.firstIndex(where: { $0.id == id }) else { return }
                flow.setCount(albums.count)
                if reduceMotion { flow.jump(to: index) } else { flow.goTo(index, omega: 7) }
            }
        }
    }

    /// Only the front cover shows its back.
    private func unflipUnlessInFront() {
        guard let id = flow.flippedID else { return }
        if !albums.indices.contains(flow.front) || albums[flow.front].id != id { flow.unflip() }
    }

    /// What a touch that starts at `point` can do: turn the front cover over while the flow stands on it, turn the
    /// turned cover back from its heading, scroll or play the list under that heading, or riffle from the stacks. A cover
    /// still on its way over can be caught anywhere, since its list doesn't take touches yet.
    private func zone(at point: CGPoint, layout: SleeveFlowLayout) -> SleeveFlowZone {
        let rect = layout.front
        // The rail's covers never turn over, so a touch anywhere riffles.
        guard rect.contains(point), rail == nil else { return .outside }
        if flow.flippedID != nil {
            return !flow.backReady || point.y - rect.minY < flow.backHeading ? .backHeading : .back
        }
        return abs(flow.pos - Double(flow.front)) < 0.3 ? .front : .outside
    }

    /// The safe area of the window that shows the app, or none before it has one.
    private static func windowInsets() -> EdgeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let i = scene?.keyWindow?.safeAreaInsets ?? scene?.windows.first?.safeAreaInsets else { return EdgeInsets() }
        return EdgeInsets(top: i.top, leading: i.left, bottom: i.bottom, trailing: i.right)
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

    /// The sleeve under a point of the flow, the nearest to the eye where several overlap.
    private func sleeve(at point: CGPoint, layout: SleeveFlowLayout) -> Int? {
        let count = albums.count
        guard count > 0 else { return nil }
        let side = layout.side
        let origin = layout.front.origin
        let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        let geometry = layout.geometry
        let pos = flow.pos
        let lo = max(0, Int((pos - geometry.range).rounded(.up)))
        let hi = min(count - 1, Int((pos + geometry.range).rounded(.down)))
        guard lo <= hi else { return nil }
        let front = flow.front
        var best: (index: Int, z: Double)?
        for i in lo ... hi {
            let placement = geometry.place(Double(i) - pos)
            // The front sleeve's record is part of it, as in the grid.
            let reach = i == front && layout.showsRecord ? side * (1 + SongsSleeveLayout.pulledPeek) : side
            guard SleeveFlowGeometry.contains(local, placement.transform, width: reach, height: side) else { continue }
            if best == nil || placement.zIndex > best!.z { best = (i, placement.zIndex) }
        }
        return best?.index
    }

    private func tap(at point: CGPoint, layout: SleeveFlowLayout) {
        // The back's list plays its own songs.
        if flow.flippedID != nil, layout.front.contains(point) { return }
        // With the search bar open, a tap on the sleeves only closes it.
        if state.searching, rail == nil {
            flow.settle()
            return state.closeSearch()
        }
        guard !flow.caught, let index = sleeve(at: point, layout: layout) else { return flow.settle() }
        if index != flow.front { return flow.goTo(index) }
        flow.settle()
        if abs(flow.pos - Double(index)) < 0.12 { state.playAlbum(albums[index], row: Self.rowID) }
    }

    private func longPress(at point: CGPoint, layout: SleeveFlowLayout) {
        if flow.flippedID != nil, layout.front.contains(point) { return }
        flow.settle()
        guard !state.searching || rail != nil, let index = sleeve(at: point, layout: layout), index == flow.front else { return }
        // The rail opens the album's songs on the songs face.
        if rail != nil {
            state.closeSearch()
            if state.expandedAlbumID != albums[index].id { state.toggleAlbum(albums[index].id, row: Self.rowID) }
            turnPage(.down)
            return
        }
        state.toggleAlbum(albums[index].id, row: Self.rowID)
    }
}

/// The sleeves near the front, drawn on every frame of a riffle with transforms, opacity and order only.
private struct SleeveFlowStage: View {
    let albums: [Album]
    let flow: SleeveFlowModel
    let layout: SleeveFlowLayout
    let expandedID: String?
    let playingID: String?
    let spinning: Bool
    /// The front album, when every one of its songs waits for a Mac that doesn't answer.
    let waitingID: String?
    /// The album whose cover turns over to its back, which `SleeveFlowBack` draws.
    let flippedID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pos = flow.pos
        let count = albums.count
        let side = layout.side
        let geometry = layout.geometry
        let lo = max(0, Int((pos - geometry.range).rounded(.up)))
        let hi = min(count - 1, Int((pos + geometry.range).rounded(.down)))
        // Read only while a cover turns, so a riffle doesn't redraw for it.
        let turn = flippedID == nil ? 0 : flow.turn
        let radians = turn * .pi / 180
        ZStack {
            if lo <= hi {
                ForEach(Array(albums[lo ... hi].enumerated()), id: \.element.id) { offset, album in
                    let placement = geometry.place(Double(lo + offset) - pos)
                    let turned = album.id == flippedID
                    // Its front faces the eye until the turn passes edge-on. With Reduce Motion it fades instead.
                    let face = !turned ? 1 : reduceMotion ? (1 + cos(radians)) / 2 : cos(radians) >= 0 ? 1.0 : 0
                    let shade = turned && !reduceMotion ? abs(sin(radians)) * 0.35 : 0
                    let wear = SleeveWear.of(album: album.id)
                    let d = Double(lo + offset) - pos
                    SleeveFlowFace(album: album, side: side, radius: layout.radius, wear: wear, open: album.id == expandedID,
                                   waiting: album.id == waitingID)
                        .equatable()
                        .overlay {
                            if let sheen = wear.sheen {
                                SleeveSheen(song: album.coverSong, shape: sheen, side: side, radius: layout.radius, offset: d,
                                            vertical: layout.vertical)
                                    .opacity(album.id == waitingID ? SongsRow.waitingOpacity : 1)
                            }
                        }
                        .overlay { RoundedRectangle(cornerRadius: layout.radius, style: .continuous).fill(.black.opacity(placement.shade + shade)) }
                        .projectionEffect(ProjectionTransform(turned && !reduceMotion
                                ? CATransform3DConcat(geometry.turn(turn), placement.transform) : placement.transform))
                        .opacity(placement.opacity * face)
                        .zIndex(placement.zIndex)
                }
                if layout.showsRecord {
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
        }
        .frame(width: side, height: side)
        .offset(x: layout.front.minX, y: layout.front.minY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A blur where the stacks reach the edges of the screen: behind the status bar and under the record and the glass
/// button in portrait, and at both sides in a row. The sleeves that reach those edges are drawn a second time, over
/// the page's colour, through a shader (SleeveFlowEdges.metal) that blurs them more toward the edge and adds grain and
/// a faint tint. A material washed the covers out with its own tint and showed steps in its fade, and SwiftUI has no
/// progressive blur outside a scroll view. The copy leaves out the sleeves near the front, which never reach the
/// edges, and the stage keeps them, so a flipped sleeve or a scroll view on it never ends up inside the shader.
private struct SleeveFlowEdges: View {
    let albums: [Album]
    let flow: SleeveFlowModel
    let layout: SleeveFlowLayout
    let screenInsets: EdgeInsets
    @Environment(\.displayScale) private var scale

    /// At the screen's edge: the blur's radius, how much larger and more colourful the sleeves show, how much of the
    /// page's colour covers them, and how strong the grain is. The tint is stronger behind the status bar, which has
    /// nothing else to keep it readable over the covers.
    static let radius: CGFloat = 26
    static let zoom = 0.35
    static let saturation = 0.35
    static let tint = (start: 0.12, end: 0.03)
    static let grain = 0.09

    /// The depth of the top, bottom, leading and trailing bands, in points.
    private var bands: (top: CGFloat, bottom: CGFloat, leading: CGFloat, trailing: CGFloat) {
        let insets = screenInsets
        return layout.vertical ? (insets.top + 34, insets.bottom + SongsMiniPlayer.room + 34, 0, 0)
            : (0, 0, max(insets.leading, 16) + 28, max(insets.trailing, 16) + 28)
    }

    var body: some View {
        let pos = flow.pos
        let count = albums.count
        let side = layout.side
        let geometry = layout.geometry
        // Two sleeves past the stage's last ones, which reach past the screen's edge, so covers rather than the page
        // fill the edge where the stage fades its last sleeves out.
        let lo = max(0, Int((pos - geometry.range - 2).rounded(.up)))
        let hi = min(count - 1, Int((pos + geometry.range + 2).rounded(.down)))
        let bands = bands
        let edging: [(album: Album, placement: SleeveFlowGeometry.Placement, d: Double)] = lo <= hi
            ? (lo ... hi).compactMap { i in
                let placement = geometry.place(Double(i) - pos)
                return reaches(placement.transform, bands) ? (albums[i], placement, Double(i) - pos) : nil
            }
            : []
        ZStack(alignment: .topLeading) {
            // The page under the copy, so the shader blurs the gaps between the stacks into the page's colour.
            Theme.background
            ZStack {
                ForEach(edging, id: \.album.id) { album, placement, d in
                    let wear = SleeveWear.of(album: album.id)
                    SongsCover(song: album.coverSong, size: side, radius: layout.radius, wear: wear)
                        .overlay {
                            if let sheen = wear.sheen {
                                SleeveSheen(song: album.coverSong, shape: sheen, side: side, radius: layout.radius, offset: d,
                                            vertical: layout.vertical)
                            }
                        }
                        .overlay { RoundedRectangle(cornerRadius: layout.radius, style: .continuous).fill(.black.opacity(placement.shade)) }
                        .projectionEffect(ProjectionTransform(placement.transform))
                        .zIndex(placement.zIndex)
                }
            }
            .frame(width: side, height: side)
            .offset(x: layout.front.minX, y: layout.front.minY)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .layerEffect(ShaderLibrary.sleeveEdges(.float2(layout.size),
                                               .float4(Float(bands.top), Float(bands.bottom), Float(bands.leading), Float(bands.trailing)),
                                               .float(Self.radius), .float(Self.zoom), .float(Self.saturation),
                                               .float(scale), .color(Theme.background),
                                               .float2(Float(Self.tint.start), Float(Self.tint.end)), .float(Self.grain)),
                     // Every sample is held inside the view, which needs no room around it. Room around it also left
                     // the top rows of the layer empty.
                     maxSampleOffset: .zero)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Whether a sleeve placed by `m` reaches into one of the bands.
    private func reaches(_ m: CATransform3D, _ bands: (top: CGFloat, bottom: CGFloat, leading: CGFloat, trailing: CGFloat)) -> Bool {
        let side = layout.side, origin = layout.front.origin, size = layout.size
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: side, y: 0), CGPoint(x: side, y: side), CGPoint(x: 0, y: side)]
        for corner in corners {
            let p = SleeveFlowGeometry.project(corner, m)
            let x = p.x + origin.x, y = p.y + origin.y
            if y < bands.top || y > size.height - bands.bottom || x < bands.leading || x > size.width - bands.trailing { return true }
        }
        return false
    }
}

/// The title and artist of the album in front, floating over its sleeve at a depth of their own: while the flow
/// moves they slide further than the sleeves, the old title fading out as the next one fades in, and they settle
/// with the flow. A change of side slides them across. With Reduce Motion they only fade.
private struct SleeveFlowCaption: View {
    let albums: [Album]
    let flow: SleeveFlowModel
    let layout: SleeveFlowLayout
    let waitingID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let textSide: SleeveFlowTextSide = layout.vertical ? flow.textSide : .below
        let slide = textSide == .below || reduceMotion ? 0 : layout.side * 0.22
        ZStack(alignment: .topLeading) {
            titles(textSide)
                .id(textSide)
                .transition(.opacity.combined(with: .offset(x: textSide == .left ? slide : -slide)))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func titles(_ textSide: SleeveFlowTextSide) -> some View {
        let rect = layout.caption(textSide)
        let pos = flow.pos
        return ZStack(alignment: .topLeading) {
            if reduceMotion {
                let front = flow.front
                if albums.indices.contains(front) {
                    title(albums[front], textSide: textSide, rect: rect)
                        .offset(x: rect.minX, y: rect.minY)
                        .id(albums[front].id)
                        .transition(.opacity)
                }
            } else {
                // The titles within three quarters of an album of the front, so two of them cross-fade between sleeves.
                let lo = max(0, Int((pos - 0.75).rounded(.up))), hi = min(albums.count - 1, Int((pos + 0.75).rounded(.down)))
                if lo <= hi {
                    ForEach(Array(albums[lo ... hi].enumerated()), id: \.element.id) { offset, album in
                        let d = Double(lo + offset) - pos
                        let shift = CGFloat(d) * layout.parallax
                        title(album, textSide: textSide, rect: rect)
                            .offset(x: rect.minX + (layout.vertical ? 0 : shift), y: rect.minY + (layout.vertical ? shift : 0))
                            .opacity(max(0, 1 - abs(d) * 1.6))
                    }
                }
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.25) : nil, value: flow.front)
    }

    private func title(_ album: Album, textSide: SleeveFlowTextSide, rect: CGRect) -> some View {
        SleeveFlowTitle(title: album.title, subtitle: SongsSleeveFlow.subtitle(album), textSide: textSide,
                        width: rect.width, height: rect.height, waiting: album.id == waitingID)
            .equatable()
    }
}

/// One album's title and artist, with a soft glow of the page's colour under them, so they read over any cover. The
/// glow is drawn once into a picture, which then only moves and fades on the frames of a riffle.
private struct SleeveFlowTitle: View, Equatable {
    let title: String
    let subtitle: String
    let textSide: SleeveFlowTextSide
    let width: CGFloat
    let height: CGFloat
    let waiting: Bool

    /// Room around the text for its glow, which the drawing group would cut off.
    private static let glowRoom: CGFloat = 28
    /// SF Pro's semi-condensed width, between the standard width and `.condensed` (-0.2).
    private static let semiCondensed = Font.Width(-0.1)

    var body: some View {
        let below = textSide == .below
        let alignment: HorizontalAlignment = textSide == .left ? .leading : textSide == .right ? .trailing : .center
        let text: TextAlignment = textSide == .left ? .leading : textSide == .right ? .trailing : .center
        // Over a cover the text is white with a dark shadow in both appearances. Under a row's cover it sits on the
        // background, in the text colours with a glow of the background.
        let glow = below ? Theme.background : Color.black
        VStack(alignment: alignment, spacing: below ? 1 : 3) {
            // The album's name is set in the plain system face, at its heaviest weight and semi-condensed, like the type on a sleeve.
            let name = Text(title)
                .font(.system(size: below ? 26 : 34, weight: .black).width(Self.semiCondensed))
                .foregroundStyle(below ? Theme.ink : .white)
            // On one line under the cover, a name too long for the width scrolls. Over the cover it takes two lines.
            if below {
                Marquee { name }
            } else {
                name.lineLimit(2)
            }
            let artist = SleeveArtistStyle.current
            Marquee {
                Text(artist.text(subtitle))
                    .font(artist.font(below ? 17 : 20))
                    .tracking(artist.tracking)
                    .foregroundStyle(below ? Theme.muted : .white.opacity(0.85))
            }
        }
        .multilineTextAlignment(text)
        .minimumScaleFactor(0.8)
        .shadow(color: glow.opacity(below ? 0.85 : 0.5), radius: 16)
        .shadow(color: glow.opacity(below ? 0.75 : 0.45), radius: 5)
        .shadow(color: glow.opacity(below ? 0.5 : 0.4), radius: 1.5)
        .padding(Self.glowRoom)
        .drawingGroup()
        .padding(-Self.glowRoom)
        .frame(width: width, height: height,
               alignment: textSide == .left ? .bottomLeading : textSide == .right ? .bottomTrailing : .top)
        .opacity(waiting ? SongsRow.waitingOpacity : 1)
    }
}

/// How the artist under the album's name is set. The app uses SF Compact Text at heavy, or SF Pro semi-condensed when
/// the SF Compact file is missing. With mocks,
/// `--artist-style=<face>-<weight>[-caps|-lower][-italic]` sets another one for screenshots that compare them, with a
/// face of rounded, sans, semicondensed, compact, mono or serif, and a weight from ultralight to black.
struct SleeveArtistStyle {
    enum Face: String { case rounded, sans, semicondensed, compact, mono, serif }
    enum Letters { case asWritten, caps, lower }

    var face = Face.compact
    var weight = Font.Weight.heavy
    var weightName = "heavy"
    var letters = Letters.asWritten
    var italic = false

    static let current: SleeveArtistStyle = {
        guard SongsTestProbe.enabled,
              let id = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--artist-style=") })?.dropFirst(15)
        else { return SleeveArtistStyle() }
        let weights: [Substring: Font.Weight] = ["ultralight": .ultraLight, "thin": .thin, "light": .light, "regular": .regular,
                                                 "medium": .medium, "semibold": .semibold, "bold": .bold, "heavy": .heavy, "black": .black]
        var style = SleeveArtistStyle()
        for part in id.split(separator: "-") {
            if let face = Face(rawValue: String(part)) { style.face = face }
            if let weight = weights[part] {
                style.weight = weight
                style.weightName = String(part)
            }
            if part == "caps" { style.letters = .caps }
            if part == "lower" { style.letters = .lower }
            if part == "italic" { style.italic = true }
        }
        return style
    }()

    func text(_ artist: String) -> String {
        switch letters {
        case .asWritten: artist
        case .caps: artist.uppercased()
        case .lower: artist.lowercased()
        }
    }

    var tracking: CGFloat { letters == .caps ? (face == .mono ? 1.2 : 1.6) : 0 }

    /// The face at `size`, the size of the rounded face. Capitals and the monospaced face run wider, so they are set a
    /// little smaller.
    func font(_ size: CGFloat) -> Font {
        let scale: CGFloat = letters == .caps ? (face == .mono ? 0.7 : 0.72) : face == .mono ? 0.88 : face == .serif ? 1.05 : 1
        let font: Font = switch face {
        case .rounded: .system(size: size * scale, weight: weight, design: .rounded)
        case .sans: .system(size: size * scale, weight: weight)
        case .semicondensed: .system(size: size * scale, weight: weight).width(Font.Width(-0.1))
        case .compact: Self.compact(size * scale, weightName).map { Font($0) }
            ?? .system(size: size * scale, weight: weight).width(Font.Width(-0.1))
        case .mono: .system(size: size * scale, weight: weight, design: .monospaced)
        case .serif: .system(size: size * scale, weight: weight, design: .serif)
        }
        return italic ? font.italic() : font
    }

    /// The faces of SF Compact, the Apple Watch's face, by PostScript name. iOS has the font but no API that asks for
    /// it, so it is read from the file beside the system font's. Empty when that file isn't there.
    private static let compactFaces: [String: CTFontDescriptor] = {
        let system = CTFontCreateUIFontForLanguage(.system, 17, nil)
        guard let url = system.flatMap({ CTFontCopyAttribute($0, kCTFontURLAttribute) as? URL }),
              let faces = CTFontManagerCreateFontDescriptorsFromURL(
                  url.deletingLastPathComponent().appendingPathComponent("SFCompact.ttf") as CFURL
              ) as? [CTFontDescriptor]
        else { return [:] }
        return Dictionary(faces.compactMap { face in
            (CTFontDescriptorCopyAttribute(face, kCTFontNameAttribute) as? String).map { ($0, face) }
        }, uniquingKeysWith: { first, _ in first })
    }()

    /// SF Compact Text at a named weight: the text optical size at any size, which spaces the letters wider than
    /// the display size that larger text gets by default.
    private static func compact(_ size: CGFloat, _ weight: String) -> CTFont? {
        let key = "\(weight) \(size)"
        if let font = compactFonts.withLock({ $0[key] }) { return font }
        guard let face = compactFaces[".SFCompact-" + weight.prefix(1).uppercased() + weight.dropFirst()] else { return nil }
        let font = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateCopyWithAttributes(face, [kCTFontOpticalSizeAttribute: 19] as CFDictionary), size, nil)
        compactFonts.withLock { $0[key] = font }
        return font
    }

    /// The fonts made so far, since the title is drawn again on every frame of a scroll through the sleeves.
    private static let compactFonts = Mutex<[String: CTFont]>([:])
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
            // The swipe across the front cover, which turns it over to its songs, and back to the cover. Its songs come
            // after the flow while they show.
            .accessibilityAction(named: flow.flippedID == nil ? "Tracks" : "Cover") {
                if flow.flippedID == nil { flow.showBack(true, id: front?.id) } else { flow.showBack(false, id: nil) }
            }
            .accessibilityAction(named: "Queue") { if let front { state.queueAlbum(front) } }
            // The same as the grid's sleeves. The album's sheet has them in its More menu too.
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
    let radius: CGFloat
    /// The styles drawn into its cover.
    let wear: SleeveWear
    let open: Bool
    let waiting: Bool

    static func == (a: Self, b: Self) -> Bool {
        a.album.id == b.album.id && a.album.coverSong?.id == b.album.coverSong?.id && a.side == b.side && a.radius == b.radius
            && a.wear == b.wear && a.open == b.open && a.waiting == b.waiting
    }

    var body: some View {
        ZStack {
            SleeveFlowShadow(width: side, height: side, corner: radius, blur: side * 0.035, y: side * 0.025)
            SongsSleeve(song: album.coverSong, side: side, open: open, shadow: false, radius: radius, wear: wear)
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
struct SleeveFlowShadow: View {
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

/// UIKit's pan over the whole flow, which riffles for a drag along it and turns the front cover over for a drag across
/// it. It waits for the swipes from the edges of the screen, which turn the page to the record, and stays off while the
/// glass controls or the search bar are open.
///
/// Where the finger touches down decides the rest: a drag along the flow riffles unless it starts on the back of a
/// turned cover, whose list scrolls instead. A drag across starts a turn on the front cover, or on the heading of the
/// back, and does nothing elsewhere, so the songs on the back keep their swipe buttons.
private struct SleeveFlowGesture: UIGestureRecognizerRepresentable {
    let layout: SleeveFlowLayout
    let flow: SleeveFlowModel
    let reduceMotion: Bool
    let enabled: () -> Bool
    /// What a touch that starts at a point of the flow can do.
    let zone: (CGPoint) -> SleeveFlowZone
    /// The album in front, which a turn starts on.
    let frontID: () -> String?
    /// A point of the flow, in its own coordinates.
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
        coordinator.vertical = layout.vertical
        coordinator.enabled = enabled
        coordinator.reduceMotion = reduceMotion
        coordinator.zone = zone
        recognizer.onDown = { [flow, layout, zone] time, point in
            // A touch on the back of a turned cover belongs to its list, and the flow stays as it is.
            switch zone(coordinator.converter.convert(globalPoint: point)) {
            case .back, .backHeading: return
            case .front, .outside: flow.touchDown(at: time, screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum)
            }
        }
        recognizer.onTap = { [tap] point in tap(coordinator.converter.convert(globalPoint: point)) }
        recognizer.onLongPress = { [longPress] point in longPress(coordinator.converter.convert(globalPoint: point)) }
        recognizer.onFinish = { [flow] in flow.settle() }
    }

    func handleUIGestureRecognizerAction(_ recognizer: SleeveFlowRecognizer, context: Context) {
        let coordinator = context.coordinator
        let vertical = coordinator.vertical
        let translation = recognizer.translation(in: recognizer.view)
        if coordinator.turning { return turn(recognizer, coordinator, translation: translation) }
        let along = vertical ? translation.y : translation.x
        switch recognizer.state {
        case .began:
            // The pan starts once the finger has moved a little, which isn't applied, so the flow doesn't jump.
            coordinator.along = along
            let moved = recognizer.moved
            flow.start(after: Double(vertical ? moved.y : moved.x), at: recognizer.touchTime)
        case .changed:
            let delta = along - coordinator.along
            coordinator.along = along
            // A finger that moves up or left brings the next albums to the front.
            flow.drag(-Double(delta), at: recognizer.touchTime)
            noteSide(recognizer, coordinator)
        case .ended:
            flow.release(at: recognizer.touchTime)
            noteSide(recognizer, coordinator)
        case .cancelled, .failed:
            flow.settle()
        default:
            break
        }
    }

    /// A drag across the cover turns it: across the column's cover from left to right, or up the row's cover, as the
    /// riffle there takes the drags from side to side. The share of the cover's side that the finger moved sets the turn.
    private func turn(_ recognizer: SleeveFlowRecognizer, _ coordinator: Coordinator, translation: CGPoint) {
        let across = coordinator.vertical ? translation.x : -translation.y
        switch recognizer.state {
        case .began:
            // As with the riffle, the first few points aren't applied, so the cover doesn't jump.
            coordinator.across = across
            guard let id = flow.flippedID ?? frontID() else { return }
            flow.settle()
            flow.beginFlip(id: id, at: recognizer.touchTime)
        case .changed:
            flow.dragFlip(Double((across - coordinator.across) / max(layout.side, 1)), at: recognizer.touchTime)
        case .ended:
            flow.releaseFlip(at: recognizer.touchTime)
        case .cancelled, .failed:
            flow.releaseFlip()
        default:
            break
        }
    }

    /// The title goes to the part of the sleeve away from where the finger has mostly been during this drag.
    private func noteSide(_ recognizer: SleeveFlowRecognizer, _ coordinator: Coordinator) {
        guard coordinator.vertical, let x = recognizer.averageX, let width = recognizer.view?.window?.bounds.width else { return }
        flow.noteDrag(averageX: Double(x), width: Double(width), reduceMotion: coordinator.reduceMotion)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let converter: CoordinateSpaceConverter
        var vertical = true
        var reduceMotion = false
        var enabled: () -> Bool = { true }
        var zone: (CGPoint) -> SleeveFlowZone = { _ in .outside }
        var along: CGFloat = 0
        var across: CGFloat = 0
        /// This drag turns the cover rather than riffling.
        var turning = false

        init(converter: CoordinateSpaceConverter) {
            self.converter = converter
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? SleeveFlowRecognizer else { return true }
            turning = false
            guard enabled() else { return false }
            let t = pan.moved
            let along = vertical ? abs(t.y) > abs(t.x) : abs(t.x) > abs(t.y)
            switch zone(converter.convert(globalPoint: pan.startPoint)) {
            case .back:
                return false
            case .backHeading:
                turning = !along
                return turning
            case .front:
                turning = !along
                return true
            case .outside:
                return along
            }
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            other is UIScreenEdgePanGestureRecognizer
        }
    }
}

/// A pan that also says when a finger touches down, taps, long presses and lets go, with the time of each touch, so
/// the flow can stop under the finger and measure its speed, and where the touches of a drag lie on average.
final class SleeveFlowRecognizer: UIPanGestureRecognizer {
    /// The time of the touch and where it touched down in the window.
    var onDown: ((TimeInterval, CGPoint) -> Void)?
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
    /// The average horizontal place of the touch events since the finger touched down, in the window.
    var averageX: CGFloat? { touches > 0 ? sumX / CGFloat(touches) : nil }

    /// Where the finger touched down, in the window.
    var startPoint: CGPoint { start }

    private var start: CGPoint = .zero
    private var travelled: CGFloat = 0
    private var pressed = false
    private var pressTimer: Timer?
    private var sumX: CGFloat = 0
    private var touches = 0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard let touch = touches.first, (event.allTouches?.count ?? 1) == 1 else { return }
        start = touch.location(in: nil)
        moved = .zero
        travelled = 0
        pressed = false
        sumX = start.x
        self.touches = 1
        touchTime = touch.timestamp
        onDown?(touch.timestamp, start)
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
            sumX += p.x
            self.touches += 1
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
        // The finger stays down after a long press, and moving it then does nothing until it lifts.
        state = .failed
    }

    private func cancelPress() {
        pressTimer?.invalidate()
        pressTimer = nil
    }
}
