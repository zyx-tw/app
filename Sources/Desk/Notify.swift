import AppKit
import UserNotifications

/// Tells the person, while they look elsewhere, that a tab finished its turn or waits for them; a click on the
/// notice brings that tab forward. Notices need the app bundle (`scripts/desk-run.sh`); a bare binary only
/// bounces the Dock icon.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    /// Brings the tab with this session id forward.
    var show: ((String) -> Void)?
    private var bundled: Bool { Bundle.main.bundleIdentifier != nil }

    func start() {
        guard bundled else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func post(tab: String, title: String, body: String) {
        guard bundled else { NSApp.requestUserAttention(.informationalRequest); return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["tab": tab]
        // One notice per tab: a newer one replaces the last.
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: tab, content: content, trigger: nil))
    }

    func clear(tab: String) {
        guard bundled else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [tab])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let tab = response.notification.request.content.userInfo["tab"] as? String ?? ""
        await MainActor.run {
            NSApp.activate()
            show?(tab)
        }
    }
}
