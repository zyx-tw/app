import SwiftUI
import UserNotifications
import WidgetKit
import os

/// A finished session's notification: a reply typed into it goes to that session, without opening the app.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private static let reply = "reply"
    private let log = Logger(subsystem: "tw.zyx.app", category: "notifications")

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        guard RemoteAPI.configured, !RemoteAPI.sample else { return true }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // Face ID first: a locked phone in someone else's hand must not type into a session.
        let action = UNTextInputNotificationAction(identifier: Self.reply, title: "回覆", options: [.authenticationRequired],
                                                   textInputButtonTitle: "送出", textInputPlaceholder: "")
        center.setNotificationCategories([UNNotificationCategory(identifier: "reply", actions: [action], intentIdentifiers: [])])
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            await MainActor.run { application.registerForRemoteNotifications() }
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        Task { await LiveActivity.device(token) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        log.error("no notification token: \(error.localizedDescription, privacy: .public)")
    }

    /// In front, the notification still shows: the person may be on another screen.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let name = info["name"] as? String
        if let typed = response as? UNTextInputNotificationResponse {
            let text = typed.userText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let session = info["session"] as? String, UUID(uuidString: session) != nil, !text.isEmpty,
                  let pusher = RemoteAPI.pusher else { return }
            do {
                try await pusher.send(text, to: session)
            } catch {
                // Said in a notification of its own: the person is not looking at the app.
                let content = UNMutableNotificationContent()
                content.title = name ?? "Claude Code"
                content.body = "回覆沒送出"
                try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            }
            return
        }
        // A tap opens that conversation, as a tap on the Live Activity does.
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let link = RemoteActivity.link(to: name)
            await MainActor.run { UIApplication.shared.open(link) }
        }
    }
}

extension WidgetCenter {
    /// The Home Screen widget asks the machines itself; the app tells it when there is news.
    static func refreshSessions() {
        shared.reloadTimelines(ofKind: "Sessions")
    }
}
