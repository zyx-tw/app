import XCTest

/// The share sheet's Kilo brings Kilo to the front on the conversation with Kilo, its field ready. A shared photo
/// or file waits in the field as an attachment, a shared link as words.
///
/// Drives Photos, Safari and Files in the simulator, so it runs on its own (`-only-testing:ZyxUITests/ShareTests`),
/// not in CI. A launch by a share takes no arguments: the host keeps the sample on with
/// `xcrun simctl spawn <device> defaults write tw.zyx.app remoteSample -bool YES` first.
@MainActor
final class ShareTests: XCTestCase {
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
        // An empty field, whatever an earlier run left in it.
        let field = app.textViews["傳訊息"]
        if field.waitForExistence(timeout: 5) {
            while app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "移除 ")).firstMatch.exists {
                app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "移除 ")).firstMatch.tap()
            }
            let typed = (field.value as? String) ?? ""
            if !typed.isEmpty, typed != "傳訊息" {
                field.tap()
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: typed.count + 2))
            }
        }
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

    func testAPhotoSharedFromPhotosWaitsInTheField() {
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
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "Kilo did not come to the front")
        let chip = app.buttons["移除 照片"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10), "the photo is not in the field")
        let field = app.textViews["傳訊息"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(focused(field), "the field has no focus")
        snap("photo-in-field", app)
    }

    func testALinkSharedFromSafariWaitsInTheField() {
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
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "Kilo did not come to the front")
        let field = app.textViews["傳訊息"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertTrue(focused(field), "the field has no focus")
        let words = field.value as? String ?? ""
        XCTAssertTrue(words.contains("apple.com"), "the link is not in the field: \(words)")
        snap("link-in-field", app)
    }

    /// A document from Files waits in the field under its own name. The host puts `report.docx` in the simulator's
    /// On My iPhone first (the `File Provider Storage` folder of `group.com.apple.FileProvider.LocalStorage`).
    func testAFileSharedFromFilesWaitsInTheField() {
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
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "Kilo did not come to the front")
        XCTAssertTrue(app.buttons["移除 report.docx"].waitForExistence(timeout: 10), "the file is not in the field")
        XCTAssertTrue(focused(app.textViews["傳訊息"]), "the field has no focus")
        snap("file-in-field", app)
    }
}
