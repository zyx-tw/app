import AuthenticationServices
import Network
import SwiftUI

/// What a session runs with, one page each, as Claude Code's /model, /effort, /mcp and /plugin show them.
enum ControlPage: String, Identifiable, CaseIterable {
    case model, effort, mcp, plugins
    var id: String { rawValue }

    var title: String {
        switch self {
        case .model: "模型"
        case .effort: "Effort"
        case .mcp: "MCP"
        case .plugins: "Plugins"
        }
    }

    var symbol: String {
        switch self {
        case .model: "cpu"
        case .effort: "gauge.with.dots.needle.50percent"
        case .mcp: "server.rack"
        case .plugins: "puzzlepiece.extension"
        }
    }
}

/// One page of a session's controls: a pick or a switch applies at once, and an MCP server signs in from here.
struct ControlSheet: View {
    let page: ControlPage
    let session: String
    let api: RemoteAPI

    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var web
    @State private var controls: RemoteControls?
    @State private var failed = false
    /// The row whose change is on its way.
    @State private var busy: String?
    @State private var refused = false

    var body: some View {
        NavigationStack {
            Group {
                if let controls {
                    ScrollView {
                        LazyVStack(spacing: Space.small) { rows(controls) }
                            .padding(.horizontal, Space.edge)
                            .padding(.bottom, Space.edge)
                    }
                } else if failed {
                    ContentUnavailableView("讀不到\(page.title)", systemImage: page.symbol)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(page.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .animation(.snappy, value: controls)
        .alert("沒有套用，請再試一次", isPresented: $refused) { Button("好") {} }
        .task {
            // Servers still connecting settle within seconds: the page follows them.
            while !Task.isCancelled {
                await read()
                guard page == .mcp else { break }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    @ViewBuilder private func rows(_ controls: RemoteControls) -> some View {
        switch page {
        case .model:
            let current = controls.models.first { $0.value != "default" && $0.resolved == controls.model }
                ?? controls.models.first { $0.resolved == controls.model }
            ForEach(controls.models) { model in
                PickRow(title: model.name, about: model.about, on: model == current, busy: busy == model.value) {
                    change(RemoteChange(model: model.value), row: model.value)
                }
            }
        case .effort:
            let levels = controls.models.first { $0.resolved == controls.model }?.efforts ?? RemoteChange.efforts
            ForEach(levels, id: \.self) { level in
                PickRow(title: level, about: "", on: level == controls.effort, busy: busy == level) {
                    change(RemoteChange(effort: level), row: level)
                }
            }
        case .mcp:
            ForEach(ServerGroup.allCases) { group in
                let servers = controls.servers.filter { ServerGroup(of: $0.name) == group }
                    .sorted { (Self.order($0.status), $0.name) < (Self.order($1.status), $1.name) }
                if !servers.isEmpty {
                    Text(group.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, Space.card)
                        .padding(.top, Space.medium)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(servers) { server in
                        ServerRow(server: server, busy: busy == server.name) { action in
                            if action == .login { signIn(server.name) } else { change(RemoteChange(server: server.name, action: action), row: server.name) }
                        }
                    }
                }
            }
        case .plugins:
            ForEach(controls.plugins) { plugin in
                HStack {
                    Text(plugin.id.split(separator: "@").first.map(String.init) ?? plugin.id).font(.headline)
                    Spacer()
                    if busy == plugin.id { ProgressView() }
                    Toggle(plugin.id, isOn: Binding(get: { plugin.on }, set: { change(RemoteChange(plugin: plugin.id, on: $0), row: plugin.id) }))
                        .labelsHidden()
                        .disabled(busy != nil)
                }
                .rowCard()
            }
        }
    }

    /// Connected servers first, then the ones that want something from the person.
    private static func order(_ status: String) -> Int {
        ["connected", "needs-auth", "failed", "pending", "disabled"].firstIndex(of: status) ?? 9
    }

    private func read() async {
        do {
            controls = try await api.controls(session)
            failed = false
        } catch {
            failed = controls == nil
        }
    }

    private func change(_ change: RemoteChange, row: String) {
        guard busy == nil else { return }
        busy = row
        Task {
            do { _ = try await api.change(change, in: session) } catch { refused = true }
            await read()
            busy = nil
        }
    }

    /// Signs in to an MCP server: its page opens here, and the address it comes back to goes to the host.
    private func signIn(_ server: String) {
        guard busy == nil else { return }
        busy = server
        Task {
            defer { busy = nil }
            guard let asked = try? await api.change(RemoteChange(server: server, action: .login), in: session),
                  let page = asked.url.flatMap(URL.init(string:)), page.scheme == "https" else { refused = true; return }
            let came = await Callback.wait(on: asked.port) {
                // It ends when the person closes it, or when the page has come back.
                _ = try? await web.authenticate(using: page, callback: .customScheme("tw.zyx.kilo.none"), additionalHeaderFields: [:])
            }
            if let came {
                do { _ = try await api.change(RemoteChange(server: server, action: .callback, url: came), in: session) } catch { refused = true }
            } else if asked.port == nil {
                // Signed in on the web alone: the server is tried again.
                _ = try? await api.change(RemoteChange(server: server, action: .reconnect), in: session)
            }
            await read()
        }
    }
}

/// A row that picks one among several: the one in use has a checkmark.
private struct PickRow: View {
    let title: String
    let about: String
    let on: Bool
    let busy: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            HStack {
                VStack(alignment: .leading, spacing: Space.tight) {
                    Text(title).font(.headline)
                    if !about.isEmpty { Text(about).font(.subheadline).foregroundStyle(.secondary) }
                }
                Spacer()
                if busy { ProgressView() } else if on { Image(systemName: "checkmark").font(.headline) }
            }
            .rowCard()
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Where an MCP server comes from, as Claude Code names it: `plugin:<plugin>:<server>`, `claude.ai <connector>`,
/// or the bare name of one the person added themselves.
private enum ServerGroup: String, Identifiable, CaseIterable {
    case own, plugin, connector
    var id: String { rawValue }

    init(of name: String) {
        self = name.hasPrefix("plugin:") ? .plugin : name.hasPrefix("claude.ai ") ? .connector : .own
    }

    var title: String {
        switch self {
        case .own: "自訂"
        case .plugin: "Plugin"
        case .connector: "claude.ai"
        }
    }
}

/// An MCP server: its state, and the one thing to do about it.
private struct ServerRow: View {
    let server: RemoteMCP
    let busy: Bool
    let act: (RemoteChange.Action) -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: Space.tight) {
                Text(name).font(.headline)
                Text(state).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if busy || server.status == "pending" {
                ProgressView()
            } else {
                switch server.status {
                case "needs-auth": Button("登入") { act(.login) }.buttonStyle(.glass).tint(.primary)
                case "failed": Button("重連") { act(.reconnect) }.buttonStyle(.glass).tint(.primary)
                default:
                    Toggle(name, isOn: Binding(get: { server.status != "disabled" }, set: { act($0 ? .on : .off) }))
                        .labelsHidden()
                }
            }
        }
        .rowCard()
    }

    /// The server's own name, without where it comes from: `plugin:media:Transcribe` is Transcribe.
    private var name: String {
        if server.name.hasPrefix("plugin:") { return server.name.split(separator: ":").last.map(String.init) ?? server.name }
        if server.name.hasPrefix("claude.ai ") { return String(server.name.dropFirst(10)) }
        return server.name
    }

    private var state: String {
        switch server.status {
        case "connected": "已連線，\(server.tools) 個工具"
        case "needs-auth": "需要登入"
        case "failed": "連不上"
        case "pending": "連線中"
        case "disabled": "已關閉"
        default: server.status
        }
    }
}

/// The address a sign-in page comes back to. Claude Code on the host waits for it on its own localhost, which
/// the phone's browser cannot reach: the phone listens on that port itself and hands the address on.
private enum Callback {
    /// Runs the sign-in and returns the address the page came back to, or nil when it did not come back.
    static func wait(on port: Int?, during signIn: @escaping @Sendable () async -> Void) async -> String? {
        guard let port, (1024...65535).contains(port), let number = NWEndpoint.Port(rawValue: UInt16(port)) else {
            await signIn()
            return nil
        }
        let parameters = NWParameters.tcp
        // This device's own browser only.
        parameters.requiredInterfaceType = .loopback
        guard let listener = try? NWListener(using: parameters, on: number) else {
            await signIn()
            return nil
        }
        let came = Came()
        let page = Task { await signIn() }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { data, _, _, _ in
                // The first line: GET /callback?code=... HTTP/1.1
                let line = data.flatMap { String(data: $0, encoding: .utf8) }?.split(separator: "\r\n").first ?? ""
                let parts = line.split(separator: " ")
                let found = parts.count == 3 && parts[0] == "GET" && parts[1].hasPrefix("/") && parts[1].contains("?")
                let body = found ? "已登入，可以回到 kilo。" : ""
                let answer = "HTTP/1.1 \(found ? "200 OK" : "404 Not Found")\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                    if found {
                        came.set("http://localhost:\(port)\(parts[1])")
                        page.cancel()
                    }
                })
            }
        }
        listener.start(queue: .global())
        await page.value
        listener.cancel()
        return came.value
    }

    private final class Came: @unchecked Sendable {
        private let lock = NSLock()
        private var url: String?
        func set(_ url: String) { lock.lock(); if self.url == nil { self.url = url }; lock.unlock() }
        var value: String? { lock.lock(); defer { lock.unlock() }; return url }
    }
}
