import XCTest

/// The Life page (issue #356): a swipe to the left on the chat opens it, with today's numbers on its card, and a swipe
/// from the left edge comes back to the chat. A swipe to the right on a message is a reply (`ReplyTests`), so these
/// start beside the messages' middle, on the chat's empty right side.
@MainActor
final class LifeTests: ZyxUITestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    func testASwipeOpensTheLifePageAndBack() {
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES"]
        app.launch()
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "the chat did not open")
        sleep(2)

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.46)))
        let steps = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "步數")).firstMatch
        XCTAssertTrue(steps.waitForExistence(timeout: 10), "a swipe to the left did not open the Life page")
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.exists, "the Life page has no back button")
        sleep(3)
        snap(app, "1-life")

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(field.waitForExistence(timeout: 10), "a swipe from the left edge did not come back to the chat")
        XCTAssertFalse(steps.exists, "the Life page is still there")
        snap(app, "2-back")
    }
}
