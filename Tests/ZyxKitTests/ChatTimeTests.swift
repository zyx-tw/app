import Foundation
import Testing
@testable import ZyxKit

private let minute: Double = 60 * 1000
private let start: Double = 1_796_000_000_000

private func row(_ id: String, _ role: RemoteMessage.Role, _ minutes: Double?) -> RemoteMessage {
    RemoteMessage(id: id, role: role, text: id, at: minutes.map { start + $0 * minute })
}

@Test func aTimeLineComesFirstAndAfterAPause() {
    let rows = [row("a", .user, 0), row("b", .assistant, 1), row("c", .user, 20)]
    #expect(ChatTime.before(rows) == [.time(start), .apart, .time(start + 20 * minute)])
}

@Test func theSameSideRightAfterSitsClose() {
    let rows = [row("a", .user, 0), row("b", .user, 1), row("c", .assistant, 1), row("d", .assistant, 2)]
    #expect(ChatTime.before(rows) == [.time(start), .close, .apart, .close])
}

@Test func theSameSideAWhileLaterSitsApart() {
    let rows = [row("a", .assistant, 0), row("b", .assistant, 5)]
    #expect(ChatTime.before(rows) == [.time(start), .apart])
}

@Test func aRowWithNoTimeBringsNoLine() {
    // A doing bubble after Kilo's words is close to them; after the person's message it is apart.
    let rows = [row("a", .user, 0), row("doing", .assistant, nil)]
    #expect(ChatTime.before(rows) == [.time(start), .apart])
    let more = [row("a", .assistant, 0), row("doing", .assistant, nil)]
    #expect(ChatTime.before(more) == [.time(start), .close])
    #expect(ChatTime.before([row("a", .user, nil), row("b", .user, nil)]) == [.first, .close])
}

@Test func aMarkSitsApartFromBothSides() {
    let rows = [row("a", .assistant, 0), row("n", .note, 0), row("b", .assistant, 0)]
    #expect(ChatTime.before(rows) == [.time(start), .apart, .apart])
}

@Test func theLabelSaysTheDayAsMessagesDoes() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Taipei")!
    func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Double {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!.timeIntervalSince1970 * 1000
    }
    let now = Date(timeIntervalSince1970: at(2026, 12, 6, 18, 0) / 1000)
    #expect(ChatTime.label(at(2026, 12, 6, 10, 32), now: now, calendar: calendar) == "今天上午 10:32")
    #expect(ChatTime.label(at(2026, 12, 5, 21, 4), now: now, calendar: calendar) == "昨天下午 9:04")
    #expect(ChatTime.label(at(2026, 12, 6, 0, 5), now: now, calendar: calendar) == "今天上午 12:05")
    #expect(ChatTime.label(at(2026, 12, 2, 12, 0), now: now, calendar: calendar) == "星期三下午 12:00")
    #expect(ChatTime.label(at(2026, 11, 1, 9, 0), now: now, calendar: calendar) == "11月1日上午 9:00")
    #expect(ChatTime.label(at(2025, 12, 1, 9, 0), now: now, calendar: calendar) == "2025年12月1日上午 9:00")
}
