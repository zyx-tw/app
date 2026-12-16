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
    #expect(board.tasks(in: .waiting).map(\.key) == ["o/r#5"])
    #expect(board.tasks(in: .working).map(\.key) == ["o/r#2"])
    #expect(board.tasks(in: .queued).map(\.key) == ["o/r#1", "o/r#3", "o/r#4"])
    #expect(board.waiting && board.done.first?.key == "o/r#9" && board.tasks[1].tab == "a")
    #expect(!RemoteBoard().waiting)
}

/// A task's name, when kilo-tasks gave it one, is what the list shows; a board written before names still reads,
/// and kilod passes the name on.
@Test func boardShowsNameElseTitle() throws {
    let file = """
    {"at": 1, "tasks": [
      {"key": "o/r#1", "title": "Player stuck when seek() fails", "name": "播放器：跳頁失敗後卡住", "url": "u", "state": "queued", "tab": null},
      {"key": "o/r#2", "title": "two", "url": "u", "state": "queued", "tab": null}
    ], "done": [{"key": "o/r#9", "title": "nine", "name": "已完成的事", "url": "u", "closed": 1}]}
    """
    let board = try JSONDecoder().decode(RemoteBoard.self, from: Data(file.utf8))
    #expect(board.tasks.map(\.shown) == ["播放器：跳頁失敗後卡住", "two"])
    #expect(board.done.first?.shown == "已完成的事")
    let again = try JSONDecoder().decode(RemoteBoard.self, from: JSONEncoder().encode(board))
    #expect(again == board && again.tasks[0].name == "播放器：跳頁失敗後卡住")
}

@Test func aTabWhoseTaskWaitsOnThePersonWaitsToo() {
    let board = RemoteBoard(tasks: [
        RemoteBoardTask(key: "o/r#1", title: "a", url: "u", state: "waiting", tab: "t1"),
        RemoteBoardTask(key: "o/r#2", title: "b", url: "u", state: "owned", tab: "t2"),
        RemoteBoardTask(key: "o/r#3", title: "c", url: "u", state: "failed", tab: "t3"),
    ])
    #expect(board.waits(on: "t1"))
    #expect(!board.waits(on: "t2"))
    #expect(!board.waits(on: "t3"))
    #expect(!board.waits(on: "t4"))
}
