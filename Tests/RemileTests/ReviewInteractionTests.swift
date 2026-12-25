import XCTest
@testable import Remile

final class ReviewInteractionTests: XCTestCase {
    func testReplyRouteAddressesOnlyTheSelectedOverleafThread() throws {
        let project = "0123456789abcdef01234567"
        XCTAssertEqual(try OverleafReviewWrite.replyPath(project: project, thread: "open-thread_42"),
                       "/project/0123456789abcdef01234567/thread/open-thread_42/messages")
        for thread in ["", "other/thread", "with?query", "trailing\n", String(repeating: "a", count: 129)] {
            XCTAssertThrowsError(try OverleafReviewWrite.replyPath(project: project, thread: thread))
        }
        XCTAssertThrowsError(try OverleafReviewWrite.replyPath(project: "invalid", thread: "open"))
    }

    @MainActor func testOpeningAnotherThreadKeepsTheExistingReplyDraft() {
        let draft = OverleafReplyDraft()
        draft.begin("one")
        draft.text = "Check the measurement."
        draft.begin("two")
        XCTAssertEqual(draft.thread, "one")
        XCTAssertEqual(draft.text, "Check the measurement.")
        draft.discard()
        draft.begin("two")
        XCTAssertEqual(draft.thread, "two")
        XCTAssertTrue(draft.text.isEmpty)
    }
}
