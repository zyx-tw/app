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

    /// A PKCE verifier and its S256 challenge.
    static func pkce() -> (verifier: String, challenge: String) {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let verifier = base64url(Data(bytes))
        return (verifier, base64url(Data(SHA256.hash(data: Data(verifier.utf8)))))
    }

    /// The page the sign-in sheet opens.
    static func linkURL(challenge: String) -> URL {
        var url = URLComponents(url: base.appending(path: "app/link"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "challenge", value: challenge)]
        return url.url!
    }

    struct Failure: Error { let message: String }

    /// Trades the code the sheet came back with for the app token, and keeps it.
    static func finish(callback: URL, verifier: String) async throws {
        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value
        else { throw Failure(message: "沒有拿到登入碼") }
        var request = URLRequest(url: base.appending(path: "api/app/token"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["code": code, "verifier": verifier])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(message: "登入失敗，請再試一次") }
        save(try JSONDecoder().decode(Saved.self, from: data))
    }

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

    private static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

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
