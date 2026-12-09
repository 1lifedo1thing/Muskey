import SwiftUI
import UIKit

extension UIImage {
    /// The cover's most colourful tone and its average tone, for the glow behind the record. Same weighting as the
    /// web remote: each pixel counts by the square of its saturation times its brightness, so a grey cover falls back
    /// to its average.
    func glowColors() -> (vivid: Color, average: Color)? {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let cg = cgImage,
              let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var vivid = (r: 0.0, g: 0.0, b: 0.0, w: 0.0), plain = (r: 0.0, g: 0.0, b: 0.0, n: 0.0)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]), g = Double(pixels[i + 1]), b = Double(pixels[i + 2])
            let high = max(r, g, b), low = min(r, g, b)
            let weight = high > 0 ? pow((high - low) / high, 2) * (high / 255) : 0
            vivid.r += r * weight; vivid.g += g * weight; vivid.b += b * weight; vivid.w += weight
            plain.r += r; plain.g += g; plain.b += b; plain.n += 1
        }
        guard plain.n > 0 else { return nil }
        let average = Color(red: plain.r / plain.n / 255, green: plain.g / plain.n / 255, blue: plain.b / plain.n / 255)
        let strong = vivid.w > 2 ? Color(red: vivid.r / vivid.w / 255, green: vivid.g / vivid.w / 255, blue: vivid.b / vivid.w / 255) : average
        return (strong, average)
    }

    /// The cover reduced to `CoverVeil.cells` on each side, as sRGB components from 0 to 1, row by row. Each cell is
    /// the average of a block of a larger copy, which is close to what a strong blur leaves of the cover.
    func veilCells() -> [CoverVeil.RGB] {
        let cells = CoverVeil.cells, block = 4, side = cells * block
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let cg = cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return [] }
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var result: [CoverVeil.RGB] = []
        result.reserveCapacity(cells * cells)
        for cy in 0 ..< cells {
            for cx in 0 ..< cells {
                var sum = CoverVeil.RGB(0, 0, 0)
                for y in cy * block ..< (cy + 1) * block {
                    for x in cx * block ..< (cx + 1) * block {
                        let i = (y * side + x) * 4
                        sum += CoverVeil.RGB(Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2]))
                    }
                }
                result.append(sum / Double(block * block * 255))
            }
        }
        return result
    }

    /// How strong the veil over this cover is in the dark or light appearance, worked out once for each image.
    @MainActor func veilOpacity(dark: Bool) -> Double {
        if let saved = CoverVeil.saved.object(forKey: self) { return dark ? saved.dark : saved.light }
        let cells = veilCells()
        let saved = CoverVeil.Saved(light: CoverVeil.opacity(cells: cells, dark: false), dark: CoverVeil.opacity(cells: cells, dark: true))
        CoverVeil.saved.setObject(saved, forKey: self)
        return dark ? saved.dark : saved.light
    }
}

/// The veil over a blurred cover that keeps the theme's text readable on it: white under the dark text of the light
/// appearance and black under the light text of the dark one, only as strong as the cover needs, so a pale cover in
/// light mode or a dark one in dark mode keeps most of its colour.
enum CoverVeil {
    /// sRGB components from 0 to 1, as the screen stores them.
    typealias RGB = SIMD3<Double>

    /// WCAG's contrast for text under 18 points, which the faintest text of a list keeps against the veiled cover.
    static let target = 4.5
    /// The faintest text of the lists over a cover: `Theme.muted` at this opacity, as the numbers, the lengths and the
    /// artists are drawn there.
    static let mutedOpacity = 0.75
    /// The least veil, so every cover reads as the same frosted sleeve, also one that has the contrast without it.
    static let minimum = 0.3
    /// Cells on each side of the small copy of the cover.
    static let cells = 8
    /// The share of the cells that are allowed to be darker than the one checked in the light appearance, or brighter in
    /// the dark one. A small spot that the blur spreads thin doesn't take the veil to its strongest.
    static let percentile = 0.05

    final class Saved {
        let light: Double
        let dark: Double

        init(light: Double, dark: Double) {
            self.light = light
            self.dark = dark
        }
    }

    /// The veils already worked out, by cover image. The image is held weakly, so the entry goes with its cover.
    @MainActor static let saved = NSMapTable<UIImage, Saved>.weakToStrongObjects()

