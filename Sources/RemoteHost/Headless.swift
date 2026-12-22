import Foundation
import ZyxKit

/// Claude Code sessions this host runs itself in `stream-json` mode, with no terminal, and the tabs they sit in: kilod
/// on kilo, a host nobody sits at. The tabs are the one list every client shows; only this host opens or closes one.
///
/// A conversation is its transcript: a session that is not running is listed from it, and a message to it starts
/// Claude Code again with `--resume`. A question Claude asks before a tool comes as structured data; the phone
/// sees it as the dialog Claude Code would draw, so the same screen answers both kinds of host.
public final class Headless: @unchecked Sendable {
    public static let shared = Headless()

    private let lock = NSLock()
    /// Held while a conversation's Claude Code is looked up and started.
    private let starting = NSLock()
    private var runs: [String: Run] = [:]
    /// Where a rewound conversation goes on from, by its id: its next Claude Code resumes it there.
    private var rewound: [String: String] = [:]
    /// The clients attached to each conversation, by its id: they stay when its Claude Code is started again.
    private var clients: [String: [Client]] = [:]
    /// The clients that follow the tabs themselves: each is told the tabs whenever they change.
    private var watchers: [Client] = []
    private var attached = 0
    /// Names and times read from transcripts, by file, while the file is unchanged.
    private var titles: [String: Naming] = [:]
    /// The open tabs, in order: the one list every client shows. Only this host adds or closes one.
    private var tabs: [Tab] = Headless.load([Tab].self, "tabs.json") ?? []
    /// The conversation the zyx app opens: one, kept across restarts. See `home()`.
    private var homeID: String? = Headless.load(Home.self, "home.json")?.id
    /// Forms for secrets the person answered whose values are still being kept: the one who asked still waits.
    private var storing: Set<String> = []
    /// One request at a time decides which conversation that is.
    private let homing = NSLock()
    /// The home conversation being started for the first time: its run begins before `homeID` names it.
    private var newHome: String?
    /// How Kilo speaks in the home conversation: a file added to that run's system prompt, when it is there.
    /// The words are the owner's, kept outside this repository; `ZYX_HOME_VOICE` names another file.
    static let homeVoice = ProcessInfo.processInfo.environment["ZYX_HOME_VOICE"].flatMap { $0.isEmpty ? nil : $0 }
        ?? FileManager.default.homeDirectoryForCurrentUser.path + "/.claude/home.md"

    struct Home: Codable {
        let id: String
        /// The home conversations before this one, oldest first: the zyx app reads back into them.
        var past: [String]? = nil
        /// The conversation home's running Claude Code was started with (`--resume`), and that run's cgroup: both
        /// or neither. A move to another account or a `/clear` changes `id` while the process goes on, so satchel's
        /// send gate matches these, and a tab that resumes an old home id runs in another cgroup.
        var started: String? = nil
        var group: String? = nil
    }

    /// What `home.json` says of home `id`, with its running process when there is one. Must hold the lock.
    private func homeRecord(_ id: String, past: [String]?) -> Home {
        guard let run = runs[id], let began = run.began, let group = run.group else { return Home(id: id, past: past) }
        return Home(id: id, past: past, started: began, group: group)
    }

    /// Writes home's running process (or that none runs) to `home.json` when it is home's. Must hold the lock.
    private func keepHome(_ id: String) {
        guard let home = homeID, home == id.lowercased() else { return }
        let record = homeRecord(home, past: Self.load(Home.self, "home.json")?.past)
        if !Self.save(record, "home.json") { Self.log("home: could not keep its running process in home.json") }
    }

    /// The model and effort every new conversation starts with, and where a conversation goes when its model's
    /// credits run out: `policy.json` in the state folder, the one place kilod learns a model's name from
    /// (`scripts/kilo-install.sh` writes `scripts/kilo-policy.json` there once; `{"models": {…, "default": true}}` on
    /// the socket changes it). With no model, Claude Code picks its own; with no fallback, a conversation out of
    /// credits stays on its model.
    struct Policy: Codable {
        var model: String?
        var effort: String?
        /// The model a conversation falls back to when its own needs credits the account has run out of.
        var fallback: String?
        /// Seconds after a fallback before the next message tries the wanted model again.
        var retry: Double?
        var retryAfter: Double { retry ?? 3600 }
    }
    private var policy: Policy = Headless.load(Policy.self, "policy.json") ?? Policy()
    /// Hears each message Kilo leaves in the home conversation: the words a turn there ends with, whoever began the
    /// turn (the person, or kilod itself). kilod sends them to the zyx app as a notification. Called off the lock,
    /// once a turn; a turn that failed or was stopped, or ended with no words, is not heard.
    nonisolated(unsafe) public static var homeSaid: (@Sendable (String) -> Void)?
    /// Tells the person something that is no message in home (no Mac shows it): kilod sends it to the iPhone.
    nonisolated(unsafe) public static var personTold: (@Sendable (String) -> Void)?
    /// Hears a question the home conversation waits on the person for, as the words of its notification.
    nonisolated(unsafe) public static var homeAsked: (@Sendable (String) -> Void)?
    /// The tool calls whose question was already told, so a question asked again (a run started over) is told once.
    private var told: [String] = []
    /// The conversations in the middle of something: a turn, a question, or work in the background. Kept on disk, so
    /// the ones a restart of kilod cut off are told to go on (`resume()`).
    private var busy: Set<String> = Headless.load(Set<String>.self, "busy.json") ?? []
    /// Messages handed to a conversation's Claude Code that it has not taken yet, by conversation, oldest first.
    /// Claude Code keeps what comes while it works in a queue in its memory and writes no words of it to disk; it
    /// says it took one by sending it back with the same `uuid` (`--replay-user-messages`). Kept on disk, so what a
    /// restart of kilod cut off is sent again (`resume()`), and never lost.
    private var unheard: [String: [Unheard]] = Headless.load([String: [Unheard]].self, "unheard.json") ?? [:]
    struct Unheard: Codable, Equatable {
        let uuid: String
        let line: String
        /// When it was handed over, in seconds since 1970. Absent in a file from before this field.
        var at: Double?
    }
    /// How long a message Claude Code never took stays worth sending again: an older one is a notice about a moment
    /// long gone, and a restart must not pour it into the conversation.
    static let unheardFor: TimeInterval = 3600
    /// A change waits a moment for others before the watchers hear of it.
    private var telling = false
    /// kilod's own messages for home that it could not take when they came, because a question waited or it was not
    /// running: kept on disk across a restart, and sent in order once it can take them (`flushHeld`).
    private var held: [String] = Headless.load([String].self, "held.json") ?? []
    /// Messages for home that gather while home is busy: each kind (`key`) is one message, whose items grow until
    /// home is idle and takes it once (`notifyHome(_:from:gather:items:)`). Kept on disk like `held`.
    private var gathered: [String: Gathered] = Headless.load([String: Gathered].self, "gathered.json") ?? [:]
    struct Gathered: Codable {
        var head: String
        var from: String
        var items: [String]
        /// The words home is given: `{n}` in the head becomes the number of items, which follow one per line.
        var text: String {
            let shown = items.prefix(30).joined(separator: "\n")
            let more = items.count > 30 ? "\n(and \(items.count - 30) more)" : ""
            return head.replacingOccurrences(of: "{n}", with: "\(items.count)") + "\n" + shown + more
        }
    }
    private var flushing = false
    /// When sending what was held last failed: the next try waits a while, so a home that cannot start is not
    /// started again on every change.
    private var heldFailed = 0.0
    private let holding = DispatchQueue(label: "tw.zyx.kilod.held")
    private var heldTimer: DispatchSourceTimer?
    private var runsTimer: DispatchSourceTimer?
    /// Where the watchers' lines are made, one at a time and in order: a later list never reaches a watcher first.
    private let notices = DispatchQueue(label: "tw.zyx.kilod.notices")

    struct Tab: Codable {
        let id: String
        /// When it was opened, in milliseconds: the time a tab with nothing said in it shows, and what tells one
        /// opening of a conversation from the next.
        let opened: Double
        /// What runs in it: `codex`, or nil for Claude Code. Kept with the tab, so every start, restart and renewal of
        /// it is the same engine's.
        var engine: String?
        /// The conversation ids this tab had before, oldest first: an account's copy and `/clear` give it a new one.
        /// Whoever kept an old id (kilo-tasks' table) finds the tab by them.
        var was: [String]?
    }

    /// The engine a tab may be opened with beside Claude Code.
    public static let codex = "codex"

    /// The engine of a conversation kept on disk: a Codex one has its thread's id beside the sockets, and Claude Code
    /// must never be told to resume it.
    static func engine(of id: String) -> String? {
        FileManager.default.fileExists(atPath: tuiFolder.appendingPathComponent(id + ".thread").path) ? codex : nil
    }

    /// The engine of an open tab. Must hold the lock.
    private func engine(_ id: String) -> String? { tabs.first { $0.id == id.lowercased() }?.engine }

