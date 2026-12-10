import SwiftUI
import UIKit

/// A skip made with a swipe or a double tap. The title and the record fly off the way the finger went, at the speed
/// that the finger let them go and faster from there, smearing sideways until they vanish at the edge of the screen.
/// The next song's title and record then come in from the other side, fast at first, and settle without a bounce,
/// like a spring with heavy damping.
///
/// The ring of keys shrinks at the same time: its inner edge closes in on its outer edge until only a line is left,
/// turning a little the way the record went, and the line fades away. The next song's ring grows back inwards from
/// that line and turns into place like a dial.
///
/// The flight is worked out from the time that passed since it started, in the timelines that draw the title, the
/// record and the ring, rather than with SwiftUI's animations: the song changes a moment after the skip starts, and the
/// views have to keep showing the song that leaves until it is gone, then switch to the one that comes in.
struct SkipFlight: Equatable {
    let id: Int
    /// -1 when they leave to the left, for the next song; 1 when they leave to the right, for the previous one.
    let way: CGFloat
    let clock: FlightClock
    /// What the title, the record and the ring showed when the skip started, which they keep until they are gone.
    let title: String
    let artist: String?
    let cover: UIImage?
    let key: MusicKey?
    let shift: Int
    /// Where the title and the record were when the finger lifted, so that the one that the finger dragged leaves
    /// from there.
    let titleFrom: CGFloat
    let recordFrom: CGFloat
    /// How fast the finger moved the way of the skip when it lifted, in points per second: 0 for a double tap.
    let speed: CGFloat
    /// How far towards the edge the finger had slid them when it lifted (`SkipDrag.fade`), and the ring as the slide
    /// left it, so that the flight goes on from the smear, the fade and the ring that the finger made: 0 and `.rest`
    /// for a double tap.
    var fade: Double = 0
    var ringFrom: RingPose = .rest
    /// The skip before this one, while its song was still coming in, and how far into it this one started, so that
    /// this one leaves from where that song was.
    let before: [SkipFlight]
    let beforeAt: TimeInterval

    /// How long the old title and record take to leave.
    var leaving: TimeInterval { clock.leaving }
    /// The ring takes a little longer than a fast record to shrink away, so that the shrinking can be seen.
    var ringLeaving: TimeInterval { max(leaving, 0.22) }
    /// Long enough for everything to settle within a fraction of a point from as far as the record comes from.
    var duration: TimeInterval { ringLeaving + 0.9 }

    /// The distance that the timing of a fly-off is worked out for: about how far a record goes before it vanishes.
    private static let reach: CGFloat = 320
    /// A double tap or a slow slide still sends the record off at this speed, in points per second.
    private static let slowest: CGFloat = 1000

    /// How long a fly-off lasts when the finger let go at `speed`. It starts at that speed and ends close to twice as
    /// fast, over `reach`.
    static func leaving(speed: CGFloat) -> TimeInterval {
        let start = max(speed, slowest)
        let end = max(start * 1.8, 2800)
        return min(0.2, max(0.06, Double(2 * reach / (start + end))))
    }

    /// How fast the next ones settle: the distance left shrinks by a factor of e every 1/settle seconds. A critically
    /// damped spring that starts with this speed towards its rest never overshoots.
    static let settle: Double = 10
    /// The ring turns into place a little slower than the record comes in, like a dial that a hand let go of.
    static let ringSettle: Double = 8

    enum Part { case title, record }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    /// Done, or as good as done: the time is read from the last frame that was drawn.
    var settled: Bool { clock.elapsed >= duration }

    /// The same flight without the one before it.
    var alone: SkipFlight {
        SkipFlight(id: id, way: way, clock: clock, title: title, artist: artist, cover: cover, key: key, shift: shift,
                   titleFrom: titleFrom, recordFrom: recordFrom, speed: speed, fade: fade, ringFrom: ringFrom,
                   before: [], beforeAt: 0)
    }

    /// Where the title or the record is at `date`: `distance` is how far it goes before it vanishes, and `smear` is
    /// its longest motion blur on each side.
    func pose(of part: Part, at date: Date, distance: CGFloat, smear: CGFloat) -> FlightPose {
        pose(of: part, after: clock.elapsed(at: date), distance: distance, smear: smear)
    }

