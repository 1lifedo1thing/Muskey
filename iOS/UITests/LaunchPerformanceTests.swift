import XCTest

/// Cold launch time of the real app, without mocks. It only runs when asked for, with `TEST_RUNNER_MUSKEY_PERF=1`
/// before `xcodebuild test`, since it takes a while and its numbers only mean something on a quiet machine.
final class LaunchPerformanceTests: XCTestCase {
    func testColdLaunch() throws {
        guard ProcessInfo.processInfo.environment["MUSKEY_PERF"] == "1" else { throw XCTSkip("set TEST_RUNNER_MUSKEY_PERF=1") }
        let options = XCTMeasureOptions()
        options.iterationCount = 8
        measure(metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true)], options: options) {
            XCUIApplication().launch()
        }
    }
}
