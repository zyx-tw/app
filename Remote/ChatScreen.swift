import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The title's menu, for a conversation that can be renamed. One with a fixed name has no menu, so no arrow either.
private struct RenameMenu: ViewModifier {
    let on: Bool
    let rename: () -> Void

    func body(content: Content) -> some View {
        if on {
            content.toolbarTitleMenu { Button("重新命名", systemImage: "pencil", action: rename) }
        } else {
            content
        }
    }
}

/// One session's conversation, with a field to send it a message.
struct ChatScreen: View {
    let session: RemoteSession
    /// The machine the session runs on.
    let api: RemoteAPI
    /// Called when the pane now holds another conversation, as after /resume picks one.
    var moved: (RemoteSession) -> Void = { _ in }
    /// A name the screen keeps whatever the conversation is called, as the zyx app's one conversation does. It
    /// cannot be renamed then.
    var named: String?
    /// Claude's words in a bubble too, as the person's are: the zyx app's conversation reads as two people writing.
    var bubbles = false
    /// A work tab: the steps between Claude's words (its tools) show as the Mac shows them (`StepsRow`), and while it
    /// works, the turning mark (`WorkingRow`) instead of a doing bubble. Home shows neither.
    var steps = false

    @State private var messages: [RemoteMessage] = []
    /// Kilo's bubbles that just arrived, by id, with their order among them: they pop in one after another.
    @State private var popping: [String: Int] = [:]
    /// Counts what arrived for the person to feel: a new bubble of Kilo's, or a reaction.
    @State private var pops = 0
    /// Where in the transcript the earliest message shown starts: zero when nothing is before it.
    @State private var oldest: Int?
    /// The person scrolled back for older messages: the latest reads join onto them instead of replacing them.
    @State private var pagedBack = false
    @State private var loadingOlder = false
    /// The latest read as last written to the cache.
    @State private var cached: [RemoteMessage] = []
    /// The row to keep in place while older messages are put above it.
    @State private var keep: String?
    /// In the zyx app, the bubble that says what Kilo is doing is numbered: the words that grow out of it keep
    /// its number, so they are the same bubble, and the next one gets the next number.
    @State private var bubble = 0
    /// The messages that grew out of a doing bubble, with that bubble's number.
    @State private var grown: [String: Int] = [:]
    /// The person is at the end of the conversation: what arrives keeps them there.
    @State private var atEnd = true
    /// The end is on screen now, whoever moved it there; `atEnd` follows it only while the person scrolls.
    @State private var nearEnd = true
    /// The person has not touched the conversation since it opened: whatever arrives shows the end, the newest in
    /// sight, as when the app opens from a notification and the newest messages come a moment later.
    @State private var untouched = true
    /// The person's finger moves the conversation, or it glides on from their flick.
    @State private var scrolling = false
    /// The person's finger is on the conversation now.
    @State private var tracking = false
    /// A push up past the end reads the latest again: on while that read runs.
    @State private var refreshing = false
    /// Counts the sends: each one shows the end of the conversation, wherever the person had scrolled to.
    @State private var sent = 0
    /// The person's messages on their way, shown until the conversation holds them.
    @State private var pending: [Pending] = []
    /// The message the next one answers, while a reply is being written: shown above the field.
    @State private var replying: Quote?
    /// The message a tap on a quote went to: it flashes in the accent color for a moment.
    @State private var flashed: String?
    @State private var model: String?
    @State private var live: RemoteSession?
    @State private var context: Int?
    /// The work the session runs in the background; while there is any, it takes the context's place in the toolbar.
    @State private var tasks: [RemoteTask] = []
    @State private var showTasks = false
    @State private var zoomed: Zoomed?
    @State private var attached: [Attachment] = []
    @State private var picked: [PhotosPickerItem] = []
    @State private var pickingPhotos = false
    @State private var pickingFiles = false
    @State private var takingPhoto = false
    @State private var terminal = false
    /// The Mac's models and usage limits, and whether the usage sheet is open.
    @State private var account: RemoteAccount?
    @State private var usage = false
    @State private var accountFailed = false
    /// The host has its own pages for the model, the effort, the MCP servers and the plugins; the one open.
    @State private var controls = false
    @State private var page: ControlPage?
    /// The model picked here, shown until the conversation's own model says otherwise.
    @State private var chosen: String?
    /// The rename dialog, from the title's menu, and the name being typed.
    @State private var renaming = false
    @State private var newName = ""
    /// The name just saved, shown until the host's list says it too: the host reads it from the transcript.
    @State private var renamed: String?
    @State private var loaded = false
    @State private var draft = ""
    @State private var sending = false
    /// Photos and files still being read: the message waits for them, so none is left behind.
    @State private var loading = 0
    @State private var failed = false
    /// Counts the times the app came back to the front: each starts the reads over at once, instead of waiting on
    /// a read the system froze in the background.
    @State private var wake = 0
    @Environment(\.scenePhase) private var phase
    @State private var notSent: String?
    @State private var typing = false
    @State private var voice = Voice()
    @State private var commands: [RemoteCommand] = []
    /// What the pane shows while the session waits on a dialog, to answer it here.
    @State private var pane: RemotePane?
    /// The conversations running when a pick began: the one the pane moves to is not among them.
    @State private var following: Set<String> = []
    @State private var answering = false
    @State private var stale = false
    @State private var stopping = false
    /// When the turn that Stop was pressed in began: a newer turn can be stopped again.
    @State private var stoppedTurn: Double?
    /// Counts the reads, so an answer that comes back after a newer one is dropped.
    @State private var reads = 0

    var body: some View {
        // The pictures and the terminal sheet inside ask the same machine.
        conversation.environment(\.remote, api)
    }

