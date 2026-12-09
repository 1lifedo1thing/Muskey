@testable import Muskey
import CoreGraphics
import XCTest

/// The styles that the riffle draws on its sleeves: which ones each album gets, and that drawing them changes a cover.
final class SleeveStylesTests: XCTestCase {
    private let albums = (0 ..< 5000).map { "artist \($0 % 97)\u{1F}album \($0)" }

    /// The hash and the numbers that place every style stay the same on every launch, unlike Swift's hashing.
    func testSeedsAreStable() {
        XCTAssertEqual(SleeveDice.hash("a"), 453_263_233)
        XCTAssertEqual(SleeveDice.hash("wear", "ada vale\u{1F}low tide"), 19_005_489)
        let r = SleeveDice(19_005_489)
        XCTAssertEqual(r.next(), 0.025690776063129306, accuracy: 1e-12)
        XCTAssertEqual(r.next(), 0.6187787905801088, accuracy: 1e-12)
        XCTAssertEqual(r.next(), 0.9684540331363678, accuracy: 1e-12)
    }

    func testSameAlbumGetsTheSameSleeve() {
        for id in albums.prefix(500) {
            XCTAssertEqual(SleeveWear.pick(album: id), SleeveWear.pick(album: id))
            let a = SleeveWear(album: id, styles: SleeveWear.pick(album: id)), b = SleeveWear(album: id, styles: SleeveWear.pick(album: id))
            XCTAssertEqual(a.id, b.id)
            for style in a.styles { XCTAssertEqual(a.dice(style).next(), b.dice(style).next()) }
            XCTAssertEqual(a.sheen, b.sheen)
        }
        XCTAssertEqual(SleeveWear.pick(album: "ada vale\u{1F}low tide"), [.matte, .sunfade])
    }

    func testNoSleeveStaysClean() {
        for id in albums { XCTAssertFalse(SleeveWear.pick(album: id).isEmpty, id) }
    }

    func testAboutSevenInTenGetASubtleStyle() {
        let counts = albums.map { SleeveWear.pick(album: $0).count }
        XCTAssertTrue(counts.allSatisfy { $0 == 2 || $0 == 3 })
        let share = Double(counts.filter { $0 == 3 }.count) / Double(counts.count)
        XCTAssertEqual(share, 0.7, accuracy: 0.03)
    }

    /// Every sleeve is printed on one stock (matte, linen or humidity ripple), with one large change on it.
    func testEverySleeveHasOneStockAndOneLargeChange() {
        for id in albums {
            let styles = SleeveWear.pick(album: id)
            XCTAssertEqual(styles.filter(\.stock).count, 1, "\(id): \(styles)")
            XCTAssertEqual(styles.filter(\.large).count, 1, "\(id): \(styles)")
        }
        XCTAssertEqual(Set(SleeveStyle.stocks), [.matte, .linen, .cockle])
    }

    func testEveryStyleIsPicked() {
        let picked = Set(albums.flatMap { SleeveWear.pick(album: $0) })
        XCTAssertEqual(picked, Set(SleeveStyle.allCases))
    }

    func testStrengthsAreThePickedOnes() {
        let picked: [SleeveStyle: Double] = [.bevel: 0.7, .bow: 0.5, .cockle: 0.75, .crease: 0.5, .dogear: 0.35, .fingerprint: 0.75,
                                             .gloss: 0.5, .linen: 0.75, .matte: 0.35, .offset: 0.6, .pencil: 1, .ringwear: 0.6,
                                             .shelfwear: 1, .shrink: 0.5, .sticker: 0.7, .sunfade: 0.55, .wrinkles: 0.25]
        XCTAssertEqual(SleeveStyle.allCases.count, 17)
        for style in SleeveStyle.allCases { XCTAssertEqual(style.strength, picked[style], style.rawValue) }
    }

    /// Every style changes a plain cover, keeps its size, and draws the same way twice.
    func testEveryStyleChangesTheCover() throws {
        let cover = try XCTUnwrap(Self.plainCover(side: 200))
        let before = try XCTUnwrap(Self.pixels(cover))
        for style in SleeveStyle.allCases {
            let wear = SleeveWear(album: "artist\u{1F}album", styles: [style])
            let drawn = try XCTUnwrap(SleeveStyleDrawing.draw(cover, wear: wear, pixels: 400), style.rawValue)
            XCTAssertEqual(drawn.width, 200, style.rawValue)
            XCTAssertEqual(drawn.height, 200, style.rawValue)
            let after = try XCTUnwrap(Self.pixels(drawn))
            let changed = zip(before, after).filter { $0 != $1 }.count
            XCTAssertGreaterThan(changed, 0, "\(style.rawValue) left the cover clean")
            let again = try XCTUnwrap(SleeveStyleDrawing.draw(cover, wear: wear, pixels: 400).flatMap(Self.pixels))
            XCTAssertEqual(after, again, "\(style.rawValue) drew differently the second time")
        }
    }

    /// A large cover is drawn at the size the riffle asks for.
    func testDrawingScalesALargeCoverDown() throws {
        let cover = try XCTUnwrap(Self.plainCover(side: 600))
        let drawn = try XCTUnwrap(SleeveStyleDrawing.draw(cover, wear: SleeveWear(album: "a", styles: [.crease]), pixels: 400))
        XCTAssertEqual(drawn.width, 400)
        XCTAssertEqual(drawn.height, 400)
    }

    private static func plainCover(side: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let g = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        g.setFillColor(CGColor(srgbRed: 0.45, green: 0.4, blue: 0.5, alpha: 1))
        g.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return g.makeImage()
    }

    private static func pixels(_ image: CGImage) -> [UInt8]? {
        let side = image.width
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let g = CGContext(data: nil, width: side, height: image.height, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        g.draw(image, in: CGRect(x: 0, y: 0, width: side, height: image.height))
        guard let data = g.data else { return nil }
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: side * 4 * image.height))
    }
}
