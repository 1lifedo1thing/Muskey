import QuartzCore
import SwiftUI

// MARK: Turn

/// The turn of the riffle's front cover over to its back and again, in degrees: 0 shows the front, 180 or -180 the
/// back. A drag across half of the cover turns it a third of the way round, past edge-on, so a short swipe is enough.
/// On release it springs on to the next face when it was turned more than half way or flicked, and back otherwise.
struct CoverFlipMotion {
    /// Degrees of turn for a drag across the whole side of the cover.
    static let degreesPerSide: Double = 240
    /// Degrees a second from which a release completes the turn, wherever the cover stands.
    static let flick: Double = 300
    /// The spring that settles the cover, with a little bounce, like a card that lands.
    static let omega: Double = 15
    static let damping: Double = 0.78

    private(set) var angle: Double = 0
    private(set) var vel: Double = 0
    private(set) var target: Double = 0
    private(set) var dragging = false
    private(set) var moving = false
    /// The face that the cover showed when the finger caught it, in half turns.
    private var face: Double = 0
    private var start: Double = 0
    private var samples: [(time: Double, angle: Double)] = []

    private var radians: Double { angle * .pi / 180 }
    var showsBack: Bool { cos(radians) < 0 }
    /// The share of the way from the front to the back, for the crossfade of Reduce Motion.
    var progress: Double { (1 - cos(radians)) / 2 }
    /// Turned to the back and standing still.
    var restsOnBack: Bool { !dragging && !moving && abs(abs(angle) - 180) < 0.01 }
    /// Turned to the back, or landing there within a few degrees, where its list takes touches. The spring's last
    /// bounce would otherwise hold back a tap that comes as soon as the back looks still.
    var landedOnBack: Bool { !dragging && abs(abs(angle) - 180) < 6 && (abs(target) == 180 || !moving) }
    var restsOnFront: Bool { !dragging && !moving && angle == 0 }

    /// The finger catches the cover, also in the middle of a turn, which then stops under it.
    mutating func begin(at time: Double) {
        dragging = true
        moving = false
        vel = 0
        start = angle
        face = (angle / 180).rounded()
        samples = [(time, angle)]
    }

    /// The finger moved `share` of the cover's side since it caught the cover: positive to the right in a column, and
    /// up in a row. The cover turns at most half way round from the face it showed.
    mutating func drag(_ share: Double, at time: Double) {
        guard dragging else { return }
        angle = min(max(start + share * Self.degreesPerSide, (face - 1) * 180), (face + 1) * 180)
        samples.append((time, angle))
        while samples.count > 2, time - samples[0].time > 0.1 {
            samples.removeFirst()
        }
    }

    /// The finger lifts at `time`, with the speed of the last tenth of a second.
    mutating func release(at time: Double) {
        var v = 0.0
        if samples.count >= 2, let end = samples.last, time - end.time < 0.07 {
            let dt = end.time - samples[0].time
            if dt > 0.008 { v = (end.angle - samples[0].angle) / dt }
        }
        release(velocity: v)
    }

    mutating func release(velocity v: Double) {
        dragging = false
        let turned = angle - face * 180
        if abs(v) > Self.flick {
            // A flick turns the cover over in its direction. One against a turn that is well under way takes it back.
            target = v * turned >= 0 || abs(turned) < 30 ? (face + (v > 0 ? 1 : -1)) * 180 : face * 180
        } else {
            target = (angle / 180).rounded() * 180
        }
        vel = v
        moving = true
    }

    /// Turns the cover to its back or its front with the spring, as VoiceOver's actions do, turning the way that
    /// `direction` points.
    mutating func turn(toBack back: Bool, direction: Double = 1) {
        dragging = false
        target = back ? (showsBack ? (angle >= 0 ? 180 : -180) : (direction >= 0 ? 180 : -180)) : (angle / 360).rounded() * 360
        moving = target != angle
    }

    /// Stands at an angle at once, for Reduce Motion's end of a turn and for screenshots.
    mutating func set(_ degrees: Double) {
        angle = degrees
        target = degrees
        vel = 0
        dragging = false
        moving = false
    }

    /// Moves on by `dt` seconds. Returns whether the cover still turns.
    @discardableResult
    mutating func step(_ dt: Double) -> Bool {
        guard moving else { return false }
        var left = dt
        while left > 0 {
            let h = min(left, 1.0 / 240)
            vel += (-Self.omega * Self.omega * (angle - target) - 2 * Self.damping * Self.omega * vel) * h
            angle += vel * h
            left -= h
        }
        if abs(angle - target) < 0.05, abs(vel) < 1 {
            // A whole turn round is the front again, so the next turn starts from 0 or from one side of the back.
            angle = remainder(target, 360)
            if angle == -0 { angle = 0 }
            target = angle
            vel = 0
            moving = false
        }
        return moving
    }
}

