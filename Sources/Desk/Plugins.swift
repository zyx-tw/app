import Foundation
import SwiftUI
import ZyxKit

/// Claude Code's plugins on the session's machine, through its `claude plugin` command: what is installed,
/// what the marketplaces offer, and the marketplaces themselves. What changes here loads in the next new tab.
@available(macOS 26, *)
struct PluginSheet: View {
    let host: String
    @Environment(\.dismiss) private var dismiss
    @State private var page = Page.installed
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Plugins").font(Mono.font(16, weight: .bold))
                Text(host).foregroundStyle(.secondary)
                Spacer()
                if loading || busy != nil { ProgressView().controlSize(.small) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("", selection: $page) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if let message {
                Text(message).foregroundStyle(.secondary).lineLimit(3)
            }
            switch page {
            case .installed: installedList
            case .discover: discoverList
            case .marketplaces: marketList
            }
        }
        .padding(20)
        .frame(width: 720, height: 560)
        .disabled(busy != nil)
        .task { await load() }
    }

    private var installedList: some View {
        List(installed) { plugin in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(plugin.id)
                    Text(plugin.version).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { plugin.enabled }, set: { on in
                    change(on ? "Enabling \(plugin.id)" : "Disabling \(plugin.id)", [on ? "enable" : "disable", plugin.id])
                }))
                .toggleStyle(.switch)
                .labelsHidden()
                Button("Uninstall") { change("Uninstalling \(plugin.id)", ["uninstall", plugin.id]) }
            }
            .padding(.vertical, 4)
        }
    }

    private var discoverList: some View {
        VStack(spacing: 8) {
            TextField("Search plugins", text: $search).textFieldStyle(.roundedBorder)
            let ids = Set(installed.map(\.id))
            let query = search.lowercased()
            let found = available.filter {
                query.isEmpty || $0.name.lowercased().contains(query) || $0.description.lowercased().contains(query)
            }
            List(found.prefix(200)) { plugin in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(plugin.name).fontWeight(.semibold)
                            Text(plugin.market).foregroundStyle(.secondary)
                        }
                        Text(plugin.description).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    if ids.contains(plugin.id) {
                        Text("Installed").foregroundStyle(.secondary)
                    } else {
                        Button("Install") { change("Installing \(plugin.id)", ["install", plugin.id]) }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var marketList: some View {
        VStack(spacing: 8) {
            HStack {
                TextField("owner/repo, URL or path", text: $newMarket).textFieldStyle(.roundedBorder)
                Button("Add") {
                    let source = newMarket.trimmingCharacters(in: .whitespaces)
                    guard !source.isEmpty else { return }
                    newMarket = ""
                    change("Adding \(source)", ["marketplace", "add", source])
                }
            }
            List(markets) { market in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(market.id)
                        Text(market.source).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button("Update") { change("Updating \(market.id)", ["marketplace", "update", market.id]) }
                    Button("Remove") { change("Removing \(market.id)", ["marketplace", "remove", market.id]) }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func change(_ doing: String, _ args: [String]) {
        busy = doing
        message = doing + "…"
        Task {
            let (ok, output) = await Self.claude(host: host, ["plugin"] + args)
            let last = output.split(separator: "\n").last.map(String.init) ?? ""
            message = ok ? "\(doing): done. New tabs load the change." : "\(doing) failed: \(last)"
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
