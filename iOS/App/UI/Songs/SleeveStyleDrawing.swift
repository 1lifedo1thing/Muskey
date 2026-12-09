import CoreGraphics
import CoreText
import Foundation
import os
import simd

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Sleeves")

/// Draws the styles of a sleeve into its cover, once, when the cover is decoded. The riffle only moves the sleeves
/// with transforms, so a style costs nothing while riffling. Sizes are shares of the cover's side, so a style looks the
/// same on any cover size.
enum SleeveStyleDrawing {
    /// The cover with the sleeve's styles drawn into it, at most `pixels` on a side, or nil when it can't be drawn.
    nonisolated static func draw(_ cover: CGImage, wear: SleeveWear, pixels: Int) -> CGImage? {
        let start = ContinuousClock.now
        let side = min(pixels, cover.width, cover.height)
        guard side >= 16, !wear.styles.isEmpty, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let g = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        let C = CGFloat(side)
        let fill = C / CGFloat(min(cover.width, cover.height))
        let w = CGFloat(cover.width) * fill, h = CGFloat(cover.height) * fill
        g.interpolationQuality = .high
        g.draw(cover, in: CGRect(x: (C - w) / 2, y: (C - h) / 2, width: w, height: h))
        let light = SleeveLight(g)
        // From here on y runs down, as on a canvas.
        g.translateBy(x: 0, y: C)
        g.scaleBy(x: 1, y: -1)
        let pen = SleevePen(g: g, C: C, light: light)
        for style in wear.styles {
            g.saveGState()
            pen.draw(style, wear.dice(style), k: CGFloat(style.strength))
            g.restoreGState()
        }
        let image = g.makeImage()
        let ms = Double((ContinuousClock.now - start) / .microseconds(1)) / 1000
        log.debug("Drew \(wear.styles.map(\.rawValue).joined(separator: "+"), privacy: .public) on a \(side) px cover in \(String(format: "%.2f", ms), privacy: .public) ms")
        return image
    }
}

/// How light the cover is, on an 8 by 8 grid, so a style can tell light ink from dark ink where it draws.
struct SleeveLight {
    private var grid = [CGFloat](repeating: 0.5, count: 64)
    private(set) var mean: CGFloat = 0.5

    /// Read from a context holding the cover in BGRX pixels, before anything is drawn over it.
    init(_ g: CGContext) {
        guard let data = g.data else { return }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let w = g.width, h = g.height, row = g.bytesPerRow
        var sums = [CGFloat](repeating: 0, count: 64), counts = [CGFloat](repeating: 0, count: 64)
        for y in stride(from: 0, to: h, by: 2) {
            let j = min(7, y * 8 / h)
            for x in stride(from: 0, to: w, by: 2) {
                let i = min(7, x * 8 / w), p = y * row + x * 4
                sums[j * 8 + i] += (0.0722 * CGFloat(bytes[p]) + 0.7152 * CGFloat(bytes[p + 1]) + 0.2126 * CGFloat(bytes[p + 2])) / 255
                counts[j * 8 + i] += 1
            }
        }
        for c in 0 ..< 64 { grid[c] = counts[c] > 0 ? sums[c] / counts[c] : 0.5 }
        mean = grid.reduce(0, +) / 64
    }

    /// The light at a point given in shares of the side, from the top left corner.
    func at(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
        let i = min(7, max(0, Int(x * 8))), j = min(7, max(0, Int(y * 8)))
        return grid[j * 8 + i]
    }

    /// 0 on light covers and 1 on dark ones.
    static func darkness(_ light: CGFloat) -> CGFloat { min(max((0.62 - light) / 0.4, 0), 1) }
}

private let tau = CGFloat.pi * 2
/// The board under the print, shown where the ink rubs off.
private let card: (CGFloat, CGFloat, CGFloat) = (236, 230, 219)

private func ink(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: min(max(a, 0), 1))
}

private func white(_ a: CGFloat) -> CGColor { ink(255, 255, 255, a) }
private func black(_ a: CGFloat) -> CGColor { ink(0, 0, 0, a) }

private struct SleevePen {
    let g: CGContext
    let C: CGFloat
    let light: SleeveLight
    /// One device pixel of a sleeve that fills a phone's width, drawn at two pixels a point. Hairlines keep this as
    /// their thinnest width, so they stay as fine on a smaller cover.
    var px: CGFloat { C / 800 }

    func draw(_ style: SleeveStyle, _ r: SleeveDice, k: CGFloat) {
        switch style {
        case .crease: crease(r, k)
        case .wrinkles: wrinkles(r, k)
        case .shrink: shrink(r, k)
        case .dogear: dogear(r, k)
        case .ringwear: ringwear(r, k)
        case .matte: matte(k)
        case .linen: linen(k)
        case .gloss: gloss(r, k)
        case .bow: bow(r, k)
        case .cockle: cockle(r, k)
        case .bevel: bevel(r, k)
        case .sticker: sticker(r, k)
        case .sunfade: sunfade(r, k)
        case .fingerprint: fingerprint(r, k)
        case .shelfwear: shelfwear(r, k)
        case .offset: offset(r, k)
        case .pencil: pencil(r, k)
        }
    }

    // MARK: Drawing

    var all: CGRect { CGRect(x: 0, y: 0, width: C, height: C) }

    func mode(_ blend: CGBlendMode, _ alpha: CGFloat = 1) {
        g.setBlendMode(blend)
        g.setAlpha(alpha)
    }

    func fill(_ path: CGPath, _ color: CGColor) {
        g.addPath(path)
        g.setFillColor(color)
        g.fillPath()
    }

    func fillAll(_ color: CGColor) {
        g.setFillColor(color)
        g.fill(all)
    }

    func stroke(_ path: CGPath, _ color: CGColor, _ width: CGFloat) {
        g.addPath(path)
        g.setStrokeColor(color)
        g.setLineWidth(width)
        g.strokePath()
    }