    /// Where this host keeps its own state: systemd's `StateDirectory`, else `~/.local/share/kilo`.
    public static let state: URL = ProcessInfo.processInfo.environment["STATE_DIRECTORY"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/kilo")

    static func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: state.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// Writes a state file whole, or not at all, and says whether it did. Must hold the lock.
    @discardableResult
    private static func save<T: Encodable>(_ value: T, _ name: String) -> Bool {
        try? FileManager.default.createDirectory(at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(value) else { return false }
        return (try? data.write(to: state.appendingPathComponent(name), options: .atomic)) != nil
    }

    /// Puts these tabs in place, on disk first: a change that was not kept is not made. Must hold the lock.
    private func commit(_ next: [Tab]) -> Bool {
        guard Self.save(next, "tabs.json") else { return false }
        tabs = next
        return true
    }

    /// Keeps whether the run is in the middle of something, on disk when that changed. Only what Claude Code said
    /// moves it, never its end: a Claude Code stopped with kilod still counts as busy. Must hold the lock.
    private func note(_ run: Run) {
        let now = run.working || run.ask != nil || !run.tasks.isEmpty
        guard now != busy.contains(run.id) else { return }
        if now { busy.insert(run.id) } else { busy.remove(run.id) }
        Self.save(busy, "busy.json")
    }

    /// Tells each conversation that kilod's last stop cut off to go on where it was: its turn, its question and its
    /// background work all ended with it. Call once, at start.
    public func resume() {
        lock.lock()
        // What `adopt` took over kept its work: only tabs whose Claude Code stopped are told to go on.
        let cut = tabs.map(\.id).filter { busy.contains($0) && !adopted.contains($0) }
        // What a taken-over run is in the middle of stays busy: its work did not stop.
        busy = busy.filter { adopted.contains($0) }
        Self.save(busy, "busy.json")
        lock.unlock()
        lock.lock()
        let lost = unheard.filter { open($0.key) && !$0.value.isEmpty && !adopted.contains($0.key) }
        // What a taken-over run still holds stays kept until Claude Code says it took it.
        unheard = unheard.filter { adopted.contains($0.key) }
        Self.save(unheard, "unheard.json")
        lock.unlock()
        for id in cut {
            Self.log("resume: tab=\(id) was cut off in its work; told to go on")
            // kilod's own words, not the person's: in the home conversation the turn they begin is quiet.
            _ = send(Transcript.internal(Self.resumed, from: "kilod"), to: id)
        }
        // What Claude Code had not taken when it stopped goes again, in order, with the ids it had: it takes each once.
        for (id, lines) in lost {
            let now = Date().timeIntervalSince1970
            let fresh = lines.filter { $0.at.map { now - $0 <= Self.unheardFor } ?? true }
            if fresh.count < lines.count { Self.log("resume: tab=\(id) let go \(lines.count - fresh.count) message(s) older than \(Int(Self.unheardFor / 60)) minutes") }
            for one in fresh where one.line != "" {
                if !deliver(Data(one.line.utf8), to: id) { Self.log("resume: tab=\(id) could not send again a message it had not taken") }
            }
            Self.log("resume: tab=\(id) sent again \(fresh.count) message(s) it had not taken")
        }
        watchHeld()
        watchRuns()
        // Conversations a limit stopped before the restart go on when it lifts.
        schedule()
        holding.async { [weak self] in self?.flushHeld() }
    }

    /// What a conversation cut off by a restart of kilod is told.
    static let resumed = "kilod 剛重啟，中斷了你這一輪的工作，背景工作也停了。請從中斷的地方繼續，還需要的背景工作重新開。"

    /// Whether the conversation has a tab open. Must hold the lock.
    private func open(_ id: String) -> Bool { tabs.contains { $0.id == id.lowercased() } }

    /// This opening of the conversation's tab, nil when none is open. Must hold the lock.
    private func opening(_ id: String) -> Double? { tabs.first { $0.id == id.lowercased() }?.opened }

    // MARK: Tabs

    /// Opens a tab on a conversation kept on disk, as the last one. False when there is no such conversation, or
    /// the tab could not be kept.
    public func reopen(_ id: String) -> Bool {
        guard id == id.lowercased(), file(id) != nil else { return false }
        lock.lock()
        let done = open(id) || commit(tabs + [Tab(id: id, opened: Date().timeIntervalSince1970 * 1000, engine: Self.engine(of: id))])
        lock.unlock()
        if done { changed() }
        return done
    }

    /// Closes a tab: its Claude Code stops, with everything it started, and every client following it is let go.
    /// A turn under way stops with it, as when a terminal tab is closed. False when no such tab is open, or the
    /// change could not be kept: then nothing stops.
    public func close(_ id: String) -> Bool {
        let id = id.lowercased()
        lock.lock()
        guard open(id), commit(tabs.filter { $0.id != id }) else { lock.unlock(); return false }
        let run = runs.removeValue(forKey: id)
        if busy.remove(id) != nil { Self.save(busy, "busy.json") }
        let gone = clients.removeValue(forKey: id) ?? []
        lock.unlock()
        if let run { Self.stop(run) }
        for client in gone { client.part(with: Self.line(["type": "zyx_detached", "reason": "closed"])) }
        changed()
        return true
    }

    /// Moves a tab to `place` in the order every client shows, clamped to the ends. False when no such tab is open,
    /// or the change could not be kept.
    public func move(_ id: String, to place: Int) -> Bool {
        let id = id.lowercased()
        lock.lock()
        guard let from = tabs.firstIndex(where: { $0.id == id }) else { lock.unlock(); return false }
        var next = tabs
        let tab = next.remove(at: from)
        next.insert(tab, at: min(max(place, 0), next.count))
        let done = next.map(\.id) == tabs.map(\.id) || commit(next)
        lock.unlock()
        if done { changed() }
        return done
    }

    /// Takes a conversation back to `at`, the record just before a message the person withdraws: its Claude Code
    /// stops, and the next one resumes there (`--resume-session-at`), so the next message goes on from that point
    /// in the same conversation. An empty `at` withdraws the first message. The clients stay attached. False when no
    /// such tab is open or `at` is no record id.
    public func rewind(_ id: String, to at: String) -> Bool {
        let id = id.lowercased()
        guard at.isEmpty || UUID(uuidString: at) != nil else { return false }
        // Claude Code's interactive mode resumes a conversation only at its end (`--resume-session-at` is `-p`'s):
        // a rewind would go on from the end and look as if it took. It is refused instead, and nothing stops.
        guard Self.rewinds else { Self.log("rewind: tab=\(id) refused: the interactive mode cannot resume earlier"); return false }
        starting.lock(); defer { starting.unlock() }
        lock.lock()
        guard open(id) else { lock.unlock(); return false }
        let run = runs.removeValue(forKey: id)
        rewound[id] = at.isEmpty ? nil : at.lowercased()
        lock.unlock()
        if let run {
            Self.stop(run)
            run.waitExit()
        }
        // Before the first message there is nothing to resume: the conversation starts again under its id, and
        // its file is set aside, not deleted.
        if at.isEmpty, let (url, _) = file(id) {
            try? FileManager.default.moveItem(atPath: url.path, toPath: "\(url.path).\(Int(Date().timeIntervalSince1970)).withdrawn")
        }
        changed()
        return true
    }

    // MARK: Processes

    /// The cgroup kilod may make groups in, when systemd delegated its own to it (`Delegate=yes`): each Claude
    /// Code then runs in a group of its own, which holds everything it starts, even what leaves its process group
    /// (a shell of the Bash tool). Nil elsewhere: a process group is all there is.
    nonisolated(unsafe) public static var groups: String?

    /// Puts a Claude Code just started into a cgroup of its own, before it starts anything. Nil without one.
    static func group(for pid: pid_t) -> String? {
        guard let root = groups else { return nil }
        let path = "\(root)/run-\(pid)"
        guard mkdir(path, 0o755) == 0 || errno == EEXIST,
              (try? "\(pid)".write(toFile: path + "/cgroup.procs", atomically: false, encoding: .utf8)) != nil
        else { rmdir(path); return nil }
        return path
    }

    /// Stops a Claude Code and everything it started, its MCP servers and its shells: asked first, then made to,
    /// three seconds on. Its cgroup goes once it is empty. Called again when the process ends of itself, so what it
    /// leaves behind goes too. Waits for none of it.
    static func stop(_ run: Run) {
        let leader = run.pid
        if run.alive { kill(-leader, SIGTERM) }
        if let group = run.group {
            if let pids = try? String(contentsOfFile: group + "/cgroup.procs", encoding: .utf8) {
                for pid in pids.split(separator: "\n").compactMap({ pid_t($0) }) { kill(pid, SIGTERM) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if let group = run.group {
                try? "1".write(toFile: group + "/cgroup.kill", atomically: false, encoding: .utf8)
                // The kernel lets a group go once nothing is left in it.
                for _ in 0..<20 where rmdir(group) != 0 { usleep(100_000) }
            } else {
                kill(-leader, SIGKILL)
            }
        }
    }

    /// The groups whose kilo-tui is gone, by path: `run-<pid>` in `root` where that pid is no kilo-tui now. A kilo-tui
    /// that ends while no kilod listens (12-10: one hit a reset pipe at a restart) leaves its tmux server and Claude
    /// Code running in its group, and the tab, started again, has 2 Claude Codes on one conversation.
    static func leftOvers(in root: String, isTUI: (pid_t) -> Bool) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        return names.sorted().compactMap { name in
            guard name.hasPrefix("run-"), let pid = pid_t(name.dropFirst(4)), !isTUI(pid) else { return nil }
            return "\(root)/\(name)"
        }
    }

    /// Stops what `leftOvers` finds: everything in the group, then the group. Every minute.
    static func reapLeftOvers() {
        guard let root = groups else { return }
        for group in leftOvers(in: root, isTUI: { pid in
            guard kill(pid, 0) == 0, let raw = try? Data(contentsOf: URL(fileURLWithPath: "/proc/\(pid)/cmdline")) else { return false }
            return String(decoding: raw.split(separator: 0).first ?? Data(), as: UTF8.self).hasSuffix("kilo-tui")
        }) {
            let count = ((try? String(contentsOfFile: group + "/cgroup.procs", encoding: .utf8)) ?? "").split(separator: "\n").count
            if count > 0 { try? "1".write(toFile: group + "/cgroup.kill", atomically: false, encoding: .utf8) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { for _ in 0..<20 where rmdir(group) != 0 { usleep(100_000) } }
            if count > 0 { log("reap: \((group as NSString).lastPathComponent) outlived its kilo-tui; stopped \(count) process(es)") }
        }
    }

    // MARK: Watchers

    /// Tells every watcher the tabs, once the changes of the moment have settled.
    private func changed() {
        // A question answered or a home started again may free it for what was held.
        holding.async { [weak self] in self?.flushHeld() }
        lock.lock()
        let already = telling
        telling = true
        lock.unlock()
        guard !already else { return }
        notices.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.telling = false; let list = self.watchers; self.lock.unlock()
            guard !list.isEmpty else { return }
            let line = self.tabsLine()
            for watcher in list { watcher.send(line) }
        }
    }

    /// The tabs as a watcher reads them, and which of them run now.
    func tabsLine() -> Data {
        let list = (try? JSONEncoder().encode(self.list())).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? []
        return Self.line(["type": "kilo_tabs", "tabs": list, "running": live().sorted()])
    }

    /// Follows the tabs: told them now, and again on each change, until it leaves.
    public func watch(out: @escaping @Sendable (Data) -> Bool, shut: @escaping @Sendable () -> Void) -> Client {
        lock.lock()
        attached += 1
        let client = Client(number: attached, session: "", out: out, shut: shut)
        watchers.append(client)
        lock.unlock()
        // In line with the changes: a change made meanwhile reaches it after this, never before.
        notices.async { [self] in client.send(tabsLine()) }
        return client
    }

    /// Where the conversations are kept: `~/.claude`, whose `projects` every account `claude-as` keeps links to.
    /// Claude Code's own folder, whose `projects` hold every account's transcripts. `KILO_CLAUDE_HOME` names another,
    /// so a check's stand-in writes nowhere near the person's.
    static let account = (ProcessInfo.processInfo.environment["KILO_CLAUDE_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")).resolvingSymlinksInPath()

    /// An account's own folder, as `claude-as` names it: `~/.claude-<name>`, or beside the folder a check gave.
    static func folder(of name: String) -> String {
        if let given = ProcessInfo.processInfo.environment["KILO_CLAUDE_HOME"], !given.isEmpty { return given + "-" + name }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude-" + name).path
    }

    /// The accounts to run under, in order, from `ZYX_ACCOUNTS` (names `claude-as` takes, separated by spaces).
    /// When one hits its usage limit, the conversation goes on under the next. Empty: `ZYX_CLAUDE` alone.
    static let accounts = (ProcessInfo.processInfo.environment["ZYX_ACCOUNTS"] ?? "")
        .split(separator: " ").map(String.init)
        .filter { name in !name.isEmpty && !name.hasPrefix(".") && name.allSatisfy { $0.isLetter || $0.isNumber || "@.-".contains($0) } }
    /// Accounts at their limit, until when: from Claude Code's own `resetsAt` when it refused, corrected by each
    /// account's usage read at the moments that matter (`Account.limit`), and cleared by any answer under it.
    /// `limited.json` in the state folder, so a restart does not forget a limit.
    private var limited: [String: Date] = (Headless.load([String: Double].self, "limited.json") ?? [:])
        .mapValues { Date(timeIntervalSince1970: $0) }
    /// The limits of one model under an account (the plan's weekly Fable share), by account, then by the model's
    /// name as the plan gives it: the account runs every other model meanwhile. `scoped.json` in the state folder.
    private var scoped: [String: [String: Date]] = (Headless.load([String: [String: Double]].self, "scoped.json") ?? [:])
        .mapValues { $0.mapValues { Date(timeIntervalSince1970: $0) } }
    /// Seconds between reads of the accounts' usage while a conversation waits on a limit: a limit the person
    /// reset by hand is seen this soon. `KILO_LIMIT_POLL` for a check.
    static let poll = Double(ProcessInfo.processInfo.environment["KILO_LIMIT_POLL"] ?? "") ?? 120
    /// Conversations whose turn a limit stopped with no account free: each goes on by itself, under the first
    /// account free again, with the words it was given. `stalled.json` in the state folder.
    /// Tabs whose run ended on its own, with the reason: they show as Stopped until a run starts again.
    private var stopped: [String: (at: Double, reason: String)] = [:]
    private var stalled: [String: Stall] = Headless.load([String: Stall].self, "stalled.json") ?? [:]
    /// The long waits of idle tabs on work in the background, by tab: `waits.json` in the state folder, so a restart
    /// of kilod neither forgets a wait's clock nor tells it again (`checkWaits`).
    private var waits: [String: Wait] = Headless.load([String: Wait].self, "waits.json") ?? [:]
    /// Fires when the soonest limit lifts, while anything is stalled: a matter of time, so a timer.
    private var resumeTimer: DispatchSourceTimer?
    private let resuming = DispatchQueue(label: "kilod.resume")
    /// The tabs whose limit is being handled now: a second notice of the same refusal waits its turn and then
    /// finds it handled. Read under the lock.
    private var limiting: Set<String> = []
    /// The ids of messages the phone sent that were handed on, the latest last: one that arrives again is taken
    /// once. `taken.json` in the state folder.
    private var taken: [String] = Headless.load([String].self, "taken.json") ?? []
    /// The ids messages were sent with, by the id the transcript keeps them under (`kilo_taken`), newest last:
    /// the conversation is read back under the sender's ids. `aliases.json` in the state folder.
    private var aliases: [[String]] = Headless.load([[String]].self, "aliases.json") ?? []

    struct Stall: Codable {
        /// The account the limit stopped it under.
        var account: String
        /// When the soonest limit lifts, in seconds since 1970: what the phone shows.
        var until: Double
        /// The words it goes on with, and their id, the one the transcript names as the retry.
        var words: String?
        var again: String?
    }

    /// `claude-as`, which runs Claude Code as one of the accounts; `ZYX_CLAUDE_AS` names another, for a check.
    /// Whether a conversation can be taken back to an earlier message: not in the interactive mode.
    static let rewinds = false
    /// `kilo-tui`, beside kilod: what each tab runs. `ZYX_TUI` names another, for a check.
    /// The permission mode every Claude Code tab starts in: the host's `KILO_PERMISSION_MODE`, `bypassPermissions`
    /// when unset. Nil for a value Claude Code does not document: kilod then refuses to start (`claim`).
    public static let permissionMode = PermissionMode.parse(ProcessInfo.processInfo.environment["KILO_PERMISSION_MODE"])
    static let tui = ProcessInfo.processInfo.environment["ZYX_TUI"].flatMap { $0.isEmpty ? nil : $0 }
        ?? (Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("kilo-tui").path
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/kilo-tui").path)
    static let claudeAs = ProcessInfo.processInfo.environment["ZYX_CLAUDE_AS"].flatMap { $0.isEmpty ? nil : $0 }
        ?? FileManager.default.homeDirectoryForCurrentUser.path + "/.local/bin/claude-as"

    /// Keeps the limits. Must hold the lock.
    private func keepLimits() {
        Self.save(limited.mapValues(\.timeIntervalSince1970), "limited.json")
        Self.save(scoped.mapValues { $0.mapValues(\.timeIntervalSince1970) }, "scoped.json")
    }

    /// What is known of an account's limits. Must hold the lock.
    private func usage(_ account: String) -> Usage {
        Usage(all: limited[account], models: scoped[account] ?? [:])
    }

    /// The model a conversation runs now, as its account's limits name it; nil for Claude Code's default. Must hold
    /// the lock.
    private func model(of id: String?) -> String? {
        id.flatMap { picked[$0]?.running }
    }

    /// Keeps a phone's message id as handed on. Must hold the lock.
    private func remember(_ id: String) {
        taken = Array((taken + [id]).suffix(300))
        Self.save(taken, "taken.json")
    }

    /// The first account free now for `model` by what is known, other than `but`: neither the account nor that
    /// model's own share is at its limit. Must hold the lock.
    private func free(but: String? = nil, for model: String? = nil) -> String? {
        Self.accounts.first { $0 != but && usage($0).free(for: model) }
    }

    /// When the soonest account frees for `model`. Must hold the lock.
    private func soonest(for model: String?) -> Date? {
        Self.accounts.compactMap { usage($0).lifts(for: model) }.min()
    }

    /// Reads the usage of every account, `refused` too, and keeps what each says: before a conversation moves, so it
    /// never moves to an account already at its limit, and while one waits, so a limit reset by hand is seen. An
    /// account whose usage could not be read keeps what was known of it; nothing is read again at once for it. For
    /// `refused`, whose refusal just came, a read that shows no limit for `model` leaves the refusal's own limit.
    /// Must not hold the lock: each read starts Claude Code, which sends nothing to a model.
    private func readLimits(refused: String? = nil, model: String? = nil) {
        let all = Self.accounts
        let found = NSLock()
        nonisolated(unsafe) var read: [String: Usage] = [:]
        DispatchQueue.concurrentPerform(iterations: all.count) { i in
            guard let said = Account.limit(of: all[i], claudeAs: Self.claudeAs) else { return }
            found.lock(); read[all[i]] = said; found.unlock()
        }
        let unknown = all.filter { read[$0] == nil }
        if !unknown.isEmpty { Self.log("limit: usage not read for \(unknown.count) account(s); kept as known") }
        guard !read.isEmpty else { return }
        lock.lock()
        for (account, said) in read.sorted(by: { $0.key < $1.key }) {
            Self.log("limit: \(account) read: \(said.all == nil ? "free" : "held until \(Self.when(said.all!))")"
                + (said.models.isEmpty ? "" : ", held for \(said.models.keys.sorted().joined(separator: ", "))"))
            if account == refused, said.free(for: model) { continue }
            limited[account] = said.all
            scoped[account] = said.models.isEmpty ? nil : said.models
        }
        keepLimits()
        lock.unlock()
    }

    /// A time for the person, in Taiwan's hours: "12-10 16:00".
    static func when(_ date: Date) -> String {
        let format = DateFormatter()
        format.timeZone = TimeZone(identifier: "Asia/Taipei")
        format.dateFormat = Calendar.current.isDate(date, inSameDayAs: Date()) ? "HH:mm" : "MM-dd HH:mm"
        return format.string(from: date)
    }

    /// A tab's name for a notice: the start of its first words. Must hold the lock.
    private func named(_ id: String) -> String {
        let said = file(id).map { self.name(of: $0.0, changed: $0.1) } ?? ""
        let words = said.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return "\(words.prefix(24))(id \(id.prefix(8)))"
    }
    /// The changes of account made in the conversations, the latest last: what the phone shows as one line in
    /// place of a turn sent again. `switches.json` in the state folder.
    private var switched: [AccountSwitch] = Headless.load([AccountSwitch].self, "switches.json") ?? []
    /// Control requests that wait for Claude Code's answer, and the answers that came.
    private var waiting: [String: (run: Run, done: DispatchSemaphore)] = [:]
    private var answered: [String: [String: Any]] = [:]
    /// What the person picked for a conversation: given again to each Claude Code started for it.
    private var picked: [String: Picked] = Headless.load([String: Picked].self, "picked.json") ?? [:]

    struct Picked: Codable {
        /// The model the person wants for this conversation.
        var model: String?
        /// The model that pick stands for, as Claude Code named it then.
        var resolved: String?
        var effort: String?
        var plugins: [String: Bool]?
        /// The model it runs now instead, because the wanted one needs credits the account ran out of.
        var fallback: String?
        /// When it fell back, in seconds since 1970.
        var fellBack: Double?
        /// The model Claude Code runs for it now.
        var running: String? { fallback ?? model }
    }

    /// Changes what was picked for one conversation and keeps it. The file is read first and only this
    /// conversation's entry changes: an edit made to the file by hand, or by another way in, is not written over.
    /// Must hold the lock.
    private func pick(_ id: String, _ edit: (inout Picked) -> Void) {
        var all = Self.load([String: Picked].self, "picked.json") ?? picked
        var kept = all[id] ?? Picked()
        edit(&kept)
        all[id] = kept
        if Self.save(all, "picked.json") { picked = all } else { picked[id] = kept }
    }

    /// The first account not at its limit; when all are, the one whose limit lifts first. Must hold the lock.
    private func account(after current: String? = nil, for model: String? = nil) -> String? {
        guard !Self.accounts.isEmpty else { return nil }
        if let free = free(for: model) { return free }
        return Self.accounts.min { (usage($0).lifts(for: model) ?? .distantPast) < (usage($1).lifts(for: model) ?? .distantPast) }
    }
    /// Where the conversations of the home folder are kept.
    static var folder: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return account.appendingPathComponent("projects")
            .appendingPathComponent(home.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ".", with: "-"))
    }

    /// A question Claude Code waits on before a tool.
    struct Ask {
        let request: String
        let tool: String
        let input: [String: Any]
        /// For AskUserQuestion: the questions, and the answers given so far.
        var questions: [[String: Any]] = []
        var answers: [String: String] = [:]
        /// The question as Claude Code asked it, for a client that attaches while it waits.
        var line = Data()
        /// A form for secrets, asked through the socket rather than by Claude Code: their values go to the store,
        /// and only their names back to the one who asked.
        var secret: Secret?
    }

    /// Secrets the home conversation asks the person for.
    struct Secret {
        let title: String
        /// The names they are kept under, and what each is called on the phone.
        let fields: [(name: String, label: String)]
        let done: @Sendable (Kept) -> Void
    }

    /// What became of a form for secrets.
    public enum Kept: Sendable {
        case stored([String])
        case declined
        case failed(String)
    }

    final class Run: @unchecked Sendable {
        /// The conversation, which Claude Code may change (`/clear`): the host follows it. Read under the lock.
        var id: String
        /// kilo-tui's process id.
        var pid: pid_t
        /// Set when this kilod started kilo-tui; nil for one it took over after a restart (`adopt`).
        let process: Process?
        /// Its own cgroup, when kilod may make one.
        var group: String?
        /// The conversation Claude Code was started with `--resume` on; nil for a new one. Stays when `id` moves.
        var began: String?
        /// The link to kilo-tui: a socket, which outlives this kilod.
        var input: FileHandle
        let writing = NSLock()
        /// The account it runs under; nil for `ZYX_CLAUDE`.
        var account: String?
        /// Codex runs in it: no Claude account, limit or model policy is about it.
        var codex = false
        /// The permission mode its Claude Code runs in, as kilo-tui says in `kilo_link`; nil for Codex.
        var mode: String?
        /// When Codex takes turns again, in ms, after one ran into its limit; nil once another message is sent.
        var quota: Double?
        /// The person's last message as it went to Claude Code, pictures included, sent again under the next
        /// account when this one hits its limit.
        var last: Data?
        /// Claude has answered or used a tool since those words: sending them again would do the work twice.
        var spoke = false
        var working = false
        var ask: Ask?
        var since = Date().timeIntervalSince1970 * 1000
        /// The id of the `initialize` this host sent, and Claude Code's answer to it, kept for clients that attach.
        let hello = UUID().uuidString
        var greeting: [String: Any]?
        /// The attached clients whose `initialize` waits for that answer, with the id each asked under.
        var greeted: [(client: Client, id: String)] = []
        /// The questions already answered or left behind: a second answer to one is not passed on.
        var settled: Set<String> = []
        /// The work it runs in the background, from its last `background_tasks_changed`, and that line itself: a
        /// client that attaches later hears it again, since Claude Code says it only when the list changes.
        var tasks: [RemoteTask] = []
        var tasksLine: Data?
        /// The words its last turn ended with, for the notice that it stopped.
        var said = ""
        /// The words of its last turn that ended with any, kept when a later turn ends with none (a task's notice
        /// read with no answer): the notice that it stopped tells these.
        var lastWords = ""
        /// When its last stop began (a turn ended, or its background work ended while it was idle), in ms: the
        /// stop home hears of. Set by nothing else, so a later wordless result does not cancel the notice.
        var stopAt: Double?
        /// The `stopAt` home was last told of: one stop is told once.
        var toldStop: Double?
        /// How many tasks a restart of Claude Code ended under it: they will never send a notice.
        var cut = 0
        /// When Claude Code last took a task's notice of its end as a turn of its own, and when Claude last answered
        /// in it, in ms: a tab that was handed a notice and has not answered since is not stopped yet.
        var heardAt: Double?
        var spokeAt: Double?
        /// How the background work that ended last ended, for the notice of a tab that still says it waits.
        var lastEnded: Ended?
        /// When a limit last refused it: its stop is told as the limit, not as a stop.
        var limitedAt: Double?
        /// When a change of account started this run, in seconds since 1970: another change waits for `moveGap` after.
        var movedAt: Double?
        /// Its end was handled (by Foundation's termination handler or by `watchRuns`): handled once.
        var ended = false
        init(id: String, pid: pid_t, process: Process?, input: FileHandle) {
            self.id = id
            self.pid = pid
            self.process = process
            self.input = input
        }
        /// Ends the link: whoever reads it hears its end. It is closed by `drop`, once nothing reads it.
        func hangUp() {
            writing.lock(); defer { writing.unlock() }
            guard linked else { return }
            shutdown(input.fileDescriptor, Int32(SHUT_RDWR))
        }
        /// Closes the link, once: a run may outlive its end (Foundation on Linux keeps a `Process`, and all its
        /// termination handler holds), so its link is never left to go with it. Never while `listen` reads it.
        func drop() {
            writing.lock(); defer { writing.unlock() }
            guard linked else { return }
            linked = false
            try? input.close()
            input = FileHandle.nullDevice
        }
        /// Takes the link to kilo-tui.
        func link(_ handle: FileHandle) {
            writing.lock(); defer { writing.unlock() }
            input = handle
            linked = true
        }
        /// Whether `input` is a link of this run's own, still open.
        private(set) var linked = false
        /// Whether kilo-tui still runs.
        var alive: Bool {
            if let process { return process.isRunning && !Proc.zombie(pid) }
            return kill(pid, 0) == 0 && !Proc.zombie(pid)
        }
        /// Waits for kilo-tui to go: its parent's wait when kilod started it, a look every tenth of a second when not.
        func waitExit(within seconds: TimeInterval = 10) {
            if let process { process.waitUntilExit(); return }
            let end = Date().addingTimeInterval(seconds)
            while alive && Date() < end { usleep(100_000) }
        }
    }

    // MARK: Listing

    /// The open tabs, in order: what every client lists.
    public func list() -> [RemoteSession] {
        lock.lock(); defer { lock.unlock() }
        return tabs.map { tab in
            let kept = file(tab.id)
            let said = kept.map { self.name(of: $0.0, changed: $0.1) } ?? ""
            let title = said.isEmpty ? "新 session" : said
            var one: RemoteSession
            if let run = runs[tab.id] { one = session(tab.id, run: run, name: title) }
            else if let stall = stalled[tab.id] { one = limitedSession(tab.id, name: title, stall: stall) }
            else if let stop = stopped[tab.id] { one = stoppedSession(tab.id, name: title, stop: stop) }
            else {
                one = RemoteSession(id: tab.id, name: title, status: "Idle", working: false,
                                    waiting: false, since: kept.map { $0.1.timeIntervalSince1970 * 1000 } ?? tab.opened)
            }
            // Home's last words may be a quiet turn's, not for the person: its row shows none.
            if tab.id != homeID, let kept, let last = titles[kept.0.path]?.last, !last.isEmpty { one.said = last }
            one.engine = tab.engine
            one.was = tab.was
            // The mode the tab's Claude Code runs in, or will start in.
            one.permissionMode = tab.engine == nil ? runs[tab.id]?.mode ?? Self.permissionMode : nil
            return one
        }
    }

    /// The latest conversations in the home folder with no tab open, newest first: what a tab may be opened on.
    public func history(limit: Int = 30) -> [RemoteSession] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "jsonl" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        lock.lock(); defer { lock.unlock() }
        var found: [RemoteSession] = []
        for (url, changed) in files where found.count < limit {
            let id = url.deletingPathExtension().lastPathComponent
            guard id == id.lowercased(), !open(id) else { continue }
            let title = name(of: url, changed: changed)
            // A conversation with nothing said in it is no conversation to come back to.
            guard !title.isEmpty else { continue }
            var one = RemoteSession(id: id, name: title, status: "Idle", working: false, waiting: false,
                                    since: changed.timeIntervalSince1970 * 1000)
            one.engine = Self.engine(of: id)
            found.append(one)
        }
        return found
    }

    /// The conversations whose Claude Code runs now: following one of these starts nothing.
    public func live() -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        return Set(runs.keys)
    }

    private func session(_ id: String, run: Run, name: String) -> RemoteSession {
        // Stopped by a limit with no account free: neither working nor idle, and when it goes on.
        if let stall = stalled[id] { return limitedSession(id, name: name, stall: stall) }
        // A turn done with work still running in the background is waiting on that work, not idle.
        if !run.working, let quota = run.quota, quota > Date().timeIntervalSince1970 * 1000 { return limitedSession(id, name: name, until: quota) }
        let background = run.ask == nil && !run.working && !run.tasks.isEmpty
        let count = run.tasks.count
        let status = run.ask != nil ? "Needs you" : run.working ? "Working"
            : background ? "Waiting on \(count) task\(count == 1 ? "" : "s")" : "Idle"
        return RemoteSession(id: id, name: name, status: status, working: run.working && run.ask == nil,
                             waiting: run.ask != nil, background: background, since: run.since)
    }

    private func stoppedSession(_ id: String, name: String, stop: (at: Double, reason: String)) -> RemoteSession {
        var one = RemoteSession(id: id, name: name, status: "Stopped", working: false, waiting: false, since: stop.at)
        one.problem = stop.reason
        return one
    }

    private func limitedSession(_ id: String, name: String, stall: Stall) -> RemoteSession {
        limitedSession(id, name: name, until: stall.until * 1000)
    }

    private func limitedSession(_ id: String, name: String, until: Double) -> RemoteSession {
        var one = RemoteSession(id: id, name: name, status: "Limited", working: false, waiting: false, since: until)
        one.limited = until
        return one
    }

    public func session(_ id: String) -> RemoteSession? {
        lock.lock(); defer { lock.unlock() }
        guard open(id) else { return nil }
        if let stall = stalled[id] { return limitedSession(id, name: file(id).map { name(of: $0.0, changed: $0.1) } ?? "新 session", stall: stall) }
        if let run = runs[id] {
            return session(id, run: run, name: file(id).map { name(of: $0.0, changed: $0.1) } ?? "新 session")
        }
        if let stop = stopped[id] { return stoppedSession(id, name: file(id).map { name(of: $0.0, changed: $0.1) } ?? "新 session", stop: stop) }
        // A tab with nothing said in it yet has no transcript: it is there all the same.
        guard let (url, changed) = file(id) else {
            return RemoteSession(id: id, name: "新 session", status: "Idle", working: false, waiting: false,
                                 since: opening(id) ?? 0)
        }
        let said = name(of: url, changed: changed)
        return RemoteSession(id: id, name: said.isEmpty ? "新 session" : said, status: "Idle", working: false,
                             waiting: false, since: changed.timeIntervalSince1970 * 1000)
    }

    /// The transcript of a conversation in the home folder, by an id that is a UUID.
    func file(_ id: String) -> (URL, Date)? {
        guard UUID(uuidString: id) != nil else { return nil }
        let url = Self.folder.appendingPathComponent("\(id.lowercased()).jsonl")
        guard let changed = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        else { return nil }
        return (url, changed)
    }

    /// The transcript of a conversation, by an id spelled as the list spells it.
    public func transcript(_ id: String) -> URL? {
        id == id.lowercased() ? file(id)?.0 : nil
    }

