@testable import Muskey
import SwiftUI
import XCTest

/// The window sizes and size classes that pick the iPhone's layout, Now Playing beside the rail upright, or the lyrics
/// beside the record sideways, the heights that keep the dock open, and the curve that the lyrics start on.
@MainActor
final class PadLayoutRuleTests: XCTestCase {
    private func mode(_ width: CGFloat, _ height: CGFloat) -> PadMode? {
        PadMode(size: CGSize(width: width, height: height), horizontal: .regular, vertical: .regular)
    }

    private let narrowRail = PadRailPlacement(trailing: false, width: PadRailState.narrow, lyrics: false)

    func testNarrowOrCompactWindowsKeepTheIPhoneLayout() {
        XCTAssertNil(mode(679, 1000))
        XCTAssertNil(PadMode(size: CGSize(width: 1376, height: 1000), horizontal: .compact, vertical: .regular), "Slide Over and narrow Split View")
        XCTAssertNil(PadMode(size: CGSize(width: 1376, height: 1000), horizontal: .regular, vertical: .compact))
        XCTAssertNil(PadMode(size: CGSize(width: 1376, height: 1000), horizontal: nil, vertical: nil))
        XCTAssertNil(PadPlayer(size: CGSize(width: 1376, height: 1000), mode: nil, rail: narrowRail, below: true))
    }

    func testTheWindowsShapePicksTheLayout() {
        XCTAssertEqual(mode(744, 1089)?.upright, true, "iPad mini upright")
        XCTAssertEqual(mode(1032, 1332)?.upright, true, "13-inch iPad upright")
        XCTAssertEqual(mode(688, 1032)?.upright, true, "half of a 13-inch iPad held sideways")
        XCTAssertEqual(mode(1133, 700)?.upright, false, "iPad mini sideways")
        XCTAssertEqual(mode(1376, 988)?.upright, false, "13-inch iPad sideways")
    }

    func testUprightNowPlayingTakesTheRoomBesideTheRail() {
        let size = CGSize(width: 744, height: 1089)
        let pad = PadPlayer(size: size, mode: mode(744, 1089), rail: narrowRail, below: true)
        XCTAssertEqual(pad?.width, 744 - 112 - 10)
        XCTAssertEqual(pad?.lyricsBeside, false, "the rail shows the albums")
        let lyrics = PadRailPlacement(trailing: true, width: 300, lyrics: true)
        XCTAssertEqual(PadPlayer(size: size, mode: mode(744, 1089), rail: lyrics, below: true)?.lyricsBeside, true)
    }

    func testUprightDockStaysOpenWhileTheDiscStillFillsTheWidth() {
        // Now Playing on a 13-inch iPad is 870 points wide inside its margins, with Tempo and Instruments side by side
        // in the dock, and 736 points stay for the disc over the open dock: more than 82% of the width.
        XCTAssertEqual(PadPlayer(size: CGSize(width: 1032, height: 1332), mode: mode(1032, 1332), rail: narrowRail, below: true)?.pinsDock, true)
        XCTAssertEqual(PadPlayer(size: CGSize(width: 1032, height: 1300), mode: mode(1032, 1300), rail: narrowRail, below: true)?.pinsDock, false)
        // On an iPad mini, Tempo and Instruments stack in the narrower dock, and the disc keeps the whole width over
        // the closed dock instead.
        XCTAssertEqual(PadPlayer(size: CGSize(width: 744, height: 1089), mode: mode(744, 1089), rail: narrowRail, below: true)?.pinsDock, false)
    }

    func testSidewaysTheLyricsAndTheDockStayBesideTheRecord() {
        let pad = PadPlayer(size: CGSize(width: 1133, height: 700), mode: mode(1133, 700), rail: narrowRail, below: true)
        XCTAssertEqual(pad?.lyricsBeside, true)
        XCTAssertEqual(pad?.pinsDock, true)
        XCTAssertEqual(pad?.width, 1133, "no rail sideways")
        XCTAssertNil(pad?.rail)
    }

