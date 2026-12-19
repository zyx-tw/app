import Foundation
import Testing
@testable import RemoteHost

@Test func aRingAnswersAHeldRequestAtOnce() async {
    let bell = PhoneBell()
    #expect(bell.wait(after: -1, for: 5) == 0)
    let started = Date()
    async let heard = Task.detached { bell.wait(after: 0, for: 5) }.value
    try? await Task.sleep(for: .milliseconds(100))
    #expect(bell.listening)
    bell.ring()
    #expect(await heard == 1)
    #expect(Date().timeIntervalSince(started) < 2)
}

@Test func noRingAnswersAfterTheWait() {
    let bell = PhoneBell()
    let started = Date()
    #expect(bell.wait(after: 0, for: 0.3) == 0)
    #expect(Date().timeIntervalSince(started) >= 0.3)
    // Just answered: the app asks again at once, so it still counts as listening.
    #expect(bell.listening)
}

@Test func aReadIsHeardOnlyWhenItComes() async {
    let bell = PhoneBell()
    let reads = bell.readCount
    #expect(!bell.heard(after: reads, within: 0.2))
    Task.detached {
        try? await Task.sleep(for: .milliseconds(100))
        bell.fetched()
    }
    #expect(bell.heard(after: reads, within: 3))
}
