import Foundation
import Testing
@testable import ZyxKit

@Test func screenTimeRoutesTakeNoPath() {
    #expect(RemoteRoute(method: "POST", path: "/screentime") == .screenTime)
    #expect(RemoteRoute(method: "GET", path: "/screentime") == .screenTimeState)
    #expect(RemoteRoute(method: "DELETE", path: "/screentime") == nil)
    #expect(RemoteRoute(method: "GET", path: "/screentime/today") == nil)
}

@Test func screenTimeEventsNameTheirStep() {
    #expect(ScreenTimeMark.event(45) == "total-45")
    #expect(ScreenTimeMark.minutes(event: "total-45") == 45)
    for bad in ["total-0", "total-7", "total-975", "total-x", "other-15", "total--15"] {
        #expect(ScreenTimeMark.minutes(event: bad) == nil, "\(bad)")
    }
    let steps = stride(from: ScreenTimeMark.step, through: ScreenTimeMark.most, by: ScreenTimeMark.step)
    #expect(steps.allSatisfy { ScreenTimeMark.minutes(event: ScreenTimeMark.event($0)) == $0 })
}

@Test func screenTimeMarksAreChecked() {
    let at = 1_797_000_000.0
    #expect(ScreenTimeUpload(marks: [ScreenTimeMark(day: "2026-12-19", minutes: 30, at: at)]).valid)
    #expect(!ScreenTimeUpload(marks: []).valid)
    for bad in [ScreenTimeMark(day: "2026-12-19", minutes: 20, at: at),
                ScreenTimeMark(day: "2026-12-19", minutes: 0, at: at),
                ScreenTimeMark(day: "2026-12-19", minutes: 30, at: .nan),
                ScreenTimeMark(day: "../../etc/x", minutes: 30, at: at),
                ScreenTimeMark(day: "2026-12-19", minutes: 975, at: at)] {
        #expect(!ScreenTimeUpload(marks: [bad]).valid)
    }
}
