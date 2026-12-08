import CarPlay
import UIKit

/// Images for the CarPlay screens. CarPlay scales whatever it gets, so covers are drawn at the size the car asks for
/// to keep memory down, and tiles carry light and dark variants because the car picks the style.
@MainActor
enum CarPlayArt {
    /// A muted glyph on a faint tile, for Recents, Queue and songs without a cover.
    static func tile(symbol: String, size: CGSize, scale: CGFloat) -> UIImage {
        let light = drawTile(symbol: symbol, size: size, scale: scale,
                             background: UIColor(red: 0.93, green: 0.9, blue: 0.88, alpha: 1),
                             glyph: UIColor(red: 74 / 255, green: 51 / 255, blue: 61 / 255, alpha: 0.7))
        let dark = drawTile(symbol: symbol, size: size, scale: scale,
                            background: UIColor(red: 0.17, green: 0.155, blue: 0.16, alpha: 1),
                            glyph: UIColor(red: 232 / 255, green: 217 / 255, blue: 219 / 255, alpha: 0.7))
        let asset = UIImageAsset()
        asset.register(light, with: UITraitCollection(userInterfaceStyle: .light))
        asset.register(dark, with: UITraitCollection(userInterfaceStyle: .dark))
        return asset.image(with: UITraitCollection(userInterfaceStyle: .dark))
    }

    private static func drawTile(symbol: String, size: CGSize, scale: CGFloat, background: UIColor, glyph: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            background.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let config = UIImage.SymbolConfiguration(pointSize: size.height * 0.36, weight: .medium)
            guard let image = UIImage(systemName: symbol, withConfiguration: config)?.withTintColor(glyph, renderingMode: .alwaysOriginal) else { return }
            image.draw(at: CGPoint(x: (size.width - image.size.width) / 2, y: (size.height - image.size.height) / 2))
        }
    }

    /// A cover drawn to fill `size`, cropped to a square. It is kept as JPEG data, a small part of the memory that its
    /// pixels take: Home holds a cover for every album.
    static func cover(_ image: UIImage, size: CGSize, scale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let drawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let side = min(image.size.width, image.size.height)
            let fit = max(size.width, size.height) / max(side, 1)
            let drawn = CGSize(width: image.size.width * fit, height: image.size.height * fit)
            image.draw(in: CGRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2, width: drawn.width, height: drawn.height))
        }
        guard let data = drawn.jpegData(compressionQuality: 0.85), let compressed = UIImage(data: data, scale: scale) else { return drawn }
        return compressed
    }

    /// A Now Playing button glyph. CarPlay recolours it, so only its shape matters.
    static func button(symbol: String, label: String) -> UIImage {
        let size = CPNowPlayingButtonMaximumImageSize
        let config = UIImage.SymbolConfiguration(pointSize: size.height * 0.62, weight: .semibold)
        let image = UIImage(systemName: symbol, withConfiguration: config) ?? UIImage()
        image.accessibilityLabel = label
        return image
    }

    /// A Now Playing button glyph inside a ring that fills with `progress`, 0…1, over a faint full ring: the Vocals
    /// button while the instruments are separated. CarPlay recolours it like the other glyphs and keeps the alpha, so
    /// the ring reads in any car's colours.
    static func button(symbol: String, label: String, progress: Double, scale: CGFloat) -> UIImage {
        let size = CPNowPlayingButtonMaximumImageSize
        let format = UIGraphicsImageRendererFormat()
        // CarPlay copies a drawn button image at the iPhone's scale, so one drawn at the car's 1x or 2x would shrink.
        format.scale = max(scale, 3)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let line = max(2, size.height * 0.07)
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: line / 2 + 1, dy: line / 2 + 1)
            let radius = min(rect.width, rect.height) / 2
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let track = UIBezierPath(arcCenter: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: true)
            track.lineWidth = line
            UIColor.black.withAlphaComponent(0.3).setStroke()
            track.stroke()
            let end = -CGFloat.pi / 2 + .pi * 2 * CGFloat(max(0.03, min(1, progress)))
            let arc = UIBezierPath(arcCenter: center, radius: radius, startAngle: -.pi / 2, endAngle: end, clockwise: true)
            arc.lineWidth = line
            arc.lineCapStyle = .round
            UIColor.black.setStroke()
            arc.stroke()
            let config = UIImage.SymbolConfiguration(pointSize: size.height * 0.36, weight: .semibold)
            guard let glyph = UIImage(systemName: symbol, withConfiguration: config)?.withTintColor(.black, renderingMode: .alwaysOriginal)
            else { return }
            glyph.draw(at: CGPoint(x: center.x - glyph.size.width / 2, y: center.y - glyph.size.height / 2))
            _ = context
        }.withRenderingMode(.alwaysTemplate)
        image.accessibilityLabel = "\(label), \(Int((progress * 100).rounded()))%"
        return image
    }
}
