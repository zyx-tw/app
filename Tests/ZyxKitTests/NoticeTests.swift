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

@Test func aMessageIsItsFilesThenOnePasteThenReturn() {
    #expect(Notice.load(into: Notice.buffer(1)) == ["load-buffer", "-b", "zyx-remote-1", "-"])
    #expect(Notice.message(files: 1, words: true, to: "%7") == [
        ["paste-buffer", "-p", "-r", "-d", "-b", "zyx-remote-0", "-t", "%7"],
        ["send-keys", "-t", "%7", "-l", " "],
        ["paste-buffer", "-p", "-r", "-d", "-b", "zyx-remote-1", "-t", "%7"],
        ["send-keys", "-t", "%7", "Enter"],
    ])
    #expect(Notice.message(files: 0, words: true, to: "%7").count == 2)
    #expect(Notice.message(files: 2, words: false, to: "%7").last == ["send-keys", "-t", "%7", "Enter"])
    #expect(Notice.newTab(in: "main", at: "/x", behind: true).prefix(2) == ["new-window", "-d"])
}

@Test func aGuardedCommandChecksAndActsInOneCall() throws {
    let press = try #require(Notice.guarded([Notice.press(.enter, in: "%3")], in: "%3", running: "2.1.332"))
    #expect(press == ["if-shell", "-F", "-t", "%3",
                      "#{&&:#{&&:#{==:#{pane_in_mode},0},#{==:#{pane_current_command},2.1.332}},#{&&:#{==:#{pane_input_off},0},#{==:#{synchronize-panes},0}}}",
                      "'send-keys' '-t' '%3' 'Enter'", "select-pane -t %999999999"])
    let say = try #require(Notice.guarded(Notice.message(files: 1, words: false, to: "%3"), in: "%3", running: "claude", bracketed: true))
    #expect(say[4].contains("#{==:#{bracket_paste_flag},1}"))
    #expect(say[5] == "'paste-buffer' '-p' '-r' '-d' '-b' 'zyx-remote-0' '-t' '%3' ; 'send-keys' '-t' '%3' '-l' ' ' ; 'send-keys' '-t' '%3' 'Enter'")
}

@Test func aGuardRefusesWhatItCannotQuote() {
    let enter = [Notice.press(.enter, in: "%3")]
    #expect(Notice.guarded(enter, in: "main:1", running: "claude") == nil)
    #expect(Notice.guarded(enter, in: "%3\n", running: "claude") == nil)
    #expect(Notice.guarded(enter, in: "%3", running: "a,b") == nil)
    #expect(Notice.guarded(enter, in: "%3", running: "x}") == nil)
    #expect(Notice.guarded(enter, in: "%3", running: "") == nil)
    #expect(Notice.guarded([["send-keys", "-l", "it's"]], in: "%3", running: "claude") == nil)
    #expect(Notice.guarded([["send-keys", "-l", "a\nb"]], in: "%3", running: "claude") == nil)
    #expect(Notice.guarded([], in: "%3", running: "claude") == nil)
}
