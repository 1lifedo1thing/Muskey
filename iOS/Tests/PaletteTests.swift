@testable import Muskey
import UIKit
import XCTest

/// The instruments' colours, checked against the ones that the web remote draws for the same values.
final class PaletteTests: XCTestCase {
    private func rgb(_ color: UIColor) -> [Int] {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return [r, g, b].map { Int(($0 * 255).rounded()) }
    }

    /// Piano's volume ring: a dim grey at 0%, the palette's ring at 100%, white at 150%, and darker in light mode.
    func testRingFollowsTheVolume() {
        XCTAssertEqual(rgb(Stem.piano.ring(volume: 0, dark: true)), [77, 83, 113])
        XCTAssertEqual(rgb(Stem.piano.ring(volume: 0.5, dark: true)), [104, 113, 161])
        XCTAssertEqual(rgb(Stem.piano.ring(volume: 1, dark: true)), [131, 144, 211])
        XCTAssertEqual(rgb(Stem.piano.ring(volume: 1.5, dark: true)), [255, 255, 255])
        XCTAssertEqual(rgb(Stem.piano.ring(volume: 1, dark: false)), [70, 79, 140])
        XCTAssertEqual(rgb(Stem.piano.ring(volume: 2, dark: true)), [255, 255, 255], "above 150% the ring stays white")
    }

    func testBassTone() {
        let tone = Stem.bass.tone.dark
        XCTAssertEqual(rgb(Theme.oklch(tone.l, tone.c, tone.h)), [195, 19, 0])
    }
}
