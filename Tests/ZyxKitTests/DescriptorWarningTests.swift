import Testing
@testable import ZyxKit

/// Home hears of a leak at half of the limit, with the kinds that grew first.
@Test func aWarningNamesTheLargestKindsAtHalfOfTheLimit() {
    let kinds = ["pipe": 398, "socket": 106, "anon_inode": 6, "file": 2]
    #expect(Descriptors.warning(kinds, limit: 1025) == nil)
    let words = Descriptors.warning(kinds, limit: 1024)
    #expect(words?.contains("512") == true)
    #expect(words?.contains("pipe 398, socket 106, anon_inode 6") == true)
    #expect(Descriptors.warning([:], limit: 0) == nil)
}