    func testSidewaysToolsSitSideBySideOnlyInAWideEnoughWindow() {
        // The 13-inch iPad's stage is 1320 points wide, and the card past a 560-point column takes 696.
        XCTAssertTrue(PadSideLayout(width: 1320, height: 720, under: 130, bandBottom: 716).toolsRow)
        // The iPad mini's is 1077, an 11-inch iPad's 1124: Tempo sits above Instruments, whatever the height.
        XCTAssertFalse(PadSideLayout(width: 1077, height: 420, under: 130, bandBottom: 360).toolsRow)
        XCTAssertFalse(PadSideLayout(width: 1124, height: 560, under: 130, bandBottom: 200).toolsRow)
        XCTAssertFalse(PadSideLayout(width: 1124, height: 560, under: 130, bandBottom: 600).toolsRow)
    }

    func testSidewaysDiscFitsOverTheDocksCards() {
        // An iPad mini: the height over the cards sets the disc, and the transport keeps its narrowest width.
        let mini = PadSideLayout(width: 1077, height: 420, under: 130, bandBottom: 360)
        XCTAssertEqual(mini.disc, 290)
        XCTAssertEqual(mini.column, PadSideLayout.narrowestColumn)
        XCTAssertEqual(mini.font, 22)
        // A 13-inch iPad: the largest disc, and the transport as wide as it.
        let large = PadSideLayout(width: 1320, height: 720, under: 130, bandBottom: 716)
        XCTAssertEqual(large.disc, PadSideLayout.largestDisc)
        XCTAssertEqual(large.column, PadSideLayout.largestDisc)
        XCTAssertEqual(large.font, 30)
        // A card of Tempo and Instruments that reaches high under the lyrics makes the ring and its band smaller.
        XCTAssertEqual(PadSideLayout(width: 1320, height: 720, under: 130, bandBottom: 420).disc, 400)
    }

    func testLyricsStartAlongACircleAroundTheRing() {
        let curve = LyricsCurve(centre: CGPoint(x: 0, y: 150), radius: 190, least: 69)
        XCTAssertEqual(curve.indent(150), 190, "level with the ring's middle, the furthest from it")
        XCTAssertEqual(curve.indent(150 + 114), 152, accuracy: 0.01)
        XCTAssertEqual(curve.indent(150 - 114), 152, accuracy: 0.01, "the same above the middle as below it")
        XCTAssertEqual(curve.indent(150 + 400), 69, "past the circle, the least indent")
        XCTAssertEqual(curve.lineWidth(in: 900), 900 - 190 - 12)
    }

    func testRailTintIsTheComplementOnThePaintersWheel() {
        func tintHue(_ color: UIColor) -> CGFloat {
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
            UIColor(PadRailTint.complement(of: Color(color), dark: false))
                .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
            return hue * 360
        }
        XCTAssertEqual(tintHue(UIColor(hue: 275 / 360, saturation: 0.6, brightness: 0.7, alpha: 1)), 58, accuracy: 6,
                       "violet takes yellow")
        XCTAssertEqual(tintHue(UIColor(hue: 240 / 360, saturation: 0.6, brightness: 0.7, alpha: 1)), 30, accuracy: 4,
                       "blue takes orange")
        XCTAssertEqual(tintHue(UIColor(hue: 0, saturation: 0.6, brightness: 0.7, alpha: 1)), 120, accuracy: 4,
                       "red takes green")
        XCTAssertEqual(tintHue(UIColor(hue: 60 / 360, saturation: 0.6, brightness: 0.7, alpha: 1)), 280, accuracy: 4,
                       "yellow takes violet")
        for hue in stride(from: CGFloat(0), through: 360, by: 15) {
            XCTAssertEqual(PadRailTint.screenHue(of: PadRailTint.painterHue(of: hue)), hue, accuracy: 0.001)
        }
    }
}
