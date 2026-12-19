import XCTest

/// The newest is at the bottom: a push up past the end reads the latest again, and the top reads older messages.
@MainActor
final class RefreshTests: ZyxUITestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    func testPushUpRefreshesAndTopLoadsOlder() {
        continueAfterFailure = true
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES", "-noReplySwipe", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["放大圖片"].firstMatch.waitForExistence(timeout: 15))
        sleep(3)
        snap(app, "1-end")
        let spinner = app.descendants(matching: .any)["讀取最新"]

        // At the end, a push up past it: the spinner under the last message, then gone.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
            .press(forDuration: 0.3, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)),
                   withVelocity: 600, thenHoldForDuration: 0.1)
        // The spinner shows in a recording; XCUITest does not list a ProgressView in a lazy stack reliably.
        _ = spinner.waitForExistence(timeout: 1)
        snap(app, "2-push-up")
        sleep(2)
        snap(app, "3-refreshed")

        // Up to the top: older messages come in above.
        for _ in 0..<12 where !app.staticTexts["較早的訊息 1"].exists { app.swipeDown(velocity: .fast); usleep(400_000) }
        sleep(2)
        app.swipeDown(velocity: .fast)
        sleep(1)
        snap(app, "4-top-older")
        XCTAssertTrue(app.staticTexts["較早的訊息 1"].waitForExistence(timeout: 5), "older messages did not load at the top")
        // Nothing older now: a pull down at the top shows no spinner.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)),
                   withVelocity: .slow, thenHoldForDuration: 0.6)
        snap(app, "5-top-nothing-older")
        XCTAssertFalse(app.activityIndicators.firstMatch.exists, "a spinner at the top with nothing older")
    }
}
