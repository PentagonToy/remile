import AppKit
import XCTest
@testable import Remile

@MainActor final class ShelterInlineMathTests: XCTestCase {
    func testFinishingAnEmptyDisplayFenceLeavesTheSourceEditable() async throws {
        _ = NSApplication.shared
        let autoPairKey = "markdown.autoPair"
        let previous = UserDefaults.standard.object(forKey: autoPairKey)
        UserDefaults.standard.set(true, forKey: autoPairKey)
        defer { UserDefaults.standard.set(previous, forKey: autoPairKey) }

        let editor = MarkdownEditorController()
        editor.liveFormatting = true
        let scroll = editor.makeView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 240),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = scroll
        editor.update("$$\n\n$", size: 16, serif: false, document: "draft.md")
        let view = try XCTUnwrap(editor.textView)
        XCTAssertTrue(window.makeFirstResponder(view))
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        view.insertText("$", replacementRange: view.selectedRange())
        XCTAssertEqual(view.string, "$$\n\n$$")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 6, length: 0))

        let layout = try XCTUnwrap(view.layoutManager as? EditorSpellingLayout)
        let formatting = ShelterLiveFormatting()
        let font = NSFont.systemFont(ofSize: 16)
        var renderedEmptyFormula = false
        formatting.update(view, region: NSRange(location: 0, length: 6), font: font) {
            renderedEmptyFormula = true
        }
        try await Task.sleep(for: .milliseconds(150))
        formatting.update(view, region: NSRange(location: 0, length: 6), font: font) {}
        XCTAssertFalse(renderedEmptyFormula)
        XCTAssertFalse(formatting.hasPresentations(in: NSRange(location: 0, length: 6)))

        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.insertText("x", replacementRange: view.selectedRange())
        XCTAssertEqual(view.string, "$$\nx\n$$")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 4, length: 0))
        layout.ensureLayout(for: try XCTUnwrap(view.textContainer))

        editor.update("", size: 16, serif: false, document: "new-draft.md")
        view.insertText("$", replacementRange: view.selectedRange())
        XCTAssertEqual(view.string, "$$")
        view.insertText("$", replacementRange: view.selectedRange())
        XCTAssertEqual(view.string, "$$\n\n$$")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 3, length: 0))
        view.insertText("y", replacementRange: view.selectedRange())
        XCTAssertEqual(view.string, "$$\ny\n$$")
    }

    func testInlineMathUsesTheSurroundingTextBaseline() async throws {
        _ = NSApplication.shared
        let source = #"""
        - $\overline{(\cdot)}$ — Spatial filtering
        - $\widetilde{(\cdot)}$ — Density-weighted filtering
        - $\bar\rho$ — Filtered density

        이후 등장하는 $\widetilde c$, $\widetilde Z$, $\widetilde h_s$도 모두 이러한 방식으로 정의돼.
        Inline $\frac{a}{b}$ with descenders $x_j$.
        """#
        let layout = EditorSpellingLayout()
        let container = NSTextContainer(size: NSSize(width: 720, height: CGFloat.greatestFiniteMagnitude))
        let storage = NSTextStorage(string: source)
        let formatting = ShelterLiveFormatting()
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.delegate = EditorSpellingMarks.source
        layout.shelterFormatting = formatting
        layout.allowsNonContiguousLayout = true
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 720, height: 360), textContainer: container)
        view.appearance = NSAppearance(named: .darkAqua)
        view.backgroundColor = RemileStyle.canvas(dark: true, theme: .pop)
        view.textColor = RemileStyle.adaptiveNSColor(RemilePalette.popInk)
        view.textContainerInset = NSSize(width: 14, height: 14)
        let range = NSRange(location: 0, length: storage.length)
        let font = NSFont.systemFont(ofSize: 18)
        func update() { formatting.update(view, region: range, font: font, appearance: .darkAqua) {} }
        update()
        for _ in 0..<200 where formatting.inlineSeats.count < 8 {
            try await Task.sleep(for: .milliseconds(20))
            update()
        }
        XCTAssertEqual(formatting.inlineSeats.count, 8)
        layout.ensureLayout(for: container)
        for index in formatting.inlineSeats {
            let glyph = layout.glyphIndexForCharacter(at: index)
            let seat = try XCTUnwrap(formatting.seats[index])
            var lineGlyphs = NSRange()
            _ = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &lineGlyphs)
            let adjacent = layout.glyphIndexForCharacter(at: NSMaxRange(seat.range))
            XCTAssertTrue(NSLocationInRange(adjacent, lineGlyphs))
            XCTAssertLessThan(try XCTUnwrap(seat.baseline), font.pointSize * 1.6)
            XCTAssertEqual(layout.location(forGlyphAt: glyph).y, layout.location(forGlyphAt: adjacent).y, accuracy: 1)
        }
        XCTAssertEqual(storage.string, source)
        if let folder = ProcessInfo.processInfo.environment["REMILE_MARKDOWN_MATH_CAPTURES"] {
            let bounds = NSRect(x: 0, y: 0, width: view.bounds.width, height: layout.usedRect(for: container).maxY + 28)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: bounds))
            view.cacheDisplay(in: bounds, to: bitmap)
            let output = URL(fileURLWithPath: folder).appendingPathComponent("shelter-inline-baseline.png")
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output)
        }
    }
}
