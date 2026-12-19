import XCTest

/// A page Kilo links on dev.zyx.tw: a card under its words opens it, and so does a swipe to the left.
/// The page is read from dev.zyx.tw itself, so the simulator needs the internet.
@MainActor
final class PageTests: ZyxUITestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    func testACardAndASwipeOpenThePage() {
        continueAfterFailure = true
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES"]
        app.launch()
        let card = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "dev.zyx.tw/dev-switch-1207")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15), "no page card under Kilo's words")
        sleep(3)
        snap(app, "1-chat-with-card")

        card.tap()
        let title = app.staticTexts["dev.zyx.tw 換成頁面系統"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15), "the card did not open the page")
        sleep(3)
        snap(app, "2-page-top")
        app.swipeUp()
        sleep(2)
        snap(app, "3-page-down")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5), "back did not come back to the chat")

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.46)))
        XCTAssertTrue(title.waitForExistence(timeout: 15), "a swipe to the left did not open the page")
        sleep(2)
        snap(app, "4-after-swipe")
    }
}
