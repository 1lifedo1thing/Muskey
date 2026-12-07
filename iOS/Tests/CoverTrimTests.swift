import CoreGraphics
@testable import Muskey
import XCTest

/// Covers with the black bars of video thumbnails lose them, and covers that are dark on purpose stay whole.
final class CoverTrimTests: XCTestCase {
    /// An image of `size` filled with black, with a colourful picture drawn in `picture` (y counted from the top).
    private func image(_ width: Int, _ height: Int, picture: CGRect?, draw: ((CGContext) -> Void)? = nil) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let picture {
            let flipped = CGRect(x: picture.minX, y: CGFloat(height) - picture.maxY, width: picture.width, height: picture.height)
            context.saveGState()
            context.clip(to: flipped)
            let colors = [CGColor(srgbRed: 0.86, green: 0.24, blue: 0.16, alpha: 1), CGColor(srgbRed: 0.16, green: 0.35, blue: 0.9, alpha: 1)] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1])!
            context.drawLinearGradient(gradient, start: CGPoint(x: flipped.minX, y: flipped.minY), end: CGPoint(x: flipped.maxX, y: flipped.maxY), options: [])
            context.setFillColor(CGColor(srgbRed: 0.95, green: 0.9, blue: 0.4, alpha: 1))
            context.fillEllipse(in: flipped.insetBy(dx: flipped.width * 0.3, dy: flipped.height * 0.3))
            context.restoreGState()
        }
        draw?(context)
        return context.makeImage()!
    }

    private func brightest(_ image: CGImage, x: Int, y: Int) -> UInt8 {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        let p = context.data!.assumingMemoryBound(to: UInt8.self)
        return max(p[0], p[1], p[2])
    }

    func testLetterboxedThumbnailLosesItsBars() {
        // A 16:9 picture in a 4:3 thumbnail, like YouTube's hqdefault.
        let cover = image(480, 360, picture: CGRect(x: 0, y: 45, width: 480, height: 270))
        let bars = CoverTrim.bars(in: cover)
        XCTAssert((45 ... 50).contains(bars.top), "\(bars)")
        XCTAssert((45 ... 50).contains(bars.bottom), "\(bars)")
        XCTAssertEqual(bars.left, 0)
        XCTAssertEqual(bars.right, 0)
        let filled = try! XCTUnwrap(CoverTrim.filled(cover))
        XCTAssertEqual(filled.width, filled.height)
        XCTAssert((260 ... 270).contains(filled.width), "\(filled.width)")
        for (x, y) in [(0, 0), (filled.width - 1, 0), (0, filled.height - 1), (filled.width - 1, filled.height - 1)] {
            XCTAssertGreaterThan(brightest(filled, x: x, y: y), 60, "corner \(x),\(y) is still black")
        }
    }

    func testPillarboxedCoverLosesItsBars() {
        // A square picture in a 4:3 frame, with bars on the left and the right.
        let cover = image(640, 480, picture: CGRect(x: 80, y: 0, width: 480, height: 480))
        let bars = CoverTrim.bars(in: cover)
        XCTAssert((80 ... 86).contains(bars.left), "\(bars)")
        XCTAssert((80 ... 86).contains(bars.right), "\(bars)")
        XCTAssertEqual(bars.top, 0)
        XCTAssertEqual(bars.bottom, 0)
        let filled = try! XCTUnwrap(CoverTrim.filled(cover))
        XCTAssertEqual(filled.width, filled.height)
        XCTAssertGreaterThan(brightest(filled, x: 0, y: filled.height / 2), 60)
        XCTAssertGreaterThan(brightest(filled, x: filled.width - 1, y: filled.height / 2), 60)
    }

    func testSquareCropOfALetterboxedThumbnailLosesItsBars() {
        // A downloader that crops the thumbnail to a square keeps the bars above and below the picture.
        let cover = image(360, 360, picture: CGRect(x: 0, y: 45, width: 360, height: 270))
        let filled = try! XCTUnwrap(CoverTrim.filled(cover))
        XCTAssertEqual(filled.width, filled.height)
        XCTAssert((260 ... 270).contains(filled.width), "\(filled.width)")
    }

    func testDarkCoverStaysWhole() {
        // Black at the top and the bottom that fades into a dim picture, with no edge, and a small bright title.
        let cover = image(600, 600, picture: nil) { context in
            let colors = [CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), CGColor(srgbRed: 0.28, green: 0.24, blue: 0.36, alpha: 1),
                          CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 0.5, 1])!
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: 600), options: [])
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 270, y: 290, width: 60, height: 20))
        }
        XCTAssertEqual(CoverTrim.bars(in: cover), CoverTrim.Bars())
        XCTAssertNil(CoverTrim.filled(cover))
    }

    func testCoverBlackOnOneSideStaysWhole() {
        // A black sky over a bright horizon: a hard edge, but no bar below to pair with it.
        let cover = image(500, 500, picture: CGRect(x: 0, y: 200, width: 500, height: 300))
        XCTAssertEqual(CoverTrim.bars(in: cover), CoverTrim.Bars())
        XCTAssertNil(CoverTrim.filled(cover))
    }

    func testFramedCoverStaysWhole() {
        // Black on all four sides around an emblem is part of the design.
        let cover = image(800, 800, picture: CGRect(x: 36, y: 36, width: 728, height: 728))
        XCTAssertEqual(CoverTrim.bars(in: cover), CoverTrim.Bars())
        XCTAssertNil(CoverTrim.filled(cover))
    }

    func testThinBlackFrameStays() {
        // A hairline border that is part of the design is thinner than any bar.
        let cover = image(500, 500, picture: CGRect(x: 6, y: 6, width: 488, height: 488))
        XCTAssertEqual(CoverTrim.bars(in: cover), CoverTrim.Bars())
    }

    func testWideCoverWithoutBarsIsCroppedToASquare() {
        let cover = image(1280, 720, picture: CGRect(x: 0, y: 0, width: 1280, height: 720))
        XCTAssertEqual(CoverTrim.bars(in: cover), CoverTrim.Bars())
        let filled = try! XCTUnwrap(CoverTrim.filled(cover))
        XCTAssertEqual(filled.width, 720)
        XCTAssertEqual(filled.height, 720)
    }

    func testSquareCoverWithoutBarsIsLeftAlone() {
        XCTAssertNil(CoverTrim.filled(image(600, 600, picture: CGRect(x: 0, y: 0, width: 600, height: 600))))
    }
}
