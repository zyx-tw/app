import AppKit
import SwiftUI
import RemoteHost
import ZyxKit

/// Sizes of the island, in points.
enum IslandSize {
    /// How much the island grows past the notch on hover.
    static let grow = CGSize(width: 80, height: 12)
    /// How much it grows to show a notice: a row under the camera.
    static let noticeGrow = CGSize(width: 180, height: 50)
    /// How much it grows to show the tools: their rows under the camera.
    static var toolsGrow: CGSize { CGSize(width: 180, height: CGFloat(hasDesk ? 5 : 4) * row + 24) }
    /// Desk, a row among the tools, needs macOS 26.
    static var hasDesk: Bool { if #available(macOS 26, *) { true } else { false } }
    static let row: CGFloat = 34
    static let icon: CGFloat = 24
    static let beanPixel: CGFloat = 1.5
    static let beanInset: CGFloat = 10
    /// The most agents the island lists at once.
    static let maxAgents = 6
    /// How much it grows to list the agents: a row each under the camera.
    static func rosterGrow(_ count: Int) -> CGSize {
        CGSize(width: 180, height: CGFloat(min(count, maxAgents)) * row + 24)
    }
    static let inset: CGFloat = 18
    /// The space under the last row.
    static let rowsBottom: CGFloat = 10
    /// Room around the largest island for the spring to overshoot into.
    static let slack = CGSize(width: 24, height: 12)
    /// The flare where the island meets the top edge, like the notch itself.
    static let flare: CGFloat = 6
    static let corner: CGFloat = 10
    static let hoverCorner: CGFloat = 14
    static let openCorner: CGFloat = 22
    /// How long a notice stays when the cursor is not on it.
    static let noticeTime: TimeInterval = 6
    /// How long the island stays open after the cursor leaves it.
    static let linger: TimeInterval = 1.2
}

/// zyx itself: a Dynamic Island around the notch, with no menu bar item.
/// One borderless panel per notched screen, over the menu bar, on every
/// Space and beside full screen apps.
///
/// - At rest it is a black shape the size of the notch, so it disappears
///   into the camera housing.
/// - Under the cursor it grows with a spring and a tap on the trackpad, and
///   lists the running Claude Code sessions: each one a Bean in its own
///   color and outfit, its tab title and its status. A click on one brings
///   its tmux tab forward.
/// - A click opens it to the tools, one row each, and Quit.
/// - A Claude Code session that finishes a turn opens it with a notice; a
///   click on the notice brings that session's tmux tab forward.
@MainActor
final class Island {
    private let dopamine: DopamineModel
    private let stick: StickModel
    private var islands: [Screen] = []
    private var layout: [NSRect] = []
    private var observer: NSObjectProtocol?
    private var monitors: [Any] = []
    private var dismiss: DispatchWorkItem?
    private var settle: DispatchWorkItem?
    /// Reads the sessions every second, to list them and to see one start
    /// waiting for the person.
    private var poll: Timer?
    /// Hears the sessions, named, at each read.
    var onSessions: (([RemoteSession]) -> Void)?
    /// The tab titles as last read from tmux: read while the cursor is on
    /// the island, or when a session is new or starts waiting, not every
    /// second.
    private var titles: [String: String] = [:]
    private var waiting: Set<String> = []

    init(dopamine: DopamineModel, stick: StickModel) {
        self.dopamine = dopamine
        self.stick = stick
        build()
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.build() }
        }
        // The panel ignores the mouse at rest, so clicks reach the menu bar
        // under its margins; the cursor is watched instead. Mouse moves need
        // no Accessibility permission, unlike keys.
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        let global = NSEvent.addGlobalMonitorForEvents(matching: moves) { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: moves) { [weak self] event in
            self?.track()
            return event
        }
        // A click in another app closes the tools, like a menu.
        let outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        monitors = [global, local, outside].compactMap { $0 }
        poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    /// Shows a finished session, unless its tab is already on screen.
    func show(_ notice: Notice) {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard notice.worthShowing(terminalInFront: front == Terminal.bundle) else { return }
        for island in islands {
            island.state.tools = false
            island.state.notice = notice
            island.update()
        }
        schedule(after: IslandSize.noticeTime)
    }

