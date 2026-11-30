import AppKit
import SwiftUI
import ZyxKit

/// A prototype: one window of Claude Code sessions that run on another machine, one tab each.
@available(macOS 26, *)
struct DeskApp: App {
    /// `ZYX_DESK_TABS` opens more than one session at launch, for checking the tab row.
    @State private var sessions = (0..<max(1, Int(ProcessInfo.processInfo.environment["ZYX_DESK_TABS"] ?? "") ?? 1)).map { _ in Session() }
    @State private var selected = 0

    var body: some Scene {
        WindowGroup("zyx") {
            VStack(spacing: 0) {
                if sessions.indices.contains(selected) {
                    ChatView(session: sessions[selected], top: AnyView(tabs)).id(sessions[selected].id)
                }
            }
            .font(Mono.body)
            .lineSpacing(4)
            .frame(minWidth: 640, minHeight: 480)
            .background(WindowGlass().ignoresSafeArea())
            .ignoresSafeArea(.container, edges: .top)
            .onAppear {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate()
                sessions.forEach { $0.start() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                sessions.forEach { $0.stop() }
            }
        }
        .windowStyle(.hiddenTitleBar)
    }

    /// The sessions as tabs that share the row, and a "+" at the end for a new one.
    private var tabs: some View {
        HStack(spacing: 8) {
            ForEach(Array(sessions.enumerated()), id: \.element.id) { i, session in
                Tab(session: session, selected: i == selected, closable: sessions.count > 1) {
                    selected = i
                } close: {
                    session.stop()
                    sessions.remove(at: i)
                    selected = min(selected, sessions.count - 1)
                }
            }
            Button {
                let session = Session()
                sessions.append(session)
                selected = sessions.count - 1
                session.start()
            } label: {
                Image(systemName: "plus").frame(width: bar, height: bar).contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .keyboardShortcut("t", modifiers: .command)
        }
        // The window's own buttons sit on this row's center line, before the first tab.
        .padding(.leading, TrafficLights.width + edge)
        .padding([.top, .horizontal], edge)
        .frame(height: bar + edge)
        .background(TrafficLights())
    }
}

/// One session's tab: its folder, its machine and whether Claude is working.
@available(macOS 26, *)
struct Tab: View {
    let session: Session
    let selected: Bool
    let closable: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            if session.working { ProgressView().controlSize(.mini) }
            else { Circle().fill(session.ended ? Color.secondary : .green).frame(width: 6, height: 6) }
            Text(session.title).lineLimit(1)
            Text(session.host).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
            if closable && hover {
                Button(action: close) { Image(systemName: "xmark").font(.caption) }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: bar, maxHeight: bar)
        .contentShape(.capsule)
        .glassEffect(selected ? .regular.tint(.white.opacity(0.08)).interactive() : .regular.interactive(), in: .capsule)
        .opacity(selected ? 1 : 0.7)
        .onTapGesture(perform: select)
        .onHover { hover = $0 }
        .help(session.model)
    }
}

/// Moves the window's close, minimize and zoom buttons onto the tab row's center line.
struct TrafficLights: NSViewRepresentable {
    /// From the window's edge to just past the zoom button.
    static let width: CGFloat = 64

