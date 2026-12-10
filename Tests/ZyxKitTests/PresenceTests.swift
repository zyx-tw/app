import Foundation
import Testing
import ZyxKit

/// Where one of Kilo's messages goes, from what the Mac last said of the person.
@Suite struct PresenceTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    private func mac(idle: Double, front: Bool, ago: TimeInterval) -> MacPresence {
        MacPresence(idle: idle, front: front, at: now.addingTimeInterval(-ago))
    }

    @Test func nobodyAtTheMacSendsToThePhone() {
        #expect(PushRules.route(mac: nil, now: now) == .phone)
        // Idle past the limit: away.
        #expect(PushRules.route(mac: mac(idle: 600, front: false, ago: 5), now: now) == .phone)
    }

    @Test func theMacInUseHoldsThePhoneBack() {
        #expect(PushRules.route(mac: mac(idle: 4, front: false, ago: 10), now: now) == .hold)
        #expect(PushRules.route(mac: mac(idle: 4, front: true, ago: 10), now: now) == .hold)
    }

    @Test func aMacThatStoppedReportingIsNotInUse() {
        // Asleep, quit or off the network: its last word was in use, but it is too old to trust.
        #expect(PushRules.route(mac: mac(idle: 0, front: true, ago: 61), now: now) == .phone)
    }

    @Test func idleTimeGrowsBetweenReports() {
        // 150 seconds idle when it said so, 40 seconds ago: 190 now, past the limit.
        #expect(PushRules.route(mac: mac(idle: 150, front: false, ago: 40), now: now) == .phone)
    }

    @Test func aMessageSeenOnTheMacNeverReachesThePhone() {
        let held = now.addingTimeInterval(-30)
        #expect(PushRules.fate(held: held, mac: mac(idle: 2, front: true, ago: 5), now: now) == .seen)
    }

    @Test func aReportFromBeforeTheMessageIsNotSeeingIt() {
        // The window was in front before the message came, and nothing was said since.
        let held = now.addingTimeInterval(-10)
        #expect(PushRules.fate(held: held, mac: mac(idle: 2, front: true, ago: 15), now: now) == .keep)
    }

    @Test func aMessageNotSeenInTimeGoesToThePhone() {
        let held = now.addingTimeInterval(-PushRules.patience)
        #expect(PushRules.fate(held: held, mac: mac(idle: 2, front: false, ago: 5), now: now) == .phone)
        #expect(PushRules.fate(held: now.addingTimeInterval(-60), mac: mac(idle: 2, front: false, ago: 5), now: now) == .keep)
    }

    @Test func theMacGoingIdleOrSilentSendsWhatWasHeld() {
        let held = now.addingTimeInterval(-30)
        #expect(PushRules.fate(held: held, mac: mac(idle: 400, front: false, ago: 5), now: now) == .phone)
        #expect(PushRules.fate(held: held, mac: mac(idle: 2, front: false, ago: 90), now: now) == .phone)
        #expect(PushRules.fate(held: held, mac: nil, now: now) == .phone)
    }

    @Test func inFrontButAwayIsNotSeen() {
        // The window stayed in front while the person left: idle too long, so nobody saw it.
        let held = now.addingTimeInterval(-30)
        #expect(PushRules.fate(held: held, mac: mac(idle: 500, front: true, ago: 5), now: now) == .phone)
    }
}
