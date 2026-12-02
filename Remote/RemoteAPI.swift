import Foundation
import Network

/// The Mac's remote: the Claude Code sessions there, reached over the tailnet.
enum RemoteAPI {
    /// The Mac's tailnet address and its token, written into the build by `dev.sh`.
    private static let host = Bundle.main.object(forInfoDictionaryKey: "RemoteHost") as? String ?? ""
    private static let token = Bundle.main.object(forInfoDictionaryKey: "RemoteToken") as? String ?? ""

    /// `-remoteSample YES` in a debug build shows made-up sessions, for the simulator: it cannot reach the tailnet.
    #if DEBUG
    static let sample = UserDefaults.standard.bool(forKey: "remoteSample")
    #else
    static let sample = false
    #endif

    /// Whether this build knows a Mac to talk to.
    static var configured: Bool { sample || (!host.isEmpty && !token.isEmpty) }

    static func sessions() async throws -> [RemoteSession] {
        if sample { return Sample.sessions }
        return try await call("GET", "sessions")
    }

    /// The slash commands the Mac's Claude Code offers.
    static func commands() async throws -> [RemoteCommand] {
        if sample { return Sample.commands }
        return try await call("GET", "commands")
    }

    /// The models the Mac's Claude Code offers, and the account's usage limits.
    static func account() async throws -> RemoteAccount {
        if sample { return Sample.account }
        return try await call("GET", "account")
    }

    static func history(_ session: String) async throws -> RemoteHistory {
        if sample { return RemoteHistory(messages: Sample.messages, model: "claude-fable-5-2", context: 182_400, session: Sample.sessions.first { $0.id == session } ?? Sample.sessions[1]) }
        return try await call("GET", "sessions/\(session)/messages")
    }

    static func send(_ text: String, files: [String] = [], to session: String) async throws {
        if sample { return }
        let body = RemoteSend(text: text, files: files.isEmpty ? nil : files)
        let _: Empty = try await call("POST", "sessions/\(session)/messages", body: body)
    }

    /// Hands the Mac a file for the next message and returns the name it gave it.
    static func upload(_ data: Data, type: String, to session: String) async throws -> String {
        if sample { return "sample" }
        let (status, answer) = try await exchangeWhenReachable(request("POST", "sessions/\(session)/files", payload: data, type: type))
        guard status == 200 else { throw Failure() }
        return try JSONDecoder().decode(RemoteFile.self, from: answer).name
    }

    /// What the session's terminal shows.
    static func screen(_ session: String) async throws -> RemotePane {
        if sample {
            let ask = UserDefaults.standard.string(forKey: "remoteSampleAsk")
            return RemotePane(text: ask == "multi" ? Sample.multi : ask == "YES" ? Sample.ask : Sample.screen, waiting: true)
        }
        return try await call("GET", "sessions/\(session)/screen")
    }

