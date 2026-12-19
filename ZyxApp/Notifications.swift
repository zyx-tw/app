import SwiftUI
import UserNotifications
import os

/// Kilo's messages as notifications, as Telegram or LINE show a message. kilod sends one when a turn in the home
/// conversation ends; the app asks for permission at its first launch and hands kilod its device token at every
/// launch, so a new token replaces the old one. While the app is in front the person is in the conversation, so
/// nothing shows; a tap on a notification opens the conversation at its end.
final class Notifications: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// A tap on a notification: the home screen opens the conversation afresh, at its end.
    static let opened = Notification.Name("tw.zyx.app.opened-from-notification")
    private static let log = Logger(subsystem: "tw.zyx.app", category: "notifications")

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // Health wakes the app in the background through the observers set up here, at launch.
        Task { await Health.shared.launch() }
        // A visit wakes the app in the background: the manager must exist for the system to deliver it.
        Location.shared.launch()
        // The sample has no kilod to hand a token to, and a permission dialog would cover CI's screenshot:
        // it asks only with `-remoteSampleNotifications YES`, for the test that taps a notification.
        let sampleAsks = RemoteAPI.sample && UserDefaults.standard.bool(forKey: "remoteSampleNotifications")
        guard sampleAsks || (!RemoteAPI.sample && RemoteAPI.pusher != nil) else { return true }
        Task {
            // The system asks once; after that this answers at once with what the person chose.
            let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            if allowed, !RemoteAPI.sample { application.registerForRemoteNotifications() }
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        let sent = RemoteDeviceToken(alert: token.hex, sandbox: PushHost.sandbox, order: Date().timeIntervalSince1970 * 1000)
        Task.detached { await Self.hand(sent) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Self.log.error("no device token: \(error.localizedDescription)")
    }

    /// kilod's silent push: a meal was queued for Apple Health, a job for the reminders, calendar, contacts, photos, music, Bluetooth or
    /// home accessories, or `kilo-motion sync` wants the motion activity now. The system gives the app 30 seconds, for all at once; the handler is called on the main thread, as UIKit wants (see below).
    nonisolated func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                                 fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        nonisolated(unsafe) let done = completionHandler
        Task {
            async let meals: Void = Health.shared.meals()
            async let agenda: Void = EventKitAgenda.shared.take(front: false)
            async let contacts: Void = ContactsBook.shared.take(front: false)
            async let photos: Void = PhotoBook.shared.take(front: false)
            async let music: Void = MusicBox.shared.take(front: false)
            // Bluetooth only while the app is on screen: it looks for itself.
            async let bluetooth: Void = BluetoothScan.shared.take(front: false)
            // Home accessories only while the app is on screen: HomeKit answers no app in the background.
            async let home: Void = HomeBox.shared.take(front: false)
            async let motion: Void = Motion.shared.sync(front: false, asked: true)
            async let shares: Void = ShareSender.shared.flush()
            async let screen: Void = ScreenTime.shared.sync(front: false)
            _ = await (meals, agenda, contacts, photos, music, bluetooth, home, motion, shares, screen)
            DispatchQueue.main.async { done(.newData) }
        }
    }

    /// Tries again while the tailnet is away, waiting longer each time, up to 10 tries.
    private static func hand(_ token: RemoteDeviceToken) async {
        for attempt in 0..<10 {
            if let pusher = RemoteAPI.pusher, (try? await pusher.register(token)) != nil { return }
            try? await Task.sleep(for: .seconds(min(300, 5 << attempt)))
        }
        log.error("kilod did not take the device token")
    }

    /// In front, the app is the conversation: what the notification says is already on screen.
    ///
    /// Both answers use the completion handler, called on the main thread. The `async` forms let Swift call UIKit's
    /// handler from a background thread, and UIKit stops the app there: a tap on a notification crashed it.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        nonisolated(unsafe) let done = completionHandler
        DispatchQueue.main.async { done([]) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        nonisolated(unsafe) let done = completionHandler
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.opened, object: nil)
            done()
        }
    }
}
