import XCTest

/// The sidebar of work tabs: the round button in the top-left corner opens it, a row opens that tab in place, where
/// the field types into it, and a drag from the left edge opens it again to come back to Kilo. A swipe to the left
/// still opens the last page. Sample data, so no tailnet; the page is read from dev.zyx.tw.
@MainActor
final class SidebarTests: XCTestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    func testTheButtonAndTheEdgeOpenTheTabs() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES"]
        app.launch()

        // The button, tapped near its left edge, where the edge's drag strip lies over it.
        let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "分頁")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 15), "no sidebar button")
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        // Carrel: the sample's tab that waits on no question, so the field is there.
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Carrel")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the button did not open the sidebar")
        XCTAssertTrue(row.label.contains("背景工作中"), "no state in the row: \(row.label)")
        snap(app, "1-sidebar")

        // A row opens that tab, and the field types into it.
        row.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "the sidebar did not close")
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 5) || app.textFields.firstMatch.exists, "no field")
        let field = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields.firstMatch
        field.tap()
        field.typeText("側欄測試")
        app.buttons["送出"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "側欄測試")).firstMatch
            .waitForExistence(timeout: 5), "the message did not show in the tab")
        snap(app, "2-work-tab")

        // A drag from the left edge opens the sidebar again; Kilo comes back.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)))
        let kilo = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Kilo，")).firstMatch
        XCTAssertTrue(kilo.waitForExistence(timeout: 5), "the edge did not open the sidebar")
        kilo.tap()
        XCTAssertTrue(kilo.waitForNonExistence(timeout: 5), "the sidebar did not close on Kilo")

        // A swipe to the left still opens the last page.
        let card = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "dev.zyx.tw/dev-switch-1207")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15), "no page card in Kilo's conversation")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.46)))
        XCTAssertTrue(app.staticTexts["dev.zyx.tw 換成頁面系統"].firstMatch.waitForExistence(timeout: 15),
                      "a swipe to the left did not open the page")
        snap(app, "3-page")
    }

    /// The button stays put: the same frame closed, part way open, open, and closed again, read right after each
    /// change too, while the sidebar is still moving. The sidebar covers it. The new tab's button is only on the
    /// sidebar, in its bottom-right corner, the same size as the corner button.
    func testTheButtonStaysPut() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES"]
        app.launch()
        let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "分頁")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 15), "no sidebar button")
        let closed = button.frame
        let composer = app.otherElements["composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), "no composer")
        let field = composer.frame
        let new = app.buttons["新分頁"]
        XCTAssertFalse(new.exists, "a new tab button on the conversation")

        // A drag that stops part way, then comes back: the button is there throughout.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)),
                   withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertEqual(button.frame, closed, "the button moved during a drag")

        button.tap()
        XCTAssertTrue(button.exists, "the button left as the sidebar opened")
        XCTAssertEqual(button.frame, closed, "the button moved as the sidebar opened")
        let kilo = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Kilo，")).firstMatch
        XCTAssertTrue(kilo.waitForExistence(timeout: 5), "the button did not open the sidebar")
        XCTAssertEqual(button.frame, closed, "the button moved with the sidebar open")
        XCTAssertTrue(new.waitForExistence(timeout: 3), "no new tab button on the sidebar")
        // The corner button's 44-point glass; XCUITest reports a top bar's item by its 36-point hit frame.
        XCTAssertEqual(new.frame.width, 44, accuracy: 1, "the new tab button is \(new.frame.size)")
        // On the composer's line: the same bottom and right edges, so the screens line up as one fades in.
        XCTAssertEqual(new.frame.maxY, field.maxY, accuracy: 1, "the new tab button ends at \(new.frame.maxY), the composer at \(field.maxY)")
        XCTAssertEqual(new.frame.maxX, field.maxX, accuracy: 1, "the new tab button's right edge is \(new.frame.maxX), the composer's \(field.maxX)")
        // Rows span the width.
        XCTAssertGreaterThan(kilo.frame.width, app.frame.width * 0.8, "the Kilo row does not span the width")
        snap(app, "open")

        // A tap on nothing closes it.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        XCTAssertTrue(button.exists, "the button left as the sidebar closed")
        XCTAssertEqual(button.frame, closed, "the button moved as the sidebar closed")
        XCTAssertTrue(kilo.waitForNonExistence(timeout: 5), "a tap on nothing did not close the sidebar")
        XCTAssertEqual(button.frame, closed, "the button moved after the sidebar closed")

        // Part way open, as a drag holds it.
        app.terminate()
        app.launchArguments = ["-remoteSample", "YES", "-remoteSampleReveal", "0.4"]
        app.launch()
        XCTAssertTrue(button.waitForExistence(timeout: 15), "no sidebar button part way open")
        XCTAssertEqual(button.frame, closed, "the button moved part way open")
    }

    /// Kilo's name in the middle of the bar opens its face, with a photo from the library as the way to change it.
    func testTheNameOpensKilosFace() {
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES"]
        app.launch()
        let name = app.buttons["Kilo 的頭像"]
        XCTAssertTrue(name.waitForExistence(timeout: 15), "no name at the top")
        XCTAssertLessThan(abs(name.frame.midX - app.frame.midX), 2, "the name is not in the middle")
        name.tap()
        XCTAssertTrue(app.buttons["從照片選"].waitForExistence(timeout: 5), "the face sheet did not open")
        XCTAssertFalse(app.buttons["恢復預設"].exists, "the default face offers to go back to itself")
    }
}
