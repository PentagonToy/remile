import AppKit
import XCTest
@testable import Remile

final class InlineWordCompletionTests: XCTestCase {
    func testLocalMatchingPrefersTheLongestMatchingPhrase() {
        let before = "We ran an experiment. They wrote an experimental report. We ran an exper"
        XCTAssertEqual(InlineWordCompletion(before: before)?.contextualSuffix(before: before, after: ""), "iment")

        let overlapping = "The researchers ran an experiment. The solver ran an experimental case. The researchers ran an exper"
        XCTAssertNil(InlineWordCompletion(before: overlapping)?.contextualSuffix(before: overlapping, after: ""))

        let specific = "We measured transient turbulence. We analyse turbulent flow. We measured transient tur"
        XCTAssertEqual(InlineWordCompletion(before: specific)?.contextualSuffix(before: specific, after: ""), "bulence")
    }

    func testLocalMatchingDefersUnrelatedWordsToTheSystem() {
        let before = "We observed turbulent flow. Results show tur"
        XCTAssertNil(InlineWordCompletion(before: before)?.contextualSuffix(before: before, after: ""))
        XCTAssertEqual(InlineWordCompletion(before: "Tur")?.contextualSuffix(before: "Tur", after: "\nturbulence matters"), "bulence")
        XCTAssertNil(InlineWordCompletion(before: "Turbulence. tu"))
    }

    @MainActor func testNativeEditorShowsAndAcceptsSuffixWithAIOff() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var isolated = original
        isolated["assistant.provider"] = "Off"
        isolated[NetworkAccessGate.preference] = true
        isolated[EditorAssistance.inlinePreference] = true
        defaults.setVolatileDomain(isolated, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        let editor = MarkdownEditorController(), scroll = editor.makeView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 550, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { editor.suspend(); window.close() }
        window.contentView = scroll
        let source = "We model transient turbulence. The rotor can turn.\nWe model transient "
        editor.update(source, size: 15, serif: false)
        let view = try XCTUnwrap(editor.textView)
        XCTAssertTrue(window.makeFirstResponder(view))
        view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
        view.insertText("tur", replacementRange: view.selectedRange())
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(500))
        while !view.subviews.compactMap({ ($0 as? NSTextField)?.stringValue }).contains("bulence"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.contains("bulence"))
        XCTAssertEqual(view.string, source + "tur")
        XCTAssertTrue(editor.textView(view, doCommandBy: #selector(NSResponder.insertTab(_:))))
        XCTAssertEqual(view.string, source + "turbulence")
        view.insertText(" ", replacementRange: view.selectedRange())
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertTrue(view.subviews.compactMap { $0 as? NSTextField }.isEmpty)
    }

    func testCopilotCanStartWithTwoLetters() {
        XCTAssertNil(InlineWordCompletion(before: "The fl"))
        XCTAssertEqual(InlineWordCompletion(before: "The fl", minimumLetters: 2)?.insertion(for: "flamelet"), "amelet")
        XCTAssertNil(InlineWordCompletion(before: "The f", minimumLetters: 2))
        XCTAssertNil(InlineWordCompletion(before: "The f-", minimumLetters: 2))
        XCTAssertNil(InlineWordCompletion(before: #"\fl"#, minimumLetters: 2))
    }

    func testNeverPredictsTheNextWord() {
        XCTAssertNil(InlineWordCompletion(before: "Fuel-bound nitrogen."))
        XCTAssertNil(InlineWordCompletion(before: "Fuel-bound nitrogen. "))
        XCTAssertNil(InlineWordCompletion(before: "The flame "))
    }

    @MainActor func testAppleIntelligenceCompletesSyntheticEnglishWhenOptedIn() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_APPLE_WORD_LIVE"] == "1" else {
            throw XCTSkip("Opt in to the on-device Apple Intelligence smoke check")
        }
        let status = AppleIntelligence.status()
        guard status.ready else { throw XCTSkip(status.message) }
        let before = "The experiment measures the dynamic viscos"
        let completion = try XCTUnwrap(InlineWordCompletion(before: before))
        let suffix = await EditorAssistance.appleSuffix(completion, before: before, after: " of water.")
        XCTAssertEqual(suffix, "ity")

        let first = "Results "
        let boundary = try XCTUnwrap(InlineWordCompletion(before: first, allowNextWord: true))
        let next = await EditorAssistance.appleSuffix(boundary, before: first, after: " that temperature rose.")
        XCTAssertNotNil(next)
    }

    func testPartiallyTypedWordInsertsOnlyMatchingSuffix() {
        let context = InlineWordCompletion(before: "Fuel-bound nitrogen. Tur")
        XCTAssertEqual(context?.prefix, "Tur")
        XCTAssertEqual(context?.insertion(for: "turbulence"), "bulence")
        XCTAssertNil(context?.insertion(for: "turbulence chemistry"))
        XCTAssertNil(context?.insertion(for: "flame"))
        XCTAssertNil(context?.insertion(for: "Tu"))
        XCTAssertNil(context?.insertion(for: "\\turbulence"))
        XCTAssertNil(InlineWordCompletion(before: "\\text")?.insertion(for: "textbook"))
    }
}
