import XCTest

/// The screen never stays blurred (issue #428): the sidebar blurs everything behind it as it opens, so a sidebar left
/// part way, by a drag the system took, kept the whole conversation blurred under a sidebar not yet there.
@MainActor
final class BlurTests: ZyxUITestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    /// The sidebar's Kilo row: there while the sidebar is open at all, part way too.
    private func kiloRow(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Kilo，")).firstMatch
    }

    /// Part way open, as a drag the system took leaves it, then away and back: the conversation, sharp.
    func testAPartWaySidebarGoesWhenTheAppLeavesTheFront() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES", "-remoteSampleReveal", "0.3"]
        app.launch()
        XCTAssertTrue(kiloRow(app).waitForExistence(timeout: 15), "the sidebar was not part way open")
        snap(app, "1-part-way")

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "the app did not come back")
        XCTAssertTrue(kiloRow(app).waitForNonExistence(timeout: 5), "the sidebar stayed part way: the screen stays blurred")
        snap(app, "2-back")
    }

    /// The same, 10 times in a row: nothing is left over by any of them.
    func testComingBackManyTimesLeavesNothingOver() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        app.launchArguments = ["-remoteSample", "YES"]
        app.launch()
        let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "分頁")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 15), "the conversation did not open")
        for round in 1...10 {
            // A drag to the right, held part way, as the finger leaves the screen to the system.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)),
                       withVelocity: .slow, thenHoldForDuration: 0.1)
            XCUIDevice.shared.press(.home)
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "the app did not come back, round \(round)")
            XCTAssertFalse(kiloRow(app).exists && !kiloRow(app).isHittable, "a sidebar part way, round \(round)")
        }
        snap(app, "3-after-10")
    }
}
