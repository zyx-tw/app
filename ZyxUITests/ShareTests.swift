import XCTest

/// The share sheet's Kilo opens over the app shared from: what goes, a line for the person's words, and a Send button. A
/// build with no kilo (CI's, the simulator's) cannot send, so the message waits in the outbox and the sheet says so.
/// The outbox itself is checked against a made-up kilod by `-shareCheck YES` (`ShareCheck`), in CI.
///
/// Drives Photos, Safari and Files in the simulator, so it runs on its own (`-only-testing:ZyxUITests/ShareTests`),
/// not in CI.
@MainActor
final class ShareTests: ZyxUITestCase {
    private var app: XCUIApplication { XCUIApplication(bundleIdentifier: "tw.zyx.app") }

    /// Waits for the field to take the keyboard: the call reaches the app a moment after it is in front.
    private func focused(_ field: XCUIElement) -> Bool {
        let has = NSPredicate(format: "hasKeyboardFocus == true")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: has, object: field)], timeout: 5) == .completed
    }

    private func snap(_ name: String, _ of: XCUIApplication) {
        let shot = XCTAttachment(screenshot: of.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    /// Opens the app with sample data, then leaves it in the background.
    private func launchInBackground() {
        app.launchArguments = ["-remoteSample", "YES"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCUIDevice.shared.press(.home)
    }

    /// Picks Kilo in an open share sheet, behind More when it is not in the first row.
    private func pickKilo(in host: XCUIApplication) {
        let kilo = host.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Kilo")).firstMatch
        if !kilo.waitForExistence(timeout: 8) {
            let more = host.buttons.matching(NSPredicate(format: "label IN %@", ["More", "更多"])).firstMatch
            if more.waitForExistence(timeout: 3) { more.tap() }
        }
        XCTAssertTrue(kilo.waitForExistence(timeout: 8), "no Kilo in the share sheet")
        snap("share-sheet", host)
        kilo.tap()
    }

    /// Types a line in the sheet, sends, and sees it wait: this build knows no kilo. The app shared from stays in front.
    private func sendAndQueue(in host: XCUIApplication, _ name: String) {
        let field = host.textFields["加一句話"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no line for the person's words")
        XCTAssertTrue(focused(field), "the line has no focus")
        field.typeText("test: 看一下")
        snap("\(name)-sheet", host)
        host.buttons["送出"].tap()
        XCTAssertTrue(host.staticTexts["kilo 沒連上，下次打開 Kilo 時送出"].waitForExistence(timeout: 15), "the sheet did not say it waits")
        XCTAssertFalse(app.state == .runningForeground, "Kilo came to the front")
    }

    func testAPhotoSharedFromPhotosGoesFromTheSheet() {
        launchInBackground()
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.launch()
        // The first launch of Photos shows what is new first.
        let welcome = photos.buttons["Continue"]
        if welcome.waitForExistence(timeout: 5) { welcome.tap() }
        let photo = photos.images.firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 10), "no photo in Photos")
        // Select, then the photo: the toolbar then holds Share.
        photos.buttons["Select"].tap()
        photo.tap()
        let share = photos.buttons.matching(NSPredicate(format: "label IN %@", ["Share", "分享"])).firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 5), "no share button")
        share.tap()
        pickKilo(in: photos)
        XCTAssertTrue(photos.images["share-thumbnail"].firstMatch.waitForExistence(timeout: 10), "the photo is not in the sheet")
        sendAndQueue(in: photos, "photo")
    }

    func testALinkSharedFromSafariGoesFromTheSheet() {
        launchInBackground()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.launch()
        safari.open(URL(string: "https://www.apple.com/")!)
        let share = safari.buttons.matching(NSPredicate(format: "label IN %@", ["Share", "分享"])).firstMatch
        if !share.waitForExistence(timeout: 15) {
            // Safari's bar keeps Share behind its menu on the newest iOS.
            let menu = safari.buttons.matching(NSPredicate(format: "label IN %@", ["More", "更多", "Page Menu", "頁面選單"])).firstMatch
            if menu.waitForExistence(timeout: 5) { menu.tap() }
        }
        XCTAssertTrue(share.waitForExistence(timeout: 10), "no share button in Safari")
        share.tap()
        pickKilo(in: safari)
        let link = safari.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "apple.com")).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), "the link is not in the sheet")
        sendAndQueue(in: safari, "link")
    }

    /// A document from Files waits in the field under its own name. The host puts `report.docx` in the simulator's
    /// On My iPhone first (`askHost("report-file")`, `scripts/zyx-push-tap-test.sh`) (the `File Provider Storage` folder of `group.com.apple.FileProvider.LocalStorage`).
    func testAFileSharedFromFilesGoesFromTheSheet() {
        XCTAssertTrue(askHost("report-file"), "the host put no report.docx in Files")
        launchInBackground()
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.launch()
        let browse = files.buttons.matching(NSPredicate(format: "label IN %@", ["Browse", "瀏覽"])).firstMatch
        if browse.waitForExistence(timeout: 5) { browse.tap() }
        let local = files.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["On My iPhone", "我的 iPhone"])).firstMatch
        if local.waitForExistence(timeout: 5) { local.tap() }
        let file = files.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "report")).firstMatch
        if !file.waitForExistence(timeout: 8) {
            let tree = XCTAttachment(string: files.debugDescription); tree.name = "files"; tree.lifetime = .keepAlways; add(tree)
        }
        XCTAssertTrue(file.exists, "no report.docx in Files")
        file.press(forDuration: 1.2)
        let share = files.buttons.matching(NSPredicate(format: "label IN %@", ["Share", "分享"])).firstMatch
        if !share.waitForExistence(timeout: 5) {
            let tree = XCTAttachment(string: files.debugDescription); tree.name = "files-menu"; tree.lifetime = .keepAlways; add(tree)
        }
        share.tap()
        pickKilo(in: files)
        XCTAssertTrue(files.staticTexts["report.docx"].waitForExistence(timeout: 10), "the file is not in the sheet")
        sendAndQueue(in: files, "file")
    }
}