    private func pose(of part: Part, after t: TimeInterval, distance: CGFloat, smear: CGFloat) -> FlightPose {
        let carried = before.first.map { $0.pose(of: part, after: beforeAt, distance: distance, smear: smear).x } ?? 0
        let from = (part == .title ? titleFrom : recordFrom) + carried
        if t < leaving {
            let u = max(0, t / leaving)
            // It leaves at the speed that the finger let it go, or at a brisk speed after a double tap, and speeds up,
            // always over the whole distance from where the finger left it. `start` is that first speed as a part of
            // the average speed: along = start·u + (1 − start)·u² starts at that speed and ends at 2 − start.
            let start = min(1, max(0, Double(max(speed, Self.slowest)) * leaving / Double(distance)))
            let along = start * u + (1 - start) * u * u
            // The smear follows the speed of each moment, so a flick smears from the first frame.
            let pace = (start + 2 * (1 - start) * u) / (2 - start)
            // After a slide, it goes on from the smear and the fade that the slide left it with.
            let slid = SkipDrag.pose(x: from, fade: fade, smear: smear)
            return FlightPose(x: from + way * distance * along, smear: max(slid.smear * (1 - u), smear * pace * min(1, u * 6)),
                              opacity: slid.opacity * (1 - pow(u, 2.4)), leaving: true)
        }
        // The next one starts out about as fast as the old one left and slows down the closer it gets. Its smear fades
        // faster than the distance, as a motion blur would that follows the speed of each frame.
        let left = exp(-Self.settle * (t - leaving))
        let x = -way * distance * left
        guard abs(x) > 0.2 else { return .rest }
        return FlightPose(x: x, smear: smear * 0.85 * left * left, opacity: 1 - pow(left, 1.8), leaving: false)
    }

    /// How the ring of keys looks at `date`.
    func ringPose(at date: Date) -> RingPose {
        ringPose(after: clock.elapsed(at: date))
    }

    private func ringPose(after t: TimeInterval) -> RingPose {
        let from = (before.first.map { $0.ringPose(after: beforeAt) } ?? .rest).combined(with: ringFrom)
        if t < ringLeaving {
            let u = max(0, t / ringLeaving)
            // The inner edge closes in, slowly at first and faster as the record speeds away, and the line that is left
            // fades out at the end.
            let eased = u * u * (3 - 2 * u)
            return RingPose(
                collapse: from.collapse + (1 - from.collapse) * eased,
                rotation: from.rotation + Double(way) * 40 * u * u,
                opacity: from.opacity * (1 - pow(max(0, (u - 0.55) / 0.45), 1.5)),
                leaving: true
            )
        }
        // The next ring grows back from the line at the outer edge, and turns on the same way into place.
        let left = exp(-Self.ringSettle * (t - ringLeaving))
        guard left > 0.002 else { return .rest }
        return RingPose(collapse: left, rotation: -Double(way) * 110 * left, opacity: min(1, (1 - left) * 5), leaving: false)
    }
}

/// The time of a flight, counted from the frames that draw it. A frame that comes late, after the main thread was busy,
/// moves the flight on by one frame only: otherwise part of the flight is never seen, and the title or the record
/// jumps ahead.
///
/// Opening the next song keeps the main thread busy for a few frames, so the song changes once the old title and
/// record are gone, and the clock waits at the end of the fly-off until it did. The next ones then come in after
/// that pause instead of stopping on their way in.
final class FlightClock: @unchecked Sendable {
    /// How long the fly-off lasts, which is when the next song opens.
    let leaving: TimeInterval
    private var last: Date
    private(set) var elapsed: TimeInterval = 0
    /// When the next song started to open.
    var opened: Date?
    /// How long the clock waited for it, which is never more than `longestWait`.
    private var waited: TimeInterval = 0

    init(leaving: TimeInterval, start: Date = .now) {
        self.leaving = leaving
        last = start
    }

