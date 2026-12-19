import XCTest

/// The number of tasks that wait on the person (#305) is on the sidebar's button since the task list went (#356): a
/// tap opens the tabs, those that wait first. Sample data: two tasks wait.
@MainActor
final class TaskListTests: ZyxUITestCase {
    private func launch(_ more: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES"] + more
        app.launch()
        return app
    }

    func testTheSidebarButtonCountsWhatWaits() {
        let app = launch()
        let button = app.buttons["分頁，2 件等你"]
        XCTAssertTrue(button.waitForExistence(timeout: 20), "the sidebar's button does not count the 2 tasks that wait")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "tasks-0-button"; shot.lifetime = .keepAlways; add(shot)
        button.tap()
        XCTAssertTrue(app.buttons["新分頁"].waitForExistence(timeout: 5), "the tap did not open the sidebar")
        XCTAssertFalse(app.buttons["工作清單"].exists, "the task list's button is still there")
    }

    func testNothingWaitingShowsNoNumber() {
        let app = launch(["-remoteSampleNothingWaits", "YES"])
        XCTAssertTrue(app.buttons["分頁"].waitForExistence(timeout: 20), "the sidebar's button still counts")
    }
}
