import Foundation
import Testing
@testable import ZyxKit

@Test func noticeReadsTheHookURL() throws {
    var parts = URLComponents(string: "zyx://done")!
    parts.queryItems = [
        URLQueryItem(name: "pane", value: "%16"),
        URLQueryItem(name: "title", value: "zyx menu bar island"),
        URLQueryItem(name: "message", value: "Clawd is built.\n\nDetails"),
        URLQueryItem(name: "active", value: "0"),
    ]
    let notice = try #require(Notice(url: parts.url!))
    #expect(notice.title == "zyx menu bar island")
    #expect(notice.message == "Clawd is built.")
    #expect(!notice.active)
    #expect(notice.jump == [["select-window", "-t", "%16"], ["select-pane", "-t", "%16"]])
}

@Test func noticeRejectsOtherURLsAndPanes() {
    #expect(Notice(url: URL(string: "zyx://other?pane=%251")!) == nil)
    // A pane is "%" and digits only: it goes to tmux as an argument.
    #expect(Notice(url: URL(string: "zyx://done?pane=%25;rm")!) == nil)
    #expect(Notice(url: URL(string: "zyx://done?pane=%25")!) == nil)
    #expect(Notice(url: URL(string: "zyx://done?pane=%253")!)?.title == "Claude Code")
}

@Test func noticeHidesWhenItsWindowIsInFront() {
    let notice = Notice(url: URL(string: "zyx://done?pane=%253&active=1")!)!
    #expect(!notice.worthShowing(terminalInFront: true))
    #expect(notice.worthShowing(terminalInFront: false))
}

@Test func aNewTabGoesToTheAttachedSession() {
    #expect(Notice.home(sessions: "0\tside\n1\tmain\n") == "main")
    #expect(Notice.home(sessions: "0\tside\n0\tother\n") == "side")
    #expect(Notice.home(sessions: "") == nil)
    #expect(Notice.newTab(in: "main", at: "/Users/x")
        == ["new-window", "-t", "=main:", "-c", "/Users/x", "-P", "-F", "#{pane_id}"])
    #expect(Notice.type("claude", into: "%7")
        == [["send-keys", "-t", "%7", "-l", "claude"], ["send-keys", "-t", "%7", "Enter"]])
}

@Test func aMessageIsOnePasteThenReturn() {
    #expect(Notice.load == ["load-buffer", "-b", "zyx-remote", "-"])
    #expect(Notice.say(to: "%7") == [
        ["paste-buffer", "-p", "-r", "-d", "-b", "zyx-remote", "-t", "%7"],
        ["send-keys", "-t", "%7", "Enter"],
    ])
    #expect(Notice.newTab(in: "main", at: "/x", behind: true).prefix(2) == ["new-window", "-d"])
}
