import XCTest
@testable import Remile

final class GemmaRepairTests: XCTestCase {
    @MainActor func testRetriesUnreadableCorrectionWithTheSameOutputLimit() async throws {
        var limits: [Int] = []
        let result = try await GemmaRepair.validatedSuggestion(source: "old") { limit in
            limits.append(limit)
            if limits.count == 1 { return "unreadable" }
            return #"{"before":"old","after":"new","reason":"Fix the command."}"#
        }
        XCTAssertEqual(limits, [2048, 2048])
        XCTAssertEqual(try result.edit?.applying(to: "old"), "new")
    }

    @MainActor func testReportsTheOutputLimitWithoutRetrying() async {
        var limits: [Int] = []
        let payload = Data(#"{"choices":[{"finish_reason":"length","message":{"content":"partial"}}]}"#.utf8)
        do {
            _ = try await GemmaRepair.validatedSuggestion(source: "old") { limit in
                limits.append(limit)
                return try GemmaRepair.repairText(in: payload, status: 200)
            }
            XCTFail("Truncated output must not be used")
        } catch { XCTAssertTrue(error is GemmaRepair.OutputLimit) }
        XCTAssertEqual(limits, [2048])
    }

    @MainActor func testStopsAfterTwoUnusableRepliesAndDoesNotRetryQuota() async {
        var limits: [Int] = []
        do {
            _ = try await GemmaRepair.validatedSuggestion(source: "old") { limit in
                limits.append(limit)
                return #"{"before":"absent","after":"new","reason":"Fix the command."}"#
            }
            XCTFail("An unmatched edit must not be used")
        } catch { XCTAssertTrue(error is GemmaRepair.IncompleteSuggestion) }
        XCTAssertEqual(limits, [2048, 2048])

        limits.removeAll()
        do {
            _ = try await GemmaRepair.validatedSuggestion(source: "old") { limit in
                limits.append(limit)
                throw GemmaRepair.QuotaExhausted()
            }
            XCTFail("Quota errors must be reported")
        } catch { XCTAssertTrue(error is GemmaRepair.QuotaExhausted) }
        XCTAssertEqual(limits, [2048])
    }

    @MainActor func testDoesNotRetryAnExplicitNoEdit() async throws {
        var limits: [Int] = []
        let result = try await GemmaRepair.validatedSuggestion(source: "old") { limit in
            limits.append(limit)
            return #"{"before":"","after":"","reason":"Check the missing package."}"#
        }
        XCTAssertNil(result.edit)
        XCTAssertEqual(result.nextStep, "Check the missing package.")
        XCTAssertEqual(limits, [2048])
    }

    @MainActor func testDoesNotResendAfterTheSourceChanges() async {
        struct SourceChanged: Error {}
        var limits: [Int] = []
        do {
            _ = try await GemmaRepair.validatedSuggestion(source: "old", checkSource: {
                if !limits.isEmpty { throw SourceChanged() }
            }) { limit in
                limits.append(limit)
                throw GemmaRepair.IncompleteSuggestion(message: "Truncated")
            }
            XCTFail("An outdated source must not be sent again")
        } catch { XCTAssertTrue(error is SourceChanged) }
        XCTAssertEqual(limits, [2048])
    }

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