    private var conversation: some View {
        ScrollViewReader { scroll in
            ScrollView {
                // In the zyx app the gaps follow the chat's rhythm (`ChatTime`): close within one side's run of
                // bubbles, wide between sides, and a line with the time after a pause.
                LazyVStack(alignment: .leading, spacing: bubbles ? 0 : Space.section) {
                    // Older messages are read only when the person scrolls up to them.
                    if loaded, (oldest ?? 0) > 0 {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            // Again each time the point moves back while it is still on screen (a short page),
                            // and again after a failed read, until it is scrolled away.
                            .task(id: oldest) {
                                while !Task.isCancelled, await !loadOlder() {
                                    try? await Task.sleep(for: .seconds(3))
                                }
                            }
                    }
                    let rows = shown
                    let rhythm = bubbles ? Self.rhythm(rows) : [:]
                    let runs = Self.runs(rows, rhythm)
                    ForEach(rows) { row in
                        if let before = rhythm[row.id] { Gap(before: before) }
                        if case .tools(let tools) = row {
                            if steps {
                                // The last step runs while the tab works and nothing came after it.
                                let running = (live ?? session).working && row.id == rows.last?.id
                                StepsRow(tools.enumerated().map { i, tool in
                                    ChatStep(id: tool.id, line: tool.text, state: running && i == tools.count - 1 ? .running : .done)
                                })
                                .font(.subheadline)
                                .padding(.top, Space.tight)
                            } else {
                                ToolsRow(tools: tools)
                            }
                        } else if let message = row.message {
                            // A doing bubble and the words it becomes go through this one branch, so they stay one view.
                            // A page on dev.zyx.tw that Kilo links gets a card under its words, and only the card
                            // names it; a tap opens it.
                            let carded = bubbles && message.role == .assistant && row.doing == nil && message.image != true
                            let words = carded ? Self.uncarded(message) : message
                            if !words.text.isEmpty || words.image == true || row.doing != nil {
                                MessageRow(message: words, session: session.id, bubbles: bubbles, doing: row.doing,
                                           run: runs[row.id] ?? .alone, pop: popping[row.id], flash: flashed == words.id,
                                           reply: row.doing == nil && message.role != .note ? { reply(to: words) } : nil,
                                           go: { quote in Task { await go(to: quote, from: message.id, scroll) } }) { open($0) }
                            }
                            if carded {
                                ForEach(Reply.pageCards(message.text), id: \.self) { id in
                                    PageCard(id: id)
                                        .padding(.top, Space.tight)
                                        .padding(.trailing, Space.wide)
                                        .transition(.blurReplace)
                                }
                            }
                            // A message that did not go says so under its last row, as in Messages, with a retry.
                            if let failed = pending.first(where: { $0.state == .failed && $0.rows.last?.id == message.id }) {
                                NotSentRow(.phone) { retry(failed.id) } drop: { drop(failed.id) }
                                    .padding(.top, bubbles ? Space.tight : 0)
                                    .transition(.blurReplace)
                            }
                        }
                    }
                    if bubbles, let form = pane?.form {
                        // The bar below is the form; here only one line of what Kilo asks, on its side.
                        ChatBubble(.claude) {
                            Text(MarkdownText.inline(FormBar.asking(form))).lineLimit(2).foregroundStyle(.secondary)
                        }
                        .chatSide(.claude)
                            .padding(.top, Space.section)
                            .transition(.blurReplace)
                    } else if let pane, RemoteDialog(screen: pane.text) != nil {
                        // The dialog stands in the field's place, below.
                        EmptyView()
                    } else if let pane, pane.waiting, picker == nil {
                        // A list Claude Code shows that has no numbers to tap, such as /resume's sessions: the
                        // list itself, and the keys that move through it.
                        PickerCard(text: pane.text, stale: stale, answering: answering || failed) { press($0, at: pane) }
                            .padding(.top, bubbles ? Space.section : 0)
                    } else if (live ?? session).working, !bubbles || steps {
                        // Home says it in a bubble of its own, among the rows above; a work tab with the Mac's mark.
                        if steps {
                            WorkingRow("工作中").font(.subheadline).padding(.top, Space.tight)
                        } else {
                            Thinking(since: (live ?? session).since)
                        }
                    }
                    if refreshing {
                        ProgressView()
                            .accessibilityLabel("讀取最新")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, Space.medium)
                            .transition(.opacity)
                    }
                    // The scroll's end: in the zyx app, room above the field, the same after every message.
                    Group { if bubbles { ChatEnd() } else { Color.clear.frame(height: 1) } }.id(Self.end)
                }
                .padding(.horizontal, Space.edge)
                .padding(.top, Space.small)
            }
            .onScrollGeometryChange(for: Reach.self) { geometry in
                // What shows ends above the field, which sits over the conversation as its bottom inset.
                let shown = geometry.contentOffset.y + geometry.containerSize.height - geometry.contentInsets.bottom
                // How far the person pushed past the end; a conversation shorter than the screen ends at its bottom.
                let bottom = max(geometry.contentSize.height, geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom)
                return Reach(height: geometry.contentSize.height, atEnd: shown >= geometry.contentSize.height - 80,
                             past: max(0, (shown - bottom).rounded()))
            } action: { before, now in
                nearEnd = now.atEnd
                // The newest is at the bottom: a push up past it reads the latest again, as a pull down does in Mail.
                if tracking, now.past > 50, before.past <= 50, !refreshing { refresh(scroll) }
                // What arrives makes the conversation taller, which alone leaves the end behind: a person who
                // was at the end stays there, through a new message, one that grows as it is written, and rows
                // that turn out taller once measured. Only the person's own scrolling takes them away from it.
                if now.height != before.height, atEnd || untouched {
                    scroll.scrollTo(Self.end, anchor: .bottom)
                } else if scrolling {
                    atEnd = now.atEnd
                }
            }
            .onScrollPhaseChange { before, phase in
                scrolling = phase == .tracking || phase == .interacting || phase == .decelerating
                tracking = phase == .tracking || phase == .interacting
                if tracking { untouched = false }
                // Where the person's own scroll came to rest decides; a jump made here, which may land short
                // of rows not yet measured, does not.
                let theirs = before == .tracking || before == .interacting || before == .decelerating
                if phase == .idle, theirs { atEnd = nearEnd }
            }
            // The words fade out under the bars, as in the system's own apps.
            .scrollEdgeEffectStyle(.soft, for: .all)
            .scrollDismissesKeyboard(.interactively)
            // A tap on the conversation puts the keyboard away; what is under the tap still gets it.
            .contentShape(.rect)
            .simultaneousGesture(TapGesture().onEnded { Self.endTyping() })
            .onChange(of: messages.last?.id) {
                // A conversation opens at its end, and follows what arrives while the person is there,
                // as in Messages; scrolled back, what is read stays put.
                guard !loaded || atEnd || untouched else { return }
                if loaded, !untouched {
                    withAnimation { scroll.scrollTo(Self.end, anchor: .bottom) }
                } else {
                    // The rows are measured as they come on screen: the first jumps land short, so it
                    // jumps again once they are.
                    Task {
                        for wait in [0, 100, 300] {
                            try? await Task.sleep(for: .milliseconds(wait))
                            scroll.scrollTo(Self.end, anchor: .bottom)
                        }
                        // `-remoteSampleScroll <row>` puts that row at the top, under the bar, for a screenshot of
                        // what scrolls under Kilo's name.
                        if RemoteAPI.sample, let row = UserDefaults.standard.string(forKey: "remoteSampleScroll") {
                            try? await Task.sleep(for: .milliseconds(500))
                            untouched = false
                            atEnd = false
                            scroll.scrollTo(row, anchor: .top)
                        }
                    }
                }
                loaded = true
            }
            // The keyboard arriving shows the end; leaving, it does not pull a person back from what they scrolled to.
            .onChange(of: typing) { _, now in
                if now || atEnd { scroll.scrollTo(Self.end, anchor: .bottom) }
            }
            .onChange(of: messages.first?.id) {
                // Not touched yet, the end stays in sight: older messages put above it move nothing.
                if untouched { keep = nil; return }
                // The row kept may be one the zyx app hides (a tool): the first shown from there on stands in.
                guard let keep, let from = messages.firstIndex(where: { $0.id == keep }) else { return }
                let rows = shown
                guard let row = messages[from...].lazy.compactMap({ message in rows.first { $0.holds(message.id) } }).first
                else { return }
                scroll.scrollTo(row.id, anchor: .top)
                self.keep = nil
            }
            .onChange(of: pane?.mark) { withAnimation { scroll.scrollTo(Self.end, anchor: .bottom) } }
            // A send shows the end at once, as in Messages: the person never scrolls down to their own words.
            .onChange(of: sent) {
                atEnd = true
                withAnimation { scroll.scrollTo(Self.end, anchor: .bottom) }
            }
            // The person's own message is drawn a moment after the tap, a photo once it is measured: the end
            // follows it, as it follows any row that grows while the end is on screen.
            .onChange(of: bubbles && pane?.form != nil) {
                // The composer grows into the form, or shrinks back: the end stays in sight above it, through
                // the change of height.
                Task {
                    for wait in [0, 150, 400] {
                        try? await Task.sleep(for: .milliseconds(wait))
                        withAnimation { scroll.scrollTo(Self.end, anchor: .bottom) }
                    }
                }
            }
            .onChange(of: pending.map(\.id)) {
                guard atEnd else { return }
                Task {
                    for wait in [0, 100, 300] {
                        try? await Task.sleep(for: .milliseconds(wait))
                        withAnimation { scroll.scrollTo(Self.end, anchor: .bottom) }
                    }
                }
            }
        }
        .overlay {
            if !loaded && failed {
                ContentUnavailableView("讀不到聊天記錄", systemImage: "wifi.exclamationmark")
            } else if !loaded {
                ProgressView()
            } else if messages.isEmpty, pending.isEmpty {
                // Read, and no message to show (a doing bubble alone is no conversation): never a black screen.
                // One tap reads it again, whole.
                ContentUnavailableView {
                    Label("沒有訊息", systemImage: "bubble.left.and.bubble.right")
                } actions: {
                    Button("重新讀取") { Task { seen = nil; await load() } }
                }
            }
        }
        .safeAreaInset(edge: .bottom) { field }
        // A light tap when Kilo's new words pop in, or it reacts.
        .sensoryFeedback(.impact(weight: .light), trigger: pops)
        .alert(notSent ?? "", isPresented: Binding(get: { notSent != nil }, set: { if !$0 { notSent = nil } })) {
            Button("好") {}
        }
        // In the zyx app the bar on top holds nothing of the conversation's: no name, no state, no menu.
        .navigationTitle(bubbles ? "" : named ?? title)
        // A tap on the title renames the session, as the system's documents do.
        .modifier(RenameMenu(on: named == nil && !bubbles) { newName = title; renaming = true })
        .alert("重新命名", isPresented: $renaming) {
            TextField("名稱", text: $newName)
            Button("取消", role: .cancel) {}
            Button("儲存") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
                if !name.isEmpty, name != title {
                    renamed = name
                    run("/rename \(name)", thenTerminal: false)
                }
            }
        }
        .navigationSubtitle(bubbles ? "" : [(live ?? session).status, model.map(Self.name)].compactMap { $0 }.joined(separator: "，"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !bubbles { ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if !tasks.isEmpty {
                        Button("\(tasks.count) 個背景工作", systemImage: "circle.dotted") { showTasks = true }
                    }
                    if controls {
                        // The host's Claude Code answers these itself: each opens its own page.
                        ForEach(ControlPage.allCases) { item in
                            Button(item.title, systemImage: item.symbol) { page = item }
                        }
                        Button("用量", systemImage: "chart.bar") { usage = true }
                    } else {
                        // Claude Code's own pickers open in the terminal, where the keys answer them.
                        // The models as the Mac's Claude Code lists them; a pick applies at once, as /model does.
                        if let models = account?.models, !models.isEmpty {
                            Menu("模型", systemImage: "cpu") {
                                Picker("模型", selection: Binding(get: { chosen ?? currentModel?.value ?? "" },
                                                                  set: { pick($0) })) {
                                    ForEach(models) { option in
                                        Button {} label: { Text(option.name); Text(option.about) }.tag(option.value)
                                    }
                                }
                                .pickerStyle(.inline)
                            }
                        } else {
                            // The Mac could not read its models: Claude Code's own picker, in the terminal.
                            Button("模型", systemImage: "cpu") { run("/model", thenTerminal: true) }
                        }
                        Menu("Effort", systemImage: "gauge.with.dots.needle.50percent") {
                            ForEach(["low", "medium", "high", "xhigh", "max"], id: \.self) { level in
                                Button(level) { run("/effort \(level)", thenTerminal: false) }
                            }
                        }
                        Button("用量", systemImage: "chart.bar") { usage = true }
                        Button("終端機畫面", systemImage: "terminal") { terminal = true }
                    }
                } label: {
                    if !tasks.isEmpty {
                        HStack(spacing: Space.tight) {
                            Circle().fill(.green).frame(width: 8, height: 8)
                            Text("\(tasks.count)").font(.subheadline.monospacedDigit())
                        }
                        .accessibilityLabel("\(tasks.count) 個背景工作，更多")
                    } else if let context {
                        Text(Self.short(context)).font(.subheadline.monospacedDigit())
                            .accessibilityLabel("對話用了 \(context) 個 token，更多")
                    } else {
                        Image(systemName: "ellipsis").accessibilityLabel("更多")
                    }
                }
            } }
        }
        .sheet(isPresented: $terminal) { TerminalSheet(session: session.id) }
        .sheet(isPresented: $showTasks) { TasksSheet(tasks: tasks, session: session.id, api: api) { await load() } }
        .sheet(item: $page, onDismiss: { Task { await load() } }) { ControlSheet(page: $0, session: session.id, api: api) }
        .sheet(isPresented: $usage) { UsageSheet(limits: account?.limits ?? (accountFailed ? [] : nil)) }
        .task { await readAccount() }
        .onChange(of: usage) { if usage { Task { await readAccount() } } }
        .photosPicker(isPresented: $pickingPhotos, selection: $picked, maxSelectionCount: RemoteGate.mostFiles, matching: .images)
        .onChange(of: picked) {
            let items = picked
            picked = []
            loading += items.count
            Task { for item in items { await attach(photo: item); loading -= 1 } }
        }
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            let urls = (try? result.get()) ?? []
            loading += urls.count
            Task { for url in urls { await attach(file: url); loading -= 1 } }
        }
        .fullScreenCover(isPresented: $takingPhoto) {
            Camera { photo in
                takingPhoto = false
                if let photo { Task { await attach(taken: photo) } }
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(item: $zoomed) { ZoomedPicture(image: $0.image) }
        // What was typed and attached here waits for the person: leaving and coming back finds it.
        .onAppear {
            // The sample opens a page by itself (`-remoteSamplePage mcp`).
            if RemoteAPI.sample, let name = UserDefaults.standard.string(forKey: "remoteSamplePage") { page = ControlPage(rawValue: name) }
            draft = Drafts.text(for: draftKey)
            attached = Drafts.files[draftKey] ?? []
            // `-remoteSampleAttach YES` starts with a photo attached, to send one in the simulator.
            if RemoteAPI.sample, UserDefaults.standard.bool(forKey: "remoteSampleAttach"), attached.isEmpty,
               let photo = UIImage(data: Sample.picture("4.9")).flatMap(Attachment.init(image:)) {
                attached = [photo]
            }
            // Words that did not go stay, marked, after the app is closed: they show again with their retry.
            for (id, kept, at) in Unsent.read(for: draftKey) where !pending.contains(where: { $0.id == id }) {
                // Kept with the quote it answers on its first line (`Quote.wrap`).
                let (quote, text) = Quote.split(kept)
                var one = at.map { Pending(id: id, text: text, pictures: 0, state: .failed, at: $0) }
                    ?? Pending(id: id, text: text, untimed: .failed)
                one.quote = quote
                pending.append(one)
                failedSends[id] = (text, [], quote)
            }
            // The conversation as it was last read shows at once; the next read brings it up to date.
            // `-remoteSampleNoCache YES` starts from nothing, as on a phone that never read this conversation.
            let fresh = RemoteAPI.sample && UserDefaults.standard.bool(forKey: "remoteSampleNoCache")
            if messages.isEmpty, !fresh, let saved = ChatCache.read(for: draftKey) {
                messages = saved.messages
                cached = saved.messages
                oldest = saved.start
                model = saved.model
                context = saved.context
            }
        }
        .onChange(of: draft) { Drafts.keep(text: draft, for: draftKey) }
        .onChange(of: attached.map(\.id)) { Drafts.files[draftKey] = attached.isEmpty ? nil : attached }
        .task { commands = (try? await api.commands()) ?? [] }
        .onChange(of: phase) { if phase == .active { wake += 1 } }
        .task(id: wake) {
            // Opened, or back in front: what did not go is tried again at once, the outbox kept from before too.
            resendFailed()
            // The conversation follows the Mac while it is on screen.
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private static let end = "end"

    private var draftKey: String { "\(api.machine.name)/\(session.id)" }

    private func readAccount() async {
        do {
            account = try await api.account()
            accountFailed = false
        } catch {
            accountFailed = account == nil
        }
    }

    private func pick(_ value: String) {
        Task {
            do {
                try await api.send("/model \(value)", to: session.id)
                chosen = value
                await load()
            } catch let error as RemoteAPI.Failure where error.waiting || error.partial != nil {
                terminal = true
            } catch {
                notSent = "沒送出，請再試一次"
            }
        }
    }

    /// The model this conversation uses, among the Mac's: a named one before "Default".
    private var currentModel: RemoteModel? {
        guard let model, let models = account?.models else { return nil }
        return models.first { $0.value != "default" && $0.resolved == model } ?? models.first { $0.resolved == model }
    }

    /// The model's name without the maker's prefix: fable-5-2.
    static func name(_ model: String) -> String {
        model.hasPrefix("claude-") ? String(model.dropFirst(7)) : model
    }

    /// A token count short enough for the bar: 182K, 1.2M.
    static func short(_ tokens: Int) -> String {
        tokens >= 1_000_000 ? String(format: "%.1fM", Double(tokens) / 1_000_000)
            : tokens >= 1000 ? "\(tokens / 1000)K" : "\(tokens)"
    }

    /// A row of the page: a message, or the tools Claude used in a row, folded into one line.
    enum Row: Identifiable {
        case message(RemoteMessage)
        case tools([RemoteMessage])
        /// The zyx app's bubble that says what Kilo is doing, under its own id.
        case doing(Musing, hurried: Bool, id: String)
        /// Kilo's words that grew out of the doing bubble `id`: shown under that id, so they are the same bubble.
        case grown(RemoteMessage, id: String)

        var id: String {
            switch self {
            case .message(let message): message.id
            case .tools(let tools): "tools-\(tools[0].id)"
            case .doing(_, _, let id), .grown(_, let id): id
            }
        }

        /// What the row shows as a message: a doing bubble is one, in Kilo's place.
        var message: RemoteMessage? {
            switch self {
            case .message(let message), .grown(let message, _): message
            case .doing(let musing, _, let id): RemoteMessage(id: id, role: .assistant, text: musing.words[0])
            case .tools: nil
            }
        }

        /// What a doing bubble says Kilo is at, and whether the person pressed for speed.
        var doing: (Musing, hurried: Bool)? {
            if case .doing(let musing, let hurried, _) = self { (musing, hurried) } else { nil }
        }

        func holds(_ message: String) -> Bool {
            switch self {
            case .message(let shown), .grown(let shown, _): shown.id == message
            case .tools(let tools): tools.contains { $0.id == message }
            case .doing: false
            }
        }
    }

    /// The rows on screen. The zyx app shows no tools: while Kilo works, one bubble at the end says what it does,
    /// in a few plain words, and becomes Kilo's words when they come.
    private var shown: [Row] {
        // The person's own messages that the conversation does not hold yet show the moment they are sent, where
        // they were sent: one sent while Kilo works stays there as Kilo's later words come under it.
        let waiting = Pending.waiting(pending, in: messages)
        let messages = Pending.placed(waiting, in: messages)
        let rows = Self.rows(messages)
        guard bubbles else { return rows }
        var shown: [Row] = rows.compactMap { row in
            switch row {
            case .tools: steps ? row : nil
            case .message(let message): grown[message.id].map { .grown(message, id: Self.bubble($0)) } ?? row
            default: row
            }
        }
        if (live ?? session).working, !(pane?.waiting ?? false), !steps {
            shown.append(.doing(Musing.of(messages), hurried: Musing.hurried(messages), id: Self.bubble(bubble)))
        }
        return shown
    }

    private static func bubble(_ number: Int) -> String { "doing-\(number)" }

    /// Kilo's words without the dev.zyx.tw pages it links (`Reply.withoutPages`): the card names each page once.
    static func uncarded(_ message: RemoteMessage) -> RemoteMessage {
        let text = Reply.withoutPages(message.text)
        guard text != message.text else { return message }
        return RemoteMessage(id: message.id, role: message.role, text: text, image: message.image, at: message.at)
    }

    /// What comes before each row in the zyx app, by the row's id.
    private static func rhythm(_ rows: [Row]) -> [String: ChatTime.Before] {
        // Steps between the words take no gap of their own: the time runs over the messages alone.
        let shown = rows.filter { $0.message != nil }
        return Dictionary(zip(shown.map(\.id), ChatTime.before(shown.compactMap(\.message))), uniquingKeysWith: { first, _ in first })
    }

    /// Each bubble's place in its run: bubbles of one side close together share their facing corners.
    private static func runs(_ rows: [Row], _ rhythm: [String: ChatTime.Before]) -> [String: ChatRun] {
        let ids = rows.filter { $0.message != nil }.map(\.id)
        var runs: [String: ChatRun] = [:]
        for (i, id) in ids.enumerated() {
            let before = rhythm[id] == .close
            let after = i + 1 < ids.count && rhythm[ids[i + 1]] == .close
            runs[id] = ChatRun(before: before, after: after)
        }
        return runs
    }

    static func rows(_ messages: [RemoteMessage]) -> [Row] {
        var rows: [Row] = []
        for message in messages {
            if message.role == .tool, case .tools(let tools)? = rows.last {
                rows[rows.count - 1] = .tools(tools + [message])
            } else {
                rows.append(message.role == .tool ? .tools([message]) : .message(message))
            }
        }
        return rows
    }

    /// The files, the words and the send button in one bar.
    /// The list Claude Code asks to pick from, while the session waits on one with no numbered choices.
    private var picker: (RemotePicker, RemotePane)? {
        guard let pane, pane.waiting, RemoteDialog(screen: pane.text) == nil, let picker = RemotePicker(screen: pane.text)
        else { return nil }
        return (picker, pane)
    }

    private var field: some View {
        Group {
            if bubbles, let pane, let form = pane.form {
                // The composer becomes the form in place, and comes back once it is sent or skipped.
                FormBar(form: form, stale: stale, answering: answering || failed) {
                    answer($0, at: pane)
                } skip: {
                    press(.escape, at: pane)
                }
                .transition(.blurReplace)
            } else if let (picker, pane) = picker {
                choices(picker, at: pane)
                    .transition(.blurReplace)
            } else if let pane, let dialog = RemoteDialog(screen: pane.text) {
                // The session takes an answer, not words, while a dialog is up: the dialog grows out of the field.
                DialogCard(dialog: dialog, stale: stale, answering: answering || failed) {
                    press($0.key, at: pane)
                } next: {
                    press(.right, at: pane)
                } terminal: {
                    terminal = true
                } cancel: {
                    press(.escape, at: pane)
                }
                .transition(.blurReplace)
            } else {
                card.transition(.blurReplace)
            }
        }
        .animation(.snappy, value: picker == nil)
        .animation(.snappy, value: pane.flatMap { RemoteDialog(screen: $0.text) } == nil)
        .animation(.snappy, value: bubbles && pane?.form != nil)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer")
        .bottomBar()
    }

    /// The list Claude Code asks to pick from, in the field's place: the session takes a pick or words, not both.
    /// Each item is a glass button of its own, as the add and send buttons are.
    private func choices(_ picker: RemotePicker, at pane: RemotePane) -> some View {
        GlassEffectContainer(spacing: Space.small) {
            ScrollView {
                VStack(spacing: Space.small) {
                    ForEach(Array(picker.items.enumerated()), id: \.offset) { index, item in
                        Button { pick(index, in: picker, at: pane) } label: {
                            VStack(alignment: .leading, spacing: Space.hairline) {
                                Text(item.label).lineLimit(1)
                                if !item.detail.isEmpty {
                                    Text(item.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Space.medium)
                            .padding(.vertical, Space.small)
                            .frame(minHeight: Control.field + Space.small)
                            .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                    if let empty = picker.empty {
                        Text(empty == "No sessions in this project yet" ? "這個資料夾還沒有其他 session" : empty)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Space.medium)
                            .frame(minHeight: Control.field + Space.small)
                    }
                    Button { press(.escape, at: pane) } label: {
                        Text("取消")
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: Control.field + Space.small)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    if stale {
                        Text("畫面剛更新，請再按一次").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollClipDisabled()
            .frame(maxHeight: 360)
            .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(answering || failed)
    }

    /// The commands offered for a slash, the attachments, and the words, in one glass frame.
    /// The composer the Mac draws too (`ComposerBar`): the commands that match a slash and what is attached above,
    /// then the add button, the words and the send button.
    private var card: some View {
        ComposerBar {
            // The message this one answers, above the words, as the portal's composer shows it.
            if let replying {
                QuoteBar(replying, words: .phone) { withAnimation(.snappy) { self.replying = nil } }
                    .transition(.blurReplace)
            }
            if !offered.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(offered) { command in
                            Button {
                                draft = "/\(command.name) "
                            } label: {
                                VStack(alignment: .leading, spacing: Space.hairline) {
                                    Text("/\(command.name)").font(.callout.monospaced())
                                    if !command.about.isEmpty {
                                        Text(command.about).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .frame(height: 46)
                                .padding(.horizontal, Space.small)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                // As tall as its rows, up to about five of them.
                .frame(height: min(CGFloat(offered.count) * 46, 220))
                .scrollBounceBehavior(.basedOnSize)
            }
            if !attached.isEmpty || loading > 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.small) {
                        ForEach(attached) { file in
                            AttachmentChip(file: file, busy: sending) { attached.removeAll { $0.id == file.id } }
                        }
                        // A photo still being read holds its place, turning, until it is ready.
                        ForEach(0..<loading, id: \.self) { _ in AttachmentChip.Reading() }
                    }
                }
                .scrollClipDisabled()
            }
        } add: {
            add
        } field: {
            words
        } send: {
            sendOrStop
        }
        // What is being sent stays as it was tapped.
        .disabled(sending)
    }

    /// The commands that match what is typed after a slash, while only that is typed.
    private var offered: [RemoteCommand] {
        guard draft.hasPrefix("/"), !draft.contains(where: \.isWhitespace) else { return [] }
        let typed = draft.dropFirst().lowercased()
        if typed.isEmpty { return commands }
        // Names that start with it first, then names that hold it.
        return commands.filter { $0.name.lowercased().hasPrefix(typed) }
            + commands.filter { !$0.name.lowercased().hasPrefix(typed) && $0.name.lowercased().contains(typed) }
    }

    /// With attachments: the add button left of them, and the words under both from the frame's left edge.
    /// Without: the add button, the words and the send button on one line.
    /// The words: the send button is beside them, in `ComposerBar`.
    /// The microphone ends the words' row, by their last line as the buttons are.
    private var words: some View {
        HStack(alignment: .bottom, spacing: 0) {
            PasteField(text: $draft, typing: $typing) { image in
                // A picture pasted from the keyboard goes with the message, as one from the library does.
                guard attached.count < RemoteGate.mostFiles, let file = Attachment(image: image) else { return }
                attached.append(file)
            }
            .frame(minHeight: 36)
            .overlay(alignment: .leading) {
                if draft.isEmpty { Text(voice.state == .idle ? "傳訊息" : "正在聽").foregroundStyle(.tertiary).allowsHitTesting(false) }
            }
            .frame(minHeight: ChatMetrics.send)
            HoldToTalk(voice: voice, draft: $draft, problem: $notSent)
        }
    }

    private var add: some View {
        Menu {
            Button("拍照", systemImage: "camera") { Task { await takePhoto() } }
            Button("照片", systemImage: "photo") { pickingPhotos = true }
            Button("檔案", systemImage: "folder") { pickingFiles = true }
        } label: {
            Image(systemName: "plus")
                .font(.body.weight(.semibold))
                .frame(width: ChatMetrics.sendLabel, height: ChatMetrics.sendLabel)
        }
        // A menu takes only the system's own button styles: the plain round glass, as written out in `roundButton`.
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .tint(.primary)
        // The whole 44-point circle takes a finger: the label inside it is 30, the system's glass the rest.
        .frame(width: ChatMetrics.send, height: ChatMetrics.send)
        .contentShape(.circle)
        .disabled(attached.count + loading >= RemoteGate.mostFiles)
        .accessibilityLabel("附加檔案")
    }

    @ViewBuilder private var sendOrStop: some View {
        if stoppable {
            round("stop.fill", "停止") { stop() }
                .disabled(stopping || failed)
        } else {
            round("arrow.up", "送出") { Task { await send() } }
            .disabled(sending || loading > 0 || voice.state != .idle || (attached.isEmpty && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        }
    }

    /// The composer's filled round button, as big as the add button (`ChatMetrics.send`), so a finger finds it.
    private func round(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: ChatMetrics.sendLabel, height: ChatMetrics.sendLabel)
        }
        .roundButton(filled: true)
        // The whole 44-point circle takes a finger: the label inside it is 30, the system's glass the rest.
        .frame(width: ChatMetrics.send, height: ChatMetrics.send)
        .contentShape(.circle)
        .accessibilityLabel(label)
    }

    /// Opens the camera. The simulator has none: the sample hands over a made-up photo.
    private func takePhoto() async {
        if RemoteAPI.sample {
            if let photo = UIImage(data: Sample.picture("4.9")) { await attach(taken: photo) }
        } else if await Camera.allowed(problem: { notSent = $0 }) {
            takingPhoto = true
        }
    }

    /// A photo just taken, made small enough to send, off the main thread.
    private func attach(taken photo: UIImage) async {
        loading += 1
        defer { loading -= 1 }
        guard let file = await Task.detached(operation: { Attachment(image: photo) }).value else { return notSent = "這張照片讀不到" }
        if attached.count < RemoteGate.mostFiles { attached.append(file) }
    }

    /// A photo from the library, made small enough to send, off the main thread.
    private func attach(photo item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let file = await Task.detached(operation: { UIImage(data: data).flatMap(Attachment.init(image:)) }).value
        else { return notSent = "這張照片讀不到" }
        if attached.count < RemoteGate.mostFiles { attached.append(file) }
    }

    /// A file from Files: a picture, a PDF or plain text, read off the main thread (up to 8 MB).
    private func attach(file url: URL) async {
        guard attached.count < RemoteGate.mostFiles else { return }
        guard let file = await Task.detached(operation: { Self.read(file: url) }).value else { return notSent = "這個檔案太大或讀不到" }
        if attached.count < RemoteGate.mostFiles { attached.append(file) }
    }

    /// The attachment a file becomes, or nil when it is too large, unreadable, or one the Mac would refuse.
    nonisolated static func read(file url: URL) -> Attachment? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max
        // A picture is made smaller before it goes; anything else goes as it is.
        let kind = UTType(filenameExtension: url.pathExtension)
        let picture = kind?.conforms(to: .image) == true
        guard size > 0, size <= (picture ? 64 * 1024 * 1024 : RemoteRequest.uploadLimit), let data = try? Data(contentsOf: url) else { return nil }
        let file: Attachment? = if picture {
            UIImage(data: data).flatMap { Attachment(image: $0) }
        } else if data.count <= RemoteRequest.uploadLimit, let type = RemoteGate.uploadType(ending: url.pathExtension)
                    ?? (kind?.conforms(to: .text) == true ? "text/plain" : nil) {
            Attachment(name: url.lastPathComponent, data: data, type: type)
        } else {
            nil
        }
        // Refused here, as the Mac would refuse it, so the message does not fail later.
        guard let file, RemoteGate.upload(type: file.type, body: file.data) != nil else { return nil }
        return file
    }

    /// Runs one of Claude Code's own commands, and opens the terminal when it answers with a picker.
    /// The conversation's name: the one just saved, else the host's.
    private var title: String { renamed ?? (live ?? session).name }

    private func run(_ command: String, thenTerminal: Bool) {
        Task {
            do {
                try await api.send(command, to: session.id)
                if thenTerminal { terminal = true }
                await load()
            } catch let error as RemoteAPI.Failure where error.waiting || error.partial != nil {
                // A dialog, or the command typed with no Return: the terminal shows it.
                terminal = true
            } catch {
                notSent = "沒送出，請再試一次"
                renamed = nil
            }
        }
    }

    /// The latest read, after the older messages already shown: those it also holds give way to it.
    /// Nil when the two do not meet, so that joining them would leave a gap.
    static func join(_ shown: [RemoteMessage], _ latest: [RemoteMessage]) -> [RemoteMessage]? {
        guard let first = latest.first else { return shown }
        guard let at = shown.firstIndex(where: { $0.id == first.id }) else { return nil }
        return Array(shown[..<at]) + latest
    }

    /// The messages before the earliest one shown, put above it without moving what is on screen.
    /// False when the read failed, to try again.
    @discardableResult
    /// Reads the latest again, whole, with a spinner under the last message while it runs.
    private func refresh(_ scroll: ScrollViewProxy) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.snappy) {
            refreshing = true
            // The spinner goes under the last message: shown, not left under the field.
            scroll.scrollTo(Self.end, anchor: .bottom)
        }
        Task {
            seen = nil
            await load()
            // Long enough to be seen: a read that answers at once would only flash.
            try? await Task.sleep(for: .milliseconds(800))
            withAnimation(.snappy) { refreshing = false }
        }
    }

    private func loadOlder() async -> Bool {
        guard !loadingOlder, var before = oldest, before > 0 else { return true }
        loadingOlder = true
        // From here the latest reads join onto what is shown, so none of it is replaced while this reads.
        pagedBack = true
        defer { loadingOlder = false }
        // A stretch of the transcript may hold nothing to show: keep reading back until something or the
        // beginning, 4 MB a page. `oldest` changes only as this returns: the spinner's task restarts when it
        // changes, and must not cancel this read halfway.
        for _ in 0..<64 {
            guard let page = try? await api.history(session.id, before: before) else {
                oldest = before
                return false
            }
            let known = Set(messages.map(\.id))
            let fresh = page.messages.filter { !known.contains($0.id) }
            let next = page.start ?? 0
            if !fresh.isEmpty {
                keep = messages.first?.id
                messages = fresh + messages
            }
            // A start that does not move back would ask for the same page again.
            guard fresh.isEmpty, next > 0, next < before else {
                oldest = next < before ? next : 0
                return true
            }
            before = next
        }
        oldest = before
        return true
    }

    /// The fingerprint of the last conversation read: the host answers 304 while it holds.
    @State private var seen: String?

    private func load() async {
        reads += 1
        let read = reads
        let wasDown = failed
        do {
            let fetched = try await api.latest(session.id, unless: seen)
            guard read == reads else { return }
            // Nothing changed since the last read: only a dialog on screen can still move.
            guard let (history, fingerprint) = fetched else {
                failed = false
                if live?.waiting ?? session.waiting {
                    let screen = try? await api.screen(session.id)
                    guard read == reads else { return }
                    show(screen?.waiting == true ? screen : nil)
                }
                return
            }
            let latest = history.messages
            // A page with nothing in it never takes the rows on screen away (issue #428): kilod holds the
            // conversation, so it is a read that went wrong. It is not remembered, so the next read asks again.
            if latest.isEmpty, !messages.isEmpty {
                failed = false
                return
            }
            seen = fingerprint
            if pagedBack, let joined = Self.join(messages, latest) {
                if joined != messages { arrive(joined) }
            } else if !loadingOlder {
                // Not scrolled back, or so much arrived that the older pages no longer meet the latest:
                // start over from the latest, and the person can scroll back again.
                if latest != messages { arrive(latest) }
                oldest = history.start
                pagedBack = false
            }
            if latest != cached { cached = latest; ChatCache.keep(history, for: draftKey) }
            // Taken by kilod, yet not found by its id after a while: it leaves the outbox, never stuck. kilod takes
            // an id once, so a retry could never bring it; the conversation shows the words under Claude Code's id.
            for one in Pending.overdue(pending, in: messages, now: Date().timeIntervalSince1970 * 1000) { drop(one.id) }
            if latest.isEmpty { loaded = true }
            if history.model != model { chosen = nil }
            model = history.model
            controls = history.controls ?? false
            live = history.session
            if renamed == history.session?.name { renamed = nil }
            context = history.context
            tasks = history.tasks ?? []
            failed = false
            // The host answers again after it could not: what did not go meanwhile goes now.
            if wasDown { resendFailed() }
            if !(history.session?.working ?? false) || history.session?.since != stoppedTurn { stopping = false }
            // A dialog is read from the pane only while the session waits on one, and the pane's
            // own answer decides: the session may have moved on between the 2 reads.
            var screen: RemotePane?
            if history.session?.waiting ?? session.waiting {
                screen = try? await api.screen(session.id)
                guard read == reads else { return }
            }
            show(screen?.waiting == true ? screen : nil)
        } catch {
            guard read == reads else { return }
            failed = true
            // Nothing is answered from a screen that can no longer be checked.
            show(nil)
        }
    }

    /// What was read takes the screen. In the zyx app, Kilo's first words after a doing bubble take that bubble's
    /// number in the same moment, so they are drawn as the same bubble, never as a new one beside it.
    private func arrive(_ now: [RemoteMessage]) {
        // A message the person sent that the conversation holds now: its pictures show as they did, with no fetch.
        // Held by its own id now: it leaves the screen and the outbox, whatever state it was in.
        let gone = pending.filter { one in !Pending.waiting(pending, in: now).contains(one) }
        for one in gone {
            for (index, row) in one.held(in: now).enumerated() { Picture.move("\(one.id).p\(index)", to: row) }
            Unsent.drop(one.id, for: draftKey)
            failedSends[one.id] = nil
        }
        pending.removeAll { gone.contains($0) }
        if bubbles, !messages.isEmpty {
            let seen = Set(messages.map(\.id))
            let fresh = now.filter { $0.role == .assistant && !seen.contains($0.id) }.map(\.id)
            let reacted = Dictionary(messages.map { ($0.id, $0.reaction) }, uniquingKeysWith: { a, _ in a })
            let newReaction = now.contains { $0.reaction != nil && reacted[$0.id].map { $0 == nil } == true }
            if !fresh.isEmpty || newReaction {
                for (i, id) in fresh.enumerated() { popping[id] = i }
                pops += 1
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    for id in fresh { popping[id] = nil }
                }
            }
        }
        defer { messages = now }
        guard bubbles, !messages.isEmpty, let turn = now.lastIndex(where: { $0.role == .user }) else { return }
        let seen = Set(messages.map(\.id))
        // The turn was already under way when last read, so its bubble was on screen.
        guard seen.contains(now[turn].id),
              let words = now[turn...].first(where: { $0.role == .assistant && $0.image != true && !seen.contains($0.id) })
        else { return }
        grown[words.id] = bubble
        bubble += 1
    }

    /// A tap on a photo opens it full screen, with a close button always on it. The system's preview hid its own
    /// close button as soon as the photo came, and a pull down did not close it: the owner was left stuck.
    private func open(_ image: UIImage) {
        zoomed = Zoomed(image: image)
    }

    /// Shows the dialog of this pane, or none; with no dialog, the note to press again goes too.
    private func show(_ latest: RemotePane?) {
        if latest?.mark != pane?.mark { withAnimation(.snappy) { pane = latest } }
        if latest == nil { stale = false }
    }

    /// Picks a choice of the dialog, ticks a box, or moves past a question, only at the screen the person saw.
    private func press(_ key: RemoteKey, at seen: RemotePane) {
        guard !answering, seen.waiting, !failed else { return }
        answering = true
        Task {
            do {
                try await finishing { try await api.press(key, seen: seen.mark, in: session.id) }
                stale = false
            } catch let error as RemoteAPI.Failure where error.waiting {
                // The screen moved on: show the new one, and let the person pick again.
                stale = true
            } catch {
                notSent = "沒送出，請再試一次"
            }
            await load()
            answering = false
        }
    }

    /// Runs an answer to the end even when the phone locks right after the tap: iOS suspends an app in the
    /// background, and a send it froze went out only when the app was opened again, hours later, with Kilo waiting
    /// all that time. The time iOS lends is enough for the retries of a send that cannot reach kilod at once.
    private func finishing(_ send: () async throws -> Void) async throws {
        let lent = Lent()
        // Given back when iOS wants it, or it ends the app: the send then fails, and the person sees it.
        lent.id = UIApplication.shared.beginBackgroundTask(withName: "answer") { lent.end() }
        defer { lent.end() }
        try await send()
    }

    /// Background time borrowed from iOS, given back once.
    @MainActor private final class Lent {
        var id = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }

    /// Answers the form, one answer per question, at the screen the person saw.
    private func answer(_ answers: [String], at seen: RemotePane) {
        guard !answering, seen.waiting, !failed else { return }
        answering = true
        Task {
            do {
                try await finishing { try await api.answer(answers, seen: seen.mark, in: session.id) }
                stale = false
            } catch let error as RemoteAPI.Failure where error.waiting {
                stale = true
            } catch {
                notSent = "沒送出，請再試一次"
            }
            await load()
            answering = false
        }
    }

    /// Moves the list's arrow to the item, one key at a time, each at the screen it was pressed on, then picks it.
    private func pick(_ index: Int, in picker: RemotePicker, at seen: RemotePane) {
        guard !answering, seen.waiting, !failed else { return }
        answering = true
        Task {
            following = []
            do {
                following = Set(try await api.sessions().map(\.id))
                var current = seen
                for key in picker.keys(to: index) {
                    try await api.press(key, seen: current.mark, in: session.id)
                    if key != .enter { current = try await api.screen(session.id) }
                }
                stale = false
            } catch let error as RemoteAPI.Failure where error.waiting {
                stale = true
            } catch {
                // The pane may have moved to the picked conversation before the press was answered.
            }
            // A resumed conversation takes the pane under its own id: follow it there. The pane leaves the list
            // before its session file names the new conversation, so a few reads may still show the old one.
            let before = following
            for _ in 0..<10 where !before.isEmpty {
                try? await Task.sleep(for: .seconds(1))
                guard let now = try? await api.sessions() else { continue }
                if let fresh = now.first(where: { !before.contains($0.id) }), !now.contains(where: { $0.id == session.id }) {
                    answering = false
                    moved(fresh)
                    return
                }
            }
            await load()
            answering = false
        }
    }

    /// Stops what Claude is doing, as Esc does in the terminal. Once: a second Escape
    /// would open Claude Code's rewind menu.
    private func stop() {
        guard !stopping else { return }
        stopping = true
        stoppedTurn = (live ?? session).since
        Task {
            do {
                try await api.press(.escape, seen: pane?.mark ?? "", in: session.id)
            } catch let error as RemoteAPI.Failure where error.waiting {
                // The terminal was scrolled back, or a dialog came up: nothing was stopped.
                stopping = false
                notSent = "沒停下：終端機正在捲動或有對話框，請再按一次"
            } catch {
                stopping = false
                notSent = "沒停下，請再試一次"
            }
            await load()
            // Claude may not stop at once: Stop can be pressed again after a moment.
            try? await Task.sleep(for: .seconds(5))
            stopping = false
        }
    }

    /// While Claude works and nothing is typed, the send button stops it instead.
    private var stoppable: Bool {
        (live ?? session).working && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attached.isEmpty
    }

    /// Puts the keyboard away, whichever field holds it.
    private static func endTyping() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func send() async {
        // The keyboard leaves first: the field hands back what it shows as it lets go, which would undo the clearing.
        Self.endTyping()
        let typed = draft
        let going = attached
        let quote = replying
        // Only what was there at the tap goes, and only that is cleared.
        draft = ""
        attached.removeAll { file in going.contains { $0.id == file.id } }
        withAnimation(.snappy) { replying = nil }
        await send(typed, files: going, quote: quote)
    }

    /// Starts a reply to a message: its quote shows above the field, and the keyboard comes up.
    private func reply(to message: RemoteMessage) {
        guard let quote = Quoting.quote(message.text, fromKilo: message.role == .assistant, picture: message.image == true)
        else { return }
        withAnimation(.snappy) { replying = quote }
        typing = true
    }

    /// Goes to the message a quote names, the latest one before the reply that carries it, and flashes it. Older
    /// messages are read first while it is not among those read; a message the conversation no longer holds (a
    /// compaction, a cleared conversation) is not found, and nothing moves.
    private func go(to quote: Quote, from id: String, _ scroll: ScrollViewProxy) async {
        func found() -> String? {
            let end = messages.firstIndex { $0.id == id } ?? messages.endIndex
            return messages[..<end].last { message in
                let shown = message.role == .assistant ? Self.uncarded(message) : message
                return Quoting.names(quote, text: shown.text, fromKilo: message.role == .assistant, picture: message.image == true)
            }?.id
        }
        var target = found()
        for _ in 0..<20 where target == nil && (oldest ?? 0) > 0 {
            guard await loadOlder() else { break }
            target = found()
        }
        guard let target else { return }
        // The row that shows it: a message's own, or the one it grew into.
        let row = shown.first { $0.holds(target) }?.id ?? target
        // A jump the person asked for leaves the end, as their own scroll does: what arrives next must not pull
        // the conversation back down.
        untouched = false
        atEnd = false
        withAnimation(.snappy) { scroll.scrollTo(row, anchor: .center) }
        withAnimation(.snappy) { flashed = target }
        try? await Task.sleep(for: .seconds(1.2))
        withAnimation(.snappy) { if flashed == target { flashed = nil } }
    }

    /// Sends words and files: shown at once as the person's bubble, before kilod has answered.
    /// `id` is the message's own, kept by a retry: kilod takes a message once however often it arrives.
    private func send(_ typed: String, files going: [Attachment], id: String? = nil, quote: Quote? = nil) async {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !going.isEmpty else { return }
        // A picker the host answers opens as its page: typed into Claude Code's terminal, it waits on a screen the
        // chat does not show.
        if going.isEmpty, controls, let typedPage = ControlPage.typed(text) {
            Self.endTyping()
            page = typedPage
            return
        }
        // The words are on their way: the keyboard leaves, and the answer has the whole screen.
        Self.endTyping()
        sent += 1
        sending = true
        defer { sending = false }
        // A failure puts a retry on the bubble rather than the words back in the field.
        // Pictures show as bubbles of their own, as the conversation will show them; other files go as a path.
        let photos = going.filter { $0.type.hasPrefix("image/") }.compactMap { UIImage(data: $0.data) }
        // A retry keeps the id and the time it was first sent, so it stays where it was sent.
        let first = id.flatMap { id in pending.first { $0.id == id }?.at }
        var one = id.map { Pending(id: $0, text: text, pictures: photos.count, at: first) } ?? Pending(text: text, pictures: photos.count)
        // A quote needs words to sit above, and a command goes as typed (`Quote.wrap`).
        one.quote = Quote.wrap(text, quote) == text ? nil : quote
        // Kept until the conversation holds it, so closing the app mid-send loses nothing: it comes back with a
        // retry, which carries the same id.
        if going.isEmpty { Unsent.keep(one.id, text: Quote.wrap(typed, one.quote), at: one.at, for: draftKey) }
        for (index, photo) in photos.enumerated() { Picture.keep(photo, as: "\(one.id).p\(index)") }
        withAnimation(.snappy) { pending.removeAll { $0.id == one.id }; pending.append(one) }
        do {
            var names: [String] = []
            for file in going {
                names.append(try await api.upload(file.data, type: file.type, to: session.id))
            }
            try await api.send(text, files: names, id: one.id, quote: one.quote, to: session.id)
            mark(one, .sent)
            await load()
        } catch let error as RemoteAPI.Failure where error.waiting {
            // The session waits on a dialog: nothing went, so the words go back to the field, and the terminal is
            // where the dialog is answered.
            giveBack(one, typed: typed, files: going)
            if replying == nil { replying = one.quote }
            terminal = true
        } catch let error as RemoteAPI.Failure where error.partial != nil {
            // Part of it is in the session's input already: only the rest comes back, so a retry does not type it
            // twice, and the terminal shows where it can be finished or cleared.
            let partial = error.partial!
            giveBack(one, typed: partial.words ? "" : typed, files: Array(going.dropFirst(partial.files)))
            terminal = true
        } catch {
            // The bubble stays, marked: a tap sends it again.
            mark(one, .failed)
            failedSends[one.id] = (typed, going, one.quote)
            if going.isEmpty { Unsent.keep(one.id, text: Quote.wrap(typed, one.quote), at: one.at, for: draftKey) }
        }
    }

    /// What a failed send keeps to send again, by its pending id.
    @State private var failedSends: [String: (text: String, files: [Attachment], quote: Quote?)] = [:]

    private func mark(_ one: Pending, _ state: Pending.State) {
        guard let index = pending.firstIndex(where: { $0.id == one.id }) else { return }
        withAnimation(.snappy) { pending[index].state = state }
    }

    /// Takes a message that did not go off the screen and puts it back in the field.
    private func giveBack(_ one: Pending, typed: String, files: [Attachment]) {
        Unsent.drop(one.id, for: draftKey)
        withAnimation(.snappy) { pending.removeAll { $0.id == one.id } }
        if draft.isEmpty { draft = typed }
        attached.insert(contentsOf: files.filter { file in !attached.contains { $0.id == file.id } }, at: 0)
    }

    /// Sends a failed message again, as it was.
    private func retry(_ id: String) {
        guard let (text, files, quote) = failedSends.removeValue(forKey: id) else { return }
        Unsent.drop(id, for: draftKey)
        Task { await send(text, files: files, id: id, quote: quote) }
    }

    /// Sends every message that did not go again, in the order they were written.
    private func resendFailed() {
        for one in pending where one.state == .failed { retry(one.id) }
    }

    /// Drops a failed message.
    private func drop(_ id: String) {
        failedSends[id] = nil
        Unsent.drop(id, for: draftKey)
        withAnimation(.snappy) { pending.removeAll { $0.id == id } }
    }
}

/// How far the conversation reaches and whether its end is on screen, read together so that a change in one is
/// judged by what the other was before it.
private struct Reach: Equatable {
    var height: CGFloat
    var atEnd: Bool
    /// Points pushed past the end, while the conversation bounces.
    var past: CGFloat = 0
}

/// One message: the person's words in a bubble, Claude's as plain text (in a bubble of its own on the left when
/// `bubbles` is set), a picture as itself.
private struct MessageRow: View {
    let message: RemoteMessage
    let session: String
    var bubbles = false
    /// A doing bubble: words for what Kilo is at, from `Musing`, with dots that come one by one.
    var doing: (Musing, hurried: Bool)? = nil
    /// Its place in a run of bubbles from one side, which shapes its corners.
    var run: ChatRun = .alone
    /// Just arrived, as the `pop`-th of what came at once: it pops in, a little after the ones before it.
    var pop: Int? = nil
    /// A tap on a quote landed here: outlined in the accent color for a moment.
    var flash = false
    /// Starts a reply to this message: Reply in the long press's menu, and a swipe to the right. Nil where there is
    /// nothing to answer (a doing bubble, a mark).
    var reply: (() -> Void)? = nil
    /// Goes to the message this one's quote names.
    var go: (Quote) -> Void = { _ in }
    let zoom: (UIImage) -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var popped = false

    /// The person's words, each mark for a picture read as "圖片2" in the accent color (`markedWords`, shared with
    /// the Mac).
    private func marked(_ words: String) -> Text {
        markedWords(words) { Text(MarkdownText.inline($0)) }
    }

    /// The person's words a paragraph at a time, apart as Kilo's blocks are (`ChatParagraphs`).
    private var paragraphs: some View {
        ChatParagraphs(message.text, gap: ChatMetrics.blockGap(size: UIFont.preferredFont(forTextStyle: .body).pointSize,
                                                               lineSpacing: Self.lineSpacing)) {
            marked($0).lineSpacing(Self.lineSpacing)
        }
    }

    /// The room between 2 lines of the person's words.
    private static let lineSpacing: CGFloat = 6

    var body: some View {
        bubble
            // A new bubble grows from its corner on Kilo's side; with Reduce Motion it only fades in.
            .scaleEffect(pop == nil || popped || still ? 1 : 0.85, anchor: .bottomLeading)
            .opacity(pop == nil || popped ? 1 : 0)
            .onAppear {
                guard let pop, !popped else { return }
                withAnimation(.spring(duration: 0.35, bounce: 0.3).delay(Double(pop) * 0.08)) { popped = true }
            }
    }

    @ViewBuilder private var bubble: some View {
        if message.image == true, bubbles {
            // A photo is a bubble itself: its size follows the photo, filled edge to edge and cut by the bubble's
            // corners, the person's on the right, Kilo's on the left, in the run of the words sent with it, so they
            // read as one message (`PhotoBubble`, the same on the Mac).
            let side: ChatSide = message.role == .user ? .person : .claude
            Picture(row: message.id, session: session, link: message.text.isEmpty ? nil : message.text,
                    bubble: ChatBubble<EmptyView>.shape(side, run: run), zoom: zoom)
                .overlay { if flash { ChatBubble<EmptyView>.shape(side, run: run).strokeBorder(Color.accentColor, lineWidth: 2) } }
                .contentShape(.contextMenuPreview, ChatBubble<EmptyView>.shape(side, run: run))
                .contextMenu { if let reply { Button("回覆", systemImage: "arrowshape.turn.up.left", action: reply) } }
                .replySwipe(reply)
                .chatSide(side)
        } else if message.image == true {
            Picture(row: message.id, session: session, link: message.text.isEmpty ? nil : message.text, zoom: zoom)
                .frame(maxWidth: .infinity, alignment: .center)
        } else if message.role == .user {
            // The bubble the Mac draws too (`ChatBubble`): the person's side is a light blue wash.
            // The message it answers, above it, as the portal's chat shows it: a tap goes there.
            VStack(alignment: .trailing, spacing: Space.tight) {
                if let quote = message.quote {
                    QuoteLine(quote, words: .phone) { go(quote) }
                }
                ChatBubble(.person, run: run, hit: flash) { paragraphs }
                    .contentShape(.contextMenuPreview, ChatBubble<EmptyView>.shape(.person, run: run))
                    .contextMenu { menu }
                    .replySwipe(reply)
                    .chatReaction(message.reaction)
            }
                .chatSide(.person)
                .sheet(isPresented: $selecting) { SelectSheet(text: message.text) }
        } else if message.role == .note {
            // A mark in the conversation, not words: a line across with what happened on it.
            HStack(spacing: Space.medium) {
                VStack { Divider() }
                Text(Self.mark(message.text))
                    .font(.footnote).foregroundStyle(.secondary).fixedSize()
                VStack { Divider() }
            }
        } else if bubbles, doing == nil, let blocks = Reply.blocks(message.text) {
            // Words with cards in them: each run of words a bubble as below, each card as wide as the conversation.
            RichReply(blocks: blocks) { words in
                ChatBubble(.claude, hit: flash) { MarkdownText(text: words, fits: true) }
                    .contentShape(.contextMenuPreview, ChatBubble<EmptyView>.shape(.claude))
                    .contextMenu { menu }
                    .chatSide(.claude)
            }
            // A card offers Reply too; its words keep their own menu.
            .contextMenu { if let reply { Button("回覆", systemImage: "arrowshape.turn.up.left", action: reply) } }
            .replySwipe(reply)
            .sheet(isPresented: $selecting) { SelectSheet(text: message.text) }
            .animation(still ? nil : .snappy, value: message.text)
        } else if bubbles {
            // The same bubble as the person's, on the other side: as wide as its words, like theirs. A doing
            // bubble changes its words in place, and becomes Kilo's words in place.
            ChatBubble(.claude, run: run, hit: flash) {
                if let (musing, hurried) = doing {
                    MusingText(musing: musing, hurried: hurried)
                } else {
                    MarkdownText(text: message.text, fits: true)
                }
            }
            .contentShape(.contextMenuPreview, ChatBubble<EmptyView>.shape(.claude, run: run))
            .contextMenu { menu }
            .replySwipe(reply)
            .chatSide(.claude)
            .sheet(isPresented: $selecting) { SelectSheet(text: message.text) }
            .animation(still ? nil : .snappy, value: message.text)
            .animation(still ? nil : .snappy, value: doing == nil)
        } else if let blocks = Reply.blocks(message.text) {
            RichReply(blocks: blocks) { MarkdownText(text: $0) }
                .contentShape(.contextMenuPreview, .rect(cornerRadius: Corner.inner))
                .contextMenu { menu }
                .sheet(isPresented: $selecting) { SelectSheet(text: message.text) }
        } else {
            MarkdownText(text: message.text)
                .contentShape(.contextMenuPreview, .rect(cornerRadius: Corner.inner))
                .contextMenu { menu }
                .sheet(isPresented: $selecting) { SelectSheet(text: message.text) }
        }
    }

    @State private var selecting = false

    /// The words on a mark: a stopped turn, a compacted conversation, or the account it went on under.
    static func mark(_ note: String) -> String {
        if note == "interrupted" { return "已中斷" }
        if note == "account" { return "換了帳號" }
        if note.hasPrefix("account:") { return "換到 " + note.dropFirst("account:".count) }
        return "已壓縮對話"
    }

    /// A long press: answer the message, copy the whole of it, or open it to select a part.
    @ViewBuilder private var menu: some View {
        if let reply { Button("回覆", systemImage: "arrowshape.turn.up.left", action: reply) }
        Button("拷貝", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
        Button("選取文字", systemImage: "selection.pin.in.out") { selecting = true }
    }
}

/// A message on its own, where any part of it can be selected and copied, as in Messages' "Select".
private struct SelectSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SelectableText(text: text)
                .padding(.horizontal, Space.edge)
                .navigationTitle("選取文字")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成", systemImage: "checkmark") { dismiss() } }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Read-only text with the system's own selection handles.
private struct SelectableText: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 12, left: 0, bottom: 24, right: 0)
        view.textContainer.lineFragmentPadding = 0
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
    }
}

/// Claude at work: three dots that breathe, and how long it has been.
private struct Thinking: View {
    /// When the session started working, in milliseconds since 1970.
    let since: Double

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.4)) { moment in
            let seconds = max(0, Int(moment.date.timeIntervalSince1970 - since / 1000))
            HStack(spacing: Space.medium) {
                Dots()
                Text(since > 0 ? "\(Self.spent(seconds))，思考中…" : "思考中…")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 28)
            .accessibilityElement(children: .combine)
        }
    }

    static func spent(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds) 秒" : "\(seconds / 60) 分 \(seconds % 60) 秒"
    }
}

