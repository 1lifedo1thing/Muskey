import SwiftUI
import UIKit

/// The web remote's palette (Web/remote.css), in light and dark. Colours resolve with the trait collection, so
/// they follow iOS light and dark mode.
enum Theme {
    static let ink = dynamic(light: rgb(33, 20, 26), dark: rgb(255, 247, 245))
    static let muted = dynamic(light: rgb(74, 51, 61), dark: rgb(232, 217, 219))
    static let background = dynamic(light: rgb(250, 244, 240), dark: rgb(17, 15, 16))
    static let card = dynamic(light: rgb(255, 253, 252), dark: rgb(32, 29, 30))
    static let cardLine = dynamic(light: rgb(33, 20, 26, 0.07), dark: rgb(255, 247, 245, 0.06))
    static let fill = dynamic(light: rgb(33, 20, 26, 0.06), dark: rgb(255, 247, 245, 0.08))
    static let separator = dynamic(light: rgb(33, 20, 26, 0.09), dark: rgb(255, 247, 245, 0.1))

    static let honey = oklch(0.84, 0.13, 74)
    static let honeyInk = rgb(46, 28, 8)
    static let honeyTint = dynamic(light: oklch(0.74, 0.13, 74, 0.2), dark: oklch(0.66, 0.13, 74, 0.22))
    static let honeyText = dynamic(light: oklch(0.45, 0.13, 74), dark: oklch(0.85, 0.13, 74))
    static let redTint = dynamic(light: oklch(0.74, 0.21, 26, 0.36), dark: oklch(0.66, 0.21, 26, 0.34))
    static let redText = dynamic(light: oklch(0.45, 0.21, 26), dark: oklch(0.85, 0.21, 26))
    static let sageTint = dynamic(light: oklch(0.74, 0.065, 150, 0.17), dark: oklch(0.66, 0.065, 150, 0.18))
    static let sageText = dynamic(light: oklch(0.45, 0.065, 150), dark: oklch(0.85, 0.065, 150))
    static let blueTint = dynamic(light: oklch(0.74, 0.055, 245, 0.2), dark: oklch(0.66, 0.055, 245, 0.22))
    static let blueText = dynamic(light: oklch(0.45, 0.055, 245), dark: oklch(0.85, 0.055, 245))
    /// The Tempo buttons that slow the song down and speed it up. The web remote and the Mac HUD use the same colours.
    static let slowerTint = dynamic(light: oklch(0.74, 0.25, 278, 0.23), dark: oklch(0.66, 0.25, 278, 0.25))
    static let slowerText = dynamic(light: oklch(0.45, 0.25, 278), dark: oklch(0.85, 0.25, 278))
    static let fasterTint = dynamic(light: oklch(0.74, 0.24, 18, 0.23), dark: oklch(0.66, 0.24, 18, 0.25))
    static let fasterText = dynamic(light: oklch(0.45, 0.24, 18), dark: oklch(0.85, 0.24, 18))
    static let failed = dynamic(light: oklch(0.58, 0.2, 25), dark: oklch(0.64, 0.2, 25))
    static let failedText = dynamic(light: oklch(0.5, 0.2, 25), dark: oklch(0.78, 0.14, 25))

    static let vinyl = dynamic(light: hex(0x17110F), dark: hex(0x0B0909))
    static let groove = dynamic(light: hex(0x2A2220), dark: hex(0x231D1C))
    static let glass = dynamic(light: rgb(255, 252, 248, 0.55), dark: rgb(40, 34, 34, 0.5))
    static let rim = dynamic(light: rgb(255, 255, 255, 0.55), dark: rgb(255, 255, 255, 0.24))
    static let shadow = dynamic(light: rgb(0, 0, 0, 0.14), dark: rgb(0, 0, 0, 0.4))

    /// Muskey's red-pink for files, used by the listening ring.
    static let fileSource = rgb(222, 74, 92)

    /// The web remote's font: SF Pro Rounded.
    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    // MARK: Helpers

    static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> UIColor {
        UIColor(red: r / 255, green: g / 255, blue: b / 255, alpha: a)
    }

    static func hex(_ v: Int) -> UIColor { rgb(CGFloat((v >> 16) & 0xFF), CGFloat((v >> 8) & 0xFF), CGFloat(v & 0xFF)) }

    /// CSS oklch(l c h / a) to sRGB, so the palette matches the web remote exactly.
    static func oklch(_ l: Double, _ c: Double, _ h: Double, _ alpha: Double = 1) -> UIColor {
        let hr = h * .pi / 180
        let a = c * cos(hr), b = c * sin(hr)
        let l_ = l + 0.3963377774 * a + 0.2158037573 * b
        let m_ = l - 0.1055613458 * a - 0.0638541728 * b
        let s_ = l - 0.0894841775 * a - 1.2914855480 * b
        let L = l_ * l_ * l_, M = m_ * m_ * m_, S = s_ * s_ * s_
        let r = 4.0767416621 * L - 3.3077115913 * M + 0.2309699292 * S
        let g = -1.2684380046 * L + 2.6097574011 * M - 0.3413193965 * S
        let bl = -0.0041960863 * L - 0.7034186147 * M + 1.7076147010 * S
        func gamma(_ x: Double) -> CGFloat {
            let v = max(0, min(1, x))
            return CGFloat(v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055)
        }
        return UIColor(red: gamma(r), green: gamma(g), blue: gamma(bl), alpha: CGFloat(alpha))
    }
}
