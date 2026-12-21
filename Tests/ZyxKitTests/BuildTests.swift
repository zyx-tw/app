import Testing
@testable import ZyxKit

/// Which kilod a Kilo.app warns about (issue #430): only one whose wire number differs.
struct BuildTests {
    @Test func theAnswerCarriesTheWire() {
        #expect(Build.answer["wire"] == "\(Build.wire)")
    }

    @Test func sameWireOrOlderKilodIsQuiet() {
        #expect(Build.mismatch(kilod: ["version": "0.1.0", "wire": "1"], wire: 1) == nil)
        // A kilod from before the wire number speaks v1.
        #expect(Build.mismatch(kilod: ["version": "0.1.0"], wire: 1) == nil)
        // Out of reach, or older than its version answer: nothing is known.
        #expect(Build.mismatch(kilod: nil, wire: 1) == nil)
        #expect(Build.mismatch(kilod: ["error": "unknown"], wire: 1) == nil)
    }

    @Test func anotherWireWarnsAndSaysWhichIsOld() {
        let old = Build.mismatch(kilod: ["version": "0.1.0"], wire: 2)
        #expect(old?.contains("kilod is too old") == true)
        let new = Build.mismatch(kilod: ["version": "0.2.0", "wire": "3"], wire: 2)
        #expect(new?.contains("Kilo.app is too old") == true)
    }
}