/// Three dots that breathe: Claude at work.
private struct Dots: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.4)) { moment in
            let beat = Int(moment.date.timeIntervalSince1970 / 0.4) % 3
            HStack(spacing: Space.tight) {
                ForEach(0..<3, id: \.self) { dot in
                    Circle().fill(Self.ink).frame(width: 5, height: 5)
                        .opacity(dot == beat ? 1 : 0.3)
                        .animation(.easeInOut(duration: 0.4), value: beat)
                }
            }
        }
    }

    private static let ink = Color(red: 0.89, green: 0.45, blue: 0.36)
}

/// The tools Claude used in a row: one quiet line that opens to name each.
private struct ToolsRow: View {
    let tools: [RemoteMessage]
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.small) {
            Button {
                withAnimation(.snappy) { open.toggle() }
            } label: {
                HStack(spacing: Space.small) {
                    Image(systemName: "list.bullet")
                    Text(tools.count == 1 ? tools[0].text : "執行了 \(tools.count) 個指令").lineLimit(1)
                    if tools.count > 1 {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(minHeight: 28)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(tools.count == 1)
            if open {
                ForEach(tools) { tool in
                    Text(tool.text)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.leading, Space.section + Space.tight)
                }
            }
        }
    }
}

#Preview {
    NavigationStack { ChatScreen(session: Sample.sessions[1], api: RemoteAPI(machine: RemoteMachine(name: "kilo", host: "", token: ""))) }
}

/// What comes before a row in the zyx app: a small gap, a wide one, or a line with the time.
private struct Gap: View {
    let before: ChatTime.Before

    var body: some View {
        switch before {
        case .first:
            EmptyView()
        case .close:
            Color.clear.frame(height: Space.tight)
        case .apart:
            Color.clear.frame(height: Space.section)
        case .time(let at):
            Text(ChatTime.label(at))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, Space.section)
                .padding(.bottom, Space.small)
        }
    }
}