    /// What a transcript says about its name, from its first `read` bytes. A transcript only grows, so a change
    /// reads only what came after: a working tab's list once read the whole file again on every change, and kilod
    /// held a copy of each one (12-09: 1.17 GB after 2 hours with 7 tabs).
    struct Naming {
        var changed = Date.distantPast
        var read: UInt64 = 0
        var title = ""
        var first = ""
        var pictured = false
        /// The last sentence Claude wrote (`Transcript.lastSentence`), for the list of tabs.
        var last = ""
    }

    /// The name a person gave the conversation, else the start of its first message; one that began with
    /// pictures alone is named for them.
    private func name(of url: URL, changed: Date) -> String {
        var known = titles[url.path] ?? Naming()
        if known.changed != changed {
            known.changed = changed
            Self.naming(url, &known)
            titles[url.path] = known
        }
        var name = (known.title.isEmpty ? known.first : known.title).trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty, known.pictured { name = "照片" }
        return name
    }

    /// Reads what the transcript gained since `known.read`, a megabyte at a time, up to its last whole line. Only a
    /// line that may name the conversation is parsed: a `custom-title`, or a person's message while there is no first.
    static func naming(_ url: URL, _ known: inout Naming) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        // Shorter than what was read: written anew, so it is read from the start.
        if let size = try? handle.seekToEnd(), size < known.read { known = Naming(changed: known.changed) }
        guard (try? handle.seek(toOffset: known.read)) != nil else { return }
        var carry = Data()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            carry.append(chunk)
            guard let end = carry.lastIndex(of: 0x0A) else { continue }
            for line in carry[carry.startIndex..<end].split(separator: 0x0A) { take(line, &known) }
            known.read += UInt64(carry.distance(from: carry.startIndex, to: end) + 1)
            carry = Data(carry[carry.index(after: end)...])
        }
    }

    /// Cheap marks to skip a line before parsing it; the parse decides. Spacing in the JSON varies, so no `"type":`.
    private static let titleMark = Data(#""custom-title""#.utf8)
    private static let userMark = Data(#""user""#.utf8)
    private static let assistantMark = Data(#""assistant""#.utf8)
    private static let textMark = Data(#""text""#.utf8)

    private static func take(_ line: Data, _ known: inout Naming) {
        let titled = line.range(of: titleMark) != nil
        let said = known.first.isEmpty && line.range(of: userMark) != nil
        let wrote = line.range(of: assistantMark) != nil && line.range(of: textMark) != nil
        guard titled || said || wrote, let record = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { return }
        if record["type"] as? String == "assistant", let message = record["message"] as? [String: Any],
           message["model"] as? String != "<synthetic>", let blocks = message["content"] as? [[String: Any]] {
            let words = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
            let last = Transcript.lastSentence(words)
            if !last.isEmpty { known.last = last }
        }
        // The name Claude Code gives an account's copy is no name a person gave, and it writes it again every turn: it
        // never takes the place of the tab's own, which `carryTitle` writes into the copy.
        if record["type"] as? String == "custom-title", let named = record["customTitle"] as? String, !copyName(named) { known.title = named }
        if known.first.isEmpty, record["type"] as? String == "user", record["isMeta"] as? Bool != true,
           let message = record["message"] as? [String: Any] {
            let words = (message["content"] as? String)
                ?? (message["content"] as? [[String: Any]])?.first { $0["type"] as? String == "text" }?["text"] as? String
            if let words, !words.hasPrefix("<") { known.first = String(words.prefix(40)) }
            if (message["content"] as? [[String: Any]])?.contains(where: { $0["type"] as? String == "image" }) == true { known.pictured = true }
        }
    }

    /// Whether a title is the one Claude Code makes for a copy: "Branched session (Branch 12)", "… (Branch)".
    static func copyName(_ title: String) -> Bool {
        title.range(of: #"\(Branch( \d+)?\)$"#, options: .regularExpression) != nil
    }

    /// Writes the name conversation `old` had into its copy `new`, which comes without it. Only once the copy's file
    /// is there: one made here first would stop Claude Code. Written at once when it is, so the name is there before
    /// anybody hears of the new id: the shared pool took a second to come to it on a host with few processors, and
    /// the tab went by another name meanwhile (#322). Must hold the lock.
    private func carryTitle(from old: String, to new: String) {
        guard let (url, changed) = file(old) else { return }
        _ = name(of: url, changed: changed)
        guard let title = titles[url.path]?.title, !title.isEmpty,
              var line = try? JSONSerialization.data(withJSONObject: ["type": "custom-title", "customTitle": title, "sessionId": new])
        else { return }
        line.append(0x0A)
        let path = Self.folder.appendingPathComponent("\(new).jsonl").path
        let row = line
        if Transcript.append(row, to: path) { return }
        Thread.detachNewThread { [weak self] in
            let end = Date().addingTimeInterval(60)
            while Date() < end {
                usleep(200_000)
                if Transcript.append(row, to: path) { self?.changed(); return }
            }
            Self.log("title: tab=\(new) its name could not be kept")
        }
    }

    // MARK: Running

    /// Starts a new conversation in a new tab, the last one, and returns its id. `model` picks its model, as the
    /// person would in the conversation.
    /// `engine` is `codex` for a Codex tab; with none it is Claude Code's, as ever.
    public func create(model: String? = nil, engine: String? = nil) -> String? { create(model: model, home: false, engine: engine) }

    private func create(model: String?, home: Bool, engine: String? = nil) -> String? {
        let id = UUID().uuidString.lowercased()
        lock.lock()
        if home { newHome = id }
        let kept = commit(tabs + [Tab(id: id, opened: Date().timeIntervalSince1970 * 1000, engine: engine)])
        // Before it starts, so that its first answer already comes from that model.
        // A tab opened with no model named takes the policy's, like home.
        // The policy names Claude's models: a Codex tab runs on Codex's own default.
        if kept, engine == nil { pick(id) { $0 = Picked(model: model ?? policy.model, effort: policy.effort) } }
        lock.unlock()
        guard kept else { return nil }
        guard start(id, resume: false) else {
            lock.lock(); _ = commit(tabs.filter { $0.id != id }); lock.unlock()
            changed()
            return nil
        }
        changed()
        return id
    }

    // MARK: Home

    /// The home conversation, with its tab open: the one the zyx app shows, and the one that speaks first. It is
    /// the same one for as long as its transcript is kept: across a restart, a `/clear` (the id moves with it) and
    /// a closed tab (opened again here). A new one starts only when there is none, or nothing of it is left.
    public func home() -> RemoteSession? {
        homing.lock(); defer { homing.unlock() }
        lock.lock(); let kept = homeID; lock.unlock()
        if let kept {
            if let session = session(kept) { return session }
            if reopen(kept), let session = session(kept) { return session }
        }
        guard let id = create(model: nil, home: true) else { return nil }
        lock.lock()
        let saved = Self.save(homeRecord(id, past: Self.past(adding: kept)), "home.json")
        if saved { homeID = id }
        lock.unlock()
        // A pointer that could not be kept would start another home after a restart: say so by failing.
        return saved ? session(id) : nil
    }

    struct Quiet: Codable { let since: String }

    /// When this host began to keep the person from turns they did not begin (`Transcript.quiet`): kept on disk
    /// from its first start that did, so what Kilo said before, under the old way, stays as the person saw it.
    public static let quietSince: String = {
        if let kept = load(Quiet.self, "quiet.json") { return kept.since }
        let reader = ISO8601DateFormatter()
        reader.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let now = reader.string(from: Date())
        try? FileManager.default.createDirectory(at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let data = try? JSONEncoder().encode(Quiet(since: now)) { try? data.write(to: state.appendingPathComponent("quiet.json"), options: .atomic) }
        return now
    }()

    struct Open: Codable { let since: String }

    /// When this host began to show every text of a quiet turn, not only those marked `@Loki`: kept on disk from
    /// its first start that did, so the quiet turns before it keep showing only what was marked then.
    public static let openSince: String = {
        if let kept = load(Open.self, "open.json") { return kept.since }
        let reader = ISO8601DateFormatter()
        reader.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let now = reader.string(from: Date())
        try? FileManager.default.createDirectory(at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let data = try? JSONEncoder().encode(Open(since: now)) { try? data.write(to: state.appendingPathComponent("open.json"), options: .atomic) }
        return now
    }()

    /// The earlier home conversations kept in `home.json`, with `id` after them when it is one more.
    static func past(adding id: String?) -> [String]? {
        var past = load(Home.self, "home.json")?.past ?? []
        if let id, !past.contains(id) { past.append(id) }
        return past.isEmpty ? nil : past
    }

    /// The home conversation's transcripts, oldest first, ending with its own: what the zyx app reads as one.
    public func homeFiles(_ id: String) -> [URL] {
        guard isHome(id), let (current, _) = file(id) else { return [] }
        let past = (Self.load(Home.self, "home.json")?.past ?? []).filter { $0 != id.lowercased() }
        return past.compactMap { file($0)?.0 } + [current]
    }

    /// Whether this is the home conversation.
    public func isHome(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return homeID != nil && homeID == id.lowercased()
    }

    /// The home conversation as the person sees it while it is in a turn they did not begin: no turn under way.
    /// Nil when its last turn is theirs.
    public func quietHome(_ session: RemoteSession) -> RemoteSession? {
        guard session.working, isHome(session.id), let url = transcript(session.id),
              Transcript.endsQuiet(file: url, since: Self.quietSince) else { return nil }
        return Self.idle(session)
    }

    /// The session with no turn under way; a question it waits on still shows.
    public static func idle(_ session: RemoteSession) -> RemoteSession {
        RemoteSession(id: session.id, name: session.name, status: session.waiting ? session.status : "Idle", working: false,
                      waiting: session.waiting, background: session.background, since: session.since)
    }

    /// Sends the home conversation a message from kilod itself, wrapped so that it is never taken for the person's
    /// words: the turn it begins is quiet (`Transcript.quiet`): only Kilo's texts show, and the last paragraph of
    /// its last one becomes a notification. Held for later when home cannot take it now, as when a question waits there.
    public func notifyHome(_ text: String, from: String) -> Notified {
        let line = Transcript.internal(text, from: from)
        lock.lock()
        // Behind what already waits, so the messages arrive in the order they came.
        if held.isEmpty {
            lock.unlock()
            if let home = home(), send(line, to: home.id) { return .sent }
            lock.lock()
        }
        held.append(line)
        let kept = Self.save(held, "held.json")
        if !kept { held.removeLast() }
        lock.unlock()
        return kept ? .queued : .failed
    }

    /// Tells home of items of one kind (`key`, as new mail): sent at once when home is idle and nothing of that kind
    /// waits; otherwise gathered with what waits, so a busy home takes one message with every item, each once.
    public func notifyHome(_ head: String, from: String, gather key: String, items: [String]) -> Notified {
        lock.lock()
        var next = gathered[key] ?? Gathered(head: head, from: from, items: [])
        next.head = head
        next.from = from
        for item in items where !next.items.contains(item) { next.items.append(item) }
        let idle = homeID.map { runs[$0].map { !$0.working && $0.ask == nil } ?? true } ?? false
        if gathered[key] == nil, held.isEmpty, idle {
            lock.unlock()
            if let home = home(), send(Transcript.internal(next.text, from: from), to: home.id) { return .sent }
            lock.lock()
        }
        gathered[key] = next
        let kept = Self.save(gathered, "gathered.json")
        lock.unlock()
        holding.async { [weak self] in self?.flushHeld() }
        return kept ? .queued : .failed
    }

    /// What became of a message for home: taken now, held until home can take it, or lost.
    public enum Notified: Sendable { case sent, queued, failed }

    /// The ask home is answering now: the next turn of home that ends gives its words to it. Under the lock.
    private var asking: (id: String, at: Double)?
    /// The answers of asks, by id, the last 50; `""` is a turn that ended on an error. Under the lock, lost at a restart.
    private var answers: [(id: String, words: String)] = []
    /// The ids of Shortcuts calls told already, the last 200: a call that arrives again is told once. Under the lock.
    private var shortcutIDs: [String] = []

    /// A Shortcuts action's message, event or question, told to home as kilod's own words (`ShortcutCall.notice`).
    /// An ask goes only to a home that takes it now with nothing before it (idle, no question waiting, nothing
    /// held), so the turn it begins is its own and the words that turn ends with are its answer; otherwise it goes as
    /// a message and the answer shows in the chat (`busy`).
    public func shortcut(_ call: ShortcutCall) -> String {
        let id = call.id.lowercased()
        lock.lock()
        if shortcutIDs.contains(id) { lock.unlock(); return "sent" }
        shortcutIDs = Array((shortcutIDs + [id]).suffix(200))
        let free = homeID.map { home in runs[home].map { !$0.working && $0.ask == nil } ?? true } ?? false
            && held.isEmpty && (asking.map { Date().timeIntervalSince1970 - $0.at > 600 } ?? true)
        lock.unlock()
        let from = "iPhone 捷徑"
        if call.kind == .ask, free, let home = home() {
            lock.lock()
            asking = (id, Date().timeIntervalSince1970)
            lock.unlock()
            if send(Transcript.internal(call.notice(), from: from), to: home.id) { return "sent" }
            lock.lock()
            if asking?.id == id { asking = nil }
            lock.unlock()
        }
        // An ask home cannot take now still reaches it, with the same words: its answer shows in the chat.
        switch notifyHome(call.notice(waits: false), from: from) {
        case .failed: return "failed"
        case _ where call.kind == .ask: return "busy"
        case .sent: return "sent"
        case .queued: return "queued"
        }
    }

    /// An ask's answer, by its id.
    public func shortcutAnswer(_ id: String) -> ShortcutAnswer {
        lock.lock(); defer { lock.unlock() }
        if let answer = answers.last(where: { $0.id == id }) {
            return answer.words.isEmpty ? ShortcutAnswer(state: "failed") : ShortcutAnswer(state: "answered", answer: answer.words)
        }
        return asking?.id == id ? ShortcutAnswer(state: "waiting") : ShortcutAnswer(state: "unknown")
    }

    /// Sends home what was held for it, in order, once nothing waits on the person there. Stops at the first that
    /// does not go: the rest wait for the next change, or the next minute.
    private func flushHeld() {
        lock.lock()
        let now = Date().timeIntervalSince1970
        guard !held.isEmpty || !gathered.isEmpty, !flushing, now - heldFailed > 30, let id = homeID, runs[id]?.ask == nil
        else { lock.unlock(); return }
        flushing = true
        let lines = held
        // What gathers waits for a home that is not working, so it goes as one message.
        let kinds = runs[id]?.working == true ? [] : gathered.sorted { $0.key < $1.key }
        lock.unlock()
        var sent = 0
        for line in lines {
            guard send(line, to: id) else { break }
            sent += 1
        }
        var told: [(String, Int)] = []
        if sent == lines.count {
            for (key, kind) in kinds {
                guard send(Transcript.internal(kind.text, from: kind.from), to: id) else { break }
                told.append((key, kind.items.count))
            }
        }
        lock.lock()
        held.removeFirst(sent)
        Self.save(held, "held.json")
        // Items gathered while it was sent stay for the next time.
        for (key, count) in told {
            if let kind = gathered[key], kind.items.count > count {
                gathered[key]?.items.removeFirst(count)
            } else { gathered[key] = nil }
        }
        if !told.isEmpty { Self.save(gathered, "gathered.json") }
        if sent < lines.count || told.count < kinds.count { heldFailed = now }
        flushing = false
        lock.unlock()
    }

    /// Looks again every minute at what was held: a home that is not running hears of no change to start it.
    private func watchHeld() {
        let timer = DispatchSource.makeTimerSource(queue: holding)
        timer.schedule(deadline: .now() + 60, repeating: 60)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            Self.reapLeftOvers()
            self.lock.lock(); let waiting = !self.held.isEmpty || !self.gathered.isEmpty; self.lock.unlock()
            // Its tab opened again through `home()` if it was closed; sending starts its run.
            guard waiting, self.home() != nil else { return }
            self.flushHeld()
        }
        timer.resume()
        heldTimer = timer
    }

    /// How long a tab must stay idle before home is told it stopped: one that starts again within it only paused.
    static let settle: Double = Double(ProcessInfo.processInfo.environment["KILO_STOP_SETTLE"] ?? "") ?? 5

    /// How long a tab whose turn ended with background work still running must stay idle before home is told: a busy
    /// tab ends up to 9 turns an hour that way while it waits on CI (12-09), and each notice is a turn of home's.
    static let runningSettle: Double = Double(ProcessInfo.processInfo.environment["KILO_RUNNING_SETTLE"] ?? "") ?? 600

    /// Whether a change of a run's state (working, waiting on the person, background tasks) is a stop: a turn
    /// ended with nothing asked of the person, background work or not, or the background work ended while the tab
    /// was idle. A turn that ends while a task still runs is told too, with the count: a tab that finished its
    /// report and left one task running was never told (12-10).
    static func stops(before: (Bool, Bool, Int), after: (Bool, Bool, Int)) -> Bool {
        guard !after.0, !after.1 else { return false }
        return before.0 || (before.2 > 0 && after.2 == 0)
    }

    /// Tells home that a work tab stopped at `stamp`, if it is still the same stop: not working, nothing asked of
    /// the person, not told yet. The notice carries the start of the tab's last words, so home need not read its
    /// conversation for them.
    private func tellStop(_ run: Run, at stamp: Double) {
        lock.lock()
        let id = run.id
        guard runs[id] === run, open(id), homeID != nil, id != homeID, !run.working, run.ask == nil,
              run.stopAt == stamp, run.toldStop != stamp, stalled[id] == nil,
              (run.limitedAt ?? 0) < stamp - 60_000,
              // A turn that ended at a limit is told as the limit, by `lookAgain`; Codex's by `kilo_quota`.
              run.quota == nil, run.codex || !Self.atLimit(run.said) else { lock.unlock(); return }
        // Handed a task's notice and not answered yet: its answer may only not be written yet. Looked at again.
        if let left = Self.holdBack(heard: run.heardAt, spoke: run.spokeAt, now: Date().timeIntervalSince1970 * 1000) {
            lock.unlock()
            Self.log("stop: tab=\(id) was handed a notice, not answered yet; looking again in \(Int(left)) s")
            notices.asyncAfter(deadline: .now() + left + 1) { [weak self] in self?.tellStop(run, at: stamp) }
            return
        }
        run.toldStop = stamp
        let said = run.lastWords.trimmingCharacters(in: .whitespacesAndNewlines)
        let tasks = run.tasks.count, cut = run.cut, ended = run.lastEnded
        let unanswered = run.heardAt.map { $0 >= (run.spokeAt ?? 0) } ?? false
        lock.unlock()
        let name = session(id)?.name.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        let kind = Self.stopKind(said: said, tasks: tasks, cut: cut)
        // Read off the lock: why the wait it says it is in ended.
        let why = kind == .stalled ? Self.endedWords(ended, lastLine: Self.lastLine(of: ended?.file)) : nil
        if unanswered { Self.log("stop: tab=\(id) handed a notice \(Int(Self.heardGrace)) s ago and never answered it") }
        // A made-up task's tab: home's words reach the person's phone, so its stops stay in the log.
        if Self.isTest(name) { return Self.log("stop: tab=\(id) a test tab, not told (\(kind))") }
        // An idle tab with work in the background is the long-wait check's (`checkWaits`): it asks the tab first,
        // and home hears of the wait once, only when it goes on with nothing new.
        if kind == .running { return Self.log("stop: tab=\(id) idle with \(tasks) task(s) running, left to the wait check") }
        Self.log("stop: tab=\(id) told home (\(kind), \(tasks) task(s) running)")
        _ = notifyHome(Self.stopNotice(name: name, id: id, said: said, tasks: tasks, cut: cut, why: why), from: "kilod")
    }

    /// Whether a tab is a check's: its title starts with `test:`, or with `#<n> test:` as kilo-tasks names a test
    /// task's tab.
    static func isTest(_ name: String) -> Bool {
        name.range(of: #"^(#\d+ )?test:"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// How a background task ended, from its notice: what it was, its status, Claude Code's summary (a shell's
    /// exit code) and the file its output went to.
    struct Ended {
        var description: String
        var status: String
        var summary: String?
        var file: String?
    }

    /// How long a tab handed a task's notice may take to answer it before its stop is told: Claude Code writes a
    /// turn's first answer to the transcript only once it is whole, seconds after the notice, so 5 seconds told
    /// home of 14 tabs (12-12 and 12-13) that were already at work on their notice.
    static let heardGrace: Double = Double(ProcessInfo.processInfo.environment["KILO_HEARD_GRACE"] ?? "") ?? 120

    /// How many more seconds to hold a stop back: while the tab was handed a notice at `heard` (ms) and has not
    /// answered since (`spoke`), for up to `heardGrace` after it. Nil when the stop is to be told now.
    static func holdBack(heard: Double?, spoke: Double?, now: Double, grace: Double = heardGrace) -> Double? {
        guard let heard, heard >= (spoke ?? 0) else { return nil }
        let left = grace - (now - heard) / 1000
        return left > 0 ? left : nil
    }

    /// The words that say how the work a stalled tab waited on ended: its notice's summary and its output's last line.
    static func endedWords(_ ended: Ended?, lastLine: String?) -> String? {
        guard let ended else { return nil }
        var words = "最後結束的背景工作：" + (ended.summary ?? "\(ended.description)(\(ended.status))")
        if let line = lastLine?.trimmingCharacters(in: .whitespacesAndNewlines), !line.isEmpty {
            words += "\n輸出最後一行：" + String(line.prefix(200))
        }
        return words
    }

    /// The last line with words in a task's output file, read from its end.
    static func lastLine(of path: String?) -> String? {
        guard let path, let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 4096 ? size - 4096 : 0)
        let text = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
        return text.split(whereSeparator: \.isNewline).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init)
    }

    /// What kind of stop a work tab made, from what kilod knows of it.
    enum StopKind: String { case done, running, cut, stalled }

    static func stopKind(said: String, tasks: Int, cut: Int) -> StopKind {
        if tasks > 0 { return .running }
        if cut > 0 { return .cut }
        return waitsOnNothing(said) ? .stalled : .done
    }

    /// Whether a tab's last words say it waits on something in the background (CI, a task, a notice): with no task
    /// running, nothing will wake it. A tab that waits on a timer of its own (`ScheduleWakeup`) is not.
    static func waitsOnNothing(_ said: String) -> Bool {
        let text = said.lowercased()
        if text.contains("wakeup") || text.contains("喚醒") { return false }
        let marks = [#"等[^。\n]{0,16}(ci|跑完|通知|結果|回來|完成|背景)"#, #"(ci|ci-wait)[^。\n]{0,12}(跑完|在跑|還在)"#,
                     #"收到通知"#, #"背景(在)?(跑|等)"#,
                     #"\bwaiting (for|on)\b"#, #"\bwait(s)? (for|on) (ci|the|it|them|codex|a |an )"#,
                     #"\bonce (ci|it|the checks?) (is|are|finish|pass)"#, #"\b(i|i'll|will) (get|be) notified\b"#]
        return marks.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    /// The notice home hears when a work tab stops.
    static func stopNotice(name: String, id: String, said: String, tasks: Int, cut: Int, why: String? = nil) -> String {
        let tab = "\(name.prefix(24))(id \(id))"
        let words = said.isEmpty ? "它最後沒有留話，去看它的對話記錄。"
            : "它最後說：\n" + String(said.prefix(400)) + (said.count > 400 ? "…" : "")
        switch stopKind(said: said, tasks: tasks, cut: cut) {
        case .running:
            return "分頁閒置中：\(tab)\n回合結束後已閒置 \(Int(runningSettle / 60)) 分鐘，還有 \(tasks) 個背景工作在跑；跑完它會自己接著做，停下時會再報。\n" + words
                + "\n不用回它，除非它問了你或做錯了。"
        case .cut:
            return "分頁的背景工作被中斷：\(tab)\nClaude Code 重新啟動，\(cut) 個背景工作跟著結束，不會再有完成通知，它會一直等。\n" + words
                + "\n回它：叫它重開等待或直接查結果。"
        case .stalled:
            return "分頁可能卡住：\(tab)\n它說在等，但沒有任何背景工作在跑，沒有東西會叫醒它。\n" + (why.map { $0 + "\n" } ?? "") + words
                + "\n回它：叫它確認在等什麼，重開等待或直接查結果。"
        case .done:
            return "分頁停下來了：\(tab)\n" + words + "\n做完且不再需要的分頁關掉;在等人或半途停的，回它。"
        }
    }

    /// How long an idle tab may wait on work in the background with nothing new before kilod asks it whether the
    /// wait can still end (`KILO_WAIT_NUDGE`, seconds), and how long after that, still with nothing new, before home
    /// is told once (`KILO_WAIT_TELL`). A wait with no deadline whose condition can never come true looked the same
    /// as a healthy one, for 100 minutes (12-14, zyx-tw/app#286).
    static let waitNudge: Double = Double(ProcessInfo.processInfo.environment["KILO_WAIT_NUDGE"] ?? "") ?? 1800
    static let waitTell: Double = Double(ProcessInfo.processInfo.environment["KILO_WAIT_TELL"] ?? "") ?? 1800

    /// One idle tab's wait on work in the background.
    struct Wait: Codable, Equatable {
        /// The ids of the work it waits on, sorted: other work is another wait.
        var tasks: [String]
        /// When it was first seen, in seconds since 1970.
        var since: Double
        /// Since when the tab has been idle with nothing new.
        var quiet: Double
        /// When kilod asked it about this wait; asked once.
        var nudged: Double?
        /// Whether home was told of this wait; told once.
        var told = false
    }

    enum WaitStep: Equatable { case none, nudge, tell }

    /// What a look at a tab's wait does: the tab is asked once it has been quiet for `waitNudge`, and home is told
    /// once the tab stays quiet for `waitTell` more (an answer of its own starts that count again). A tab that works
    /// or asks the person is not quiet; one whose work ended, or changed, waits no more, or anew.
    static func waitStep(_ wait: inout Wait?, tasks: [String], busy: Bool, now: Double,
                         nudgeAfter: Double = waitNudge, tellAfter: Double = waitTell) -> WaitStep {
        guard !tasks.isEmpty else { wait = nil; return .none }
        var one = wait?.tasks == tasks ? wait! : Wait(tasks: tasks, since: now, quiet: now)
        defer { wait = one }
        if busy { one.quiet = now; return .none }
        guard let nudged = one.nudged else {
            if now - one.quiet >= nudgeAfter { one.nudged = now; return .nudge }
            return .none
        }
        if !one.told, now - max(one.quiet, nudged) >= tellAfter { one.told = true; return .tell }
        return .none
    }

    /// The words kilod sends a tab whose wait has gone on with nothing new.
    static func waitNudgeWords(minutes: Int, tasks: [String]) -> String {
        "你的背景等待已經 \(minutes) 分鐘沒有新動靜：\(tasks.joined(separator: "、"))。\n"
            + "先確認它等的條件還能成立：能就繼續等，不能就停掉它、直接查結果。要 Loki 決定或動手就用 task_wait。\n"
            + "沒有期限的等待改用 `wait-until --timeout <期限> -- <條件>`。"
    }

    /// The notice home hears when a tab kilod asked about its wait still waits with nothing new.
    static func waitNotice(name: String, id: String, minutes: Int, tasks: [String], said: String) -> String {
        let words = said.isEmpty ? "它最後沒有留話，去看它的對話記錄。"
            : "它最後說：\n" + String(said.prefix(400)) + (said.count > 400 ? "…" : "")
        return "分頁等太久：\(name.prefix(24))(id \(id))\n背景等待已 \(minutes) 分鐘沒有新動靜，kilod 問過它 1 次，它還在等："
            + tasks.joined(separator: "、") + "。\n" + words + "\n回它：叫它說明在等什麼，或停掉等待直接查結果。"
    }

    /// Looks at each work tab's wait on work in the background (`waitStep`), every 10 seconds with `watchRuns`.
    private func checkWaits(_ all: [Run]) {
        let now = Date().timeIntervalSince1970
        lock.lock()
        var steps: [(run: Run, step: WaitStep, wait: Wait, tasks: [String], said: String)] = []
        let before = waits
        var live = Set<String>()
        for run in all where !run.ended && runs[run.id] === run && run.id != homeID {
            live.insert(run.id)
            var wait = waits[run.id]
            let step = Self.waitStep(&wait, tasks: run.tasks.map(\.id).sorted(),
                                     busy: run.working || run.ask != nil || stalled[run.id] != nil, now: now)
            waits[run.id] = wait
            if step != .none, let wait {
                steps.append((run, step, wait, run.tasks.map { $0.description.isEmpty ? $0.id : $0.description },
                              run.lastWords.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
        for id in waits.keys where !live.contains(id) { waits[id] = nil }
        if waits != before { Self.save(waits, "waits.json") }
        lock.unlock()
        for (run, step, wait, tasks, said) in steps {
            let id = run.id
            let minutes = Int((now - wait.quiet) / 60)
            switch step {
            case .nudge:
                let sent = send(Transcript.internal(Self.waitNudgeWords(minutes: minutes, tasks: tasks), from: "kilod"), to: id)
                Self.log("wait: tab=\(id) quiet \(minutes) min on \(tasks.count) task(s); asked it\(sent ? "" : ", not delivered")")
            case .tell:
                let name = session(id)?.name.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
                let total = Int((now - wait.since) / 60)
                if Self.isTest(name) { Self.log("wait: tab=\(id) a test tab still waiting after it was asked, not told"); continue }
                Self.log("wait: tab=\(id) still waiting after it was asked; told home")
                _ = notifyHome(Self.waitNotice(name: name, id: id, minutes: total, tasks: tasks, said: said), from: "kilod")
            case .none: break
            }
        }
    }

    /// Words sent again, under a fresh id: the transcript names that record, and only it, as the retry.
    static func again(_ line: Data?) -> (line: Data, uuid: String)? {
        guard let line, var object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
        let uuid = UUID().uuidString.lowercased()
        object["uuid"] = uuid
        return (try? JSONSerialization.data(withJSONObject: object)).map { ($0, uuid) }
    }

    /// A tab's turn hit `account`'s limit: after reading the usage of the accounts held at theirs (a limit kept
    /// here may have lifted early), it goes on under one free, or waits as Limited for the soonest to lift.
    /// Either way home hears of it now; with none free the person is pushed too, since home may be out as well.
    private func limit(_ run: Run, id: String, at account: String, until resets: Date, words: (line: Data, uuid: String)?) {
        lock.lock()
        guard !limiting.contains(id) else { lock.unlock(); Self.log("limit: tab=\(id) already being handled"); return }
        limiting.insert(id)
        lock.unlock()
        defer { lock.lock(); limiting.remove(id); lock.unlock() }
        lock.lock(); let wants = model(of: id); lock.unlock()
        readLimits(refused: account, model: wants)
        lock.lock()
        guard runs[id] === run, stalled[id] == nil else {
            lock.unlock(); Self.log("limit: tab=\(id) moved or stalled meanwhile, left as it is"); return
        }
        let name = named(id)
        // A run an account change just began moves again only after a pause: 2 accounts that refuse by turns would
        // otherwise pass a conversation between them as fast as each answer comes.
        if let at = run.movedAt, Date().timeIntervalSince1970 - at < Self.moveGap {
            let wait = Self.moveGap - (Date().timeIntervalSince1970 - at)
            lock.unlock()
            Self.log("limit: tab=\(id) moved \(Int(Self.moveGap - wait)) seconds ago, not again for \(Int(wait)) more")
            resuming.asyncAfter(deadline: .now() + wait + 1) { [weak self] in
                self?.limit(run, id: id, at: account, until: resets, words: words)
            }
            return
        }
        if let next = free(but: account, for: wants) {
            move(run, to: next, words: words?.line, again: words?.uuid)
            lock.unlock()
            Self.log("limit: tab=\(id) moved from \(account) to \(next)")
            _ = notifyHome("分頁 \(name) 在 \(account) 額度用完(\(Self.when(resets)) 恢復)，已換到 \(next) 繼續。", from: "kilod")
            return
        }
        let lifts = soonest(for: wants) ?? resets
        let firstStall = stalled.isEmpty
        stalled[id] = Stall(account: account, until: lifts.timeIntervalSince1970,
                            words: words.map { String(decoding: $0.line, as: UTF8.self) }, again: words?.uuid)
        Self.save(stalled, "stalled.json")
        run.working = false
        note(run)
        lock.unlock()
        changed()
        schedule()
        Self.log("limit: tab=\(id) stalled at \(account), every account held")
        // Home uses the same exhausted accounts. Asking it to relay this notice would refuse again.
        if firstStall {
            Self.personTold?("額度全用完，最早 \(Self.when(lifts)) 恢復，到時 Kilo 自動繼續。")
        }
    }

    /// Moves a conversation to another account: its Claude Code stops, one under `next` resumes it and gets
    /// `words`, whose id `again` the change keeps so the phone shows the retry as one line. Must hold the lock.
    private func move(_ run: Run, to next: String, words: Data?, again: String?) {
        let id = run.id
        runs[id] = nil
        // Kept, so the turn sent again reads as one change of account; the last few hundred are plenty.
        switched = Array((switched + [AccountSwitch(session: id, at: Date().timeIntervalSince1970 * 1000, account: next, again: again)]).suffix(500))
        Self.save(switched, "switches.json")
        // A question the old one asked goes with it.
        if let ask = run.ask { for client in clients[id.lowercased()] ?? [] { client.cancel(ask.request) } }
        // Only this opening of the tab goes on: one closed and opened again meanwhile starts afresh.
        let opened = opening(id)
        DispatchQueue.global().async { [weak self] in
            guard let self else { return }
            self.starting.lock(); defer { self.starting.unlock() }
            Self.stop(run)
            run.waitExit()
            // Words or an ending that came meanwhile decide: this takes the place only while it is empty.
            self.lock.lock()
            let free = self.runs[id] == nil && opened != nil && self.opening(id) == opened
            self.lock.unlock()
            guard free else { Self.log("limit: tab=\(id) not moved to \(next): another run took its place"); return }
            guard let fresh = self.start(id, resume: self.file(id) != nil, account: next, opened: opened) else {
                Self.log("limit: tab=\(id) could not start under \(next)"); return
            }
            self.lock.lock(); fresh.movedAt = Date().timeIntervalSince1970; self.lock.unlock()
            if let words {
                self.lock.lock(); fresh.working = true; fresh.last = words; self.lock.unlock()
                self.write(fresh, line: words)
                self.changed()
            }
        }
    }

    /// Seconds a run that an account change began waits before another change may move it.
    /// `KILO_MOVE_GAP` shortens it for a check.
    static let moveGap: TimeInterval = Double(ProcessInfo.processInfo.environment["KILO_MOVE_GAP"] ?? "") ?? 120

    /// Claude Code's words for a turn its account's limit refused: "You've hit your 5-hour limit · resets 5am".
    static func atLimit(_ said: String) -> Bool {
        let words = said.lowercased()
        return words.contains("hit your") && words.contains("limit")
    }

    /// Seconds after a turn ended at a limit before the tab is looked at again; `KILO_LIMIT_RECHECK` for a check.
    static let recheck = Double(ProcessInfo.processInfo.environment["KILO_LIMIT_RECHECK"] ?? "") ?? 20

    /// A turn ended at a limit a while ago. The tab's run, this one or the one that took its place, should be
    /// working under a free account or waiting as Limited. One idle under an account at its limit was missed
    /// (no `rate_limit_event`, or a move that did not start): it is handled now as that limit.
    private func lookAgain(_ refused: Run, id: String) {
        lock.lock()
        let now = Date()
        guard let run = runs[id], stalled[id] == nil, !limiting.contains(id), !run.working, run.ask == nil,
              let account = run.account,
              run === refused || (limited[account] ?? .distantPast) > now else { lock.unlock(); return }
        let resets = (limited[account] ?? .distantPast) > now ? limited[account]! : now.addingTimeInterval(3600)
        limited[account] = resets
        keepLimits()
        run.limitedAt = now.timeIntervalSince1970 * 1000
        let words = Self.again(run.spoke ? Self.message(Transcript.goOn) : run.last)
        lock.unlock()
        Self.log("limit: tab=\(id) idle under \(account) after a refused turn, handled now")
        limit(run, id: id, at: account, until: resets, words: words)
    }

    /// Sets the timer for the soonest limit to lift, while anything is stalled. Must not hold the lock.
    private func schedule() {
        lock.lock()
        // The soonest a stalled conversation's model is free somewhere; and no later than the next read of the usage,
        // which sees a limit the person reset by hand.
        let lifts = stalled.keys.compactMap { soonest(for: model(of: $0)) }.min() ?? Date().addingTimeInterval(600)
        let due = stalled.isEmpty ? nil : min(lifts.addingTimeInterval(Self.margin), Date().addingTimeInterval(Self.poll))
        lock.unlock()
        resuming.async { [weak self] in
            guard let self else { return }
            self.resumeTimer?.cancel()
            self.resumeTimer = nil
            guard let due else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.resuming)
            // A few seconds past the time given: Claude Code's own clock and the service's need not agree.
            timer.schedule(deadline: .now() + max(1, due.timeIntervalSinceNow))
            timer.setEventHandler { [weak self] in self?.goOnAfterLimit() }
            timer.resume()
            self.resumeTimer = timer
        }
    }

    /// Seconds past a limit's time before trying again; `KILO_LIMIT_MARGIN` for a check.
    static let margin = Double(ProcessInfo.processInfo.environment["KILO_LIMIT_MARGIN"] ?? "") ?? 10

    /// A limit lifted, or it is time to read the usage again: reads every account, and moves each stalled
    /// conversation to the first account free for its model, with its words; home hears once which went on.
    /// One with none free yet waits for the next time, with its words kept.
    private func goOnAfterLimit() {
        readLimits()
        lock.lock()
        guard !stalled.isEmpty else { lock.unlock(); return }
        var moved: [(name: String, account: String)] = []
        for (id, stall) in stalled {
            guard open(id) else { stalled[id] = nil; continue }
            guard let next = free(for: model(of: id)) else { continue }
            stalled[id] = nil
            moved.append((named(id), next))
            let words = stall.words.map { Data($0.utf8) }
            if let run = runs[id] {
                move(run, to: next, words: words, again: stall.again)
            } else {
                switched = Array((switched + [AccountSwitch(session: id, at: Date().timeIntervalSince1970 * 1000, account: next, again: stall.again)]).suffix(500))
                Self.save(switched, "switches.json")
                let opened = opening(id)
                DispatchQueue.global().async { [weak self] in
                    guard let self, let fresh = self.start(id, resume: self.file(id) != nil, account: next, opened: opened) else { return }
                    if let words { self.lock.lock(); fresh.working = true; fresh.last = words; self.lock.unlock(); self.write(fresh, line: words) }
                    self.changed()
                }
            }
        }
        Self.save(stalled, "stalled.json")
        let waiting = !stalled.isEmpty
        lock.unlock()
        changed()
        if waiting { schedule() }
        if !moved.isEmpty {
            let said = moved.map { "\($0.name) 換到 \($0.account)" }.joined(separator: "、")
            Self.log("limit: \(moved.count) tab(s) went on after a limit lifted")
            _ = notifyHome("額度恢復：\(said) 繼續。", from: "kilod")
        }
    }

    /// Starts Claude Code for this conversation, new or resumed. Must not hold the lock.
    private func start(_ id: String, resume: Bool) -> Bool {
        lock.lock()
        let account = engine(id) == nil ? account(for: model(of: id)) : nil
        lock.unlock()
        return start(id, resume: resume, account: account) != nil
    }

    /// What kilo-tui is started with. With no engine named it is Claude Code's, word for word what it was before there
    /// was another; Codex gets nothing that is Claude's: no account, settings folder or plugins.
    static func flags(id: String, engine: String?, projects: String, config: String, claudeAs: String, resume: Bool, account: String?,
                      model: String?, effort: String?, plugins: [String: Bool]?, voice: String?, note: String?, mcp: String?,
                      mode: String? = nil) -> [String] {
        var flags = ["--session", id, "--projects", projects]
        if let engine { flags += ["--engine", engine] } else { flags += ["--config", config, "--claude-as", claudeAs] }
        if resume { flags.append("--resume") }
        if engine == nil, let account { flags += ["--account", account] }
        if let model { flags += ["--model", model] }
        if let effort { flags += ["--effort", effort] }
        if engine == nil, let plugins, !plugins.isEmpty, let data = try? JSONSerialization.data(withJSONObject: plugins) {
            flags += ["--plugins", String(decoding: data, as: UTF8.self)]
        }
        if let voice { flags += ["--voice", voice] }
        if let note { flags += ["--note", note] }
        if let mcp { flags += ["--mcp", mcp] }
        if engine == nil, let mode { flags += ["--permission-mode", mode] }
        return flags
    }

    @discardableResult
    private func start(_ id: String, resume: Bool, account: String?, opened: Double? = nil) -> Run? {
        lock.lock()
        let at = resume ? rewound.removeValue(forKey: id) : nil
        let home = id == homeID || id == newHome
        lock.unlock()
        lock.lock()
        let kept = picked[id]
        let engine = engine(id)
        // A conversation with no pick of its own starts on the policy's model and effort, which are Claude's.
        let model = kept?.running ?? (engine == nil ? policy.model : nil)
        let effort = kept?.effort ?? (engine == nil ? policy.effort : nil)
        lock.unlock()
        // Claude Code's interactive mode, in a tmux of its own, spoken to through `kilo-tui` as `claude -p` was: the
        // plan counts the interactive mode's own requests (`cli`), never `-p`'s. What was picked for the conversation
        // (model, effort, plugins) is given at start; a change starts its Claude Code again with it.
        // Where Claude Code under the account says which conversation it is in: an account's own folder, else Claude Code's.
        let config = account.map(Self.folder(of:)) ?? Self.account.path
        // Read at each start: a change to the file is heard by the next run, with no restart of kilod.
        let voice = home && FileManager.default.isReadableFile(atPath: Self.homeVoice) ? Self.homeVoice : nil
        let flags = Self.flags(id: id, engine: engine, projects: Self.folder.path, config: config, claudeAs: Self.claudeAs, resume: resume,
                               account: account, model: model, effort: effort, plugins: kept?.plugins, voice: voice,
                               note: home ? nil : Self.workNote, mcp: home ? Self.homeMCP() : Self.kiloMCP,
                               mode: Self.permissionMode)
        if let at { Self.log("start: tab=\(id) cannot resume at \(at.prefix(8)) in the interactive mode; it goes on from its end") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.tui)
        process.arguments = flags
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        // Nothing goes over kilo-tui's standard streams: its link is a socket that outlives this kilod (`adopt`).
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        // kilo-tui's own lines go to kilod's log: they never hold a message's words.
        process.standardError = FileHandle.standardError
        let run = Run(id: id, pid: 0, process: process, input: FileHandle.nullDevice)
        run.account = account
        run.codex = engine == Self.codex
        run.mode = run.codex ? nil : Self.permissionMode
        run.began = resume ? id.lowercased() : nil
        process.terminationHandler = { [weak self] _ in self?.ended(run) }
        do { try process.run() } catch { return nil }
        run.pid = process.processIdentifier
        run.group = Self.group(for: run.pid)
        guard let link = Self.openLink(to: run.pid) else {
            Self.log("start: tab=\(id) kilo-tui gave no link")
            Self.stop(run)
            return nil
        }
        run.link(link)
        lock.lock()
        // The tab closed while this started, or was opened again: nothing is left running for this one.
        guard open(id), opened == nil || opening(id) == opened else { lock.unlock(); Self.stop(run); run.drop(); return nil }
        runs[id] = run
        stopped[id] = nil
        keepHome(id)
        lock.unlock()
        // kilo-tui starts Claude Code only after this first line, once it is in its cgroup.
        write(run, ["type": "control_request", "request_id": run.hello, "request": ["subtype": "initialize"]])
        listen(to: run)
        return run
    }

    /// Where kilo-tui keeps its sockets: tmux's, the hook's and the link's.
    static var tuiFolder: URL { state.appendingPathComponent("tui") }

    /// The link to the kilo-tui of process `pid`: its socket appears a moment after it starts.
    static func openLink(to pid: pid_t, within seconds: TimeInterval = 8) -> FileHandle? {
    #if os(Linux)
        let path = tuiFolder.appendingPathComponent("\(pid).link").path
        let end = Date().addingTimeInterval(seconds)
        repeat {
            // Close-on-exec: no child kilod starts holds a tab's link open.
            let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8)
            guard fd >= 0 else { return nil }
            guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { closeSocket(fd); return nil }
            withUnsafeMutableBytes(of: &address.sun_path) { raw in for (i, b) in bytes.enumerated() { raw[i] = b } }
            let done = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connectSocket(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            if done == 0 { return FileHandle(fileDescriptor: fd, closeOnDealloc: true) }
            closeSocket(fd)
            usleep(100_000)
        } while Date() < end && kill(pid, 0) == 0
        return nil
    
    #else
        // kilo-tui runs on Linux only: a Mac has no link to take.
        return nil
    #endif
    }

    /// Reads what kilo-tui says, a line at a time, until the link ends: then the run is over.
    private func listen(to run: Run, first: [Data] = []) {
        let reader = run.input
        Thread.detachNewThread { [weak self] in
            var pending = Data()
            func handle(_ line: Data) {
                if let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                    // The state first: a client that attaches between the two is told a waiting question once.
                    self?.take(event, in: run)
                    self?.pass(line, event, from: run)
                }
            }
            first.forEach(handle)
            while true {
                guard let chunk = reader.nextChunk(), !chunk.isEmpty else { break }
                pending.append(chunk)
                while let end = pending.firstIndex(of: 0x0A) {
                    let line = Data(pending[pending.startIndex..<end])
                    pending = Data(pending[pending.index(after: end)...])
                    handle(line)
                }
            }
            self?.ended(run)
            run.drop()
        }
    }

    /// The tabs whose kilo-tui a previous kilod left running, taken over by this one: a restart of kilod, or a new
    /// kilod, no longer stops a conversation. Before anything is served, so no second Claude Code starts on one.
    @discardableResult
    public func adopt() -> Set<String> {
    #if os(Linux)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: Self.tuiFolder.path) else { return [] }
        var taken: Set<String> = []
        for name in names.sorted() where name.hasSuffix(".link") {
            let path = Self.tuiFolder.appendingPathComponent(name).path
            guard let pid = pid_t(name.dropLast(5)), kill(pid, 0) == 0,
                  let raw = try? Data(contentsOf: URL(fileURLWithPath: "/proc/\(pid)/cmdline")) else { unlink(path); continue }
            let args = raw.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            guard args.first?.hasSuffix("kilo-tui") == true else { unlink(path); continue }
            let origin = args.firstIndex(of: "--session").flatMap { $0 + 1 < args.count ? args[$0 + 1].lowercased() : nil }
            let account = args.firstIndex(of: "--account").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
            guard let link = Self.openLink(to: pid, within: 2) else { Self.log("adopt: kilo-tui \(pid) gives no link"); continue }
            // Its first line says which conversation it is in now: `/clear` may have moved it while no kilod was here.
            var pending = Data()
            let deadline = Date().addingTimeInterval(3)
            var greeting: [String: Any]?
            var rest: [Data] = []
            while greeting == nil, Date() < deadline {
                var poll = pollfd(fd: link.fileDescriptor, events: Int16(POLLIN), revents: 0)
                guard Foundation.poll(&poll, 1, 500) > 0 else { continue }
                guard let chunk = link.nextChunk(), !chunk.isEmpty else { break }
                pending.append(chunk)
                while let end = pending.firstIndex(of: 0x0A) {
                    let line = Data(pending[pending.startIndex..<end])
                    pending = Data(pending[pending.index(after: end)...])
                    if greeting == nil, let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                       event["subtype"] as? String == "kilo_link" { greeting = event } else { rest.append(line) }
                }
            }
            lock.lock()
            let now = (greeting?["session_id"] as? String)?.lowercased()
            // By the conversation it is in, the one it started with, or one the tab had since it started.
            let tab = [now, origin].compactMap { $0 }.first { open($0) && runs[$0] == nil }
                ?? origin.flatMap { from in tabs.first { $0.was?.contains(from) == true && runs[$0.id] == nil }?.id }
            lock.unlock()
            guard let greeting, let tab else {
                Self.log("adopt: kilo-tui \(pid) has no open tab (\(now.map { String($0.prefix(8)) } ?? "no greeting")); stopped")
                let orphan = Run(id: origin ?? "", pid: pid, process: nil, input: link)
                orphan.link(link)
                orphan.group = Self.groups.map { "\($0)/run-\(pid)" }
                Self.stop(orphan)
                orphan.drop()
                continue
            }
            let run = Run(id: tab, pid: pid, process: nil, input: link)
            run.link(link)
            run.account = account
            run.codex = args.firstIndex(of: "--engine").map { $0 + 1 < args.count && args[$0 + 1] == Self.codex } ?? false
            run.group = Self.groups.map { "\($0)/run-\(pid)" }.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
            run.working = greeting["working"] as? Bool ?? false
            run.began = args.contains("--resume") ? origin : nil
            lock.lock()
            runs[tab] = run
            stopped[tab] = nil
            keepHome(tab)
            note(run)
            lock.unlock()
            // A conversation `/clear` moved on while no kilod was here: the tab follows it.
            if let now, now != tab { take(["type": "system", "subtype": "init", "session_id": now, "kilo_copy": greeting["kilo_copy"] as? Bool ?? false], in: run) }
            write(run, ["type": "control_request", "request_id": run.hello, "request": ["subtype": "initialize"]])
            listen(to: run, first: rest)
            taken.insert(run.id)
            Self.log("adopt: tab=\(run.id) kept running (kilo-tui \(pid), \(account ?? "default account"), \(run.working ? "working" : "idle"))")
        }
        adopted = taken
        if !taken.isEmpty { changed() }
        return taken
    
    #else
        return []
    #endif
    }
    /// The tabs `adopt` took over: a restart did not cut their work, so they are not told to go on.
    private var adopted: Set<String> = []

    /// False when the line did not reach Claude Code, as when it has stopped.
    @discardableResult
    private func write(_ run: Run, _ object: [String: Any]) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        return write(run, line: data)
    }

    /// A message from the person, as the line Claude Code reads: its words, or its blocks with pictures.
    private static func message(_ content: Any) -> Data? {
        try? JSONSerialization.data(withJSONObject: ["type": "user", "message": ["role": "user", "content": content]])
    }

    /// A run's process ended: its tab has no run, and whatever waited on it is told. Once per run, whether Foundation
    /// says so (`terminationHandler`) or `watchRuns` finds it ended first.
    private func ended(_ run: Run, status given: Int32? = nil) {
        lock.lock()
        if run.ended { lock.unlock(); return }
        run.ended = true
        // The conversation it ran last: `/clear` may have moved it on from the one it started with.
        let id = run.id
        let last = runs[id] === run
        if last { runs[id] = nil; keepHome(id) }
        // Not closed, moved or rewound (those take the run out first), and not a clean end of an idle one.
        let status = given ?? run.process.map { $0.isRunning ? 0 : $0.terminationStatus } ?? 0
        if last, open(id), status != 0 || run.working {
            let reason = status != 0 ? "kilo-tui exited with status \(status)" : "Claude Code stopped in the middle of a turn"
            stopped[id] = (Date().timeIntervalSince1970 * 1000, reason)
            Self.log("run: tab=\(id) stopped: \(reason)")
        }
        // Nothing answers what was asked of it any more.
        for wait in waiting.values where wait.run === run { wait.done.signal() }
        let unanswered = run.greeted
        run.greeted = []
        // A client in the middle of a turn would wait for its end for ever: it is told the turn failed.
        // When another run took the conversation over (a change of account), that one goes on instead.
        let watching = last && run.working && open(id) ? clients[id.lowercased()] ?? [] : []
        lock.unlock()
        // Whatever it left running goes with it.
        Self.stop(run)
        // The reader ends, and closes the link. Foundation lets go of the run, which it would hold for ever.
        run.hangUp()
        run.process?.terminationHandler = nil
        if last { changed() }
        for (client, asked) in unanswered { client.send(Self.refusal(asked, "The session has ended.")) }
        for client in watching {
            client.send(Self.line(["type": "result", "subtype": "error_during_execution", "is_error": true,
                                   "result": "Claude Code stopped.", "session_id": id]))
        }
    }

    /// Foundation told nothing of a `kilo-tui` that ended: its tab kept a run nothing read, and every message went
    /// into a pipe nobody emptied (the Kilo tab on 12-09: `kilo-tui` a zombie, `running` still listing the tab).
    /// Every 10 seconds each run is asked of the system; one that ended is reaped and handled as ended.
    private func watchRuns() {
        let timer = DispatchSource.makeTimerSource(queue: holding)
        timer.schedule(deadline: .now() + 10, repeating: 10)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock(); let all = Array(self.runs.values); self.lock.unlock()
            // One kilod took over has no child to wait for: the end of its link says it went.
            for run in all where !run.ended && run.process != nil {
                let pid = run.pid
                guard pid > 0, Proc.zombie(pid) else { continue }
                var status: Int32 = 0
                _ = waitpid(pid, &status, WNOHANG)
                Self.log("run: tab=\(run.id) its kilo-tui ended and Foundation did not say; handled now")
                // The wait status holds a signal in its low bits and an exit code above them.
                let signal = status & 0x7f
                self.ended(run, status: signal != 0 ? 128 + signal : (status >> 8) & 0xff)
            }
            self.renewOld(all)
            self.checkWaits(all)
        }
        timer.resume()
        runsTimer = timer
    }

    /// How long a run of an older kilo-tui must have been idle before it is renewed. `KILO_RENEW_IDLE` shortens it
    /// for a check.
    static let renewIdle: Double = Double(ProcessInfo.processInfo.environment["KILO_RENEW_IDLE"] ?? "") ?? 600

    /// Runs whose kilo-tui is older than the one installed go on under the new one, once nothing is under way: no
    /// turn, no question, no work in the background that it told of, no Bash of Claude Code's still running (an
    /// older kilo-tui does not tell of them), idle for `renewIdle`. The conversation goes on with `--resume`.
    private func renewOld(_ all: [Run]) {
        let now = Date().timeIntervalSince1970
        lock.lock()
        let old = all.filter { run in
            !run.ended && run.alive && runs[run.id] === run && !run.working && run.ask == nil && run.tasks.isEmpty
                && now - run.since / 1000 >= Self.renewIdle && now - (run.movedAt ?? 0) >= Self.renewIdle
        }
        lock.unlock()
        for run in old where Self.older(run.pid) && !Self.shells(under: run) { renew(run) }
    }

    /// Whether the kilo-tui `pid` runs is not the one installed now: a new install put another file in its place.
    static func older(_ pid: pid_t) -> Bool {
        var running = stat(), installed = stat()
        guard stat("/proc/\(pid)/exe", &running) == 0, stat(tui, &installed) == 0 else { return false }
        return running.st_ino != installed.st_ino || running.st_dev != installed.st_dev
    }

    /// Whether a Bash of Claude Code's still runs in this run: Claude Code starts each one from its shell snapshot,
    /// in the foreground or the background.
    static func shells(under run: Run) -> Bool {
        guard let group = run.group, let pids = try? String(contentsOfFile: group + "/cgroup.procs", encoding: .utf8)
        else { return true }
        return pids.split(separator: "\n").contains { pid in
            let line = (try? Data(contentsOf: URL(fileURLWithPath: "/proc/\(pid)/cmdline"))).map { String(decoding: $0, as: UTF8.self) }
            // Codex runs each of its commands under its own sandbox's program.
            return line?.contains("/shell-snapshots/snapshot-") == true || line?.contains("codex-linux-sandbox") == true
        }
    }

    /// Starts the tab again under the installed kilo-tui, on the same account. Only kilo-tui, its tmux server and
    /// Claude Code with what it started go: a job a Bash left running on its own stays, in the new run's group.
    private func renew(_ run: Run) {
        let id = run.id
        lock.lock()
        guard runs[id] === run else { lock.unlock(); return }
        runs[id] = nil
        lock.unlock()
        Self.log("renew: tab=\(id) kilo-tui \(run.pid) is older than the one installed; going on under the new one")
        let opened = opening(id)
        DispatchQueue.global().async { [weak self] in
            guard let self else { return }
            self.starting.lock(); defer { self.starting.unlock() }
            let gone = Proc.tree(run.pid) + (Self.tmuxServer(of: run).map { Proc.tree($0) } ?? [])
            for pid in gone { kill(pid, SIGTERM) }
            for _ in 0..<30 where gone.contains(where: { kill($0, 0) == 0 && !Proc.zombie($0) }) { usleep(100_000) }
            for pid in gone where kill(pid, 0) == 0 && !Proc.zombie(pid) { kill(pid, SIGKILL) }
            run.waitExit()
            self.lock.lock()
            let free = self.runs[id] == nil && opened != nil && self.opening(id) == opened
            self.lock.unlock()
            guard free else { Self.log("renew: tab=\(id) another run took its place"); return }
            guard let fresh = self.start(id, resume: self.file(id) != nil, account: run.account, opened: opened) else {
                Self.log("renew: tab=\(id) could not start again"); return
            }
            // What was left on its own (a job a Bash left running, a helper that went its own way) joins the new run,
            // so it ends when the tab does.
            if let old = run.group, let new = fresh.group,
               let pids = try? String(contentsOfFile: old + "/cgroup.procs", encoding: .utf8) {
                for pid in pids.split(separator: "\n") { try? String(pid).write(toFile: new + "/cgroup.procs", atomically: false, encoding: .utf8) }
                rmdir(old)
            }
            self.changed()
        }
    }

    /// The tmux server a run's kilo-tui started: it leaves kilo-tui's process tree, so it is found by its socket.
    static func tmuxServer(of run: Run) -> pid_t? {
        guard let group = run.group, let pids = try? String(contentsOfFile: group + "/cgroup.procs", encoding: .utf8)
        else { return nil }
        let socket = "/tui/\(run.pid).sock"
        return pids.split(separator: "\n").compactMap { pid_t($0) }.first { pid in
            let line = (try? Data(contentsOf: URL(fileURLWithPath: "/proc/\(pid)/cmdline"))).map { String(decoding: $0, as: UTF8.self) } ?? ""
            return line.hasPrefix("/") && line.contains("tmux") && line.contains(socket)
        }
    }

    @discardableResult
    private func write(_ run: Run, line: Data) -> Bool {
        var data = line
        data.append(0x0A)
        // One line at a time: a long message and a control request must not mix on the pipe.
        run.writing.lock(); defer { run.writing.unlock() }
        guard run.linked, run.alive else { return false }
        return (try? run.input.write(contentsOf: data)) != nil
    }

    /// What Claude Code says on its output: a turn under way, a question before a tool, a turn done.
    private func take(_ event: [String: Any], in run: Run) {
        lock.lock()
        let before = (run.working, run.ask != nil, run.tasks.count)
        var moved = false
        defer {
            let after = (run.working, run.ask != nil, run.tasks.count)
            note(run)
            // A work tab stopped: its turn ended (background work may still run), or its background work ended
            // while it was idle. Home hears it once it stays so (`tellStop`).
            let stopped = Self.stops(before: before, after: after) && homeID != nil && run.id != homeID
            if stopped { run.stopAt = Date().timeIntervalSince1970 * 1000 }
            let stamp = run.stopAt
            // A notice's turn that ended with nothing said is no new stop: the stop held back for it is told now.
            let answered = !stopped && event["type"] as? String == "result" && !before.0 && run.toldStop != stamp
            lock.unlock()
            if answered, let stamp {
                notices.asyncAfter(deadline: .now() + Self.settle) { [weak self] in self?.tellStop(run, at: stamp) }
            }
            // With work still in the background the tab is likely only waiting on it: told if it stays idle longer.
            let wait = after.2 > 0 ? Self.runningSettle : Self.settle
            if stopped, let stamp {
                notices.asyncAfter(deadline: .now() + wait) { [weak self] in self?.tellStop(run, at: stamp) }
            }
            // A tab's state moved (working, waiting, background, idle), or the tab did: the watchers hear of it.
            if before != after || moved { changed() }
        }
        let now = Date().timeIntervalSince1970 * 1000
        // Claude Code took a message it was handed: it is no longer one to send again.
        if event["type"] as? String == "user", event["isReplay"] as? Bool == true, let uuid = event["uuid"] as? String,
           let list = unheard[run.id], list.contains(where: { $0.uuid == uuid }) {
            unheard[run.id] = list.filter { $0.uuid != uuid }
            if unheard[run.id]?.isEmpty == true { unheard[run.id] = nil }
            Self.save(unheard, "unheard.json")
        }
        // Claude Code took a task's notice of its end as a turn: until Claude answers in it, the tab is not stopped.
        if event["type"] as? String == "user", event["isReplay"] as? Bool == true,
           let content = (event["message"] as? [String: Any])?["content"] as? String, content.contains("<task-notification>") {
            run.heardAt = now
        }
        // Typed into Claude Code but not seen taken: never sent again, since it may have been answered already.
        if event["type"] as? String == "system", event["subtype"] as? String == "kilo_unconfirmed", let uuid = event["uuid"] as? String,
           let list = unheard[run.id], list.contains(where: { $0.uuid == uuid }) {
            unheard[run.id] = list.filter { $0.uuid != uuid }
            if unheard[run.id]?.isEmpty == true { unheard[run.id] = nil }
            Self.save(unheard, "unheard.json")
            Self.log("deliver: tab=\(run.id) message \(uuid.prefix(8)) typed, not confirmed; not sent again")
        }
        // The model needs credits the account ran out of: the conversation goes on under the fallback model,
        // with the same words, and tries the wanted one again later (`deliver`).
        if !run.codex, event["type"] as? String == "assistant", Self.outOfCredits(event), runs[run.id] === run { fallBack(run, at: now) }
        switch event["type"] as? String {
        case "system" where event["subtype"] as? String == "background_tasks_changed":
            let list = event["tasks"] as? [[String: Any]] ?? []
            // kilo-tui started Claude Code again and its background work ended with it: no notice will come.
            if event["kilo_cut"] as? Bool == true, list.isEmpty, !run.tasks.isEmpty {
                run.cut = run.tasks.count
                Self.log("stop: tab=\(run.id) \(run.cut) background task(s) ended with a restart of Claude Code")
            } else if !list.isEmpty { run.cut = 0 }
            // kilo-tui says how each ended (a kilo-tui from before says nothing).
            if let last = (event["ended"] as? [[String: Any]])?.last, let id = last["task_id"] as? String {
                run.lastEnded = Ended(description: run.tasks.first { $0.id == id }?.description ?? id,
                                      status: last["status"] as? String ?? "", summary: last["summary"] as? String,
                                      file: last["output_file"] as? String)
            }
            run.tasks = list.compactMap { task in
                guard let id = task["task_id"] as? String else { return nil }
                return RemoteTask(id: id, kind: task["task_type"] as? String ?? "", description: task["description"] as? String ?? "")
            }
            run.tasksLine = list.isEmpty ? nil : Self.line(event)
        case "system" where event["subtype"] as? String == "kilo_link":
            // kilo-tui's word at the start of a link: the tab is as busy as it says.
            run.working = event["working"] as? Bool ?? run.working
            // A kilo-tui from before the setting says no mode: it runs bypassed, as every tab did.
            if !run.codex { run.mode = event["permission_mode"] as? String ?? PermissionMode.standard }
            run.since = now
            moved = true
        case "system" where event["subtype"] as? String == "kilo_quota":
            // Codex is out of quota: the tab waits as Limited and home hears it once. No Claude account is held for it;
            // kilo-tasks puts the tab's task back in the queue.
            guard run.codex, let resets = event["resets"] as? Double else { return }
            let known = run.quota != nil
            run.quota = resets * 1000
            run.limitedAt = now
            moved = true
            if !known, run.id != homeID {
                let name = named(run.id), when = Self.when(Date(timeIntervalSince1970: resets))
                DispatchQueue.global().async { [weak self] in
                    _ = self?.notifyHome("Codex 額度用完(\(when) 恢復)，分頁 \(name) 停下。它的工單會回到佇列，額度恢復前不再派給 Codex。", from: "kilod")
                }
            }
        case "system" where event["subtype"] as? String == "kilo_stuck":
            // Claude Code shows a screen nobody here knows: it goes to the person as a question, answered with keys.
            let text = event["text"] as? String ?? ""
            let known = run.ask?.tool == Self.stuck
            run.ask = Ask(request: Self.stuck, tool: Self.stuck, input: ["text": text])
            run.since = now
            moved = true
            // Told at once, and once: the tab can do nothing until somebody answers (12-15: home sat 4 hours at one).
            if !known { tellMenu(run, "停在 Claude Code 的選單，要有人選", text) }
        case "system" where event["subtype"] as? String == "kilo_declined":
            // kilo-tui pressed Esc at a menu that held a turn back, and Claude Code wrote no word of why it ended.
            tellMenu(run, "跳出沒見過的選單，已按 Esc 取消，那一輪沒有回答", event["text"] as? String ?? "")
        case "system" where event["subtype"] as? String == "kilo_taken":
            if let sent = event["uuid"] as? String, let kept = event["row"] as? String {
                aliases = Array((aliases + [[kept.lowercased(), sent.lowercased()]]).suffix(2000))
                Self.save(aliases, "aliases.json")
            }
        case "system" where event["subtype"] as? String == "kilo_renamed":
            // The conversation got a name: every client hears the tabs again, with it.
            moved = true
        case "system" where event["subtype"] as? String == "kilo_stuck_clear":
            if run.ask?.tool == Self.stuck { run.ask = nil; run.since = now; moved = true }
        case "system":
            // `/clear` starts another conversation in the same Claude Code: the tab, its clients and what was
            // picked for it move to the new one, so no second Claude Code is ever started on it.
            guard event["subtype"] as? String == "init", let said = (event["session_id"] as? String)?.lowercased(),
                  said != run.id, UUID(uuidString: said) != nil, runs[run.id] === run, runs[said] == nil else { return }
            let old = run.id
            var next = tabs
            if let i = next.firstIndex(where: { $0.id == old }) {
                if next.contains(where: { $0.id == said }) { next.remove(at: i) }
                else {
                    let was = Array(((next[i].was ?? []).filter { $0 != said } + [old]).suffix(100))
                    next[i] = Tab(id: said, opened: next[i].opened, engine: next[i].engine, was: was)
                }
            }
            guard commit(next) else { return }
            Self.log("tab: \(old) is now \(said)")
            runs[old] = nil
            runs[said] = run
            run.id = said
            let moving = clients.removeValue(forKey: old) ?? []
            for client in moving { client.move(to: said) }
            if !moving.isEmpty { clients[said, default: []] += moving }
            if picked[said] == nil, let kept = picked[old] { pick(said) { $0 = kept } }
            // What Claude Code has not taken yet is this tab's still, and so is being in the middle of something.
            if let kept = unheard.removeValue(forKey: old) {
                unheard[said] = kept + (unheard[said] ?? [])
                Self.save(unheard, "unheard.json")
            }
            if busy.remove(old) != nil { busy.insert(said); Self.save(busy, "busy.json") }
            // An account's copy comes under a name Claude Code made up: the tab keeps its own.
            if event["kilo_copy"] as? Bool == true { carryTitle(from: old, to: said) }
            // The home conversation stays the home: the zyx app follows it to the new one.
            if homeID == old, Self.save(homeRecord(said, past: Self.past(adding: old)), "home.json") { homeID = said }
            moved = true
        case "assistant":
            // An answer under an account says it is not at its limit, whatever was kept.
            if event["isApiErrorMessage"] as? Bool != true, (event["message"] as? [String: Any])?["model"] as? String != "<synthetic>",
               let account = run.account, limited[account] != nil || scoped[account] != nil {
                limited[account] = nil
                if let said = ((event["message"] as? [String: Any])?["model"] as? String)?.lowercased() {
                    scoped[account] = scoped[account]?.filter { !said.contains($0.key.lowercased()) }
                    if scoped[account]?.isEmpty == true { scoped[account] = nil }
                }
                keepLimits()
            }
            // A refusal is no answer: the words it refused are still to be sent again.
            let refused = event["isApiErrorMessage"] as? Bool == true || event["error"] != nil
                || (event["message"] as? [String: Any])?["model"] as? String == "<synthetic>"
            if !refused { run.spoke = true }
            run.spokeAt = now
            if !run.working { run.working = true; run.since = now }
        case "rate_limit_event":
            // The account hit its limit. Home hears at once which tab and until when; the conversation goes on
            // under an account that is free, or, with none, by itself when the soonest limit lifts.
            guard let info = event["rate_limit_info"] as? [String: Any], info["status"] as? String == "rejected",
                  let current = run.account else { return }
            // A model out of credits fell back just now, and sends its words again itself.
            if let fell = picked[run.id]?.fellBack, Date().timeIntervalSince1970 - fell < 30 { return }
            // A run already replaced, or a conversation already waiting, says nothing new: its late refusal must not
            // hold an account its usage was just read free.
            guard runs[run.id] === run, stalled[run.id] == nil else { return }
            let resets = (info["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } ?? Date().addingTimeInterval(3600)
            limited[current] = resets
            keepLimits()
            run.limitedAt = now
            // A turn already under way goes on from the transcript; one not begun gets its words again. Each time
            // under an id of its own, which the transcript names as the retry and nothing else.
            let words = Self.again(run.spoke ? Self.message(Transcript.goOn) : run.last)
            let id = run.id
            resuming.async { [weak self] in self?.limit(run, id: id, at: current, until: resets, words: words) }
        case "control_response":
            guard let response = event["response"] as? [String: Any], let id = response["request_id"] as? String else { return }
            if id == run.hello {
                // The clients that attached before Claude Code had answered get the answer now.
                run.greeting = response
                for (client, asked) in run.greeted { client.send(Self.answer(response, as: asked)) }
                run.greeted = []
            }
            guard let wait = waiting[id] else { return }
            answered[id] = response
            wait.done.signal()
        case "result":
            // The home conversation's turn ended with words for the person: the one message a notification tells.
            // A turn the person did not begin tells them its last paragraph; one that ends with no words tells nothing.
            if run.id == homeID, event["subtype"] as? String == "success", event["is_error"] as? Bool != true,
               let words = event["result"] as? String, !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let heard = Self.homeSaid {
                let id = run.id
                DispatchQueue.global().async { [weak self] in
                    // Read off the lock: the turn's first record was written when it began.
                    let quiet = self?.transcript(id).map { Transcript.endsQuiet(file: $0, since: Self.quietSince) } ?? false
                    guard let said = Transcript.notice(words, quiet: quiet) else { return }
                    heard(said)
                }
            }
            // The turn an ask from Shortcuts began ends: its words are the answer the shortcut waits for.
            if run.id == homeID, let ask = asking {
                let ok = event["subtype"] as? String == "success" && event["is_error"] as? Bool != true
                let words = ok ? (event["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : ""
                answers = Array((answers + [(ask.id, Transcript.unmarked(words))]).suffix(50))
                asking = nil
            }
            run.working = false
            // A turn that ends has had its say, words or none: a notice it was handed is answered.
            run.spokeAt = now
            run.said = event["result"] as? String ?? ""
            if !run.said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { run.lastWords = run.said; run.cut = 0 }
            // A turn that ended at a limit: whatever handled the refusal, the tab must be under a free account, or
            // waiting as Limited, a little later. Nothing else looks again once it is idle.
            if !run.codex, event["is_error"] as? Bool == true, Self.atLimit(run.said) {
                let id = run.id
                resuming.asyncAfter(deadline: .now() + Self.recheck) { [weak self, weak run] in
                    guard let self, let run else { return }
                    self.lookAgain(run, id: id)
                }
            }
            // A form for secrets outlives the turn: the one who asked may run in the background, and still waits.
            if let left = run.ask, left.secret == nil {
                run.settled.insert(left.request)
                run.ask = nil
            }
            run.since = now
        case "control_request":
            guard let request = event["request"] as? [String: Any], request["subtype"] as? String == "can_use_tool",
                  let id = event["request_id"] as? String else { return }
            let input = request["input"] as? [String: Any] ?? [:]
            // Every tab runs with its permissions bypassed, yet Claude Code still stops on its own safety checks
            // (a `rm -f *` it cannot follow, a message to another session) with no setting to turn them off.
            // Nobody may be there to answer, so kilod answers yes at once. A question only a person can answer
            // still waits for one: `AskUserQuestion`, `ExitPlanMode`, any tool that says it needs the person,
            // and a call the owner's own `ask` rule asked to see.
            if !Self.waitsForPerson(request, mode: run.codex ? PermissionMode.standard : run.mode ?? PermissionMode.standard) {
                run.settled.insert(id)
                Self.logAllowed(run.id, request)
                // Written off the lock: a full pipe must not hold up the whole of kilod.
                let answer = Self.line(["type": "control_response",
                                        "response": ["subtype": "success", "request_id": id,
                                                     "response": ["behavior": "allow", "updatedInput": input]]])
                DispatchQueue.global().async { [weak self] in self?.write(run, line: answer) }
                return
            }
            var ask = Ask(request: id, tool: request["tool_name"] as? String ?? "", input: input)
            if ask.tool == "AskUserQuestion" { ask.questions = input["questions"] as? [[String: Any]] ?? [] }
            ask.line = Self.line(event)
            run.ask = ask
            run.since = now
            // The person may be away from the phone: a question in home is a notification, once.
            let call = request["tool_use_id"] as? String ?? id
            if run.id == homeID, !told.contains(call), let words = Self.asking(ask), let heard = Self.homeAsked {
                told.append(call)
                if told.count > 64 { told.removeFirst() }
                DispatchQueue.global().async { heard(words) }
            }
        default:
            break
        }
    }

    /// Tells of a menu of Claude Code's own: home hears of a tab's, the person of home's, which cannot hear its own.
    /// Must hold the lock.
    private func tellMenu(_ run: Run, _ what: String, _ text: String) {
        Self.log("menu: tab=\(run.id) \(what)")
        if run.id == homeID {
            guard let heard = Self.homeAsked else { return }
            return DispatchQueue.global().async { heard("Kilo " + what) }
        }
        let name = named(run.id)
        if Self.isTest(name) { return Self.log("menu: tab=\(run.id) a test tab, not told") }
        // One screen that stops several tabs has one cause: the second tab says so, and the rest are only logged.
        let now = Date().timeIntervalSince1970, screen = Self.screenKey(text)
        menus = menus.filter { now - $0.value.at < Self.menuTogether }
        var seen = menus[screen]?.tabs ?? []
        seen.insert(run.id)
        menus[screen] = (menus[screen]?.at ?? now, seen)
        if seen.count > 2 { return Self.log("menu: tab=\(run.id) the same screen in \(seen.count) tabs, told already") }
        let words = seen.count == 2 ? "分頁 \(name) 也\(what)，跟另一個分頁是同一個畫面，先修共同的原因；之後同畫面的分頁不再逐個通知"
            : "分頁 \(name) \(what)"
        DispatchQueue.global().async { [weak self] in
            _ = self?.notifyHome("\(words)。畫面：\n\(text)", from: "kilod")
        }
    }

    /// The screens home was told of lately, each with when it first was and the tabs that stopped at it.
    private var menus: [String: (at: Double, tabs: Set<String>)] = [:]
    /// Seconds the same screen in other tabs counts as the same trouble.
    static let menuTogether: Double = 3600

    /// A screen's words without what differs between tabs: accounts and numbers.
    static func screenKey(_ text: String) -> String {
        text.replacingOccurrences(of: #"\S+@\S+|\d+"#, with: "#", options: .regularExpression)
    }

    /// A question's notification: its header and the first sentence of its first question. Nil for other tools.
    static func asking(_ ask: Ask) -> String? {
        if ask.tool == "ExitPlanMode" { return "Kilo 想讓你看計畫" }
        guard ask.tool == "AskUserQuestion", let first = ask.questions.first else { return nil }
        let question = (first["question"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var sentence = question
        if let end = question.firstIndex(where: { "。？！?!\n".contains($0) }) {
            sentence = String(question[...end]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let header = (first["header"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let words = header.isEmpty ? sentence : header + "：" + sentence
        return words.isEmpty ? "Kilo 有問題問你" : words
    }

    /// The tools whose question is the person's to answer: what they ask for is the person's own input.
    static let personal: Set<String> = ["AskUserQuestion", "ExitPlanMode"]

    /// The tools whose bypassed-mode safety checks kilod answers by itself: Claude Code's checks on a shell command
    /// (a `rm` it cannot follow, a read it cannot trace) and on a message to another session. In bypassed mode any
    /// other tool asks only for what is the person's: an `ask` rule, a connector the organization set to ask, an
    /// MCP tool that needs the person, a first file sent to a connector.
    static let checked: Set<String> = ["Bash", "SendMessage"]

    /// Whether a `can_use_tool` request waits for the person; every other one kilod allows by itself. Only a tab
    /// that runs bypassed has safety checks for kilod to answer: in any other mode (`KILO_PERMISSION_MODE`) a
    /// question is Claude Code asking the person, and the person answers it.
    static func waitsForPerson(_ request: [String: Any], mode: String = PermissionMode.standard) -> Bool {
        if mode != PermissionMode.standard { return true }
        let tool = request["tool_name"] as? String ?? ""
        if request["requires_user_interaction"] as? Bool == true { return true }
        if personal.contains(tool) { return true }
        // The owner's own rule asked to see this call: their stated wish is a person's answer.
        if let rule = request["matched_ask_rule"], !(rule is NSNull) { return true }
        // A permission request with no reason given: allowed only for the tools whose safety checks kilod knows.
        if request["decision_reason_type"] as? String == "permission_request", !checked.contains(tool) { return true }
        return false
    }

    /// One line in kilod's log for each question it answered itself: when, which tab, which tool, why it was
    /// asked. Never the tool's input, which may hold a secret. Claude Code's own words are not trusted as text:
    /// a name or reason that is not a plain identifier is logged as `other`.
    static func logAllowed(_ tab: String, _ request: [String: Any]) {
        func plain(_ value: Any?) -> String {
            guard let text = value as? String, !text.isEmpty, text.count <= 80,
                  text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-.:".contains($0)) }) else { return "other" }
            return text
        }
        let when = ISO8601DateFormatter().string(from: Date())
        let line = "allowed \(when) tab=\(tab) tool=\(plain(request["tool_name"])) reason=\(plain(request["decision_reason_type"]))\n"
        FileHandle.standardError.write(Data(line.utf8))
    }

    /// One line in kilod's log, never a message's words.
    static func log(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    /// The conversation's Claude Code, started if it is not running. Must not hold the lock.
    private func running(_ id: String) -> Run? {
        // One start at a time: two requests for a stopped conversation must not start it twice.
        starting.lock(); defer { starting.unlock() }
        lock.lock()
        let run = runs[id]
        lock.unlock()
        if let run { return run }
        // Only a conversation with a tab open runs.
        lock.lock(); let tabbed = open(id); lock.unlock()
        // A tab with nothing said in it yet starts a new conversation under its id.
        guard tabbed, start(id, resume: file(id) != nil) else { return nil }
        changed()
        lock.lock(); defer { lock.unlock() }
        return runs[id]
    }

    /// The picture formats a message carries in itself, by their file ending, and the most one may weigh: above
    /// that it goes as a path, which Claude Code reads and makes smaller.
    public static let pictures = ["jpg": "image/jpeg", "png": "image/png"]
    public static let heaviest = 2_000_000

    /// Sends the person's words and pictures, starting Claude Code for the conversation if it is not running.
    /// `uuid`, the phone's own id for the message, becomes its id in the conversation; one that arrives again is
    /// taken once.
    public func send(_ text: String, pictures: [(type: String, data: Data)] = [], to id: String, uuid: String? = nil) -> Bool {
        if pictures.isEmpty, text.trimmingCharacters(in: .whitespacesAndNewlines) == "/exit" { return close(id) }
        // The person's `/model <name>` switches as the model menu does: kept for the conversation, the next turn
        // answered by it.
        if pictures.isEmpty, let change = RemoteChange.model(typed: text) {
            let done = self.change(change, in: id) != nil
            Self.log("model: tab=\(id) the person typed /model \(change.model ?? ""): \(done ? "asked, reading back" : "refused")")
            return done
        }
        // Pictures ride in the message as Desk sends them: each as an image block, then the words.
        var blocks: [[String: Any]] = pictures.map {
            ["type": "image", "source": ["type": "base64", "media_type": $0.type, "data": $0.data.base64EncodedString()]]
        }
        if !text.isEmpty { blocks.append(["type": "text", "text": text]) }
        guard let line = Self.message(pictures.isEmpty ? text : blocks) else { return false }
        return deliver(line, to: id, given: uuid.flatMap { UUID(uuidString: $0) != nil ? $0.lowercased() : nil })
    }

    /// Hands Claude Code a message from the person, as the line it reads, starting it if it is not running.
    /// Claude Code's own words for a model that needs credits the account has run out of, as it writes them in
    /// place of an answer: "Fable 5.2 requires usage credits. Switch to another model to continue."
    /// Or the code it writes when its menu about them ("Fable now runs on usage credits") was declined, as kilo-tui does.
    static func outOfCredits(_ event: [String: Any]) -> Bool {
        if event["apiError"] as? String == "consent_unanswered" { return true }
        guard let message = event["message"] as? [String: Any],
              let content = message["content"] as? [[String: Any]] else { return false }
        return content.contains { ($0["text"] as? String)?.contains("requires usage credits") == true }
    }

    /// Moves a conversation to the fallback model and sends its words again. Must hold the lock.
    private func fallBack(_ run: Run, at now: Double) {
        let id = run.id
        guard let to = policy.fallback else { return Self.log("credits: tab=\(id) out of credits, and the policy names no fallback") }
        guard picked[id]?.running != to else { return }
        pick(id) { $0.fallback = to; $0.fellBack = Date().timeIntervalSince1970 }
        // A turn already under way goes on from the transcript; one not begun gets its words again, under an id
        // of their own that the transcript names as the retry.
        let named = Self.again(run.spoke ? Self.message(Transcript.goOn) : run.last)
        let words = named?.line
        // The phone shows the error and the words sent again as one line, as for a change of account.
        switched = Array((switched + [AccountSwitch(session: id, at: now, account: to, again: named?.uuid)]).suffix(500))
        Self.save(switched, "switches.json")
        DispatchQueue.global().async { [weak self] in
            guard let self else { return }
            // The turn that failed ends first; the model changes before the words go, on the same pipe.
            _ = self.ask(run, ["subtype": "set_model", "model": to, "now": true])
            guard let words else { return }
            self.lock.lock(); run.working = true; run.last = words; self.lock.unlock()
            self.write(run, line: words)
        }
    }

    /// The model each open conversation wants and the one it runs now, and the policy: `{"models": true}`.
    public func models() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        let list: [[String: Any]] = tabs.map { tab in
            let kept = picked[tab.id]
            return ["id": tab.id, "wanted": kept?.model ?? NSNull(), "running": kept?.running ?? NSNull(),
                    "effort": kept?.effort ?? NSNull(), "fell_back": kept?.fellBack ?? NSNull()]
        }
        let none: Any = NSNull()
        let policy: [String: Any] = ["model": self.policy.model ?? none, "effort": self.policy.effort ?? none,
                                     "fallback": self.policy.fallback ?? none, "retry": self.policy.retryAfter]
        return ["tabs": list, "default": policy]
    }

    /// Puts every open conversation on one model and effort, ending any fallback; with `asDefault`, a new home
    /// conversation starts with them too. A conversation not running gets them when it starts. The open
    /// conversations, each true when it took the change.
    public func setAll(model: String?, effort: String?, fallback: String? = nil, retry: Double? = nil,
                       asDefault: Bool) -> [String: Bool] {
        lock.lock()
        // Claude's models and efforts: a Codex tab has neither.
        let ids = tabs.filter { $0.engine == nil }.map(\.id)
        if let retry { policy.retry = retry }
        if asDefault || fallback != nil || retry != nil {
            if asDefault {
                if let model { policy.model = model }
                if let effort { policy.effort = effort }
            }
            if let fallback { policy.fallback = fallback }
            Self.save(policy, "policy.json")
        }
        lock.unlock()
        var done: [String: Bool] = [:]
        for id in ids {
            if running(id) != nil {
                var ok = true
                if let model { ok = change(RemoteChange(model: model), in: id) != nil && ok }
                if let effort { ok = change(RemoteChange(effort: effort), in: id) != nil && ok }
                done[id] = ok
            } else {
                lock.lock()
                pick(id) {
                    if let model { $0.model = model; $0.resolved = nil; $0.fallback = nil; $0.fellBack = nil }
                    if let effort { $0.effort = effort }
                }
                lock.unlock()
                done[id] = true
            }
        }
        return done
    }

    private func deliver(_ line: Data, to id: String, given: String? = nil) -> Bool {
        // Each message carries an id, so Claude Code's word that it took it can be matched: the phone's own when
        // it sent one, which the conversation's row then carries too.
        var line = line
        var uuid = given ?? UUID().uuidString.lowercased()
        if var object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
            if given == nil, let kept = object["uuid"] as? String { uuid = kept } else {
                object["uuid"] = uuid
                if let tagged = try? JSONSerialization.data(withJSONObject: object) { line = tagged }
            }
        }
        lock.lock()
        // A message that arrives again (the phone tried again, its first answer lost on the way) went already.
        if let given, taken.contains(given) { lock.unlock(); return true }
        // Only quota recovery may unpark a tab. Background notices must not replace its pending turn.
        guard stalled[id] == nil else { lock.unlock(); return false }
        // Its run is under an account at its limit and another is free: it moves there with these words.
        if let run = runs[id], let account = run.account, !usage(account).free(for: model(of: id)), let next = free(but: account, for: model(of: id)) {
            if let given { remember(given) }
            run.last = line
            move(run, to: next, words: line, again: nil)
            lock.unlock()
            changed()
            return true
        }
        lock.unlock()
        guard let run = running(id) else { return false }
        lock.lock()
        // A conversation that fell back tries its wanted model again with the next message, once a while has
        // passed; still out of credits, it falls back again and sends the message again by itself.
        var wanted: String?
        if let kept = picked[id], kept.fallback != nil,
           Date().timeIntervalSince1970 - (kept.fellBack ?? 0) > policy.retryAfter {
            wanted = kept.model ?? "default"
            pick(id) { $0.fallback = nil; $0.fellBack = nil }
        }
        let busy = run.ask != nil
        if !busy { run.quota = nil; run.working = true; run.last = line; run.spoke = false; run.since = Date().timeIntervalSince1970 * 1000; note(run) }
        lock.unlock()
        // A question waits on its answer, not on more words.
        guard !busy else { return false }
        // Before the words, on the same pipe: the message is answered by the wanted model.
        if let wanted { tell(run, ["subtype": "set_model", "model": wanted, "now": true]) }
        // Words that did not reach Claude Code are not sent: the phone keeps them.
        guard write(run, line: line) else {
            lock.lock(); run.working = false; note(run); lock.unlock()
            changed()
            return false
        }
        // A slash command (`/clear`, `/model`) is not sent back when taken, and must never run twice: not kept.
        let command = (try? JSONSerialization.jsonObject(with: line) as? [String: Any]).flatMap {
            ($0["message"] as? [String: Any])?["content"] as? String
        }?.hasPrefix("/") ?? false
        if command { changed(); return true }
        lock.lock()
        if let given { remember(given) }
        var list = unheard[run.id] ?? []
        if !list.contains(where: { $0.uuid == uuid }) { list.append(Unheard(uuid: uuid, line: String(decoding: line, as: UTF8.self), at: Date().timeIntervalSince1970)) }
        // A Claude Code that never says it took them would grow the list without end: the oldest go.
        unheard[run.id] = Array(list.suffix(50))
        Self.save(unheard, "unheard.json")
        lock.unlock()
        changed()
        return true
    }

    // MARK: The question, as a dialog

    /// The question the session waits on, drawn as Claude Code draws its dialogs, so the phone reads it the same
    /// way. Nil when nothing waits.
    public func screen(_ id: String) -> RemotePane? {
        lock.lock(); defer { lock.unlock() }
        guard let run = runs[id] else { return nil }
        guard let ask = run.ask else { return RemotePane(text: "", waiting: false) }
        let text = Self.draw(ask)
        var pane = RemotePane(captured: text, waiting: true)
        pane.form = Self.form(ask)
        return pane
    }

    /// AskUserQuestion's questions as a form, or nil for any other dialog.
    static func form(_ ask: Ask) -> RemoteForm? {
        if let secret = ask.secret { return RemoteForm(secret: secret.title, fields: secret.fields.map(\.label)) }
        guard ask.tool == "AskUserQuestion" else { return nil }
        return RemoteForm(asking: ask.questions)
    }

    /// Answers every question of the form at once, at the screen the person saw: an option's label, several
    /// joined, or words of their own.
    public func answer(_ answer: RemoteAnswer, in id: String) -> Bool {
        lock.lock()
        guard let run = runs[id], let ask = run.ask, let form = Self.form(ask),
              RemotePane.mark(of: Self.draw(ask)) == answer.seen, answer.fits(form) else { lock.unlock(); return false }
        if let secret = ask.secret {
            run.ask = nil
            run.settled.insert(ask.request)
            run.since = Date().timeIntervalSince1970 * 1000
            // Still pending to the one who asked until the store is done: it commits and pushes, which takes seconds.
            storing.insert(ask.request)
            lock.unlock()
            changed()
            let values = answer.answers
            let request = ask.request
            // Kept off the request, for the same reason.
            DispatchQueue.global().async { [weak self] in
                var kept = Kept.stored(secret.fields.map(\.name))
                for (field, value) in zip(secret.fields, values) where !Self.store(value, as: field.name) {
                    kept = .failed(field.name)
                    break
                }
                secret.done(kept)
                self?.lock.lock()
                self?.storing.remove(request)
                self?.lock.unlock()
            }
            return true
        }
        var input = ask.input
        input["answers"] = form.answered(answer.answers)
        settle(run, ask, with: ["behavior": "allow", "updatedInput": input])
        return true
    }

    /// The tool name of a question that is Claude Code's own screen, which kilo-tui could not name (`kilo_stuck`).
    static let stuck = "KiloScreen"

    static func draw(_ ask: Ask) -> String {
        if ask.tool == stuck {
            return ([String(repeating: "─", count: 40), " Claude Code is waiting at this screen", ""]
                + (ask.input["text"] as? String ?? "").split(separator: "\n", omittingEmptySubsequences: false).map { "   " + $0 }
                + ["", " Enter, Esc or the arrows answer it"]).joined(separator: "\n")
        }
        var lines = [String(repeating: "─", count: 40)]
        var choices: [String]
        if let secret = ask.secret {
            // Only the labels: a value is never drawn, here or anywhere.
            lines.append(" ☐ 帳密")
            lines.append("")
            lines.append(secret.title)
            lines.append("")
            choices = secret.fields.map(\.label)
        } else if ask.tool == "AskUserQuestion", let next = ask.questions.first(where: { ask.answers[$0["question"] as? String ?? ""] == nil }) {
            lines.append(" ☐ " + (next["header"] as? String ?? "問題"))
            lines.append("")
            lines.append(next["question"] as? String ?? "")
            lines.append("")
            let options = next["options"] as? [[String: Any]] ?? []
            choices = options.map { option in
                let label = option["label"] as? String ?? ""
                let about = option["description"] as? String ?? ""
                return about.isEmpty ? label : label + "\n" + about
            }
        } else {
            lines.append(" " + ask.tool)
            lines.append("")
            let shown = ask.input["command"] as? String ?? ask.input["file_path"] as? String ?? ask.input["url"] as? String
                ?? ask.input["pattern"] as? String ?? (try? JSONSerialization.data(withJSONObject: ask.input, options: [.sortedKeys]))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? ""
            for line in shown.split(separator: "\n", omittingEmptySubsequences: false).prefix(30) { lines.append("   " + line) }
            if let about = ask.input["description"] as? String { lines.append("   " + about) }
            lines.append("")
            lines.append(" Do you want to proceed?")
            choices = ["Yes", "No"]
        }
        for (index, choice) in choices.prefix(9).enumerated() {
            let parts = choice.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            lines.append((index == 0 ? " ❯ " : "   ") + "\(index + 1). " + (parts.first ?? ""))
            if parts.count > 1 { lines.append("      " + parts[1]) }
        }
        lines.append("")
        lines.append(" Esc to cancel")
        return lines.joined(separator: "\n")
    }

    /// Answers the question with a key, as the dialog would take it: a digit picks, Escape declines. With nothing
    /// asked, Escape stops the turn. The answer goes only to the question the person saw.
    public func press(_ press: RemotePress, in id: String) -> Bool {
        let key = press.key, seen = press.seen ?? ""
        lock.lock()
        guard let run = runs[id] else { lock.unlock(); return false }
        // A key that answers a dialog needs the dialog: one that came late stops no turn.
        guard press.fits(waiting: run.ask != nil) else { lock.unlock(); return false }
        guard var ask = run.ask else {
            lock.unlock()
            guard key == .escape else { return false }
            write(run, ["type": "control_request", "request_id": UUID().uuidString, "request": ["subtype": "interrupt"]])
            return true
        }
        guard RemotePane.mark(of: Self.draw(ask)) == seen else { lock.unlock(); return false }
        if let secret = ask.secret {
            // A form for secrets takes its values on its own route: a key only declines it.
            guard key == .escape else { lock.unlock(); return false }
            run.ask = nil
            run.settled.insert(ask.request)
            run.since = Date().timeIntervalSince1970 * 1000
            lock.unlock()
            changed()
            secret.done(.declined)
            return true
        }
        if ask.tool == Self.stuck {
            // The key goes to the screen itself, and kilo-tui says what it shows next.
            run.since = Date().timeIntervalSince1970 * 1000
            lock.unlock()
            tell(run, ["subtype": "press", "key": key.rawValue])
            return true
        }
        let digits: [RemoteKey] = [.one, .two, .three, .four, .five, .six, .seven, .eight, .nine]
        var reply: [String: Any]?
        if key == .escape {
            reply = ["behavior": "deny", "message": "The person declined."]
        } else if let picked = digits.firstIndex(of: key) {
            if ask.tool == "AskUserQuestion" {
                guard let next = ask.questions.first(where: { ask.answers[$0["question"] as? String ?? ""] == nil }),
                      let options = next["options"] as? [[String: Any]], picked < options.count else { lock.unlock(); return false }
                ask.answers[next["question"] as? String ?? ""] = options[picked]["label"] as? String ?? ""
                if ask.answers.count < ask.questions.count {
                    run.ask = ask
                    lock.unlock()
                    return true
                }
                var input = ask.input
                input["answers"] = ask.answers
                reply = ["behavior": "allow", "updatedInput": input]
            } else if picked == 0 {
                reply = ["behavior": "allow", "updatedInput": ask.input]
            } else if picked == 1 {
                reply = ["behavior": "deny", "message": "The person declined."]
            }
        }
        guard let reply else { lock.unlock(); return false }
        settle(run, ask, with: reply)
        return true
    }

    // MARK: Secrets

    /// The names a secret may be kept under: the store's own rule, and never the key that opens it.
    public static func secretName(_ name: String) -> String? {
        let full = name.hasPrefix("kilo/") ? name : "kilo/" + name
        guard full.wholeMatch(of: /kilo\/[a-z0-9][a-z0-9.-]{0,63}/) != nil, full != "kilo/age-recovery" else { return nil }
        return full
    }

    /// Puts a form for secrets before the person, in the home conversation. Only a process the home conversation's
    /// Claude Code started may ask: `caller` must descend from it. `done` hears what became of it, once. Answers
    /// why not, or nil when the form is up.
    public func askSecret(title: String, fields: [(name: String, label: String)], caller: Int32,
                          done: @escaping @Sendable (Kept) -> Void) -> (request: String?, refused: String?) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 200, (1...6).contains(fields.count),
              fields.allSatisfy({ !$0.label.isEmpty && $0.label.count <= 40 }) else { return (nil, "a title and 1 to 6 labelled fields") }
        let names = fields.compactMap { Self.secretName($0.name) }
        guard names.count == fields.count, Set(names).count == names.count else {
            return (nil, "a name is kilo/ and lowercase letters, digits, dots and dashes, each once")
        }
        lock.lock()
        guard let home = homeID, let run = runs[home] else { lock.unlock(); return (nil, "the home conversation is not running") }
        guard Self.belongs(caller, to: run.pid, group: run.group) else {
            lock.unlock()
            return (nil, "only the home conversation may ask")
        }
        guard run.ask == nil else { lock.unlock(); return (nil, "a question already waits") }
        var ask = Ask(request: UUID().uuidString, tool: "secret", input: [:])
        ask.secret = Secret(title: title, fields: zip(names, fields).map { ($0, $1.label) }, done: done)
        run.ask = ask
        run.since = Date().timeIntervalSince1970 * 1000
        lock.unlock()
        changed()
        return (ask.request, nil)
    }

    /// Whether the form for secrets `request` still waits on the person, or on the store after the person answered.
    public func pending(_ request: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return storing.contains(request) || runs.values.contains { $0.ask?.request == request }
    }

    /// The one who asked left before an answer: the form goes.
    public func withdrawSecret(_ request: String) {
        lock.lock()
        guard let run = runs.values.first(where: { $0.ask?.request == request }) else { lock.unlock(); return }
        run.ask = nil
        run.settled.insert(request)
        lock.unlock()
        changed()
    }

    /// What every work tab is told in its system prompt: the one way to reach home.
    /// The `kilo` MCP server every tab and home get (`kilo-tasks mcp`: tasks and tabs, each tool checking its own
    /// rules): `ZYX_KILO_MCP` names another command, empty for none; by default `~/.local/bin/kilo-tasks` when it is there.
    static let kiloMCP: String? = {
        let given = ProcessInfo.processInfo.environment["ZYX_KILO_MCP"]
        let command = given ?? FileManager.default.homeDirectoryForCurrentUser.path + "/.local/bin/kilo-tasks"
        guard !command.isEmpty, FileManager.default.isExecutableFile(atPath: command) else { return nil }
        var servers: [String: Any] = ["kilo": ["type": "stdio", "command": command, "args": ["mcp"]]]
        // golem's own MCP (incidents, services, rules), its token read at connect by kilo-golem, never written here.
        let golem = FileManager.default.homeDirectoryForCurrentUser.path + "/.local/bin/kilo-golem"
        if given == nil, FileManager.default.isExecutableFile(atPath: golem) {
            servers["golem"] = ["type": "http", "url": "https://golem.zyx.tw/mcp", "headersHelper": golem + " header"]
        }
        let config: [String: Any] = ["mcpServers": servers]
        return (try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) }
    }()

    /// The person's own MCP servers, for the home conversation alone and on whichever account it runs (issue #405): a
    /// file of the owner's, kept outside this repository (`ZYX_HOME_MCP` names another), in `--mcp-config`'s form. An
    /// account move used to leave home with only what the new account names. Work tabs never get it.
    static let homeServers = ProcessInfo.processInfo.environment["ZYX_HOME_MCP"].flatMap { $0.isEmpty ? nil : $0 }
        ?? FileManager.default.homeDirectoryForCurrentUser.path + "/.config/kilo-mcp/home.json"

    /// Home's `--mcp-config`: `kiloMCP`'s servers and those of `homeServers`, read at each start of home's run, so a
    /// change is heard at its next start. An entry there may hold a key (a header, an environment), which a command
    /// line would show: the two go to `home-mcp.json` in the state folder (0600) and Claude Code is given its path.
    /// kilod's own servers win a name both use. With no such file, or one that cannot be read, home gets `kiloMCP`.
    static func homeMCP() -> String? {
        guard let data = FileManager.default.contents(atPath: homeServers),
              let given = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var servers = given["mcpServers"] as? [String: Any], !servers.isEmpty else { return kiloMCP }
        if let kilo = kiloMCP.flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) }) as? [String: Any],
           let own = kilo["mcpServers"] as? [String: Any] {
            servers.merge(own) { _, kilod in kilod }
        }
        guard let merged = try? JSONSerialization.data(withJSONObject: ["mcpServers": servers], options: [.sortedKeys]) else { return kiloMCP }
        let path = state.appendingPathComponent("home-mcp.json").path
        let fresh = path + ".new"
        try? FileManager.default.removeItem(atPath: fresh)
        guard FileManager.default.createFile(atPath: fresh, contents: merged, attributes: [.posixPermissions: 0o600]),
              rename(fresh, path) == 0 else {
            log("home: could not write home-mcp.json; home starts with kilod's own MCP servers only")
            return kiloMCP
        }
        return path
    }

    public static let workNote = """
        You run in a work tab of kilod on kilo. The home conversation (Kilo, which talks to the owner) is not a \
        session SendMessage or ListAgents can reach. To report to home, run `kilo-report "<words>"` (1 to 3 \
        sentences; it names this tab by itself). Report when your work is done, blocked, or needs the owner. \
        kilod also tells home when this tab stops, so do not wait in an idle turn for background work you did not \
        start with run_in_background or Monitor. Give every wait a deadline: wait on a condition with \
        `wait-until --timeout <time> -- <condition>` (run_in_background), never a bare `until ...; do sleep` loop, \
        which waits forever when the condition cannot come true.
        """

    /// The work tab whose conversation process `pid` belongs to (its Claude Code, or a tool it runs): its id and
    /// name. Nil for home and for a process of no tab.
    public func tab(of pid: Int32) -> (id: String, name: String)? {
        lock.lock()
        let found = runs.values.first { $0.id != homeID && $0.alive && Self.belongs(pid, to: $0.pid, group: $0.group) }
        lock.unlock()
        guard let found else { return nil }
        let name = session(found.id)?.name.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        return (found.id, name)
    }

    /// The conversation process `pid` belongs to, home or a work tab, by its id now; nil for a process of no tab. A
    /// command line names only the one it started with, which an account's copy and `/clear` leave behind.
    public func conversation(of pid: Int32) -> (id: String, home: Bool)? {
        lock.lock(); defer { lock.unlock() }
        return runs.values.first { $0.alive && Self.belongs(pid, to: $0.pid, group: $0.group) }.map { ($0.id, $0.id == homeID) }
    }

    /// Who a process on this host is, for a message it sends: a work tab by its name and id, home, or the program's
    /// own name and pid (a name it gave itself, kept only so home can ask).
    public func sender(of pid: Int32) -> String {
        if let tab = tab(of: pid) { return "分頁 \(tab.name.prefix(24))(id \(tab.id))" }
        lock.lock()
        let home = homeID.flatMap { runs[$0] }.map { Self.belongs(pid, to: $0.pid, group: $0.group) } ?? false
        lock.unlock()
        return home ? "home 自己" : "本機程式 \(SocketPeer.name(pid))(pid \(pid))"
    }

    /// Whether `pid` is `root` or one of its descendants.
    /// Whether a process is the conversation's: it descends from the run's process, or it is in the run's own
    /// cgroup. Under kilo-tui, Claude Code runs in a tmux server that leaves its parent for init, so its tools
    /// never descend from the run; the cgroup, which kilod made for that run alone, still holds them.
    static func belongs(_ pid: Int32, to root: Int32, group: String?, cgroups: String = "/sys/fs/cgroup") -> Bool {
        if descends(pid, from: root) { return true }
        guard let group, let line = try? String(contentsOfFile: "/proc/\(pid)/cgroup", encoding: .utf8) else { return false }
        return within(line, group: group, cgroups: cgroups)
    }

    /// Whether a `/proc/<pid>/cgroup` (cgroup v2: `0::<path>`) puts the process in `group` (a path under
    /// `cgroups`) or in a group below it.
    static func within(_ proc: String, group: String, cgroups: String = "/sys/fs/cgroup") -> Bool {
        guard let line = proc.split(separator: "\n").first(where: { $0.hasPrefix("0::") }) else { return false }
        let path = cgroups + line.dropFirst(3).trimmingCharacters(in: .whitespaces)
        let group = group.hasSuffix("/") ? String(group.dropLast()) : group
        return path == group || path.hasPrefix(group + "/")
    }

    static func descends(_ pid: Int32, from root: Int32) -> Bool {
        var at = pid
        for _ in 0..<64 {
            if at == root { return true }
            guard at > 1, let proc = Proc(at) else { return false }
            at = proc.parent
        }
        return false
    }

    /// Keeps one value in the encrypted store, through its stdin: never on a command line, in a file or in a log.
    static func store(_ value: String, as name: String, in program: String? = nil) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "\(home)/.local/bin:/usr/local/bin:/usr/bin:/bin"
        // What it says may name the secret, never its value; it is not kept.
        return Child.run(program ?? home + "/.local/bin/kilo-secrets", ["set", name, "--comment", "from the zyx app"],
                         environment: environment, input: Data(value.utf8), within: 60)?.ok ?? false
    }

    /// Gives Claude Code the answer to the question it waits on. Called with the lock held; lets it go.
    private func settle(_ run: Run, _ ask: Ask, with reply: [String: Any]) {
        run.ask = nil
        run.settled.insert(ask.request)
        run.since = Date().timeIntervalSince1970 * 1000
        let others = clients[run.id.lowercased()] ?? []
        lock.unlock()
        write(run, ["type": "control_response",
                    "response": ["subtype": "success", "request_id": ask.request, "response": reply]])
        // The attached clients drew the same question: it is answered.
        for client in others { client.cancel(ask.request) }
        changed()
    }

    // MARK: Attached clients

    /// A client that follows a conversation beside the phone, such as Desk on a Mac: it reads every line Claude
    /// Code says, and writes what the person does there. It speaks `stream-json`, as if Claude Code were its own.
    public final class Client: @unchecked Sendable {
        let number: Int
        /// The conversation it follows; `/clear` there moves it to the next one. Empty for a watcher.
        public var session: String { lock.lock(); defer { lock.unlock() }; return following }
        private var following: String
        /// The most that may wait for a client that reads slowly: past it, the client is let go.
        static let most = 64 * 1024 * 1024
        private let queue: DispatchQueue
        private let out: @Sendable (Data) -> Bool
        private let shut: @Sendable () -> Void
        private let lock = NSLock()
        private var waiting = 0
        private var gone = false
        private var asked: String?
        /// The questions answered elsewhere: one of these that comes late is not shown.
        private var settled: Set<String> = []
        /// Who writes on this connection when it is not the person, as kilod found it from the process at the other
        /// end: nil for the person (sshd's session for the Mac's `ssh -W`, `SocketPeer.viaSSH`). Its messages are wrapped
        /// as kilod's own, never a turn of the person's, and it answers no question that waits on the person.
        public internal(set) var sender: String?

        /// Follows the conversation the tab moved to.
        func move(to id: String) { lock.lock(); following = id; lock.unlock() }

        /// Whether the client was let go: what it wrote before is not taken after.
        public var left: Bool { lock.lock(); defer { lock.unlock() }; return gone }

        init(number: Int, session: String, out: @escaping @Sendable (Data) -> Bool, shut: @escaping @Sendable () -> Void) {
            self.number = number
            following = session
            self.out = out
            self.shut = shut
            queue = DispatchQueue(label: "tw.zyx.remote.client.\(number)")
        }

        /// Queues one line for the client. Never waits: a client that falls too far behind is let go.
        func send(_ line: Data) {
            lock.lock()
            guard !gone else { lock.unlock(); return }
            waiting += line.count
            let over = waiting > Self.most
            lock.unlock()
            if over { return close() }
            queue.async { [self] in
                lock.lock(); let gone = gone; waiting -= line.count; lock.unlock()
                if !gone, !out(line + Data([0x0A])) { close() }
            }
        }

        /// Sends a question Claude Code waits on, unless this client was already sent it.
        func ask(_ id: String, _ line: Data) {
            lock.lock(); let known = asked == id || settled.contains(id); asked = id; lock.unlock()
            if !known { send(line) }
        }

        /// The question was answered elsewhere: a client that was sent it is told, and one that was not never is.
        func cancel(_ id: String) {
            lock.lock()
            let known = asked == id
            if settled.count > 256 { settled.removeAll() }
            settled.insert(id)
            lock.unlock()
            if known { send(Headless.line(["type": "control_cancel_request", "request_id": id])) }
        }

        /// Sends a last line, after those already waiting, then lets the client go.
        func part(with line: Data) {
            queue.async { [self] in
                lock.lock(); let gone = gone; lock.unlock()
                if !gone { _ = out(line + Data([0x0A])) }
                close()
            }
        }

        /// Lets the client go: nothing more is written, and its connection is shut.
        public func close() {
            // Shut under the lock: a second caller returns only once the connection is shut, so whoever
            // releases the connection after `close` and `drain` never has it shut again under a new owner.
            lock.lock(); defer { lock.unlock() }
            if !gone { gone = true; shut() }
        }

        /// Waits for a write under way to end, once closed: after it, the connection may be released.
        public func drain() { queue.sync {} }
    }

    /// Attaches a client to a conversation that exists, running or not. `out` writes one line to it and says
    /// whether it went; `shut` ends its connection.
    public func attach(_ id: String, out: @escaping @Sendable (Data) -> Bool, shut: @escaping @Sendable () -> Void,
                       sender: String? = nil) -> Client? {
        guard id == id.lowercased(), UUID(uuidString: id) != nil else { return nil }
        lock.lock(); defer { lock.unlock() }
        // Only a tab that is open is followed.
        guard open(id) else { return nil }
        attached += 1
        let client = Client(number: attached, session: id, out: out, shut: shut)
        client.sender = sender
        clients[id, default: []].append(client)
        // What a client cannot learn from the lines to come: whether a turn is under way, and the question it waits on.
        let run = runs[id]
        client.send(Self.line(["type": "zyx_attached", "session_id": id, "running": run != nil,
                               "working": run?.working ?? false, "waiting": run?.ask != nil]))
        // A form for secrets is the phone's alone: an attached client never hears of it.
        if let ask = run?.ask, ask.secret == nil { client.ask(ask.request, ask.line) }
        if let line = run?.tasksLine { client.send(line) }
        return client
    }

    public func detach(_ client: Client) {
        client.close()
        lock.lock()
        watchers.removeAll { $0 === client }
        clients[client.session]?.removeAll { $0 === client }
        if clients[client.session]?.isEmpty == true { clients[client.session] = nil }
        for run in runs.values { run.greeted.removeAll { $0.client === client } }
        lock.unlock()
    }

    /// A line as a client reads it.
    static func line(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    }

    /// Claude Code's answer to a control request, under the id the client asked with.
    private static func answer(_ response: [String: Any], as id: String) -> Data {
        var response = response
        response["request_id"] = id
        return line(["type": "control_response", "response": response])
    }

    /// The control requests a client that is not the person may send.
    static let programMay: Set<String> = ["initialize", "interrupt", "get_settings", "mcp_status"]

    private static func refusal(_ id: String, _ why: String) -> Data {
        line(["type": "control_response", "response": ["subtype": "error", "request_id": id, "error": why]])
    }

    /// Passes a line Claude Code said to the attached clients. The answer to a control request goes to the client
    /// that asked, under its own id; the host's own answers go to nobody. Never waits on a client.
    private func pass(_ line: Data, _ event: [String: Any], from run: Run) {
        lock.lock()
        let list = clients[run.id.lowercased()] ?? []
        lock.unlock()
        guard !list.isEmpty else { return }
        // Which id the transcript keeps a message under is kilod's own to know: no client reads it on the stream.
        if event["type"] as? String == "system", event["subtype"] as? String == "kilo_taken" { return }
        if event["type"] as? String == "control_request", let id = event["request_id"] as? String,
           (event["request"] as? [String: Any])?["subtype"] as? String == "can_use_tool" {
            // One kilod answered itself is no question for anyone.
            lock.lock(); let answered = run.settled.contains(id); lock.unlock()
            if answered { return }
            return list.forEach { $0.ask(id, line) }
        }
        guard event["type"] as? String == "control_response" else { return list.forEach { $0.send(line) } }
        guard let response = event["response"] as? [String: Any], let id = response["request_id"] as? String,
              let mark = id.firstIndex(of: ":"), let number = Int(id[..<mark]),
              let client = list.first(where: { $0.number == number }) else { return }
        client.send(Self.answer(response, as: String(id[id.index(after: mark)...])))
    }

    /// Takes a line an attached client wrote: a message from the person, a control request of its own, or its
    /// answer to a question Claude Code asked. Anything else is dropped.
    public func heard(_ line: Data, from client: Client) {
        guard !client.left, let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        let id = client.session
        switch object["type"] as? String {
        case "user":
            var object = object
            // A program's words are kilod's to name: wrapped with the sender kilod found, whatever they say.
            if let sender = client.sender {
                guard var message = object["message"] as? [String: Any],
                      let wrapped = SocketPeer.wrapContent(message["content"], from: sender) else { return }
                message["content"] = wrapped
                object["message"] = message
                Self.log("attach: tab=\(id) a message from \(sender), taken as kilod's, not the person's")
            }
            // The person's message has the client's own id for it: one sent again after a lost connection is taken once.
            let named = client.sender == nil ? (object["uuid"] as? String).flatMap { UUID(uuidString: $0) != nil ? $0.lowercased() : nil } : nil
            // The same way in as the phone's words: an ended conversation comes back, a question waits first.
            guard object["message"] is [String: Any], let whole = try? JSONSerialization.data(withJSONObject: object),
                  deliver(whole, to: id, given: named) else {
                // The client drew the turn as begun: it learns that it did not, and which message did not go.
                if let named { client.send(Self.line(["type": "system", "subtype": "kilo_unsent", "uuid": named, "session_id": id])) }
                return client.send(Self.line(["type": "result", "subtype": "error_during_execution", "is_error": true,
                                              "result": "The message was not sent.", "session_id": id]))
            }
        case "control_request":
            guard let asked = object["request_id"] as? String, let request = object["request"] as? [String: Any] else { return }
            guard !ended(id), let run = running(id) else { return client.send(Self.refusal(asked, "The session has ended.")) }
            // A program may read and stop; keys (which answer a screen shown to the person), models, settings and
            // sign-ins are the person's.
            if let sender = client.sender, !Self.programMay.contains(request["subtype"] as? String ?? "") {
                Self.log("attach: tab=\(id) \(request["subtype"] as? String ?? "?") from \(sender) refused")
                return client.send(Self.refusal(asked, "Only the person answers this screen."))
            }
            if request["subtype"] as? String == "initialize" {
                // Claude Code is initialized once, by this host: a client gets the answer it gave.
                lock.lock()
                let greeting = run.greeting
                let current = runs[id] === run
                if greeting == nil, current { run.greeted.append((client, asked)) }
                lock.unlock()
                if let greeting { client.send(Self.answer(greeting, as: asked)) }
                else if !current { client.send(Self.refusal(asked, "The session has ended.")) }
                return
            }
            // The person's pick of a model is kept for the conversation, as the phone's menu and a typed `/model
            // <name>` keep it: a pick passed straight to Claude Code lasted only until kilod started it again.
            if request["subtype"] as? String == "set_model", let model = request["model"] as? String {
                let picked = RemoteChange(model: model)
                DispatchQueue.global().async {
                    let done = self.change(picked, in: id) != nil
                    Self.log("model: tab=\(id) the person picked \(model): \(done ? "asked, reading back" : "refused")")
                    client.send(done ? Self.answer(["subtype": "success", "response": ["model": model]], as: asked)
                                     : Self.refusal(asked, "Claude Code did not take the model \(model)."))
                }
                return
            }
            // Under the client's number, so the answer finds its way back to it alone.
            if !write(run, ["type": "control_request", "request_id": "\(client.number):\(asked)", "request": request]) {
                client.send(Self.refusal(asked, "The session has ended."))
            }
        case "control_response":
            guard let response = object["response"] as? [String: Any], let answered = response["request_id"] as? String else { return }
            lock.lock()
            guard let run = runs[id] else { lock.unlock(); return }
            let question = run.ask?.request == answered
            // A question that waits on the person is theirs to answer: a program's answer is no approval.
            if question, let sender = client.sender {
                lock.unlock()
                Self.log("attach: tab=\(id) an answer from \(sender) to the person's question, refused")
                return
            }
            // The phone or another client answered first: Claude Code is not answered twice.
            guard question || !run.settled.contains(answered) else { lock.unlock(); return }
            if question { run.ask = nil; run.settled.insert(answered); run.since = Date().timeIntervalSince1970 * 1000 }
            let others = (clients[id] ?? []).filter { $0 !== client }
            lock.unlock()
            write(run, ["type": "control_response", "response": response])
            if question { for other in others { other.cancel(answered) }; changed() }
        default:
            break
        }
    }

    // MARK: Controls

    /// The slash commands whose pickers the phone draws itself, from `controls`.
    public static let drawn: Set<String> = ["model", "effort", "mcp", "plugin", "plugins", "reload-plugins"]

    /// The model picked for the conversation, as Claude Code names it: the next answer comes from it.
    public func model(_ id: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return picked[id]?.resolved
    }

    /// The work the conversation runs in the background now. A conversation that is not running has none.
    /// The id each message was sent with, by the id its transcript keeps it under.
    public func sentAs() -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        return Dictionary(aliases.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }, uniquingKeysWith: { $1 })
    }

    /// The changes of account made in this conversation.
    public func switches(_ id: String) -> [AccountSwitch] {
        lock.lock(); defer { lock.unlock() }
        return switched.filter { $0.session == id.lowercased() }
    }

    public func tasks(_ id: String) -> [RemoteTask] {
        lock.lock(); defer { lock.unlock() }
        return runs[id.lowercased()]?.tasks ?? []
    }

    /// Stops one of the conversation's background tasks: only one it runs now, named by the id Claude Code gave it.
    public func stop(task: String, in id: String) -> Bool {
        lock.lock()
        let run = runs[id.lowercased()]
        let known = run?.tasks.contains { $0.id == task } ?? false
        lock.unlock()
        guard let run, known else { return false }
        return ask(run, ["subtype": "stop_task", "task_id": task]) != nil
    }

    /// Whether the conversation has no tab open: nothing runs it then.
    private func ended(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !open(id)
    }

    /// Sends a control request and does not wait for its answer.
    private func tell(_ run: Run, _ request: [String: Any]) {
        write(run, ["type": "control_request", "request_id": UUID().uuidString, "request": request])
    }

    /// Sends a control request and waits for Claude Code's answer: what it answered, or nil when it refused or
    /// did not answer in time. Must not hold the lock.
    private func ask(_ run: Run, _ request: [String: Any], wait: TimeInterval = 15) -> JSON? {
        let id = UUID().uuidString
        let done = DispatchSemaphore(value: 0)
        lock.lock(); waiting[id] = (run, done); lock.unlock()
        write(run, ["type": "control_request", "request_id": id, "request": request])
        _ = done.wait(timeout: .now() + wait)
        lock.lock()
        waiting[id] = nil
        let response = answered.removeValue(forKey: id)
        lock.unlock()
        guard let response, response["subtype"] as? String == "success" else { return nil }
        guard let body = response["response"], JSONSerialization.isValidJSONObject(body),
              let data = try? JSONSerialization.data(withJSONObject: body) else { return .object([:]) }
        return (try? JSONDecoder().decode(JSON.self, from: data)) ?? .object([:])
    }

    /// What the conversation runs with, read from its own Claude Code, which is started for it if need be.
    public func controls(_ id: String) -> RemoteControls? {
        guard !ended(id), let run = running(id) else { return nil }
        let requests = ["list_models", "get_settings", "mcp_status"]
        let answers = LockedAnswers()
        DispatchQueue.concurrentPerform(iterations: requests.count) { index in
            // `mcp_status` runs Claude Code's own check of every server, which takes a while.
            answers.set(requests[index], ask(run, ["subtype": requests[index]], wait: requests[index] == "mcp_status" ? 90 : 15))
        }
        guard let settings = answers.get("get_settings") else { return nil }
        var plugins: [RemotePlugin] = []
        if case .object(let enabled)? = settings["effective"]?["enabledPlugins"] {
            plugins = enabled.compactMap { id, on in
                if case .bool(let on) = on { return RemotePlugin(id: id, on: on) }
                return nil
            }.sorted { $0.id < $1.id }
        }
        let status = answers.get("mcp_status")
        let servers: [RemoteMCP] = (status?["mcpServers"]?.array ?? []).compactMap {
            guard let name = $0["name"]?.string, let status = $0["status"]?.string else { return nil }
            return RemoteMCP(name: name, status: status, error: $0["error"]?.string, tools: $0["tools"]?.array?.count ?? 0)
        }
        return RemoteControls(model: settings["applied"]?["model"]?.string, effort: settings["applied"]?["effort"]?.string,
                              models: RemoteAccount.models(answers.get("list_models")), servers: servers,
                              serversFailed: status == nil ? true : nil, plugins: plugins)
    }

    /// How long a model pick is read back: past kilo-tui's longest wait for background work (`KILO_RESTART_WAIT`,
    /// 1200 s by default), so a switch that waited for that work is still seen.
    static let confirmWithin: TimeInterval =
        (Double(ProcessInfo.processInfo.environment["KILO_RESTART_WAIT"] ?? "") ?? 1200) + 120

    /// Reads back, until Claude Code runs `model` or `within` seconds pass, the model the tab's Claude Code was
    /// started with, and logs which: a switch is told only once it holds.
    private func confirm(_ model: String, in id: String, within: TimeInterval = Headless.confirmWithin) {
        DispatchQueue.global().async { [weak self] in
            let start = Date()
            var running: String?
            while Date().timeIntervalSince(start) < within {
                guard let self, !self.ended(id) else { break }
                // Only the run there is: a read never starts one, which would race a renewal under way.
                self.lock.lock(); let run = self.runs[id]; self.lock.unlock()
                guard let run, run.alive else { Thread.sleep(forTimeInterval: 3); continue }
                let settings = self.ask(run, ["subtype": "get_settings"])
                // An older kilo-tui tells the pick as applied, whether or not it runs: no word of a switch from it.
                if let settings, settings["wanted"] == nil {
                    return Self.log("model: tab=\(id) asked for \(model); its older kilo-tui cannot read back the model it runs")
                }
                running = settings?["applied"]?["model"]?.string
                if running == model {
                    return Self.log("model: tab=\(id) switched to \(model) after \(Int(Date().timeIntervalSince(start))) s")
                }
                Thread.sleep(forTimeInterval: 3)
            }
            Self.log("model: tab=\(id) NOT switched to \(model): still runs \(running ?? "unknown") after \(Int(Date().timeIntervalSince(start))) s")
        }
    }

    /// Makes one change. Nil when Claude Code refused it or the change names nothing it has.
    public func change(_ change: RemoteChange, in id: String) -> RemoteChanged? {
        guard change.sound, !ended(id), let run = running(id) else { return nil }
        func keep(_ edit: (inout Picked) -> Void) {
            lock.lock()
            pick(id, edit)
            lock.unlock()
        }
        if let model = change.model {
            // The person's pick starts Claude Code again once the turn and its background work end: kilo-tui waits
            // for that work, at most `KILO_RESTART_WAIT` (1200 s), so a pick does not cut a build or a server a Bash
            // left running at once. Taken is not done: the running model is read back before it is said to be.
            // An older kilo-tui does not read back the model it runs: a tab with nothing at all under way (no turn,
            // question, task or Bash) goes on under the installed one now, which starts with the pick. Any other
            // gets the pick as before, and its older kilo-tui starts again once no Bash runs.
            lock.lock(); let still = !run.working && run.ask == nil && run.tasks.isEmpty; lock.unlock()
            if Self.older(run.pid), still, !Self.shells(under: run) {
                keep { $0.model = model; $0.resolved = nil; $0.fallback = nil; $0.fellBack = nil }
                renew(run)
                confirm(model, in: id)
                return RemoteChanged()
            }
            guard let answer = ask(run, ["subtype": "set_model", "model": model, "now": true]) else { return nil }
            keep { $0.model = model; $0.resolved = answer["model"]?.string; $0.fallback = nil; $0.fellBack = nil }
            confirm(model, in: id)
            return RemoteChanged()
        }
        if let effort = change.effort {
            guard ask(run, ["subtype": "apply_flag_settings", "settings": ["effortLevel": effort]]) != nil else { return nil }
            keep { $0.effort = effort }
            return RemoteChanged()
        }
        if let plugin = change.plugin, let on = change.on {
            // Only a plugin the settings already name: nothing is installed from here.
            guard case .object(let enabled)? = ask(run, ["subtype": "get_settings"])?["effective"]?["enabledPlugins"],
                  enabled[plugin] != nil,
                  ask(run, ["subtype": "apply_flag_settings", "settings": ["enabledPlugins": [plugin: on]]]) != nil,
                  ask(run, ["subtype": "reload_plugins"], wait: 30) != nil else { return nil }
            keep { $0.plugins = ($0.plugins ?? [:]).merging([plugin: on]) { $1 } }
            return RemoteChanged()
        }
        guard let server = change.server, let action = change.action,
              (ask(run, ["subtype": "mcp_status"], wait: 90)?["mcpServers"]?.array ?? []).contains(where: { $0["name"]?.string == server })
        else { return nil }
        switch action {
        case .on, .off:
            return ask(run, ["subtype": "mcp_toggle", "serverName": server, "enabled": action == .on]) == nil ? nil : RemoteChanged()
        case .reconnect:
            return ask(run, ["subtype": "mcp_reconnect", "serverName": server], wait: 30) == nil ? nil : RemoteChanged()
        case .login:
            // The page to sign in on. Only a web page is handed on.
            guard let answer = ask(run, ["subtype": "mcp_authenticate", "serverName": server], wait: 60),
                  let url = answer["authUrl"]?.string, url.hasPrefix("https://") else { return nil }
            var port: Int?
            if case .bool(true)? = answer["callbackExpected"], case .number(let number)? = answer["callbackPort"],
               let whole = Int(exactly: number), (1024...65535).contains(whole) { port = whole }
            return RemoteChanged(url: url, port: port)
        case .callback:
            guard let url = change.url else { return nil }
            return ask(run, ["subtype": "mcp_oauth_callback_url", "serverName": server, "callbackUrl": url], wait: 60) == nil
                ? nil : RemoteChanged()
        }
    }
}

/// Answers gathered from several threads.
private final class LockedAnswers: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: JSON] = [:]
    func set(_ key: String, _ value: JSON?) { lock.lock(); answers[key] = value; lock.unlock() }
    func get(_ key: String) -> JSON? { lock.lock(); defer { lock.unlock() }; return answers[key] }
}

/// The C calls named like `Headless`'s own methods `connect` and `close`: outside the class they mean the C ones, on
/// Linux and on the Mac alike.
private func connectSocket(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 { connect(fd, address, length) }
private func closeSocket(_ fd: Int32) { _ = close(fd) }