    func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient? {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.1) as CFArray,
                   locations: stops.map { min(max($0.0, 0), 1) })
    }

    /// Fills `path` with a linear gradient that keeps its end colours past both ends, as a canvas gradient does.
    func linear(_ path: CGPath, _ p0: CGPoint, _ p1: CGPoint, _ stops: [(CGFloat, CGColor)]) {
        guard let gradient = gradient(stops) else { return }
        g.saveGState()
        g.addPath(path)
        g.clip()
        g.drawLinearGradient(gradient, start: p0, end: p1, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        g.restoreGState()
    }

    func radial(_ rect: CGRect, _ c: CGPoint, _ r0: CGFloat, _ r1: CGFloat, _ stops: [(CGFloat, CGColor)]) {
        guard let gradient = gradient(stops) else { return }
        g.saveGState()
        g.clip(to: rect)
        g.drawRadialGradient(gradient, startCenter: c, startRadius: r0, endCenter: c, endRadius: r1,
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        g.restoreGState()
    }

    /// Draws an image the right way up in the flipped context, with its top left corner at `rect.origin`.
    func upright(_ image: CGImage, _ rect: CGRect) {
        g.saveGState()
        g.translateBy(x: rect.minX, y: rect.maxY)
        g.scaleBy(x: 1, y: -1)
        g.draw(image, in: CGRect(origin: .zero, size: rect.size))
        g.restoreGState()
    }

    /// Fills the cover with a texture tile, `scale` cover pixels for each pixel of the tile.
    func tile(_ image: CGImage?, scale s: CGFloat) {
        guard let image else { return }
        g.saveGState()
        g.clip(to: all)
        g.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width) * s, height: CGFloat(image.height) * s), byTiling: true)
        g.restoreGState()
    }

    /// Draws only the shadow of a path: the path far off the cover, its shadow moved back onto it.
    func shadowOnly(_ path: CGPath, blur: CGFloat, _ color: CGColor) {
        g.saveGState()
        g.setShadow(offset: CGSize(width: 10000, height: 0), blur: blur, color: color)
        g.translateBy(x: -10000, y: 0)
        fill(path, black(1))
        g.restoreGState()
    }

    // MARK: Shapes

    func polyline(_ pts: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: pts)
        return path
    }

    func line(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) -> CGPath {
        polyline([CGPoint(x: x0, y: y0), CGPoint(x: x1, y: y1)])
    }

    func arc(_ cx: CGFloat, _ cy: CGFloat, _ radius: CGFloat, _ a0: CGFloat, _ a1: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: cx, y: cy), radius: max(0, radius), startAngle: a0, endAngle: a1, clockwise: false)
        return path
    }

    func roundedRect(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: min(radius, rect.width / 2), cornerHeight: min(radius, rect.height / 2), transform: nil)
    }

    /// A line through (cx, cy) at angle `ang`, cut where it leaves the cover and run a little past.
    func spanLine(_ cx: CGFloat, _ cy: CGFloat, _ ang: CGFloat) -> (CGPoint, CGPoint) {
        let dx = cos(ang), dy = sin(ang)
        var t0 = -CGFloat.infinity, t1 = CGFloat.infinity
        for (p, d) in [(cx, dx), (cy, dy)] where abs(d) > 1e-6 {
            var a = -p / d, b = (C - p) / d
            if a > b { swap(&a, &b) }
            t0 = max(t0, a)
            t1 = min(t1, b)
        }
        return (CGPoint(x: cx + dx * (t0 - 3), y: cy + dy * (t0 - 3)), CGPoint(x: cx + dx * (t1 + 3), y: cy + dy * (t1 + 3)))
    }

    /// A slightly wandering line, as a real fold never runs dead straight.
    func wander(_ r: SleeveDice, _ a: CGPoint, _ b: CGPoint, _ amp: CGFloat, _ n: Int = 32) -> [CGPoint] {
        let dx = b.x - a.x, dy = b.y - a.y, length = max(hypot(dx, dy), 1), nx = -dy / length, ny = dx / length
        let p1 = r() * tau, p2 = r() * tau, f1 = 0.5 + r() * 1.5, f2 = 3 + r() * 5
        return (0 ... n).map { i in
            let t = CGFloat(i) / CGFloat(n)
            let o = amp * (0.75 * sin(t * f1 * .pi + p1) + 0.25 * sin(t * f2 * .pi + p2))
            return CGPoint(x: a.x + dx * t + nx * o, y: a.y + dy * t + ny * o)
        }
    }

    /// The points moved `d` to the side of the line from the first to the last.
    func shift(_ pts: [CGPoint], _ d: CGFloat) -> [CGPoint] {
        guard let a = pts.first, let b = pts.last else { return pts }
        let length = max(hypot(b.x - a.x, b.y - a.y), 1), nx = -(b.y - a.y) / length * d, ny = (b.x - a.x) / length * d
        return pts.map { CGPoint(x: $0.x + nx, y: $0.y + ny) }
    }

    /// A stroke that swells in the middle and thins to nothing at both ends.
    func taper(_ pts: [CGPoint], _ w: CGFloat, _ shape: CGFloat = 0.6) -> CGPath {
        var left: [CGPoint] = [], right: [CGPoint] = []
        let n = pts.count - 1
        for i in 0 ... n {
            let a = pts[max(0, i - 1)], b = pts[min(n, i + 1)]
            var tx = b.x - a.x, ty = b.y - a.y
            let l = max(hypot(tx, ty), 1e-6)
            tx /= l
            ty /= l
            let ww = w * pow(sin(.pi * CGFloat(i) / CGFloat(n)), shape) / 2
            left.append(CGPoint(x: pts[i].x - ty * ww, y: pts[i].y + tx * ww))
            right.append(CGPoint(x: pts[i].x + ty * ww, y: pts[i].y - tx * ww))
        }
        let path = CGMutablePath()
        path.addLines(between: left + right.reversed())
        path.closeSubpath()
        return path
    }

    func quad(_ p0: CGPoint, _ c: CGPoint, _ p1: CGPoint, _ n: Int = 20) -> [CGPoint] {
        (0 ... n).map { i in
            let t = CGFloat(i) / CGFloat(n), u = 1 - t
            return CGPoint(x: u * u * p0.x + 2 * u * t * c.x + t * t * p1.x, y: u * u * p0.y + 2 * u * t * c.y + t * t * p1.y)
        }
    }

    /// A soft band beside a line, fading out over distance w (a negative w puts it on the other side).
    func band(_ pts: [CGPoint], _ w: CGFloat, _ rgb: (CGFloat, CGFloat, CGFloat), _ a: CGFloat, _ blend: CGBlendMode) {
        let o = shift(pts, w)
        let path = CGMutablePath()
        path.addLines(between: pts + o.reversed())
        path.closeSubpath()
        mode(blend)
        linear(path, pts[pts.count / 2], o[o.count / 2], [(0, ink(rgb.0, rgb.1, rgb.2, a)), (1, ink(rgb.0, rgb.1, rgb.2, 0))])
    }

    /// The ink cracks along a fold and shows the board: specks of card along the line.
    func cracks(_ pts: [CGPoint], _ r: SleeveDice, _ amount: CGFloat) {
        mode(.normal)
        g.setLineCap(.round)
        let s = C / 720
        for i in 0 ..< pts.count - 1 {
            let p = pts[i], q = pts[i + 1], length = hypot(q.x - p.x, q.y - p.y)
            guard length > 0 else { continue }
            let steps = max(1, Int(length / (3 * s)))
            for j in 0 ..< steps {
                if r() > amount * 0.55 { continue }
                let t = CGFloat(j) / CGFloat(steps), len = (0.5 + r() * 3) * s
                let ux = (q.x - p.x) / length, uy = (q.y - p.y) / length
                let x = p.x + (q.x - p.x) * t, y = p.y + (q.y - p.y) * t
                let color = ink(card.0, card.1, card.2, 0.35 + r() * 0.5)
                stroke(line(x, y, x + ux * len, y + uy * len), color, max(0.6 * px, (0.6 + r() * 0.9) * s))
            }
        }
    }

    func cornerAt(_ corner: Int) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        switch corner {
        case 0: (0, 0, 1, 1)
        case 1: (C, 0, -1, 1)
        case 2: (C, C, -1, -1)
        default: (0, C, 1, -1)
        }
    }

    // MARK: Styles

    /// A fold across the sleeve that was pressed flat again.
    func crease(_ r: SleeveDice, _ k: CGFloat) {
        let n = 1 + (k > 0.55 && r() < 0.55 ? 1 : 0)
        for _ in 0 ..< n {
            let o = r()
            let ang: CGFloat
            if o < 0.4 {
                ang = (r() - 0.5) * 0.25
            } else if o < 0.75 {
                ang = .pi / 2 + (r() - 0.5) * 0.25
            } else {
                let sign: CGFloat = r() < 0.5 ? 1 : -1
                ang = sign * (.pi / 4 + (r() - 0.5) * 0.5)
            }
            let cx = C * (0.3 + r() * 0.4), cy = C * (0.3 + r() * 0.4)
            let (a, b) = spanLine(cx, cy, ang)
            let pts = wander(r, a, b, C * 0.0025, 40)
            let side: CGFloat = r() < 0.5 ? 1 : -1, w = C * (0.02 + 0.05 * k)
            band(pts, side * w, (255, 255, 255), 0.12 + 0.3 * k, .softLight)
            band(pts, -side * w, (0, 0, 0), 0.12 + 0.32 * k, .softLight)
            g.setLineJoin(.round)
            mode(.multiply)
            stroke(polyline(shift(pts, -side * C * 0.0012)), black(0.14 + 0.3 * k), max(0.8 * px, C * 0.0022))
            mode(.normal)
            stroke(polyline(shift(pts, side * C * 0.0012)), ink(255, 253, 248, 0.1 + 0.26 * k), max(0.6 * px, C * 0.0015))
            if k > 0.35 { cracks(pts, r, (k - 0.35) * 1.5) }
        }
    }

    /// Card crumpled by one edge and pressed flat again, with a small tear there that shows the paper under the print.
    /// The crumple is a mesh of small flat facets, each tilted its own way, that flatten out away from the torn spot. Each
    /// facet catches the light from the top left by its tilt, so the folds show where two facets meet.
    func wrinkles(_ r: SleeveDice, _ k: CGFloat) {
        guard let data = g.data?.assumingMemoryBound(to: UInt8.self) else { return }
        let n = g.width, row = g.bytesPerRow
        let edge = Int(r() * 4), t = 0.12 + r() * 0.76
        let (ox, oy, inx, iny): (CGFloat, CGFloat, CGFloat, CGFloat) = switch edge {
        case 0: (t * C, 0, 0, 1)
        case 1: (C, t * C, -1, 0)
        case 2: (t * C, C, 0, -1)
        default: (0, t * C, 1, 0)
        }
        let R = C * (0.16 + 0.14 * k) * (0.85 + r() * 0.3)

        // The mesh: a grid around the torn spot with its points moved at random and each cell cut along a random
        // diagonal. Points are raised or sunk most near the torn spot, and not at all past the crumple's reach, which
        // wanders.
        let cells = 12, cell = Float(2.4 * R) / Float(cells), left = Float(ox - 1.2 * R), top = Float(oy - 1.2 * R)
        let reachNoise = SleeveNoise(r, 7), lift = cell * Float(0.22 + 0.2 * k)
        var points: [SIMD3<Float>] = []
        for j in 0 ... cells {
            for i in 0 ... cells {
                let inside = i > 0 && j > 0 && i < cells && j < cells
                let jx = inside ? Float(r() - 0.5) * 0.8 : 0, jy = inside ? Float(r() - 0.5) * 0.8 : 0
                let x = left + (Float(i) + jx) * cell, y = top + (Float(j) + jy) * cell
                let dx = CGFloat(x) - ox, dy = CGFloat(y) - oy, dist = hypot(dx, dy)
                let across = (dx * -iny + dy * inx) / max(dist, 0.001), inward = (dx * inx + dy * iny) / max(dist, 0.001)
                let reach = R * (0.6 + 0.8 * reachNoise(atan2(across, inward) / .pi + 0.5, 0.5))
                let f = Float(min(1, dist / reach)), fade = 1 - f * f * (3 - 2 * f)
                points.append(SIMD3(x, y, inside ? Float(r() + r() - 1) * 2 * lift * fade : 0))
            }
        }
        let light = simd_normalize(SIMD3<Float>(-0.5, -0.6, 0.62))
        let x0 = max(0, Int(left)), x1 = min(n - 1, Int(left + Float(cells) * cell))
        let y0 = max(0, Int(top)), y1 = min(n - 1, Int(top + Float(cells) * cell))
        guard x0 < x1, y0 < y1 else { return }
        let w = x1 - x0 + 1
        var shade = [Float](repeating: 0, count: w * (y1 - y0 + 1))
        func facet(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) {
            var normal = simd_normalize(simd_cross(b - a, c - a))
            if normal.z < 0 { normal = -normal }
            let s = simd_dot(normal, light) - light.z
            let lo = SIMD2(max(x0, Int(min(a.x, b.x, c.x))), max(y0, Int(min(a.y, b.y, c.y))))
            let hi = SIMD2(min(x1, Int(max(a.x, b.x, c.x)) + 1), min(y1, Int(max(a.y, b.y, c.y)) + 1))
            guard lo.x <= hi.x, lo.y <= hi.y else { return }
            func side(_ p: SIMD2<Float>, _ u: SIMD3<Float>, _ v: SIMD3<Float>) -> Float {
                (v.x - u.x) * (p.y - u.y) - (v.y - u.y) * (p.x - u.x)
            }
            let turn = side(SIMD2(c.x, c.y), a, b) < 0 ? Float(-1) : 1
            for y in lo.y ... hi.y {
                for x in lo.x ... hi.x {
                    let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                    if side(p, a, b) * turn >= 0, side(p, b, c) * turn >= 0, side(p, c, a) * turn >= 0 {
                        shade[(y - y0) * w + x - x0] = s
                    }
                }
            }
        }
        for j in 0 ..< cells {
            for i in 0 ..< cells {
                let p00 = points[j * (cells + 1) + i], p10 = points[j * (cells + 1) + i + 1]
                let p01 = points[(j + 1) * (cells + 1) + i], p11 = points[(j + 1) * (cells + 1) + i + 1]
                if r() < 0.5 {
                    facet(p00, p10, p11)
                    facet(p00, p11, p01)
                } else {
                    facet(p00, p10, p01)
                    facet(p10, p11, p01)
                }
            }
        }
        // Card never folds to a knife edge, so the folds are softened over a pixel or so.
        let h = y1 - y0 + 1
        var soft = shade
        for y in 1 ..< h - 1 {
            for x in 1 ..< w - 1 {
                var sum: Float = 0
                for dy in -1 ... 1 {
                    for dx in -1 ... 1 { sum += shade[(y + dy) * w + x + dx] }
                }
                soft[y * w + x] = sum / 9
            }
        }
        let gain = Float(0.6 + 0.9 * k)
        for y in y0 ... y1 {
            let line = data + y * row
            for x in x0 ... x1 {
                let v = min(0.4, max(-0.3, soft[(y - y0) * w + x - x0] * gain))
                guard v != 0 else { continue }
                let o = x * 4
                for c in 0 ..< 3 {
                    let value = Float(line[o + c])
                    // Matte card catches little light, and its shaded side stays lit by the room.
                    line[o + c] = UInt8(min(255, max(0, v > 0 ? value + (255 - value) * v * 0.7 : value * (1 + v * 0.8))))
                }
            }
        }
        tear(r, k, CGPoint(x: ox, y: oy), CGVector(dx: inx, dy: iny))
    }

    /// A small split at the edge, torn into the sleeve: the paper shows white between its two torn edges, widest at the
    /// edge, and the flap beside it stands a little proud and shades the print under it.
    func tear(_ r: SleeveDice, _ k: CGFloat, _ at: CGPoint, _ inward: CGVector) {
        let ax = -inward.dy, ay = inward.dx, flap: CGFloat = r() < 0.5 ? 1 : -1
        let a = atan2(inward.dy, inward.dx) + flap * (0.15 + r() * 0.45)
        let l = C * (0.03 + 0.05 * k) * (0.8 + r() * 0.4), w = C * (0.007 + 0.008 * k) * (0.8 + r() * 0.4)
        let tip = CGPoint(x: at.x + cos(a) * l, y: at.y + sin(a) * l)
        let near = CGPoint(x: at.x - ax * flap * w * 0.5, y: at.y - ay * flap * w * 0.5)
        let far = CGPoint(x: at.x + ax * flap * w * 0.5, y: at.y + ay * flap * w * 0.5)
        // Torn paper leaves a jagged edge: small steps on a line that wanders.
        func torn(_ from: CGPoint) -> [CGPoint] {
            wander(r, from, tip, C * 0.002, 14).enumerated().map { i, p in
                let rough = i == 0 || i == 14 ? 0 : (r() - 0.5) * C * 0.0028
                return CGPoint(x: p.x + ax * rough, y: p.y + ay * rough)
            }
        }
        let still = torn(near), lifted = torn(far)
        let split = CGMutablePath()
        split.addLines(between: [CGPoint(x: near.x - inward.dx * 2, y: near.y - inward.dy * 2)] + still + lifted.reversed()
            + [CGPoint(x: far.x - inward.dx * 2, y: far.y - inward.dy * 2)])
        split.closeSubpath()
        g.setLineJoin(.round)
        g.setLineCap(.round)
        // The lifted flap shades the print beside it.
        mode(.multiply)
        stroke(polyline(shift(lifted, flap * C * 0.003)), black(0.3), max(1.4 * px, C * 0.005))
        mode(.normal)
        fill(split, ink(244, 241, 234, 0.97))
        // The paper is lower than the print, so the edges of the split shade it.
        g.saveGState()
        g.addPath(split)
        g.clip()
        mode(.multiply)
        stroke(polyline(still), black(0.25), max(1 * px, C * 0.003))
        g.restoreGState()
        // The flap's torn edge catches the light.
        mode(.normal)
        stroke(polyline(lifted), white(0.7), max(0.6 * px, C * 0.0015))
    }

    /// Thin clear plastic over the sleeve: a haze, the heat seal's seam, puckers at a corner and an edge that lifts. Its
    /// sheen is `SleeveSheen`, which moves with the sleeve's tilt. The lifted edge stays inside the cover's edge, so the
    /// stacks' shade and the edges' blur cover it as they cover the rest.
    func shrink(_ r: SleeveDice, _ k: CGFloat) {
        mode(.screen)
        fillAll(ink(200, 205, 212, 0.04 + 0.07 * k))
        // The heat seal's seam near the top or the bottom.
        let sy = r() < 0.5 ? C * (0.015 + r() * 0.02) : C * (0.965 - r() * 0.02)
        let seam = wander(r, CGPoint(x: -2, y: sy), CGPoint(x: C + 2, y: sy), C * 0.0015, 60)
        let seamWidth = max(0.6 * px, C * 0.0015)
        mode(.normal)
        stroke(polyline(seam), white(0.1 + 0.28 * k), seamWidth)
        mode(.multiply)
        stroke(polyline(shift(seam, C * 0.0015)), black(0.04 + 0.1 * k), seamWidth)
        // Puckers where the plastic bunches at a corner or two.
        var corners = [0, 1, 2, 3]
        for i in stride(from: 3, to: 0, by: -1) { corners.swapAt(i, min(i, Int(r() * CGFloat(i + 1)))) }
        g.setLineCap(.round)
        for corner in corners.prefix(1 + (r() < 0.5 ? 1 : 0)) {
            let (px0, py0, sx, sy2) = cornerAt(corner), m = 3 + Int((4 * k).rounded()), diag = atan2(sy2, sx)
            for _ in 0 ..< m {
                let a2 = diag + (r() - 0.5) * 1.1, len = C * (0.02 + 0.06 * r()) * (0.6 + 0.6 * k), st = C * (0.002 + r() * 0.012)
                let x0 = px0 + cos(a2) * st, y0 = py0 + sin(a2) * st, x1 = x0 + cos(a2) * len, y1 = y0 + sin(a2) * len
                let cx = (x0 + x1) / 2 + (r() - 0.5) * len * 0.3, cy = (y0 + y1) / 2 + (r() - 0.5) * len * 0.3
                let pts = quad(CGPoint(x: x0, y: y0), CGPoint(x: cx, y: cy), CGPoint(x: x1, y: y1), 10)
                mode(.normal)
                fill(taper(pts, C * 0.003), white(0.14 + 0.36 * k))
                mode(.multiply)
                fill(taper(shift(pts, C * 0.002), C * 0.0025), black(0.04 + 0.08 * k))
            }
        }
        // The wrap's edge around the sleeve, and one stretch where it comes away from the card.
        mode(.normal)
        let edge = max(0.8 * px, C * 0.0018), radius = C * 0.025
        stroke(roundedRect(all.insetBy(dx: edge / 2, dy: edge / 2), radius - edge / 2), white(0.1 + 0.16 * k), edge)
        let side = Int(r() * 4), t0 = 0.12 + r() * 0.45, t1 = min(0.95, t0 + 0.2 + r() * 0.3), out = C * (0.004 + 0.011 * k)
        func point(_ t: CGFloat, _ d: CGFloat) -> CGPoint {
            switch side {
            case 0: CGPoint(x: t * C, y: d)
            case 1: CGPoint(x: C - d, y: t * C)
            case 2: CGPoint(x: t * C, y: C - d)
            default: CGPoint(x: d, y: t * C)
            }
        }
        let lifted = (0 ... 24).map { i -> CGPoint in
            let u = CGFloat(i) / 24
            return point(t0 + (t1 - t0) * u, out * pow(sin(CGFloat.pi * u), 0.7))
        }
        let sliver = CGMutablePath()
        sliver.addLines(between: [point(t0, 0)] + lifted + [point(t1, 0)])
        sliver.closeSubpath()
        fill(sliver, ink(235, 240, 246, 0.12 + 0.22 * k))
        stroke(polyline(lifted), white(0.25 + 0.4 * k), max(0.6 * px, C * 0.0014))
    }

    /// One corner bent and flattened again, with the crease where it was bent. A corner stays folded over only from a
    /// strength of 0.4, so at this style's strength the corner always lies flat and the sleeve keeps its outline.
    func dogear(_ r: SleeveDice, _ k: CGFloat) {
        let w = r()
        let corner = w < 0.35 ? 2 : w < 0.6 ? 1 : w < 0.8 ? 3 : 0
        let s = C * (0.035 + 0.075 * k) * (0.8 + r() * 0.4), a = s * (0.75 + r() * 0.5), b = s * (0.75 + r() * 0.5)
        let (cx, cy, sx, sy) = cornerAt(corner)
        let A = CGPoint(x: cx + sx * a, y: cy), B = CGPoint(x: cx, y: cy + sy * b)
        let flap = CGMutablePath()
        flap.addLines(between: [CGPoint(x: cx, y: cy), A, B])
        flap.closeSubpath()
        mode(.softLight)
        fill(flap, white(0.2 + 0.4 * k))
        let pts = wander(r, A, B, C * 0.0008, 14)
        mode(.multiply)
        stroke(polyline(pts), black(0.22 + 0.3 * k), max(0.8 * px, C * 0.002))
        mode(.normal)
        stroke(polyline(shift(pts, C * 0.0015)), ink(card.0, card.1, card.2, 0.2 + 0.4 * k), max(0.6 * px, C * 0.0014))
        cracks(pts, r, 0.3 + k)
    }

    /// The faint circle of the record, rubbed through the card from inside.
    func ringwear(_ r: SleeveDice, _ k: CGFloat) {
        let dk = SleeveLight.darkness(light.mean)
        let cx = C * (0.5 + (r() - 0.5) * 0.03), cy = C * (0.5 + (r() - 0.5) * 0.03), R = C * (0.466 + r() * 0.012), main = r() * tau
        g.setLineCap(.round)
        func arcs(_ radius: CGFloat, _ depth: CGFloat, _ count: Int, _ alpha: CGFloat) {
            for _ in 0 ..< count {
                let a = r() * tau, weight = 0.22 + 0.78 * pow(abs(cos(a - main)), 1.6)
                if r() > weight { continue }
                let rr = radius - C * 0.003 - pow(r(), 1.8) * depth, len = 0.02 + r() * 0.22
                let color = ink(card.0, card.1, card.2, (0.03 + 0.1 * r()) * alpha)
                stroke(arc(cx, cy, rr, a, a + len), color, max(0.5 * px, C * (0.001 + r() * 0.0032)))
            }
        }
        mode(.normal)
        arcs(R, C * 0.05, Int((140 + 260 * k).rounded()), k * (0.45 + 0.6 * dk))
        if k > 0.45 { arcs(R * 0.34, C * 0.02, Int((80 * (k - 0.45) * 2).rounded()), (k - 0.3) * (0.4 + 0.6 * dk)) }
        if dk < 0.85 {
            mode(.multiply)
            for i in 0 ..< 6 {
                let a = main + CGFloat(i % 2) * .pi + (r() - 0.5) * 0.8
                stroke(arc(cx, cy, R - C * 0.013, a - 0.5, a + 0.5), ink(150, 138, 120, 0.05 * k * (1 - dk) * (0.5 + r())), C * 0.022)
            }
        }
        // The record's edge pressed into the board: a hairline, lit on one side and in shade on the other.
        let hairline = max(0.6 * px, C * 0.0012)
        mode(.normal)
        stroke(arc(cx, cy, R, main - 1.2, main + 1.2), white(0.04 + 0.1 * k), hairline)
        mode(.multiply)
        stroke(arc(cx, cy, R + C * 0.001, main + .pi - 1.2, main + .pi + 1.2), black(0.05 + 0.1 * k), hairline)
    }

    /// Uncoated card: a fine paper grain, softer blacks and a little less colour.
    func matte(_ k: CGFloat) {
        mode(.screen, 0.3 + 0.7 * k)
        fillAll(ink(0x2C, 0x28, 0x24, 1))
        mode(.saturation, 0.1 + 0.25 * k)
        fillAll(ink(128, 128, 128, 1))
        mode(.overlay, 0.2 + 0.45 * k)
        tile(SleeveTiles.grain, scale: max(0.75, C / 720))
    }

    /// Card with a woven linen emboss that catches the light.
    func linen(_ k: CGFloat) {
        mode(.screen, 0.2 + 0.5 * k)
        fillAll(ink(0x21, 0x1E, 0x1B, 1))
        mode(.overlay, 0.18 + 0.45 * k)
        // Whole pixels for each thread: a weave scaled by a fraction shows diagonal bands on a small cover.
        tile(SleeveTiles.linen, scale: max(1, (C / 540).rounded(.down)))
    }

    /// A glossy coat with the soft reflection of a window.
    func gloss(_ r: SleeveDice, _ k: CGFloat) {
        let lx = C * (r() < 0.5 ? -0.2 + r() * 0.5 : 0.7 + r() * 0.5), ly = C * (-0.2 + r() * 0.6)
        mode(.screen)
        radial(all, CGPoint(x: lx, y: ly), 0, C * 1.1, [(0, white(0.07 + 0.12 * k)), (1, white(0))])
        g.saveGState()
        g.translateBy(x: C * (0.15 + r() * 0.7), y: C * (0.35 + r() * 0.3))
        g.rotate(by: (r() - 0.5) * 0.4)
        let w = C * (0.22 + r() * 0.25), h = C * (1.6 + r() * 0.3), a = 0.05 + 0.15 * k
        linear(roundedRect(CGRect(x: -w / 2, y: -h / 2, width: w, height: h), C * 0.02), CGPoint(x: -w / 2, y: 0), CGPoint(x: w / 2, y: 0),
               [(0, white(0)), (0.06, white(a)), (0.55, white(a * 0.45)), (1, white(0))])
        g.restoreGState()
    }

    /// The card curves a little and catches the light unevenly.
    func bow(_ r: SleeveDice, _ k: CGFloat) {
        let ang = r() * tau, dx = cos(ang) * C * 0.6, dy = sin(ang) * C * 0.6
        let p0 = CGPoint(x: C / 2 - dx, y: C / 2 - dy), p1 = CGPoint(x: C / 2 + dx, y: C / 2 + dy), crest = 0.28 + r() * 0.12
        let path = CGPath(rect: all, transform: nil)
        mode(.softLight)
        linear(path, p0, p1, [(0, black(0.35 * k)), (crest, white(0.32 * k)), (crest + 0.22, ink(128, 128, 128, 0)),
                              (0.86, black(0.18 * k)), (1, black(0.3 * k))])
        mode(.screen)
        linear(path, p0, p1, [(crest - 0.05, white(0)), (crest, white(0.06 * k)), (crest + 0.06, white(0))])
    }

    /// Soft waves in the card from damp air: a small map of light and shade, scaled up over the cover.
    func cockle(_ r: SleeveDice, _ k: CGFloat) {
        let M = 72
        let nz = SleeveNoise(r, 5), nz2 = SleeveNoise(r, 9)
        let ang = r() * .pi, ca = cos(ang), sa = sin(ang), freq = 1.6 + r() * 1.8
        var height = [CGFloat](repeating: 0, count: (M + 2) * (M + 2))
        for j in 0 ..< M + 2 {
            for i in 0 ..< M + 2 {
                let u = CGFloat(i) / CGFloat(M + 1), v = CGFloat(j) / CGFloat(M + 1), q = (u - 0.5) * ca + (v - 0.5) * sa
                height[j * (M + 2) + i] = sin(tau * (q * freq + 0.45 * nz(u, v))) * (0.35 + 0.65 * nz2(u, v))
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let map = CGContext(data: nil, width: M, height: M, bitsPerComponent: 8, bytesPerRow: M * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let data = map.data?.assumingMemoryBound(to: UInt8.self)
        else { return }
        let lx: CGFloat = -0.55, ly: CGFloat = -0.65
        for j in 0 ..< M {
            for i in 0 ..< M {
                let c = (j + 1) * (M + 2) + i + 1
                let gx = height[c + 1] - height[c - 1], gy = height[c + M + 2] - height[c - M - 2]
                let s = -(gx * lx + gy * ly) * 0.9
                let alpha = UInt8(min(255, abs(s) * 255 * (0.2 + 0.8 * k)))
                let value = s > 0 ? alpha : 0
                let o = (j * M + i) * 4
                data[o] = value
                data[o + 1] = value
                data[o + 2] = value
                data[o + 3] = alpha
            }
        }
        guard let image = map.makeImage() else { return }
        g.interpolationQuality = .high
        mode(.softLight, 0.35 + 0.5 * k)
        upright(image, all)
    }

    /// The printed sheet wraps around the board: a rounded spine on the left and a thin edge on the open side.
    func bevel(_ r: SleeveDice, _ k: CGFloat) {
        let e = max(0.7 * px, C * 0.0016), sw = C * (0.012 + 0.016 * k)
        mode(.softLight)
        linear(CGPath(rect: CGRect(x: 0, y: 0, width: sw, height: C), transform: nil), .zero, CGPoint(x: sw, y: 0),
               [(0, white(0.35 + 0.45 * k)), (0.5, white(0.12 * k)), (1, white(0))])
        mode(.multiply)
        let foldTop = sw * (0.9 + r() * 0.3), foldBottom = sw * (0.9 + r() * 0.3)
        let fold = wander(r, CGPoint(x: foldTop, y: -2), CGPoint(x: foldBottom, y: C + 2), C * 0.0008, 24)
        stroke(polyline(fold), black(0.04 + 0.1 * k), e)
        mode(.normal)
        stroke(polyline(wander(r, CGPoint(x: -2, y: e / 2), CGPoint(x: C + 2, y: e / 2), C * 0.0005, 24)), white(0.12 + 0.3 * k), e)
        mode(.multiply)
        stroke(polyline(wander(r, CGPoint(x: -2, y: C - e / 2), CGPoint(x: C + 2, y: C - e / 2), C * 0.0005, 24)), black(0.1 + 0.25 * k), e)
        // The open side: the front and the back panels meet in a thin dark gap.
        stroke(line(C - e * 0.6, 0, C - e * 0.6, C), black(0.12 + 0.3 * k), e * 1.2)
        mode(.normal)
        stroke(line(C - e * 2.4, 0, C - e * 2.4, C), white(0.08 + 0.22 * k), e)
    }

    /// The faint patch left by a price sticker that was peeled off.
    func sticker(_ r: SleeveDice, _ k: CGFloat) {
        let round = r() < 0.35
        let w = round ? C * (0.07 + r() * 0.03) : C * (0.12 + r() * 0.06)
        let h = round ? w : C * (0.055 + r() * 0.025)
        let x = r() < 0.7 ? C * (0.92 - r() * 0.16) - w / 2 : C * (0.08 + r() * 0.16) + w / 2
        let y = r() < 0.6 ? C * (0.07 + r() * 0.14) + h / 2 : C * (0.93 - r() * 0.1) - h / 2
        let dk = SleeveLight.darkness(light.at(x / C, y / C))
        g.translateBy(x: x, y: y)
        g.rotate(by: (r() - 0.5) * 0.25)
        let rect = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
        let shape = round ? CGPath(ellipseIn: rect, transform: nil) : roundedRect(rect, C * 0.006)
        mode(.screen)
        fill(shape, ink(235, 228, 210, (0.06 + 0.14 * k) * dk))
        mode(.multiply)
        fill(shape, ink(226, 208, 164, (0.12 + 0.32 * k) * (1 - dk)))
        g.saveGState()
        g.addPath(shape)
        g.clip()
        for _ in 0 ..< 14 {
            let bx = (r() - 0.5) * w, by = (r() - 0.5) * h, br = C * (0.008 + r() * 0.02)
            mode(dk > 0.5 ? .screen : .multiply)
            let color = dk > 0.5 ? ink(255, 250, 235, 0.08 * k) : ink(200, 180, 140, 0.12 * k)
            radial(CGRect(x: -w, y: -h, width: 2 * w, height: 2 * h), CGPoint(x: bx, y: by), 0, br, [(0, color), (1, ink(128, 128, 128, 0))])
        }
        g.restoreGState()
        mode(.multiply)
        g.setLineDash(phase: 0, lengths: [C * (0.01 + r() * 0.03), C * (0.004 + r() * 0.01)])
        stroke(shape, ink(90, 78, 60, 0.08 + 0.2 * k), max(0.6 * px, C * 0.0013))
        g.setLineDash(phase: 0, lengths: [])
        let scraps = Int((k * 3 * r() + (k > 0.4 ? 1 : 0)).rounded())
        mode(.normal)
        for _ in 0 ..< scraps {
            let a = r() * tau, ex = cos(a) * w / 2, ey = sin(a) * h / 2, size = C * (0.006 + r() * 0.014), m = 5 + Int(r() * 3)
            let scrap = CGMutablePath()
            scrap.addLines(between: (0 ..< m).map { j in
                let t = CGFloat(j) / CGFloat(m) * tau, rr = size * (0.5 + r() * 0.6)
                return CGPoint(x: ex + cos(t) * rr, y: ey + sin(t) * rr * 0.7)
            })
            scrap.closeSubpath()
            g.saveGState()
            g.setShadow(offset: .zero, blur: C * 0.002, color: black(0.18))
            fill(scrap, ink(244, 240, 231, 0.75 + r() * 0.2))
            g.restoreGState()
        }
    }

    /// One side bleached by a window: paler, a little warmer, sometimes with a sharp line where a shelf covered it.
    func sunfade(_ r: SleeveDice, _ k: CGFloat) {
        let edges = [0, 0, 1, 1, 2, 3], e = edges[min(5, Int(r() * 6))]
        let depth = C * (0.35 + r() * 0.45), hard = r() < 0.45, edgeAt = (0.08 + r() * 0.16) * C / depth
        let (p0, p1): (CGPoint, CGPoint) = switch e {
        case 0: (.zero, CGPoint(x: 0, y: depth))
        case 1: (.zero, CGPoint(x: depth, y: 0))
        case 2: (CGPoint(x: C, y: 0), CGPoint(x: C - depth, y: 0))
        default: (CGPoint(x: 0, y: C), CGPoint(x: 0, y: C - depth))
        }
        func stops(_ rgb: (CGFloat, CGFloat, CGFloat), _ a: CGFloat) -> [(CGFloat, CGColor)] {
            let alphas: [(CGFloat, CGFloat)] = hard ? [(0, a), (edgeAt - 0.01, a * 0.92), (edgeAt, a * 0.32), (1, 0)] : [(0, a), (1, 0)]
            return alphas.map { ($0.0, ink(rgb.0, rgb.1, rgb.2, $0.1)) }
        }
        let path = CGPath(rect: all, transform: nil)
        mode(.saturation)
        linear(path, p0, p1, stops((128, 128, 128), 0.6 * k))
        mode(.screen)
        linear(path, p0, p1, stops((255, 236, 205), 0.22 * k))
        mode(.multiply)
        linear(path, p0, p1, stops((250, 238, 210), 0.5 * k))
    }

    /// A faint print on the gloss by the open side, where the sleeve is held.
    func fingerprint(_ r: SleeveDice, _ k: CGFloat) {
        let n = k > 0.6 && r() < 0.6 ? 2 : 1
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        for _ in 0 ..< n {
            let byEdge = r() < 0.7
            let cx = byEdge ? C * (0.8 + r() * 0.15) : C * (0.2 + r() * 0.6)
            let cy = byEdge ? C * (0.2 + r() * 0.6) : C * (0.82 + r() * 0.12)
            let pw = C * (0.055 + r() * 0.02), ph = pw * 1.35, T = Int((ph * 2.4).rounded(.up)), half = CGFloat(T) / 2
            let sp = pw / 8.5, mask = SleeveNoise(r, 6), wob1 = r() * tau, wob2 = r() * tau, coreY = (r() - 0.5) * ph * 0.3
            guard let t = CGContext(data: nil, width: T, height: T, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return }
            t.translateBy(x: 0, y: CGFloat(T))
            t.scaleBy(x: 1, y: -1)
            t.saveGState()
            t.translateBy(x: half, y: half)
            t.setStrokeColor(ink(150, 150, 150, 1))
            t.setLineWidth(sp * 0.42)
            t.setLineCap(.round)
            for i in 1 ... 13 {
                let rr = CGFloat(i) * sp
                var drawing = false
                let path = CGMutablePath()
                for j in 0 ... 72 {
                    let th = CGFloat(j) / 72 * tau, wob = 1 + 0.07 * sin(3 * th + wob1) + 0.04 * sin(5 * th + wob2)
                    let x = rr * cos(th) * wob, y = rr * 1.35 * sin(th) * wob + coreY * (1 - CGFloat(i) / 13)
                    let on = mask(x / CGFloat(T) + 0.5, y / CGFloat(T) + 0.5) > 0.32
                    if on, drawing {
                        path.addLine(to: CGPoint(x: x, y: y))
                    } else if on {
                        path.move(to: CGPoint(x: x, y: y))
                        drawing = true
                    } else {
                        drawing = false
                    }
                }
                t.addPath(path)
                t.strokePath()
            }
            t.restoreGState()
            // Faded out toward its edges.
            t.setBlendMode(.destinationIn)
            t.translateBy(x: half, y: half)
            t.scaleBy(x: 1, y: 1.35)
            if let fade = gradient([(0, black(1)), (0.55, black(0.8)), (1, black(0))]) {
                t.clip(to: CGRect(x: -CGFloat(T), y: -CGFloat(T), width: 2 * CGFloat(T), height: 2 * CGFloat(T)))
                t.drawRadialGradient(fade, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: pw * 1.05,
                                     options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            guard let print = t.makeImage() else { return }
            let dk = SleeveLight.darkness(light.at(cx / C, cy / C))
            g.saveGState()
            g.translateBy(x: cx, y: cy)
            g.rotate(by: r() * tau)
            let rect = CGRect(x: -half, y: -half, width: CGFloat(T), height: CGFloat(T))
            mode(.screen, (0.1 + 0.3 * k) * (0.3 + 0.7 * dk))
            upright(print, rect)
            mode(.multiply, (0.08 + 0.22 * k) * (1 - dk))
            upright(print, rect)
            g.restoreGState()
        }
    }

    /// Fine hairlines from sliding in and out of a crate.
    func shelfwear(_ r: SleeveDice, _ k: CGFloat) {
        let dk = SleeveLight.darkness(light.mean), count = Int((25 + 110 * k).rounded())
        let yc = C * (0.3 + r() * 0.4), spread = C * 0.38, base = (r() - 0.5) * 0.08
        g.setLineCap(.round)
        func scuff(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ a: CGFloat, _ w: CGFloat) {
            mode(.screen)
            stroke(line(x0, y0, x1, y1), white(a * (0.3 + 0.7 * dk)), w)
            if dk < 0.8 {
                mode(.multiply)
                stroke(line(x0, y0 + w, x1, y1 + w), black(a * 0.45 * (1 - dk)), w)
            }
        }
        for _ in 0 ..< count {
            let y = yc + (r() - 0.5) * 2 * spread * sqrt(r()), x0 = r() * C, len = C * (0.03 + pow(r(), 2) * 0.45), a = base + (r() - 0.5) * 0.06
            let alpha = (0.03 + 0.12 * r()) * k
            scuff(x0, y, x0 + cos(a) * len, y + sin(a) * len, alpha, max(0.5 * px, C * 0.0008 * (0.6 + r())))
        }
        let swirls = Int((2 + 5 * k).rounded())
        for _ in 0 ..< swirls {
            let R = C * (0.1 + r() * 0.3), cx = r() * C, cy = r() * C, a0 = r() * tau
            mode(.screen)
            let color = white((0.03 + 0.07 * r()) * k * (0.3 + 0.7 * dk))
            stroke(arc(cx, cy, R, a0, a0 + 0.3 + r() * 0.6), color, max(0.5 * px, C * 0.0008))
        }
    }

    /// Printed on a press: a faint dot screen, and plates a hair out of register. One pass over every pixel.
    func offset(_ r: SleeveDice, _ k: CGFloat) {
        guard let data = g.data?.assumingMemoryBound(to: UInt8.self) else { return }
        let n = g.width, row = g.bytesPerRow
        let ang = r() * tau, sh = C * (0.0006 + 0.0016 * k)
        let dx = Int((cos(ang) * sh).rounded()), dy = Int((sin(ang) * sh).rounded())
        // A period of at least three pixels, as finer dots turn to moiré.
        let period = max(3, C / 150), th: CGFloat = 0.26
        let ct = cos(th) / period * tau, st = sin(th) / period * tau
        let amp = 0.05 + 0.16 * k, mottle = SleeveNoise(r, 8), mk = 0.07 * k
        var mg = [CGFloat](repeating: 0, count: 33 * 33)
        for j in 0 ... 32 {
            for i in 0 ... 32 { mg[j * 33 + i] = (mottle(CGFloat(i) / 32, CGFloat(j) / 32) - 0.5) * mk }
        }
        // cos(x ct - y st) and cos(x st + y ct), from sines and cosines of each column and row.
        let table = UnsafeMutablePointer<Float>.allocate(capacity: n * 4 + 33 * 33)
        let src = UnsafeMutablePointer<UInt8>.allocate(capacity: row * n)
        defer {
            table.deallocate()
            src.deallocate()
        }
        for x in 0 ..< n {
            let f = CGFloat(x)
            table[x] = Float(cos(f * ct))
            table[n + x] = Float(sin(f * ct))
            table[2 * n + x] = Float(cos(f * st))
            table[3 * n + x] = Float(sin(f * st))
        }
        let mottles = table + 4 * n
        for c in 0 ..< 33 * 33 { mottles[c] = Float(mg[c]) }
        src.update(from: data, count: row * n)
        let gain = Float(amp)
        for y in 0 ..< n {
            let fy = CGFloat(y), sy = min(max(y - dy, 0), n - 1), mj = min(32, Int(fy / CGFloat(n) * 32 + 0.5)) * 33
            let yc = Float(cos(fy * st)), ys = Float(sin(fy * st)), yct = Float(cos(fy * ct)), yst = Float(sin(fy * ct))
            let line = data + y * row, here = src + y * row, shifted = src + sy * row
            for x in 0 ..< n {
                let i = x * 4, j = min(max(x - dx, 0), n - 1) * 4
                let red = Float(shifted[j + 2]), green = Float(here[i + 1]), blue = Float(here[i])
                let l = (red + green + blue) / 765, mid = 4 * l * (1 - l)
                let cu = table[x] * yc + table[n + x] * ys, cv = table[2 * n + x] * yct - table[3 * n + x] * yst
                let mi = min(32, Int(Float(x) / Float(n) * 32 + 0.5))
                let m = 1 + gain * mid * cu * cv - mottles[mj + mi]
                line[i] = UInt8(min(255, max(0, blue * m)))
                line[i + 1] = UInt8(min(255, max(0, green * m)))
                line[i + 2] = UInt8(min(255, max(0, red * m)))
            }
        }
    }

    /// A price or initials in pencil, from a shop or a past owner.
    func pencil(_ r: SleeveDice, _ k: CGFloat) {
        let texts = ["£4", "$3", "2.50", "J.M.", "A.K. 79", "£2.99", "No. 12", "T.H.", "€5", "R.S."]
        let text = texts[min(texts.count - 1, Int(r() * CGFloat(texts.count)))]
        let fs = C * (0.065 + r() * 0.03), right = r() < 0.75, top = r() < 0.8
        let x = right ? C * (0.94 - r() * 0.05) : C * (0.06 + r() * 0.05)
        let y = top ? C * (0.06 + r() * 0.04) + fs * 0.6 : C * (0.93 - r() * 0.03)
        let dk = SleeveLight.darkness(light.at(x / C, y / C))
        let W = Int((fs * 6).rounded(.up)), H = Int((fs * 1.8).rounded(.up))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let t = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        // Bradley Hand's letters are wider and heavier than a quick pencil scrawl, so they are set smaller.
        let font = SleeveTiles.pencilFont(size: fs * 0.62)
        let color = dk > 0.5 ? ink(178, 178, 184, 1) : ink(58, 58, 64, 1)
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as CFDictionary
        guard let string = CFAttributedStringCreate(nil, text as CFString, attributes) else { return }
        let line = CTLineCreateWithAttributedString(string)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        // Drawn with y running up, the baseline where the text's middle meets the middle of the picture.
        let tx = right ? CGFloat(W) - fs * 0.2 - width : fs * 0.2
        let baseline = CGFloat(H) / 2 - (ascent - descent) / 2
        t.textPosition = CGPoint(x: tx, y: baseline)
        CTLineDraw(line, t)
        t.setAlpha(0.5)
        t.textPosition = CGPoint(x: tx + fs * 0.012, y: baseline - fs * 0.01)
        CTLineDraw(line, t)
        guard let mark = t.makeImage() else { return }
        g.translateBy(x: x, y: y)
        g.rotate(by: (r() - 0.5) * 0.18)
        // The paper's grain lets 45% of the graphite through, the same share everywhere.
        mode(.normal, 0.45 * (0.4 + 0.55 * k) * (dk > 0.5 ? 0.7 : 1))
        upright(mark, CGRect(x: right ? -CGFloat(W) : 0, y: -CGFloat(H) / 2, width: CGFloat(W), height: CGFloat(H)))
    }
}

/// Smooth noise on an n by n grid of random values, read with x and y from 0 to 1.
private struct SleeveNoise {
    private let values: [CGFloat]
    private let n: Int

    init(_ r: SleeveDice, _ n: Int) {
        self.n = n
        values = (0 ..< (n + 1) * (n + 1)).map { _ in r() }
    }

    func callAsFunction(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
        let x = min(max(x, 0), 0.9999) * CGFloat(n), y = min(max(y, 0), 0.9999) * CGFloat(n)
        let ix = Int(x), iy = Int(y)
        var tx = x - CGFloat(ix), ty = y - CGFloat(iy)
        tx = tx * tx * (3 - 2 * tx)
        ty = ty * ty * (3 - 2 * ty)
        let i = iy * (n + 1) + ix
        let a = values[i], b = values[i + 1], c = values[i + n + 1], d = values[i + n + 2]
        return a + (b - a) * tx + (c - a) * ty + (a - b - c + d) * tx * ty
    }
}

/// Textures that every sleeve shares, made once.
private enum SleeveTiles {
    /// Paper grain: soft noise with a few fibres of light and shade.
    static let grain: CGImage? = {
        let n = 200, r = SleeveDice(11)
        guard let g = grey(n, { _, _ in 128 + (r() + r() + r() - 1.5) * 70 }) else { return nil }
        g.setLineCap(.round)
        for _ in 0 ..< 70 {
            let px = 16 + r() * CGFloat(n - 32), py = 16 + r() * CGFloat(n - 32), a = r() * tau, l = 4 + r() * 12
            g.setStrokeColor(r() < 0.5 ? white(0.25 + r() * 0.3) : black(0.15 + r() * 0.2))
            g.setLineWidth(0.5 + r() * 0.6)
            g.move(to: CGPoint(x: px, y: py))
            let control = CGPoint(x: px + cos(a) * l / 2 + (r() - 0.5) * 4, y: py + sin(a) * l / 2 + (r() - 0.5) * 4)
            g.addQuadCurve(to: CGPoint(x: px + cos(a) * l, y: py + sin(a) * l), control: control)
            g.strokePath()
        }
        return g.makeImage()
    }()

    /// A woven emboss, two pixels a thread, with threads of uneven thickness. Covers in the riffle are shown about three
    /// times larger than they are drawn, and wider threads read as coarse cloth rather than card.
    static let linen: CGImage? = {
        let p = 2, n = p * 96, r = SleeveDice(23)
        var rows: [CGFloat] = [], cols: [CGFloat] = []
        for _ in 0 ..< n / p {
            rows.append(0.5 + r() * 0.8)
            cols.append(0.5 + r() * 0.8)
        }
        return grey(n) { x, y in
            let h = sin(.pi * CGFloat(y % p) / CGFloat(p)) * rows[y / p], v = sin(.pi * CGFloat(x % p) / CGFloat(p)) * cols[x / p]
            let over = ((x / p) + (y / p)) & 1 == 1
            return 128 + 46 * (over ? h - v * 0.6 : v - h * 0.6) + (r() - 0.5) * 26
        }?.makeImage()
    }()

    /// An opaque grey picture, with the value of each pixel from `value(x, y)` row by row from the top.
    private static func grey(_ n: Int, _ value: (Int, Int) -> CGFloat) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let g = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let data = g.data?.assumingMemoryBound(to: UInt8.self)
        else { return nil }
        for y in 0 ..< n {
            for x in 0 ..< n {
                let v = UInt8(min(255, max(0, value(x, y))))
                let o = (y * n + x) * 4
                data[o] = v
                data[o + 1] = v
                data[o + 2] = v
                data[o + 3] = 255
            }
        }
        return g
    }

    /// A handwriting face for the pencil marks.
    static func pencilFont(size: CGFloat) -> CTFont {
        for name in ["BradleyHandITCTT-Bold", "Noteworthy-Light"] {
            let font = CTFontCreateWithName(name as CFString, size, nil)
            if (CTFontCopyPostScriptName(font) as String) == name { return font }
        }
        return CTFontCreateWithName("Noteworthy-Light" as CFString, size, nil)
    }
}
