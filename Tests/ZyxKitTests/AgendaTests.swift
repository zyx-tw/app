import Foundation
import Testing
@testable import ZyxKit

private let now = 1_797_000_000.0
private let id = "6D98CE27-919E-43AC-A012-567C62F3ACC9"

private func job(_ json: String) throws -> AgendaJob {
    try JSONDecoder().decode(AgendaJob.self, from: Data(json.utf8))
}

@Test func agendaRoutesTakeNoMore() {
    #expect(RemoteRoute(method: "GET", path: "/agenda") == .agenda)
    #expect(RemoteRoute(method: "POST", path: "/agenda") == .agendaDone)
    #expect(RemoteRoute(method: "DELETE", path: "/agenda") == nil)
    #expect(RemoteRoute(method: "GET", path: "/agenda/1") == nil)
}

@Test func onlyTheAnswersMayBeLong() {
    let body = "POST /agenda HTTP/1.1\r\nContent-Length: \(RemoteRequest.limit * 4)\r\n\r\n"
    #expect(RemoteRequest.total(of: Data(body.utf8)) != nil)
    let other = "POST /health/meals HTTP/1.1\r\nContent-Length: \(RemoteRequest.limit * 4)\r\n\r\n"
    #expect(RemoteRequest.read(Data(other.utf8)) == .bad)
}

/// The jobs as `kilo-agenda` writes them (`json.dumps(..., sort_keys=True)`; Python writes times as floats).
@Test func theJobsKiloAgendaWritesAreValid() throws {
    #expect(try job("""
    {"from": 1797000000.0, "id": "\(id)", "kind": "reminder", "op": "list", "to": 1797604800.0, "until": 1797000600.0}
    """).valid)
    #expect(try job("""
    {"completed": true, "from": 1797000000.0, "id": "\(id)", "kind": "reminder", "op": "list", "to": 1797604800.0, "until": 1797000600.0}
    """).valid)
    #expect(try job("""
    {"fields": {"allDay": true, "due": 1797696000.0, "title": "test: 買牛奶"}, "id": "\(id)", "kind": "reminder", "op": "add", "until": 1797086400.0}
    """).valid)
    #expect(try job("""
    {"fields": {"end": 1797584400.0, "location": "EC 517", "start": 1797579000.0, "title": "test: 讀書會"}, "id": "\(id)", "kind": "event", "op": "add", "until": 1797086400.0}
    """).valid)
    #expect(try job("""
    {"fields": {"completed": true}, "id": "\(id)", "item": "R-1:x/y", "kind": "reminder", "op": "edit", "seen": 1797000000.0, "until": 1797086400.0}
    """).valid)
    #expect(try job("""
    {"clear": ["notes"], "fields": {"allDay": false, "start": 1797584400.0, "title": "test: 讀書會 2"}, "id": "\(id)", "item": "E-1", "kind": "event", "op": "edit", "seen": 1797000100.0, "until": 1797086400.0}
    """).valid)
}

@Test func eachOpCarriesOnlyItsOwn() {
    let list = AgendaJob(id: id, kind: .event, op: .list, until: now + 600, from: now, to: now + 86_400)
    #expect(list.valid)
    var bad = list; bad.id = "R-1"
    #expect(!bad.valid)
    bad = list; bad.to = now - 1
    #expect(!bad.valid)
    bad = list; bad.to = now + 400 * 86_400
    #expect(!bad.valid)
    bad = list; bad.completed = true  // Completed belongs to reminders.
    #expect(!bad.valid)
    bad = list; bad.item = "E-1"
    #expect(!bad.valid)

    let add = AgendaJob(id: id, kind: .event, op: .add, until: now + 86_400,
                        fields: AgendaFields(title: "test", start: now, end: now + 3600))
    #expect(add.valid)
    bad = add; bad.fields?.end = nil
    #expect(!bad.valid)
    bad = add; bad.fields?.end = now - 1
    #expect(!bad.valid)
    bad = add; bad.fields?.due = now
    #expect(!bad.valid)
    bad = add; bad.fields?.title = nil
    #expect(!bad.valid)
    bad = add; bad.fields?.title = "a\nb"
    #expect(!bad.valid)
    bad = add; bad.fields?.location = String(repeating: "x", count: 201)
    #expect(!bad.valid)
    bad = add; bad.kind = .reminder  // A reminder has no start or end.
    #expect(!bad.valid)
    bad = add; bad.clear = [.notes]
    #expect(!bad.valid)

    let edit = AgendaJob(id: id, kind: .reminder, op: .edit, until: now + 86_400, item: "R-1", seen: now,
                         fields: AgendaFields(completed: true))
    #expect(edit.valid)
    bad = edit; bad.item = nil
    #expect(!bad.valid)
    bad = edit; bad.item = "R 1"
    #expect(!bad.valid)
    bad = edit; bad.fields = nil  // Nothing to change.
    #expect(!bad.valid)
    bad = edit; bad.fields = AgendaFields(title: "")  // A title is never emptied.
    #expect(!bad.valid)
    bad = edit; bad.fields = nil; bad.clear = [.due]
    #expect(bad.valid)
    bad = edit; bad.fields = AgendaFields(due: now); bad.clear = [.due]  // Set or cleared, not both.
    #expect(!bad.valid)
    bad = edit; bad.fields = nil; bad.clear = [.notes, .notes]
    #expect(!bad.valid)
    bad = edit; bad.kind = .event; bad.fields = nil; bad.clear = [.due]  // An event has no due date.
    #expect(!bad.valid)
    bad = edit; bad.seen = .infinity
    #expect(!bad.valid)
}

@Test func answersCarryNoWordsInTheirErrors() throws {
    let ok = AgendaDone(job: id, ok: true, items: [AgendaItem(id: "R-1", kind: .reminder, title: "test", list: "提醒事項")])
    #expect(AgendaResults(done: [ok]).valid)
    #expect(!AgendaResults(done: []).valid)
    #expect(!AgendaResults(done: [AgendaDone(job: id, ok: false)]).valid)
    #expect(!AgendaResults(done: [AgendaDone(job: id, ok: true, error: .changed)]).valid)
    #expect(AgendaResults(done: [AgendaDone(job: id, ok: false, error: .notAllowed)]).valid)
    // An error is one of the fixed words, never free text.
    let free = #"{"done": [{"job": "\#(id)", "ok": false, "error": "買牛奶 failed"}]}"#
    #expect((try? JSONDecoder().decode(AgendaResults.self, from: Data(free.utf8))) == nil)
    let coded = try JSONEncoder().encode(AgendaDone(job: id, ok: false, error: .notAllowed))
    #expect(String(decoding: coded, as: UTF8.self).contains("\"not_allowed\""))
}
