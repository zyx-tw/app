import Foundation
import Testing
@testable import ZyxKit

private let id = "6F1C2A4B-1E2D-4C3B-9A8F-0123456789AB"
private let night = 1_796_000_000.0

@Test func healthRoutesTakeNoPath() {
    #expect(RemoteRoute(method: "POST", path: "/health") == .health)
    #expect(RemoteRoute(method: "GET", path: "/health") == .healthState)
    #expect(RemoteRoute(method: "POST", path: "/health/sleep") == nil)
    #expect(RemoteRoute(method: "DELETE", path: "/health") == nil)
}

@Test func aHealthUploadOfKnownShapesIsValid() {
    let upload = HealthUpload(
        hours: [HealthHour(kind: .steps, start: night, sum: 812), HealthHour(kind: .heart, start: night, min: 52, avg: 61, max: 90)],
        samples: [HealthSample(kind: .sleep, id: id, start: night, end: night + 3600, value: "deep", source: "com.apple.health.ABC"),
                  HealthSample(kind: .workout, id: id, start: night, end: night + 1800, value: "37", source: "com.apple.health",
                               energy: 250, distance: 5000)],
        deleted: [id])
    #expect(upload.valid)
    let wire = try! JSONEncoder().encode(upload)
    #expect(try! JSONDecoder().decode(HealthUpload.self, from: wire) == upload)
    #expect(wire.count < RemoteRequest.limit)
    let hour = HealthHour(kind: .walkingHeart, start: night, min: 1234.5678901234, avg: 1234.5678901234, max: 1234.5678901234)
    #expect(try JSONEncoder().encode(HealthUpload(hours: Array(repeating: hour, count: HealthUpload.most))).count < RemoteRequest.limit)
}

@Test func aHealthUploadRefusesWhatHealthDoesNotWrite() {
    func valid(_ hours: [HealthHour] = [], _ samples: [HealthSample] = [], _ deleted: [String] = []) -> Bool {
        HealthUpload(hours: hours, samples: samples, deleted: deleted).valid
    }
    let sleep = HealthSample(kind: .sleep, id: id, start: night, end: night + 60, value: "rem", source: "com.apple")
    #expect(valid([], [sleep]))
    #expect(!valid())
    #expect(!valid([], [], ["../hours.jsonl"]))
    #expect(!valid([HealthHour(kind: .steps, start: night)]))
    #expect(!valid([HealthHour(kind: .steps, start: .nan, sum: 1)]))
    #expect(!valid([HealthHour(kind: .steps, start: night, sum: -1)]))
    #expect(!valid([HealthHour(kind: .heart, start: night, max: 90)]))
    var stage = sleep; stage.value = "dreaming"
    #expect(!valid([], [stage]))
    var backwards = sleep; backwards.end = night - 1
    #expect(!valid([], [backwards]))
    var spaced = sleep; spaced.source = "a b"
    #expect(!valid([], [spaced]))
    var activity = sleep; activity.kind = .workout; activity.value = "run"
    #expect(!valid([], [activity]))
    #expect(!valid([], [], Array(repeating: id, count: HealthUpload.most + 1)))
    #expect(HealthUpload(deleted: Array(repeating: id, count: HealthUpload.most)).valid)
}

@Test func eachHourKindCarriesItsShape() {
    for kind in HealthHourKind.allCases {
        let summed = HealthHour(kind: kind, start: night, sum: 1), measured = HealthHour(kind: kind, start: night, avg: 1)
        #expect(HealthUpload(hours: [summed]).valid == kind.summed)
        #expect(HealthUpload(hours: [measured]).valid == !kind.summed)
    }
    let mindful = HealthSample(kind: .mindful, id: id, start: night, end: night + 600, value: "session", source: "com.apple.Mind")
    #expect(HealthUpload(samples: [mindful]).valid)
    var stage = mindful; stage.value = "deep"
    #expect(!HealthUpload(samples: [stage]).valid)
}

/// The app pages its uploads by `HealthUpload.most`: a full page of the longest items still fits a request.
@Test func aFullHealthPageFitsARequest() throws {
    let sample = HealthSample(kind: .workout, id: id, start: night, end: night + 1800, value: "3000",
                              source: String(repeating: "a", count: 200), energy: 1234.5678901234, distance: 12345.678901234)
    let wire = try JSONEncoder().encode(HealthUpload(samples: Array(repeating: sample, count: HealthUpload.most)))
    #expect(wire.count < RemoteRequest.limit)
    let hour = HealthHour(kind: .walkingHeart, start: night, min: 1234.5678901234, avg: 1234.5678901234, max: 1234.5678901234)
    #expect(try JSONEncoder().encode(HealthUpload(hours: Array(repeating: hour, count: HealthUpload.most))).count < RemoteRequest.limit)
}
