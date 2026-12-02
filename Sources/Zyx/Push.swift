import CryptoKit
import Foundation
import os
import RemoteHost
import ZyxKit

/// Keeps the phone's Live Activity in step with the sessions, through
/// Apple's push service. It needs Apple's signing key, which the owner saves
/// once in `~/Library/Application Support/zyx/`: `apns.p8`, and `apns.json`
/// with `{"key": "<key id>", "team": "<team id>"}`. Without them it does nothing.
///
/// What it sends leaves the tailnet, so it holds tab titles, states and random ids only: a
/// session's id, and the hash of a dialog's screen that a tap on the Lock Screen may answer.
/// Tokens and keys are never logged.
final class Pusher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "tw.zyx.push")
    private let log = Logger(subsystem: "tw.zyx.app", category: "push")
    private static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("zyx")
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
    /// A notification Apple refused: until then a finish alerts in the Live Activity instead.
    private var noticesPausedUntil: Date?
    private var loaded: Signer?

    /// The key once it is on disk; read again each tick until then, so saving it needs no restart.
    private func signer() -> Signer? {
        if loaded == nil { loaded = Signer.load() }
        return loaded
    }

    private struct Saved: Codable {
        var start: String?
        var activity: String?
        var activityAt: Date?
        var sandbox = true
        /// The phone's `order` of the last start token, and of the last activity token or `none`.
        var startOrder: Double?
        var activityOrder: Double?
        /// The app's notification token, for a finished session's notification that takes a reply.
        var device: String?
        var deviceOrder: Double?
    }

    init() {
        tokens = Self.read(Self.saved).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    /// The phone's tokens, already checked by `RemotePushTokens.valid`. True once they are on
    /// disk, so the phone hears an error and tries again when they are not.
    func register(_ sent: RemotePushTokens) -> Bool {
        queue.sync { [self] in
            // A request that was overtaken by a newer one of its kind is taken and dropped.
            if sent.device != nil, sent.older(than: tokens.deviceOrder) { return true }
            if sent.start != nil, sent.older(than: tokens.startOrder) { return true }
            if sent.activity != nil || sent.none == true, sent.older(than: tokens.activityOrder) { return true }
            if sent.start != nil, let order = sent.order { tokens.startOrder = order }
            if sent.activity != nil || sent.none == true, let order = sent.order { tokens.activityOrder = order }
            if let device = sent.device {
                if let order = sent.order { tokens.deviceOrder = order }
                // Only a new token owes nothing to the old one's failures: the app sends the same one on every return.
                if device != tokens.device { noticesPausedUntil = nil }
                tokens.device = device
            }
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
            log.notice("registered: start \(sent.start != nil), activity \(sent.activity != nil), device \(sent.device != nil), none \(sent.none == true)")
            return save()
        }
    }

    /// Called once a second with the sessions as the island names them.
    func tick(_ agents: [Agent]) {
        let sessions = agents.map(RemoteSession.init)
        let panes = Dictionary(agents.compactMap { agent in agent.pane.map { (agent.id, (pane: $0, pid: agent.pid)) } },
                               uniquingKeysWith: { first, _ in first })
        queue.async { [self] in
            guard !sending, signer() != nil else { return }
            let now = Date()
            // After a failure, Apple asks callers to wait.
            if let retryAt, now < retryAt { return }
            if let at = tokens.activityAt, now.timeIntervalSince(at) > Self.lifetime { dropActivity() }
            let running = tokens.activity != nil
            // A start is on its way and its token has not come back yet.
            // Each start that brings none back makes the next wait twice as long, up to an hour.
            if !running, let startedAt,
               now.timeIntervalSince(startedAt) < min(3600, Self.patience * pow(2, Double(unanswered))) { return }
            guard let step = feed.next(sessions, running: running, at: now, mark: { Self.mark(of: panes[$0]) }) else { return }
            // A finish says so in a notification that takes a reply; the activity then hears it quietly.
            if case .update(let state, let alert?) = step, let latest = state.latest, latest.state == .idle,
               latest.session != nil, let device = tokens.device, noticesPausedUntil.map({ now >= $0 }) ?? true,
               let body = try? APNs.finished(latest, alert: alert), body.count <= APNs.largest {
                sending = true
                send(body, to: device, priority: 10, expiration: 3600, type: "alert", topic: APNs.appTopic,
                     collapse: APNs.finishedCollapse) { [self] status, reply in
                    sending = false
                    if status == 200 {
                        log.notice("push 200: finished")
                        feed.alerted(alert, at: Date())
                        return
                    }
                    log.error("notification \(status): \(String(decoding: reply.prefix(200), as: UTF8.self), privacy: .public)")
                    // A failure for a token the phone has since replaced says nothing about the new one.
                    guard tokens.device == device else { return }
                    if status == 403 { loaded = nil; jwt = nil }
                    if APNs.dropsToken(status: status, body: reply) { tokens.device = nil; save() }
                    noticesPausedUntil = Date().addingTimeInterval(15 * 60)
                }
                return
            }
            let target: String?
            switch step {
            case .start: target = tokens.start
            case .update, .end: target = tokens.activity
            }
            guard let target, let body = try? APNs.payload(step, at: now), body.count <= APNs.largest else { return }
            sending = true
            send(body, to: target, priority: step.priority, expiration: step.expiration) { [self] status, reply in
                sending = false
                if status == 200 {
                    log.notice("push 200: \(Self.kind(step), privacy: .public)")
                    failures = 0
                    retryAt = nil
                    retryFor = nil
                    // A step to an activity the phone has since replaced says nothing about the new
                    // one, but the person heard its alert.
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
                let reason = String(decoding: reply.prefix(200), as: UTF8.self)
                log.error("push \(status): \(reason, privacy: .public)")
                if APNs.dropsToken(status: status, body: reply) {
                    if case .start = step {
                        if tokens.start == target { tokens.start = nil; save() }
                    } else if tokens.activity == target {
                        dropActivity()
                    }
                } else {
                    // A refused key is read again, so a fixed one works without a restart, and the
                    // signed token is made again: Apple refused this one.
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

    /// The mark of the screen a waiting session shows, when it is a dialog that a Yes or a No answers:
    /// a permission whose first choice is a plain one-time "Yes". Nil for a question Claude asks, or one the terminal must answer.
    private static func mark(of found: (pane: String, pid: Int32)?) -> String? {
        // The mark is the one the key route checks: of the screen as tmux captured it, with its colors.
        guard let found, Terminal.holds(pane: found.pane, pid: found.pid), let screen = Terminal.screen(of: found.pane)
        else { return nil }
        let shown = RemotePane(captured: screen, waiting: true)
        guard let dialog = RemoteDialog(screen: shown.text), !dialog.question, !dialog.needsTerminal, !dialog.ticks,
              // Exactly "Yes": a first choice such as "Yes, and switch to bypass permissions" changes more than this
              // one command, so it needs the conversation.
              dialog.choices.first?.key == .one, dialog.choices.first?.label == "Yes"
        else { return nil }
        return shown.mark
    }

    private func send(_ body: Data, to device: String, priority: Int, expiration: TimeInterval, type: String = "liveactivity",
                      topic: String = APNs.topic, collapse: String? = nil, done: @escaping @Sendable (Int, Data) -> Void) {
        guard let signer = signer(), let bearer = bearer(signer, Date()),
              let url = URL(string: "https://\(APNs.host(sandbox: tokens.sandbox))/3/device/\(device)") else {
            done(0, Data())
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("bearer \(bearer)", forHTTPHeaderField: "authorization")
        request.setValue(type, forHTTPHeaderField: "apns-push-type")
        request.setValue(topic, forHTTPHeaderField: "apns-topic")
        if let collapse { request.setValue(collapse, forHTTPHeaderField: "apns-collapse-id") }
        request.setValue(String(priority), forHTTPHeaderField: "apns-priority")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        // Apple drops a push the phone could not take in time: `APNs.Step.expiration` says how long.
        request.setValue(String(Int(Date().timeIntervalSince1970 + expiration)), forHTTPHeaderField: "apns-expiration")
        URLSession.shared.dataTask(with: request) { [queue] data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            queue.async { done(status, data ?? Data()) }
        }.resume()
    }

    @discardableResult
    private func save() -> Bool {
        guard let data = try? JSONEncoder().encode(tokens) else { return false }
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        // Written to a new file closed to everyone else, then renamed over the old one, or into
        // its place the first time.
        let temporary = Self.folder.appendingPathComponent("push.json.new")
        try? FileManager.default.removeItem(at: temporary)
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(temporary.path, Self.saved.path) == 0 else {
            log.error("could not save the push tokens")
            return false
        }
        return true
    }

    /// The files here are small: a key, its ids, and 2 tokens.
    private static let largestFile = 64 * 1024

    /// A plain file of this user's that nobody else could have written, in a folder of this
    /// user's that nobody else can change; nil for anything else. The folder is opened once
    /// and the file opened through it, without following a link at either step; both are
    /// checked through their descriptors, and the file is read through its own.
    fileprivate static func read(_ file: URL) -> Data? {
        let log = Logger(subsystem: "tw.zyx.app", category: "push")
        let folder = Darwin.open(file.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard folder >= 0 else { return nil }
        defer { close(folder) }
        guard trusted(folder, kind: S_IFDIR) else {
            log.error("refused the folder of \(file.lastPathComponent, privacy: .public): not this user's alone")
            return nil
        }
        let fd = openat(folder, file.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard trusted(fd, kind: S_IFREG), fstat(fd, &info) == 0, info.st_size <= largestFile, fchmod(fd, 0o600) == 0,
              let data = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: largestFile + 1),
              data.count <= largestFile
        else {
            log.error("refused \(file.lastPathComponent, privacy: .public): not a small plain file of this user's alone")
            return nil
        }
        return data
    }

    /// This user's, of `kind`, writable by nobody else, and with no extended ACL that could
    /// let someone in. An ACL that cannot be read counts as one.
    private static func trusted(_ fd: Int32, kind: mode_t) -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == kind, info.st_uid == getuid(), info.st_mode & 0o022 == 0
        else { return false }
        errno = 0
        if let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) {
            acl_free(UnsafeMutableRawPointer(acl))
            return false
        }
        return errno == ENOENT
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
