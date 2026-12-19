import XCTest

/// A message keeps its own id: one that failed and is sent again shows once, after the change of account, and
/// never twice when the conversation holds it.
@MainActor
final class SendTests: ZyxUITestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    func testARetriedMessageShowsOnceAfterAChangeOfAccount() {
        continueAfterFailure = true
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        // The sample's first send fails, as a send whose network dropped.
        // No draft left by another test: the words typed here must be the whole message.
        app.launchArguments = ["-remoteSample", "YES", "-remoteSampleFailSend", "YES", "-drafts", "{}"]
        app.launch()
        XCTAssertTrue(app.staticTexts["換到 loki@winlab.tw"].waitForExistence(timeout: 15))
        let words = "現在各個工作進度都怎麼樣了"
        let field = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields.firstMatch
        field.tap()
        field.typeText(words)
        app.buttons["送出"].tap()
        XCTAssertTrue(app.buttons["重送"].waitForExistence(timeout: 5), "the failed send has no retry")
        XCTAssertEqual(app.staticTexts.matching(identifier: words).count, 1)
        snap(app, "1-not-sent")
        app.buttons["重送"].tap()
        // Held by the conversation under the same id: the bubble stays one, and the retry is gone.
        sleep(4)
        snap(app, "2-sent-once")
        XCTAssertFalse(app.buttons["重送"].exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: words).count, 1, "the message shows twice or not at all")
        XCTAssertTrue(app.staticTexts["換到 loki@winlab.tw"].exists)
    }
}
