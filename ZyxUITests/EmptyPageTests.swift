import XCTest

/// The home chat never goes black (issue #428): a latest page with nothing in it leaves the rows on screen, and a
/// conversation that shows nothing says so with a way to read it again.
@MainActor
final class EmptyPageTests: ZyxUITestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    private func launch(emptyAfter seconds: Double) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES", "-remoteSampleEmptyAfter", "\(seconds)",
                                "-remoteSampleNoCache", "YES"]
        app.launch()
        return app
    }

    func testRowsStayWhenALaterPageComesBackEmpty() {
        let app = launch(emptyAfter: 12)
        let last = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '盤點整理好了'")).firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 15), "the conversation did not show")
        snap(app, "1-before")
        // Past the empty page, and several reads after it.
        sleep(14)
        snap(app, "2-after")
        XCTAssertTrue(last.exists && app.windows.firstMatch.frame.intersects(last.frame),
                      "the rows left the screen after an empty page")
    }

    func testAConversationWithNothingToShowSaysSo() {
        let app = launch(emptyAfter: 0.01)
        let again = app.buttons["重新讀取"]
        XCTAssertTrue(again.waitForExistence(timeout: 15), "an empty conversation showed no way to read it again")
        snap(app, "empty")
        again.tap()
        XCTAssertTrue(again.waitForExistence(timeout: 5))
    }
}
