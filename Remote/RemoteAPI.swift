import Foundation
import SwiftUI
import UIKit

/// A machine whose Claude Code sessions the phone reaches over the tailnet: the MacBook, or kilo, the VM that runs
/// them all day. Each runs the same remote, with its own token.
struct RemoteMachine: Hashable, Identifiable, Sendable {
    let name: String
    let host: String
    let token: String
    var id: String { name }

    /// The machines `dev.sh` wrote into the build; one with no address or token is left out.
    static let all: [RemoteMachine] = {
        #if DEBUG
        if RemoteAPI.sample {
            return [RemoteMachine(name: "kilo", host: "", token: "")]
        }
        #endif
        let rows = Bundle.main.object(forInfoDictionaryKey: "RemoteMachines") as? [[String: Any]] ?? []
        return rows.compactMap { row in
            guard let name = row["Name"] as? String, let host = row["Host"] as? String, let token = row["Token"] as? String,
                  !host.isEmpty, !token.isEmpty, !host.hasPrefix("$(") else { return nil }
            return RemoteMachine(name: name, host: host, token: token)
        }
    }()
}

extension EnvironmentValues {
    /// The machine the conversation on screen runs on, for the views inside it.
    @Entry var remote = RemoteAPI(machine: RemoteMachine(name: "", host: "", token: ""))
}

/// One machine's remote: its Claude Code sessions, reached over the tailnet.
struct RemoteAPI: Hashable, Sendable {
    let machine: RemoteMachine

    /// `-remoteSample YES` in a debug build shows made-up sessions, for the simulator: it cannot reach the tailnet.
    #if DEBUG
    static let sample = UserDefaults.standard.bool(forKey: "remoteSample")
    #else
    static let sample = false
    #endif

    /// Whether this build knows a machine to talk to.
    static var configured: Bool { sample || !RemoteMachine.all.isEmpty }

    /// The machine that sends the pushes: kilo, the first the build knows.
    static var pusher: RemoteAPI? { RemoteMachine.all.first.map(RemoteAPI.init) }

    private var sample: Bool { Self.sample }
    private var host: String { machine.host }
    private var token: String { machine.token }

    func sessions() async throws -> [RemoteSession] {
        if sample { return Sample.sessions }
        // One quick try: the list asks again every 3 seconds, and a machine asleep must not hold it up.
        let (status, data) = try await exchange(request("GET", "sessions", payload: nil), timeout: 5)
        guard status == 200 else { throw Failure() }
        return try JSONDecoder().decode([RemoteSession].self, from: data)
    }

    /// The home conversation: the one the zyx app opens. kilod decides which it is, and starts one when there is none.
    func home() async throws -> RemoteSession {
        if sample { return Sample.sessions[1] }
        let (status, data) = try await exchange(request("GET", "home", payload: nil), timeout: 5)
        guard status == 200 else { throw Failure() }
        return try JSONDecoder().decode(RemoteSession.self, from: data)
    }

    /// The task list: each open task with its state and tab, and the ones closed today.
    func board() async throws -> RemoteBoard {
        if sample { return Sample.board }
        let (status, data) = try await exchange(request("GET", "board", payload: nil), timeout: 5)
        guard status == 200 else { throw Failure() }
        return try JSONDecoder().decode(RemoteBoard.self, from: data)
    }

    /// The last 7 days for the Life page, made on kilo by `kilo-life`.
    func life() async throws -> LifeSummary {
        if sample { return .sample() }
        let (status, data) = try await exchange(request("GET", "life", payload: nil), timeout: 10)
        guard status == 200 else { throw Failure() }
        return try JSONDecoder().decode(LifeSummary.self, from: data)
    }

    /// The slash commands the Mac's Claude Code offers.
    func commands() async throws -> [RemoteCommand] {
        if sample { return Sample.commands }
        return try await call("GET", "commands")
    }

    /// The models the Mac's Claude Code offers, and the account's usage limits.
    func account() async throws -> RemoteAccount {
        if sample { return Sample.account }
        return try await call("GET", "account")
    }

    /// What a session runs with: its model, effort, MCP servers and plugins.
    func controls(_ session: String) async throws -> RemoteControls {
        if sample { return Sample.controls(signedIn: Sample.signedIn) }
        return try await call("GET", "sessions/\(session)/controls")
    }

    /// Makes one change to what a session runs with; a sign-in answers with the page to open.
    func change(_ change: RemoteChange, in session: String) async throws -> RemoteChanged {
        if sample { return Sample.changed(change) }
        return try await call("POST", "sessions/\(session)/controls", body: change)
    }

