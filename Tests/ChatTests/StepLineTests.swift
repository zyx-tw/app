import Testing
@testable import Chat

@Test func aStepsLineIsOneShortLine() {
    #expect(ChatStep.short("Copy the state file", most: 30) == "Copy the state file")
    let long = String(repeating: "把", count: 40)
    #expect(ChatStep.short(long, most: 30) == String(repeating: "把", count: 30) + "…")
    #expect(ChatStep.short(String(repeating: "a", count: 70), most: 30) == String(repeating: "a", count: 60) + "…")
    #expect(ChatStep.short("first\nsecond", most: 30) == "first")
}
