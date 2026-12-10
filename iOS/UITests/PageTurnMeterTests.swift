import XCTest

/// The page turn, timed in the app with `--turn-meter` and by XCTest's signpost metric. The numbers of each turn are
/// printed and attached, so that a change to the turn can be compared with the one before it.
final class PageTurnMeterTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    private func launch(_ arguments: [String]) {
        app = XCUIApplication.mock(["--scenario=playing", "--animations"] + arguments)
        app.launch()
        XCTAssertTrue(poll(5) { self.element("record").takesTouch })
    }

    /// Three turns each way. Nothing is checked during a turn, since every check of an element keeps the app's main
    /// thread busy while it draws.
    func testTurnSteps() {
        launch(["--turn-meter", "--turn-clock"])
        var lines: [String] = []
        for _ in 0 ..< 3 {
            element("songsButton").tap()
            Thread.sleep(forTimeInterval: 1.2)
            lines.append("to songs  " + element("turnMeter").label)
            element("miniPlayer").tap()
            Thread.sleep(forTimeInterval: 1.2)
            lines.append("to record " + element("turnMeter").label)
        }
        let report = lines.joined(separator: "\n")
        print("TURN METER\n" + report)
        add(XCTAttachment(string: report))
        XCTAssertEqual(lines.count, 6)
        XCTAssertFalse(lines.contains { !$0.contains("steps=") }, report)
    }

    /// The turn's frame rate and hitches, as Instruments counts them where the device reports them.
    func testTurnHitches() {
        launch([])
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        measure(metrics: [XCTOSSignpostMetric(subsystem: "com.lowtechguys.Muskey", category: "PageTurn", name: "Turn")], options: options) {
            element("songsButton").tap()
            Thread.sleep(forTimeInterval: 1)
            element("miniPlayer").tap()
            Thread.sleep(forTimeInterval: 1)
        }
    }
}
