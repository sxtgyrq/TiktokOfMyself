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

    private func launchToolbar() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--test-btc-diagram", "--test-btc-toolbar"]
        app.launch()
        XCTAssertTrue(app.buttons["重播"].waitForExistence(timeout: 12))
        return app
    }

    func testToolbarSwipeUpAndPullDown() {
        let app = launchToolbar()
        let elements = app.descendants(matching: .any)
        let trace = elements.matching(identifier: "traceFoldArea").firstMatch
        let compact = elements.matching(identifier: "toolbarPullArea").firstMatch
        XCTAssertTrue(trace.waitForExistence(timeout: 5))

        // Only an upward swipe on the readout or its trailing gap should fold.
        let gap = trace.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5))
        gap.tap()
        XCTAssertTrue(trace.exists)
        XCTAssertFalse(compact.exists)
        gap.press(forDuration: 0.65)
        XCTAssertTrue(trace.exists)
        XCTAssertFalse(compact.exists)
        gap.press(forDuration: 0.08, thenDragTo: gap.withOffset(CGVector(dx: 0, dy: -18)),
                  withVelocity: .slow, thenHoldForDuration: 0.15)
        XCTAssertTrue(trace.exists)
        XCTAssertFalse(compact.exists)
        gap.press(forDuration: 0.08, thenDragTo: gap.withOffset(CGVector(dx: 0, dy: -90)))
        XCTAssertTrue(compact.waitForExistence(timeout: 5))
        XCTAssertTrue(trace.waitForNonExistence(timeout: 5))
        capture("toolbar-collapsed")

        let start = compact.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 18)),
                    withVelocity: .slow, thenHoldForDuration: 0.15)
        XCTAssertTrue(compact.exists)
        XCTAssertFalse(trace.exists)
        start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 90)))
        XCTAssertTrue(trace.waitForExistence(timeout: 5))
        XCTAssertTrue(compact.waitForNonExistence(timeout: 5))
        capture("toolbar-expanded")

        app.buttons["收起"].tap()
        XCTAssertTrue(compact.waitForExistence(timeout: 5))
        app.buttons["展开"].tap()
        XCTAssertTrue(trace.waitForExistence(timeout: 5))
    }

    func testToolbarRuleMenuIsSeparateFromSwipeArea() {
        let app = launchToolbar()
        let elements = app.descendants(matching: .any)
        let trace = elements.matching(identifier: "traceFoldArea").firstMatch
        let picker = elements.matching(identifier: "选择追溯规则").firstMatch
        let second = elements.matching(NSPredicate(format: "label == %@", "预警规则 2")).firstMatch
        let third = elements.matching(NSPredicate(format: "label == %@", "预警规则 3")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertTrue(trace.waitForExistence(timeout: 5))
        XCTAssertLessThan(picker.frame.midX, trace.frame.minX)
        picker.tap()
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertTrue(third.exists)
        second.tap()
        // The selected name is still shown in the toolbar. Only an unselected
        // menu option should disappear when the native menu closes.
        XCTAssertTrue(third.waitForNonExistence(timeout: 5))
        XCTAssertTrue(trace.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["重播"].exists)
        capture("toolbar-rule-selected")
        let readout = trace.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.5))
        readout.press(forDuration: 0.08, thenDragTo: readout.withOffset(CGVector(dx: 0, dy: -90)))
        XCTAssertTrue(app.buttons["展开"].waitForExistence(timeout: 5))
        XCTAssertTrue(trace.waitForNonExistence(timeout: 5))
    }

    private func launchSplitCharts() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--test-btc-diagram", "--test-btc-header-swipe"]
        app.launch()
        return app
    }

    func testVerticalDragStartingOnHeaderScrollsTheCharts() {
        let app = launchSplitCharts()
        let elements = app.descendants(matching: .any)
        let header = elements.matching(identifier: "periodHeader-45").firstMatch
        let next = elements.matching(identifier: "periodHeader-40").firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 12))
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        let before = next.frame.minY
        let start = header.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        // Hold before release to avoid flinging the observed rows off screen.
        start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -94)),
                    withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(header.exists)
        XCTAssertLessThan(next.frame.minY, before - 35)
    }

    func testOnlyLeftSwipeOnPeriodHeaderHidesItsChart() {
        let app = launchSplitCharts()
        let elements = app.descendants(matching: .any)
        let hour = elements.matching(identifier: "periodHeader-60").firstMatch
        let header = elements.matching(identifier: "periodHeader-45").firstMatch
        let plot = elements.matching(identifier: "periodPlot-45").firstMatch
        let next = elements.matching(identifier: "periodHeader-40").firstMatch
        for item in [hour, header, plot, next] {
            XCTAssertTrue(item.waitForExistence(timeout: 12))
        }
        let originalY = header.frame.minY
        let hourY = hour.frame.minY
        XCTAssertGreaterThan(next.frame.minY, originalY)

        // Exercise the same horizontal movement on the plot and its readout.
        // Start on the S5 side, away from the button that focuses a period.
        let right = CGVector(dx: 0.86, dy: 0.5)
        let left = CGVector(dx: 0.30, dy: 0.5)
        plot.coordinate(withNormalizedOffset: right).press(
            forDuration: 0.08, thenDragTo: plot.coordinate(withNormalizedOffset: left))
        XCTAssertTrue(header.exists)
        header.coordinate(withNormalizedOffset: left).press(
            forDuration: 0.08, thenDragTo: header.coordinate(withNormalizedOffset: right))
        XCTAssertTrue(header.exists)
        let start = header.coordinate(withNormalizedOffset: right)
        // Hold a partial drag. The hidden-eye affordance must appear while
        // the finger is down, but a sub-threshold release must keep the row.
        XCTAssertNotEqual(header.value as? String, "swipe-hint-shown")
        start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: -32, dy: 0)),
                    withVelocity: .slow, thenHoldForDuration: 0.55)
        XCTAssertTrue(header.exists)
        XCTAssertEqual(header.value as? String, "swipe-hint-shown")
        XCTAssertEqual(header.frame.minY, originalY, accuracy: 3)
        capture("before-header-swipe")

        header.coordinate(withNormalizedOffset: right).press(
            forDuration: 0.08, thenDragTo: header.coordinate(withNormalizedOffset: left))
        XCTAssertTrue(header.waitForNonExistence(timeout: 5))
        XCTAssertFalse(plot.exists)
        // Wait for the row fade and the following slide to settle.
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(hour.frame.minY, hourY, accuracy: 3)
        XCTAssertEqual(next.frame.minY, originalY, accuracy: 3)
        capture("after-header-swipe")

        next.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        XCTAssertTrue(hour.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["显示同组全部周期"].waitForExistence(timeout: 5))
    }
}
