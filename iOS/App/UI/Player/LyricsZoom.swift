import SwiftUI

/// Where the lyrics keep their current line and how large they draw it, on the disc and over the full screen. The zoom
/// between the two reads it to keep that line in place.
enum LyricsLayout {
    static func fontSize(full: Bool) -> CGFloat { full ? 24 : 21 }

    /// Over the full screen of a wide window, the lines keep to a column about as wide as a page of a book.
    static func margin(width: CGFloat, full: Bool) -> CGFloat { full ? max(24, ((width - 860) / 2).rounded()) : width * 0.07 }

    /// The current line sits in the upper third, so the lines that come next have room below it. Over the full screen
    /// it sits higher, since there are more lines to come below it.
    static func anchor(full: Bool) -> UnitPoint { UnitPoint(x: 0.5, y: full ? 0.26 : 0.36) }

    /// How much larger the full screen draws a line than the disc does.
    static var zoomScale: CGFloat { fontSize(full: true) / fontSize(full: false) }

    /// The point of the line that the zoom keeps in place: its leading edge, at the height where the lyrics keep the
    /// current line, in the lyrics' `frame`. Lines are laid out from their leading edge, so that point is the same
    /// word on the disc and over the full screen, however the lines wrap.
    static func zoomPoint(in frame: CGRect, full: Bool) -> CGPoint {
        CGPoint(x: frame.minX + margin(width: frame.width, full: full), y: frame.minY + frame.height * anchor(full: full).y)
    }

    /// The coordinate space of each face of the zoom before the zoom moves it, which is the room that both faces fill.
    static let zoomSpace = "lyricsZoom"
}

