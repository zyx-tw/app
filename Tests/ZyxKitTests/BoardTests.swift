import Foundation
import Testing
@testable import ZyxKit

@Test func boardRouteIsOneGet() {
    #expect(RemoteRoute(method: "GET", path: "/board") == .board)
    #expect(RemoteRoute(method: "POST", path: "/board") == nil)
    #expect(RemoteRoute(method: "GET", path: "/board/1") == nil)
}

/// The board as kilo-tasks writes it: a task with no tab has `"tab": null`, and an empty detail.
@Test func boardReadsKiloTasksFile() throws {
    let file = """
    {"at": 1797049800.5, "tasks": [
      {"key": "o/r#1", "title": "one", "url": "https://github.com/o/r/issues/1", "state": "queued", "detail": "", "tab": null},
      {"key": "o/r#2", "title": "two", "url": "https://github.com/o/r/issues/2", "state": "owned", "detail": "tab a", "tab": "a"},
      {"key": "o/r#3", "title": "three", "url": "u", "state": "failed", "detail": "2 tabs lost", "tab": null},
      {"key": "o/r#4", "title": "four", "url": "u", "state": "blocked", "detail": "by o/r#1", "tab": null},
      {"key": "o/r#5", "title": "five", "url": "u", "state": "waiting", "detail": "", "tab": "b"}
    ], "done": [{"key": "o/r#9", "title": "nine", "url": "u", "closed": 1797040000}]}
    """
    let board = try JSONDecoder().decode(RemoteBoard.self, from: Data(file.utf8))
    #expect(board.tasks(in: .waiting).map(\.key) == ["o/r#3", "o/r#5"])
    #expect(board.tasks(in: .working).map(\.key) == ["o/r#2"])
    #expect(board.tasks(in: .queued).map(\.key) == ["o/r#1", "o/r#4"])
    #expect(board.waiting && board.done.first?.key == "o/r#9" && board.tasks[1].tab == "a")
    #expect(!RemoteBoard().waiting)
}
