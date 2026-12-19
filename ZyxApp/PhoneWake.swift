import Foundation
import Intents
import UIKit
import UserNotifications
import os

/// How Kilo's phone jobs reach the app fast (issue #371).
///
/// - In front: `FrontBell` holds `GET /wake` open, so a job queued on kilo is taken within a second, with no push.
/// - Not in front: kilod sends a quiet visible push, which Apple does not hold back as it does a background one;
///   the notification service extension (`ZyxNotify`) takes the jobs and leaves one notification saying what it did.
/// - Either way `PhoneTakers.all` takes every queue, and each taker takes its queue again if a wake came meanwhile.
enum PhoneTakers {
    /// Every queue of jobs Kilo leaves for the phone, at once; what they did, for the notification.
    static func all(front: Bool) async -> [PhoneDid] {
        async let agenda = EventKitAgenda.shared.take(front: front)
        async let contacts = ContactsBook.shared.take(front: front)
        async let photos = PhotoBook.shared.take(front: front)
        async let music = MusicBox.shared.take(front: front)
        return await agenda + contacts + photos + music
    }
}

/// A taker's turn: one take at a time, and a wake that came while it ran is a take again right after.
struct Rerun {
    private var running = false
    private var again = false

    /// Whether this caller takes now; false when a take runs, which then takes again.
    mutating func enter() -> Bool {
        if running {
            again = true
            return false
        }
        running = true
        return true
    }

    /// More waits: take again.
    mutating func more() { again = true }

    /// Whether to take again; false ends the turn.
    mutating func next() -> Bool {
        if again {
            again = false
            return true
        }
        running = false
        return false
    }

    /// A queue read, tried once more a second later: a wake spent on one failed read would leave the job waiting.
    static func read<T>(_ get: () async throws -> T) async -> T? {
        if let got = try? await get() { return got }
        try? await Task.sleep(for: .seconds(1))
        return try? await get()
    }
}

/// While the app is in front: holds `GET /wake` open and takes every queue when Kilo rings.
@MainActor
final class FrontBell {
    static let shared = FrontBell()
    private static let log = Logger(subsystem: "tw.zyx.app", category: "wake")
    private var task: Task<Void, Never>?

