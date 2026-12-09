@testable import Muskey
import SwiftUI
import UIKit
import XCTest

/// The veil over a blurred cover behind the lists on the back of the disc and of the riffle's front cover: white under
/// the dark text of the light appearance and black under the light text of the dark one, as strong as the cover needs
/// for the muted text to keep WCAG's 4.5:1.
final class CoverVeilTests: XCTestCase {
    private typealias RGB = CoverVeil.RGB

    private func grey(_ v: Double) -> RGB { RGB(v, v, v) }

    /// The contrast of the muted text over the worst cell of a cover, under the veil worked out for it.
    private func contrast(_ cells: [RGB], dark: Bool) -> (opacity: Double, ratio: Double) {
        let opacity = CoverVeil.opacity(cells: cells, dark: dark)
        let cell = CoverVeil.worstCell(cells, dark: dark)!
        return (opacity, CoverVeil.contrast(cell: cell, dark: dark, opacity: opacity, text: CoverVeil.muted(dark: dark)))
    }

    func testMutedIsTheThemeColour() {
        let light = CoverVeil.muted(dark: false), dark = CoverVeil.muted(dark: true)
        XCTAssertEqual(light.x * 255, 74, accuracy: 0.6)
        XCTAssertEqual(light.y * 255, 51, accuracy: 0.6)
        XCTAssertEqual(light.z * 255, 61, accuracy: 0.6)
        XCTAssertEqual(dark.x * 255, 232, accuracy: 0.6)
        XCTAssertEqual(dark.y * 255, 217, accuracy: 0.6)
    }

    func testLuminanceAndRatioMatchWCAG() {
        XCTAssertEqual(CoverVeil.luminance(grey(1)), 1, accuracy: 1e-9)
        XCTAssertEqual(CoverVeil.luminance(grey(0)), 0, accuracy: 1e-9)
        XCTAssertEqual(CoverVeil.ratio(grey(1), grey(0)), 21, accuracy: 1e-9)
        // #767676 is the lightest grey with 4.5:1 on white.
        XCTAssertEqual(CoverVeil.ratio(grey(0x76 / 255.0), grey(1)), 4.54, accuracy: 0.01)
    }

    func testEveryPlainCoverReachesTheTarget() {
        for (name, value) in [("mid grey", 0.5), ("black", 0.0), ("white", 1.0), ("dark grey", 0.25), ("light grey", 0.8)] {
            for dark in [false, true] {
                let result = contrast([RGB](repeating: grey(value), count: 64), dark: dark)
                XCTAssertGreaterThanOrEqual(result.ratio, CoverVeil.target, "\(name) in \(dark ? "dark" : "light")")
                XCTAssertGreaterThanOrEqual(result.opacity, CoverVeil.minimum)
                XCTAssertLessThanOrEqual(result.opacity, 1)
            }
        }
    }

    func testTheVeilIsTheLeastThatReachesTheTarget() {
        for dark in [false, true] {
            let cells = [RGB](repeating: grey(0.5), count: 64)
            let result = contrast(cells, dark: dark)
            XCTAssertGreaterThan(result.opacity, CoverVeil.minimum, "a mid grey needs more than the least veil")
            let less = CoverVeil.contrast(cell: grey(0.5), dark: dark, opacity: result.opacity - 0.01, text: CoverVeil.muted(dark: dark))
            XCTAssertLessThan(less, CoverVeil.target, "a hundredth less would do in \(dark ? "dark" : "light")")
        }
    }

    func testACoverWithEnoughContrastGetsTheLeastVeil() {
        // A white cover under dark text, and a black one under light text.
        XCTAssertEqual(CoverVeil.opacity(cells: [RGB](repeating: grey(1), count: 64), dark: false), CoverVeil.minimum)
        XCTAssertEqual(CoverVeil.opacity(cells: [RGB](repeating: grey(0), count: 64), dark: true), CoverVeil.minimum)
        XCTAssertEqual(CoverVeil.opacity(cells: [RGB](repeating: RGB(0.95, 0.92, 0.8), count: 64), dark: false), CoverVeil.minimum)
    }

    func testTheOppositeCoverTakesAStrongVeil() {
        XCTAssertGreaterThan(CoverVeil.opacity(cells: [RGB](repeating: grey(0), count: 64), dark: false), 0.6)
        XCTAssertGreaterThan(CoverVeil.opacity(cells: [RGB](repeating: grey(1), count: 64), dark: true), 0.6)
    }

