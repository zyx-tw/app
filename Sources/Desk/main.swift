import AppKit
import SwiftUI
import ZyxKit

/// A prototype: one window on one Claude Code session that runs on another machine.
@available(macOS 26, *)
struct DeskApp: App {
    @State private var session = Session()

    var body: some Scene {
        WindowGroup("zyx") {
            ChatView(session: session)
                .frame(minWidth: 640, minHeight: 480)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate()
                    session.start()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    session.stop()
                }
        }
        .windowStyle(.hiddenTitleBar)
    }
}

@available(macOS 26, *)
struct ChatView: View {
    let session: Session
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(session.rows) { RowView(row: $0).id($0.id) }
                    }
                    .padding(20)
                    .padding(.top, 24)
                }
                .onChange(of: session.rows.count) {
                    withAnimation { proxy.scrollTo(session.rows.last?.id, anchor: .bottom) }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                if let ask = session.ask { AskCard(ask: ask, answer: session.answer) }
                if let panel = session.panel {
                    ScrollView(.horizontal, showsIndicators: false) { Panel(node: panel) }
                }
                composer
            }
            .padding(16)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            session.resize(columns: Int((width - 32) / Panel.cell.width))
        }
    }

    private var composer: some View {
        HStack(spacing: 10) {
            TextField(session.ended ? "Session ended" : "Message", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .onSubmit(send)
                .disabled(session.ended)
            if session.working { ProgressView().controlSize(.small) }
            Button(action: send) { Image(systemName: "arrow.up") }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || session.ended)
                .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }

    private func send() {
        session.send(draft)
        draft = ""
    }
}

@available(macOS 26, *)
struct RowView: View {
    let row: Session.Row

    var body: some View {
        switch row {
        case .you(_, let text):
            Text(text)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .glassEffect(.regular.tint(.accentColor.opacity(0.25)), in: .rect(cornerRadius: 14))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .textSelection(.enabled)
        case .claude(_, let text):
            Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
                .textSelection(.enabled)
        case .tool(_, _, let name, let summary, let state):
            HStack(spacing: 8) {
                Image(systemName: state == .failed ? "xmark.circle" : state == .done ? "checkmark.circle" : "circle.dotted")
                    .foregroundStyle(state == .failed ? .red : .secondary)
                Text(name).fontWeight(.medium)
                Text(summary).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .font(.callout)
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
