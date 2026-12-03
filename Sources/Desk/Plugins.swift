import Foundation
import SwiftUI
import ZyxKit

/// Claude Code's plugins on the session's machine, through its `claude plugin` command: what is installed,
/// what the marketplaces offer, and the marketplaces themselves. What changes here loads in the next new tab.
/// A glass panel over the conversation, in the window's own controls: capsules, gray cards, the terminal's font.
@available(macOS 26, *)
struct PluginPanel: View {
    let session: Session
    @State var page: Page
    private var host: String { session.host }
    let close: () -> Void
    @State private var installed: [Installed] = []
    @State private var available: [Available] = []
    @State private var markets: [Market] = []
    @Environment(\.panelQuery) private var search
    @Environment(PanelKeys.self) private var keys: PanelKeys?
    @State private var newMarket = ""
    @State private var busy: String?
    @State private var message: String?
    @State private var loading = true

    enum Page: String, CaseIterable { case installed = "Installed", discover = "Discover", marketplaces = "Marketplaces" }

    struct Installed: Identifiable { let id: String; let version: String; let enabled: Bool }
    struct Available: Identifiable { let id: String; let name: String; let description: String; let market: String; let version: String }
    struct Market: Identifiable { let id: String; let source: String }

    var body: some View {
        Sheet(title: "Plugins", detail: host, busy: loading || busy != nil, close: close) {
            // Tab turns the page.
            let _ = keys?.tab = { [$page] in
                let all = Page.allCases
                $page.wrappedValue = all[((all.firstIndex(of: $page.wrappedValue) ?? 0) + 1) % all.count]
            }
            Pages(pages: Page.allCases.map { ($0, $0.rawValue) }, page: $page)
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
        .disabled(busy != nil)
        .animation(.snappy(duration: 0.2), value: page)
        .animation(.snappy(duration: 0.2), value: message)
        .task { await load() }
    }

    private var installedList: some View {
        let about = Dictionary(available.map { ($0.id, $0.description) }, uniquingKeysWith: { a, _ in a })
        let query = search.lowercased()
        let found = installed.filter { query.isEmpty || $0.id.lowercased().contains(query) }
        return Cards(empty: "No plugins installed.", isEmpty: found.isEmpty && !loading) {
            ForEach(Array(found.enumerated()), id: \.element.id) { i, plugin in
                let parts = plugin.id.split(separator: "@", maxSplits: 1).map(String.init)
                let name = parts[0]
                Card(title: name,
                     detail: [parts.count > 1 ? parts[1] : "", plugin.version == "unknown" ? "" : plugin.version]
                        .filter { !$0.isEmpty }.joined(separator: " "),
                     note: about[plugin.id] ?? "") {
                    Switch(on: plugin.enabled) { turn(plugin, name, on: !plugin.enabled) }
                    Pill("Uninstall") { change("Uninstalling \(name)", ["uninstall", plugin.id]) }
                }
                // Return turns it on or off; ← turns off, → turns on.
                .pick(plugin.id, i, enter: { turn(plugin, name, on: !plugin.enabled) },
                      left: { if plugin.enabled { turn(plugin, name, on: false) } },
                      right: { if !plugin.enabled { turn(plugin, name, on: true) } })
            }
        }
    }

    private var discoverList: some View {
        let ids = Set(installed.map(\.id))
        let query = search.lowercased()
        let found = available.filter {
            query.isEmpty || $0.name.lowercased().contains(query) || $0.description.lowercased().contains(query)
        }
        return Cards(empty: "Nothing matches.", isEmpty: found.isEmpty && !loading) {
            ForEach(Array(found.prefix(200).enumerated()), id: \.element.id) { i, plugin in
                let install = { change("Installing \(plugin.name)", ["install", plugin.id]) }
                Card(title: plugin.name, detail: plugin.market, note: plugin.description) {
                    if ids.contains(plugin.id) {
                        Text("Installed").foregroundStyle(.secondary).padding(.horizontal, 12)
                    } else {
                        Pill("Install", bold: true, action: install)
                    }
                }
                .pick(plugin.id, i, enter: ids.contains(plugin.id) ? nil : install)
            }
        }
    }

    private var marketList: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Field(prompt: "owner/repo, URL or path", text: $newMarket, submit: addMarket)
                Pill("Add", bold: true, action: addMarket)
            }
            Cards(empty: "No marketplaces.", isEmpty: markets.isEmpty && !loading) {
                ForEach(Array(markets.enumerated()), id: \.element.id) { i, market in
                    let update = { change("Updating \(market.id)", ["marketplace", "update", market.id]) }
                    Card(title: market.id, detail: market.source) {
                        Pill("Update", action: update)
                        Pill("Remove") { change("Removing \(market.id)", ["marketplace", "remove", market.id]) }
                    }
                    .pick(market.id, i, enter: update)
                }
            }
        }
    }

    private func turn(_ plugin: Installed, _ name: String, on: Bool) {
        change(on ? "Turning on \(name)" : "Turning off \(name)", [on ? "enable" : "disable", plugin.id])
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
            let (ok, output) = await Host.claude(host, ["plugin"] + args)
            let last = output.split(separator: "\n").last.map(String.init) ?? ""
            // The change applies to this session too, as /reload-plugins does in the terminal.
            if ok { _ = await session.control("reload_plugins") }
            message = ok ? "\(doing): done." : "\(doing) failed: \(last)"
            busy = nil
            await load()
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        async let list = Host.claude(host, ["plugin", "list", "--json", "--available"])
        async let marketList = Host.claude(host, ["plugin", "marketplace", "list", "--json"])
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
}
