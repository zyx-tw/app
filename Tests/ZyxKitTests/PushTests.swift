import CryptoKit
import Foundation
import Testing
@testable import ZyxKit

private func session(_ id: Int, _ name: String, working: Bool = false, waiting: Bool = false, since: Double = 0) -> RemoteSession {
    RemoteSession(id: "00000000-0000-0000-0000-00000000000\(id)", name: name, status: "",
                  working: working, waiting: waiting, since: since)
}

@Test func takesOnlyHexTokensOfAnAppleSize() {
    let token = String(repeating: "ab", count: 32)
    #expect(RemotePushTokens(start: token, sandbox: true).valid)
    #expect(RemotePushTokens(activity: token, sandbox: false).valid)
    #expect(!RemotePushTokens(sandbox: true).valid)
    #expect(RemotePushTokens(none: true, sandbox: true).valid)
    #expect(RemotePushTokens(start: token, none: true, sandbox: true).valid)
    #expect(!RemotePushTokens(activity: token, none: true, sandbox: true).valid)
    #expect(!RemotePushTokens(start: token.uppercased(), sandbox: true).valid)
    #expect(!RemotePushTokens(start: token + "a", sandbox: true).valid)
    #expect(!RemotePushTokens(start: "ab", sandbox: true).valid)
    #expect(!RemotePushTokens(start: String(repeating: "ab", count: 257), sandbox: true).valid)
    #expect(!RemotePushTokens(start: token, activity: "../\(token)", sandbox: true).valid)
}

