import XCTest

/// The quiet notices Kilo's phone jobs leave (issue #371), as Notification Center shows them: made-up batches
/// (`-noticeSample YES`), never a real job. Drives the system's alert and Notification Center, so it runs on its own
/// (`-only-testing:ZyxUITests/NoticeTests`), not in CI. The picture goes to `ZYX_NOTICE_SHOT` when set.
@MainActor
final class NoticeTests: XCTestCase {
    func testTheNoticesSayWhatKiloDidGroupedByKind() throws {
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app.launchArguments = ["-remoteSample", "YES", "-noticeSample", "YES"]
        app.launch()
        // The system asks once whether Kilo may notify.
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["允許", "Allow"])).firstMatch
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        // In front the app shows none: they are kept for Notification Center once it is not.
        XCUIDevice.shared.press(.home)
        sleep(9)
        // A drag down from the top left corner opens Notification Center.
        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.005))
        top.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.7)))
        sleep(2)
        // Each kind is a stack of its own: a tap on one spreads it out.
        let stack = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "通訊錄")).firstMatch
        if stack.waitForExistence(timeout: 3) { stack.tap() }
        sleep(2)
        let tree = XCTAttachment(string: springboard.debugDescription); tree.name = "tree"; tree.lifetime = .keepAlways; add(tree)
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "notification-center"
        attachment.lifetime = .keepAlways
        add(attachment)
        if let path = ProcessInfo.processInfo.environment["ZYX_NOTICE_SHOT"] {
            try shot.pngRepresentation.write(to: URL(fileURLWithPath: path))
        }
    }
}