    /// An agent ran a command through stickd: the island shows which agent
    /// and what it does, for a moment, so a person sees who drives the Mac.
    /// `session` is the pid of the Claude Code session that sent it.
    func agentActed(_ command: String, session: Int32?) {
        guard let action = Agent.action(command) else { return }
        settle?.cancel()
        let agent = islands.first?.state.agents.first { $0.pid == session }
            ?? session.flatMap { pid in name(Agent.load()).first { $0.pid == pid } }
        let acting = Acting(agent: agent, action: action)
        for island in islands where island.state.acting != acting { island.state.acting = acting }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.islands.forEach { $0.state.acting = nil } }
        }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// Rebuilds only when a notch moved: brightness changes post this
    /// notification too.
    private func build() {
        let notches = NSScreen.screens.compactMap { screen in
            Notch.rect(frame: screen.frame, left: screen.auxiliaryTopLeftArea,
                       right: screen.auxiliaryTopRightArea, top: screen.safeAreaInsets.top)
        }
        guard notches != layout else { return }
        layout = notches
        islands.forEach { $0.panel.orderOut(nil) }
        islands = notches.map { notch in
            Screen(notch: notch, dopamine: dopamine, stick: stick,
                   tap: { [weak self] in self?.tap() }, open: { Terminal.focus(pane: $0.pane) })
        }
    }

    private func track() {
        let point = NSEvent.mouseLocation
        for island in islands {
            let state = island.state
            let hovering = Notch.hovers(point, notch: island.notch, grown: island.shown,
                                        hovering: state.hovering)
            let pointed = hovering ? island.agent(at: point)?.id : nil
            if pointed != state.pointed { state.pointed = pointed }
            guard hovering != state.hovering else { continue }
            if hovering, !state.open {
                refreshAgents()
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            }
            state.hovering = hovering
            island.update()
            // An open island stays while the cursor is on it, and closes a
            // moment after the cursor leaves.
            if state.open {
                hovering ? dismiss?.cancel() : schedule(after: IslandSize.linger)
            }
        }
    }

    /// Reads the sessions; a session that starts waiting for the person
    /// opens the island with a notice, like a finished one.
    private func tick() {
        let agents = Agent.load()
        let nowWaiting = Set(agents.filter(\.status.isWaiting).map(\.id))
        let started = agents.filter { $0.status.isWaiting && !waiting.contains($0.id) }
        waiting = nowWaiting
        let unnamed = agents.contains { $0.pane.map { titles[$0] == nil } ?? false }
        if unnamed || !started.isEmpty || islands.contains(where: \.state.hovering) { titles = Terminal.titles() }
        let named = name(agents)
        publish(named)
        // The phone names a session as the remote list does, by its own name: a tab title read
        // only now and then goes stale.
        onSessions?(agents.map(RemoteSession.init))
        for agent in name(started) {
            guard let pane = agent.pane else { continue }
            show(Notice(pane: pane, title: agent.name, message: agent.status.label,
                        active: Terminal.isActive(pane: pane)))
        }
    }

    /// Reads the running sessions with fresh tab titles.
    private func refreshAgents() {
        titles = Terminal.titles()
        publish(name(Agent.load()))
    }

    private func publish(_ agents: [Agent]) {
        for island in islands where island.state.agents != agents {
            island.state.agents = agents
        }
    }

    /// Names each session by its tmux tab title, when it has one.
    private func name(_ agents: [Agent]) -> [Agent] {
        agents.map { agent in
            var agent = agent
            if let pane = agent.pane, let title = titles[pane], !title.isEmpty { agent.name = title }
            return agent
        }
    }

    /// A click on the island: a notice opens its session, anything else
    /// opens or closes the tools.
    private func tap() {
        if let notice = islands.lazy.compactMap(\.state.notice).first {
            close()
            Terminal.focus(pane: notice.pane)
            return
        }
        let opening = !(islands.first?.state.tools ?? false)
        if opening {
            dopamine.refresh()
            stick.refresh()
        }
        dismiss?.cancel()
        for island in islands {
            island.state.tools = opening
            island.update()
        }
    }

    private func close() {
        dismiss?.cancel()
        for island in islands where island.state.open {
            island.state.notice = nil
            island.state.tools = false
            island.update()
        }
    }

    private func schedule(after delay: TimeInterval) {
        dismiss?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.close() }
        }
        dismiss = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