@Test func showsWaitingSessionsFirstAndAtMostFour() {
    let sessions = [
        session(1, "idle"), session(2, "working", working: true, since: 5),
        session(3, "late", waiting: true, since: 9), session(4, "early", waiting: true, since: 1),
        session(5, "more", working: true, since: 7), session(6, String(repeating: "x", count: 99)),
    ]
    let state = RemoteActivity(sessions)
    #expect(state.rows.map(\.name) == ["early", "late", "working", "more"])
    #expect(state.waiting == 2)
    #expect(RemoteActivity([session(6, String(repeating: "x", count: 99))]).rows[0].name.count == RemoteActivity.longestName)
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

@Test func writesAStartWithItsAttributesAndAlert() throws {
    let state = RemoteActivity([session(1, "app", waiting: true, since: 3)])
    let body = try APNs.payload(.start(state, APNs.Alert(title: "app", body: "等你回覆")), at: Date(timeIntervalSince1970: 50))
    let aps = try #require((JSONSerialization.jsonObject(with: body) as? [String: Any])?["aps"] as? [String: Any])
    #expect(aps["event"] as? String == "start")
    #expect(aps["input-push-token"] as? Int == 1)
    #expect(aps["timestamp"] as? Int == 50)
    #expect(aps["attributes-type"] as? String == "SessionsAttributes")
    #expect((aps["alert"] as? [String: Any])?["sound"] as? String == "default")
    let content = try JSONSerialization.data(withJSONObject: aps["content-state"]!)
    #expect(try JSONDecoder().decode(RemoteActivity.self, from: content) == state)
}

@Test func endsWithoutAnAlertAndLeavesAtOnce() throws {
    let body = try APNs.payload(.end(RemoteActivity(rows: [], waiting: 0)), at: Date(timeIntervalSince1970: 70))
    let aps = try #require((JSONSerialization.jsonObject(with: body) as? [String: Any])?["aps"] as? [String: Any])
    #expect(aps["event"] as? String == "end")
    #expect(aps["dismissal-date"] as? Int == 70)
    #expect(aps["alert"] == nil)
}

@Test func feedStartsUpdatesAlertsAndEnds() {
    var feed = ActivityFeed()
    let t = Date(timeIntervalSince1970: 0)
    // Nothing runs: no activity.
    #expect(feed.next([session(1, "a")], running: false, at: t) == nil)
    // A session starts working: a quiet start.
    guard case .start(let state, let alert)? = feed.next([session(1, "a", working: true)], running: false, at: t) else {
        Issue.record("no start"); return
    }
    #expect(!alert.sound)
    feed.sent(.start(state, alert), at: t)
    // The same state again: nothing to say.
    #expect(feed.next([session(1, "a", working: true)], running: true, at: t) == nil)
    // It waits: an alert.
    let waits = feed.next([session(1, "a", waiting: true)], running: true, at: t)
    guard case .update(let shown, let said?)? = waits else { Issue.record("no alert"); return }
    #expect(said.body == "等你回覆" && said.sound)
    #expect(waits?.priority == 10)
    feed.sent(.update(shown, said), at: t)
    // Back to work: a quiet update at low priority.
    let quiet = feed.next([session(1, "a", working: true)], running: true, at: t)
    #expect(quiet?.priority == 5)
    feed.sent(quiet!, at: t)
    // It finishes within the gap after the last alert: a quiet update, and the alert waits.
    guard case .update(let rest, nil)? = feed.next([session(1, "a")], running: true, at: t) else { Issue.record("alerted too soon"); return }
    feed.sent(.update(rest, nil), at: t)
    // The gap is over: the alert goes out, then the activity ends once it stays idle.
    let later = t.addingTimeInterval(ActivityFeed.alertGap)
    guard case .update(_, let done?)? = feed.next([session(1, "a")], running: true, at: later) else { Issue.record("no done"); return }
    #expect(done.body == "完成了")
    var finished = RemoteActivity([session(1, "a")])
    finished.latest = RemoteActivity.Latest(name: "a", state: .idle, line: "完成了")
    #expect(feed.next([session(1, "a")], running: true, at: t.addingTimeInterval(ActivityFeed.linger - 1)) != .end(finished))
    #expect(feed.next([session(1, "a")], running: true, at: t.addingTimeInterval(ActivityFeed.linger)) == .end(finished))
}

@Test func anAlertShowsItsSessionAloneWithWhatItDid() {
    var feed = ActivityFeed()
    let t = Date(timeIntervalSince1970: 0)
    let line: (RemoteSession) -> String? = { $0.waiting ? "要部署嗎？" : "改好了 3 個檔案" }
    guard case .start(let state, let alert)? = feed.next([session(1, "a", working: true), session(2, "b", working: true)], running: false, at: t, line: line)
    else { Issue.record("no start"); return }
    #expect(state.latest == nil)
    feed.sent(.start(state, alert), at: t)
    // b finishes: the activity shows b alone, with its line, and the alert says it too.
    guard case .update(let done, let said?)? = feed.next([session(1, "a", working: true), session(2, "b")], running: true, at: t, line: line)
    else { Issue.record("no alert"); return }
    #expect(done.latest == RemoteActivity.Latest(name: "b", state: .idle, line: "改好了 3 個檔案"))
    #expect(said.title == "b" && said.body == "改好了 3 個檔案")
    feed.sent(.update(done, said), at: t)
    // b starts again: it is no longer shown alone.
    guard case .update(let again, nil)? = feed.next([session(1, "a", working: true), session(2, "b", working: true)], running: true, at: t, line: line)
    else { Issue.record("no update"); return }
    #expect(again.latest == nil)
}

@Test func aHeadlineIsTheLastWordsOrTheQuestion() {
    func record(_ content: [[String: Any]]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: ["type": "assistant", "uuid": UUID().uuidString, "message": ["content": content]])
        return String(decoding: data, as: UTF8.self)
    }
    let said = [record([["type": "text", "text": "早一點的話"]]),
                record([["type": "text", "text": "\n## **修好了**：`auth.ts` 的判斷\n\n細節"]])].joined(separator: "\n")
    #expect(Transcript.headline(jsonl: Data(said.utf8), waiting: false) == "修好了：auth.ts 的判斷")
    let asked = record([["type": "tool_use", "name": "AskUserQuestion",
                         "input": ["questions": [["question": "要開新的 VM 嗎？", "options": []]]]]])
    #expect(Transcript.headline(jsonl: Data(asked.utf8), waiting: true) == "要開新的 VM 嗎？")
    let tool = record([["type": "tool_use", "name": "Bash", "input": ["command": "rm -rf build"]]])
    #expect(Transcript.headline(jsonl: Data(tool.utf8), waiting: true) == "Bash: rm -rf build")
    #expect(Transcript.headline(jsonl: Data(tool.utf8), waiting: false) == nil)
}

@Test func aLaunchDoesNotAlertForSessionsAlreadyWaiting() {
    var feed = ActivityFeed()
    guard case .update(_, let alert)? = feed.next([session(1, "a", waiting: true)], running: true, at: Date()) else {
        Issue.record("no update"); return
    }
    #expect(alert == nil)
}

@Test func dropsATokenAppleNoLongerKnows() {
    #expect(APNs.dropsToken(status: 410, body: Data()))
    #expect(APNs.dropsToken(status: 400, body: Data(#"{"reason":"BadDeviceToken"}"#.utf8)))
    #expect(!APNs.dropsToken(status: 400, body: Data(#"{"reason":"PayloadTooLarge"}"#.utf8)))
    #expect(!APNs.dropsToken(status: 429, body: Data()))
}

