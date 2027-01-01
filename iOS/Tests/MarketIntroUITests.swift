import CoreGraphics
import XCTest

@MainActor
final class MarketIntroUITests: XCTestCase {
    private func launchIntro() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--test-btc-intro"]
        app.launch()
        XCTAssertTrue(app.buttons["marketIntro"].waitForExistence(timeout: 8))
        return app
    }

    private func checkChart(_ app: XCUIApplication, outcome: String) {
        // The chart is preloading underneath the animation. Its presence alone
        // cannot tell us whether playback has actually finished.
        let intro = app.buttons["marketIntro"]
        XCTAssertTrue(intro.waitForNonExistence(timeout: outcome == "skipped" ? 4 : 12),
                      "The cover should be dismissed before checking the exit reason")
        let chart = app.descendants(matching: .any).matching(identifier: "marketChart").firstMatch
        XCTAssertTrue(chart.waitForExistence(timeout: 8), "The loaded chart should appear")
        XCTAssertEqual(chart.value as? String, outcome)
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "market-intro-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testPlaybackFollowsAudioAndFinishesNaturally() {
        let app = launchIntro()
        // Capture independent visual samples. The asserted order comes from the
        // actual rendered frames, regardless of the simulator's screenshot speed.
        capture("opening")
        Thread.sleep(forTimeInterval: 2.0)
        capture("middle")
        Thread.sleep(forTimeInterval: 2.0)
        capture("late")
        checkChart(app, outcome: "completed-1-2-3")
        capture("completed")
    }

    func testTapSkipsIntro() {
        let app = launchIntro()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.37)).tap()
        checkChart(app, outcome: "skipped")
    }

    func testVerticalSwipeSkipsIntro() {
        let app = launchIntro()
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.73))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.29))
        start.press(forDuration: 0.05, thenDragTo: end)
        checkChart(app, outcome: "skipped")
    }

    func testHorizontalSwipeSkipsIntro() {
        let app = launchIntro()
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.24, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)
        checkChart(app, outcome: "skipped")
    }
}