    /// The longest step between two frames: two frames at 60 Hz.
    private static let longestStep: TimeInterval = 1.0 / 30
    private static let longestWait: TimeInterval = 0.4

    func elapsed(at date: Date) -> TimeInterval {
        let step = date.timeIntervalSince(last)
        guard step > 0 else { return elapsed }
        last = date
        let next = elapsed + min(step, Self.longestStep)
        // A frame drawn just after the song started to open can still come before the busy part.
        let opening = opened.map { date.timeIntervalSince($0) < 0.03 } ?? true
        if next > leaving, opening, waited < Self.longestWait {
            waited += step
            elapsed = leaving
        } else {
            elapsed = next
        }
        return elapsed
    }
}

/// Where a flying title or record is drawn, how much it smears, and whether it still shows the song that leaves.
struct FlightPose {
    var x: CGFloat = 0
    var smear: CGFloat = 0
    var opacity: Double = 1
    var leaving = false

    static let rest = FlightPose()
}

/// How far the ring of keys has shrunk towards its outer edge (0 whole, 1 only a line), how far it turned in degrees
/// clockwise, and whether it still shows the keys of the song that leaves.
struct RingPose {
    var collapse: Double = 0
    var rotation: Double = 0
    var opacity: Double = 1
    var leaving = false

    static let rest = RingPose()

    /// Two poses at once, such as a slide that starts while the last skip's ring still turns into place.
    func combined(with other: RingPose) -> RingPose {
        RingPose(collapse: max(collapse, other.collapse), rotation: rotation + other.rotation,
                 opacity: opacity * other.opacity, leaving: leaving || other.leaving)
    }
}

/// A finger that slides the title or the record sideways. Both follow it together, and the ring of keys goes with
/// them. The further the finger is from where it started, against the distance from the middle of the face to its
/// edge (`reach`), the more the title and the record smear and fade, and the more the ring shrinks towards its outer
/// edge, as they do in a skip. At the edge they are gone. Moving the finger back undoes all of it, and a slide that
/// doesn't skip springs back to the middle without a bounce.
struct SkipDrag {
    /// How far the finger moved them, in points.
    var x: CGFloat = 0
    /// After a slide that didn't skip: where they spring back from, and when.
    var back: (from: CGFloat, at: Date)?

    var active: Bool { x != 0 || back != nil }

    /// How fast they spring back: a critically damped spring with this rate per second.
    private static let returnRate: Double = 20

    func x(at date: Date) -> CGFloat {
        guard let back else { return x }
        let k = Self.returnRate * max(0, date.timeIntervalSince(back.at))
        return back.from * CGFloat((1 + k) * exp(-k))
    }

    /// How far along the way to the edge `x` is, from 0 in the middle to 1 at the edge.
    static func fade(x: CGFloat, reach: CGFloat) -> Double { min(1, Double(abs(x) / max(reach, 1))) }

    static func pose(x: CGFloat, fade p: Double, smear: CGFloat) -> FlightPose {
        // The smear builds up late, so the record and the title stay sharp while the finger is near the middle.
        FlightPose(x: x, smear: smear * 0.8 * CGFloat(p * p), opacity: 1 - p * p)
    }

    static func ringPose(x: CGFloat, reach: CGFloat) -> RingPose {
        let p = fade(x: x, reach: reach)
        return RingPose(collapse: p * p * (3 - 2 * p), rotation: (x < 0 ? -40 : 40) * p * p,
                        opacity: 1 - pow(max(0, (p - 0.55) / 0.45), 1.5))
    }
}

/// Draws a view at a pose of its flight, smeared sideways by MotionBlur.metal. `reach` is the longest smear: the view
/// is padded by it, so that the smear spreads past its edges instead of being cut off there.
struct FlightEffect: ViewModifier {
    let pose: FlightPose
    let reach: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, reach)
            .layerEffect(ShaderLibrary.motionBlur(.float(pose.smear)), maxSampleOffset: CGSize(width: reach, height: 0),
                         isEnabled: pose.smear >= 0.5)
            .padding(.horizontal, -reach)
            .opacity(pose.opacity)
            .offset(x: pose.x)
    }
}