@Test func anAlertAppleDidNotTakeRidesTheNextStep() {
    var feed = ActivityFeed()
    let t = Date()
    _ = feed.next([session(1, "a", working: true)], running: true, at: t)
    feed.sent(.update(RemoteActivity([session(1, "a", working: true)]), nil), at: t)
    // The alerting update fails: nothing is marked sent.
    guard case .update(_, let first?)? = feed.next([session(1, "a", waiting: true)], running: true, at: t) else {
        Issue.record("no alert"); return
    }
    guard case .update(let state, let again?)? = feed.next([session(1, "a", waiting: true)], running: true, at: t) else {
        Issue.record("alert lost"); return
    }
    #expect(first == again)
    feed.sent(.update(state, again), at: t)
    #expect(feed.next([session(1, "a", waiting: true)], running: true, at: t) == nil)
}

@Test func fourHeavyTitlesStillFitInOnePush() throws {
    let heavy = String(repeating: "👨‍👩‍👧‍👦", count: 40)
    #expect(RemoteActivity.cut(heavy).utf8.count <= RemoteActivity.heaviestName)
    let sessions = (1...4).map { session($0, heavy, waiting: true) }
    let state = RemoteActivity(sessions)
    let body = try APNs.payload(.start(state, APNs.Alert(title: RemoteActivity.cut(heavy), body: "等你回覆")), at: Date())
    #expect(body.count <= APNs.largest)
}

@Test func backsOffAfterAFailure() {
    #expect(APNs.pause(status: 403, failures: 1) == 3600)
    #expect(APNs.pause(status: 403, failures: 1, reason: "ExpiredProviderToken") == 30)
    #expect(APNs.pause(status: 403, failures: 2, reason: "ExpiredProviderToken") == 20 * 60)
    #expect(APNs.pause(status: 403, failures: 3, reason: "ExpiredProviderToken") == 2400)
    #expect(APNs.pause(status: 403, failures: 20, reason: "ExpiredProviderToken") == 3600)
    #expect(APNs.pause(status: 429, failures: 1) == 30)
    #expect(APNs.pause(status: 503, failures: 1) == 15 * 60)
    #expect(APNs.pause(status: 0, failures: 3) == 120)
    #expect(APNs.pause(status: 0, failures: 20) == 15 * 60)
}

@Test func aNewActivityHearsTheWholeState() {
    var feed = ActivityFeed()
    let t = Date()
    let sessions = [session(1, "a", working: true)]
    _ = feed.next(sessions, running: true, at: Date())
    feed.sent(.update(RemoteActivity(sessions), nil), at: t)
    #expect(feed.next(sessions, running: true, at: Date()) == nil)
    feed.forget()
    #expect(feed.next(sessions, running: true, at: Date()) == .update(RemoteActivity(sessions), nil))
}

@Test func anOldAlertDoesNotRideALaterStart() {
    var feed = ActivityFeed()
    let t = Date()
    _ = feed.next([session(1, "a", working: true)], running: false, at: t)
    // It finishes while no activity runs: nothing to show it in.
    #expect(feed.next([session(1, "a")], running: false, at: t) == nil)
    guard case .start(_, let alert)? = feed.next([session(2, "b", working: true)], running: false, at: t) else {
        Issue.record("no start"); return
    }
    #expect(!alert.sound && alert.body != "完成了")
}

@Test func aTapOpensTheConversationItNames() throws {
    let link = RemoteActivity.link(to: "Carrel & co?")
    #expect(RemoteActivity.opening(link) == .some("Carrel & co?"))
    #expect(RemoteActivity.opening(RemoteActivity.link(to: nil)) == .some(nil))
    #expect(RemoteActivity.opening(URL(string: "zyx://done?pane=%1")!) == nil)
    #expect(RemoteActivity.opening(URL(string: "https://remote/?session=a")!) == nil)
    let sessions = [session(1, "app"), session(2, "app", waiting: true), session(3, "other", working: true)]
    #expect(RemoteActivity.session(named: "app", in: sessions)?.id == sessions[1].id)
    #expect(RemoteActivity.session(named: "gone", in: sessions) == nil)
    let long = String(repeating: "x", count: 99)
    #expect(RemoteActivity.session(named: RemoteActivity.cut(long), in: [session(4, long)]) != nil)
}

