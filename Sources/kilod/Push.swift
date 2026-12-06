#if os(Linux)
import Crypto
import Foundation
import RemoteHost
import ZyxKit

/// Keeps the phone's Live Activity in step with kilo's sessions, and tells the zyx app each message Kilo leaves in
/// the home conversation, through Apple's push service. It needs Apple's signing key, saved once in kilod's state
/// folder (`/var/lib/kilo`): `apns.p8`, and `apns.json` with `{"key": "<key id>", "team": "<team id>"}`. Without
/// them it does nothing.
///
/// What it sends leaves the tailnet. The Live Activity holds tab titles, states and random ids only: a session's
/// id, and the hash of a question that a tap on the Lock Screen may answer. A notification holds the start of
/// Kilo's message, as plain words: the owner asked for it, as Telegram or LINE show a message. Tokens, keys and
/// the words are never logged.
final class Pusher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "tw.zyx.kilod.push")
    private static let folder = Headless.state
    private static let saved = folder.appendingPathComponent("push.json")
    /// A start that brought no activity token back is tried again after this long.
    private static let patience: TimeInterval = 120
    /// The system ends a Live Activity after 8 hours.
    private static let lifetime: TimeInterval = 8 * 3600

    /// Touched on `queue` only.
    private var tokens: Saved
    private var feed = ActivityFeed()
    private var sending = false
    private var startedAt: Date?
    private var failures = 0
    /// Starts sent in a row that brought no activity token back.
    private var unanswered = 0
    private var retryAt: Date?
    /// The token the backoff is for: only its replacement ends the wait early.
    private var retryFor: String?
    private var jwt: (text: String, made: Date)?
    private var loaded: Signer?

    private struct Saved: Codable {
        var start: String?
        var activity: String?
        var activityAt: Date?
        var sandbox = true
        /// The phone's `order` of the last start token, and of the last activity token or `none`.
        var startOrder: Double?
        var activityOrder: Double?
        /// The zyx app's device token for notifications, its push host, and its `order`.
        var alert: String?
        var alertSandbox: Bool?
        var alertOrder: Double?
    }

    init() {
        tokens = Self.read(Self.saved).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    /// The key once it is on disk; read again each tick until then, so saving it needs no restart.
    private func signer() -> Signer? {
        if loaded == nil { loaded = Signer.load() }
        return loaded
    }

    /// Sends what changed once a second, for as long as kilod runs.
    func run() {
        Thread.detachNewThread { [self] in
            while true {
                tick(Headless.shared.list())
                Thread.sleep(forTimeInterval: 1)
            }
        }
    }

    /// The phone's tokens, already checked by `RemotePushTokens.valid`. True once they are on disk, so the phone
    /// hears an error and tries again when they are not.
    func register(_ sent: RemotePushTokens) -> Bool {
        queue.sync { [self] in
            // The zyx app's token comes alone, and touches nothing of the Live Activity's.
            if let alert = sent.alert {
                if sent.older(than: tokens.alertOrder) { return true }
                if let order = sent.order { tokens.alertOrder = order }
                tokens.alert = alert
                tokens.alertSandbox = sent.sandbox
                say("push: registered the zyx app")
                return save()
            }
            // A request that was overtaken by a newer one of its kind is taken and dropped.
            if sent.start != nil, sent.older(than: tokens.startOrder) { return true }
            if sent.activity != nil || sent.none == true, sent.older(than: tokens.activityOrder) { return true }
            if sent.start != nil, let order = sent.order { tokens.startOrder = order }
            if sent.activity != nil || sent.none == true, let order = sent.order { tokens.activityOrder = order }
            if let start = sent.start { tokens.start = start }
            if let activity = sent.activity, activity != tokens.activity {
                tokens.activity = activity
                tokens.activityAt = Date()
                startedAt = nil
                unanswered = 0
                feed.forget()
            }
            if sent.none == true, tokens.activity != nil {
                tokens.activity = nil
                tokens.activityAt = nil
                feed.forget()
            }
            tokens.sandbox = sent.sandbox
            // The token a backoff was for is gone: the new one owes nothing to its failures.
            if let waited = retryFor, waited != tokens.start, waited != tokens.activity {
                failures = 0
                retryAt = nil
                retryFor = nil
            }
            say("push: registered start \(sent.start != nil), activity \(sent.activity != nil), none \(sent.none == true)")
            return save()
        }
    }

    private func tick(_ listed: [RemoteSession]) {
        // A session that waits on its background work is still at it: the activity shows it working.
        let sessions = listed.map {
            RemoteSession(id: $0.id, name: $0.name, status: $0.status, working: $0.working || $0.background,
                          waiting: $0.waiting, since: $0.since)
        }
        queue.async { [self] in
            guard !sending, signer() != nil else { return }
            let now = Date()
            // After a failure, Apple asks callers to wait.
            if let retryAt, now < retryAt { return }
            if let at = tokens.activityAt, now.timeIntervalSince(at) > Self.lifetime { dropActivity() }
            let running = tokens.activity != nil
            // A start is on its way and its token has not come back yet. Each start that brings none back makes
            // the next wait twice as long, up to an hour.
            if !running, let startedAt,
               now.timeIntervalSince(startedAt) < min(3600, Self.patience * pow(2, Double(unanswered))) { return }
            guard let step = feed.next(sessions, running: running, at: now, mark: Self.mark(of:)) else { return }
            let target: String?
            switch step {
            case .start: target = tokens.start
            case .update, .end: target = tokens.activity
            }
            guard let target, let body = try? APNs.payload(step, at: now), body.count <= APNs.largest else { return }
            sending = true
            send(body, to: target, type: "liveactivity", topic: APNs.topic, sandbox: tokens.sandbox,
                 priority: step.priority, expiration: step.expiration) { [self] status, reply, _ in
                sending = false
                if status == 200 {
                    say("push 200: \(Self.kind(step))")
                    failures = 0
                    retryAt = nil
                    retryFor = nil
                    // A step to an activity the phone has since replaced says nothing about the new one, but the
                    // person heard its alert.
                    if case .start = step {} else if tokens.activity != target {
                        let alert: APNs.Alert? = if case .update(_, let said) = step { said } else { nil }
                        feed.alerted(alert, at: Date())
                        return
                    }
                    feed.sent(step, at: Date())
                    switch step {
                    case .start:
                        if startedAt != nil { unanswered += 1 }
                        startedAt = Date()
                    // Only the activity this went to: the phone may have sent a newer one meanwhile.
                    case .end: if tokens.activity == target { dropActivity() }
                    case .update: break
                    }
                    return
                }
                say("push \(status): \(String(decoding: reply.prefix(200), as: UTF8.self))")
                if APNs.dropsToken(status: status, body: reply) {
                    if case .start = step {
                        if tokens.start == target { tokens.start = nil; save() }
                    } else if tokens.activity == target {
                        dropActivity()
                    }
                } else {
                    // A refused key is read again, so a fixed one works without a restart, and the signed token
                    // is made again: Apple refused this one.
                    if status == 403 { loaded = nil; jwt = nil }
                    // A failure for a token the phone has since replaced says nothing about the new one.
                    let current: String?
                    if case .start = step { current = tokens.start } else { current = tokens.activity }
                    guard current == target else { return }
                    failures += 1
                    retryFor = target
                    retryAt = Date().addingTimeInterval(APNs.pause(status: status, failures: failures, reason: APNs.reason(reply)))
                }
            }
        }
    }

    /// Tells the zyx app one of Kilo's messages: a notification from Kilo with the start of its words. `done` hears
    /// Apple's status and the push's `apns-id`, or 0 when nothing was sent (no key, no token, no words).
    /// The app keeps it from showing while the person is in it. A token Apple says is gone is dropped.
    func notify(_ said: String, done: (@Sendable (Int, String?) -> Void)? = nil) {
        queue.async { [self] in
            guard let words = APNs.excerpt(said), signer() != nil, let target = tokens.alert,
                  let body = try? APNs.message(words), body.count <= APNs.largest else {
                done?(0, nil)
                return
            }
            // Kept for a day for a phone that is away: a message is still worth reading then.
            send(body, to: target, type: "alert", topic: APNs.messageTopic, sandbox: tokens.alertSandbox ?? true,
                 priority: 10, expiration: 24 * 3600) { [self] status, reply, id in
                if status == 200 {
                    say("push 200: message, apns-id \(id ?? "none")")
                } else {
                    say("push \(status): message, \(APNs.reason(reply) ?? "no reason")")
                    if APNs.dropsToken(status: status, body: reply), tokens.alert == target {
                        tokens.alert = nil
                        tokens.alertSandbox = nil
                        save()
                        say("push: dropped the zyx app's token")
                    }
                    if status == 403 { loaded = nil; jwt = nil }
                }
                done?(status, id)
            }
        }
    }

    private static func kind(_ step: APNs.Step) -> String {
        switch step {
        case .start: "start"
        case .update(_, let alert): alert == nil ? "update" : "update with alert"
        case .end: "end"
        }
    }

    private func dropActivity() {
        tokens.activity = nil
        tokens.activityAt = nil
        save()
    }

    private func bearer(_ signer: Signer, _ now: Date) -> String? {
        // Apple wants a fresh token at least hourly and refuses a new one more than every 20 minutes.
        if let jwt, now.timeIntervalSince(jwt.made) < 40 * 60 { return jwt.text }
        guard let text = try? APNs.token(keyID: signer.keyID, teamID: signer.teamID, key: signer.key, at: now) else { return nil }
        jwt = (text, now)
        return text
    }

    /// The mark of the question a waiting session asks, when a Yes or a No answers it: a permission whose first
    /// choice is a plain one-time "Yes". Nil for a question Claude asks, or one that needs the conversation.
    private static func mark(of id: String) -> String? {
        guard let shown = Headless.shared.screen(id), shown.waiting,
              let dialog = RemoteDialog(screen: shown.text), !dialog.question, !dialog.needsTerminal, !dialog.ticks,
              // Exactly "Yes": a first choice such as "Yes, and don't ask again" changes more than this one command.
              dialog.choices.first?.key == .one, dialog.choices.first?.label == "Yes"
        else { return nil }
        return shown.mark
    }

    /// Posts through curl: Apple speaks only HTTP/2, which Foundation on Linux does not. The signed token and the
    /// body go through a file of kilod's own, never the command line, which every user on the host can read.
    private func send(_ body: Data, to device: String, type: String, topic: String, sandbox: Bool, priority: Int,
                      expiration: TimeInterval, done: @escaping @Sendable (Int, Data, String?) -> Void) {
        guard let signer = signer(), let bearer = bearer(signer, Date()), device.allSatisfy(\.isHexDigit) else {
            done(0, Data(), nil)
            return
        }
        let url = "https://\(APNs.host(sandbox: sandbox))/3/device/\(device)"
        let headers = [
            "authorization: bearer \(bearer)",
            "apns-push-type: \(type)",
            "apns-topic: \(topic)",
            "apns-priority: \(priority)",
            "content-type: application/json",
            // Apple drops a push the phone could not take in time: `APNs.Step.expiration` says how long.
            "apns-expiration: \(Int(Date().timeIntervalSince1970 + expiration))",
        ]
        let config = (["url = \"\(url)\"", "request = \"POST\"", "http2", "silent", "max-time = 20",
                       "write-out = \"\\n%header{apns-id}\\n%{http_code}\""]
            + headers.map { "header = \"\($0)\"" }).joined(separator: "\n") + "\n"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kilod-push-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            done(0, Data(), nil)
            return
        }
        let bodyFile = folder.appendingPathComponent("body.json")
        let configFile = folder.appendingPathComponent("curl.conf")
        guard FileManager.default.createFile(atPath: bodyFile.path, contents: body, attributes: [.posixPermissions: 0o600]),
              FileManager.default.createFile(atPath: configFile.path, contents: Data((config + "data-binary = \"@\(bodyFile.path)\"\n").utf8),
                                             attributes: [.posixPermissions: 0o600])
        else {
            try? FileManager.default.removeItem(at: folder)
            done(0, Data(), nil)
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["--config", configFile.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        DispatchQueue.global().async { [queue] in
            var status = 0
            var reply = Data()
            var id: String?
            if (try? process.run()) != nil {
                let all = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                // The last 2 lines are what curl wrote out, the push's `apns-id` and the status; what comes before
                // them is Apple's answer.
                if let cut = all.lastIndex(of: UInt8(ascii: "\n")) {
                    status = Int(String(decoding: all[(cut + 1)...], as: UTF8.self)) ?? 0
                    let rest = all[..<cut]
                    let split = rest.lastIndex(of: UInt8(ascii: "\n"))
                    let named = String(decoding: rest[(split.map { rest.index(after: $0) } ?? rest.startIndex)...], as: UTF8.self)
                    id = named.isEmpty ? nil : named
                    reply = split.map { rest[..<$0] } ?? Data()
                }
            }
            try? FileManager.default.removeItem(at: folder)
            let answer = (status, reply, id)
            queue.async { done(answer.0, answer.1, answer.2) }
        }
    }

    @discardableResult
    private func save() -> Bool {
        guard let data = try? JSONEncoder().encode(tokens) else { return false }
        let temporary = Self.folder.appendingPathComponent("push.json.new")
        try? FileManager.default.removeItem(at: temporary)
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(temporary.path, Self.saved.path) == 0 else {
            say("push: could not save the tokens")
            return false
        }
        return true
    }

    /// The files here are small: a key, its ids, and 2 tokens.
    private static let largestFile = 64 * 1024

    /// A small file in kilod's state folder, which systemd keeps for this user alone; nil for anything else.
    fileprivate static func read(_ file: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: largestFile + 1), data.count <= largestFile else { return nil }
        return data
    }

    /// Apple's signing key.
    private struct Signer {
        let keyID: String
        let teamID: String
        let key: P256.Signing.PrivateKey

        static func load() -> Signer? {
            guard let pem = Pusher.read(Pusher.folder.appendingPathComponent("apns.p8")).map({ String(decoding: $0, as: UTF8.self) }),
                  let names = Pusher.read(Pusher.folder.appendingPathComponent("apns.json")),
                  let ids = try? JSONDecoder().decode([String: String].self, from: names),
                  let keyID = ids["key"], let teamID = ids["team"],
                  let key = try? P256.Signing.PrivateKey(pemRepresentation: pem) else { return nil }
            return Signer(keyID: keyID, teamID: teamID, key: key)
        }
    }
}
#endif
