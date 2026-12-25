import Foundation
import XCTest

@testable import Remile

final class AssistantHistoryTests: XCTestCase {
    @MainActor func testQueuedSaveCannotRestoreClearedHistory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let location = directory.appendingPathComponent("history.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let turn = AssistantTurn(question: "What is in this document?", answer: "A fixture.")
        try AssistantHistory.save([turn], key: "document", to: location)
        let restored: (turns: [AssistantTurn], revision: Int) = try await withCheckedThrowingContinuation { continuation in
            AssistantHistory.restore(key: "document", from: location) { continuation.resume(with: $0) }
        }
        XCTAssertEqual(restored.turns.map(\.id), [turn.id])

        let _: Void = try await withCheckedThrowingContinuation { continuation in
            AssistantHistory.clearAll(at: location) { clear in
                if case .failure(let error) = clear { XCTFail("Clear failed: \(error)") }
            }
            AssistantHistory.persist([turn], key: "document", revision: restored.revision, to: location) {
                continuation.resume(with: $0)
            }
        }
        XCTAssertTrue(try AssistantHistory.load(from: location).isEmpty)

        let afterClear: (turns: [AssistantTurn], revision: Int) = try await withCheckedThrowingContinuation { continuation in
            AssistantHistory.restore(key: "document", from: location) { continuation.resume(with: $0) }
        }
        let _: Void = try await withCheckedThrowingContinuation { continuation in
            AssistantHistory.persist([turn], key: "document", revision: afterClear.revision, to: location) {
                continuation.resume(with: $0)
            }
        }
        XCTAssertEqual(try AssistantHistory.load(from: location)["document"]?.map(\.id), [turn.id])
    }
}
