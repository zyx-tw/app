import XCTest

/// The task list from the top-right button (#305): the number is what waits on the person alone, the list opens on
/// those tasks, and the other groups are one line each until a tap. Sample data: two wait, two run, two are queued.
@MainActor
final class TaskListTests: XCTestCase {
    private func launch(_ more: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES"] + more
        app.launch()
        return app
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    private func element(_ app: XCUIApplication, _ words: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", words)).firstMatch
    }

    func testTheListOpensOnWhatWaitsAndFoldsTheRest() {
        let app = launch()
        let button = app.buttons["工作清單，2 件等你"]
        XCTAssertTrue(button.waitForExistence(timeout: 15), "the button does not count the 2 tasks that wait")
        snap(app, "tasks-0-button")
        button.tap()
        XCTAssertTrue(element(app, "iPhone：工單清單從右邊滑出").waitForExistence(timeout: 5), "a task that waits is not shown")
        XCTAssertFalse(element(app, "Trip：新宿站出口").exists, "a queued task is shown before its group is unfolded")
        XCTAssertFalse(element(app, "餐點記進健康 App").exists, "a done task is shown before its group is unfolded")
        snap(app, "tasks-1-folded")

        element(app, "排隊 2").tap()
        XCTAssertTrue(element(app, "Trip：新宿站出口").waitForExistence(timeout: 5), "a tap did not unfold the queue")
        snap(app, "tasks-2-unfolded")
    }

    func testNothingWaitingShowsNoNumber() {
        let app = launch(["-remoteSampleNothingWaits", "YES"])
        let button = app.buttons["工作清單"]
        XCTAssertTrue(button.waitForExistence(timeout: 15), "no task list button, or it still counts")
        button.tap()
        XCTAssertTrue(element(app, "進行中 2").waitForExistence(timeout: 5), "the list did not open")
    }
}
