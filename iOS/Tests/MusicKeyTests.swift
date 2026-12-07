@testable import Muskey
import XCTest

final class MusicKeyTests: XCTestCase {
    func testParse() {
        XCTAssertEqual(MusicKey("F#m"), MusicKey(tonic: 6, minor: true))
        XCTAssertEqual(MusicKey("Bb"), MusicKey(tonic: 10, minor: false))
        XCTAssertEqual(MusicKey("E♭ minor"), MusicKey(tonic: 3, minor: true))
        XCTAssertEqual(MusicKey("A major"), MusicKey(tonic: 9, minor: false))
    }

    func testNames() {
        XCTAssertEqual(MusicKey(tonic: 10, minor: false).shortName, "B♭")
        XCTAssertEqual(MusicKey(tonic: 6, minor: true).shortName, "F#m")
        XCTAssertEqual(MusicKey(tonic: 4, minor: false).transposed(2).longName, "F♯ major")
        // The ring's spelling: E♭ minor, never D♯ minor, and C♯ major is D♭ major.
        XCTAssertEqual(MusicKey("C#m")!.transposed(2).longName, "E♭ minor")
        XCTAssertEqual(MusicKey(tonic: 1, minor: false).longName, "D♭ major")
        XCTAssertEqual(MusicKey(tonic: 8, minor: true).tonicName, "G♯")
    }

    func testRing() {
        XCTAssertEqual((0 ..< 12).map(FifthsRing.shift(ofSlot:)), [0, -5, 2, -3, 4, -1, -6, 1, -4, 3, -2, 5])
        for s in -6 ... 5 { XCTAssertEqual(FifthsRing.shift(ofSlot: FifthsRing.slot(ofShift: s)), s) }
        XCTAssertEqual(FifthsRing.label(ofShift: -5), "−5")
        XCTAssertEqual(FifthsRing.tint(ofShift: 2, selected: 0), .wholeStep)
        XCTAssertEqual(FifthsRing.tint(ofShift: 5, selected: 0), .fourthOrFifth)
    }
}
