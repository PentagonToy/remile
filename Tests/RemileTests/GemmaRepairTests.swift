import XCTest
@testable import Remile

final class GemmaRepairTests: XCTestCase {
    func testReadsCompletionWithoutUsingReasoningText() throws {
        let payload = Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"{\"before\":\"old\",\"after\":\"new\",\"reason\":\"Fix the command.\"}","reasoning":"internal"}}]}"#.utf8)
        let text = try GemmaRepair.repairText(in: payload, status: 200)
        let reply = try ChatGPTEdit.parseRepair(text, source: "old")
        XCTAssertEqual(try reply.edit?.applying(to: "old"), "new")
    }

    func testOnlyDailyQuotaErrorsStopUntilReset() {
        for payload in [#"{"errors":[{"code":3036}]}"#, #"{"error":{"code":"3036"}}"#] {
            XCTAssertThrowsError(try GemmaRepair.repairText(in: Data(payload.utf8), status: 429)) { error in
                XCTAssertTrue(error is GemmaRepair.QuotaExhausted)
            }
        }
        XCTAssertThrowsError(try GemmaRepair.repairText(in: Data(#"{"errors":[{"code":3040}]}"#.utf8), status: 429)) { error in
            XCTAssertFalse(error is GemmaRepair.QuotaExhausted)
        }
    }

    func testReportsTokensEvenWhenTruncatedOutputIsRejected() {
        let payload = Data(#"{"usage":{"prompt_tokens":56,"completion_tokens":12},"choices":[{"finish_reason":"length","message":{"content":"unfinished"}}]}"#.utf8)
        var tokens: AIUsage.Tokens?
        XCTAssertThrowsError(try GemmaRepair.repairText(in: payload, status: 200) { tokens = $0 })
        XCTAssertEqual(tokens, AIUsage.Tokens(input: 56, output: 12))
    }

    func testInvalidUsageDoesNotDiscardTheSuggestion() throws {
        let payload = Data(#"{"usage":{"prompt_tokens":"unknown","completion_tokens":12},"choices":[{"message":{"content":"suggestion"}}]}"#.utf8)
        let text = try GemmaRepair.repairText(in: payload, status: 200) { _ in
            XCTFail("Invalid token usage")
        }
        XCTAssertEqual(text, "suggestion")
    }
}
