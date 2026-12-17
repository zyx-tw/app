import Foundation
import Testing
@testable import ZyxKit

private let noon = 1_797_049_800.0
private let change = MotionChange(start: noon, kinds: ["automotive", "stationary"], confidence: 2)

@Test func motionRoutesTakeNoPath() {
    #expect(RemoteRoute(method: "POST", path: "/motion") == .motion)
    #expect(RemoteRoute(method: "GET", path: "/motion") == .motionState)
    #expect(RemoteRoute(method: "DELETE", path: "/motion") == nil)
    #expect(RemoteRoute(method: "GET", path: "/motion/today") == nil)
}

@Test func aChangeOfTheSystemsShapeIsValid() {
    #expect(MotionUpload(changes: [change]).valid)
    var none = change; none.kinds = []
    #expect(MotionUpload(changes: [none]).valid)
    var all = change; all.kinds = ["stationary", "walking", "running", "automotive", "cycling", "unknown"]
    #expect(MotionUpload(changes: [all]).valid)
    var twice = change; twice.kinds = ["walking", "walking"]
    #expect(!MotionUpload(changes: [twice]).valid)
    var other = change; other.kinds = ["../motion.jsonl"]
    #expect(!MotionUpload(changes: [other]).valid)
    var sure = change; sure.confidence = 3
    #expect(!MotionUpload(changes: [sure]).valid)
    var early = change; early.start = 0
    #expect(!MotionUpload(changes: [early]).valid)
    var never = change; never.start = .nan
    #expect(!MotionUpload(changes: [never]).valid)
    #expect(!MotionUpload(changes: []).valid)
    #expect(!MotionUpload(changes: Array(repeating: change, count: MotionUpload.most + 1)).valid)
}

@Test func aFullMotionPageFitsARequest() throws {
    let long = MotionChange(start: noon + 0.123456789, kinds: ["stationary", "walking", "running", "automotive", "cycling", "unknown"],
                            confidence: 2)
    #expect(try JSONEncoder().encode(MotionUpload(changes: Array(repeating: long, count: MotionUpload.most))).count < RemoteRequest.limit)
}