    /// Stops one of the session's background tasks.
    func stop(task: String, in session: String) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "sessions/\(session)/tasks/\(task)/stop")
    }

    /// The latest messages, or with `before` those before that point in the transcript.
    func history(_ session: String, before: Int? = nil) async throws -> RemoteHistory {
        if sample {
            if before != nil {
                // `-remoteSampleLate`: older pages come slowly too, as 4 MB reads of the transcript do.
                if UserDefaults.standard.double(forKey: "remoteSampleLate") > 0 { try await Task.sleep(for: .seconds(4)) }
                return RemoteHistory(messages: Sample.older, start: 0)
            }
            var shown = Sample.sessions.first { $0.id == session } ?? Sample.sessions[1]
            // After a send, the session works through the sample's turn and then rests.
            if let last = Sample.sent.last {
                let working = Date().timeIntervalSince(last.at) < Sample.turn.last!.after
                shown = RemoteSession(id: shown.id, name: shown.name, status: working ? "Working" : "Idle", working: working,
                                      waiting: false, since: 0)
            }
            // `-remoteSampleForm single|multi|text` waits on a form until it is answered.
            if Sample.form != nil {
                shown = RemoteSession(id: shown.id, name: shown.name, status: "Waiting", working: false,
                                      waiting: Sample.answered.isEmpty, since: 0)
            }
            let work = session == "3" ? Sample.work : []
            // The work tab is mid-turn, its last step running.
            if session == "3" { shown = RemoteSession(id: shown.id, name: shown.name, status: "Working", working: true, waiting: false, since: 0) }
            // `-remoteSampleParagraphs YES` shows only messages of several paragraphs and blocks (`ParagraphSample`).
            let paragraphs = UserDefaults.standard.bool(forKey: "remoteSampleParagraphs")
            var messages = paragraphs ? Sample.paragraphs : Sample.messages + Sample.switched + work + Sample.late() + Sample.said() + Sample.answer()
            // `-remoteSampleTable YES` ends it with a table wider than its bubble, which scrolls sideways (issue #445).
            if UserDefaults.standard.bool(forKey: "remoteSampleTable") { messages.append(Sample.wideTable) }
            // `-remoteSampleEmptyAfter <seconds>`: from that long after launch the latest page holds nothing, as
            // kilod's does when it could not read the transcript (issue #428); `-remoteSampleEmpty YES` from the
            // start. Either has no older pages, so no read of them joins what is shown.
            let emptyAfter = UserDefaults.standard.double(forKey: "remoteSampleEmptyAfter")
            let emptyNow = UserDefaults.standard.bool(forKey: "remoteSampleEmpty")
            if emptyNow || emptyAfter > 0 && Date().timeIntervalSince(Sample.launched) >= emptyAfter { messages = [] }
            var history = RemoteHistory(messages: Reaction.apply(messages), model: "claude-fable-5-2", context: 182_400,
                                        session: shown, start: emptyNow || emptyAfter > 0 ? 0 : 100)
            history.controls = true
            // `-remoteSampleTasks YES` shows work running in the background, for a screenshot of it.
            if UserDefaults.standard.bool(forKey: "remoteSampleTasks") {
                history.tasks = [RemoteTask(id: "b8x2k1", kind: "local_bash", description: "ci-wait zyx-tw/carrel 1270"),
                                 RemoteTask(id: "a5f0c3", kind: "local_agent", description: "Survey Claude Code background work")]
            }
            return history
        }
        return try await call("GET", "sessions/\(session)/messages" + (before.map { "?before=\($0)" } ?? ""))
    }

    /// The latest messages with their fingerprint, or nil when they are still the ones fingerprinted `seen`:
    /// the host then sends no body, and nothing is decoded again.
    func latest(_ session: String, unless seen: String?) async throws -> (history: RemoteHistory, fingerprint: String)? {
        if sample {
            // `-remoteSampleLate`: a read made while the app was away waits for the words, as one does while the
            // tailnet comes back.
            let after = UserDefaults.standard.double(forKey: "remoteSampleLate")
            let waited = Date().timeIntervalSince(Sample.launched)
            if after > 0, waited > 10, waited < after { try await Task.sleep(for: .seconds(after - waited)) }
            return (try await history(session), "")
        }
        let extra = seen.map { "If-None-Match: \($0)\r\n" } ?? ""
        let (status, data) = try await exchangeWhenReachable(request("GET", "sessions/\(session)/messages", payload: nil, extra: extra))
        if status == 304 { return nil }
        guard status == 200 else { throw Failure() }
        return (try JSONDecoder().decode(RemoteHistory.self, from: data), Fingerprint.of(data))
    }

    /// `quote` names the earlier message this one answers: kilod puts it before the words (`Quote.wrap`).
    func send(_ text: String, files: [String] = [], id: String? = nil, quote: Quote? = nil, to session: String) async throws {
        if sample {
            // `-remoteSampleFailSend YES` fails the first send, to see the retry.
            if UserDefaults.standard.bool(forKey: "remoteSampleFailSend"), !Sample.failedOnce {
                Sample.failedOnce = true
                throw Failure()
            }
            // The sample answers each message with a short turn, so a send can be seen to land at the end.
            // Kept as kilod writes it, quote and all, and read back as kilod reads it.
            Sample.sent.append((Quote.wrap(text, quote), Date(), id ?? UUID().uuidString.lowercased()))
            Sample.photos.append(files.count)
            return
        }
        let body = RemoteSend(text: text, files: files.isEmpty ? nil : files, id: id, quote: quote)
        let _: Empty = try await call("POST", "sessions/\(session)/messages", body: body)
    }

    /// Hands the Mac a file for the next message and returns the name it gave it.
    func upload(_ data: Data, type: String, to session: String) async throws -> String {
        if sample { return "sample" }
        let (status, answer) = try await exchangeWhenReachable(request("POST", "sessions/\(session)/files", payload: data, type: type))
        guard status == 200 else { throw Failure() }
        return try JSONDecoder().decode(RemoteFile.self, from: answer).name
    }

    /// What the session's terminal shows.
    func screen(_ session: String) async throws -> RemotePane {
        if sample {
            if let form = Sample.form {
                var pane = RemotePane(text: form.questions.map(\.question).joined(separator: "\n"), waiting: Sample.answered.isEmpty)
                pane.form = form
                return pane
            }
            let ask = UserDefaults.standard.string(forKey: "remoteSampleAsk")
            return RemotePane(text: ask == "multi" ? Sample.multi : ask == "resume" ? Sample.resume : ask == "YES" ? Sample.ask : Sample.screen, waiting: true)
        }
        return try await call("GET", "sessions/\(session)/screen")
    }

    func answer(_ answers: [String], seen: String, in session: String) async throws {
        if sample {
            // The sample's form is answered: it goes, and the answer is one line on Kilo's side.
            Sample.answered.append(Sample.form?.fields == nil ? answers : answers.map { _ in "kept" })
            return
        }
        let _: Empty = try await call("POST", "sessions/\(session)/answer", body: RemoteAnswer(seen: seen, answers: answers))
    }

    func press(_ key: RemoteKey, seen: String, in session: String, dialog: Bool? = nil) async throws {
        if sample { if key == .escape { Sample.answered.append([]) }; return }
        let _: Empty = try await call("POST", "sessions/\(session)/keys", body: RemotePress(key: key, seen: seen, dialog: dialog))
    }


    /// The picture a row shows.
    func image(_ row: String, in session: String) async throws -> Data {
        if sample { return Sample.picture(row) }
        let (status, data) = try await exchange(request("GET", "sessions/\(session)/images/\(row)", payload: nil))
        guard status == 200 else { throw Failure() }
        return data
    }

    /// Kilo's avatar in use; nil manifest is the default look.
    func avatar() async throws -> RemoteAvatar {
        if sample {
            // A face from a photo with `-remoteSampleAvatar YES`, else the default look.
            guard UserDefaults.standard.bool(forKey: "remoteSampleAvatar") else { return RemoteAvatar(id: nil, manifest: nil) }
            let file = UserDefaults.standard.string(forKey: "remoteSampleAvatarFile") != nil
            return RemoteAvatar(id: file ? "sample-file" : "sample",
                                manifest: AvatarManifest(background: "#000000", cutout: file ? true : nil,
                                                         states: ["idle": .init(still: "photo.png")]))
        }
        return try await call("GET", "avatar")
    }

    /// One file of the avatar in use.
    func avatarFile(_ name: String) async throws -> Data {
        if sample {
            // `-remoteSampleAvatarFile <path>` draws a real character from the Mac's disk, for a capture.
            if let path = UserDefaults.standard.string(forKey: "remoteSampleAvatarFile"),
               let data = FileManager.default.contents(atPath: path) { return data }
            return Sample.picture("avatar")
        }
        let (status, data) = try await exchange(request("GET", "avatar/\(name)", payload: nil))
        guard status == 200 else { throw Failure() }
        return data
    }

    /// Moves a session's tab to `place` in the list every client shows.
    func move(_ session: String, to place: Int) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "sessions/\(session)/place", body: RemotePlace(to: place))
    }

    /// Hands kilod the device token its notifications go to.
    func register(_ token: RemoteDeviceToken) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "push", body: token)
    }

    /// Whether Kilo has asked for Apple Health yet: the app asks the person only then.
    func healthState() async throws -> HealthState {
        if sample { return HealthState(wanted: false) }
        return try await call("GET", "health")
    }

    /// One page of what the phone read from Apple Health.
    func health(_ upload: HealthUpload) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "health", body: upload)
    }

    /// Whether Kilo has asked for the places the person stays at yet: the app asks for location only then.
    func visitState() async throws -> VisitState {
        if sample { return VisitState(wanted: false) }
        return try await call("GET", "visits")
    }

    /// One page of visits.
    func visits(_ upload: VisitUpload) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "visits", body: upload)
    }

    /// One page of points on the way between the places.
    func points(_ upload: PointUpload) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "visits/points", body: upload)
    }

    /// Whether Kilo has asked for the motion activity yet: the app asks the person only then.
    func motionState() async throws -> MotionState {
        if sample { return MotionState(wanted: false) }
        return try await call("GET", "motion")
    }

    /// One page of the system's motion activity changes.
    func motion(_ upload: MotionUpload) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "motion", body: upload)
    }

    /// Whether Kilo has asked for screen time yet: the app asks the person only then.
    func screenTimeState() async throws -> ScreenTimeState {
        if sample { return ScreenTimeState(wanted: false) }
        return try await call("GET", "screentime")
    }

    /// One page of the day's screen time marks.
    func screenTime(_ upload: ScreenTimeUpload) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "screentime", body: upload)
    }

    /// A Shortcuts action's message, event or question for Kilo (`ShortcutCall`), and what kilod did with it.
    func shortcut(_ action: ShortcutCall) async throws -> ShortcutTaken {
        if sample { return ShortcutTaken(state: "sent") }
        return try await call("POST", "shortcuts", body: action)
    }

    /// A Shortcuts question's answer, by its id.
    func shortcutAnswer(_ id: String) async throws -> ShortcutAnswer {
        if sample { return ShortcutAnswer(state: "answered", answer: "（範例回答）") }
        return try await call("GET", "shortcuts/\(id)")
    }

    /// The meals Kilo queued for Apple Health and not yet done.
    func meals() async throws -> MealQueue {
        if sample { return MealQueue(jobs: []) }
        return try await call("GET", "health/meals")
    }

    /// What the phone did with them.
    func mealsDone(_ results: MealResults) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "health/meals", body: results)
    }

    /// The reminders and calendar jobs Kilo queued for the phone and not yet done.
    func agenda() async throws -> AgendaQueue {
        if sample { return AgendaQueue(jobs: []) }
        return try await call("GET", "agenda")
    }

    /// What the phone did with them.
    func agendaDone(_ results: AgendaResults) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "agenda", body: results)
    }

    /// Held by kilod until Kilo queues a phone job, or 25 seconds pass (issue #371): the app in front hears of a
    /// job within a second, with no push. `after`: the count it last heard, -1 at first.
    func wake(after: Int) async throws -> PhoneRing {
        if sample {
            try await Task.sleep(for: .seconds(25))
            return PhoneRing(ring: max(0, after))
        }
        let (status, data) = try await exchange(request("GET", "wake?after=\(after)", payload: nil), timeout: 35)
        guard status == 200 else { throw Failure() }
        return try JSONDecoder().decode(PhoneRing.self, from: data)
    }

    /// The contacts jobs Kilo queued for the phone and not yet done.
    func contacts() async throws -> ContactQueue {
        if sample { return ContactQueue(jobs: []) }
        return try await call("GET", "contacts")
    }

    /// What the phone did with them.
    func contactsDone(_ results: ContactResults) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "contacts", body: results)
    }

    /// The photo jobs Kilo queued for the phone and not yet done.
    func photos() async throws -> PhotoQueue {
        if sample { return PhotoQueue(jobs: []) }
        return try await call("GET", "photos")
    }

    /// What the phone did with them.
    func photosDone(_ results: PhotoResults) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "photos", body: results)
    }

    /// The music jobs Kilo queued for the phone and not yet done.
    func music() async throws -> MusicQueue {
        if sample { return MusicQueue(jobs: []) }
        return try await call("GET", "music")
    }

    /// What the phone did with them.
    func musicDone(_ results: MusicResults) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "music", body: results)
    }

    /// The Bluetooth jobs Kilo queued for the phone and not yet done.
    func bluetooth() async throws -> BluetoothQueue {
        if sample { return BluetoothQueue(jobs: []) }
        return try await call("GET", "bluetooth")
    }

    /// What the phone did with them.
    func bluetoothDone(_ results: BluetoothResults) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "bluetooth", body: results)
    }

    /// The home accessory jobs Kilo queued for the phone and not yet done.
    func homeKit() async throws -> HomeKitQueue {
        if sample { return HomeKitQueue(jobs: []) }
        return try await call("GET", "homekit")
    }

    /// What the phone did with them.
    func homeKitDone(_ results: HomeKitResults) async throws {
        if sample { return }
        let _: Empty = try await call("POST", "homekit", body: results)
    }

    func create() async throws {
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
    /// one that never left is safe to send again. About 20 seconds in all. Tried each second, not less and less
    /// often: back in front from a notification, the tailnet comes up a moment after the app, and a wait that
    /// doubles each time left the newest messages seconds behind it.
    private func exchangeWhenReachable(_ request: Data) async throws -> (Int, Data) {
        for attempt in 0..<20 {
            do {
                return try await exchange(request)
            } catch let error as Failure where error.unreachable && attempt < 19 {
                try await Task.sleep(for: .seconds(1))
            }
        }
        throw Failure(unreachable: true)
    }

    private func call<Answer: Decodable>(_ method: String, _ path: String) async throws -> Answer {
        try await call(method, path, body: Optional<Empty>.none)
    }

    private func call<Answer: Decodable, Body: Encodable>(_ method: String, _ path: String, body: Body?) async throws -> Answer {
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

    private var wire: KiloWire { KiloWire(host: host, token: token) }

    private func request(_ method: String, _ path: String, payload: Data?, type: String = "application/json", extra: String = "") -> Data {
        wire.request(method, path, payload: payload, type: type, extra: extra)
    }

    /// Sends one request and reads the answer (`KiloWire`), with the wire's failure as the app's.
    private func exchange(_ request: Data, timeout: Double = 30) async throws -> (Int, Data) {
        do {
            return try await wire.exchange(request, timeout: timeout)
        } catch let error as KiloWire.Unanswered {
            throw Failure(unreachable: error.unreachable)
        }
    }
}

/// Made-up sessions and one conversation, for previews and the simulator.
enum Sample {
    /// The task list: two waiting (one in an idle tab), two at work (one in the first sample tab), two queued, two done today.
    static let board: RemoteBoard = {
        let tasks = [
            RemoteBoardTask(key: "zyx-tw/app#251", title: "iOS: task list drawer from the right", name: "iPhone：工單清單從右邊滑出", url: "https://github.com/zyx-tw/app/issues/251",
                            state: "waiting", tab: "1", session: sessions[0]),
            RemoteBoardTask(key: "zyx-tw/app#249", title: "Mac: paste a picture into the form", name: "Mac：表單可以貼上圖片", url: "https://github.com/zyx-tw/app/issues/249",
                            state: "owned", tab: "2", session: sessions[1]),
            RemoteBoardTask(key: "zyx-tw/carrel#88", title: "Carrel: weekly backup check", name: "Carrel：每週檢查備份", url: "https://github.com/zyx-tw/carrel/issues/88",
                            state: "owned", tab: "3", session: sessions[2]),
            RemoteBoardTask(key: "zyx-tw/trip#64", title: "Trip: exits for Shinjuku station", name: "Trip：新宿站出口", url: "https://github.com/zyx-tw/trip/issues/64",
                            state: "queued"),
            RemoteBoardTask(key: "zyx-tw/xrp-deck#12", title: "Deck: appendix page", name: "xrp 簡報：附錄頁", url: "https://github.com/zyx-tw/xrp-deck/issues/12",
                            state: "waiting", tab: "4", session: sessions[3]),
            RemoteBoardTask(key: "zyx-tw/golem#83", title: "golem: deploy history page", name: "golem：部署紀錄頁", url: "https://github.com/zyx-tw/golem/issues/83",
                            state: "blocked", detail: "by zyx-tw/golem#82"),
        ]
        let done = [
            RemoteBoardDone(key: "zyx-tw/app#263", title: "golem incidents reach home", name: "golem 事件通知 Kilo", url: "https://github.com/zyx-tw/app/issues/263", closed: 0),
            RemoteBoardDone(key: "zyx-tw/app#244", title: "Meals into Apple Health", name: "餐點記進健康 App", url: "https://github.com/zyx-tw/app/issues/244", closed: 0),
        ]
        // `-remoteSampleNothingWaits YES` leaves out what waits on the person, for a screenshot of the button without a number.
        let quiet = UserDefaults.standard.bool(forKey: "remoteSampleNothingWaits")
        return RemoteBoard(at: 1, tasks: quiet ? tasks.filter { $0.group != .waiting } : tasks, done: done)
    }()

    static let sessions: [RemoteSession] = {
        var list = [
            RemoteSession(id: "1", name: "旅行 iOS App 地圖頁面", status: "Needs you", working: false, waiting: true, since: 0),
            RemoteSession(id: "2", name: "zyx app 的遠端控制", status: "Working", working: true, waiting: false, since: 0),
            RemoteSession(id: "3", name: "Carrel", status: "Waiting on 1 task", working: false, waiting: false, background: true, since: 0),
            RemoteSession(id: "4", name: "xrp 簡報", status: "Idle", working: false, waiting: false, since: 0),
            RemoteSession(id: "5", name: "golem 事件通知", status: "Idle", working: false, waiting: false, since: 0),
        ]
        list[0].said = "地圖頁有 2 種排法，你選哪一種？"
        list[1].said = "正在跑模擬器的 UI 測試。"
        list[2].said = "CI 還在跑，綠了就合併。"
        list[3].said = "要你決定附錄頁加不加。"
        list[4].said = "做完了，已關工單。"
        list[3].engine = "codex"
        return list
    }()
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

    /// The list /resume shows, with no numbers to tap (`-remoteSampleAsk resume`).
    static let resume = #"""
 ▐▛███▜▌   Claude Code v2.1.334
▝▜█████▛▘  Sonnet 5.5 · Claude Ultra
  ▘▘ ▝▝    /home/user
▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
  Resume session
  ╭────────────────────────────────────────────────────────────╮
  │ ⌕ Search…                                                  │
  ╰────────────────────────────────────────────────────────────╯
    user
  ❯ Kilo
    2 hours ago · HEAD · 322.7KB
    Carrel
    5 hours ago · main · 1.2MB
  Space to preview · Ctrl+R to rename · Enter to resume · Esc to close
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

    /// `-remoteSampleLogin <port>` walks a sign-in through a page that comes back to that port, as an MCP server's does.
    static let loginPort = UserDefaults.standard.object(forKey: "remoteSampleLogin").map { _ in UserDefaults.standard.integer(forKey: "remoteSampleLogin") }
    nonisolated(unsafe) static var signedIn = false

    static func changed(_ change: RemoteChange) -> RemoteChanged {
        guard let loginPort else { return RemoteChanged() }
        if change.action == .login { return RemoteChanged(url: "https://dev.zyx.tw/kilo/callback-sample.html?port=\(loginPort)", port: loginPort) }
        if change.action == .callback, change.url?.contains("code=sample") == true { signedIn = true }
        return RemoteChanged()
    }

    static func controls(signedIn: Bool) -> RemoteControls {
        var controls = controls
        if signedIn, let at = controls.servers.firstIndex(where: { $0.name == "plugin:infrastructure:Carrel" }) {
            controls.servers[at] = RemoteMCP(name: "plugin:infrastructure:Carrel", status: "connected", tools: 97)
        }
        return controls
    }

    static let controls = RemoteControls(
        model: "claude-fable-5-2", effort: "medium",
        models: account.models.map { RemoteModel(value: $0.value, name: $0.name, about: $0.about, resolved: $0.resolved, efforts: RemoteChange.efforts) },
        servers: [
            // About as many as on kilo, the ones to sign in to mixed in among them.
            RemoteMCP(name: "trip", status: "connected", tools: 19), RemoteMCP(name: "slide", status: "connected", tools: 8),
            RemoteMCP(name: "booking", status: "connected", tools: 5), RemoteMCP(name: "calendar", status: "connected", tools: 5),
            RemoteMCP(name: "cloudflare", status: "connected", tools: 7), RemoteMCP(name: "fal", status: "connected", tools: 32),
            RemoteMCP(name: "movies", status: "connected", tools: 5), RemoteMCP(name: "portal", status: "connected", tools: 140),
            RemoteMCP(name: "shop", status: "connected", tools: 6), RemoteMCP(name: "TTS", status: "needs-auth"),
            RemoteMCP(name: "Viewer", status: "needs-auth"),
            RemoteMCP(name: "plugin:media:Transcribe", status: "connected", tools: 23),
            RemoteMCP(name: "plugin:zyx:utils", status: "connected", tools: 41),
            RemoteMCP(name: "plugin:infrastructure:Carrel", status: "needs-auth"),
            RemoteMCP(name: "claude.ai Gmail", status: "needs-auth"), RemoteMCP(name: "claude.ai Meetings", status: "connected", tools: 5),
            RemoteMCP(name: "plugin:pcb:pcb", status: "failed", error: "spawn failed"),
            RemoteMCP(name: "plugin:stick:stick", status: "disabled"),
        ],
        plugins: [RemotePlugin(id: "zyx@zyx1121", on: true), RemotePlugin(id: "pcb@zyx1121", on: false),
                  RemotePlugin(id: "i-have-dyslexia@i-have-dyslexia", on: true)])

    static let commands = [
        RemoteCommand(name: "model", about: ""), RemoteCommand(name: "effort", about: ""),
        RemoteCommand(name: "zyx:video", about: "House rules for any video Loki makes"),
        RemoteCommand(name: "zyx:simple-first", about: "Keep a product as clean as the Linear site"),
    ]
    /// A made-up photo for the sample: a soft gradient, a different one for each row, tall for the person's.
    static func picture(_ row: String) -> Data {
        let tall = row.hasPrefix("4.9")
        // A phone's screenshot, as tall as the person sends: the photo bubble's height cap shows on it.
        let size = tall ? CGSize(width: 390, height: 845) : CGSize(width: 800, height: 600)
        let colors: [UIColor] = tall ? [.systemTeal, .systemIndigo] : [.systemOrange, .systemPink]
        return UIGraphicsImageRenderer(size: size).pngData { context in
            let space = CGColorSpaceCreateDeviceRGB()
            let gradient = CGGradient(colorsSpace: space, colors: colors.map(\.cgColor) as CFArray, locations: [0, 1])!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
        }
    }

    /// A turn sent again under another account, as kilod's history folds it: one mark.
    static let switched = [RemoteMessage(id: "switch", role: .note, text: "account:loki@winlab.tw")]
    /// The end of a work tab's turn (`Carrel`, id 3): the person's words, Claude's steps, then its words.
    static let work = [
        RemoteMessage(id: "w1", role: .user, text: "幫我跑一次側欄的 UI 測試", at: at(0, 11, 20)),
        RemoteMessage(id: "w2", role: .tool, text: "Read: ZyxUITests/SidebarTests.swift", at: at(0, 11, 20)),
        RemoteMessage(id: "w3", role: .tool, text: "Bash: 跑側欄的 UI 測試", at: at(0, 11, 21)),
        RemoteMessage(id: "w4", role: .assistant, text: "測試過了：按鈕、點列、打字、回 Kilo 都正常。", at: at(0, 11, 22)),
        RemoteMessage(id: "w5", role: .user, text: "好，再看一下 CI", at: at(0, 11, 23)),
        RemoteMessage(id: "w6", role: .tool, text: "Bash: 看 PR 181 的 CI 結果", at: at(0, 11, 23)),
    ]
    /// The form the sample waits on, by `-remoteSampleForm`.
    static var form: RemoteForm? {
        // `-remoteSampleFormAfter <seconds>` holds the form back a while, so the composer is seen turning into it.
        guard Date().timeIntervalSince(launched) >= UserDefaults.standard.double(forKey: "remoteSampleFormAfter") else { return nil }
        return switch UserDefaults.standard.string(forKey: "remoteSampleForm") {
        case "single":
            RemoteForm(questions: [.init(question: "今晚的 demo 要放哪個版本？", header: "版本", options: [
                .init(label: "只放新版", description: "舊版已經沒人在用，畫面比較乾淨。"),
                .init(label: "新舊對照", description: "左右並排，看得出差在哪裡。"),
            ])])
        case "multi":
            RemoteForm(questions: [.init(question: "這次要一起裝哪些？", header: "裝機", options: [
                .init(label: "Zyx"), .init(label: "手錶 App"), .init(label: "主畫面小工具"),
            ], multiSelect: true)])
        case "secret":
            RemoteForm(secret: "實驗室 wiki 的帳密", fields: ["帳號", "密碼"])
        case "text":
            RemoteForm(questions: [.init(question: "新的通知要叫什麼名字？", header: "名稱", options: [
                .init(label: "Kilo"), .init(label: "小幫手"),
            ])])
        default: nil
        }
    }
    /// When the sample started.
    static let launched = Date()
    /// The sample form's answers, once sent: none when it was skipped.
    nonisolated(unsafe) static var answered: [[String]] = []
    /// The line an answered form leaves, as the host reads it from the transcript.
    static func answer() -> [RemoteMessage] {
        guard let form, let answers = answered.last, !answers.isEmpty else { return [] }
        // The sample keeps no secret: the line names them, as the host's does.
        if form.fields != nil { return [RemoteMessage(id: "answer", role: .assistant, text: "已儲存 kilo/wiki-user、kilo/wiki-pass")] }
        let text = zip(form.questions, answers).map { ($0.header ?? $0.question) + "：" + $1 }.joined(separator: "\n")
        return [RemoteMessage(id: "answer", role: .assistant, text: text)]
    }
    /// What was sent in the sample, and when.
    nonisolated(unsafe) static var sent: [(text: String, at: Date, id: String)] = []
    /// The sample's answer to each message, a row at a time: tools, a line between them, tools, the last words.
    static let turn: [(after: TimeInterval, role: RemoteMessage.Role, text: String)] = [
        // A long think first, past `MusingText.stay`, so its words change once. Then 3 seconds apart, longer than
        // the 2 between the screen's reads, so each group of the doing bubble's words is seen.
        (10, .tool, "WebSearch: SwiftUI text animation"),
        (13, .tool, "Read: /home/user/src/zyx-tw/app/README.md"),
        (16, .tool, "Edit: /home/user/src/zyx-tw/app/Remote/Musing.swift"),
        (19, .assistant, "改好了，再跟別的 session 對一下。"),
        (19, .tool, "SendMessage"),
        (22, .tool, "Monitor: until ci-wait"),
        (25, .assistant, "都看過了：兩個 session 都在跑，一個在等 CI，一個在改畫面。等它們做完我再跟你說結果，中間有要你決定的事會先問你。"),
        (25, .assistant, "收到。"),
    ]

    /// How long the sample takes to hold a sent message: kilo's transcript took up to 1.3 seconds, measured.
    static let transcribed: TimeInterval = 1.5
    nonisolated(unsafe) static var photos: [Int] = []
    nonisolated(unsafe) static var failedOnce = false

    /// What was sent, with as much of each answer as has come by now.
    static func said() -> [RemoteMessage] {
        sent.enumerated().flatMap { index, send in
            let elapsed = Date().timeIntervalSince(send.at)
            // As on kilo: the turn works at once, and the words reach the transcript a moment later.
            guard elapsed >= transcribed else { return [RemoteMessage]() }
            let when = send.at.timeIntervalSince1970 * 1000
            let photos = (0..<(index < photos.count ? photos[index] : 0)).map {
                RemoteMessage(id: "\(send.id).\($0)", role: .user, text: "", image: true, at: when)
            }
            // As kilod does: the rows carry the id the phone sent, a message with blocks as `<id>.<n>`.
            let words = photos.isEmpty ? send.id : "\(send.id).\(photos.count)"
            let (quote, text) = Quote.split(send.text)
            var said = RemoteMessage(id: words, role: .user, text: text, at: when)
            said.quote = quote
            return photos + (text.isEmpty ? [] : [said])
                + turn.enumerated().filter { $0.element.after <= elapsed }
                    .map { RemoteMessage(id: "sent\(index).\($0.offset)", role: $0.element.role, text: $0.element.text,
                                         at: when + $0.element.after * 1000) }
        }
    }
    /// `-remoteSampleLate <seconds>`: Kilo's words that reach the conversation only that long after launch, as
    /// the newest messages do when a tap on a notification opens the app before kilod answers.
    static func late() -> [RemoteMessage] {
        let after = UserDefaults.standard.double(forKey: "remoteSampleLate")
        guard after > 0, Date().timeIntervalSince(launched) >= after else { return [] }
        let when = launched.addingTimeInterval(after).timeIntervalSince1970 * 1000
        return (1...4).map { n in
            RemoteMessage(id: "late\(n)", role: .assistant, text: n < 4
                ? "第 \(n) 段：CI 跑完了，3 個 job 都綠。截圖已經傳到 dev.zyx.tw，手機上點開就看得到。下一步我會把 kilod 換成新版，重啟前先等分頁停在安全點。"
                : "最新一則：都好了。", at: when + Double(n) * 1000)
        }
    }
    /// Older messages, for scrolling back in the sample.
    static let older = (1...12).map { RemoteMessage(id: "old\($0)", role: $0 % 2 == 1 ? .user : .assistant, text: "較早的訊息 \($0)") }

    /// A time in the sample: `days` ago at `hour`:`minute`, in milliseconds since 1970.
    static func at(_ days: Int, _ hour: Int, _ minute: Int) -> Double {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: Date())) ?? Date()
        return (calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day).timeIntervalSince1970 * 1000
    }

    /// The message of `-remoteSampleTable`: a line of words, then 2 tables wider than any bubble. The first has the
    /// shape of the one in issue #451: a short header over first-column cells of 2 to 11 characters, beside long words.
    static let wideTable = RemoteMessage(id: "t1", role: .assistant, text: """
    原生才做得到的：

    | 功能 | 用起來是什麼 |
    |---|---|
    | 分享 | 在別的 app 按分享，直接傳進某個聊天，不用先存檔 |
    | 通知上直接回覆 | 長按通知就能回，看得到對方頭像，不用打開 app |
    | 動態島與鎖定畫面 | 倒數、進行中的事都顯示在上面，鎖著也看得到 |
    | 小工具 | 桌面就能看今天的事，不用打開 app 一頁一頁找 |
    | 檔案出現在「檔案」app | 變成系統裡的一個位置，任何 app 都能存取 |

    手勢整理成表：

    | 手勢的名稱 | 在哪裡 | 結果 | 備註 |
    |---|---|---|---|
    | 往右滑動回覆 | 訊息上 | 引用那則訊息 | 跟訊息 App 一樣 |
    | 往左滑開生活頁 | 對話空白處 | 推入生活頁 | 從左緣滑回來 |
    | 往右滑開側欄 | 對話空白處 | 側欄跟著手指 | 跟 ChatGPT 一樣 |
    """, at: at(0, 11, 5))

    /// The messages of `-remoteSampleParagraphs`: Kilo's blocks, the person's 2 paragraphs, then Kilo's 5.
    static let paragraphs = [
        RemoteMessage(id: "p1", role: .assistant, text: ParagraphSample.blocks, at: at(0, 10, 30)),
        RemoteMessage(id: "p2", role: .user, text: ParagraphSample.person, at: at(0, 10, 31)),
        RemoteMessage(id: "p3", role: .assistant, text: ParagraphSample.paragraphs, at: at(0, 10, 31)),
    ]

    static let messages = [
        RemoteMessage(id: "1", role: .user, text: "手機除了旅行，再加一個遠端", at: at(1, 21, 4)),
        RemoteMessage(id: "2", role: .tool, text: "Bash: List the running sessions", at: at(1, 21, 4)),
        RemoteMessage(id: "3", role: .tool, text: "Edit: iOS/ZyxApp.swift", at: at(1, 21, 5)),
        RemoteMessage(id: "0", role: .note, text: "compact", at: at(1, 21, 6)),
        RemoteMessage(id: "4", role: .assistant, text: "已加上 **遠端**：列出這台 Mac 的 session。\n\n- **列表**：每個 session 一列。\n  - 狀態寫在名稱下方。\n- **聊天**：看記錄、送訊息。\n\n1. 跑 `iOS/dev.sh`\n2. 看 [PR #42](https://github.com/zyx-tw/app/pull/42)\n\n```\nswift test\n```\n\n| check | 結果 |\n|---|---|\n| alint | pass |", at: at(1, 21, 8)),
        RemoteMessage(id: "4.1", role: .assistant, text: "", image: true, at: at(1, 21, 8)),
        RemoteMessage(id: "4.9", role: .user, text: "", image: true, at: at(0, 10, 30)),
        RemoteMessage(id: "4.91", role: .user, text: "早，看一下這張", at: at(0, 10, 30)),
        RemoteMessage(id: "4.92", role: .user, text: "右下角那個按鈕太小了", at: at(0, 10, 31)),
        RemoteMessage(id: "4.93", role: .assistant, text: "看到了，是 24 點。", at: at(0, 10, 31)),
        RemoteMessage(id: "4.94", role: .assistant, text: "我改成 40 點，跟其他按鈕一樣。", at: at(0, 10, 32)),
        RemoteMessage(id: "5", role: .user, text: "[image 1] [image 2]好，再幫我開一個新的", at: at(0, 10, 58)),
        // A reaction: Kilo's 🫡 goes on the message before it, and its block never shows.
        RemoteMessage(id: "5.9", role: .assistant, text: "```kilo\n{\"type\": \"react\", \"emoji\": \"🫡\"}\n```", at: at(0, 10, 58)),
        RemoteMessage(id: "6", role: .assistant, text: "新的 session 開好了。", at: at(0, 10, 58)),
        // A page Kilo linked: a card under the words, and what a swipe to the left opens.
        RemoteMessage(id: "7", role: .assistant, text: "切換的結果整理成一頁了：https://dev.zyx.tw/dev-switch-1207", at: at(0, 10, 59)),
        // Words with kilo blocks: bubbles for the words, a card as wide as the conversation for each block.
        RemoteMessage(id: "8", role: .assistant, text: """
        明天新竹天氣不錯，適合出門。

        ```kilo
        {"type":"stats","items":[{"label":"氣溫","value":"18-24°C","icon":"sun"},{"label":"降雨","value":"10%","icon":"rain","level":"low"},{"label":"風","value":"東北 3 級","icon":"wind"}]}
        ```

        ```kilo
        {"type":"card","title":"包裹已到 7-11","subtitle":"交大門市，取件到 12-10","icon":"package"}
        ```

        晚上記得帶外套。
        """, at: at(0, 11, 2)),
        // A link block to a page on dev.zyx.tw: the block is its one card, with the block's title (issue #336).
        RemoteMessage(id: "8.5", role: .assistant, text: """
        盤點整理好了。
        ```kilo
        {"type":"link","url":"https://dev.zyx.tw/carrel-console-audit-1217","title":"Carrel 後台對照大廠的盤點"}
        ```
        """, at: at(0, 11, 2)),
        // A form the person answered, one card with a row per question, and a form for secrets.
        RemoteMessage(id: "9", role: .assistant, text: """
        ```kilo
        {"type":"answers","icon":"check","at":\(Int64(at(0, 11, 3))),"items":[{"title":"版本","answer":"新版"},{"title":"上線","answer":"今晚"},{"title":"通知","answer":"只通知我"}]}
        ```
        """, at: at(0, 11, 3)),
        RemoteMessage(id: "10", role: .assistant, text: """
        ```kilo
        {"type":"answers","icon":"key","at":\(Int64(at(0, 11, 4))),"items":[{"title":"已存","answer":"kilo/demo-token"}]}
        ```
        """, at: at(0, 11, 4)),
    ]
}
