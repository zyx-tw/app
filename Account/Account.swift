import CryptoKit
import Foundation
import Security

/// The person's trip.zyx.tw sign-in. The app and its share extension read it from one keychain group.
enum Account {
    static let base = URL(string: "https://trip.zyx.tw")!
    /// "<team>.tw.zyx.shared", from Info.plist at build time.
    private static let group = Bundle.main.object(forInfoDictionaryKey: "KeychainGroup") as? String ?? ""
    private static let service = "trip.zyx.tw"

    private struct Saved: Codable {
        let token: String
        /// Milliseconds since 1970, as trip.zyx.tw sends it.
        let expires_at: Double
    }

    /// The app token while the sign-in lasts.
    static var token: String? {
        guard let saved = load(), Date().timeIntervalSince1970 * 1000 < saved.expires_at else { return nil }
        return saved.token
    }

    // MARK: Signing in

    struct Failure: Error { let message: String }

    /// A nonce from trip.zyx.tw for one Sign in with Apple, and the SHA-256 (hex) that goes to Apple.
    static func appleNonce() async throws -> (nonce: String, hashed: String) {
        var request = URLRequest(url: base.appending(path: "api/app/apple"))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(message: "連不上 trip.zyx.tw") }
        let nonce = try JSONDecoder().decode([String: String].self, from: data)["nonce"] ?? ""
        let hashed = SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
        return (nonce, hashed)
    }

    /// Trades Apple's identity token and the nonce behind it for the app token, and keeps it.
    /// The name counts only the first time, when trip.zyx.tw makes the person.
    static func finishApple(identityToken: String, nonce: String, name: String) async throws {
        var request = URLRequest(url: base.appending(path: "api/app/apple"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["identity_token": identityToken, "nonce": nonce, "name": name])
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: save(try JSONDecoder().decode(Saved.self, from: data))
        case 403: throw Failure(message: "trip 目前不開放新帳號")
        default: throw Failure(message: "登入失敗，請再試一次")
        }
    }

    /// Deletes the person's account on trip.zyx.tw and forgets the sign-in here.
    static func deleteAccount() async throws {
        guard let token else { throw Failure(message: "請先登入") }
        var request = URLRequest(url: base.appending(path: "api/app/account"))
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 204 else { throw Failure(message: "刪除失敗，請再試一次") }
        clear()
    }

    static func signOut() async {
        if let token {
            var request = URLRequest(url: base.appending(path: "api/app/token"))
            request.httpMethod = "DELETE"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            _ = try? await URLSession.shared.data(for: request)
        }
        clear()
    }

    /// trip.zyx.tw no longer takes the saved sign-in (it ran out or was ended elsewhere): forget it, and
    /// tell the app, which asks the person to sign in again.
    static func refused() {
        guard load() != nil else { return }
        clear()
        NotificationCenter.default.post(name: signedOut, object: nil)
    }

    static let signedOut = Notification.Name("tw.zyx.trip.signedOut")

    // MARK: Keychain

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccessGroup as String: group]
    }

    private static func load() -> Saved? {
        var q = query
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: data)
    }

    private static func save(_ saved: Saved) {
        clear()
        var q = query
        q[kSecValueData as String] = try? JSONEncoder().encode(saved)
        // The share extension runs while the phone is unlocked; nothing needs it before the first unlock.
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    private static func clear() {
        SecItemDelete(query as CFDictionary)
    }
}
