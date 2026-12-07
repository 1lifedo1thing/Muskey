import XCTest

final class LaunchTests: XCTestCase {
    func testLaunchesWithMocks() {
        let app = XCUIApplication()
        app.launchArguments = ["--mock", "--scenario=playing"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Paper Lanterns"].waitForExistence(timeout: 5))
    }
}
