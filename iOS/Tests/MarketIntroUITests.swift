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
        let chart = app.descendants(matching: .any).matching(identifier: "marketChart").firstMatch
        XCTAssertTrue(chart.waitForExistence(timeout: 8), "The loaded chart should appear")
        XCTAssertEqual(chart.value as? String, outcome)
        XCTAssertFalse(app.buttons["marketIntro"].exists)
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "market-intro-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testPlaybackFollowsAudioAndFinishesNaturally() {
        let app = launchIntro()
        let intro = app.buttons["marketIntro"]
        // XCTest can attach after the first 1.60 seconds on a cold simulator.
        if intro.value as? String == "0" { capture("0") }
        for stage in ["1", "2", "3"] {
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while intro.value as? String != stage {
                guard ProcessInfo.processInfo.systemUptime < deadline else {
                    XCTFail("Did not reach intro stage \(stage)")
                    return
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            capture(stage)
        }
        // Only the audio player's success callback can produce "completed".
        checkChart(app, outcome: "completed")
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
