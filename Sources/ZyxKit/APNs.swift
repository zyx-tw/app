#if canImport(CryptoKit)
import CryptoKit
#else
// swift-crypto: CryptoKit's API on Linux, where kilod signs its pushes.
import Crypto
#endif
import Foundation

/// Apple's push service, as kilod uses it to tell the iPhone app Kilo's messages.
public enum APNs {
    /// The iPhone app's bundle id: Kilo's messages go to it as plain notifications.
    public static let topic = "tw.zyx.app"
    /// The most a notification says of a message; the rest is in the conversation.
    public static let excerptLength = 300

    /// A message of Kilo's as the notification shows it: its words without Markdown marks, cut at
    /// `excerptLength`. Nil when no words are left.
    public static func excerpt(_ markdown: String) -> String? {
        let lines = Markdown.plain(markdown).split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
        let words = lines.joined(separator: "\n")
        guard !words.isEmpty else { return nil }
        return words.count > excerptLength ? String(words.prefix(excerptLength - 1)) + "…" : words
    }

    /// The JSON body of one of Kilo's messages: a plain notification from Kilo, with a sound, in Kilo's thread.
    public static func message(_ words: String) throws -> Data {
        let aps: [String: Any] = ["alert": ["title": "Kilo", "body": words], "sound": "default", "thread-id": "kilo"]
        return try JSONSerialization.data(withJSONObject: ["aps": aps], options: .sortedKeys)
    }

    /// The thread Kilo's phone jobs show in until the extension names their kind.
    public static let jobsThread = "kilo-jobs"

    /// The body that wakes the app's notification service extension to do Kilo's phone jobs (issue #371): a visible
    /// push, since Apple holds a background one for minutes when the app is not in front, at the passive level (no
    /// sound, no lit screen, no banner). The extension runs the jobs and replaces these words with what it did; they
    /// show as they are only when it could not.
    public static let jobs = Data(#"{"aps":{"alert":{"title":"Kilo","body":"正在手機上處理"},"interruption-level":"passive","mutable-content":1,"thread-id":"kilo-jobs"},"kilo":"jobs"}"#.utf8)

    /// The body of a silent wake: nothing to show, only `content-available`.
    public static let wake = Data(#"{"aps":{"content-available":1}}"#.utf8)

    public static func host(sandbox: Bool) -> String {
        sandbox ? "api.sandbox.push.apple.com" : "api.push.apple.com"
    }

    /// The signed token Apple asks for: ES256 over the key id, the team and the time.
    public static func token(keyID: String, teamID: String, key: P256.Signing.PrivateKey, at time: Date) throws -> String {
        let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID], options: .sortedKeys)
        let claims = try JSONSerialization.data(withJSONObject: ["iss": teamID, "iat": Int(time.timeIntervalSince1970)], options: .sortedKeys)
        let signed = header.base64URL + "." + claims.base64URL
        // JWS wants the raw r and s, 64 bytes, not DER.
        let signature = try key.signature(for: Data(signed.utf8)).rawRepresentation
        return signed + "." + signature.base64URL
    }

    /// Apple refuses a body larger than this.
    public static let largest = 4096

    /// The `reason` in Apple's error body.
    public static func reason(_ body: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["reason"] as? String
    }

    /// Apple's answers that mean the token is gone for good.
    public static func dropsToken(status: Int, body: Data) -> Bool {
        if status == 410 { return true }
        let reason = reason(body)
        return status == 400 && (reason == "BadDeviceToken" || reason == "DeviceTokenNotForTopic")
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
