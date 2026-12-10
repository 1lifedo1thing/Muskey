import SwiftUI
import UIKit

/// A skip made with a swipe or a double tap. The title and the record fly off the way the finger went, faster and
/// faster, smearing sideways until they vanish at the edge of the screen. The next song's title and record then come
/// in from the other side, fast at first, and settle slowly without a bounce, like a spring with heavy damping.
///
/// The flight is worked out from the time that passed since it started, in the timelines that draw the title and the
/// record, rather than with SwiftUI's animations: the song changes a moment after the skip starts, and the views have
/// to keep showing the song that leaves until it is gone, then switch to the one that comes in.
struct SkipFlight: Equatable {
    let id: Int
    /// -1 when they leave to the left, for the next song; 1 when they leave to the right, for the previous one.
    let way: CGFloat
    let clock: FlightClock
    /// What the title and the record showed when the skip started, which they keep until they are gone.
    let title: String
    let artist: String?
    let cover: UIImage?
    /// Where the title and the record were when the finger lifted, so that the one that the finger dragged leaves
    /// from there.
    let titleFrom: CGFloat
    let recordFrom: CGFloat
    /// The skip before this one, while its song was still coming in, and how far into it this one started, so that
    /// this one leaves from where that song was.
    let before: [SkipFlight]
    let beforeAt: TimeInterval

    /// How long the old title and record take to leave.
    static let leaving: TimeInterval = 0.2
    /// How fast the next ones settle: the distance left shrinks by a factor of e every 1/settle seconds. A critically
    /// damped spring that starts with this speed towards its rest never overshoots.
    static let settle: Double = 6.5
    /// Long enough to settle within a fraction of a point from as far as the record comes from.
    static let duration: TimeInterval = leaving + 1.2

    enum Part { case title, record }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    /// Done, or as good as done: the time is read from the last frame that was drawn.
    var settled: Bool { clock.elapsed >= Self.duration }

    /// The same flight without the one before it.
    var alone: SkipFlight {
        SkipFlight(id: id, way: way, clock: clock, title: title, artist: artist, cover: cover, titleFrom: titleFrom,
                   recordFrom: recordFrom, before: [], beforeAt: 0)
    }

    /// Where the title or the record is at `date`: `distance` is how far it goes before it vanishes, and `smear` is
    /// its longest motion blur on each side.
    func pose(of part: Part, at date: Date, distance: CGFloat, smear: CGFloat) -> FlightPose {
        pose(of: part, after: clock.elapsed(at: date), distance: distance, smear: smear)
    }

    private func pose(of part: Part, after t: TimeInterval, distance: CGFloat, smear: CGFloat) -> FlightPose {
        let carried = before.first.map { $0.pose(of: part, after: beforeAt, distance: distance, smear: smear).x } ?? 0
        let from = (part == .title ? titleFrom : recordFrom) + carried
        if t < Self.leaving {
            let u = max(0, t / Self.leaving)
            // It leaves at about the speed of a swipe and speeds up, always over the whole distance from where the
            // finger left it, so that a long drag doesn't leave it only a short and slow way to go. The smear grows
            // with the speed, and it fades out as it reaches the edge.
            let along = 0.35 * u + 0.65 * u * u
            return FlightPose(x: from + way * distance * along, smear: smear * pow(u, 1.6), opacity: 1 - pow(u, 2.4), leaving: true)
        }
        // The next one starts out about as fast as the old one left and slows down the closer it gets. Its smear fades
        // faster than the distance, as a motion blur would that follows the speed of each frame.
        let left = exp(-Self.settle * (t - Self.leaving))
        let x = -way * distance * left
        guard abs(x) > 0.2 else { return .rest }
        return FlightPose(x: x, smear: smear * 0.85 * left * left, opacity: 1 - pow(left, 1.8), leaving: false)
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
    private var last: Date
    private(set) var elapsed: TimeInterval = 0
    /// When the next song started to open.
    var opened: Date?
    /// How long the clock waited for it, which is never more than `longestWait`.
    private var waited: TimeInterval = 0

    init(start: Date = .now) { last = start }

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
        if next > SkipFlight.leaving, opening, waited < Self.longestWait {
            waited += step
            elapsed = SkipFlight.leaving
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