@Test func anAlertForAStateTheSessionLeftIsDropped() {
    var feed = ActivityFeed()
    let t = Date()
    _ = feed.next([session(1, "a", working: true)], running: true, at: t)
    feed.sent(.update(RemoteActivity([session(1, "a", working: true)]), nil), at: t)
    // It waits, and Apple does not take the alert.
    guard case .update(_, _?)? = feed.next([session(1, "a", waiting: true)], running: true, at: t) else { Issue.record("no alert"); return }
    // Back to work before the retry: the phone already shows that state, and the waiting alert must not ride along.
    #expect(feed.next([session(1, "a", working: true)], running: true, at: t) == nil)
    // A later change goes out without it.
    guard case .update(_, let alert)? = feed.next([session(1, "a", working: true), session(2, "b", working: true)], running: true, at: t) else {
        Issue.record("no update"); return
    }
    #expect(alert == nil)
}

@Test func anEndKeepsAnAlertItDidNotCarry() {
    var feed = ActivityFeed()
    let t = Date()
    _ = feed.next([session(1, "a", working: true)], running: true, at: t)
    feed.sent(.update(RemoteActivity([session(1, "a", working: true)]), nil), at: t)
    guard case .update(_, let done?)? = feed.next([session(1, "a")], running: true, at: t) else { Issue.record("no done"); return }
    feed.sent(.end(RemoteActivity([session(1, "a")])), at: t)
    // The alert Apple never took still rides the next step while the session stays idle.
    guard case .update(_, let again?)? = feed.next([session(1, "a")], running: true, at: t) else { Issue.record("alert lost"); return }
    #expect(again == done)
}

@Test func anEndOutlivesAStaleUpdate() {
    let state = RemoteActivity([session(1, "a")])
    #expect(APNs.Step.start(state, APNs.Alert(title: "a", body: "b")).expiration < APNs.Step.update(state, nil).expiration)
    #expect(APNs.Step.end(state).expiration >= 3600)
}

@Test func aFinishNeverHidesAWaitingAlertInTheGap() {
    var feed = ActivityFeed()
    let t = Date()
    let start = [session(1, "a", working: true), session(2, "b", working: true)]
    _ = feed.next(start, running: true, at: t)
    feed.sent(.update(RemoteActivity(start), nil), at: t)
    // An alert goes out: the gap starts.
    let first = [session(1, "a", working: true), session(2, "b")]
    guard case .update(let shown, let done?)? = feed.next(first, running: true, at: t) else { Issue.record("no alert"); return }
    feed.sent(.update(shown, done), at: t)
    // Within the gap, a starts waiting, then b works and finishes again.
    let waits = [session(1, "a", waiting: true), session(2, "b")]
    if let step = feed.next(waits, running: true, at: t.addingTimeInterval(10)) { feed.sent(step, at: t.addingTimeInterval(10)) }
    let busy = [session(1, "a", waiting: true), session(2, "b", working: true)]
    if let step = feed.next(busy, running: true, at: t.addingTimeInterval(20)) { feed.sent(step, at: t.addingTimeInterval(20)) }
    if let step = feed.next(waits, running: true, at: t.addingTimeInterval(30)) { feed.sent(step, at: t.addingTimeInterval(30)) }
    // The gap is over: a's waiting alert goes, not b's finish.
    guard case .update(_, let said?)? = feed.next(waits, running: true, at: t.addingTimeInterval(60)) else { Issue.record("waiting alert lost"); return }
    #expect(said.title == "a" && said.body == "等你回覆")
}

@Test func anAlertTheReplacedActivityTookDoesNotSoundAgain() {
    var feed = ActivityFeed()
    let t = Date()
    _ = feed.next([session(1, "a", working: true)], running: true, at: t)
    feed.sent(.update(RemoteActivity([session(1, "a", working: true)]), nil), at: t)
    guard case .update(_, let said?)? = feed.next([session(1, "a", waiting: true)], running: true, at: t) else { Issue.record("no alert"); return }
    // Apple took it for the old activity; the phone has a new one meanwhile.
    feed.alerted(said, at: t)
    feed.forget()
    guard case .update(_, let again)? = feed.next([session(1, "a", waiting: true)], running: true, at: t) else { Issue.record("no update"); return }
    #expect(again == nil)
}

@Test func anOverTakenRegistrationIsDropped() {
    let token = String(repeating: "ab", count: 32)
    let older = RemotePushTokens(start: token, sandbox: true, order: 100)
    #expect(older.older(than: 200))
    #expect(!older.older(than: 100))
    #expect(!older.older(than: nil))
    #expect(!RemotePushTokens(start: token, sandbox: true).older(than: 200))
}
