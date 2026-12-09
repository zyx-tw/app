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

        enum CodingKeys: String, CodingKey {
            case token = "alert", sandbox = "alertSandbox", order = "alertOrder"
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
            device = Device(token: sent.alert, sandbox: sent.sandbox, order: sent.order ?? device.order)
            say("push: registered the iPhone app")
            return save()
        }
    }

    /// Tells the iPhone app one of Kilo's messages: a notification from Kilo with the start of its words. `done`
    /// hears Apple's status and the push's `apns-id`, or 0 when nothing was sent (no key, no token, no words).
    /// The app keeps it from showing while the person is in it. A token Apple says is gone is dropped.
    func notify(_ said: String, done: (@Sendable (Int, String?) -> Void)? = nil) {
        queue.async { [self] in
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

    private func bearer(_ signer: Signer, _ now: Date) -> String? {
        // Apple wants a fresh token at least hourly and refuses a new one more than every 20 minutes.
        if let jwt, now.timeIntervalSince(jwt.made) < 40 * 60 { return jwt.text }
        guard let text = try? APNs.token(keyID: signer.keyID, teamID: signer.teamID, key: signer.key, at: now) else { return nil }
        jwt = (text, now)
        return text
    }

    /// Posts through curl: Apple speaks only HTTP/2, which Foundation on Linux does not. The signed token and the
    /// body go through a file of kilod's own, never the command line, which every user on the host can read.
    private func send(_ body: Data, to device: String, sandbox: Bool, expiration: TimeInterval,
                      done: @escaping @Sendable (Int, Data, String?) -> Void) {
        guard let signer = signer(), let bearer = bearer(signer, Date()), device.allSatisfy(\.isHexDigit) else {
            done(0, Data(), nil)
            return
        }
        let url = "https://\(APNs.host(sandbox: sandbox))/3/device/\(device)"
        let headers = [
            "authorization: bearer \(bearer)",
            "apns-push-type: alert",
            "apns-topic: \(APNs.topic)",
            "apns-priority: 10",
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
