import Foundation
import Testing
@testable import ZyxKit

private let until = 1_797_000_600.0
private let id = "6D98CE27-919E-43AC-A012-567C62F3ACC9"

private func job(_ json: String) throws -> ContactJob {
    try JSONDecoder().decode(ContactJob.self, from: Data(json.utf8))
}

@Test func contactRoutesTakeNoMore() {
    #expect(RemoteRoute(method: "GET", path: "/contacts") == .contacts)
    #expect(RemoteRoute(method: "POST", path: "/contacts") == .contactsDone)
    #expect(RemoteRoute(method: "DELETE", path: "/contacts") == nil)
    #expect(RemoteRoute(method: "GET", path: "/contacts/1") == nil)
    let body = "POST /contacts HTTP/1.1\r\nContent-Length: \(RemoteRequest.limit * 40)\r\n\r\n"
    #expect(RemoteRequest.total(of: Data(body.utf8)) != nil)
    let long = "POST /contacts HTTP/1.1\r\nContent-Length: \(ContactResults.limit + 1)\r\n\r\n"
    #expect(RemoteRequest.read(Data(long.utf8)) == .bad)
}

/// The jobs as `kilo-contacts` writes them (`json.dumps(..., sort_keys=True)`).
@Test func theJobsKiloContactsWritesAreValid() throws {
    #expect(try job("""
    {"id": "\(id)", "limit": 500, "offset": 0, "op": "list", "until": \(until)}
    """).valid)
    #expect(try job("""
    {"id": "\(id)", "op": "search", "query": "test1@example.com", "until": \(until)}
    """).valid)
    #expect(try job("""
    {"geocode": true, "id": "\(id)", "item": "ABC:ABPerson", "op": "get", "until": \(until)}
    """).valid)
    #expect(try job("""
    {"fields": {"emails": [{"label": "work", "value": "test1@example.com"}], "familyName": "test:", "givenName": "測試"}, "id": "\(id)", "op": "add", "until": \(until)}
    """).valid)
    #expect(try job("""
    {"fields": {"birthday": "--03-14", "jobTitle": "碩士生", "profiles": [{"service": "GitHub", "username": "test-user"}]}, "id": "\(id)", "item": "ABC:ABPerson", "op": "fill", "until": \(until)}
    """).valid)
    #expect(try job("""
    {"clear": ["jobTitle"], "fields": {"familyName": "test: 改"}, "id": "\(id)", "item": "ABC:ABPerson", "op": "change", "remove": {"phones": [{"value": "0912-000-111"}]}, "seen": "0123456789abcdef", "until": \(until)}
    """).valid)
    #expect(try job("""
    {"id": "\(id)", "item": "ABC:ABPerson", "op": "delete", "seen": "0123456789abcdef", "until": \(until)}
    """).valid)
}

@Test func eachContactOpCarriesOnlyItsOwn() {
    let base = ContactJob(id: id, op: .fill, until: until, item: "A", fields: ContactFields(jobTitle: "x"))
    #expect(base.valid)
    var bad = base; bad.seen = "0123456789abcdef"  // A fill needs no card: it only adds.
    #expect(!bad.valid)
    bad = base; bad.clear = [.jobTitle]  // Emptying is a change.
    #expect(!bad.valid)
    bad = base; bad.fields = ContactFields()
    #expect(!bad.valid)
    bad = base; bad.op = .change  // A change names the card as Kilo saw it.
    #expect(!bad.valid)
    bad.seen = "0123456789abcdef"
    #expect(bad.valid)
    bad.clear = [.jobTitle]  // Set and emptied at once.
    #expect(!bad.valid)
    bad = base; bad.op = .delete; bad.fields = nil
    #expect(!bad.valid)
    bad.seen = "NOT-A-DIGEST-123"
    #expect(!bad.valid)
    let add = ContactJob(id: id, op: .add, until: until, fields: ContactFields(jobTitle: "x"))
    #expect(!add.valid)  // A new contact has a name or an organization.
    let list = ContactJob(id: id, op: .list, until: until, offset: 0, limit: ContactBook.page + 1)
    #expect(!list.valid)
    #expect(!ContactJob(id: "x", op: .list, until: until, offset: 0, limit: 1).valid)
}

@Test func contactFieldsAreChecked() {
    func fill(_ fields: ContactFields) -> Bool {
        ContactJob(id: id, op: .fill, until: until, item: "A", fields: fields).valid
    }
    #expect(fill(ContactFields(birthday: "2001-03-14")))
    #expect(!fill(ContactFields(birthday: "2001-13-14")))
    #expect(!fill(ContactFields(birthday: "14/03")))
    #expect(fill(ContactFields(phones: [ContactValue(value: "+886 912 000 111")])))
    #expect(!fill(ContactFields(phones: [ContactValue(value: "call me")])))
    #expect(!fill(ContactFields(emails: [ContactValue(value: "no mail")])))
    #expect(!fill(ContactFields(jobTitle: "a\nb")))
    #expect(!fill(ContactFields(addresses: [ContactAddress(label: "home")])))
    #expect(!fill(ContactFields(addresses: [ContactAddress(city: "新竹市", latitude: 24.0)])))
    let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
    #expect(fill(ContactFields(photo: png)))
    #expect(!fill(ContactFields(photo: Data("not a picture".utf8).base64EncodedString())))
    #expect(!fill(ContactFields(photo: Data(count: ContactBook.photoLimit + 1).base64EncodedString())))
}

@Test func aCardsDigestFollowsItsFieldsAlone() {
    let card = ContactCard(id: "A", givenName: "測試", phones: [ContactValue(label: "mobile", value: "0912")]).digested()
    #expect(ContactBook.isDigest(card.digest))
    var moved = card; moved.id = "B"
    #expect(moved.digested().digest == card.digest)
    var placed = card; placed.addresses = [ContactAddress(city: "新竹市")]
    var mapped = placed; mapped.addresses = [ContactAddress(city: "新竹市", latitude: 24.8, longitude: 121.0)]
    #expect(placed.digested().digest == mapped.digested().digest)
    var other = card; other.jobTitle = "碩士生"
    #expect(other.digested().digest != card.digest)
    #expect(ContactBook.fnv(Data()) == "cbf29ce484222325")
}

@Test func contactAnswersAreBounded() {
    let done = ContactDone(job: id, ok: true, cards: Array(repeating: ContactCard(id: "A"), count: ContactBook.page + 1))
    #expect(!ContactResults(done: [done]).valid)
    #expect(!ContactResults(done: [ContactDone(job: id, ok: true, error: .refused)]).valid)
    #expect(ContactResults(done: [ContactDone(job: id, ok: false, error: .occupied)]).valid)
}
