import AppKit
import XCTest
@testable import Remile

final class EditorSpellingSuggestionTests: XCTestCase {
    @MainActor func testShowsCorrectionOnlyForEditableProse() throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var isolated = original
        isolated["editor.language"] = "en_US"
        isolated["markdown.spellcheck"] = true
        isolated["editor.spellcheck"] = true
        defaults.setVolatileDomain(isolated, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }

        let review = EditorWritingReview(), editor = MarkdownEditorController(), scroll = editor.makeView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 550, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        editor.writingReview = review
        defer { editor.suspend(); window.close() }

        let source = "Pizza is delicous. `delicous` and $delicous$."
        editor.update(source, size: 15, serif: false)
        window.orderFront(nil)
        let view = try XCTUnwrap(editor.textView as? MarkdownSourceTextView)
        let text = source as NSString
        let misspelled = text.range(of: "delicous")
        // AppKit selects differently for synthetic mouse events in headless CI.
        view.setSelectedRange(misspelled)
        XCTAssertTrue(view.suggestSpelling(view.selectedRange()))
        XCTAssertEqual(view.string, source)
        review.dismissSuggestion()

        XCTAssertFalse(view.suggestSpelling(text.range(of: "Pizza")))
        XCTAssertFalse(view.suggestSpelling(text.range(of: "delicous", options: .backwards)))
        XCTAssertFalse(view.suggestSpelling(NSRange(location: text.range(of: "`delicous`").location + 1, length: misspelled.length)))
        view.isEditable = false
        XCTAssertFalse(view.suggestSpelling(misspelled))
        view.isEditable = true
        isolated["markdown.spellcheck"] = false
        defaults.setVolatileDomain(isolated, forName: UserDefaults.argumentDomain)
        XCTAssertFalse(view.suggestSpelling(misspelled))
    }
}
