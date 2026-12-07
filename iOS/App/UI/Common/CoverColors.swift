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
}
