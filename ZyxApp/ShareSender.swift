import UIKit
import os

/// Sends what the share sheet left in the outbox (`ShareOutbox`): whenever the app comes to the front, and on the
/// wakes it already gets in the background (kilod's silent push, a visit, Health's observers). One flush at a time.
@MainActor final class ShareSender {
    static let shared = ShareSender()
    private static let log = Logger(subsystem: "tw.zyx.app", category: "share")
    private var flushing = false

    func flush() async {
        guard !flushing, !RemoteAPI.sample, let wire = KiloWire.kilo, !ShareOutbox.ready().isEmpty else { return }
        flushing = true
        let task = UIApplication.shared.beginBackgroundTask(withName: "share")
        defer {
            flushing = false
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
        let flushed = await ShareOutbox.flush(through: wire)
        Self.log.info("share: \(flushed.sent) sent, \(flushed.refused) refused, \(flushed.waiting) waiting")
    }
}
