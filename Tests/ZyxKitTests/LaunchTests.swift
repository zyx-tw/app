import Testing
@testable import ZyxKit

@Test func oneServiceOpensDirectly() {
    #expect(Launch.service(allowed: ["trip"], last: nil) == "trip")
    #expect(Launch.service(allowed: ["trip"], last: "nas") == "trip")
}

@Test func manyServicesReturnToTheLastOne() {
    #expect(Launch.service(allowed: ["trip", "nas"], last: "nas") == "nas")
}

@Test func noChoiceYetOrAccessGoneShowsThePicker() {
    #expect(Launch.service(allowed: ["trip", "nas"], last: nil) == nil)
    #expect(Launch.service(allowed: ["trip", "nas"], last: "finance") == nil)
    #expect(Launch.service(allowed: [], last: "trip") == nil)
}