/// The zoom between the lyrics on the disc and the full screen lyrics, after a pinch, the ✕ or Fill screen. It works
/// like a camera that zooms on the line in the middle of the lyrics: that line stays under the zoom and grows from its
/// place on the disc into its place over the full screen, and everything else grows around it. The face that leaves
/// fades out and the one that comes fades in, both drawn at the same scale around the same line, so the line looks like
/// one line that grows. A zoom blur streaks everything away from that line while it moves, and is gone at both ends.
///
/// `progress` is 0 on the disc and 1 over the full screen, and SwiftUI animates it, so every frame of the zoom lays both
/// faces out again with the progress of that frame. The face that comes in opens on the line that the other face showed
/// (`PlayerUI.zoomLine`), so it never scrolls there.
///
/// `pinch` is the scale that a pinch left the lyrics at, which goes back to 1 during the zoom. It is animated here with
/// the progress and handed to the faces in the environment (`lyricsPinch`): the faces are laid out again on every frame
/// of the zoom without an animation, so a pinch scale that they animated themselves jumped back to 1 at the start.
struct LyricsZoom<Disc: View, Full: View>: View, Animatable {
    /// A wide window draws the lyrics at one size beside the record and over the full screen.
    @Environment(\.lyricsFont) private var font
    let ui: PlayerUI
    var progress: CGFloat
    var pinch: CGFloat
    let disc: Disc
    let full: Full

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(progress, pinch) }
        set { (progress, pinch) = (newValue.first, newValue.second) }
    }

    /// The full screen lyrics start a little under the top row.
    static var fullTop: CGFloat { 8 }

    var body: some View {
        GeometryReader { room in
            let size = room.size
            let u = progress
            // The dock turns thinner over the full screen lyrics, which makes the room taller as soon as the zoom
            // starts or ends. The face that leaves keeps the room that it had when the zoom started, from the top, so
            // it isn't laid out again in the middle of the zoom, which moved the whole disc down at its first frame.
            // The face that comes in is laid out while it is still hidden.
            let leaving = ui.leavingRoom
            let discSize = (ui.lyricsFull ? leaving : nil) ?? size
            let fullSize = (ui.lyricsFull ? nil : leaving) ?? size
            let discFrame = ui.discLyricsFrame ?? Self.estimatedDisc(in: discSize)
            let fullFrame = CGRect(x: 0, y: Self.fullTop, width: fullSize.width, height: max(1, fullSize.height - Self.fullTop))
            let from = ui.discZoomPoint ?? LyricsLayout.zoomPoint(in: discFrame, full: false)
            let to = LyricsLayout.zoomPoint(in: fullFrame, full: true)
            let discFont = font ?? LyricsLayout.fontSize(full: false)
            let fullFont = font ?? LyricsLayout.fontSize(full: true)
            let k = fullFont / discFont
            // The scale of the disc's face: 1 on the disc, and as large as the full screen draws the lines at the end.
            let scale = 1 + (k - 1) * u
            // Where the line under the zoom is now, on its way from the disc to its place over the full screen.
            let point = CGPoint(x: from.x + (to.x - from.x) * u, y: from.y + (to.y - from.y) * u)
            let blur = Self.blur(u)
            // The streaks start from the middle of the first row of the line under the zoom, so they spread evenly
            // to both sides.
            let discBlur = CGPoint(x: discFrame.midX, y: from.y + discFont * 0.75)
            let fullBlur = CGPoint(x: fullFrame.midX, y: to.y + fullFont * 0.75)
            ZStack(alignment: .topLeading) {
                if u < 0.999 {
                    disc
                        .frame(width: discSize.width, height: discSize.height)
                        .coordinateSpace(.named(LyricsLayout.zoomSpace))
                        .environment(\.lyricsZoomBlur, LyricsZoomBlur(center: discBlur, strength: blur))
                        .scaleEffect(scale, anchor: Self.unit(from, in: discSize))
                        .offset(x: point.x - from.x, y: point.y - from.y)
                        .opacity(Self.discOpacity(u))
                        .allowsHitTesting(u < 0.001)
                        .transition(.identity)
                }
                if u > 0.001 {
                    full
                        .padding(.top, Self.fullTop)
                        .frame(width: fullSize.width, height: fullSize.height)
                        .coordinateSpace(.named(LyricsLayout.zoomSpace))
                        .environment(\.lyricsZoomBlur, LyricsZoomBlur(center: fullBlur, strength: blur))
                        .scaleEffect(scale / k, anchor: Self.unit(to, in: fullSize))
                        .offset(x: point.x - to.x, y: point.y - to.y)
                        .opacity(Self.fullOpacity(u))
                        .allowsHitTesting(u > 0.999)
                        .transition(.identity)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .environment(\.lyricsPinch, pinch)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { ui.lyricsRoom = $0 }
        }
        .task { await LyricsZoomShader.compile() }
    }

    private static func unit(_ point: CGPoint, in size: CGSize) -> UnitPoint {
        UnitPoint(x: point.x / max(1, size.width), y: point.y / max(1, size.height))
    }

    /// The faces cross over in the middle of the zoom, where the blur is strongest, so the lines that wrap differently
    /// on the disc and over the full screen are never seen twice while they are sharp. Each face is still mostly there
    /// while the other is, so the line under the zoom never fades, and the face that comes in has a few frames to lay
    /// out before it shows.
    private static func discOpacity(_ u: CGFloat) -> Double { 1 - smoothstep(0.32, 0.7, u) }
    private static func fullOpacity(_ u: CGFloat) -> Double { smoothstep(0.28, 0.64, u) }

    /// The length of the streaks as a share of their distance to the line under the zoom: none at rest, the longest in
    /// the middle of the zoom.
    private static func blur(_ u: CGFloat) -> CGFloat {
        let t = min(1, max(0, u))
        return 0.09 * sin(.pi * t)
    }

    private static func smoothstep(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat) -> Double {
        let t = min(1, max(0, (x - a) / (b - a)))
        return Double(t * t * (3 - 2 * t))
    }

    /// Before the disc was ever laid out (the app opened on the full screen lyrics), a square about where the disc sits.
    private static func estimatedDisc(in size: CGSize) -> CGRect {
        let side = min(340, size.width * 0.92)
        return CGRect(x: (size.width - side) / 2, y: size.height * 0.1, width: side, height: side)
    }
}

/// The zoom blur that the faces of `LyricsZoom` draw while it runs: its centre in the face's coordinate space
/// (`LyricsLayout.zoomSpace`), and the length of the streaks as a share of their distance to it.
struct LyricsZoomBlur: Equatable, Sendable {
    var center: CGPoint = .zero
    var strength: CGFloat = 0
}

extension EnvironmentValues {
    @Entry var lyricsZoomBlur = LyricsZoomBlur()
    /// The scale of a pinch on the lyrics in this frame (`PlayerUI.pinch`, animated by LyricsZoom).
    @Entry var lyricsPinch: CGFloat = 1
}

/// The first zoom after an install stalled for a third of a second while the blur's shader was compiled, and the zoom
/// jumped to its end in that time. The shader is compiled once the lyrics show, well before a zoom needs it.
@MainActor enum LyricsZoomShader {
    private static var compiled = false

    static func compile() async {
        guard !compiled else { return }
        compiled = true
        try? await ShaderLibrary.lyricsZoomBlur(.float2(0, 0), .float(0)).compile(as: .layerEffect)
    }
}

extension View {
    /// Streaks the view away from the centre of the lyrics' zoom while it runs (LyricsZoom.metal). The lines of the
    /// lyrics scroll in a UIKit scroll view, which a shader can't draw, so each line and each control under the disc
    /// gets the blur on its own instead of each face as a whole.
    func lyricsZoomBlur() -> some View {
        modifier(LyricsZoomBlurred())
    }
}

private struct LyricsZoomBlurred: ViewModifier {
    @Environment(\.lyricsZoomBlur) private var zoom
    /// Room around the view for the streaks, which reach up to 6 points past its edges (half of the longest streak in
    /// LyricsZoom.metal). The layout stays the same.
    private static let room: CGFloat = 12

    func body(content: Content) -> some View {
        let zoom = zoom
        content
            .padding(Self.room)
            .visualEffect { content, proxy in
                let origin = proxy.frame(in: .named(LyricsLayout.zoomSpace)).origin
                return content.layerEffect(
                    ShaderLibrary.lyricsZoomBlur(.float2(zoom.center.x - origin.x, zoom.center.y - origin.y), .float(zoom.strength)),
                    maxSampleOffset: .zero,
                    isEnabled: zoom.strength > 0.002
                )
            }
            .padding(-Self.room)
    }
}
