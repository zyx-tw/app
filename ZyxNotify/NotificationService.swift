import UIKit
import UserNotifications
import os

/// Kilo's phone jobs while the app is not in front (issue #371). kilod wakes this extension with a quiet visible
/// push (`APNs.jobs`): Apple holds a background push for minutes, but runs this for every visible one, for up to
/// about 30 seconds. It takes every queue as the app would, then leaves one notification that says, in the
/// person's words, what Kilo did: grouped by kind, at the passive level (no sound, no lit screen, no banner), never
/// naming a contact, a number or a place. One that only read is taken away by the next one and by the app.
final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    private static let log = Logger(subsystem: "tw.zyx.app.notify", category: "jobs")
    private let lock = NSLock()
    private var handler: ((UNNotificationContent) -> Void)?
    private var work: Task<Void, Never>?
    private var content = UNMutableNotificationContent()

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard request.content.userInfo["kilo"] as? String == "jobs",
              let content = request.content.mutableCopy() as? UNMutableNotificationContent
        else { return contentHandler(request.content) }
        lock.withLock {
            self.content = content
            handler = contentHandler
        }
        work = Task { [self] in
            await FleetingNotices.clear()
            let did = await PhoneTakers.all(front: false)
            Self.log.info("jobs: \(did.count) done")
            // Nothing waited: the app in front took them first.
            let notice = PhoneNotice.of(did)
                ?? PhoneNotice(title: "已經處理好了", body: "", thread: "kilo-jobs", symbol: "checkmark.circle", fleeting: true)
            finish(notice)
        }
    }

    /// Out of time: the jobs not answered stay queued, and the app or the next push takes them.
    override func serviceExtensionTimeWillExpire() {
        work?.cancel()
        finish(PhoneNotice(title: "還有事沒做完", body: "打開 Kilo 就會接著做", thread: "kilo-jobs",
                           symbol: "hourglass", fleeting: false))
    }

    private func finish(_ notice: PhoneNotice) {
        let (handler, content) = lock.withLock { () -> (((UNNotificationContent) -> Void)?, UNMutableNotificationContent) in
            defer { self.handler = nil }
            return (self.handler, self.content)
        }
        guard let handler else { return }
        NoticeLook.dress(content, notice)
        handler(content)
    }
}