/// An agent driving the Mac: which one, when known, and what it does.
struct Acting: Equatable {
    let agent: Agent?
    let action: String
}

@MainActor
@Observable
final class IslandState {
    var hovering = false
    var notice: Notice?
    var tools = false
    /// An agent is driving the Mac through stickd.
    var acting: Acting?
    /// The running Claude Code sessions, read when the cursor arrives.
    var agents: [Agent] = []

    /// The agent row under the cursor. The island tracks the cursor itself:
    /// SwiftUI's hover in a panel of an inactive app lags a row behind.
    var pointed: String?

    /// Listing the agents: under the cursor, not open, and some are running.
    var roster: Bool { hovering && !open && !agents.isEmpty }

    /// Open: showing a notice or the tools, not just grown under the cursor.
    var open: Bool { notice != nil || tools }
}

/// The island on one screen: the notch, its grown shapes and the panel that
/// holds them, sized once to the largest the shape gets.
@MainActor
struct Screen {
    let notch: NSRect
    let grown: NSRect
    let noticed: NSRect
    let tooled: NSRect
    let state = IslandState()
    let panel: NSPanel

    /// The island as it is drawn now, for hover.
    var shown: NSRect {
        state.tools ? tooled : state.notice != nil ? noticed
            : state.roster ? Notch.grown(notch, by: IslandSize.rosterGrow(state.agents.count)) : grown
    }

    init(notch: NSRect, dopamine: DopamineModel, stick: StickModel, tap: @escaping @MainActor () -> Void,
         open: @escaping @MainActor (Agent) -> Void) {
        self.notch = notch
        grown = Notch.grown(notch, by: IslandSize.grow)
        noticed = Notch.grown(notch, by: IslandSize.noticeGrow)
        tooled = Notch.grown(notch, by: IslandSize.toolsGrow)
        let sizes = [IslandSize.noticeGrow, IslandSize.toolsGrow, IslandSize.rosterGrow(IslandSize.maxAgents)]
        let largest = CGSize(width: sizes.map(\.width).max()!, height: sizes.map(\.height).max()!)
        let frame = Notch.grown(Notch.grown(notch, by: largest),
                                by: CGSize(width: IslandSize.slack.width + 2 * IslandSize.flare, height: IslandSize.slack.height))
        panel = IslandPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        // Above the status bar: at its level, macOS 27 draws its own notch
        // layer over the island when the cursor reaches the notch.
        panel.level = .statusBar + 8
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .stationary,
                                    .fullScreenAuxiliary, .ignoresCycle]
        // A panel hides when its app deactivates; this app never activates.
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        let host = ClickHost(rootView: IslandView(state: state, notch: notch.size, dopamine: dopamine,
                                                  stick: stick, tap: tap, open: open))
        // The panel keeps one size; the content animates inside it.
        host.sizingOptions = []
        panel.contentView = host
        panel.orderFrontRegardless()
    }

    /// The agent whose row is under `point`, in screen coordinates. The rows
    /// sit at the bottom of the island, `IslandSize.row` tall each.
    func agent(at point: NSPoint) -> Agent? {
        guard state.roster else { return nil }
        let agents = Array(state.agents.prefix(IslandSize.maxAgents))
        let island = Notch.grown(notch, by: IslandSize.rosterGrow(agents.count))
        let bottom = island.minY + IslandSize.rowsBottom
        guard island.insetBy(dx: IslandSize.flare, dy: 0).contains(point), point.y >= bottom else { return nil }
        let fromBottom = Int((point.y - bottom) / IslandSize.row)
        return fromBottom < agents.count ? agents[agents.count - 1 - fromBottom] : nil
    }

    /// The panel takes clicks only while the island is under the cursor or
    /// open, so the menu bar beside the notch stays usable.
    func update() {
        panel.ignoresMouseEvents = !(state.hovering || state.open)
    }
}