extension SleeveFlowGeometry {
    /// The front sleeve turned by `degrees` about its vertical middle in a column, or its horizontal middle in a row,
    /// seen through the same perspective as the flow. Positive turns bring the left edge toward the eye in a column,
    /// and the bottom edge in a row. The result is flattened, so the flow's own perspective after it doesn't apply to
    /// its depth a second time.
    func turn(_ degrees: Double) -> CATransform3D {
        guard remainder(degrees, 360) != 0 else { return CATransform3DIdentity }
        let half = Double(side) / 2, radians = degrees * .pi / 180
        var m = CATransform3DMakeTranslation(-half, -half, 0)
        m = CATransform3DConcat(m, vertical ? CATransform3DMakeRotation(radians, 0, 1, 0) : CATransform3DMakeRotation(radians, 1, 0, 0))
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / (2.8 * Double(side))
        m = CATransform3DConcat(m, perspective)
        var flat = CATransform3DIdentity
        flat.m33 = 0
        m = CATransform3DConcat(m, flat)
        return CATransform3DConcat(m, CATransform3DMakeTranslation(half, half, 0))
    }
}

// MARK: Back

/// Where a touch on the flow starts: on the front cover, on the heading of its back or the list under it while it is
/// turned over, or elsewhere, on the stacks.
enum SleeveFlowZone {
    case front, backHeading, back, outside
}

/// The back of the riffle's front cover, turned over: the album's title, its artist with Play, Queue and More, and its
/// songs in a list that scrolls inside the cover, over the cover blurred under a veil. Built only for the cover that is
/// turned, and drawn with the same turn and place as its front, which the sleeves draw.
struct SleeveFlowBack: View {
    let album: Album
    let index: Int
    let flow: SleeveFlowModel
    let layout: SleeveFlowLayout
    let state: SongsState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let angle = flow.turn
        let radians = angle * .pi / 180
        let geometry = layout.geometry
        let placement = geometry.place(Double(index) - flow.pos)
        let shows = cos(radians) < 0
        let ready = flow.backReady
        let transform = reduceMotion ? placement.transform : CATransform3DConcat(geometry.turn(angle - 180), placement.transform)
        SleeveFlowBackContent(album: album, side: layout.side, radius: layout.radius, state: state, flow: flow)
            .overlay {
                // Shaded as it turns edge-on, like the front.
                if !reduceMotion, !ready {
                    RoundedRectangle(cornerRadius: layout.radius, style: .continuous)
                        .fill(.black.opacity(abs(sin(radians)) * 0.35 + placement.shade))
                        .allowsHitTesting(false)
                }
            }
            .projectionEffect(ProjectionTransform(transform))
            .opacity(reduceMotion ? (1 - cos(radians)) / 2 : shows ? placement.opacity : 0)
            // The list scrolls and its songs play once the cover stands still on its back.
            .allowsHitTesting(ready)
            .accessibilityHidden(!shows)
            .offset(x: layout.front.minX, y: layout.front.minY)
    }
}

/// The back's contents, which only change with the album, so a frame of the turn moves them without building the
/// list again.
private struct SleeveFlowBackContent: View {
    let album: Album
    let side: CGFloat
    let radius: CGFloat
    let state: SongsState
    let flow: SleeveFlowModel
    @Environment(AppModel.self) private var model
    @State private var image: UIImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let inset = max(16, (side * 0.055).rounded())
        let cover = image ?? album.coverSong.flatMap(model.artwork.cachedThumbnail)
        ZStack {
            SleeveFlowShadow(width: side, height: side, corner: radius, blur: side * 0.035, y: side * 0.025)
            VStack(alignment: .leading, spacing: 0) {
                SongsAlbumTitle(album: album, state: state, titleID: "cover-back-title")
                    .padding(.horizontal, inset)
                    .padding(.top, inset)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // A swipe across the heading turns the cover back, since a swipe across a song shows its buttons.
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { flow.backHeading = $0 }
                Rectangle()
                    .fill(Theme.ink.opacity(0.14))
                    .frame(height: 1)
                    .padding(.horizontal, inset)
                List {
                    SongsAlbumSongs(album: album, state: state, rowBackground: .clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: inset))
                        .listRowSeparatorTint(Theme.ink.opacity(0.1))
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.hidden)
                .environment(\.defaultMinListRowHeight, 40)
                .contentMargins(.vertical, 6, for: .scrollContent)
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                                           .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
            }
            .frame(width: side, height: side)
            .background { CoverBackdrop(cover: cover, size: side) }
            .clipShape(shape)
            // The paper edge of the front.
            .overlay { shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.75) }
        }
        .frame(width: side, height: side)
        .task(id: model.coverRequest(album.coverSong)) {
            guard let song = album.coverSong else { return }
            image = await model.artwork.thumbnail(for: song)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tracks")
        .accessibilityIdentifier("cover-back")
    }
}
