#if os(Linux)
import Crypto
import Foundation
import RemoteHost
import ZyxKit

/// Tells the iPhone app each message Kilo leaves in the home conversation, and each question home waits on, through
/// Apple's push service. It needs Apple's signing key, saved once in kilod's state folder (`/var/lib/kilo`):
/// `apns.p8`, and `apns.json` with `{"key": "<key id>", "team": "<team id>"}`. Without them it does nothing.
///
/// What it sends leaves the tailnet: the start of Kilo's message, as plain words, as Telegram or LINE show a
/// message. Tokens, keys and the words are never logged.
final class Pusher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "tw.zyx.kilod.push")
    private static let folder = Headless.state
    private static let saved = folder.appendingPathComponent("push.json")

    /// Touched on `queue` only.
    private var device: Device
    private var jwt: (text: String, made: Date)?
    private var loaded: Signer?

    /// The phone's token as kept on disk. The keys are the ones kilod wrote before the Live Activity went, so the
    /// token the phone handed an older kilod still works.
    private struct Device: Codable {
        var token: String?
        var sandbox: Bool?
        var order: Double?
        var jobs: Bool?

        enum CodingKeys: String, CodingKey {
            case token = "alert", sandbox = "alertSandbox", order = "alertOrder", jobs
        }
    }

    init() {
        device = Self.read(Self.saved).flatMap { try? JSONDecoder().decode(Device.self, from: $0) } ?? Device()
    }

    /// The key once it is on disk; read again at each push until then, so saving it needs no restart.
    private func signer() -> Signer? {
        if loaded == nil { loaded = Signer.load() }
        return loaded
    }

    /// The phone's token, already checked by `RemoteDeviceToken.valid`. True once it is on disk, so the phone hears
    /// an error and tries again when it is not. One overtaken by a newer one is taken and dropped.
    func register(_ sent: RemoteDeviceToken) -> Bool {
        queue.sync { [self] in
            if sent.older(than: device.order) { return true }
            device = Device(token: sent.alert, sandbox: sent.sandbox, order: sent.order ?? device.order, jobs: sent.jobs)
            say("push: registered the iPhone app")
            return save()
        }
    }

    /// What Kilo.app on the Mac last said of the person, and the messages held back from the iPhone meanwhile.
    /// Touched on `queue` only. A restart of kilod loses both: a message held then is not sent.
    private var mac: MacPresence?
    private var held: [(words: String, at: Date)] = []
    private var review: DispatchSourceTimer?

    /// Tells the person one of Kilo's messages. `showable`: the Mac shows it too (home's words and questions, which
    /// Kilo.app follows): while the person is at the Mac it is held back from the iPhone, and goes there only if it
    /// is not seen on the Mac in time (`PushRules`). Anything else goes to the iPhone at once.
    func notify(_ said: String, showable: Bool = false, done: (@Sendable (Int, String?) -> Void)? = nil) {
        queue.async { [self] in
            if showable, PushRules.route(mac: mac, now: Date()) == .hold {
                held.append((said, Date()))
                say("push: held for the Mac, in use (\(held.count) held)")
                done?(0, nil)
                return
            }
            send(said, done: done)
        }
    }

    /// Kilo.app's report of the person at the Mac (`{"presence": …}` on the socket), every 20 seconds and on each
    /// change; nil when it says it goes (quit, sleep). What was held is looked at again at once.
    func presence(_ report: MacPresence?) {
        queue.async { [self] in
            let now = Date()
            let was = (mac?.inUse(at: now) ?? false, mac?.front ?? false)
            mac = report
            let isNow = (report?.inUse(at: now) ?? false, report?.front ?? false)
            if was != isNow { say("presence: mac \(isNow.0 ? "in use" : "not in use")\(isNow.1 ? ", home in front" : "")") }
            settle(now)
            if review == nil {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + 15, repeating: 15)
                timer.setEventHandler { [weak self] in self?.settle(Date()) }
                timer.resume()
                review = timer
            }
        }
    }

    /// Each held message seen on the Mac goes; one the Mac did not show in time goes to the iPhone. On `queue`.
    private func settle(_ now: Date) {
        guard !held.isEmpty else { return }
        var keep: [(words: String, at: Date)] = []
        for one in held {
            let waited = Int(now.timeIntervalSince(one.at))
            switch PushRules.fate(held: one.at, mac: mac, now: now) {
            case .keep: keep.append(one)
            case .seen: say("push: seen on the Mac after \(waited) s, not sent to the iPhone")
            case .phone:
                say("push: not seen on the Mac after \(waited) s, sent to the iPhone")
                send(one.words, done: nil)
            }
        }
        held = keep
    }

    /// Sends to the iPhone now. `done` hears Apple's status and the push's `apns-id`, or 0 when nothing was sent
    /// (no key, no token, no words). The app keeps it from showing while the person is in it. A token Apple says is
    /// gone is dropped. On `queue`.
    private func send(_ said: String, done: (@Sendable (Int, String?) -> Void)?) {
        do {
            guard let words = APNs.excerpt(said), signer() != nil, let target = device.token,
                  let body = try? APNs.message(words), body.count <= APNs.largest else {
                done?(0, nil)
                return
            }
            // Kept for a day for a phone that is away: a message is still worth reading then.
            send(body, to: target, sandbox: device.sandbox ?? true, expiration: 24 * 3600) { [self] status, reply, id in
                if status == 200 {
                    say("push 200: message, apns-id \(id ?? "none")")
                } else {
                    say("push \(status): message, \(APNs.reason(reply) ?? "no reason")")
                    if APNs.dropsToken(status: status, body: reply), device.token == target {
                        device = Device()
                        save()
                        say("push: dropped the iPhone app's token")
                    }
                    // A refused key is read again, so a fixed one works without a restart, and the signed token is
                    // made again: Apple refused this one.
                    if status == 403 { loaded = nil; jwt = nil }
                }
                done?(status, id)
            }
        }
    }

    /// Wakes the zyx app in the background, with nothing to show: a meal or an agenda job was queued. Apple may hold
    /// or drop such a push (it rations them, and never wakes an app the person swiped away); the app also takes the
    /// queue whenever it opens. `done` hears Apple's status, or 0 when nothing was sent.
    func wake(visible allowed: Bool = true, done: @escaping @Sendable (Int) -> Void) {
        queue.async { [self] in
            guard signer() != nil, let target = device.token else { return done(0) }
            // An app with the jobs extension gets a quiet visible push, which Apple sends at once; an older build
            // the background one. An hour: a meal waits for a phone that is away.
            let visible = allowed && device.jobs == true
            send(visible ? APNs.jobs : APNs.wake, to: target, sandbox: device.sandbox ?? true, expiration: 3600,
                 background: !visible) { status, reply, _ in
                say("push \(status): wake" + (visible ? " (extension)" : "")
                    + (status == 200 ? "" : ", \(APNs.reason(reply) ?? "no reason")"))
                done(status)
            }
        }
    }

    private func bearer(_ signer: Signer, _ now: Date) -> String? {
        // Apple wants a fresh token at least hourly and refuses a new one more than every 20 minutes.
        if let jwt, now.timeIntervalSince(jwt.made) < 40 * 60 { return jwt.text }
        guard let text = try? APNs.token(keyID: signer.keyID, teamID: signer.teamID, key: signer.key, at: now) else { return nil }
        jwt = (text, now)
        return text
    }

    /// Posts through curl: Apple speaks only HTTP/2, which Foundation on Linux does not. The signed token and the
    /// body go through a file of kilod's own, never the command line, which every user on the host can read.
    /// `background`: a silent wake, which Apple wants sent as `background` at priority 5.
    private func send(_ body: Data, to device: String, sandbox: Bool, expiration: TimeInterval, background: Bool = false,
                      done: @escaping @Sendable (Int, Data, String?) -> Void) {
        guard let signer = signer(), let bearer = bearer(signer, Date()), device.allSatisfy(\.isHexDigit) else {
            done(0, Data(), nil)
            return
        }
        let url = "https://\(APNs.host(sandbox: sandbox))/3/device/\(device)"
        let headers = [
            "authorization: bearer \(bearer)",
            "apns-push-type: \(background ? "background" : "alert")",
            "apns-topic: \(APNs.topic)",
            "apns-priority: \(background ? 5 : 10)",
            "content-type: application/json",
            // Apple drops a push the phone could not take in time.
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
        guard let data = try? JSONEncoder().encode(device) else { return false }
        let temporary = Self.folder.appendingPathComponent("push.json.new")
        try? FileManager.default.removeItem(at: temporary)
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(temporary.path, Self.saved.path) == 0 else {
            say("push: could not save the token")
            return false
        }
        return true
    }

    /// The files here are small: a key, its ids, and a token.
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