    final class Probe: NSView {
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            guard let window else { return }
            let names: [Notification.Name] = [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification,
                                              NSWindow.didExitFullScreenNotification]
            observers = names.map {
                NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.place() }
                }
            }
            DispatchQueue.main.async { self.place() }
        }

        func place() {
            guard let window, let close = window.standardWindowButton(.closeButton),
                  let container = close.superview?.superview else { return }
            // The title bar is taller than the system's, so the buttons fit on the row's center line.
            let height = edge + bar + edge / 2
            var frame = container.frame
            frame.size.height = height
            frame.origin.y = window.frame.height - height
            container.frame = frame
            let center = height - edge - bar / 2
            for (i, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
                guard let button = window.standardWindowButton(kind) else { continue }
                button.setFrameOrigin(NSPoint(x: edge + 6 + CGFloat(i) * 20, y: center - button.frame.height / 2))
            }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

/// One inset for every edge: the conversation, the mod's panel and the composer line up on it.
let inset: CGFloat = 24
/// How far the floating bars sit from the window's edges.
let edge: CGFloat = 12
/// The height of the tabs at the top and the composer at the bottom: the window's two floating bars match.
let bar: CGFloat = 40

@available(macOS 26, *)
struct ChatView: View {
    let session: Session
    /// The tab row: a bar of the conversation's own, so the conversation blurs as it scrolls under it.
    let top: AnyView
    @State private var draft = ""

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let rows = session.rows
                    ForEach(rows.indices, id: \.self) { i in
                        // As in Messages: bubbles in a run sit close, and only the run's last one has a tail.
                        let last = i == rows.count - 1 || rows[i + 1].kind != rows[i].kind
                        RowView(row: rows[i], tail: last)
                            .padding(.bottom, last ? 12 : 2)
                            .id(rows[i].id)
                    }
                }
                .padding(inset)
            }
            .onChange(of: session.rows.count) {
                withAnimation { proxy.scrollTo(session.rows.last?.id, anchor: .bottom) }
            }
        }
        .safeAreaBar(edge: .top) {
            // What scrolls under the tabs blurs away, as under Safari's toolbar.
            top.background(alignment: .top) {
                Rectangle().fill(.ultraThinMaterial)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.6), .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                    .padding(.bottom, -edge)
                    .ignoresSafeArea()
            }
        }
        .safeAreaBar(edge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                // The card, the mod's panel and the composer share one width.
                if let ask = session.ask { AskCard(ask: ask, answer: session.answer) }
                if let panel = session.panel {
                    // The border line runs through the middle of its cell: half a cell out puts it on the edge.
                    Panel(node: panel)
                        .padding(.horizontal, -Panel.cell.width / 2)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .clipped()
                }
                composer
            }
            .padding([.horizontal, .bottom], edge)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            session.resize(columns: Int((width - 2 * inset) / Panel.cell.width))
        }
    }

    private var composer: some View {
        HStack(alignment: .center, spacing: 10) {
            TextField(session.ended ? "Session ended" : session.suggestion, text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .disabled(session.ended)
                // Return sends; Shift+Return starts a new line; Tab takes the suggestion, as in Claude Code.
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) { draft += "\n" } else { send() }
                    return .handled
                }
                .onKeyPress(.tab) {
                    guard draft.isEmpty, !session.suggestion.isEmpty else { return .ignored }
                    draft = session.suggestion
                    return .handled
                }
            Button(action: send) { Image(systemName: "arrow.up").fontWeight(.semibold) }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || session.ended)
        }
        // One line is as tall as a tab; the text starts on the conversation's inset.
        .padding(.leading, inset - edge)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, minHeight: bar)
        .glassEffect(.regular, in: .rect(cornerRadius: bar / 2))
    }

    private func send() {
        session.send(draft)
        draft = ""
    }
}

/// The conversation as Messages draws it: the person's bubbles in blue on the right, Claude's in gray on the left.
@available(macOS 26, *)
struct RowView: View {
    let row: Session.Row
    let tail: Bool
    @State private var open = false

    var body: some View {
        switch row.kind {
        case .you:
            Text(row.text)
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Bubble(mine: true, tail: tail).fill(Color.accentColor))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 96)
                .textSelection(.enabled)
        case .claude:
            Markdown(text: row.text)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Bubble(mine: false, tail: tail).fill(Color(nsColor: .systemGray).opacity(0.28)))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 96)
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
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }
}

/// Claude Code asks before a tool runs: Allow is the one primary action.
@available(macOS 26, *)
struct AskCard: View {
    let ask: Session.Ask
    let answer: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ask.tool).fontWeight(.semibold)
                Text(ask.summary).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button("Deny") { answer(false) }
                .buttonStyle(.glass)
            Button("Allow") { answer(true) }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
        }
        .controlSize(.large)
        .buttonBorderShape(.capsule)
        // The text starts where the composer's does; the buttons sit as close to the edge as its send button.
        .padding(.leading, inset - edge)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: bar / 2))
    }
}

/// A Messages bubble, with the tail at the bottom corner on the speaker's side.
struct Bubble: Shape {
    let mine: Bool
    let tail: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: rect, cornerRadius: 17, style: .continuous)
        guard tail else { return path }
        let x = mine ? rect.maxX : rect.minX
        let out: CGFloat = mine ? 1 : -1
        let y = rect.maxY
        var tip = Path()
        tip.move(to: CGPoint(x: x - out * 12, y: y - 14))
        tip.addCurve(to: CGPoint(x: x + out * 5, y: y),
                     control1: CGPoint(x: x - out * 4, y: y - 6), control2: CGPoint(x: x, y: y - 1))
        tip.addCurve(to: CGPoint(x: x - out * 14, y: y - 2),
                     control1: CGPoint(x: x - out * 3, y: y + 1), control2: CGPoint(x: x - out * 9, y: y))
        tip.closeSubpath()
        path.addPath(tip)
        return path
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
