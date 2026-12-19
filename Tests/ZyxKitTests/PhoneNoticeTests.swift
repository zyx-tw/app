import Foundation
import Testing
@testable import ZyxKit

@Test func wakeRouteTakesACount() {
    #expect(RemoteRoute(method: "GET", path: "/wake?after=3") == .wake(3))
    #expect(RemoteRoute(method: "GET", path: "/wake") == .wake(-1))
    #expect(RemoteRoute(method: "GET", path: "/wake?after=-5") == .wake(-1))
    #expect(RemoteRoute(method: "POST", path: "/wake") == nil)
}

@Test func aBatchOfOneKindIsOneLine() throws {
    let notice = try #require(PhoneNotice.of([PhoneDid(.music, .put, count: 2), PhoneDid(.music, .put)]))
    #expect(notice.title == "把 3 首歌加進播放清單")
    #expect(notice.body == "")
    #expect(notice.thread == "kilo-music")
    #expect(notice.symbol == "music.note")
    #expect(!notice.fleeting)
}

@Test func changesLeadAndReadsFollow() throws {
    let notice = try #require(PhoneNotice.of([PhoneDid(.contacts, .read), PhoneDid(.contacts, .fill, count: 4),
                                              PhoneDid(.reminders, .add)]))
    #expect(notice.title == "幫 4 位聯絡人補上資料")
    #expect(notice.body == "也新增一則提醒，也查了通訊錄")
    #expect(notice.thread == "kilo-contacts")
    #expect(notice.from == "通訊錄")
    #expect(notice.line == "幫 4 位聯絡人補上資料，也新增一則提醒，也查了通訊錄")
}

@Test func onlyReadingIsFleeting() throws {
    let notice = try #require(PhoneNotice.of([PhoneDid(.contacts, .read), PhoneDid(.contacts, .read)]))
    #expect(notice.title == "查了通訊錄")
    #expect(notice.fleeting)
}

@Test func failuresAreCountedNeverHidden() throws {
    let notice = try #require(PhoneNotice.of([PhoneDid(.contacts, .change, ok: false)]))
    #expect(notice.title == "有一件沒做成")
    #expect(!notice.fleeting)
    let mixed = try #require(PhoneNotice.of([PhoneDid(.calendar, .add), PhoneDid(.calendar, .add, ok: false)]))
    #expect(mixed.title == "排進一個行程")
    #expect(mixed.body == "有一件沒做成，原因在 Kilo 那裡")
    #expect(mixed.line == "排進一個行程。有一件沒做成，原因在 Kilo 那裡")
    #expect(PhoneNotice.of([]) == nil)
}

@Test func theWordsNameNoOne() {
    for kind in PhoneDid.Kind.allCases {
        for act in [PhoneDid.Act.read, .add, .fill, .change, .undo, .finish, .make, .put, .play, .pause] {
            let words = PhoneNotice.words(PhoneDid(kind, act, count: 2))
            #expect(!words.isEmpty)
            #expect(words.count < 20)
        }
    }
}
