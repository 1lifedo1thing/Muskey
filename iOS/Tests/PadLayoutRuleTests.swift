@testable import Muskey
import SwiftUI
import XCTest

/// The window widths and size classes that pick the iPhone's layout, the lyrics beside the record, or the songs in a
/// column beside Now Playing, and the heights that keep the dock open.
@MainActor
final class PadLayoutRuleTests: XCTestCase {
    private func mode(_ width: CGFloat) -> PadMode? {
        PadMode(width: width, horizontal: .regular, vertical: .regular)
    }

    func testNarrowOrCompactWindowsKeepTheIPhoneLayout() {
        XCTAssertNil(mode(679))
        XCTAssertNil(PadMode(width: 1376, horizontal: .compact, vertical: .regular), "Slide Over and narrow Split View")
        XCTAssertNil(PadMode(width: 1376, horizontal: .regular, vertical: .compact))
        XCTAssertNil(PadMode(width: 1376, horizontal: nil, vertical: nil))
        XCTAssertNil(PadPlayer(size: CGSize(width: 1376, height: 1000), mode: nil))
    }

    func testLyricsBesideTheRecordFrom680Points() {
        XCTAssertEqual(mode(680)?.columns, false)
        XCTAssertEqual(mode(744)?.columns, false, "iPad mini upright")
        XCTAssertEqual(mode(1032)?.columns, false, "13-inch iPad upright")
        XCTAssertEqual(mode(1099)?.columns, false)
        XCTAssertNotNil(PadPlayer(size: CGSize(width: 680, height: 900), mode: mode(680)))
    }

    func testSongsInAColumnFrom1100Points() {
        XCTAssertEqual(mode(1100)?.songsWidth, 360)
        XCTAssertEqual(mode(1133)?.songsWidth, 360, "iPad mini sideways")
        XCTAssertEqual(mode(1210)?.songsWidth, 363, "11-inch iPad sideways")
        XCTAssertEqual(mode(1376)?.songsWidth, 413, "13-inch iPad sideways")
        XCTAssertEqual(mode(2000)?.songsWidth, 420)
    }

    func testDockStaysOpenFrom896PointsHigh() {
        XCTAssertEqual(PadPlayer(size: CGSize(width: 744, height: 896), mode: mode(744))?.pinsDock, true)
        XCTAssertEqual(PadPlayer(size: CGSize(width: 744, height: 895), mode: mode(744))?.pinsDock, false)
    }

    func testSlideReachesTheEdgeOfTheRecordsColumn() {
        // A face 772 points wide has a stage of 716 points, two columns of 342 points, and the record's middle 171
        // points from the edge of its column.
        XCTAssertEqual(PadPlayer.reach(width: 772), 171)
    }
}