    /// `also`: what only the app takes, in front (Bluetooth, HomeKit), beside every queue.
    func start(also: @escaping @Sendable () async -> Void = {}) {
        guard task == nil, let api = RemoteAPI.pusher else { return }
        task = Task {
            var heard = -1
            var failures = 0
            while !Task.isCancelled {
                do {
                    let ring = try await api.wake(after: heard)
                    failures = 0
                    // The first answer only says where the count is: the coming to the front took the queues.
                    if heard >= 0, ring.ring != heard {
                        Task.detached {
                            async let jobs = PhoneTakers.all(front: true)
                            async let own: Void = also()
                            _ = await (jobs, own)
                        }
                    }
                    heard = ring.ring
                } catch {
                    if Task.isCancelled { break }
                    failures += 1
                    Self.log.error("wake: kilod did not answer (\(failures))")
                    try? await Task.sleep(for: .seconds(min(10, failures)))
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}

/// The notifications that only said what Kilo read: taken away once they are not news.
enum FleetingNotices {
    static func clear() async {
        let center = UNUserNotificationCenter.current()
        let old = await center.deliveredNotifications()
            .filter { $0.request.content.userInfo[PhoneNotice.fleetingKey] as? Bool == true }
            .map(\.request.identifier)
        if !old.isEmpty { center.removeDeliveredNotifications(withIdentifiers: old) }
    }
}

/// How a `PhoneNotice` looks in Notification Center: shared by the extension and the app's samples.
enum NoticeLook {
    /// The notice's words, thread, level and picture on the push's content.
    /// The notice as a message from its kind (`INSendMessageIntent`, Apple's communication notifications): the
    /// kind's picture takes the app icon's place, Kilo's icon small at its corner, and the kind's name heads it.
    /// Without that, the plain notice with the picture beside it.
    static func look(_ content: UNMutableNotificationContent, _ notice: PhoneNotice) async -> UNNotificationContent {
        dress(content, notice)
        guard let png = tile(notice.symbol) else { return content }
        let sender = INPerson(personHandle: INPersonHandle(value: notice.thread, type: .unknown), nameComponents: nil,
                              displayName: notice.from, image: INImage(imageData: png), contactIdentifier: nil,
                              customIdentifier: notice.thread)
        let intent = INSendMessageIntent(recipients: nil, outgoingMessageType: .outgoingMessageText, content: notice.title,
                                         speakableGroupName: nil, conversationIdentifier: notice.thread, serviceName: nil,
                                         sender: sender, attachments: nil)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        try? await interaction.donate()
        // The kind's name heads it, so the words go in one line under it.
        content.body = notice.line
        guard let updated = try? content.updating(from: intent) else {
            dress(content, notice)
            if let picture = picture(notice.symbol) { content.attachments = [picture] }
            return content
        }
        return updated
    }

    static func dress(_ content: UNMutableNotificationContent, _ notice: PhoneNotice) {
        content.title = notice.title
        content.body = notice.body
        content.threadIdentifier = notice.thread
        content.interruptionLevel = .passive
        content.relevanceScore = notice.fleeting ? 0 : 0.5
        content.sound = nil
        var info = content.userInfo
        info[PhoneNotice.fleetingKey] = notice.fleeting
        content.userInfo = info
    }

    /// The kind's symbol on a soft round tile, as the notification's picture.
    static func picture(_ symbol: String) -> UNNotificationAttachment? {
        guard let data = tile(symbol) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(symbol).png")
        guard (try? data.write(to: file)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: symbol, url: file)
    }

    /// The kind's symbol, white on a round tile of its system color, as PNG.
    static func tile(_ symbol: String) -> Data? {
        let side: CGFloat = 180
        let config = UIImage.SymbolConfiguration(pointSize: 84, weight: .semibold)
        guard let glyph = UIImage(systemName: symbol, withConfiguration: config)?
            .withTintColor(.white, renderingMode: .alwaysOriginal) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            color(symbol).setFill()
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: side, height: side)).fill()
            let size = glyph.size
            glyph.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
        return image.pngData()
    }

    /// The color of the system app each kind belongs to.
    static func color(_ symbol: String) -> UIColor {
        switch symbol {
        case "person.fill": .systemGray
        case "checklist": .systemOrange
        case "calendar": .systemRed
        case "photo.on.rectangle": .systemYellow
        case "music.note": .systemPink
        case "fork.knife": .systemGreen
        default: .systemIndigo
        }
    }

    #if DEBUG
    /// `-noticeSample YES`: posts the made-up notices of 3 batches, for a picture of Notification Center.
    static var sampling: Bool { UserDefaults.standard.bool(forKey: "noticeSample") }

    static func sample() async {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) == true else { return }
        let batches: [[PhoneDid]] = [
            [PhoneDid(.contacts, .fill, count: 4), PhoneDid(.contacts, .read)],
            [PhoneDid(.music, .put, count: 3), PhoneDid(.music, .read)],
            [PhoneDid(.reminders, .add), PhoneDid(.calendar, .add)],
            [PhoneDid(.photos, .make), PhoneDid(.photos, .put, count: 12)],
            [PhoneDid(.contacts, .change, count: 2), PhoneDid(.contacts, .change, ok: false)],
        ]
        for (at, batch) in batches.enumerated() {
            guard let notice = PhoneNotice.of(batch) else { continue }
            let content = await look(UNMutableNotificationContent(), notice)
            let request = UNNotificationRequest(identifier: "sample-\(at)", content: content,
                                                trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1 + Double(at), repeats: false))
            try? await center.add(request)
        }
    }
    #endif
}