    /// A cover that is mostly light with a dark band: the band sets the veil under dark text, and the light part under
    /// light text.
    func testTheWorstPartOfTheCoverSetsTheVeil() {
        let cells = (0 ..< 64).map { $0 < 16 ? grey(0.1) : grey(0.9) }
        XCTAssertEqual(CoverVeil.worstCell(cells, dark: false), grey(0.1))
        XCTAssertEqual(CoverVeil.worstCell(cells, dark: true), grey(0.9))
        for dark in [false, true] {
            XCTAssertGreaterThanOrEqual(contrast(cells, dark: dark).ratio, CoverVeil.target)
        }
        // A single dark spot, which the blur spreads thin, doesn't take the veil to its strongest.
        let spot = (0 ..< 64).map { $0 == 0 ? grey(0) : grey(0.95) }
        XCTAssertEqual(CoverVeil.opacity(cells: spot, dark: false), CoverVeil.minimum)
    }

    @MainActor
    func testCoverImagesInBothAppearances() {
        func image(_ colour: UIColor) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: 120, height: 120)).image { context in
                colour.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
            }
        }
        for (name, colour) in [("mid grey", UIColor(white: 0.5, alpha: 1)), ("black", .black), ("white", .white),
                                ("pale yellow", UIColor(red: 1, green: 0.97, blue: 0.85, alpha: 1))] {
            let cover = image(colour)
            let cells = cover.veilCells()
            XCTAssertEqual(cells.count, CoverVeil.cells * CoverVeil.cells, name)
            for dark in [false, true] {
                let opacity = cover.veilOpacity(dark: dark)
                let cell = CoverVeil.worstCell(cells, dark: dark)!
                let ratio = CoverVeil.contrast(cell: cell, dark: dark, opacity: opacity, text: CoverVeil.muted(dark: dark))
                XCTAssertGreaterThanOrEqual(ratio, CoverVeil.target, "\(name) in \(dark ? "dark" : "light")")
                // Worked out once for each image.
                XCTAssertEqual(cover.veilOpacity(dark: dark), opacity)
            }
        }
    }
}

/// The turn of the riffle's front cover over to its songs and back.
final class CoverFlipMotionTests: XCTestCase {
    /// A finger that moves `share` of the cover's side across it in `duration` seconds, in events at 120 Hz, and
    /// lifts after resting for `rest` seconds.
    private func drag(_ m: inout CoverFlipMotion, share: Double, duration: Double, rest: Double = 0) {
        var t = 10.0
        m.begin(at: t)
        let steps = max(1, Int(duration * 120))
        for i in 1 ... steps {
            t += duration / Double(steps)
            m.drag(share * Double(i) / Double(steps), at: t)
        }
        t += rest
        m.release(at: t)
    }

    private func settle(_ m: inout CoverFlipMotion) {
        var frames = 0
        while m.moving, frames < 1200 {
            m.step(1.0 / 120)
            frames += 1
        }
        XCTAssertFalse(m.moving, "the cover still turns after 10 seconds")
    }

    func testASlowDragPastHalfWayShowsTheBack() {
        var m = CoverFlipMotion()
        drag(&m, share: 0.6, duration: 1.2, rest: 0.2)
        settle(&m)
        XCTAssertEqual(m.angle, 180)
        XCTAssertTrue(m.showsBack)
        XCTAssertTrue(m.restsOnBack)
    }

    func testAShortSlowDragTurnsBackToTheFront() {
        var m = CoverFlipMotion()
        drag(&m, share: -0.3, duration: 1, rest: 0.2)
        settle(&m)
        XCTAssertEqual(m.angle, 0)
        XCTAssertTrue(m.restsOnFront)
    }

    func testAFlickTurnsItOverInItsDirection() {
        var m = CoverFlipMotion()
        drag(&m, share: -0.2, duration: 0.06)
        settle(&m)
        XCTAssertEqual(m.angle, -180)
        XCTAssertTrue(m.showsBack)
    }

    func testTheBackTurnsToTheFrontEitherWay() {
        for share in [0.7, -0.7] {
            var m = CoverFlipMotion()
            m.set(180)
            drag(&m, share: share, duration: 0.8, rest: 0.2)
            settle(&m)
            XCTAssertEqual(m.angle, 0, "a drag of \(share)")
            XCTAssertTrue(m.restsOnFront)
        }
    }

    func testADragTurnsAtMostHalfWayRound() {
        var m = CoverFlipMotion()
        m.begin(at: 0)
        m.drag(3, at: 0.5)
        XCTAssertEqual(m.angle, 180)
        m.drag(-3, at: 1)
        XCTAssertEqual(m.angle, -180)
    }

    func testAFlickAgainstAWellStartedTurnGoesBack() {
        var m = CoverFlipMotion()
        m.begin(at: 0)
        m.drag(0.4, at: 0.5)
        m.release(velocity: -900)
        settle(&m)
        XCTAssertEqual(m.angle, 0)
    }

    func testVoiceOverTurnsOverAndBack() {
        var m = CoverFlipMotion()
        m.turn(toBack: true)
        settle(&m)
        XCTAssertTrue(m.restsOnBack)
        m.turn(toBack: false)
        settle(&m)
        XCTAssertTrue(m.restsOnFront)
        XCTAssertEqual(m.progress, 0, accuracy: 1e-9)
    }
}
