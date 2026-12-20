import Foundation
import Testing
@testable import ZyxKit

private let until = 1_797_000_600.0
private let id = "6D98CE27-919E-43AC-A012-567C62F3ACC9"

private func job(_ json: String) throws -> MusicJob {
    try JSONDecoder().decode(MusicJob.self, from: Data(json.utf8))
}

@Test func musicRoutesTakeNoMore() {
    #expect(RemoteRoute(method: "GET", path: "/music") == .music)
    #expect(RemoteRoute(method: "POST", path: "/music") == .musicDone)
    #expect(RemoteRoute(method: "DELETE", path: "/music") == nil)
    #expect(RemoteRoute(method: "GET", path: "/music/1") == nil)
    let body = "POST /music HTTP/1.1\r\nContent-Length: \(MusicResults.limit)\r\n\r\n"
    #expect(RemoteRequest.total(of: Data(body.utf8)) != nil)
    let long = "POST /music HTTP/1.1\r\nContent-Length: \(MusicResults.limit + 1)\r\n\r\n"
    #expect(RemoteRequest.read(Data(long.utf8)) == .bad)
}

/// The jobs as `kilo-music` writes them (`json.dumps(..., sort_keys=True)`).
@Test func theJobsKiloMusicWritesAreValid() throws {
    #expect(try job(#"{"id": "\#(id)", "limit": 50, "offset": 0, "op": "songs", "sort": "title", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "limit": 1, "offset": 1, "op": "songs", "sort": "count", "text": "晴天", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "limit": 500, "offset": 0, "op": "playlists", "sort": "played", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "limit": 50, "offset": 0, "op": "tracks", "playlist": "p.MINE", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "items": ["i.SONG1", "i.SONG2"], "op": "add", "playlist": "p.MINE", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "name": "test: 清單", "op": "make", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "items": ["i.SONG3"], "name": "跑步", "op": "make", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "op": "play", "song": "i.SONG1", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "op": "play", "playlist": "p.MINE", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "op": "play", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "op": "pause", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "op": "now", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "limit": 25, "offset": 25, "op": "search", "text": "Kroi", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "items": ["1567376744", "i.SONG1"], "op": "play", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "items": ["1567376744"], "op": "add", "playlist": "p.MINE", "until": \#(until)}"#).valid)
    #expect(try job(#"{"id": "\#(id)", "op": "play", "song": "1567376744", "until": \#(until)}"#).valid)
}

@Test func aCatalogSearchAndAQueueCarryOnlyTheirOwn() {
    let search = MusicJob(id: id, op: .search, until: until, text: "落日飛車", offset: 0, limit: 10)
    #expect(search.valid)
    var bad = search; bad.limit = MusicShelf.catalogPage + 1  // Apple Music's page is 25.
    #expect(!bad.valid)
    bad = search; bad.text = nil
    #expect(!bad.valid)
    bad = search; bad.sort = .title  // The catalog has its own order.
    #expect(!bad.valid)
    bad = search; bad.items = ["1"]
    #expect(!bad.valid)
    let queue = MusicJob(id: id, op: .play, until: until, items: ["1", "2", "i.A"])
    #expect(queue.valid)
    bad = queue; bad.song = "3"  // Songs or a song, not both.
    #expect(!bad.valid)
    bad = queue; bad.playlist = "p.MINE"
    #expect(!bad.valid)
    bad = queue; bad.items = ["1", "1"]
    #expect(!bad.valid)
    bad = MusicJob(id: id, op: .pause, until: until, items: ["1"])
    #expect(!bad.valid)
    #expect(MusicShelf.isCatalog("1567376744"))
    #expect(!MusicShelf.isCatalog("i.1567376744"))
    #expect(!MusicShelf.isCatalog("p.MINE"))
    #expect(!MusicShelf.isCatalog(""))
    #expect(!MusicShelf.isCatalog("١٢٣"))  // Digits of another script are no catalog id.
}

@Test func eachMusicOpCarriesOnlyItsOwn() {
    let songs = MusicJob(id: id, op: .songs, until: until, offset: 0, limit: 50)
    #expect(songs.valid)
    var bad = songs; bad.limit = MusicShelf.page + 1
    #expect(!bad.valid)
    bad = songs; bad.offset = nil
    #expect(!bad.valid)
    bad = songs; bad.text = " "
    #expect(!bad.valid)
    bad = songs; bad.playlist = "p.MINE"  // A playlist is tracks', add's and play's.
    #expect(!bad.valid)
    let lists = MusicJob(id: id, op: .playlists, until: until, sort: .count, offset: 0, limit: 50)
    #expect(!lists.valid)  // A playlist has no play count to sort by.
    bad = lists; bad.sort = .played
    #expect(bad.valid)
    bad.text = "x"
    #expect(!bad.valid)
    let tracks = MusicJob(id: id, op: .tracks, until: until, offset: 0, limit: 50, playlist: "p.MINE")
    #expect(tracks.valid)
    bad = tracks; bad.playlist = nil
    #expect(!bad.valid)
    let add = MusicJob(id: id, op: .add, until: until, playlist: "p.MINE", items: ["i.A"])
    #expect(add.valid)
    bad = add; bad.items = ["i.A", "i.A"]
    #expect(!bad.valid)
    bad = add; bad.items = []
    #expect(!bad.valid)
    bad = add; bad.items = (0...MusicShelf.itemsMost).map { "i.\($0)" }
    #expect(!bad.valid)
    bad = add; bad.offset = 0
    #expect(!bad.valid)
    let make = MusicJob(id: id, op: .make, until: until, name: "test: 清單")
    #expect(make.valid)
    bad = make; bad.playlist = "p.MINE"  // A make names no playlist: it makes one.
    #expect(!bad.valid)
    bad = make; bad.name = nil
    #expect(!bad.valid)
    let play = MusicJob(id: id, op: .play, until: until, song: "i.A")
    #expect(play.valid)
    bad = play; bad.playlist = "p.MINE"  // A song or a playlist, not both.
    #expect(!bad.valid)
    bad = play; bad.song = "i.\u{7}"
    #expect(!bad.valid)
    bad = MusicJob(id: id, op: .pause, until: until, song: "i.A")
    #expect(!bad.valid)
    bad = MusicJob(id: "not a uuid", op: .now, until: until)
    #expect(!bad.valid)
    bad = MusicJob(id: id, op: .now, until: 12)
    #expect(!bad.valid)
}

@Test func aMusicAnswerIsChecked() {
    #expect(MusicResults(done: [MusicDone(job: id, ok: true, now: MusicNow(state: "playing"))]).valid)
    #expect(!MusicResults(done: []).valid)
    #expect(!MusicDone(job: id, ok: true, error: .refused).valid)
    #expect(!MusicDone(job: id, ok: false).valid)
    let many = (0...MusicShelf.page).map { MusicSong(id: "i.\($0)", title: "x") }
    #expect(!MusicDone(job: id, ok: true, songs: many).valid)
}
