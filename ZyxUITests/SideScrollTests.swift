import XCTest

/// A sideways drag that starts on a block wider than its bubble (a table, code) scrolls that block and nothing else
/// (issue #445): the Life page does not slide in, no reply starts and the sidebar stays closed. A drag to the left on
/// plain words still opens the Life page.
@MainActor
final class SideScrollTests: ZyxUITestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    private func launch(_ more: [String] = []) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES", "-remoteSampleTable", "YES", "-drafts", "{}"] + more
        app.launch()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 15), "the chat did not open")
        sleep(2)
        return app
    }

    private func lifeOpened(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "步數")).firstMatch
    }

    func testADragOnAWideTableScrollsOnlyTheTable() {
        continueAfterFailure = false
        let app = launch()
        let table = app.scrollViews.matching(identifier: "table").allElementsBoundByIndex.last
        XCTAssertNotNil(table, "no table")
        guard let table else { return }
        let first = table.staticTexts["手勢的名稱"].firstMatch
        let last = table.staticTexts["備註"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5), "no first column")
        snap(app, "1-at-rest")
        // At rest the table starts at its leading edge, and is wider than it shows.
        XCTAssertGreaterThan(first.frame.minX, table.frame.minX + 4, "the first column is cut at the left")
        XCTAssertGreaterThan(last.frame.maxX, table.frame.maxX, "the table is not wider than its bubble")
        let rest = first.frame.minX

        // To the left: the table moves, the Life page does not come.
        let middle = table.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: -200, dy: 0)))
        sleep(2)
        snap(app, "2-dragged-left")
        XCTAssertFalse(lifeOpened(app).exists, "a drag on the table opened the Life page")
        XCTAssertTrue(app.textViews.firstMatch.exists, "the chat is gone")
        XCTAssertLessThan(first.frame.minX, rest - 20, "the table did not scroll")

        // Back to the right: the table moves back, no reply starts, the sidebar stays closed.
        let back = table.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        back.press(forDuration: 0.05, thenDragTo: back.withOffset(CGVector(dx: 200, dy: 0)))
        sleep(2)
        snap(app, "3-dragged-right")
        XCTAssertFalse(app.staticTexts["回覆 Kilo"].exists, "a drag on the table started a reply")
        XCTAssertGreaterThan(first.frame.minX, rest - 5, "the table did not scroll back")
        XCTAssertTrue(app.textViews.firstMatch.isHittable, "the sidebar opened over the chat")
    }

    func testADragOnPlainWordsStillOpensTheLifePage() {
        continueAfterFailure = false
        let app = launch()
        let words = app.staticTexts["手勢整理成表："].firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 5), "no words before the table")
        let start = words.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -250, dy: 0)))
        XCTAssertTrue(lifeOpened(app).waitForExistence(timeout: 10), "a drag to the left on words did not open the Life page")
        snap(app, "4-life")
    }

    /// A table at rest shows its first column whole, its padding before it (issue #451): a short header over cells
    /// of several lengths, at the default text size and at a large one.
    func testATableRestsAtItsFirstColumn() {
        for size in ["", "UICTContentSizeCategoryXXL"] {
            let app = launch(size.isEmpty ? [] : ["-UIPreferredContentSizeCategoryName", size])
            let table = app.scrollViews.matching(identifier: "table").allElementsBoundByIndex.first
            XCTAssertNotNil(table, "no table at size \(size)")
            guard let table else { return }
            let header = table.staticTexts["功能"].firstMatch
            XCTAssertTrue(header.waitForExistence(timeout: 5), "no header at size \(size)")
            snap(app, "rest-\(size.isEmpty ? "default" : size)")
            XCTAssertGreaterThan(table.frame.maxX - table.frame.minX, 100, "the table has no width")
            XCTAssertGreaterThan(header.frame.minX, table.frame.minX + 4, "the header is cut at the left at size \(size)")
            for cell in ["分享", "通知上直接回覆", "動態島與鎖定畫面", "小工具", "檔案出現在「檔案」app"] {
                let text = table.staticTexts[cell].firstMatch
                XCTAssertTrue(text.exists, "no cell \(cell)")
                XCTAssertEqual(text.frame.minX, header.frame.minX, accuracy: 1, "\(cell) does not start with its column")
            }
            app.terminate()
        }
    }
}
