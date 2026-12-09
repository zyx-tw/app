import AppKit
import SwiftUI
import ZyxKit

/// What a panel can ask of the window around it.
@MainActor
struct PanelActions {
    /// Puts a command in the composer.
    var fill: (String) -> Void
    /// Puts words in the composer, to read before sending.
    var write: (String) -> Void = { _ in }
    /// Opens a conversation in a new tab.
    var open: (Session) -> Void
    /// Puts a new session in this tab's place, with what to put in its composer.
    var replace: (Session, String) -> Void
    var close: () -> Void
}

extension DeskCommand.Panel {
    /// Whether the composer's words search the panel's rows while it is open.
    var searches: Bool { [.help, .skills, .resume, .plugins].contains(self) }
}

extension EnvironmentValues {
    /// What the composer holds, for a panel that searches.
    @Entry var panelQuery = ""
    /// Whether the open panel searches what is typed.
    @Entry var panelSearches = false
}

/// The panel a command opens.
@available(macOS 26, *)
struct CommandPanel: View {
    let panel: DeskCommand.Panel
    let session: Session
    let actions: PanelActions

    var body: some View {
        switch panel {
        case .help: HelpPanel(session: session, actions: actions)
        case .status: StatusPanel(session: session, close: actions.close)
        case .skills: SkillsPanel(session: session, close: actions.close)
        case .hooks: HooksPanel(session: session, close: actions.close)
        case .memory: MemoryPanel(session: session, close: actions.close)
        case .permissions: PermissionsPanel(session: session, close: actions.close)
        case .mcp: McpPanel(session: session, close: actions.close)
        case .model: ModelPanel(session: session, close: actions.close)
        case .plan: PlanPanel(session: session, close: actions.close)
        case .plugins: PluginPanel(session: session, page: .installed, close: actions.close)
        case .marketplaces: PluginPanel(session: session, page: .marketplaces, close: actions.close)
        case .resume: ResumePanel(session: session, actions: actions)
        case .diff: DiffPanel(session: session, close: actions.close)
        case .tasks: TasksPanel(session: session, close: actions.close)
        case .rewind: RewindPanel(session: session, actions: actions)
        case .releaseNotes: ReleaseNotesPanel(session: session, close: actions.close)
        case .feedback: FeedbackPanel(session: session, close: actions.close)
        case .theme: ThemePanel(close: actions.close)
        case .usage: UsagePanel(session: session, actions: actions)
        case .effort: EffortPanel(session: session, close: actions.close)
        }
    }
}

/// A line under the cards: what an action did, or why it failed.
private struct Message: View {
    let text: String?
    var body: some View {
        if let text {
            Text(text).foregroundStyle(.secondary).lineLimit(3).padding(.horizontal, inset - edge).transition(.opacity)
        }
    }
}

// MARK: - Help

@available(macOS 26, *)
struct HelpPanel: View {
    let session: Session
    let actions: PanelActions
    @Environment(\.panelQuery) private var search

    static let keys: [(String, String)] = [
        ("Return", "Send"), ("Shift+Return", "New line"), ("Tab", "Take the suggestion or the command"),
        ("↑ ↓", "Earlier messages, the command list, or a panel's rows"), ("Esc", "Stop Claude, or clear the field"),
        ("Esc Esc", "Take back the last message"), ("⌘T", "New tab"), ("⌘W", "Close tab"),
        ("⌃Tab  ⌃⇧Tab", "Next or previous tab"), ("⌘1 to ⌘9", "Go to a tab"), ("⌘+  ⌘-  ⌘0", "Zoom"),
    ]

    var body: some View {
        let query = search.lowercased()
        let found = session.commands.filter {
            query.isEmpty || $0.name.lowercased().contains(query) || $0.description.lowercased().contains(query)
        }
        Sheet(title: "Help", detail: "\(session.commands.count) commands", close: actions.close) {
            Cards(empty: "Nothing matches.", isEmpty: found.isEmpty) {
                if query.isEmpty {
                    Heading("Keys")
                    ForEach(Self.keys, id: \.0) { key, what in Card(title: key, detail: what) }
                    Heading("Commands")
                }
                ForEach(Array(found.enumerated()), id: \.element.id) { i, command in
                    Button { actions.fill(command.name) } label: {
                        Card(title: "/" + command.name, detail: command.hint, note: command.description, lines: 1)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .pick(command.id, i, enter: { actions.fill(command.name) })
                }
            }
        }
    }
}

// MARK: - Status

@available(macOS 26, *)
struct StatusPanel: View {
    let session: Session
    let close: () -> Void
    @State private var sections: [(String, [(String, String)])] = []
    @State private var loading = true

