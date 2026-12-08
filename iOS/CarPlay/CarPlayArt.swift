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
}
