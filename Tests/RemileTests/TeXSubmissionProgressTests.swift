import XCTest

@testable import Remile

final class TeXSubmissionProgressTests: XCTestCase {
    private typealias Row = TeXSubmissionComparison.Row
    private typealias Status = TeXSubmissionProgress.Status

    private func steps(original: Row = Row(state: "failed", canEmbed: true), copy: Row? = nil,
                       running: Bool = false, stopped: Bool = false, verified: Bool = false) -> [Status] {
        let progress = TeXSubmissionProgress(original: original, copy: copy, running: running,
                                             stopped: stopped, verified: verified)
        return [progress.original, progress.tools, progress.recheck, progress.result]
    }

    func testOriginalCheckAndOptionalRepair() {
        XCTAssertEqual(steps(original: Row(), running: true), [.checking, .pending, .pending, .pending])
        XCTAssertEqual(steps(original: Row(state: "passed")), [.passed, .skipped, .skipped, .passed])
        XCTAssertEqual(steps(original: Row(state: "failed")), [.failed, .skipped, .skipped, .skipped])
        XCTAssertEqual(steps(), [.failed, .suggested, .pending, .pending])
    }

    func testCopyFailureMarksOnlyTheAffectedCopyStep() {
        XCTAssertEqual(steps(copy: Row(), running: true), [.failed, .applying, .pending, .pending])
        XCTAssertEqual(steps(copy: Row(state: "unavailable")), [.failed, .failed, .skipped, .skipped])
        let recheck = Row(state: "failed", recheckStarted: true)
        XCTAssertEqual(steps(copy: recheck), [.failed, .applied, .failed, .skipped])
        XCTAssertEqual(steps(copy: recheck, stopped: true), [.failed, .applied, .stopped, .skipped])
    }

    func testPassingCopyStillNeedsPDFVerificationAndNeverChangesOriginal() {
        let copy = Row(state: "passed", recheckStarted: true)
        XCTAssertEqual(steps(copy: copy, running: true), [.failed, .applied, .passed, .checking])
        XCTAssertEqual(steps(copy: copy), [.failed, .applied, .passed, .failed])
        XCTAssertEqual(steps(copy: copy, verified: true), [.failed, .applied, .passed, .copyPassed])
    }
}
