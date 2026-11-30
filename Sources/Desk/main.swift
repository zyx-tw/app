import AppKit
import SwiftUI
import ZyxKit

/// A prototype: one window on one Claude Code session that runs on another machine.
@available(macOS 26, *)
struct DeskApp: App {
    @State private var session = Session()

    var body: some Scene {
        WindowGroup("zyx") {
            NavigationSplitView {
                List(selection: .constant(0)) {
                    Label {
                        VStack(alignment: .leading) {
                            Text(session.title)
                            Text(session.host).font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: session.ended ? "bubble.left" : "bubble.left.fill")
                    }
                    .tag(0)
                }
                .navigationSplitViewColumnWidth(min: 180, ideal: 220)
            } detail: {
                ChatView(session: session)
            }
            .frame(minWidth: 720, minHeight: 480)
            .onAppear {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate()
                session.start()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                session.stop()
            }
        }
    }
}

@available(macOS 26, *)
struct ChatView: View {
    let session: Session
    @State private var draft = ""

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(session.rows) { RowView(row: $0).id($0.id) }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            .onChange(of: session.rows.count) {
                withAnimation { proxy.scrollTo(session.rows.last?.id, anchor: .bottom) }
            }
        }
        .safeAreaBar(edge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                if let ask = session.ask { AskCard(ask: ask, answer: session.answer) }
                if let panel = session.panel {
                    ScrollView(.horizontal, showsIndicators: false) { Panel(node: panel) }
                }
                composer
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .navigationTitle(session.title)
        .navigationSubtitle(session.model.isEmpty ? session.host : "\(session.model) on \(session.host)")
        .toolbar {
            if session.working {
                ToolbarItem { ProgressView().controlSize(.small) }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            session.resize(columns: Int((width - 32) / Panel.cell.width))
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField(session.ended ? "Session ended" : "Message", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .onSubmit(send)
                .disabled(session.ended)
                .padding(.vertical, 4)
            Button(action: send) { Image(systemName: "arrow.up").fontWeight(.semibold) }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || session.ended)
                .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }

    private func send() {
        session.send(draft)
        draft = ""
    }
}

/// Content stays plain: glass is for the controls that float over it.
@available(macOS 26, *)
struct RowView: View {
    let row: Session.Row
    @State private var open = false

    var body: some View {
        switch row.kind {
        case .you:
            Text(row.text)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.fill.secondary, in: .rect(cornerRadius: 18))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 80)
                .textSelection(.enabled)
        case .claude:
            Markdown(text: row.text)
        case .thinking:
            DisclosureGroup(isExpanded: $open) {
                Text(row.text).foregroundStyle(.secondary).textSelection(.enabled).padding(.top, 4)
            } label: {
                Label("Thinking", systemImage: "brain").foregroundStyle(.secondary)
            }
        case .tool:
            DisclosureGroup(isExpanded: $open) {
                ScrollView {
                    Text(row.output.isEmpty ? "No output" : row.output)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(row.state == .failed ? .red : .secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(maxHeight: 240)
                .background(.fill.quaternary, in: .rect(cornerRadius: 8))
                .padding(.top, 4)
            } label: {
                HStack(spacing: 8) {
                    Group {
                        switch row.state {
                        case .running: ProgressView().controlSize(.mini)
                        case .done: Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
                        case .failed: Image(systemName: "xmark.circle").foregroundStyle(.red)
                        }
                    }
                    .frame(width: 16)
                    Text(row.tool).fontWeight(.medium)
                    Text(row.text).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }
}

/// Claude Code asks before a tool runs: Allow is the one primary action.
@available(macOS 26, *)
struct AskCard: View {
    let ask: Session.Ask
    let answer: (Bool) -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ask.tool).fontWeight(.semibold)
                Text(ask.summary).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button("Deny") { answer(false) }.buttonStyle(.glass)
            Button("Allow") { answer(true) }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}

if #available(macOS 26, *) { DeskApp.main() }
