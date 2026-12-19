import Foundation
import Testing
@testable import ZyxKit

private let until = 1_797_000_600.0
private let id = "6D98CE27-919E-43AC-A012-567C62F3ACC9"
private let item = "3F2504E0-4F89-11D3-9A0C-0305E82C3301/L0/001"

private func job(_ json: String) throws -> PhotoJob {
    try JSONDecoder().decode(PhotoJob.self, from: Data(json.utf8))
}

@Test func photoRoutesTakeNoMore() {
    #expect(RemoteRoute(method: "GET", path: "/photos") == .photos)
    #expect(RemoteRoute(method: "POST", path: "/photos") == .photosDone)
    #expect(RemoteRoute(method: "DELETE", path: "/photos") == nil)
    #expect(RemoteRoute(method: "GET", path: "/photos/1") == nil)
    let body = "POST /photos HTTP/1.1\r\nContent-Length: \(PhotoResults.limit)\r\n\r\n"
    #expect(RemoteRequest.total(of: Data(body.utf8)) != nil)
    let long = "POST /photos HTTP/1.1\r\nContent-Length: \(PhotoResults.limit + 1)\r\n\r\n"
    #expect(RemoteRequest.read(Data(long.utf8)) == .bad)
}

/// The jobs as `kilo-photos` writes them (`json.dumps(..., sort_keys=True)`).
@Test func theJobsKiloPhotosWritesAreValid() throws {
    #expect(try job(#"{"id": "\#(id)", "op": "albums", "until": \#(until)}"#).valid)
    #expect(try job("""
    {"from": 1777564800.0, "id": "\(id)", "kind": "photo", "limit": 50, "offset": 0, "op": "search", "to": 1777651200.0, "until": \(until)}
    """).valid)
    #expect(try job("""
    {"album": "A1/L0/040", "id": "\(id)", "limit": 50, "meters": 150, "near": {"latitude": 24.787, "longitude": 120.9971}, "offset": 50, "op": "search", "until": \(until)}
    """).valid)
    #expect(try job("""
    {"id": "\(id)", "limit": 50, "meters": 2000, "offset": 0, "op": "search", "until": \(until), "where": "新竹"}
    """).valid)
    #expect(try job(#"{"id": "\#(id)", "item": "\#(item)", "op": "look", "size": 1568, "until": \#(until)}"#).valid)
    #expect(try job(#"{"album": "A1/L0/040", "id": "\#(id)", "items": ["\#(item)"], "op": "add", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "op": "make", "title": "test: 相簿", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "items": ["\#(item)"], "op": "make", "title": "旅行", "until": \#(until)}"#).valid)
}

@Test func eachPhotoOpCarriesOnlyItsOwn() {
    let search = PhotoJob(id: id, op: .search, until: until, offset: 0, limit: 50)
    #expect(search.valid)
    var bad = search; bad.limit = PhotoLibrary.page + 1
    #expect(!bad.valid)
    bad = search; bad.meters = 500  // A distance with no place.
    #expect(!bad.valid)
    bad = search; bad.near = PhotoPoint(latitude: 25, longitude: 121); bad.where = "台北"  // 2 places.
    #expect(!bad.valid)
    bad = search; bad.near = PhotoPoint(latitude: 91, longitude: 0)
    #expect(!bad.valid)
    bad = search; bad.from = 1_800_000_000; bad.to = 1_700_000_000
    #expect(!bad.valid)
    bad = search; bad.title = "x"  // A title is make's.
    #expect(!bad.valid)
    let look = PhotoJob(id: id, op: .look, until: until, item: item, size: 1024)
    #expect(look.valid)
    bad = look; bad.size = 4000
    #expect(!bad.valid)
    bad = look; bad.offset = 0
    #expect(!bad.valid)
    let add = PhotoJob(id: id, op: .add, until: until, album: "A", items: [item])
    #expect(add.valid)
    bad = add; bad.items = [item, item]
    #expect(!bad.valid)
    bad = add; bad.items = []
    #expect(!bad.valid)
    bad = add; bad.album = nil
    #expect(!bad.valid)
    let make = PhotoJob(id: id, op: .make, until: until, title: "test: 相簿")
    #expect(make.valid)
    bad = make; bad.album = "A"  // A make names no album: it makes one.
    #expect(!bad.valid)
    bad = make; bad.title = " "
    #expect(!bad.valid)
    bad = make; bad.id = "not a uuid"
    #expect(!bad.valid)
}

@Test func anAnswerCarriesOnlyAJPEGUnderTheLimit() {
    var done = PhotoDone(job: id, ok: true, picture: Data([0xFF, 0xD8, 0xFF, 0xE0]).base64EncodedString())
    #expect(PhotoResults(done: [done]).valid)
    done.picture = Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString()
    #expect(!done.valid)
    done.picture = Data([0xFF, 0xD8, 0xFF] + [UInt8](repeating: 0, count: PhotoLibrary.pictureLimit)).base64EncodedString()
    #expect(!done.valid)
    #expect(!PhotoDone(job: id, ok: false, error: .refused, picture: Data([0xFF, 0xD8, 0xFF]).base64EncodedString()).valid)
    #expect(!PhotoDone(job: id, ok: true, error: .refused).valid)
    #expect(!PhotoResults(done: []).valid)
}

@Test func metresAlongTheEarth() {
    let a = PhotoPoint(latitude: 25.0330, longitude: 121.5654)
    #expect(a.metres(to: a) == 0)
    // About 0.01 degree of latitude is 1.11 km.
    #expect(abs(a.metres(to: PhotoPoint(latitude: 25.0430, longitude: 121.5654)) - 1112) < 5)
}
