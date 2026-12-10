import SwiftUI
import ZyxUI

/// What a tab does now, the same on the iPhone's sidebar and the Mac's.
public enum TabState: Sendable {
    case waiting, problem, limited, working, background, idle

    /// In a few words, for the row's label.
    public var words: String {
        switch self {
        case .waiting: "等你回覆"
        case .problem: "停下來了"
        case .limited: "額度用完，等恢復"
        case .working: "工作中"
        case .background: "背景工作中"
        case .idle: "閒置"
        }
    }
}

/// A tab's state as a symbol to the right of its name: one that moves while Claude works, the accent pulsing when it
/// waits on the person, still when idle.
public struct TabStateIcon: View {
    let state: TabState

    public init(_ state: TabState) { self.state = state }

    public var body: some View {
        Group {
            switch state {
            case .waiting:
                Image(systemName: "exclamationmark.bubble.fill")
                    .foregroundStyle(Color.accentColor)
                    .symbolEffect(.pulse, options: .repeating, isActive: ChatMetrics.stateIconMoves)
            case .problem:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .limited:
                Image(systemName: "hourglass").foregroundStyle(.secondary)
            case .working, .background:
                Image(systemName: "ellipsis")
                    .foregroundStyle(state == .working ? .primary : .secondary)
                    .symbolEffect(.variableColor.iterative, options: .repeating, isActive: ChatMetrics.stateIconMoves)
            case .idle:
                Image(systemName: "moon.zzz").foregroundStyle(.secondary)
            }
        }
        .frame(width: Control.icon)
        .accessibilityHidden(true)
    }
}
