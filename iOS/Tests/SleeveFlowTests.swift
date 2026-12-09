@testable import Muskey
import QuartzCore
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