    static let white = RGB(1, 1, 1)
    static let black = RGB(0, 0, 0)

    /// The veil's colour: white under dark text, black under light text.
    static func colour(dark: Bool) -> RGB { dark ? black : white }

    /// A component in linear light.
    static func linear(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    /// WCAG's relative luminance.
    static func luminance(_ c: RGB) -> Double {
        0.2126 * linear(c.x) + 0.7152 * linear(c.y) + 0.0722 * linear(c.z)
    }

    static func ratio(_ a: RGB, _ b: RGB) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// `top` drawn at `opacity` over `bottom`. The screen blends the stored sRGB values, so the mix is done on those,
    /// and only the contrast is worked out in linear light.
    static func over(_ top: RGB, _ bottom: RGB, opacity: Double) -> RGB {
        bottom + (top - bottom) * opacity
    }

    /// The contrast of the text over a cell of the cover under a veil of `opacity`, or 0 while the veil hasn't yet
    /// taken the cell past the text, where more veil first lowers the contrast.
    static func contrast(cell: RGB, dark: Bool, opacity: Double, text: RGB, textOpacity: Double = mutedOpacity) -> Double {
        let veiled = over(colour(dark: dark), cell, opacity: opacity)
        let drawn = over(text, veiled, opacity: textOpacity)
        let lighter = luminance(veiled) > luminance(drawn)
        guard lighter != dark else { return 0 }
        return ratio(veiled, drawn)
    }

    /// The least veil, from `minimum` up in hundredths, that gives the text the `target` contrast over the cell. A full
    /// veil is the page itself, white or black.
    static func opacity(cell: RGB, dark: Bool, text: RGB, textOpacity: Double = mutedOpacity) -> Double {
        var opacity = minimum
        while opacity < 1 {
            if contrast(cell: cell, dark: dark, opacity: opacity, text: text, textOpacity: textOpacity) >= target { return opacity }
            opacity = min(1, opacity + 0.01)
        }
        return 1
    }

    /// The cell that stands for the cover: one of the darkest under dark text, one of the brightest under light text.
    static func worstCell(_ cells: [RGB], dark: Bool) -> RGB? {
        guard !cells.isEmpty else { return nil }
        let sorted = cells.sorted { luminance($0) < luminance($1) }
        let n = Int((Double(sorted.count - 1) * percentile).rounded())
        return dark ? sorted[sorted.count - 1 - n] : sorted[n]
    }

    /// The veil for a cover from its cells, for `Theme.muted` in that appearance. Without cells, the least veil.
    static func opacity(cells: [RGB], dark: Bool) -> Double {
        guard let cell = worstCell(cells, dark: dark) else { return minimum }
        return opacity(cell: cell, dark: dark, text: muted(dark: dark))
    }

    /// `Theme.muted` in one appearance.
    static func muted(dark: Bool) -> RGB {
        let colour = UIColor(Theme.muted).resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        colour.getRed(&r, green: &g, blue: &b, alpha: &a)
        return RGB(Double(r), Double(g), Double(b))
    }
}

/// Behind a list on the back of a sleeve: the cover, blurred to its colours, under a veil of white or black that keeps
/// the text readable over it, as strong as this cover needs. Without a cover, the card colour with the cover's glow.
struct CoverBackdrop: View {
    let cover: UIImage?
    var glow: (vivid: Color, average: Color)?
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            Theme.card
            if let cover {
                Image(uiImage: cover)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .blur(radius: size * 0.08, opaque: true)
                    // The blur darkens the edges; a little larger, they stay outside the sleeve.
                    .scaleEffect(1.15)
            } else if let glow {
                RadialGradient(stops: [
                    .init(color: glow.average.opacity(dark ? 0.3 : 0.34), location: 0),
                    .init(color: glow.vivid.opacity(dark ? 0.26 : 0.2), location: 0.55),
                    .init(color: .clear, location: 1),
                ], center: .center, startRadius: 0, endRadius: size * 0.7)
            }
            (dark ? Color.black : Color.white).opacity(cover?.veilOpacity(dark: dark) ?? CoverVeil.minimum)
        }
        .frame(width: size, height: size)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
