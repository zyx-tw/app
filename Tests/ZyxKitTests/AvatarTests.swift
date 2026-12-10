import Foundation
import Testing
@testable import ZyxKit

let kilo = AvatarManifest(background: "#F4F1EA", states: [
    "idle": .init(still: "idle.png", loop: "idle.mp4"),
    "waiting": .init(still: "waiting.png"),
])
let sizes = ["idle.png": 200_000, "idle.mp4": 600_000, "waiting.png": 200_000]

@Test func anAvatarWithIdleIsGood() {
    #expect(kilo.problem(sizes: sizes) == nil)
    #expect(kilo.files == ["idle.mp4", "idle.png", "waiting.png"])
}

@Test func aMissingStateFallsBackToIdle() {
    #expect(kilo.still("waiting") == "waiting.png")
    #expect(kilo.still("sleeping") == "idle.png")
}

@Test func whatAnAvatarMayNotBe() {
    var bad = kilo
    bad.states["idle"] = nil
    #expect(bad.problem(sizes: sizes) == "states.idle is required")
    bad = kilo
    bad.states["dancing"] = .init(still: "idle.png")
    #expect(bad.problem(sizes: sizes) == "unknown state dancing")
    bad = kilo
    bad.states["idle"] = .init(still: "../x.png")
    #expect(bad.problem(sizes: sizes) != nil)
    bad = kilo
    bad.background = "white"
    #expect(bad.problem(sizes: sizes) == "background must be #RRGGBB")
    #expect(kilo.problem(sizes: ["idle.png": 1, "waiting.png": 1]) == "missing idle.mp4")
    #expect(kilo.problem(sizes: ["idle.png": 1, "idle.mp4": 2_000_000, "waiting.png": 1]) == "idle.mp4 is over 1 MB")
    #expect(kilo.problem(sizes: ["idle.png": 9_000_000, "idle.mp4": 1, "waiting.png": 1]) == "the avatar is over 8 MB")
}

@Test func theManifestReadsAsTheSkillWritesIt() throws {
    let json = ##"{"v":1,"name":"Kilo","style":"soft clay","background":"#F4F1EA","states":{"idle":{"still":"idle.png","loop":"idle.mp4"}}}"##
    let read = try JSONDecoder().decode(AvatarManifest.self, from: Data(json.utf8))
    #expect(read.style == "soft clay")
    #expect(read.still("working") == "idle.png")
}

@Test func kiloStateFollowsTheConversation() {
    let now = Date(timeIntervalSince1970: 10_000)
    func home(working: Bool = false, waiting: Bool = false, quiet: Double) -> RemoteSession {
        RemoteSession(id: "h", name: "Kilo", status: "", working: working, waiting: waiting, since: (10_000 - quiet) * 1000)
    }
    #expect(AvatarManifest.state(of: home(waiting: true, quiet: 5000), now: now) == "waiting")
    #expect(AvatarManifest.state(of: home(working: true, quiet: 5000), now: now) == "working")
    #expect(AvatarManifest.state(of: home(quiet: 60), now: now) == "idle")
    #expect(AvatarManifest.state(of: home(quiet: 3600), now: now) == "sleeping")
}

@Test func aCutOutCharacterKeepsItsFlagsThroughKilod() throws {
    let json = Data(##"{"v":1,"name":"Kilo","background":"#1C1C1E","cutout":true,"pixel":true,"credits":"x","states":{"idle":{"still":"idle.png"}}}"##.utf8)
    let read = try JSONDecoder().decode(AvatarManifest.self, from: json)
    #expect(read.cutout == true && read.pixel == true)
    let again = try JSONDecoder().decode(AvatarManifest.self, from: JSONEncoder().encode(read))
    #expect(again == read)
    #expect(kilo.cutout == nil, "a photo stays in its circle")
}
