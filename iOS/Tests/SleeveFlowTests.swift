@testable import Muskey
import QuartzCore
import SwiftUI
import XCTest

/// The flow of sleeves that the songs face shows for the Smart and Random album orders: the gain that turns a
/// finger's speed into albums, the momentum, the detent and the rubber band, and where each sleeve is drawn.
final class SleeveFlowTests: XCTestCase {
    private let screen = 844.0

    /// A finger that touches down, moves `distance` points along the flow at `speed` points a second in events at
    /// 120 Hz, and lifts after resting for `rest` seconds. The first 10 points aren't applied, as with UIKit's pan.
    @discardableResult
    private func swipe(_ m: inout SleeveFlowMotion, distance: Double, speed: Double, rest: Double = 0, at t0: Double = 100) -> Double {
        _ = m.touchDown(at: t0)
        let sign: Double = distance < 0 ? -1 : 1
        var t = t0 + 10 / speed
        m.start(after: sign * 10, at: t)
        let step = speed / 120
        var left = abs(distance)
        while left > 1e-9 {
            let d = min(step, left)
            t += d / speed
            m.drag(sign * d, at: t)
            left -= d
        }
        t += rest
        m.release(at: t)
        return t
    }

    /// Runs the flow at 120 Hz until it stands still, for at most 20 seconds.
    private func settle(_ m: inout SleeveFlowMotion) {
        var frames = 0
        while m.moving, frames < 2400 {
            m.step(1.0 / 120)
            frames += 1
        }
        XCTAssertFalse(m.moving, "the flow still moves after 20 seconds")
    }

    private func motion(_ count: Int) -> SleeveFlowMotion {
        var m = SleeveFlowMotion(count: count)
        m.screenLength = screen
        return m
    }

    // MARK: Gain

    func testGainIsOneAtSlowSpeeds() {
        for speed in [0.0, 50, 150, SleeveFlowMotion.slowSpeed] {
            XCTAssertEqual(SleeveFlowMotion.gain(speed: speed, top: 20), 1, accuracy: 1e-9, "speed \(speed)")
        }
    }

    func testGainReachesTheTopAtFastSpeeds() {
        for speed in [SleeveFlowMotion.fastSpeed, 2500, 6000] {
            XCTAssertEqual(SleeveFlowMotion.gain(speed: speed, top: 20), 20, accuracy: 1e-9, "speed \(speed)")
        }
    }

    func testGainRisesSmoothlyWithSpeed() {
        var previous = 1.0
        for speed in stride(from: 0.0, through: 3000, by: 20) {
            let gain = SleeveFlowMotion.gain(speed: speed, top: 18)
            XCTAssertGreaterThanOrEqual(gain, previous, "speed \(speed)")
            // No jump between two speeds 20 points a second apart.
            XCTAssertLessThan(gain - previous, 0.5, "speed \(speed)")
            previous = gain
        }
        // Medium speeds stay well under the top, so a brisk drag still counts sleeves.
        XCTAssertLessThan(SleeveFlowMotion.gain(speed: 800, top: 18), 3.5)
    }

    func testTopGainScalesWithTheNumberOfAlbums() {
        let top300 = SleeveFlowMotion.topGain(count: 300, screenLength: screen)
        XCTAssertEqual(top300, 300 * 32 / (0.6 * screen), accuracy: 1e-9)
        XCTAssertEqual(SleeveFlowMotion.topGain(count: 600, screenLength: screen), top300 * 2, accuracy: 1e-9)
        // A few albums never need more than one album per 32 points.
        XCTAssertEqual(SleeveFlowMotion.topGain(count: 12, screenLength: screen), 1)
        XCTAssertEqual(SleeveFlowMotion.gain(speed: 5000, top: SleeveFlowMotion.topGain(count: 12, screenLength: screen)), 1)
    }

    // MARK: Slow drags

    func testSlowDragMovesOneAlbumPerThirtyTwoPoints() {
        var m = motion(120)
        swipe(&m, distance: 32, speed: 60, rest: 0.2)
        settle(&m)
        XCTAssertEqual(m.pos, 1)
        XCTAssertEqual(m.front, 1)

        var long = motion(120)
        swipe(&long, distance: 320, speed: 150, rest: 0.2)
        settle(&long)
        XCTAssertEqual(long.front, 10)
    }

