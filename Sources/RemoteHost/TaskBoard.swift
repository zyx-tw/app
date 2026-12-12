import Foundation
import ZyxKit

/// The task list, read from kilo-tasks' `board.json` (its state folder: `KILO_TASKS_STATE`, else
/// `~/.local/state/kilo-tasks`). kilo-tasks writes it each tick and at once on `task_wait` and `task_done`; each read
/// here adds the tab that owns a task as it is now, so a tab's state needs no tick to show.
public enum TaskBoard {
    static var file: URL {
        let folder = ProcessInfo.processInfo.environment["KILO_TASKS_STATE"].flatMap { $0.isEmpty ? nil : $0 }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/kilo-tasks").path
        return URL(fileURLWithPath: folder).appendingPathComponent("board.json")
    }

    /// An empty board when kilo-tasks never wrote one.
    public static func read() -> RemoteBoard {
        guard let data = try? Data(contentsOf: file), var board = try? JSONDecoder().decode(RemoteBoard.self, from: data)
        else { return RemoteBoard() }
        for i in board.tasks.indices {
            board.tasks[i].session = board.tasks[i].tab.flatMap { Headless.shared.session($0) }
        }
        return board
    }
}
