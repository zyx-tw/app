import Foundation
import SwiftUI
import ZyxKit

/// Claude Code's plugins on the session's machine, through its `claude plugin` command: what is installed,
/// what the marketplaces offer, and the marketplaces themselves. What changes here loads in the next new tab.
/// A glass panel over the conversation, in the window's own controls: capsules, gray cards, the terminal's font.
@available(macOS 26, *)
struct PluginPanel: View {
    let host: String
    @State var page: Page
    let close: () -> Void
    @State private var installed: [Installed] = []
    @State private var available: [Available] = []
    @State private var markets: [Market] = []
    @State private var search = ""
    @State private var newMarket = ""
    @State private var busy: String?
    @State private var message: String?
    @State private var loading = true

    enum Page: String, CaseIterable { case installed = "Installed", discover = "Discover", marketplaces = "Marketplaces" }

    struct Installed: Identifiable { let id: String; let version: String; let enabled: Bool }
    struct Available: Identifiable { let id: String; let name: String; let description: String; let market: String; let version: String }
    struct Market: Identifiable { let id: String; let source: String }

    private let card = Color(nsColor: .systemGray).opacity(0.22)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            pages
            switch page {
            case .installed: installedList
            case .discover: discoverList
            case .marketplaces: marketList
            }
            if let message {
                Text(message).foregroundStyle(.secondary).lineLimit(2).padding(.horizontal, inset - edge)
                    .transition(.opacity)
            }
        }
        .padding(edge)
        .disabled(busy != nil)
        .animation(.snappy(duration: 0.2), value: page)
        .animation(.snappy(duration: 0.2), value: message)
        .task { await load() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Plugins").fontWeight(.bold)
            Text(host).foregroundStyle(.secondary)
            Spacer()
            if loading || busy != nil { ProgressView().controlSize(.small) }
            Button(action: close) {
                Image(systemName: "xmark").frame(width: knob, height: knob).contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .keyboardShortcut(.cancelAction)
            .help("Close (Esc)")
        }
        .padding(.leading, inset - edge)
    }

    /// The three pages as capsules, like the tabs: the open one lit.
    private var pages: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(Page.allCases, id: \.self) { item in
                    Button { page = item } label: {
                        Text(item.rawValue).fontWeight(page == item ? .semibold : .regular)
                            .frame(maxWidth: .infinity).frame(height: knob).contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(page == item ? .regular.tint(.white.opacity(0.08)).interactive() : .regular.interactive(),
                                 in: .capsule)
                    .opacity(page == item ? 1 : 0.7)
                }
            }
        }
    }

    /// A field in a glass capsule, as tall as the buttons beside it.
    private func field(_ prompt: String, text: Binding<String>, submit: @escaping () -> Void = {}) -> some View {
        TextField(prompt, text: text)
            .textFieldStyle(.plain)
            .onSubmit(submit)
            .padding(.horizontal, inset - edge)
            .frame(height: knob)
            .glassEffect(.regular, in: .capsule)
    }

    /// One action as a glass capsule, the same as Allow and Deny.
    private func pill(_ title: String, bold: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).fontWeight(bold ? .semibold : .regular)
                .padding(.horizontal, 12).frame(height: knob).contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    /// On or off, with the tab's status dot.
    private func state(_ on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle().fill(on ? Color.green : .secondary).frame(width: 6, height: 6)
                Text(on ? "On" : "Off").frame(width: 3 * Mono.cell.width, alignment: .leading)
            }
            .padding(.horizontal, 12).frame(height: knob).contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .help(on ? "Turn off" : "Turn on")
    }

    /// A plugin or a marketplace on a gray card, its actions on the right.
    private func row<Actions: View>(_ title: String, _ detail: String, note: String = "",
                                    @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(title).fontWeight(.semibold).lineLimit(1)
                    Text(detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if !note.isEmpty { Text(note).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 8)
            actions()
        }
        .padding(.leading, inset - edge)
        .padding(.trailing, gap)
        .padding(.vertical, gap)
        .frame(minHeight: bar)
        .background(card, in: .rect(cornerRadius: bar / 2))
    }

    private func list<Item: Identifiable, Row: View>(_ items: [Item], empty: String,
                                                    @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        ScrollView {
            LazyVStack(spacing: 8) { ForEach(items) { row($0) } }
            if items.isEmpty && !loading {
                Text(empty).foregroundStyle(.secondary).padding(.top, 24)
            }
        }
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity)
    }

    private var installedList: some View {
        let about = Dictionary(available.map { ($0.id, $0.description) }, uniquingKeysWith: { a, _ in a })
        return list(installed, empty: "No plugins installed.") { plugin in
            let parts = plugin.id.split(separator: "@", maxSplits: 1).map(String.init)
            row(parts[0], [parts.count > 1 ? parts[1] : "", plugin.version == "unknown" ? "" : plugin.version]
                    .filter { !$0.isEmpty }.joined(separator: " "),
                note: about[plugin.id] ?? "") {
                state(plugin.enabled) {
                    change(plugin.enabled ? "Turning off \(parts[0])" : "Turning on \(parts[0])",
                           [plugin.enabled ? "disable" : "enable", plugin.id])
                }
                pill("Uninstall") { change("Uninstalling \(parts[0])", ["uninstall", plugin.id]) }
            }
        }
    }

    private var discoverList: some View {
        let ids = Set(installed.map(\.id))
        let query = search.lowercased()
        let found = available.filter {
            query.isEmpty || $0.name.lowercased().contains(query) || $0.description.lowercased().contains(query)
        }
        return VStack(spacing: 8) {
            field("Search \(available.count) plugins", text: $search)
            list(Array(found.prefix(200)), empty: "Nothing matches.") { plugin in
                row(plugin.name, plugin.market, note: plugin.description) {
                    if ids.contains(plugin.id) {
                        Text("Installed").foregroundStyle(.secondary).padding(.horizontal, 12)
                    } else {
                        pill("Install", bold: true) { change("Installing \(plugin.name)", ["install", plugin.id]) }
                    }
                }
            }
        }
    }

    private var marketList: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                field("owner/repo, URL or path", text: $newMarket, submit: addMarket)
                pill("Add", bold: true, action: addMarket)
            }
            list(markets, empty: "No marketplaces.") { market in
                row(market.id, market.source) {
                    pill("Update") { change("Updating \(market.id)", ["marketplace", "update", market.id]) }
                    pill("Remove") { change("Removing \(market.id)", ["marketplace", "remove", market.id]) }
                }
            }
        }
    }

    private func addMarket() {
        let source = newMarket.trimmingCharacters(in: .whitespaces)
        guard !source.isEmpty else { return }
        newMarket = ""
        change("Adding \(source)", ["marketplace", "add", source])
    }

    private func change(_ doing: String, _ args: [String]) {
        busy = doing
        message = doing + "…"
        Task {
            let (ok, output) = await Self.claude(host: host, ["plugin"] + args)
            let last = output.split(separator: "\n").last.map(String.init) ?? ""
            message = ok ? "\(doing): done. A new tab loads it." : "\(doing) failed: \(last)"
            busy = nil
            await load()
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        async let list = Self.claude(host: host, ["plugin", "list", "--json", "--available"])
        async let marketList = Self.claude(host: host, ["plugin", "marketplace", "list", "--json"])
        let (plugins, marketsOut) = await (list, marketList)
        if let json = try? JSONDecoder().decode(JSON.self, from: Data(plugins.1.utf8)) {
            installed = (json["installed"]?.array ?? []).compactMap {
                guard let id = $0["id"]?.string else { return nil }
                return Installed(id: id, version: $0["version"]?.string ?? "", enabled: $0["enabled"]?.bool ?? false)
            }
            available = (json["available"]?.array ?? []).compactMap {
                guard let id = $0["pluginId"]?.string else { return nil }
                return Available(id: id, name: $0["name"]?.string ?? id, description: $0["description"]?.string ?? "",
                                 market: $0["marketplaceName"]?.string ?? "", version: $0["version"]?.string ?? "")
            }
        } else if message == nil {
            message = "Could not read the plugin list from \(host)."
        }
        if let json = try? JSONDecoder().decode(JSON.self, from: Data(marketsOut.1.utf8)) {
            markets = (json.array ?? []).compactMap {
                guard let name = $0["name"]?.string else { return nil }
                return Market(id: name, source: $0["repo"]?.string ?? $0["url"]?.string ?? $0["path"]?.string ?? "")
            }
        }
    }

    /// Runs `claude` with these arguments on the host, each one quoted for its shell.
    static func claude(host: String, _ args: [String]) async -> (Bool, String) {
        let quoted = args.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        let process = Process()
        if host == "local" {
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", "claude \(quoted)"]
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = ["-T", host, "claude \(quoted)"]
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        // The output is read while the command runs: a long list would fill the pipe and stall it otherwise.
        return await withCheckedContinuation { done in
            DispatchQueue.global().async {
                do { try process.run() } catch { done.resume(returning: (false, error.localizedDescription)); return }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                done.resume(returning: (process.terminationStatus == 0, String(decoding: data, as: UTF8.self)))
            }
        }
    }
}