    var body: some View {
        Sheet(title: "Status", detail: session.place, busy: loading, close: close) {
            Cards(empty: "Claude Code did not answer.", isEmpty: sections.isEmpty && !loading) {
                ForEach(sections, id: \.0) { title, rows in
                    Heading(title)
                    ForEach(rows, id: \.0) { label, value in Card(title: label, detail: value) }
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        async let status = session.control("get_status")
        async let usage = session.control("get_usage")
        async let context = session.control("get_context_usage")
        let (s, u, c) = await (status, usage, context)
        var all: [(String, [(String, String)])] = (s.body["sections"]?.array ?? []).map { section in
            (section["title"]?.string ?? "", (section["rows"]?.array ?? []).map {
                ($0["label"]?.string ?? "", $0["value"]?.string ?? "")
            })
        }
        var limits: [(String, String)] = []
        if let percent = c.body["percentage"]?.number, let total = c.body["totalTokens"]?.number,
           let max = c.body["maxTokens"]?.number {
            limits.append(("Context", "\(Int(percent))% of \(Int(max / 1000))k (\(Int(total / 1000))k used)"))
        }
        if let cost = u.body["session"]?["total_cost_usd"]?.number {
            limits.append(("This session", String(format: "$%.2f", cost)))
        }
        for (key, label) in [("five_hour", "5-hour limit"), ("seven_day", "Weekly limit"), ("seven_day_opus", "Weekly Opus limit")] {
            guard let limit = u.body["rate_limits"]?[key], let used = limit["utilization"]?.number else { continue }
            let resets = limit["resets_at"]?.string.flatMap { ISO8601DateFormatter.withFraction.date(from: $0) }
            let when = resets.map { ", resets " + $0.formatted(.relative(presentation: .named)) } ?? ""
            limits.append((label, "\(Int(used))% used" + when))
        }
        if !limits.isEmpty { all.append(("Usage", limits)) }
        sections = all
        loading = false
    }
}

extension ISO8601DateFormatter {
    nonisolated(unsafe) static let withFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

// MARK: - Skills

@available(macOS 26, *)
struct SkillsPanel: View {
    let session: Session
    let close: () -> Void
    struct Skill: Identifiable { let id: String; let source: String; let about: String; let tokens: Int; let on: Bool }
    @State private var skills: [Skill] = []
    @Environment(\.panelQuery) private var search
    @State private var loading = true

    var body: some View {
        let query = search.lowercased()
        let found = skills.filter { query.isEmpty || $0.id.lowercased().contains(query) || $0.about.lowercased().contains(query) }
        Sheet(title: "Skills", detail: "\(skills.count)", busy: loading, close: close) {
            Cards(empty: "No skills.", isEmpty: found.isEmpty && !loading) {
                ForEach(found) { skill in
                    Card(title: skill.id, detail: "\(skill.source), \(skill.tokens) tokens" + (skill.on ? "" : ", off"),
                         note: skill.about)
                }
            }
        }
        .task {
            let reply = await session.control("get_skills_dialog")
            skills = (reply.body["skills"]?.array ?? []).compactMap {
                guard let name = $0["name"]?.string else { return nil }
                return Skill(id: name, source: $0["source"]?.string ?? "", about: $0["description"]?.string ?? "",
                             tokens: Int($0["tokens"]?.number ?? 0), on: $0["state"]?.string != "off")
            }
            loading = false
        }
    }
}

// MARK: - Hooks

@available(macOS 26, *)
struct HooksPanel: View {
    let session: Session
    let close: () -> Void
    @State private var hooks: [(String, String, String)] = []
    @State private var events: [(String, String)] = []
    @State private var loading = true

    var body: some View {
        Sheet(title: "Hooks", detail: "\(hooks.count)", busy: loading, close: close) {
            Cards {
                if !loading && hooks.isEmpty {
                    Text("No hooks. Add them under \"hooks\" in ~/.claude/settings.json.")
                        .foregroundStyle(.secondary).padding(.leading, inset - edge)
                }
                ForEach(Array(hooks.enumerated()), id: \.offset) { _, hook in
                    Card(title: hook.0, detail: hook.1, note: hook.2)
                }
                Heading("Events")
                ForEach(events, id: \.0) { name, summary in Card(title: name, detail: summary) }
            }
        }
        .task {
            let reply = await session.control("get_hooks_listing")
            events = (reply.body["eventCatalog"]?.array ?? []).map { ($0["name"]?.string ?? "", $0["summary"]?.string ?? "") }
            hooks = (reply.body["hooks"]?.array ?? []).map { hook in
                let matcher = hook["matcher"]?.string ?? ""
                let source = hook["sourceLabel"]?.string ?? hook["source"]?.string ?? ""
                return (hook["event"]?.string ?? "", [matcher, source].filter { !$0.isEmpty }.joined(separator: ", "),
                        hook["displayText"]?.string ?? hook["commandText"]?.string ?? "")
            }
            loading = false
        }
    }
}

// MARK: - Memory

@available(macOS 26, *)
struct MemoryPanel: View {
    let session: Session
    let close: () -> Void
    struct File: Identifiable, Hashable { let id: String; let label: String; let exists: Bool }
    @State private var files: [File] = []
    @State private var memories: [String] = []
    @State private var auto = ""
    @State private var editing: File?
    @State private var text = ""
    @State private var saved = ""
    @State private var message: String?
    @State private var loading = true

    var body: some View {
        Sheet(title: "Memory", detail: editing?.id ?? "", busy: loading, close: close) {
            if let file = editing {
                TextEditor(text: $text)
                    .frame(height: 300)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .background(card, in: .rect(cornerRadius: bar / 2))
                HStack(spacing: 8) {
                    Message(text: message)
                    Spacer()
                    Pill("Back") { editing = nil; message = nil }
                    Pill("Save", bold: true) { Task { await save(file) } }.disabled(text == saved)
                }
            } else {
                Cards {
                    ForEach(Array(files.enumerated()), id: \.element.id) { i, file in
                        Button { Task { await open(file) } } label: {
                            Card(title: file.label, detail: file.id, note: file.exists ? "" : "Not created yet") {
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary).padding(.trailing, 12)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .pick(file.id, i, enter: { Task { await open(file) } })
                    }
                    if !auto.isEmpty { Card(title: "Auto memory", detail: auto) }
                    if !memories.isEmpty {
                        Heading("Memories")
                        ForEach(memories, id: \.self) { Card(title: $0) }
                    }
                }
                Message(text: message)
            }
        }
        .task { await load() }
    }

    private func load() async {
        let reply = await session.control("get_memory_dialog")
        files = (reply.body["files"]?.array ?? []).compactMap {
            guard let path = $0["path"]?.string else { return nil }
            return File(id: path, label: $0["label"]?.string ?? path, exists: $0["exists"]?.bool ?? false)
        }
        memories = (reply.body["memories"]?.array ?? []).compactMap { $0["name"]?.string ?? $0["path"]?.string ?? $0.string }
        auto = reply.body["auto_memory"]?["status"]?.string ?? ""
        loading = false
    }

    private func open(_ file: File) async {
        loading = true
        let (ok, output) = file.exists ? await Host.run(session.host, "cat " + Host.quote(file.id) + " 2>/dev/null") : (true, "")
        guard ok else { message = "Could not read \(file.label)."; loading = false; return }
        text = output
        saved = output
        editing = file
        loading = false
    }

    private func save(_ file: File) async {
        loading = true
        let folder = (file.id as NSString).deletingLastPathComponent
        let (ok, output) = await Host.run(session.host, "mkdir -p \(Host.quote(folder)) && cat > \(Host.quote(file.id))",
                                          input: Data(text.utf8))
        message = ok ? "Saved. Claude reads it from the next message on." : "Could not save: \(output)"
        if ok { saved = text }
        loading = false
    }
}

// MARK: - Permissions

@available(macOS 26, *)
struct PermissionsPanel: View {
    let session: Session
    let close: () -> Void
    @State private var rules: [(String, String, String)] = []
    @State private var dirs: [String] = []
    @State private var message: String?
    @State private var loading = true

    static let modes: [(String, String, String)] = [
        ("default", "Ask", "Ask before each tool that changes something"),
        ("acceptEdits", "Accept edits", "Edit files without asking; ask for the rest"),
        ("plan", "Plan", "Read and plan; change nothing"),
        ("auto", "Auto", "A classifier decides what is safe to run"),
    ]

    var body: some View {
        Sheet(title: "Permissions", busy: loading, close: close) {
            Cards {
                Heading("Mode")
                ForEach(Array(Self.modes.enumerated()), id: \.element.0) { i, item in
                    let (mode, title, about) = item
                    Card(title: title, detail: about) {
                        if session.mode == mode {
                            Text("On").foregroundStyle(.secondary).padding(.horizontal, 12)
                        } else {
                            Pill("Use") { Task { message = await session.setMode(mode) } }
                        }
                    }
                    .pick(mode, i, enter: { Task { message = await session.setMode(mode) } })
                }
                Heading("Rules")
                if rules.isEmpty && !loading {
                    Text("No rules. Claude asks each time, as the mode says.")
                        .foregroundStyle(.secondary).padding(.leading, inset - edge)
                }
                ForEach(Array(rules.enumerated()), id: \.offset) { _, rule in
                    Card(title: rule.1, detail: rule.0, note: rule.2, lines: 1)
                }
                if !dirs.isEmpty {
                    Heading("Folders")
                    ForEach(dirs, id: \.self) { Card(title: $0) }
                }
            }
            Message(text: message)
        }
        .task {
            let reply = await session.control("list_permission_rules")
            let state = reply.body["state"] ?? .null
            rules = (state["rules"]?.array ?? []).map { rule in
                let about = rule["description"].map { ($0["prefix"]?.string ?? "") + ($0["emphasis"]?.string ?? "") } ?? ""
                return ([rule["behavior"]?.string ?? "", rule["source"]?.string ?? ""].filter { !$0.isEmpty }.joined(separator: ", "),
                        rule["rule"]?.string ?? "", about)
            }
            dirs = (state["workspaceDirectories"]?.array ?? []).compactMap { $0.string ?? $0["path"]?.string }
            loading = false
        }
    }
}

// MARK: - MCP

@available(macOS 26, *)
struct McpPanel: View {
    let session: Session
    let close: () -> Void
    struct Server: Identifiable { let id: String; let status: String; let scope: String; let tools: Int }
    @State private var servers: [Server] = []
    @State private var message: String?
    @State private var loading = true

    var body: some View {
        Sheet(title: "MCP", detail: "\(servers.count) servers", busy: loading, close: close) {
            Cards(empty: "No MCP servers.", isEmpty: servers.isEmpty && !loading) {
                ForEach(Array(servers.enumerated()), id: \.element.id) { i, server in
                    let on = server.status != "disabled"
                    let stuck = server.status == "failed" || server.status == "pending" || server.status == "needs-auth"
                    Card(title: server.id, detail: "\(server.status), \(server.scope)",
                         note: server.tools > 0 ? "\(server.tools) tools" : "") {
                        if server.status == "needs-auth" { Pill("Sign in", bold: true) { login(server) } }
                        else if stuck { Pill("Reconnect") { reconnect(server) } }
                        Switch(on: on) { turn(server, on: !on) }
                    }
                    // Return reconnects one that is stuck and turns the others on or off; ← turns off, → turns on.
                    .pick(server.id, i, enter: {
                        if server.status == "needs-auth" { login(server) } else if stuck && on { reconnect(server) } else { turn(server, on: !on) }
                    },
                          left: { if on { turn(server, on: false) } }, right: { if !on { turn(server, on: true) } })
                }
            }
            Message(text: message)
        }
        .task { await load() }
    }

    /// Signs in to a server that needs it: its page opens in the browser, and the browser's return, which comes to
    /// this Mac, goes back to Claude Code on the host. Claude Code catches it itself when it runs here.
    private func login(_ server: Server) {
        message = "Signing in to \(server.id)…"
        loading = true
        Task {
            defer { Task { await load() } }
            let reply = await session.control("mcp_authenticate", ["serverName": .string(server.id)])
            guard reply.error == nil, let link = reply.body["authUrl"]?.string, link.hasPrefix("https://"),
                  let url = URL(string: link) else {
                message = "Could not sign in to \(server.id): \(reply.error ?? "no sign-in page came back")"
                return
            }
            NSWorkspace.shared.open(url)
            guard session.host != "local", reply.body["callbackExpected"]?.bool == true,
                  let port = reply.body["callbackPort"]?.number else {
                message = "Finish signing in to \(server.id) in the browser."
                return
            }
            message = "Finish signing in to \(server.id) in the browser…"
            guard let back = await LoopbackCallback.wait(port: Int(port)) else {
                message = "Signing in to \(server.id) did not finish."
                return
            }
            let done = await session.control("mcp_oauth_callback_url",
                                             ["serverName": .string(server.id), "callbackUrl": .string(back)])
            if let error = done.error {
                message = "Signing in to \(server.id) failed: \(error)"
            } else {
                // Claude Code keeps the token but leaves the server waiting: connecting it again uses the token.
                let again = await session.control("mcp_reconnect", ["serverName": .string(server.id)])
                message = again.error.map { "Signed in to \(server.id), but it did not connect: \($0)" }
                    ?? "Signed in to \(server.id)."
            }
            // Kept in the conversation too, so it stays once the panel closes.
            if let message { session.note(message) }
        }
    }

    private func reconnect(_ server: Server) {
        act("Reconnecting \(server.id)", "mcp_reconnect", ["serverName": .string(server.id)])
    }

    private func turn(_ server: Server, on: Bool) {
        act(on ? "Turning on \(server.id)" : "Turning off \(server.id)", "mcp_toggle",
            ["serverName": .string(server.id), "enabled": .bool(on)])
    }

    private func act(_ doing: String, _ subtype: String, _ fields: [String: JSON]) {
        message = doing + "…"
        loading = true
        Task {
            let reply = await session.control(subtype, fields)
            message = reply.error.map { "\(doing) failed: \($0)" } ?? "\(doing): done."
            await load()
        }
    }

    private func load() async {
        let reply = await session.control("mcp_status")
        // A failed read is said as one, never shown as no servers.
        if let error = reply.error { message = "Could not read the MCP servers: \(error)" }
        servers = (reply.body["mcpServers"]?.array ?? []).compactMap {
            guard let name = $0["name"]?.string else { return nil }
            return Server(id: name, status: $0["status"]?.string ?? "", scope: $0["scope"]?.string ?? "",
                          tools: $0["tools"]?.array?.count ?? 0)
        }
        loading = false
    }
}

// MARK: - Model

@available(macOS 26, *)
struct ModelPanel: View {
    let session: Session
    let close: () -> Void
    struct Model: Identifiable { let id: String; let name: String; let about: String; let resolved: String }
    @State private var models: [Model] = []
    @State private var message: String?
    @State private var loading = true
    @Environment(PanelKeys.self) private var keys: PanelKeys?

    var body: some View {
        // The model in use, as the first entry that resolves to it (Default stands for whichever is recommended).
        let current = models.first { $0.id != "default" && session.model.hasPrefix($0.resolved) }?.id
        Sheet(title: "Model", detail: session.model, busy: loading, close: close) {
            Cards {
                ForEach(Array(models.enumerated()), id: \.element.id) { i, model in
                    // As the effort panel: Return picks, and the one in use says On.
                    Card(title: model.name, detail: model.about) {
                        if model.id == current { Text("On").foregroundStyle(.secondary).padding(.horizontal, 12) }
                    }
                    .pick(model.id, i, enter: { if model.id != current { use(model) } })
                }
            }
            Message(text: message)
        }
        .task {
            let reply = await session.control("list_models")
            models = (reply.body["models"]?.array ?? []).compactMap {
                guard let value = $0["value"]?.string else { return nil }
                return Model(id: value, name: $0["displayName"]?.string ?? value, about: $0["description"]?.string ?? "",
                             resolved: $0["resolvedModel"]?.string ?? value)
            }
            // The pick starts on the model in use.
            if let i = models.firstIndex(where: { $0.id != "default" && session.model.hasPrefix($0.resolved) }) { keys?.at = i }
            loading = false
        }
    }

    private func use(_ model: Model) {
        Task {
            let reply = await session.control("set_model", ["model": .string(model.id)])
            message = reply.error.map { "Could not switch: \($0)" } ?? "Claude answers with \(model.name) from now on."
            if reply.error == nil { session.setModel(model.resolved) }
        }
    }
}

// MARK: - Plan

@available(macOS 26, *)
struct PlanPanel: View {
    let session: Session
    let close: () -> Void
    @State private var plan = ""
    @State private var message: String?
    @State private var loading = true

    var body: some View {
        Sheet(title: "Plan", busy: loading, close: close) {
            Card(title: "Plan mode", detail: "Claude reads and plans; it changes nothing") {
                Switch(on: session.mode == "plan") { turn(session.mode != "plan") }
            }
            .pick("plan", 0, enter: { turn(session.mode != "plan") }, left: { turn(false) }, right: { turn(true) })
            Scroller {
                if plan.isEmpty {
                    Text(loading ? "" : "No plan yet.").foregroundStyle(.secondary).padding(.leading, inset - edge)
                } else {
                    Markdown(text: plan).padding(.horizontal, inset - edge)
                }
            }
            Message(text: message)
        }
        .task {
            let reply = await session.control("get_plan")
            plan = reply.body["content"]?.string ?? reply.body["plan"]?.string ?? ""
            loading = false
        }
    }

    private func turn(_ on: Bool) {
        guard on != (session.mode == "plan") else { return }
        Task { message = await session.setMode(on ? "plan" : session.usual) }
    }
}

// MARK: - Resume

@available(macOS 26, *)
struct ResumePanel: View {
    let session: Session
    let actions: PanelActions
    /// `state` is what a session the host keeps does now, when it is not idle.
    struct Past: Identifiable { let id: String; let when: Date; let first: String; var state: String? }
    @State private var past: [Past] = []
    @Environment(\.panelQuery) private var search
    @State private var loading = true

    var body: some View {
        let query = search.lowercased()
        let found = past.filter { query.isEmpty || $0.first.lowercased().contains(query) }
        Sheet(title: "Resume", detail: session.follows ? session.host : session.folder,
              busy: loading, close: actions.close) {
            Cards(empty: session.follows ? "No earlier conversations on \(session.host)." : "No earlier conversations in this folder.",
                  isEmpty: found.isEmpty && !loading) {
                ForEach(Array(found.enumerated()), id: \.element.id) { i, item in
                    Button { resume(item) } label: {
                        Card(title: item.first,
                             detail: item.state ?? item.when.formatted(.relative(presentation: .named)), lines: 1)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .pick(item.id, i, enter: { resume(item) })
                }
            }
        }
        .task { await load() }
    }

    private func resume(_ item: Past) {
        actions.open(Session(host: session.host, folder: session.folder, resume: item.id))
        actions.close()
    }

    /// The conversations Claude Code kept for this folder, newest first: id, time, and the first thing the person said.
    private func load() async {
        // The conversations kilod keeps with no tab open: picking one opens a tab on it, for every client.
        if session.follows {
            past = (await Kilod.history(session.host) ?? []).map {
                Past(id: $0.id, when: Date(timeIntervalSince1970: $0.since / 1000), first: $0.name, state: nil)
            }
            loading = false
            return
        }
        // Python on the host reads each file's first words the person typed, whole lines, however long.
        let script = #"""
        cd FOLDER 2>/dev/null && python3 -c '
        import glob, json, os, re
        d = os.path.expanduser("~/.claude/projects/") + re.sub("[^A-Za-z0-9]", "-", os.getcwd())
        for f in sorted(glob.glob(d + "/*.jsonl"), key=os.path.getmtime, reverse=True)[:80]:
            first = ""
            with open(f, errors="replace") as lines:
                for line in lines:
                    if ""type":"user"" not in line or ""isMeta":true" in line: continue
                    first = line.strip(); break
            print(os.path.basename(f)[:-6] + "	" + str(int(os.path.getmtime(f))) + "	" + first)
        '
        """#.replacingOccurrences(of: "FOLDER", with: session.folder)
        let (_, output) = await Host.run(session.host, script)
        past = output.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, let seconds = Double(parts[1]), String(parts[0]) != session.sessionID else { return nil }
            // A conversation with nothing said in it is not worth going back to, as in the terminal's list.
            guard let first = Transcript.messages(jsonl: Data(parts[2].utf8)).first(where: { $0.role == .user })?.text,
                  !first.isEmpty else { return nil }
            return Past(id: String(parts[0]), when: Date(timeIntervalSince1970: seconds),
                        first: first.split(separator: "\n").first.map(String.init) ?? "")
        }
        loading = false
    }
}

// MARK: - Diff

@available(macOS 26, *)
struct DiffPanel: View {
    let session: Session
    let close: () -> Void
    struct Change: Identifiable { let id: String; let added: Int; let removed: Int; let status: String }
    @State private var changes: [Change] = []
    @State private var reason = ""
    @State private var open: String?
    @State private var patch = ""
    @State private var loading = true

    var body: some View {
        Sheet(title: "Diff", detail: open ?? "\(changes.count) files", busy: loading, close: close) {
            if open != nil {
                ScrollView([.vertical, .horizontal]) {
                    Text(Self.color(patch)).textSelection(.enabled).padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 320)
                .background(card, in: .rect(cornerRadius: bar / 2))
                HStack { Spacer(); Pill("Back") { open = nil } }
            } else {
                Cards(empty: reason, isEmpty: changes.isEmpty && !loading) {
                    ForEach(Array(changes.enumerated()), id: \.element.id) { i, change in
                        Button { Task { await show(change.id) } } label: {
                            Card(title: change.id, detail: "+\(change.added) -\(change.removed), \(change.status)")
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .pick(change.id, i, enter: { Task { await show(change.id) } })
                    }
                }
            }
        }
        .task {
            let reply = await session.control("get_workspace_diff")
            changes = (reply.body["diff"]?["perFileStats"]?.array ?? []).compactMap {
                guard let path = $0["path"]?.string else { return nil }
                return Change(id: path, added: Int($0["added"]?.number ?? 0), removed: Int($0["removed"]?.number ?? 0),
                              status: $0["status"]?.string ?? "")
            }
            reason = switch reply.body["noDiffReason"]?.string {
            case "no-repository": "This folder is not a git repository."
            case nil: "No changes."
            case let other?: other
            }
            loading = false
        }
    }

    private func show(_ path: String) async {
        loading = true
        let (_, output) = await Host.run(session.host, "cd \(session.folder) && { git diff HEAD -- \(Host.quote(path)); git diff --no-index /dev/null \(Host.quote(path)) 2>/dev/null; } | head -3000")
        patch = output
        open = path
        loading = false
    }

    /// Added lines green, removed lines red, hunk heads quiet.
    static func color(_ patch: String) -> AttributedString {
        var result = AttributedString()
        for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            var piece = AttributedString(line + "\n")
            if line.hasPrefix("+") && !line.hasPrefix("+++") { piece.foregroundColor = .green }
            else if line.hasPrefix("-") && !line.hasPrefix("---") { piece.foregroundColor = .red }
            else if line.hasPrefix("@@") || line.hasPrefix("diff ") || line.hasPrefix("index ") { piece.foregroundColor = .secondary }
            result += piece
        }
        return result
    }
}

// MARK: - Tasks

@available(macOS 26, *)
struct TasksPanel: View {
    let session: Session
    let close: () -> Void
    @State private var output: [String: String] = [:]
    @State private var message: String?

    var body: some View {
        Sheet(title: "Tasks", detail: "\(session.tasks.count) running", close: close) {
            Cards(empty: "Nothing runs in the background.", isEmpty: session.tasks.isEmpty) {
                ForEach(Array(session.tasks.enumerated()), id: \.element.id) { i, task in
                    VStack(alignment: .leading, spacing: 8) {
                        Card(title: task.description, detail: task.kind.replacingOccurrences(of: "local_", with: "")) {
                            Pill(output[task.id] == nil ? "Output" : "Hide") { show(task.id) }
                            Pill("Stop") { stop(task.id) }
                        }
                        // Return shows or hides the output.
                        .pick(task.id, i, enter: { show(task.id) })
                        if let text = output[task.id] {
                            Text(text.isEmpty ? "No output yet." : String(text.suffix(4000)))
                                .foregroundStyle(.secondary).textSelection(.enabled)
                                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                .background(.fill.quaternary, in: .rect(cornerRadius: 8))
                        }
                    }
                }
            }
            Message(text: message)
        }
    }

    private func show(_ id: String) {
        if output[id] != nil { output[id] = nil; return }
        Task {
            let reply = await session.control("get_task_output", ["task_id": .string(id)])
            output[id] = reply.body["output"]?.string ?? reply.body["text"]?.string ?? reply.error ?? ""
        }
    }

    private func stop(_ id: String) {
        Task {
            let reply = await session.control("stop_task", ["task_id": .string(id)])
            message = reply.error.map { "Could not stop: \($0)" } ?? "Stopped."
        }
    }
}

// MARK: - Rewind

@available(macOS 26, *)
struct RewindPanel: View {
    let session: Session
    let actions: PanelActions
    /// The message picked, and what going back to before it would change in the files.
    @State private var picked: Session.Row?
    @State private var preview = ""
    @State private var canCode = false
    @State private var message: String?
    @State private var busy = false
    @Environment(PanelKeys.self) private var keys: PanelKeys?

    var body: some View {
        let yours = Array(session.rows.filter { $0.kind == .you && !$0.uuid.isEmpty }.reversed())
        Sheet(title: "Rewind", detail: picked == nil ? "Go back to before a message" : "", busy: busy, close: actions.close) {
            if let row = picked {
                Card(title: row.text.split(separator: "\n").first.map(String.init) ?? "", note: preview, lines: 6)
                // The keys step through the choices, ← and → as well as ↑ and ↓.
                let choices = self.choices(row)
                HStack(spacing: 8) {
                    ForEach(Array(choices.enumerated()), id: \.element.0) { i, choice in
                        if i == 1 { Spacer() }
                        Pill(choice.0, bold: choice.0 == "Both", action: choice.1)
                            .pick(choice.0, i, enter: choice.1, left: { _ = keys?.move(-1) }, right: { _ = keys?.move(1) })
                    }
                }
                Message(text: message)
            } else {
                Cards(empty: "Nothing to go back to yet.", isEmpty: yours.isEmpty) {
                    ForEach(Array(yours.enumerated()), id: \.element.id) { i, row in
                        Button { Task { await pick(row) } } label: {
                            Card(title: row.text.split(separator: "\n").first.map(String.init) ?? "", lines: 1) {
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary).padding(.trailing, 12)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .pick(row.id, i, enter: { Task { await pick(row) } })
                    }
                }
            }
        }
    }

    /// What can be done with the message picked: back to the list, or going back in the code, the conversation or both.
    private func choices(_ row: Session.Row) -> [(String, () -> Void)] {
        var all: [(String, () -> Void)] = [("Back", { picked = nil; message = nil; keys?.at = 0 })]
        if canCode { all.append(("Code", { Task { await code(row) } })) }
        all.append(("Conversation", { Task { await conversation(row) } }))
        if canCode { all.append(("Both", { Task { if await code(row) { await conversation(row) } } })) }
        return all
    }

    /// Asks what going back would change, before anything changes.
    private func pick(_ row: Session.Row) async {
        busy = true
        defer { busy = false }
        let reply = await session.control("rewind_files", ["user_message_id": .string(row.uuid), "dry_run": .bool(true)])
        canCode = reply.error == nil && reply.body["canRewind"]?.bool == true
        let files = reply.body["filesChanged"]?.array?.compactMap(\.string) ?? []
        if canCode && !files.isEmpty {
            let added = Int(reply.body["insertions"]?.number ?? 0), removed = Int(reply.body["deletions"]?.number ?? 0)
            preview = "Code: \(files.count) file\(files.count == 1 ? "" : "s") go back (+\(added) -\(removed)): "
                + files.prefix(6).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        } else {
            canCode = false
            preview = "Code: no file changed since this message."
        }
        preview += "\nConversation: continues from before this message, with it back in the field."
        picked = row
        // Return then does the most it can: both when the code can go back, the conversation otherwise.
        keys?.at = canCode ? 3 : 1
    }

    /// Puts the files back as they were before the message.
    private func code(_ row: Session.Row) async -> Bool {
        busy = true
        defer { busy = false }
        let reply = await session.control("rewind_files", ["user_message_id": .string(row.uuid)])
        if let error = reply.error ?? reply.body["error"]?.string {
            message = "Could not restore the code: \(error)"
            return false
        }
        message = "Code restored."
        return true
    }

    /// Continues the conversation from just before the message, in this tab, with the message back in the composer.
    private func conversation(_ row: Session.Row) async {
        busy = true
        defer { busy = false }
        if let next = await session.withdraw(row) { actions.replace(next, row.text) }
    }
}

// MARK: - Release notes

@available(macOS 26, *)
struct ReleaseNotesPanel: View {
    let session: Session
    let close: () -> Void
    @State private var notes = ""
    @State private var loading = true

    var body: some View {
        Sheet(title: "Release notes", busy: loading, close: close) {
            Scroller { Markdown(text: notes).padding(.horizontal, inset - edge).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .task {
            // The notes that came with the Claude Code on the session's machine, the newest versions first.
            let (ok, output) = await Host.run(session.host, "head -c 60000 ~/.claude/cache/changelog.md")
            var text = ok ? output : ""
            if text.isEmpty, let url = URL(string: "https://raw.githubusercontent.com/anthropics/claude-code/main/CHANGELOG.md"),
               let (data, _) = try? await URLSession.shared.data(from: url) {
                text = String(decoding: data.prefix(60000), as: UTF8.self)
            }
            let versions = text.components(separatedBy: "\n## ")
            notes = versions.prefix(6).joined(separator: "\n## ").replacingOccurrences(of: "# Changelog\n", with: "")
            loading = false
        }
    }
}

// MARK: - Feedback

@available(macOS 26, *)
struct FeedbackPanel: View {
    let session: Session
    let close: () -> Void
    @State private var text = ""
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        Sheet(title: "Feedback", detail: "to Anthropic", busy: busy, close: close) {
            TextEditor(text: $text)
                .frame(height: 160)
                .scrollContentBackground(.hidden)
                .padding(10)
                .background(card, in: .rect(cornerRadius: bar / 2))
            HStack(spacing: 8) {
                Message(text: message ?? "Anthropic receives what you write and this session's transcript.")
                Spacer()
                Pill("Send", bold: true) {
                    Task {
                        busy = true
                        let reply = await session.control("submit_feedback", ["description": .string(text), "surface": .string("sdk")])
                        message = reply.error.map { "Could not send: \($0)" } ?? "Sent. Thank you."
                        if reply.error == nil { text = "" }
                        busy = false
                    }
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
            }
        }
    }
}

// MARK: - Usage

/// The plan's limits and what used them, by day or week: Claude Code's `/usage`, as rows to read and scroll.
@available(macOS 26, *)
struct UsagePanel: View {
    let session: Session
    let actions: PanelActions
    @Environment(PanelKeys.self) private var keys: PanelKeys?
    @State private var limits: [(String, String)] = []
    @State private var spans: [String: JSON] = [:]
    @State private var span = "day"
    @State private var loading = true

    var body: some View {
        let now = spans[span] ?? .null
        let has = if case .object = now { true } else { false }
        let fix = now["fix"]?["messages"]?.array?.first?.string
        Sheet(title: "Usage", detail: session.place, busy: loading, close: actions.close) {
            let _ = keys?.tab = { [$span] in $span.wrappedValue = $span.wrappedValue == "day" ? "week" : "day" }
            Pages(pages: [("day", "Last 24 hours"), ("week", "Last 7 days")], page: $span)
            Cards(empty: "Claude Code did not answer.", isEmpty: limits.isEmpty && spans.isEmpty && !loading) {
                ForEach(limits, id: \.0) { Card(title: $0.0, detail: $0.1) }
                if has {
                    Heading("\(Int(now["request_count"]?.number ?? 0)) requests, \(Int(now["session_count"]?.number ?? 0)) sessions")
                    ForEach(Array((now["recommendations"]?.array ?? []).enumerated()), id: \.offset) { _, tip in
                        Card(title: "\(Int(tip["pct"]?.number ?? 0))%  " + (tip["title"]?.string ?? ""),
                             detail: tip["detail"]?.string ?? "")
                    }
                    ForEach([("skills", "Skills"), ("agents", "Subagents"), ("plugins", "Plugins"), ("mcp_servers", "MCP servers")],
                            id: \.0) { key, title in
                        let top = (now[key]?.array ?? []).compactMap { item in
                            item["name"]?.string.map { "\($0) \(Int(item["pct"]?.number ?? 0))%" }
                        }
                        if !top.isEmpty { Card(title: title, detail: top.joined(separator: ", ")) }
                    }
                    if let fix {
                        // Return puts Claude Code's own request to fix these in the composer, to read first.
                        Card(title: "Ask Claude to fix these", detail: "Return puts the request in the composer")
                            .pick("fix", 0, enter: { actions.write(fix) })
                    }
                }
            }
        }
        .task {
            let reply = await session.control("get_usage")
            for (key, label) in [("session", "Session limit"), ("weekly_all", "Weekly limit"), ("weekly_opus", "Weekly Opus limit")] {
                guard let limit = reply.body["rate_limits"]?["limits"]?.array?.first(where: { $0["kind"]?.string == key })
                        ?? (reply.body["limits"]?.array ?? []).first(where: { $0["kind"]?.string == key }),
                      let used = limit["percent"]?.number else { continue }
                let resets = limit["resets_at"]?.string.flatMap { ISO8601DateFormatter.withFraction.date(from: $0) }
                limits.append((label, "\(Int(used))% used" + (resets.map { ", resets " + $0.formatted(.relative(presentation: .named)) } ?? "")))
            }
            if case .object(let all)? = reply.body["behaviors"] { spans = all }
            loading = false
        }
    }
}

// MARK: - Effort

/// How hard Claude thinks: the levels the model in use takes, the one in use marked. Return picks one.
@available(macOS 26, *)
struct EffortPanel: View {
    let session: Session
    let close: () -> Void
    @Environment(PanelKeys.self) private var keys: PanelKeys?
    @State private var levels: [String] = []
    @State private var current: String?
    @State private var message: String?
    @State private var loading = true

    static let about = ["low": "Quick answers, little thinking", "medium": "Some thinking",
                        "high": "Thinks things through", "xhigh": "Thinks longer on hard work",
                        "max": "Thinks as long as it needs"]

    var body: some View {
        Sheet(title: "Effort", detail: current ?? "", busy: loading, close: close) {
            Cards(empty: "This model takes no effort levels.", isEmpty: levels.isEmpty && !loading) {
                ForEach(Array(levels.enumerated()), id: \.element) { i, level in
                    Card(title: level, detail: Self.about[level] ?? "") {
                        if level == current { Text("On").foregroundStyle(.secondary).padding(.horizontal, 12) }
                    }
                    .pick(level, i, enter: { use(level) })
                }
            }
            Message(text: message)
        }
        .task {
            async let settings = session.control("get_settings")
            async let models = session.control("list_models")
            let (s, m) = await (settings, models)
            current = s.body["applied"]?["effort"]?.string
            let model = (m.body["models"]?.array ?? []).first {
                $0["value"]?.string != "default" && session.model.hasPrefix($0["resolvedModel"]?.string ?? "-")
            }
            levels = model?["supportedEffortLevels"]?.array?.compactMap(\.string) ?? ["low", "medium", "high", "xhigh", "max"]
            // The pick starts on the level in use.
            if let current, let i = levels.firstIndex(of: current) { keys?.at = i }
            loading = false
        }
    }

    private func use(_ level: String) {
        Task {
            let reply = await session.control("apply_flag_settings", ["settings": .object(["effortLevel": .string(level)])])
            if let error = reply.error { message = "Could not set the effort: \(error)"; return }
            current = level
            message = "Claude thinks at \(level) from the next message on."
        }
    }
}

// MARK: - Theme

@available(macOS 26, *)
struct ThemePanel: View {
    let close: () -> Void
    @AppStorage("desk.theme") private var theme = "system"
    static let themes = [("system", "System"), ("light", "Light"), ("dark", "Dark")]

    private func step(_ by: Int) {
        let i = Self.themes.firstIndex { $0.0 == theme } ?? 0
        theme = Self.themes[(i + by + Self.themes.count) % Self.themes.count].0
    }

    var body: some View {
        Sheet(title: "Theme", close: close) {
            Pages(pages: Self.themes, page: $theme)
                .pick("theme", 0, enter: { step(1) }, left: { step(-1) }, right: { step(1) })
        }
    }
}
