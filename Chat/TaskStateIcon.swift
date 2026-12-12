import SwiftUI
#if canImport(ZyxKit)
// The iPhone app compiles ZyxKit's files into itself; the Mac takes the module.
import ZyxKit
#endif
import ZyxUI

/// The state on the right of a task's row, the same in the iPhone's task list and the Mac's column: the owning tab's
/// own icon (`tab`, its `TabState`), else one for the task's state; a check for a task closed today.
public struct TaskStateIcon: View {
    let task: RemoteBoardTask?
    let tab: TabState?

    /// An open task; `tab` is the state of the tab that owns it, when there is one.
    public init(_ task: RemoteBoardTask, tab: TabState?) {
        self.task = task
        self.tab = tab
    }

    /// A task closed today.
    public init() {
        task = nil
        tab = nil
    }

    public var body: some View {
        if let task {
            if task.state == "failed" {
                TabStateIcon(.problem)
            } else if task.group == .waiting {
                TabStateIcon(.waiting)
            } else if let tab {
                TabStateIcon(tab)
            } else {
                Image(systemName: task.state == "queued" ? "clock" : "pause.circle")
                    .foregroundStyle(.secondary)
                    .frame(width: Control.icon)
                    .accessibilityHidden(true)
            }
        } else {
            Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.secondary)
                .frame(width: Control.icon)
                .accessibilityHidden(true)
        }
    }

    /// The same in words, for VoiceOver.
    public static func words(_ task: RemoteBoardTask?, tab: TabState?) -> String {
        guard let task else { return "今天完成" }
        switch task.state {
        case "waiting": return "等你"
        case "failed": return "分頁停了 2 次，等你決定"
        case "owned": return tab?.words ?? "進行中"
        case "blocked": return "被其他工單擋住"
        case "held": return "案件表處理中"
        default: return "排隊中"
        }
    }
}