/// Takes the first click even though the panel never activates the app, and
/// tracks the cursor while the app is inactive, which it always is, so the
/// rows' hover works.
final class ClickHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if !trackingAreas.contains(where: { $0.owner === self && $0.options.contains(.activeAlways) }) {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect,
                                                                   .mouseEnteredAndExited, .mouseMoved],
                                           owner: self))
        }
    }
}

struct IslandView: View {
    let state: IslandState
    let notch: CGSize
    let dopamine: DopamineModel
    let stick: StickModel
    let tap: @MainActor () -> Void
    let open: @MainActor (Agent) -> Void

    var body: some View {
        let hovering = state.hovering
        let notice = state.notice
        let tools = state.tools
        let roster = state.roster
        let acting = notice == nil && !tools && !roster ? state.acting : nil
        let grow = tools ? IslandSize.toolsGrow : notice != nil || acting != nil ? IslandSize.noticeGrow
            : roster ? IslandSize.rosterGrow(state.agents.count) : hovering ? IslandSize.grow : .zero
        let corner = state.open || roster || acting != nil ? IslandSize.openCorner
            : hovering ? IslandSize.hoverCorner : IslandSize.corner
        let peek = hovering && !state.open && !roster
        IslandShape(flare: IslandSize.flare, corner: corner)
            .fill(.black)
            .frame(width: notch.width + grow.width + 2 * IslandSize.flare, height: notch.height + grow.height)
            .contentShape(Rectangle())
            .onTapGesture(perform: tap)
            .overlay(alignment: .leading) {
                // Bean in the left wing, beside the camera.
                BeanView(seed: nil, pixel: IslandSize.beanPixel)
                    .padding(.leading, IslandSize.flare + IslandSize.beanInset)
                    .frame(height: notch.height + (peek ? IslandSize.grow.height : 0), alignment: .center)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .opacity(peek ? 1 : 0)
                    .scaleEffect(peek ? 1 : 0.6, anchor: .leading)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                Group {
                    if let notice {
                        NoticeRow(notice: notice, agents: state.agents)
                            .allowsHitTesting(false)
                    } else if tools {
                        ToolRows(dopamine: dopamine, stick: stick)
                    } else if roster {
                        AgentRows(agents: state.agents, pointed: state.pointed, open: open)
                    } else if let acting {
                        ActingRow(acting: acting)
                            .allowsHitTesting(false)
                    }
                }
                .padding(.horizontal, IslandSize.flare + IslandSize.inset - 8)
                .padding(.bottom, IslandSize.rowsBottom)
                .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .top)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(.spring(response: 0.38, dampingFraction: 0.68), value: hovering)
            .animation(.spring(response: 0.45, dampingFraction: 0.72), value: notice)
            .animation(.spring(response: 0.45, dampingFraction: 0.72), value: tools)
            .animation(.spring(response: 0.45, dampingFraction: 0.72), value: roster)
            .animation(.spring(response: 0.45, dampingFraction: 0.72), value: acting)
            .animation(.spring(response: 0.45, dampingFraction: 0.72), value: state.agents.count)
    }
}

/// AppKit pushes windows below the menu bar; in full screen that moved the
/// island under the camera band. The island stays where it is placed.
final class IslandPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
