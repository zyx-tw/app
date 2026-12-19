import Foundation
import Testing
@testable import ZyxKit

private let until = 1_797_000_600.0
private let id = "6D98CE27-919E-43AC-A012-567C62F3ACC9"
private let lamp = "22222222-2222-4222-8222-222222222222"
private let power = "33333333-3333-4333-8333-333333333333"
private let night = "44444444-4444-4444-8444-444444444444"

private func job(_ json: String) throws -> HomeKitJob {
    try JSONDecoder().decode(HomeKitJob.self, from: Data(json.utf8))
}

@Test func homeKitRoutesTakeNoMore() {
    #expect(RemoteRoute(method: "GET", path: "/homekit") == .homeKit)
    #expect(RemoteRoute(method: "POST", path: "/homekit") == .homeKitDone)
    #expect(RemoteRoute(method: "DELETE", path: "/homekit") == nil)
    #expect(RemoteRoute(method: "GET", path: "/homekit/1") == nil)
    let body = "POST /homekit HTTP/1.1\r\nContent-Length: \(HomeKitResults.limit)\r\n\r\n"
    #expect(RemoteRequest.total(of: Data(body.utf8)) != nil)
    let long = "POST /homekit HTTP/1.1\r\nContent-Length: \(HomeKitResults.limit + 1)\r\n\r\n"
    #expect(RemoteRequest.read(Data(long.utf8)) == .bad)
}

/// The jobs as `kilo-home` writes them (`json.dumps(..., sort_keys=True)`).
@Test func theJobsKiloHomeWritesAreValid() throws {
    #expect(try job(#"{"id": "\#(id)", "op": "list", "until": \#(until)}"#).valid)
    let set = try job(#"{"accessory": "\#(lamp)", "characteristic": "\#(power)", "id": "\#(id)", "op": "set", "until": \#(until), "value": true}"#)
    #expect(set.valid && set.value == .bool(true))
    let dim = try job(#"{"accessory": "\#(lamp)", "characteristic": "\#(power)", "id": "\#(id)", "op": "set", "until": \#(until), "value": 40}"#)
    #expect(dim.valid && dim.value == .number(40))
    #expect(try job(#"{"id": "\#(id)", "op": "scene", "scene": "\#(night)", "until": \#(until)}"#).valid)
}

@Test func eachHomeKitOpCarriesOnlyItsOwn() {
    let list = HomeKitJob(id: id, op: .list, until: until)
    #expect(list.valid)
    var bad = list; bad.scene = night
    #expect(!bad.valid)
    let set = HomeKitJob(id: id, op: .set, until: until, accessory: lamp, characteristic: power, value: .bool(true))
    #expect(set.valid)
    bad = set; bad.value = nil
    #expect(!bad.valid)
    bad = set; bad.characteristic = nil
    #expect(!bad.valid)
    bad = set; bad.accessory = "客廳燈"  // Ids only, never a name.
    #expect(!bad.valid)
    bad = set; bad.value = .number(.infinity)
    #expect(!bad.valid)
    bad = set; bad.scene = night
    #expect(!bad.valid)
    let scene = HomeKitJob(id: id, op: .scene, until: until, scene: night)
    #expect(scene.valid)
    bad = scene; bad.accessory = lamp
    #expect(!bad.valid)
    bad = scene; bad.scene = nil
    #expect(!bad.valid)
    bad = HomeKitJob(id: id, op: .list, until: 12)
    #expect(!bad.valid)
}

@Test func aHomeKitAnswerIsChecked() {
    let trait = HomeKitTrait(id: power, kind: "power", value: .bool(true), writable: true, format: "bool")
    let accessory = HomeKitAccessory(id: lamp, name: "test: 燈", room: "test: 客廳", reachable: true,
                                     services: [HomeKitService(name: "test: 燈", kind: "lightbulb", traits: [trait])])
    let home = HomeKitHome(id: night, name: "test: 家", primary: true, rooms: ["test: 客廳"], accessories: [accessory],
                           scenes: [HomeKitScene(id: id, name: "test: 晚安", kind: "user")])
    #expect(HomeKitResults(done: [HomeKitDone(job: id, ok: true, homes: [home])]).valid)
    // No home, or a home with no accessory, is an answer, not an error.
    #expect(HomeKitResults(done: [HomeKitDone(job: id, ok: true, homes: [])]).valid)
    #expect(HomeKitResults(done: [HomeKitDone(job: id, ok: false, error: .notAllowed)]).valid)
    #expect(!HomeKitResults(done: []).valid)
    #expect(!HomeKitDone(job: id, ok: true, error: .refused).valid)
    #expect(!HomeKitDone(job: id, ok: false).valid)
    var odd = home; odd.accessories[0].id = "AA:BB"
    #expect(!HomeKitDone(job: id, ok: true, homes: [odd]).valid)
    let text = String(decoding: try! JSONEncoder().encode(HomeKitDone(job: id, ok: false, error: .notWritable)), as: UTF8.self)
    #expect(text.contains("\"not_writable\""))
    let back = try! JSONDecoder().decode(HomeKitDone.self, from: JSONEncoder().encode(HomeKitDone(job: id, ok: true, homes: [home])))
    #expect(back.homes == [home])
}

@Test func homeKitKindsAreShortWords() {
    #expect(HomeKitKinds.trait("00000025-0000-1000-8000-0026BB765291") == "power")
    #expect(HomeKitKinds.trait("00000008-0000-1000-8000-0026bb765291") == "brightness")
    #expect(HomeKitKinds.service("00000043-0000-1000-8000-0026BB765291") == "lightbulb")
    #expect(HomeKitKinds.trait("12345678-0000-1000-8000-000000000000") == "12345678-0000-1000-8000-000000000000")
    #expect(!HomeKitKinds.shown("00000023-0000-1000-8000-0026BB765291"))
    #expect(HomeKitKinds.shown("00000025-0000-1000-8000-0026BB765291"))
}

@Test func aValueIsFittedToItsCharacteristic() {
    let onOff = HomeKitTrait(id: power, kind: "power", writable: true, format: "bool")
    #expect(onOff.fit(.bool(false)) == .bool(false))
    #expect(onOff.fit(.number(1)) == .bool(true))
    #expect(onOff.fit(.number(2)) == nil)
    #expect(onOff.fit(.text("on")) == nil)
    let level = HomeKitTrait(id: power, kind: "brightness", writable: true, format: "int", min: 0, max: 100, step: 1)
    #expect(level.fit(.number(40)) == .number(40))
    #expect(level.fit(.number(40.5)) == nil)
    #expect(level.fit(.number(150)) == nil)
    #expect(level.fit(.bool(true)) == nil)
    let warmth = HomeKitTrait(id: power, kind: "target_temperature", writable: true, format: "float", min: 10, max: 38)
    #expect(warmth.fit(.number(22.5)) == .number(22.5))
    #expect(warmth.fit(.number(9)) == nil)
    let small = HomeKitTrait(id: power, kind: "lock_target", writable: true, format: "uint8")
    #expect(small.fit(.number(-1)) == nil)
    #expect(HomeKitTrait(id: power, kind: "x", writable: true, format: "data").fit(.text("a")) == nil)
}
