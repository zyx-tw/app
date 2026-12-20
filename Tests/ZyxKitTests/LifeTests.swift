import Foundation
import Testing
@testable import ZyxKit

@Test func lifeRoute() {
    #expect(RemoteRoute(method: "GET", path: "/life") == .life)
    #expect(RemoteRoute(method: "POST", path: "/life") == nil)
}

/// `kilo-life --json` leaves out a number it does not have, and a place with no name has no `name`.
@Test func lifeReadsWhatKiloLifeWrites() throws {
    let json = """
    {"at":1765436400.0,"trail":[{"start":1765412400,"end":1765413600,"mode":"ride",
    "points":[{"lat":23.01,"lon":123.0},{"lat":23.0,"lon":123.0}]}],
    "places":[{"lat":23.01,"lon":123.0,"name":"宿舍","hours":32.5,"emoji":"🛏️"},{"lat":23.0,"lon":123.02,"hours":0.5}],
    "today":{"steps":6500,"sleep":390},"week":[{"day":"2026-12-10"},{"day":"2026-12-11","steps":6500}]}
    """
    let life = try JSONDecoder().decode(LifeSummary.self, from: Data(json.utf8))
    #expect(life.trail.first?.mode == "ride")
    #expect(life.places.map(\.name) == ["宿舍", nil])
    #expect(life.places.map(\.emoji) == ["🛏️", nil])
    #expect(life.today.steps == 6500 && life.today.exercise == nil)
    #expect(life.week.last?.steps == 6500)
}
