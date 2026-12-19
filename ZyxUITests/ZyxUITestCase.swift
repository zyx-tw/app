import XCTest

/// Every UI test's case: a failure keeps what the screen showed and the app's element tree at that moment, so a run
/// on CI's Mac says why it failed without a second run.
@MainActor
class ZyxUITestCase: XCTestCase {
    private var recording = false

    /// The folder where a test asks the host for what only the host can do: `scripts/zyx-push-tap-test.sh` watches it.
    var hostFolder: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["ZYX_PUSH_ASK"] ?? "/tmp/zyx-push-ask")
    }

    /// Asks the host for something (a file named `name`) and, unless only asked, waits until it says done.
    @discardableResult
    func askHost(_ name: String, wait: Bool = true) -> Bool { Self.ask(name, in: hostFolder, wait: wait) }

    nonisolated static func ask(_ name: String, in folder: URL, wait: Bool) -> Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let done = folder.appendingPathComponent("\(name).done")
        try? FileManager.default.removeItem(at: done)
        FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data())
        guard wait else { return true }
        let until = Date().addingTimeInterval(20)
        while Date() < until {
            if FileManager.default.fileExists(atPath: done.path) { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return false
    }

    /// Keeps the sample on for launches that take no arguments (a notification, a shortcut) until the test ends: the
    /// host writes it into the app's defaults, and takes it out again after.
    func keepSampleOnWithoutArguments() {
        XCTAssertTrue(askHost("sample-on"), "the host did not turn the sample on")
        let folder = hostFolder
        addTeardownBlock { _ = ZyxUITestCase.ask("sample-off", in: folder, wait: true) }
    }

    /// Whether dev.zyx.tw answers from here: pages and the sample's sign-in page are read from it. CI's Mac may not
    /// reach it, and a test then says so instead of failing on the network.
    nonisolated static let devReachable: Bool = {
        var request = URLRequest(url: URL(string: "https://dev.zyx.tw/dev-switch-1207.json")!)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 8
        let answered = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var ok = false
        URLSession.shared.dataTask(with: request) { _, response, _ in
            ok = (response as? HTTPURLResponse)?.statusCode == 200
            answered.signal()
        }.resume()
        _ = answered.wait(timeout: .now() + 10)
        return ok
    }()

    /// A page opened over the conversation: its back button. Its words need dev.zyx.tw (`devReachable`).
    func pageOpened(_ app: XCUIApplication, title: String, timeout: TimeInterval = 15) -> Bool {
        guard app.navigationBars.buttons["BackButton"].waitForExistence(timeout: timeout) else { return false }
        guard Self.devReachable else {
            let note = XCTAttachment(string: "dev.zyx.tw does not answer here: the page opened, its words were not checked")
            note.name = "no-dev"; note.lifetime = .keepAlways; add(note)
            return true
        }
        return app.staticTexts[title].firstMatch.waitForExistence(timeout: timeout)
    }

    /// Empties a field: the app keeps a draft across launches, so an earlier test's words may wait there.
    func clear(_ field: XCUIElement) {
        for _ in 0..<3 {
            let text = (field.value as? String) ?? ""
            if text.isEmpty || text == field.placeholderValue || text == field.label { return }
            // At the end of the words, then back over all of them.
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.98)).tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count + 2))
        }
    }

    /// XCTest records an issue on the main thread, where the case and its app live: checked, then assumed.
    nonisolated override func record(_ issue: XCTIssue) {
        nonisolated(unsafe) var issue = issue
        nonisolated(unsafe) let me = self
        if Thread.isMainThread {
            MainActor.assumeIsolated { me.attachScreen(to: &issue) }
        }
        super.record(issue)
    }

    private func attachScreen(to issue: inout XCTIssue) {
        guard !recording else { return }
        recording = true
        defer { recording = false }
        let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screen.name = "failure"; screen.lifetime = .keepAlways
        issue.add(screen)
        let app = XCUIApplication(bundleIdentifier: "tw.zyx.app")
        if app.state == .runningForeground {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "failure-tree"; tree.lifetime = .keepAlways
            issue.add(tree)
        }
    }
}