    static func press(_ key: RemoteKey, seen: String, in session: String) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "sessions/\(session)/keys", body: RemotePress(key: key, seen: seen))
    }


    /// The picture a row shows.
    static func image(_ row: String, in session: String) async throws -> Data {
        if sample { throw Failure() }
        let (status, data) = try await exchange(request("GET", "sessions/\(session)/images/\(row)", payload: nil))
        guard status == 200 else { throw Failure() }
        return data
    }

    /// Hands the Mac the tokens it needs to keep the Live Activity in step.
    static func register(_ tokens: RemotePushTokens) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "push", body: tokens)
    }

    static func create() async throws {
        if sample { return }
        let _: Empty = try await call("POST", "sessions")
    }

    private struct Empty: Codable {}
    struct Failure: Error {
        /// The session waits on a dialog that only the Mac can answer for now.
        var waiting = false
        /// The Mac never answered the connection, so the request was not sent.
        var unreachable = false
        /// Only part of a message reached the session's input, with no Return: sending it again
        /// would type that part twice. It says which part.
        var partial: RemotePartial?
    }

    /// While the Mac restarts or the tailnet comes back, a request waits and goes once it can:
    /// one that never left is safe to send again. About 20 seconds in all.
    private static func exchangeWhenReachable(_ request: Data) async throws -> (Int, Data) {
        for attempt in 0..<6 {
            do {
                return try await exchange(request)
            } catch let error as Failure where error.unreachable && attempt < 5 {
                try await Task.sleep(for: .seconds(min(8, 1 << attempt)))
            }
        }
        throw Failure(unreachable: true)
    }

    private static func call<Answer: Decodable>(_ method: String, _ path: String) async throws -> Answer {
        try await call(method, path, body: Optional<Empty>.none)
    }

    private static func call<Answer: Decodable, Body: Encodable>(_ method: String, _ path: String, body: Body?) async throws -> Answer {
        let (status, data) = try await exchangeWhenReachable(request(method, path, payload: try body.map { try JSONEncoder().encode($0) }))
        #if DEBUG
        print("remote: \(method) /\(path) \(status), \(data.count) bytes")
        #endif
        guard status == 200 else {
            let partial = status == 409 ? (try? JSONDecoder().decode(RemotePartial.self, from: data)) : nil
            throw Failure(waiting: status == 409 && partial == nil, partial: partial)
        }
        return try JSONDecoder().decode(Answer.self, from: data)
    }

    private static func request(_ method: String, _ path: String, payload: Data?, type: String = "application/json") -> Data {
        var head = "\(method) /\(path) HTTP/1.1\r\nHost: \(host)\r\nAuthorization: Bearer \(token)\r\nConnection: close\r\n"
        if payload != nil { head += "Content-Type: \(type)\r\n" }
        head += "Content-Length: \(payload?.count ?? 0)\r\n\r\n"
        return Data(head.utf8) + (payload ?? Data())
    }

    /// Sends one request and reads the answer until the Mac closes: the status and the body.
    /// A plain TCP connection, because the tailnet already encrypts it and URLSession refuses HTTP to an address.
    private static func exchange(_ request: Data) async throws -> (Int, Data) {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: 9878, using: .tcp)
        let once = Once()
        let reached = Once()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Int, Data), Error>) in
                let finish: @Sendable (Result<(Int, Data), Error>) -> Void = { result in
                    guard once.first() else { return }
                    connection.cancel()
                    continuation.resume(with: result)
                }
                let queue = DispatchQueue(label: "tw.zyx.remote.client")
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        _ = reached.first()
                        connection.send(content: request, completion: .contentProcessed { error in
                            if error != nil { return finish(.failure(Failure())) }
                            read(connection, so: Data(), finish)
                        })
                    case .failed(let error), .waiting(let error):
                        #if DEBUG
                        print("remote: no connection: \(error)")
                        #endif
                        finish(.failure(Failure(unreachable: reached.first())))
                    default: break
                    }
                }
                queue.asyncAfter(deadline: .now() + 30) { finish(.failure(Failure(unreachable: reached.first()))) }
                connection.start(queue: queue)
            }
        } onCancel: {
            connection.cancel()
        }
    }

    private static func read(_ connection: NWConnection, so far: Data, _ finish: @escaping @Sendable (Result<(Int, Data), Error>) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, error in
            let all = far + (data ?? Data())
            guard done || error != nil else { return read(connection, so: all, finish) }
            // "HTTP/1.1 200 OK", headers, a blank line, the body.
            guard let split = all.range(of: Data("\r\n\r\n".utf8)),
                  let status = String(decoding: all[..<split.lowerBound], as: UTF8.self).split(separator: " ").dropFirst().first.flatMap({ Int($0) })
            else { return finish(.failure(Failure())) }
            finish(.success((status, Data(all[split.upperBound...]))))
        }
    }

    /// Lets the first of several endings win.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func first() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if used { return false }
            used = true
            return true
        }
    }
}

