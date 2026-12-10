import Foundation
import Testing
import ZyxUI
@testable import Chat

/// A form's answers are one card: one row per question, whether the form asked 1 question or 4.
@Test(arguments: [1, 4])
func aFormsAnswersAreOneCard(questions: Int) throws {
    let items = (1...questions).map { #"{"title":"Question \#($0)","answer":"Answer \#($0)"}"# }.joined(separator: ",")
    let reply = "```kilo\n{\"type\":\"answers\",\"icon\":\"check\",\"at\":1796630700000,\"items\":[\(items)]}\n```"
    let blocks = try #require(Reply.blocks(reply))
    #expect(blocks.count == 1)
    guard case .unknown(let json) = blocks[0] else { Issue.record("not an answers block: \(blocks[0])"); return }
    let answers = try #require(FormAnswers(json))
    #expect(answers.rows.count == questions)
    #expect(answers.rows.last == .init(title: "Question \(questions)", answer: "Answer \(questions)"))
    #expect(answers.icon == "check")
    #expect(answers.at == Date(timeIntervalSince1970: 1_796_630_700))
}

/// The time follows the device: its zone, and its 12 or 24 hour clock.
@Test func theTimeIsTheDevicesOwn() {
    let at = Date(timeIntervalSince1970: 1_796_920_980) // 2026-12-10 16:43 UTC, 00:43 the next day in Taipei.
    let taipei = TimeZone(identifier: "Asia/Taipei")!
    #expect(FormAnswers.clock(at, locale: Locale(identifier: "en_GB"), zone: taipei) == "00:43")
    #expect(FormAnswers.clock(at, locale: Locale(identifier: "en_US"), zone: taipei).hasPrefix("12:43"))
    #expect(FormAnswers.clock(at, locale: Locale(identifier: "en_GB"), zone: TimeZone(identifier: "UTC")!) == "16:43")
}

@Test func anyOtherBlockIsNotAnswers() {
    #expect(FormAnswers(.object(["type": .string("card"), "title": .string("x")])) == nil)
    #expect(FormAnswers(.object(["type": .string("answers"), "items": .array([])])) == nil)
}
