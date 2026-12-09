import UIKit

/// Covers for the mock albums in a dozen designs: dark, light, photographic and busy ones, so the sleeves of the riffle
/// can be judged on the kinds of covers a library holds. The design and its details come from the album's name, so
/// each album keeps its cover between launches.
enum MockCovers {
    static func cover(for album: String, side: CGFloat) -> UIImage {
        let designs: [(CGContext, CGFloat, String, SleeveDice) -> Void] = [rings, noir, type, sea, dusk, stripes, swiss, night,
                                                                         bauhaus, blush, checker, neon, halftone]
        let design = designs[Int(SleeveDice.hash("design", album) % UInt32(designs.count))]
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
            design(context.cgContext, side, album, SleeveDice(SleeveDice.hash("cover", album)))
        }
    }

    // MARK: Designs

    /// The mock covers from before: a soft gradient in the album's hue, with rings.
    private static func rings(_ g: CGContext, _ S: CGFloat, _ album: String, _: SleeveDice) {
        let hue = CGFloat(album.unicodeScalars.reduce(7) { ($0 * 31 + Int($1.value)) % 360 }) / 360
        linear(g, S, [UIColor(hue: hue, saturation: 0.3, brightness: 0.62, alpha: 1),
                      UIColor(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.36, brightness: 0.3, alpha: 1)],
               from: .zero, to: CGPoint(x: 0, y: S))
        g.setStrokeColor(UIColor(white: 1, alpha: 0.16).cgColor)
        g.setLineWidth(S * 0.02)
        for i in 0 ..< 6 {
            let r = S * (0.13 + CGFloat(i) * 0.073)
            g.strokeEllipse(in: CGRect(x: S * 0.7 - r, y: S * 0.3 - r, width: r * 2, height: r * 2))
        }
    }

    private static func noir(_ g: CGContext, _ S: CGFloat, _ album: String, _: SleeveDice) {
        fill(g, S, hex(0x111111))
        radial(g, S, CGPoint(x: S * 0.5, y: S * 0.42), S * 0.7, [hex(0x1E1D1C), hex(0x0C0C0C)])
        g.setStrokeColor(hex(0xECE8E0, 0.85).cgColor)
        g.setLineWidth(S * 0.004)
        g.strokeEllipse(in: CGRect(x: S * 0.33, y: S * 0.25, width: S * 0.34, height: S * 0.34))
        text(album.uppercased(), font("AvenirNext-Medium", S * 0.026), hex(0xECE8E0, 0.82), at: CGPoint(x: S * 0.5, y: S * 0.82), centred: true, kern: S * 0.012)
    }

    private static func type(_ g: CGContext, _ S: CGFloat, _ album: String, _: SleeveDice) {
        fill(g, S, hex(0xECE4D5))
        let words = album.uppercased().split(separator: " ").prefix(2).map(String.init)
        let size = S * (words.map(\.count).max() ?? 4 > 6 ? 0.17 : 0.27)
        for (i, word) in words.enumerated() {
            text(word, font("HelveticaNeue-CondensedBlack", size), hex(0x1B1918), at: CGPoint(x: S * 0.055, y: S * 0.05 + CGFloat(i) * size * 0.92))
        }
        g.setFillColor(hex(0xC4452C).cgColor)
        g.fillEllipse(in: CGRect(x: S * 0.77, y: S * 0.78, width: S * 0.12, height: S * 0.12))
        text("SIDE A", font("HelveticaNeue-Medium", S * 0.03), hex(0x1B1918), at: CGPoint(x: S * 0.06, y: S * 0.88), kern: S * 0.01)
    }

    private static func sea(_ g: CGContext, _ S: CGFloat, _ album: String, _ r: SleeveDice) {
        g.saveGState()
        g.clip(to: CGRect(x: 0, y: 0, width: S, height: S * 0.56))
        linear(g, S, [hex(0xC7D3DA), hex(0xF3EBDF)], from: .zero, to: CGPoint(x: 0, y: S * 0.56))
        g.restoreGState()
        g.saveGState()
        g.clip(to: CGRect(x: 0, y: S * 0.56, width: S, height: S * 0.44))
        linear(g, S, [hex(0x3E6D86), hex(0x0F283A)], from: CGPoint(x: 0, y: S * 0.56), to: CGPoint(x: 0, y: S))
        g.restoreGState()
        for _ in 0 ..< 70 {
            let d = r(), y = (0.565 + d * d * 0.3) * S, w = (0.01 + r() * 0.05) * S * (1 - d * 0.5), x = 0.5 * S + (r() - 0.5) * 0.22 * S * (0.4 + d)
            g.setFillColor(UIColor(red: 1, green: 0.97, blue: 0.9, alpha: (0.15 + r() * 0.5) * (1 - d)).cgColor)
            g.fill(CGRect(x: x - w / 2, y: y, width: w, height: max(1, 0.002 * S)))
        }
        text(album.uppercased(), font("AvenirNext-DemiBold", S * 0.032), .white.withAlphaComponent(0.92), at: CGPoint(x: S * 0.07, y: S * 0.87), kern: S * 0.012)
    }

    private static func dusk(_ g: CGContext, _ S: CGFloat, _ album: String, _ r: SleeveDice) {
        linear(g, S, [hex(0x211B42), hex(0x69386A), hex(0xCF6458), hex(0xEFA868), hex(0xF5C88C)], from: .zero, to: CGPoint(x: 0, y: S),
               locations: [0, 0.36, 0.6, 0.72, 0.8])
        radial(g, S, CGPoint(x: S * 0.64, y: S * 0.67), S * 0.34, [hex(0xFFDDA0, 0.6), hex(0xFFDDA0, 0)])
        g.setFillColor(hex(0xFFF3D6).cgColor)
        g.fillEllipse(in: CGRect(x: S * 0.588, y: S * 0.623, width: S * 0.104, height: S * 0.104))
        for (base, amp, color) in [(0.72, 0.022, 0x6A3657), (0.8, 0.03, 0x47243F), (0.89, 0.025, 0x26152A)] {
            let p1 = r() * .pi * 2, p2 = r() * .pi * 2, f1 = 1 + r() * 1.5, f2 = 3 + r() * 3
            g.move(to: CGPoint(x: 0, y: S))
            for i in 0 ... 80 {
                let t = CGFloat(i) / 80
                g.addLine(to: CGPoint(x: t * S, y: base * S - amp * S * (0.65 * sin(t * f1 * .pi + p1) + 0.35 * sin(t * f2 * .pi + p2))))
            }
            g.addLine(to: CGPoint(x: S, y: S))
            g.closePath()
            g.setFillColor(hex(color).cgColor)
            g.fillPath()
        }
        text(album.uppercased(), font("AvenirNext-DemiBold", S * 0.034), hex(0xFFF6EC, 0.92), at: CGPoint(x: S * 0.075, y: S * 0.08), kern: S * 0.012)
    }

    private static func stripes(_ g: CGContext, _ S: CGFloat, _ album: String, _: SleeveDice) {
        fill(g, S, hex(0x3A2318))
        let colors = [0xE9D6A8, 0xE8A33D, 0xD9682E, 0xB8402E, 0x7A2E3A], w = S * 0.085
        for (i, color) in colors.enumerated() {
            g.setStrokeColor(hex(color).cgColor)
            g.setLineWidth(w + 1)
            g.addArc(center: CGPoint(x: 0, y: S), radius: S * 0.92 - CGFloat(i) * w, startAngle: -.pi / 2, endAngle: 0, clockwise: false)
            g.strokePath()
        }
        let words = album.split(separator: " ").map(String.init)
        for (i, word) in words.prefix(2).enumerated() {
            text(word, font("Georgia-BoldItalic", S * 0.09), hex(0xE9D6A8), at: CGPoint(x: S * 0.93, y: S * (0.06 + CGFloat(i) * 0.1)), right: true)
        }
    }

    private static func swiss(_ g: CGContext, _ S: CGFloat, _ album: String, _: SleeveDice) {
        fill(g, S, hex(0xF2EFE8))
        g.setFillColor(hex(0xD0392A).cgColor)
        g.fillEllipse(in: CGRect(x: S * 0.38, y: S * 0.13, width: S * 0.5, height: S * 0.5))
        g.saveGState()
        g.translateBy(x: S * 0.5, y: S * 0.62)
        g.rotate(by: -0.5)
        g.setFillColor(hex(0x161514).cgColor)
        g.fill(CGRect(x: -0.8 * S, y: -0.03 * S, width: 1.6 * S, height: 0.05 * S))
        g.fill(CGRect(x: -0.8 * S, y: 0.06 * S, width: 1.6 * S, height: 0.018 * S))
        g.restoreGState()
        text(album, font("HelveticaNeue-Bold", S * 0.075), hex(0x161514), at: CGPoint(x: S * 0.06, y: S * 0.05))
        text("Side A / Side B", font("HelveticaNeue-Medium", S * 0.02), hex(0x161514), at: CGPoint(x: S * 0.94, y: S * 0.92), right: true)
    }

    private static func night(_ g: CGContext, _ S: CGFloat, _ album: String, _ r: SleeveDice) {
        linear(g, S, [hex(0x0B132B), hex(0x1F2F5A)], from: .zero, to: CGPoint(x: 0, y: S))
        for _ in 0 ..< 230 {
            let rr = (0.0007 + pow(r(), 3) * 0.0022) * S, x = r() * S, y = r() * S * 0.85
            g.setFillColor(UIColor(red: 1, green: 1, blue: 0.96, alpha: 0.3 + r() * 0.6).cgColor)
            g.fillEllipse(in: CGRect(x: x - rr, y: y - rr, width: rr * 2, height: rr * 2))
        }
        radial(g, S, CGPoint(x: S * 0.7, y: S * 0.28), S * 0.2, [hex(0xF2EAD0, 0.22), hex(0xF2EAD0, 0)])
        let R = S * 0.07, moon = CGRect(x: S * 0.7 - R, y: S * 0.28 - R, width: R * 2, height: R * 2)
        g.saveGState()
        g.addEllipse(in: moon)
        g.clip()
        g.addRect(moon)
        g.addEllipse(in: moon.offsetBy(dx: R * 0.42, dy: -R * 0.22).insetBy(dx: R * 0.08, dy: R * 0.08))
        g.setFillColor(hex(0xF2EAD0).cgColor)
        g.fillPath(using: .evenOdd)
        g.restoreGState()
        text(album.uppercased(), font("HelveticaNeue-Bold", S * 0.068), hex(0xF4EFE2), at: CGPoint(x: S * 0.07, y: S * 0.8))
    }

    private static func bauhaus(_ g: CGContext, _ S: CGFloat, _ album: String, _ r: SleeveDice) {
        let palette = [0xD9A53B, 0x2E6F73, 0xB5452F, 0xEDE3CF, 0x1D1B1A].map { hex($0).cgColor }, n = 4, c = S / CGFloat(n)
        for y in 0 ..< n {
            for x in 0 ..< n {
                let bi = Int(r() * 5), fi = (bi + 1 + Int(r() * 4)) % 5, X = CGFloat(x) * c, Y = CGFloat(y) * c
                g.setFillColor(palette[bi])
                g.fill(CGRect(x: X, y: Y, width: c + 1, height: c + 1))
                let kind = Int(r() * 4), o = Int(r() * 4)
                g.saveGState()
                g.clip(to: CGRect(x: X, y: Y, width: c, height: c))
                g.setFillColor(palette[fi])
                switch kind {
                case 0: g.fillEllipse(in: CGRect(x: X + c * 0.12, y: Y + c * 0.12, width: c * 0.76, height: c * 0.76))
                case 1:
                    let a = CGFloat(o) * .pi / 2
                    g.move(to: CGPoint(x: X + c / 2, y: Y + c / 2))
                    g.addArc(center: CGPoint(x: X + c / 2, y: Y + c / 2), radius: c / 2, startAngle: a, endAngle: a + .pi, clockwise: false)
                    g.fillPath()
                case 2:
                    let cx = X + CGFloat(o & 1) * c, cy = Y + CGFloat(o >> 1) * c
                    g.fillEllipse(in: CGRect(x: cx - c, y: cy - c, width: c * 2, height: c * 2))
                default: g.fill(CGRect(x: X + c * 0.25, y: Y + c * 0.25, width: c * 0.5, height: c * 0.5))
                }
                g.restoreGState()
            }
        }
        g.setFillColor(palette[3])
        g.fill(CGRect(x: 0, y: 3 * c, width: 2 * c, height: c))
        text(album.uppercased(), font("HelveticaNeue-Bold", S * 0.04), hex(0x1D1B1A), at: CGPoint(x: c * 0.15, y: c * 3.35))
    }

    private static func blush(_ g: CGContext, _ S: CGFloat, _ album: String, _: SleeveDice) {
        linear(g, S, [hex(0xF4CDB8), hex(0xEAA9B9), hex(0xC8B4DE)], from: .zero, to: CGPoint(x: S, y: S), locations: [0, 0.55, 1])
        radial(g, S, CGPoint(x: S * 0.3, y: S * 0.72), S * 0.45, [hex(0xFFE6D2, 0.8), hex(0xFFE6D2, 0)])
        radial(g, S, CGPoint(x: S * 0.76, y: S * 0.3), S * 0.4, [hex(0xF2A0B6, 0.5), hex(0xF2A0B6, 0)])
        text(album.lowercased(), font("Georgia-Italic", S * 0.064), .white.withAlphaComponent(0.92), at: CGPoint(x: S * 0.08, y: S * 0.08))
    }

    private static func checker(_ g: CGContext, _ S: CGFloat, _ album: String, _: SleeveDice) {
        let c = S / 8
        for y in 0 ..< 6 {
            for x in 0 ..< 8 {
                g.setFillColor(hex((x + y) % 2 == 1 ? 0xEFE5D3 : 0xB3352B).cgColor)
                g.fill(CGRect(x: CGFloat(x) * c, y: CGFloat(y) * c, width: c + 1, height: c + 1))
            }
        }
        g.setFillColor(hex(0x151414).cgColor)
        g.fill(CGRect(x: 0, y: S * 0.7, width: S, height: S * 0.3))
        text(album.uppercased(), font("HelveticaNeue-CondensedBlack", S * 0.1), hex(0xEFE5D3), at: CGPoint(x: S * 0.07, y: S * 0.76))
    }

    private static func neon(_ g: CGContext, _ S: CGFloat, _ album: String, _: SleeveDice) {
        fill(g, S, hex(0x0A0912))
        g.setBlendMode(.screen)
        radial(g, S, CGPoint(x: S * 0.32, y: S * 0.34), S * 0.46, [hex(0xFF3D8B, 0.85), hex(0xFF3D8B, 0)])
        radial(g, S, CGPoint(x: S * 0.72, y: S * 0.58), S * 0.42, [hex(0x2FC8FF, 0.7), hex(0x2FC8FF, 0)])
        radial(g, S, CGPoint(x: S * 0.48, y: S * 0.94), S * 0.45, [hex(0x6B3CFF, 0.7), hex(0x6B3CFF, 0)])
        g.setBlendMode(.normal)
        text(album.uppercased(), font("AvenirNext-UltraLight", S * 0.04), .white.withAlphaComponent(0.9), at: CGPoint(x: S * 0.5, y: S * 0.5),
             centred: true, kern: S * 0.03)
    }

    private static func halftone(_ g: CGContext, _ S: CGFloat, _ album: String, _: SleeveDice) {
        fill(g, S, hex(0xF0CF3A))
        let sp = S / 26
        g.setFillColor(hex(0x191714).cgColor)
        var y = -sp
        while y < S + sp {
            var x = -sp
            let ox = Int(y / sp) % 2 == 1 ? sp / 2 : 0
            while x < S + sp {
                let k = min(1, max(0, ((x + ox + y) / (2 * S) - 0.28) / 0.65)), rr = sp * 0.56 * pow(k, 0.9)
                if rr > 0.4 { g.fillEllipse(in: CGRect(x: x + ox - rr, y: y - rr, width: rr * 2, height: rr * 2)) }
                x += sp
            }
            y += sp
        }
        text(album.uppercased(), font("HelveticaNeue-CondensedBlack", S * 0.1), hex(0x191714), at: CGPoint(x: S * 0.06, y: S * 0.06))
    }

    // MARK: Helpers

    private static func hex(_ value: Int, _ alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
    }

    private static func font(_ name: String, _ size: CGFloat) -> UIFont {
        UIFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: .bold)
    }

    private static func fill(_ g: CGContext, _ S: CGFloat, _ color: UIColor) {
        g.setFillColor(color.cgColor)
        g.fill(CGRect(x: 0, y: 0, width: S, height: S))
    }

    private static func linear(_ g: CGContext, _: CGFloat, _ colors: [UIColor], from: CGPoint, to: CGPoint, locations: [CGFloat]? = nil) {
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors.map(\.cgColor) as CFArray, locations: locations)
        else { return }
        g.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private static func radial(_ g: CGContext, _: CGFloat, _ centre: CGPoint, _ radius: CGFloat, _ colors: [UIColor]) {
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors.map(\.cgColor) as CFArray, locations: nil)
        else { return }
        g.drawRadialGradient(gradient, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: radius, options: [])
    }

    /// Text with its top left corner at `point`, or its top right corner, or its top centre.
    private static func text(_ string: String, _ font: UIFont, _ color: UIColor, at point: CGPoint, right: Bool = false,
                             centred: Bool = false, kern: CGFloat = 0) {
        let text = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .kern: kern])
        let width = text.size().width
        let x = right ? point.x - width : centred ? point.x - width / 2 : point.x
        text.draw(at: CGPoint(x: x, y: point.y))
    }
}
