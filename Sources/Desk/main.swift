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
                .font(Mono.body)
                .lineSpacing(4)
                .background(WindowGlass().ignoresSafeArea())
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
        .windowToolbarStyle(.unified)
    }
}

/// One inset for every edge: the conversation, the mod's panel and the composer line up on it.
let inset: CGFloat = 20
/// How far the floating controls sit from the window's edges, as the title bar's tab does.
let edge: CGFloat = 8
/// The height of the tab at the top and the composer at the bottom: the window's two floating bars match.
let bar: CGFloat = 40

@available(macOS 26, *)
struct ChatView: View {
    let session: Session
    @State private var draft = ""

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(session.rows) { RowView(row: $0).id($0.id) }
                }
                .padding(inset)
            }
            .onChange(of: session.rows.count) {
                withAnimation { proxy.scrollTo(session.rows.last?.id, anchor: .bottom) }
            }
        }
        .safeAreaBar(edge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Group {
                    if let ask = session.ask { AskCard(ask: ask, answer: session.answer) }
                    if let panel = session.panel {
                        // The border line runs through the middle of its cell: half a cell out puts it on the inset.
                        Panel(node: panel)
                            .padding(.horizontal, -Panel.cell.width / 2)
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                            .clipped()
                    }
                }
                .padding(.horizontal, inset - edge)
                composer
            }
            // The composer sits as close to the window's edge as the tab sits to the top.
            .padding([.horizontal, .bottom], edge)
        }
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(placement: .navigation) { tab.padding(.vertical, edge) }.sharedBackgroundVisibility(.hidden)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            session.resize(columns: Int((width - 2 * inset) / Panel.cell.width))
        }
    }

    /// The session as a tab in the title bar, as Safari shows a page.
    private var tab: some View {
        HStack(spacing: 8) {
            if session.working { ProgressView().controlSize(.mini) }
            else { Circle().fill(session.ended ? Color.secondary : .green).frame(width: 6, height: 6) }
            Text(session.title)
            Text(session.host).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .frame(height: bar)
        .glassEffect(.regular, in: .capsule)
        .help(session.model)
    }

    private var composer: some View {
        HStack(alignment: .center, spacing: 10) {
            TextField(session.ended ? "Session ended" : "Message", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                // Return sends; Shift+Return starts a new line, as in Claude Code.
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) { draft += "\n" } else { send() }
                    return .handled
                }
                .disabled(session.ended)
            Button(action: send) { Image(systemName: "arrow.up").fontWeight(.semibold) }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || session.ended)
                .keyboardShortcut(.return, modifiers: .command)
        }
        // One line is as tall as the tab; the text starts as far in as the tab's text.
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, minHeight: bar)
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
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(.fill.secondary, in: .rect(cornerRadius: 16))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 80)
                .textSelection(.enabled)
        case .claude:
            Markdown(text: row.text)
        case .thinking:
            fold(icon: Image(systemName: "sparkle"), title: "Thinking", detail: "") {
                Text(row.text).foregroundStyle(.secondary).textSelection(.enabled)
            }
        case .tool:
            fold(icon: Image(systemName: row.state == .failed ? "xmark" : row.state == .done ? "checkmark" : "ellipsis"),
                 title: row.tool, detail: row.text) {
                ScrollView {
                    Text(row.output.isEmpty ? "No output" : row.output)
                        .foregroundStyle(row.state == .failed ? .red : .secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(maxHeight: 240)
                .background(.fill.quaternary, in: .rect(cornerRadius: 8))
            }
        }
    }

    /// A line that opens to show more, its icon on the same edge as the text above and below it.
    private func fold<Content: View>(icon: Image, title: String, detail: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    icon.foregroundStyle(row.state == .failed ? .red : .secondary).frame(width: Mono.cell.width * 2, alignment: .leading)
                    Text(title).foregroundStyle(.secondary)
                    Text(detail).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if open { content() }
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

/// The whole window is see-through glass: the desktop shows through it, blurred.
struct WindowGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            window.titlebarAppearsTransparent = true
        }
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

if #available(macOS 26, *) { DeskApp.main() }