/// Made-up sessions and one conversation, for previews and the simulator.
enum Sample {
    static let sessions = [
        RemoteSession(id: "1", name: "旅行 iOS App 地圖頁面", status: "Needs you", working: false, waiting: true, since: 0),
        RemoteSession(id: "2", name: "zyx app 基於 tmux 的遠端控制", status: "Working", working: true, waiting: false, since: 0),
        RemoteSession(id: "3", name: "Carrel", status: "Idle", working: false, waiting: false, since: 0),
    ]
    /// A question with boxes to tick, one ticked, as the pane shows it (`-remoteSampleAsk multi`).
    static let multi = #"""
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
←  ☒ 水果  ✔ Submit  →

你喜歡哪些水果？

❯ 1. [ ] 蘋果
         紅的，脆的
  2. [✔] 香蕉
         黃的，軟的
  3. [ ] 櫻桃
         小顆，有籽
  4. [ ] Type something
     Submit
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
  5. Chat about this

Enter to select · ↑/↓ to navigate · Esc to cancel
"""#

    /// A question Claude asks, as the pane shows it (`-remoteSampleAsk YES`).
    static let ask = #"""
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
 ☐ 遠端測試

測試：請用手機的遠端打開這個 session，等 15 秒再回答。手機上看得到這題的選項嗎？

❯ 1. 看得到選項
     手機對話裡有這題和可以點的選項。
  2. 有題目沒選項
     看得到問題，但沒有可以點的選項。
  3. 什麼都沒有
     手機對話裡完全沒出現這題。
  4. Type something.
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
  5. Chat about this

Enter to select · ↑/↓ to navigate · Esc to cancel
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────── App ─
"""#

    static let screen = #"""


    ────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
     Bash command
     Tip: auto mode handles these prompts for you — choose "switch to auto mode" below
     Delete nothing.txt in the test folder if it exists
    ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
     rm -f /tmp/zyx-dialog-test/nothing.txt
    ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
     Do you want to proceed?
     ❯ 1. Yes
       2. Yes, and always allow access to /tmp/zyx-dialog-test from this project
       3. Yes, and switch to auto mode · auto mode handles these prompts for you
       4. No

     Esc to cancel · Tab to amend
    """#
    static let account = RemoteAccount(
        models: [
            RemoteModel(value: "default", name: "Default (recommended)", about: "Opus 5.5, best for everyday, complex tasks", resolved: "claude-opus-5-5"),
            RemoteModel(value: "opus", name: "Opus 5.5", about: "For complex work and everyday tasks", resolved: "claude-opus-5-5"),
            RemoteModel(value: "fable", name: "Fable 5.2", about: "For your toughest challenges", resolved: "claude-fable-5-2"),
            RemoteModel(value: "sonnet", name: "Sonnet 5.5", about: "Most efficient for simpler tasks", resolved: "claude-sonnet-5-5"),
            RemoteModel(value: "haiku", name: "Haiku 5.5", about: "Fastest for quick answers", resolved: "claude-haiku-5-5"),
        ],
        limits: [
            RemoteLimit(group: "session", model: nil, percent: 18, resets: Date().addingTimeInterval(2 * 3600 + 900)),
            RemoteLimit(group: "weekly", model: nil, percent: 63, resets: Date().addingTimeInterval(2 * 86400)),
            RemoteLimit(group: "weekly", model: "Fable", percent: 29, resets: Date().addingTimeInterval(2 * 86400)),
        ])

    static let commands = [
        RemoteCommand(name: "model", about: ""), RemoteCommand(name: "effort", about: ""),
        RemoteCommand(name: "zyx:video", about: "House rules for any video Loki makes"),
        RemoteCommand(name: "zyx:simple-first", about: "Keep a product as clean as the Linear site"),
    ]
    static let messages = [
        RemoteMessage(id: "1", role: .user, text: "手機除了旅行，再加一個遠端"),
        RemoteMessage(id: "2", role: .tool, text: "Bash: List the running sessions"),
        RemoteMessage(id: "3", role: .tool, text: "Edit: iOS/ZyxApp.swift"),
        RemoteMessage(id: "0", role: .note, text: "compact"),
        RemoteMessage(id: "4", role: .assistant, text: "已加上 **遠端**：列出這台 Mac 的 session。\n\n- **列表**：每個 session 一列。\n  - 狀態寫在名稱下方。\n- **聊天**：看記錄、送訊息。\n\n1. 跑 `iOS/dev.sh`\n2. 看 [PR #42](https://github.com/zyx-tw/app/pull/42)\n\n```\nswift test\n```\n\n| check | 結果 |\n|---|---|\n| alint | pass |"),
        RemoteMessage(id: "4.1", role: .assistant, text: "", image: true),
        RemoteMessage(id: "5", role: .user, text: "好，再幫我開一個新的"),
        RemoteMessage(id: "6", role: .assistant, text: "新 session 已開在 tmux 的新 tab。"),
    ]
}
