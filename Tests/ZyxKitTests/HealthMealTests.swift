import Foundation
import Testing
@testable import ZyxKit

private let lunch = 1_797_049_800.0

@Test func mealRoutesTakeNoMore() {
    #expect(RemoteRoute(method: "GET", path: "/health/meals") == .meals)
    #expect(RemoteRoute(method: "POST", path: "/health/meals") == .mealsDone)
    #expect(RemoteRoute(method: "DELETE", path: "/health/meals") == nil)
    #expect(RemoteRoute(method: "GET", path: "/health/meals/1") == nil)
    #expect(RemoteRoute(method: "GET", path: "/health/sleep") == nil)
}

@Test func aMealJobOfKilosShapeIsValid() {
    let add = MealJob(id: "2026-12-12-lunch", version: 1, name: "牛肉麵", time: lunch,
                      nutrients: ["energy": 650, "protein": 30, "sodium": 2400, "water": 300])
    #expect(add.valid)
    #expect(MealJob(id: "2026-12-12-lunch", version: 2, remove: true).valid)
    var bad = add; bad.id = "../meals"
    #expect(!bad.valid)
    bad = add; bad.id = String(repeating: "a", count: 65)
    #expect(!bad.valid)
    bad = add; bad.version = 0
    #expect(!bad.valid)
    bad = add; bad.name = "a\nb"
    #expect(!bad.valid)
    bad = add; bad.name = "  "
    #expect(!bad.valid)
    bad = add; bad.nutrients = ["vitamin": 1]
    #expect(!bad.valid)
    bad = add; bad.nutrients = ["energy": 12_000]
    #expect(!bad.valid)
    bad = add; bad.nutrients = [:]
    #expect(!bad.valid)
    bad = add; bad.time = .nan
    #expect(!bad.valid)
    // A remove carries nothing more.
    bad = add; bad.remove = true
    #expect(!bad.valid)
}

@Test func mealResultsAreBounded() {
    let done = MealDone(id: "lunch", version: 1, written: false, error: "Not authorized")
    #expect(MealResults(done: [done]).valid)
    #expect(!MealResults(done: []).valid)
    #expect(!MealResults(done: Array(repeating: done, count: MealQueue.most + 1)).valid)
    var long = done; long.error = String(repeating: "x", count: 201)
    #expect(!MealResults(done: [long]).valid)
    var lined = done; lined.error = "a\nb"
    #expect(!MealResults(done: [lined]).valid)
}

@Test func aFoodEntryReadsBackAsASample() throws {
    let id = "6F1C2A4B-1E2D-4C3B-9A8F-0123456789AB"
    let food = HealthSample(kind: .food, id: id, start: lunch, end: lunch, value: "牛肉麵", source: "tw.zyx.app",
                            nutrients: ["energy": 650, "protein": 30], meal: "2026-12-12-lunch")
    #expect(HealthUpload(samples: [food]).valid)
    var odd = food; odd.nutrients = ["energy": -1]
    #expect(!HealthUpload(samples: [odd]).valid)
    odd = food; odd.meal = "a b"
    #expect(!HealthUpload(samples: [odd]).valid)
    var sleep = food; sleep.kind = .sleep; sleep.value = "deep"
    #expect(!HealthUpload(samples: [sleep]).valid)
    // A page of the longest entries still fits a request.
    var longest = food
    longest.value = String(repeating: "麵", count: 100)
    longest.source = String(repeating: "a", count: 200)
    longest.meal = String(repeating: "m", count: 64)
    longest.nutrients = Dictionary(uniqueKeysWithValues: MealNutrient.allCases.map { ($0.rawValue, 999.123456789) })
    let wire = try JSONEncoder().encode(HealthUpload(samples: Array(repeating: longest, count: HealthUpload.most / 2)))
    #expect(wire.count < RemoteRequest.limit)
}
