import SwiftUI

/// Where the lines of the lyrics start beside the ring: level with its middle they keep the most room from it, and
/// above and below it they come closer to its middle, along a circle a little larger than the ring.
struct LyricsCurve: Equatable {
    /// The middle of the ring, in the lyrics' own coordinates.
    var centre: CGPoint
    /// The circle that the lines start on, around the middle of the ring.
    var radius: CGFloat
    /// The least room between the middle of the ring and the start of a line, for the lines past the ring's top and
    /// bottom.
    var least: CGFloat

    /// The coordinate space of the lyrics' band, which the lines read their height in.
    static let space = "padLyrics"

    /// Where a line whose middle is `y` points from the top of the band starts.
    func indent(_ y: CGFloat) -> CGFloat {
        let dy = y - centre.y
        let along = abs(dy) < radius ? (radius * radius - dy * dy).squareRoot() : 0
        return centre.x + max(least, along)
    }

    /// The room that a line wraps in: the band less the indent level with the ring's middle, the largest one, so a line
    /// keeps its breaks as it scrolls past the ring.
    func lineWidth(in width: CGFloat) -> CGFloat {
        max(120, width - centre.x - radius - 12)
    }
}

extension EnvironmentValues {
    /// The curve that the lines of the lyrics start on, beside the record in a wide window, or nil on the disc.
    @Entry var lyricsCurve: LyricsCurve?
    /// The size of the lyrics on the disc or beside it and over the full screen, in a wide window, or nil for the
    /// iPhone's sizes.
    @Entry var lyricsFont: CGFloat?
}

/// The lyrics beside the record in a window wider than tall: the lines start along a circle around the ring, with the
/// current line level with the ring's middle and the furthest from it. A tap away from the lines plays or pauses, a tap
/// on a line plays the song from it, and a pinch out zooms into the full screen lyrics.
struct PadLyrics: View {
    @Environment(AppModel.self) private var model
    @Environment(\.lyricsPinch) private var pinch
    let ui: PlayerUI
    let layout: PadSideLayout

    var body: some View {
        GeometryReader { space in
            let size = space.size
            // The tracks are a square card in the ring's place, which the lines keep clear of in a straight column.
            let radius = layout.disc / 2 + 40
            let curve = LyricsCurve(centre: CGPoint(x: 0, y: size.height / 2), radius: radius,
                                    least: model.discFace == .tracks ? radius : layout.disc * 0.23)
            let zoom = CGPoint(x: curve.indent(curve.centre.y), y: curve.centre.y)
            LyricsContent(ui: ui, width: size.width, height: size.height)
                .environment(\.lyricsCurve, curve)
                .coordinateSpace(.named(LyricsCurve.space))
                .contentShape(Rectangle())
                .onTapGesture { playPause(model.player) }
                .scaleEffect(pinch, anchor: UnitPoint(x: zoom.x / max(1, size.width), y: zoom.y / max(1, size.height)))
                // Read outside the pinch's scale, which only draws the lyrics larger. The zoom to the full screen keeps
                // the start of the current line in place, which the curve moves away from the band's edge.
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(LyricsLayout.zoomSpace)) } action: { frame in
                    ui.discLyricsFrame = frame
                    ui.discZoomPoint = CGPoint(x: frame.minX + zoom.x, y: frame.minY + zoom.y)
                }
                .simultaneousGesture(
                    MagnifyGesture(minimumScaleDelta: 0.04)
                        .onChanged { ui.pinchChanged($0.magnification) }
                        .onEnded { ui.pinchEnded($0.magnification, velocity: $0.velocity) }
                )
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("lyrics")
                .accessibilityAction(named: "Fill screen") { ui.setLyricsFull(true) }
        }
        .animation(.spring(duration: 0.45, bounce: 0), value: model.discFace)
    }
}
