import AppKit
import SwiftUI
import RemoteHost
import ZyxKit

/// The session's Bean, its name and the first line of its last reply.
struct NoticeRow: View {
    let notice: Notice
    let agents: [Agent]

    var body: some View {
        HStack(spacing: 12) {
            BeanView(seed: agents.first { $0.pane == notice.pane }?.id ?? notice.pane,
                     pixel: IslandSize.beanPixel)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text(notice.message.isEmpty ? "Done" : notice.message)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
    }
}

/// The agent driving the Mac and what it does, while stickd runs its
/// commands.
struct ActingRow: View {
    let acting: Acting

    var body: some View {
        HStack(spacing: 12) {
            BeanView(seed: acting.agent?.id ?? "", pixel: IslandSize.beanPixel)
            VStack(alignment: .leading, spacing: 2) {
                Text(acting.agent?.name ?? "An agent")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text(acting.action)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
    }
}

/// The running sessions, one row each: Bean, the tab title and the status.
struct AgentRows: View {
    let agents: [Agent]
    let pointed: String?
    let open: @MainActor (Agent) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(agents.prefix(IslandSize.maxAgents)) { agent in
                AgentRow(agent: agent, hover: agent.id == pointed) { open(agent) }
            }
        }
    }
}

struct AgentRow: View {
    let agent: Agent
    let hover: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                BeanView(seed: agent.id, pixel: IslandSize.beanPixel)
                Text(agent.name)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 8)
                StatusLabel(agent: agent)
            }
            .padding(.horizontal, 8)
            .frame(height: IslandSize.row)
            .background(hover ? AnyShapeStyle(.white.opacity(0.1)) : AnyShapeStyle(.clear),
                        in: .rect(cornerRadius: 10, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(agent.name)
        .accessibilityValue(agent.status.label)
    }
}

/// A dot, a word and how long it has held: the dot pulses green while the
/// session works and yellow while it waits for the person.
struct StatusLabel: View {
    let agent: Agent
    @State private var pulse = false

    var body: some View {
        let status = agent.status
        let waiting = status.isWaiting
        let moving = status == .working || waiting
        HStack(spacing: 5) {
            Circle()
                .fill(waiting ? Color(red: 0.96, green: 0.77, blue: 0.26)
                      : status == .idle ? Color.white.opacity(0.35) : Color(red: 0.36, green: 0.82, blue: 0.5))
                .frame(width: 6, height: 6)
                .opacity(moving && pulse ? 0.35 : 1)
                .animation(moving ? .easeInOut(duration: 0.8).repeatForever() : .default, value: pulse)
            Text(status.label)
                .font(.system(size: 11))
                .foregroundStyle(waiting ? Color(red: 0.96, green: 0.77, blue: 0.26) : .white.opacity(0.6))
            TimelineView(.periodic(from: .now, by: 20)) { context in
                Text(agent.elapsed(now: context.date))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.4))
            }
        }
        .onAppear { pulse = true }
    }
}

/// The tools, one row each, then Quit.
struct ToolRows: View {
    let dopamine: DopamineModel
    let stick: StickModel

    var body: some View {
        VStack(spacing: 0) {
            ToolRow(title: "New session", symbol: "plus", on: nil, detail: nil) {
                Terminal.newSessionInFront()
            }
            if IslandSize.hasDesk {
                ToolRow(title: "Desk", symbol: "macwindow", on: nil, detail: nil) { openDesk() }
            }
            ToolRow(title: "Dopamine", symbol: "bolt.fill", on: dopamine.on == true, detail: dopamine.error) {
                if let current = dopamine.on, !dopamine.busy { dopamine.set(!current) }
            }
            ToolRow(title: "Stick", symbol: "hand.point.up.left.fill", on: stick.on,
                    detail: stick.on ? nil : "Paused, agents cannot click or type") {
                stick.set(!stick.on)
            }
            ToolRow(title: "Quit zyx", symbol: "power", on: nil, detail: nil) {
                NSApp.terminate(nil)
            }
        }
    }
}

/// A whole row is the switch, as in the system menus: the icon circle turns
/// blue when the tool is on. `on` is nil for an action, not a switch.
struct ToolRow: View {
    let title: String
    let symbol: String
    let on: Bool?
    let detail: String?
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: IslandSize.icon, height: IslandSize.icon)
                    .background(on == true ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.white.opacity(0.14)),
                                in: .circle)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13)).foregroundStyle(.white)
                    if let detail {
                        Text(detail).font(.system(size: 10)).foregroundStyle(.white.opacity(0.6))
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: IslandSize.row)
            .background(hover ? AnyShapeStyle(.white.opacity(0.1)) : AnyShapeStyle(.clear),
                        in: .rect(cornerRadius: 10, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(on.map { $0 ? "on" : "off" } ?? "")
    }
}

/// The notch outline: flared into the top edge, round at the bottom.
struct IslandShape: SwiftUI.Shape {
    var flare: CGFloat
    var corner: CGFloat

    var animatableData: CGFloat {
        get { corner }
        set { corner = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let corner = min(corner, rect.height - flare, (rect.width - 2 * flare) / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.minX + flare, y: rect.minY + flare),
                          control: CGPoint(x: rect.minX + flare, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + flare, y: rect.maxY - corner))
        path.addQuadCurve(to: CGPoint(x: rect.minX + flare + corner, y: rect.maxY),
                          control: CGPoint(x: rect.minX + flare, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - flare - corner, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - flare, y: rect.maxY - corner),
                          control: CGPoint(x: rect.maxX - flare, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - flare, y: rect.minY + flare))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY),
                          control: CGPoint(x: rect.maxX - flare, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// Bean in the look its seed gives, or plain without a seed. A dressed Bean
/// sits in a fixed box with room for hats, props and shoes, so the rows
/// line up.
struct BeanView: View {
    let pixel: CGFloat
    /// The part of Bean's grid drawn: left, top, width and height in cells.
    private let cells: (x: Int, y: Int, width: Int, height: Int)
    private let dressed: (x: Int, y: Int, grid: Wardrobe.Grid)

    init(seed: String?, pixel: CGFloat) {
        self.pixel = pixel
        if let seed {
            let look = Wardrobe.look(seed: seed)
            dressed = Wardrobe.dress(look.items, color: look.color)
            cells = (-3, -7, 24, 19)
        } else {
            dressed = Wardrobe.dress([])
            cells = (0, 0, 18, 10)
        }
    }

    var body: some View {
        let (cells, dressed, pixel) = (cells, dressed, pixel)
        Canvas { context, _ in
            for (row, line) in dressed.grid.enumerated() {
                for (column, color) in line.enumerated() {
                    guard let color else { continue }
                    let x = column - dressed.x - cells.x, y = row - dressed.y - cells.y
                    guard (0..<cells.width).contains(x), (0..<cells.height).contains(y) else { continue }
                    context.fill(Path(CGRect(x: CGFloat(x) * pixel, y: CGFloat(y) * pixel,
                                             width: pixel, height: pixel)),
                                 with: .color(Color(red: Double(color >> 16 & 0xFF) / 255,
                                                    green: Double(color >> 8 & 0xFF) / 255,
                                                    blue: Double(color & 0xFF) / 255)))
                }
            }
        }
        .frame(width: CGFloat(cells.width) * pixel, height: CGFloat(cells.height) * pixel)
    }
}