    func testShortDragSettlesOnTheNearestAlbum() {
        var short = motion(120)
        swipe(&short, distance: 12, speed: 60, rest: 0.2)
        settle(&short)
        XCTAssertEqual(short.pos, 0)

        var past = motion(120)
        swipe(&past, distance: 20, speed: 60, rest: 0.2)
        settle(&past)
        XCTAssertEqual(past.pos, 1)
    }

    func testDetentHoldsTheNearestAlbumWhileTheFingerRests() {
        var m = motion(120)
        _ = m.touchDown(at: 0)
        m.drag(8, at: 0.1)
        // A quarter of an album of travel shows less than a quarter, and three quarters show more.
        XCTAssertLessThan(m.pos, 0.25)
        m.drag(16, at: 0.3)
        XCTAssertGreaterThan(m.pos, 0.75)
        XCTAssertLessThan(m.pos, 1)
    }

    // MARK: Fast swipes and momentum

    func testFastSwipeOverTheScreenReachesEitherEnd() {
        for count in [30, 300, 1000] {
            var m = motion(count)
            swipe(&m, distance: 0.6 * screen, speed: 2500)
            settle(&m)
            XCTAssertEqual(m.pos, Double(count - 1), "\(count) albums, toward the last")

            swipe(&m, distance: -0.6 * screen, speed: 2500, at: 200)
            settle(&m)
            XCTAssertEqual(m.pos, 0, "\(count) albums, toward the first")
        }
    }

    func testMomentumAlwaysEndsOnAnAlbum() {
        for (distance, speed) in [(60.0, 400.0), (150, 900), (240, 1300), (90, 1800)] {
            var m = motion(300)
            m.jump(to: 120)
            swipe(&m, distance: distance, speed: speed)
            XCTAssertTrue(m.moving, "\(distance) points at \(speed)")
            settle(&m)
            XCTAssertEqual(m.pos, m.pos.rounded(), "\(distance) points at \(speed)")
            XCTAssertGreaterThan(m.pos, 120, "\(distance) points at \(speed)")
        }
    }

    func testFlickKeepsItsGainInTheMomentum() {
        var slow = motion(300)
        swipe(&slow, distance: 120, speed: 600)
        settle(&slow)
        var fast = motion(300)
        swipe(&fast, distance: 120, speed: 1800)
        settle(&fast)
        XCTAssertGreaterThan(fast.pos, slow.pos * 3)
    }

    func testTouchCatchesACoastingFlow() {
        var m = motion(300)
        let t = swipe(&m, distance: 200, speed: 2500)
        for _ in 0 ..< 6 { m.step(1.0 / 120) }
        XCTAssertTrue(m.moving)
        XCTAssertTrue(m.touchDown(at: t + 0.05))
        let held = m.pos
        m.step(0.1)
        XCTAssertEqual(m.pos, held)
        m.release(at: t + 0.3)
        settle(&m)
        XCTAssertEqual(m.pos, held.rounded())
    }

    func testTouchOnAStillFlowCatchesNothing() {
        var m = motion(300)
        XCTAssertFalse(m.touchDown(at: 1))
    }

    // MARK: Ends

    func testRubberBandAtBothEnds() {
        var start = motion(50)
        _ = start.touchDown(at: 0)
        start.drag(-100, at: 0.5)
        XCTAssertLessThan(start.pos, 0)
        XCTAssertGreaterThan(start.pos, -0.6)
        start.release(at: 0.8)
        settle(&start)
        XCTAssertEqual(start.pos, 0)

        var end = motion(50)
        end.jump(to: 49)
        _ = end.touchDown(at: 0)
        end.drag(100, at: 0.5)
        XCTAssertGreaterThan(end.pos, 49)
        XCTAssertLessThan(end.pos, 49.6)
        end.release(at: 0.8)
        settle(&end)
        XCTAssertEqual(end.pos, 49)
    }

    func testShapesRoundTrip() {
        for x in stride(from: -2.0, through: 5, by: 0.13) {
            XCTAssertEqual(SleeveFlowMotion.unshape(SleeveFlowMotion.shape(x)), x, accuracy: 1e-6)
        }
        for x in stride(from: 0.0, through: 0.5, by: 0.05) {
            XCTAssertEqual(SleeveFlowMotion.unrub(SleeveFlowMotion.rub(x)), x, accuracy: 1e-9)
        }
    }

