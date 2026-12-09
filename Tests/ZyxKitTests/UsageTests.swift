import Foundation
import Testing
@testable import ZyxKit

private func usage(_ json: String) -> [String: Any] {
    try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
}

@Test func aSessionLimitHoldsTheWholeAccount() {
    let held = Usage(usage(#"{"limits":[{"kind":"session","percent":100,"resets_at":"2026-12-09T04:19:59.609725+00:00","scope":null},{"kind":"weekly_all","percent":92,"resets_at":"2026-12-11T13:59:59+00:00","scope":null}]}"#))
    #expect(held.all == Usage.time("2026-12-09T04:19:59+00:00"))
    #expect(held.models.isEmpty)
    #expect(!held.free(for: "opus", at: Usage.time("2026-12-09T03:00:00+00:00")!))
    #expect(held.free(for: "opus", at: Usage.time("2026-12-09T05:00:00+00:00")!))
}

@Test func aModelsOwnLimitHoldsOnlyThatModel() {
    let held = Usage(usage(#"{"limits":[{"kind":"weekly_all","percent":40,"resets_at":"2026-12-10T15:59:59+00:00","scope":null},{"kind":"weekly_scoped","percent":100,"resets_at":"2026-12-10T15:59:59+00:00","scope":{"model":{"id":null,"display_name":"Fable"}}}]}"#))
    let now = Usage.time("2026-12-09T03:00:00+00:00")!
    #expect(held.all == nil)
    #expect(!held.free(for: "fable", at: now))
    #expect(!held.free(for: "claude-fable-5-2", at: now))
    #expect(held.free(for: "opus", at: now))
    #expect(held.free(for: nil, at: now))
}

@Test func theOlderKeysStillCount() {
    let held = Usage(usage(#"{"five_hour":{"utilization":100,"resets_at":"2026-12-10T16:00:00.476355+00:00"},"seven_day":{"utilization":10,"resets_at":null}}"#))
    #expect(held.all == Usage.time("2026-12-10T16:00:00+00:00"))
}

@Test func aLimitWithNoTimeCountsAnHour() {
    let now = Date()
    let held = Usage(usage(#"{"limits":[{"kind":"session","percent":100,"resets_at":null,"scope":null}]}"#), now: now)
    #expect(held.all == now.addingTimeInterval(3600))
}

@Test func nothingReachedIsFree() {
    let held = Usage(usage(#"{"limits":[{"kind":"session","percent":0,"resets_at":null,"scope":null}],"five_hour":{"utilization":0}}"#))
    #expect(held.all == nil && held.models.isEmpty)
}
