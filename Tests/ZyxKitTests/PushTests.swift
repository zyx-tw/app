#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import Testing
@testable import ZyxKit

@Test func takesOnlyHexTokensOfAnAppleSize() {
    let token = String(repeating: "cd", count: 32)
    #expect(RemoteDeviceToken(alert: token, sandbox: true).valid)
    #expect(!RemoteDeviceToken(alert: "xyz", sandbox: true).valid)
    #expect(!RemoteDeviceToken(alert: token.uppercased(), sandbox: true).valid)
    #expect(!RemoteDeviceToken(alert: token + "a", sandbox: true).valid)
    #expect(!RemoteDeviceToken(alert: "ab", sandbox: true).valid)
    #expect(!RemoteDeviceToken(alert: String(repeating: "ab", count: 257), sandbox: true).valid)
    #expect(!RemoteDeviceToken(alert: "../" + token, sandbox: true).valid)
}

@Test func readsTheTokenAsThePhoneSendsIt() throws {
    let token = String(repeating: "cd", count: 32)
    let sent = Data(#"{"alert":"\#(token)","sandbox":true,"order":5}"#.utf8)
    #expect(try JSONDecoder().decode(RemoteDeviceToken.self, from: sent) == RemoteDeviceToken(alert: token, sandbox: true, order: 5))
}

@Test func anOverTakenRegistrationIsDropped() {
    let token = String(repeating: "ab", count: 32)
    let older = RemoteDeviceToken(alert: token, sandbox: true, order: 100)
    #expect(older.older(than: 200))
    #expect(!older.older(than: 100))
    #expect(!older.older(than: nil))
    #expect(!RemoteDeviceToken(alert: token, sandbox: true).older(than: 200))
}

@Test func signsAsAppleAsks() throws {
    let key = P256.Signing.PrivateKey()
    let jwt = try APNs.token(keyID: "KEY123", teamID: "TEAM45", key: key, at: Date(timeIntervalSince1970: 1_000))
    let parts = jwt.split(separator: ".").map(String.init)
    #expect(parts.count == 3)
    #expect(!jwt.contains("=") && !jwt.contains("+") && !jwt.contains("/"))
    func decode(_ text: String) -> Data {
        var plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while plain.count % 4 != 0 { plain += "=" }
        return Data(base64Encoded: plain)!
    }
    let header = try JSONSerialization.jsonObject(with: decode(parts[0])) as! [String: Any]
    let claims = try JSONSerialization.jsonObject(with: decode(parts[1])) as! [String: Any]
    #expect(header["alg"] as? String == "ES256" && header["kid"] as? String == "KEY123")
    #expect(claims["iss"] as? String == "TEAM45" && claims["iat"] as? Int == 1_000)
    let signature = decode(parts[2])
    #expect(signature.count == 64)
    let raw = try P256.Signing.ECDSASignature(rawRepresentation: signature)
    #expect(key.publicKey.isValidSignature(raw, for: Data((parts[0] + "." + parts[1]).utf8)))
}

@Test func dropsATokenAppleNoLongerKnows() {
    #expect(APNs.dropsToken(status: 410, body: Data()))
    #expect(APNs.dropsToken(status: 400, body: Data(#"{"reason":"BadDeviceToken"}"#.utf8)))
    #expect(!APNs.dropsToken(status: 400, body: Data(#"{"reason":"PayloadTooLarge"}"#.utf8)))
    #expect(!APNs.dropsToken(status: 429, body: Data()))
}

@Test func aLockScreenAnswerNeedsTheDialogStillUp() {
    // Escape from the Lock Screen must not stop a session that went back to work.
    #expect(!RemotePress(key: .escape, seen: "f00d", dialog: true).fits(waiting: false))
    #expect(RemotePress(key: .escape, seen: "f00d", dialog: true).fits(waiting: true))
    #expect(!RemotePress(key: .one, seen: nil, dialog: true).fits(waiting: true))
    // In the app, Escape still interrupts work, and a digit still needs a dialog.
    #expect(RemotePress(key: .escape).fits(waiting: false))
    #expect(!RemotePress(key: .one, seen: "f00d").fits(waiting: false))
}

@Test func aMessageNotifiesInPlainWords() throws {
    let said = """
    ## 好了
    **PR #12** 已合併，看 [這裡](https://example.com) 跟 `kilod` 的 log。

    - 第 1 項
    - snake_case 留著

    ```
    swift test
    ```
    """
    #expect(APNs.excerpt(said) == "好了\nPR #12 已合併，看 這裡 跟 kilod 的 log。\n• 第 1 項\n• snake_case 留著\nswift test")
    #expect(APNs.excerpt("*斜體* 與 _底線_ 與 ~~刪掉~~") == "斜體 與 底線 與 刪掉")
    #expect(APNs.excerpt("  \n---\n") == nil)
    let long = APNs.excerpt(String(repeating: "字", count: 500))!
    #expect(long.count == APNs.excerptLength && long.hasSuffix("…"))
    let body = try JSONSerialization.jsonObject(with: APNs.message("嗨")) as! [String: Any]
    let aps = body["aps"] as! [String: Any]
    #expect((aps["alert"] as! [String: String]) == ["title": "Kilo", "body": "嗨"])
    #expect(aps["sound"] as? String == "default")
}