    func testFewerAlbumsKeepTheFlowOnTheLast() {
        var m = motion(100)
        m.jump(to: 80)
        m.setCount(40)
        XCTAssertEqual(m.front, 39)
        m.setCount(0)
        XCTAssertEqual(m.front, 0)
    }

    // MARK: Geometry

    private func centre(_ p: SleeveFlowGeometry.Placement, side: CGFloat) -> CGPoint {
        SleeveFlowGeometry.project(CGPoint(x: side / 2, y: side / 2), p.transform)
    }

    func testFrontSleeveFacesTheEye() {
        let g = SleeveFlowGeometry(side: 200, vertical: true)
        let front = g.place(0)
        XCTAssertEqual(front.zIndex, 1000)
        XCTAssertEqual(front.shade, 0)
        XCTAssertEqual(front.opacity, 1)
        for p in [CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 0), CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 200)] {
            let q = SleeveFlowGeometry.project(p, front.transform)
            XCTAssertEqual(q.x, p.x, accuracy: 1e-6)
            XCTAssertEqual(q.y, p.y, accuracy: 1e-6)
        }
    }

    func testNextSleevesStackBelowInAColumnAndRightInARow() {
        let column = SleeveFlowGeometry(side: 200, vertical: true)
        let one = centre(column.place(1), side: 200), two = centre(column.place(2), side: 200), back = centre(column.place(-1), side: 200)
        XCTAssertEqual(one.x, 100, accuracy: 1e-6)
        XCTAssertGreaterThan(one.y, 180)
        XCTAssertGreaterThan(two.y, one.y)
        XCTAssertLessThan(back.y, 20)
        XCTAssertGreaterThan(column.place(1).zIndex, column.place(2).zIndex)
        XCTAssertGreaterThan(column.place(1).shade, 0.4)

        let row = SleeveFlowGeometry(side: 200, vertical: false)
        let right = centre(row.place(1), side: 200)
        XCTAssertGreaterThan(right.x, 180)
        XCTAssertEqual(right.y, 100, accuracy: 1e-6)
    }

    func testFarSleevesFadeOut() {
        let g = SleeveFlowGeometry(side: 200, vertical: true)
        XCTAssertEqual(g.place(8).opacity, 1)
        XCTAssertEqual(g.place(9).opacity, 0.5, accuracy: 1e-9)
        XCTAssertEqual(g.place(-10).opacity, 0)

        // Sleeves that fill the screen draw fewer, which fade out sooner.
        let screen = SleeveFlowGeometry(side: 400, vertical: true, range: SleeveFlowGeometry.screenRange)
        XCTAssertEqual(screen.place(5).opacity, 1)
        XCTAssertEqual(screen.place(-6).opacity, 0.5, accuracy: 1e-9)
        XCTAssertEqual(screen.place(7).opacity, 0)
    }

    // MARK: The flow on the screen

    /// An iPhone 18 Pro Max in portrait and in landscape, with its safe area.
    private let portrait = CGSize(width: 440, height: 956)
    private let landscape = CGSize(width: 956, height: 440)
    private let landscapeInsets = EdgeInsets(top: 0, leading: 62, bottom: 21, trailing: 62)

    func testPortraitSleeveIsAlmostAsWideAsTheScreen() {
        let layout = SleeveFlowLayout(size: portrait, vertical: true)
        XCTAssertEqual(layout.side, portrait.width - 2 * SleeveFlowLayout.margin)
        XCTAssertEqual(layout.front.midX, portrait.width / 2)
        XCTAssertFalse(layout.showsRecord)
        XCTAssertEqual(layout.screenLength, Double(portrait.height))
    }

    func testRowSleeveIsAlmostAsTallAsTheScreenWithItsTitleUnder() {
        let layout = SleeveFlowLayout(size: landscape, vertical: false, insets: landscapeInsets)
        XCTAssertGreaterThanOrEqual(layout.side, landscape.height * 0.75)
        XCTAssertGreaterThanOrEqual(layout.front.minY, 10)
        let caption = layout.caption(.below)
        XCTAssertGreaterThan(caption.minY, layout.front.maxY)
        XCTAssertLessThanOrEqual(caption.maxY, landscape.height - landscapeInsets.bottom)
        XCTAssertEqual(caption.midX, layout.front.midX, accuracy: 1)
        XCTAssertTrue(layout.showsRecord)
        XCTAssertEqual(layout.screenLength, Double(landscape.width))
    }

    func testStacksReachTheEdgesOfTheScreen() {
        let portraitInsets = EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0)
        for (size, vertical, insets) in [(portrait, true, portraitInsets), (landscape, false, landscapeInsets)] {
            let layout = SleeveFlowLayout(size: size, vertical: vertical, insets: insets)
            let g = layout.geometry, side = layout.side, front = layout.front
            XCTAssertGreaterThanOrEqual(g.range, SleeveFlowGeometry.screenRange)
            XCTAssertLessThanOrEqual(g.range, SleeveFlowGeometry.maxScreenRange)
            XCTAssertLessThanOrEqual(g.step, SleeveFlowLayout.widestStep + 1e-9)
            /// How far past the front sleeve the sleeve `d` albums away ends.
            func end(_ d: Double) -> CGFloat {
                let corners = [CGPoint(x: 0, y: 0), CGPoint(x: side, y: 0), CGPoint(x: side, y: side), CGPoint(x: 0, y: side)]
                let points = corners.map { SleeveFlowGeometry.project($0, g.place(d).transform) }
                return (points.map { vertical ? $0.y : $0.x }.max() ?? 0) - side
            }
            let reach = vertical ? max(front.minY, size.height - front.maxY) : max(front.minX, size.width - front.maxX)
            // The sleeve before the last, half faded, ends at the farther edge of the screen, and the ones in front of
            // it end inside the screen.
            XCTAssertEqual(end(g.range - 1), reach, accuracy: 1, vertical ? "column" : "row")
            XCTAssertLessThan(end(g.range - 3), reach)
            XCTAssertEqual(g.place(g.range - 1).opacity, 0.5, accuracy: 1e-9)
        }
    }

    func testPointsPerAlbumGrowWithTheSleeves() {
        XCTAssertEqual(SleeveFlowMotion.pointsPerAlbum(side: SleeveFlowMotion.referenceSide), 32, accuracy: 1e-9)
        XCTAssertEqual(SleeveFlowMotion.pointsPerAlbum(side: SleeveFlowMotion.referenceSide * 2), 64, accuracy: 1e-9)
        // Smaller sleeves keep the travel that the flow was tuned with.
        XCTAssertEqual(SleeveFlowMotion.pointsPerAlbum(side: 90), 32)
        let layout = SleeveFlowLayout(size: portrait, vertical: true)
        XCTAssertEqual(layout.pointsPerAlbum, 32 * Double(layout.side) / 143, accuracy: 1e-9)
        // The top gain grows with the travel, so the reach of one fast swipe stays the same.
        XCTAssertEqual(SleeveFlowMotion.topGain(count: 300, screenLength: 956, pointsPerAlbum: 64),
                       2 * SleeveFlowMotion.topGain(count: 300, screenLength: 956), accuracy: 1e-9)
    }

    /// The motion of a flow that fills a screen of this size.
    private func screenMotion(_ count: Int, _ size: CGSize, vertical: Bool) -> SleeveFlowMotion {
        let layout = SleeveFlowLayout(size: size, vertical: vertical, insets: vertical ? EdgeInsets() : landscapeInsets)
        var m = SleeveFlowMotion(count: count)
        m.screenLength = layout.screenLength
        m.pointsPerAlbum = layout.pointsPerAlbum
        return m
    }

    func testFastSwipeOverTheScreenReachesEitherEndWithScreenSleeves() {
        for (size, vertical) in [(portrait, true), (landscape, false)] {
            for count in [30, 300, 1000] {
                var m = screenMotion(count, size, vertical: vertical)
                let length = m.screenLength
                swipe(&m, distance: 0.6 * length, speed: 2500)
                settle(&m)
                XCTAssertEqual(m.pos, Double(count - 1), "\(count) albums toward the last, \(vertical ? "column" : "row")")

                swipe(&m, distance: -0.6 * length, speed: 2500, at: 200)
                settle(&m)
                XCTAssertEqual(m.pos, 0, "\(count) albums toward the first, \(vertical ? "column" : "row")")
            }
        }
    }

    func testSlowDragMovesOneScreenSleeveForItsTravel() {
        var m = screenMotion(120, portrait, vertical: true)
        swipe(&m, distance: m.pointsPerAlbum, speed: 60, rest: 0.2)
        settle(&m)
        XCTAssertEqual(m.pos, 1)

        var three = screenMotion(120, portrait, vertical: true)
        swipe(&three, distance: 3 * three.pointsPerAlbum, speed: 150, rest: 0.2)
        settle(&three)
        XCTAssertEqual(three.pos, 3)
    }

    // MARK: Title side

    func testTitleGoesAcrossFromTheFinger() {
        // A finger mostly on the right half puts the title on the left part of the sleeve, and the other way around.
        XCTAssertEqual(SleeveFlowTextSide.across(averageX: 330, width: 440, current: .right), .left)
        XCTAssertEqual(SleeveFlowTextSide.across(averageX: 90, width: 440, current: .left), .right)
        // Near the middle the title stays where it is.
        XCTAssertEqual(SleeveFlowTextSide.across(averageX: 240, width: 440, current: .right), .right)
        XCTAssertEqual(SleeveFlowTextSide.across(averageX: 200, width: 440, current: .left), .left)
        XCTAssertEqual(SleeveFlowTextSide.across(averageX: 220 + 440 * SleeveFlowTextSide.deadZone + 1, width: 440, current: .right), .left)
    }

    @MainActor func testTitleStartsOnTheLeft() {
        XCTAssertEqual(SleeveFlowModel().textSide, .left)
    }

    func testTitleSitsInsideTheSleeveWithoutRoomBesideIt() {
        let layout = SleeveFlowLayout(size: portrait, vertical: true)
        let left = layout.caption(.left), right = layout.caption(.right), sleeve = layout.front
        XCTAssertGreaterThan(left.minX, sleeve.minX)
        XCTAssertLessThan(right.maxX, sleeve.maxX)
        XCTAssertLessThan(left.width, sleeve.width)
        // A little past the bottom of the sleeve.
        XCTAssertGreaterThan(left.maxY, sleeve.maxY)
        XCTAssertLessThan(left.maxY, sleeve.maxY + 30)
    }

    func testTitleReachesPastTheSleeveWithRoomBesideIt() {
        // A short screen gives a sleeve narrower than the screen, with room beside it.
        let layout = SleeveFlowLayout(size: CGSize(width: 440, height: 600), vertical: true)
        let sleeve = layout.front
        XCTAssertGreaterThan(sleeve.minX, 30)
        XCTAssertLessThan(layout.caption(.left).minX, sleeve.minX)
        XCTAssertGreaterThanOrEqual(layout.caption(.left).minX, 10)
        XCTAssertGreaterThan(layout.caption(.right).maxX, sleeve.maxX)
        XCTAssertLessThanOrEqual(layout.caption(.right).maxX, 430)
    }

    func testHitTestFollowsTheProjectedSleeve() {
        let g = SleeveFlowGeometry(side: 200, vertical: true)
        let front = g.place(0).transform
        XCTAssertTrue(SleeveFlowGeometry.contains(CGPoint(x: 100, y: 100), front, width: 200, height: 200))
        XCTAssertFalse(SleeveFlowGeometry.contains(CGPoint(x: 250, y: 100), front, width: 200, height: 200))
        // The record beside the front sleeve counts as the sleeve.
        XCTAssertTrue(SleeveFlowGeometry.contains(CGPoint(x: 250, y: 100), front, width: 260, height: 200))

        // A sleeve standing edge-on below the front one covers a thin strip only.
        let below = g.place(1).transform
        let c = SleeveFlowGeometry.project(CGPoint(x: 100, y: 100), below)
        XCTAssertTrue(SleeveFlowGeometry.contains(c, below, width: 200, height: 200))
        XCTAssertFalse(SleeveFlowGeometry.contains(CGPoint(x: c.x, y: c.y + 40), below, width: 200, height: 200))
    }
}
