import AppKit
import SwiftUI
import XCTest
@testable import Remile

final class TeXProjectInputTests: XCTestCase {
    func testReturnDoesNotContinueAListItemInsideMaths() throws {
        for line in [#"    \item an objective"#, #"    \item "#] {
            let source = "\\begin{align}\n" + line
            let change = try XCTUnwrap(EditorSourceEditing.newline(source, selection: NSRange(location: source.utf16.count, length: 0)))
            XCTAssertEqual(change.text, "\n    ")
            XCTAssertEqual(change.range.length, 0)
        }
        let list = "\\begin{itemize}\n    \\item an objective"
        let change = try XCTUnwrap(EditorSourceEditing.newline(list, selection: NSRange(location: list.utf16.count, length: 0)))
        XCTAssertEqual(change.text, "\n    \\item ")
    }

    func testEditorDefaultFontSizesPreserveSavedPreferences() throws {
        let suite = "remile.test.tex-font." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(PortableSettings.snapshot(defaults).preferences["latex.fontSize"], .number(14))
        XCTAssertEqual(PortableSettings.snapshot(defaults).preferences["markdown.fontSize"], .number(16))
        defaults.set(17, forKey: "latex.fontSize")
        defaults.set(18, forKey: "markdown.fontSize")
        XCTAssertEqual(PortableSettings.snapshot(defaults).preferences["latex.fontSize"], .number(17))
        XCTAssertEqual(PortableSettings.snapshot(defaults).preferences["markdown.fontSize"], .number(18))
    }

    @MainActor func testSoftWrapIndentCountsTabsAndCapsNarrowLines() throws {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 240))
        view.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        let source = "\tTabbed\n    Spaces\n" + String(repeating: " ", count: 40) + "Deep\nPlain"
        view.string = source
        EditorSoftWrapIndentation.apply(to: view)
        let storage = try XCTUnwrap(view.textStorage)
        let text = source as NSString
        func indent(_ marker: String) throws -> CGFloat {
            let index = text.range(of: marker).location
            return try XCTUnwrap(storage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle).headIndent
        }
        XCTAssertEqual(try indent("Tabbed"), try indent("Spaces"), accuracy: 0.5)
        let container = try XCTUnwrap(view.textContainer)
        XCTAssertLessThanOrEqual(try indent("Deep"), (container.size.width - 2 * container.lineFragmentPadding) * 0.9 + 0.5)
        XCTAssertEqual(try indent("Plain"), 0, accuracy: 0.1)
        XCTAssertEqual(view.string, source)
    }

    @MainActor func testCaptureSourceFontSizesWhenRequested() async throws {
        guard let folder = ProcessInfo.processInfo.environment["REMILE_FONT_CAPTURE"] else { throw XCTSkip("Set REMILE_FONT_CAPTURE to capture editor text sizes.") }
        _ = NSApplication.shared
        let source = "The main objectives of this work are to\n\\begin{itemize}\n    \\item Examine the model using data from several configurations and compare the resulting predictions.\n    \\item Investigate the influence of operating conditions while keeping the training samples constant.\n\\end{itemize}"
        for size in [14, 16, 17] {
            let editor = MarkdownEditorController()
            editor.texTheme = .remile
            let scroll = editor.makeView()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 360),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = scroll
            editor.update(source, size: CGFloat(size), serif: false, document: "font-comparison.tex")
            let view = try XCTUnwrap(editor.textView)
            try await Task.sleep(for: .milliseconds(50))
            window.orderFront(nil)
            scroll.layoutSubtreeIfNeeded()
            let rect = view.visibleRect
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
            view.cacheDisplay(in: rect, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("source-font-\(size).png"))
            editor.suspend()
            window.close()
        }
    }

    @MainActor func testSoftWrappedTeXLinesKeepSourceIndentWithoutEditingText() async throws {
        _ = NSApplication.shared
        let editor = MarkdownEditorController()
        editor.texTheme = .remile
        let scroll = editor.makeView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { editor.suspend(); window.close() }
        let source = "\\begin{itemize}\n    \\item " + String(repeating: "long objective text ", count: 8) + "\n\\end{itemize}"
        editor.update(source, size: 14, serif: false, document: "list.tex")
        let view = try XCTUnwrap(editor.textView)
        let text = source as NSString
        let item = text.range(of: #"\item"#).location
        let storage = try XCTUnwrap(view.textStorage)
        let selection = NSRange(location: item + 10, length: 0)
        view.setSelectedRange(selection)
        for _ in 0..<100 {
            let style = storage.attribute(.paragraphStyle, at: item, effectiveRange: nil) as? NSParagraphStyle
            if (style?.headIndent ?? 0) > 0 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let style = try XCTUnwrap(storage.attribute(.paragraphStyle, at: item, effectiveRange: nil) as? NSParagraphStyle)
        let space = (" " as NSString).size(withAttributes: [.font: try XCTUnwrap(view.font)]).width
        XCTAssertEqual(style.firstLineHeadIndent, 0, accuracy: 0.1)
        XCTAssertEqual(style.headIndent, 4 * space, accuracy: 0.5)
        let end = text.range(of: #"\end{itemize}"#).location
        let endStyle = try XCTUnwrap(storage.attribute(.paragraphStyle, at: end, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(endStyle.headIndent, 0, accuracy: 0.1)
        XCTAssertEqual(view.string, source)
        XCTAssertEqual(view.selectedRange(), selection)
        XCTAssertFalse(view.undoManager?.canUndo ?? false)
        if let folder = ProcessInfo.processInfo.environment["REMILE_SOFTWRAP_CAPTURE"] {
            window.orderFront(nil)
            scroll.layoutSubtreeIfNeeded()
            let rect = view.visibleRect
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
            view.cacheDisplay(in: rect, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("softwrap-14.png"))
        }
        XCTAssertTrue(window.makeFirstResponder(view))
        view.setSelectedRange(NSRange(location: item - 4, length: 0))
        view.insertText("    ", replacementRange: view.selectedRange())
        for _ in 0..<100 {
            let current = storage.attribute(.paragraphStyle, at: item + 4, effectiveRange: nil) as? NSParagraphStyle
            if abs((current?.headIndent ?? 0) - 8 * space) < 0.5 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let updated = try XCTUnwrap(storage.attribute(.paragraphStyle, at: item + 4, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(updated.headIndent, 8 * space, accuracy: 0.5)
        let undo = try XCTUnwrap(view.undoManager)
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(view.string, source)
        for _ in 0..<100 {
            let current = storage.attribute(.paragraphStyle, at: item, effectiveRange: nil) as? NSParagraphStyle
            if abs((current?.headIndent ?? 0) - 4 * space) < 0.5 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let restored = try XCTUnwrap(storage.attribute(.paragraphStyle, at: item, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(restored.headIndent, 4 * space, accuracy: 0.5)
    }

    func testBracketMatchingSkipsTeXCommentsAndEscapedDelimiters() throws {
        let source = #"\frac{😀 \} \verb|}| % }"# + "\n" + #"{inner}}{denom}"#
        let text = source as NSString
        let outer = text.range(of: "{😀").location
        let closing = NSMaxRange(text.range(of: "{inner}}")) - 1
        let result = try XCTUnwrap(EditorBracketMatch.find(in: text, at: outer + 1))
        XCTAssertEqual(result, EditorBracketMatch(bracket: outer, mate: closing))
        XCTAssertEqual(EditorBracketMatch.find(in: text, at: closing + 1), EditorBracketMatch(bracket: closing, mate: outer))
        XCTAssertNil(EditorBracketMatch.find(in: text, at: text.range(of: #"\}"#).location + 2))
        XCTAssertEqual(EditorBracketMatch.find(in: "text [unfinished", at: 6), EditorBracketMatch(bracket: 5, mate: nil))
        XCTAssertNil(EditorBracketMatch.find(in: ("[" + String(repeating: "a", count: 5_000) + "]") as NSString, at: 1))
        let literal = "\\begin{verbatim}\n(example)\n\\end{verbatim}" as NSString
        XCTAssertNil(EditorBracketMatch.find(in: literal, at: literal.range(of: "(").location + 1))
    }

    @MainActor func testBracketMarkFollowsTheCaretAndClearsForSelection() throws {
        _ = NSApplication.shared
        let editor = MarkdownEditorController()
        editor.texTheme = .remile
        let scroll = editor.makeView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { editor.suspend(); window.close() }

        let source = #"\frac{numerator}{denominator}"#
        editor.update(source, size: 17, serif: false, document: "fraction.tex")
        let view = try XCTUnwrap(editor.textView as? MarkdownSourceTextView)
        XCTAssertTrue(window.makeFirstResponder(view))
        view.setSelectedRange(NSRange(location: 6, length: 0))
        XCTAssertEqual(view.bracketMatch, EditorBracketMatch(bracket: 5, mate: 15))
        if let folder = ProcessInfo.processInfo.environment["REMILE_BRACKET_CAPTURE"] {
            window.orderFront(nil)
            scroll.layoutSubtreeIfNeeded()
            let rect = view.visibleRect
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
            view.cacheDisplay(in: rect, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("matched-braces.png"))
        }
        view.setSelectedRange(NSRange(location: 6, length: 3))
        XCTAssertNil(view.bracketMatch)
        XCTAssertEqual(view.string, source)
        XCTAssertFalse(view.undoManager?.canUndo ?? false)
    }

    @MainActor func testTypingTeXDelimitersPairsAndKeepsTheCaretInside() throws {
        _ = NSApplication.shared
        let editor = MarkdownEditorController()
        editor.texTheme = .remile
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.makeView()
        defer { editor.suspend(); window.close() }
        let view = try XCTUnwrap(editor.textView)
        XCTAssertTrue(window.makeFirstResponder(view))

        let source = #"$\left$"#
        editor.update(source, size: 15, serif: false, document: "test.tex")
        let caret = NSRange(location: source.utf16.count - 1, length: 0)
        view.setSelectedRange(caret)
        view.insertText("[", replacementRange: caret)
        XCTAssertEqual(view.string, #"$\left[\right]$"#)
        XCTAssertEqual(view.selectedRange().location, caret.location + 1)
        view.insertText("x", replacementRange: view.selectedRange())
        XCTAssertTrue(editor.textView(view, doCommandBy: #selector(NSResponder.insertTab(_:))))
        XCTAssertEqual(view.string, #"$\left[x\right]$"#)
        XCTAssertEqual(view.selectedRange().location, view.string.utf16.count - 1)

        editor.update("$c_$", size: 15, serif: false, document: "test.tex")
        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.insertText("{", replacementRange: view.selectedRange())
        XCTAssertEqual(view.string, "$c_{}$")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 4, length: 0))
    }

    @MainActor func testReturnContinuesAnIndentedTeXListInOneUndoStep() throws {
        _ = NSApplication.shared
        let editor = MarkdownEditorController()
        editor.texTheme = .remile
        let scroll = editor.makeView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { editor.suspend(); window.close() }

        let source = "\\begin{itemize}\n    \\item Existing text\n\\end{itemize}"
        editor.update(source, size: 17, serif: false, document: "list.tex")
        let view = try XCTUnwrap(editor.textView)
        let offset = NSMaxRange((source as NSString).range(of: "Existing text"))
        let caret = NSRange(location: offset, length: 0)
        view.setSelectedRange(caret)

        XCTAssertTrue(editor.textView(view, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(view.string, "\\begin{itemize}\n    \\item Existing text\n    \\item \n\\end{itemize}")
        XCTAssertEqual(view.selectedRange(), NSRange(location: offset + 11, length: 0))
        let undo = try XCTUnwrap(view.undoManager)
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(view.string, source)
    }

    @MainActor func testTeXSourceCanScrollPastTheEndWithoutAddingLines() throws {
        _ = NSApplication.shared
        let editor = MarkdownEditorController()
        editor.texTheme = .remile
        let scroll = editor.makeView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 420),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { editor.suspend(); window.close() }
        let view = try XCTUnwrap(editor.textView)
        let layout = try XCTUnwrap(view.layoutManager)
        let container = try XCTUnwrap(view.textContainer)
        let clip = scroll.contentView

        func scrollToEnd() {
            layout.ensureLayout(for: container)
            view.sizeToFit()
            scroll.tile()
            let proposed = clip.bounds.offsetBy(dx: 0, dy: clip.documentRect.height)
            clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        }

        for count in [1, 15, 70] {
            let source = Array(repeating: "Source line", count: count).joined(separator: "\n") + "\n"
            editor.update(source, size: 17, serif: false, document: "paper.tex")
            scrollToEnd()
            let end = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
            let point = clip.convert(NSPoint(x: 0, y: view.textContainerOrigin.y + end), from: view)
            XCTAssertGreaterThan(point.y, clip.bounds.minY)
            XCTAssertLessThan(point.y - clip.bounds.minY, clip.bounds.height * 0.26)
            XCTAssertEqual(view.string, source)
        }

        editor.texTheme = nil
        editor.update("One Markdown line", size: 17, serif: false, document: "note.md")
        scrollToEnd()
        XCTAssertEqual(clip.bounds.minY, 0, accuracy: 1)
    }

    @MainActor func testShrinkingTheTeXViewportKeepsTheVisibleCaretAboveThePreview() async throws {
        _ = NSApplication.shared
        let editor = MarkdownEditorController()
        editor.texTheme = .remile
        let scroll = editor.makeView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 420),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { editor.suspend(); window.close() }
        let view = try XCTUnwrap(editor.textView)
        let source = Array(repeating: "Source line", count: 60).joined(separator: "\n") + "\n$E = mc^2$"
        editor.update(source, size: 17, serif: false, document: "paper.tex")
        let layout = try XCTUnwrap(view.layoutManager)
        layout.ensureLayout(for: try XCTUnwrap(view.textContainer))
        view.sizeToFit()
        XCTAssertTrue(window.makeFirstResponder(view))
        let insertion = NSRange(location: (source as NSString).length - 1, length: 0)
        view.setSelectedRange(insertion)
        for _ in 0..<150 where editor.mathPreview.content == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(try XCTUnwrap(editor.mathPreview.content).document, "paper.tex")
        editor.mathPreview.overlaySize = CGSize(width: 650, height: 75)
        let clip = scroll.contentView
        func caret() -> CGRect {
            let glyph = layout.glyphIndexForCharacter(at: insertion.location - 1)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let origin = view.textContainerOrigin
            return clip.convert(line.offsetBy(dx: origin.x, dy: origin.y), from: view)
        }
        let y = caret().maxY + 10 - clip.bounds.height
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: y - clip.bounds.minY)).origin)
        XCTAssertEqual(caret().maxY, clip.bounds.maxY - 10, accuracy: 2)

        window.setContentSize(NSSize(width: 650, height: 335))
        scroll.tile()
        // Establish a clipped caret even if AppKit already adjusted the scroll position during tiling.
        let clippedY = caret().maxY - clip.bounds.height - 30
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: clippedY - clip.bounds.minY)).origin)
        XCTAssertGreaterThan(caret().maxY, clip.bounds.maxY)
        let originBeforeReveal = clip.bounds.origin
        editor.textViewDidChangeSelection(Notification(name: NSTextView.didChangeSelectionNotification, object: view))
        XCTAssertEqual(clip.bounds.origin, originBeforeReveal, "Caret adjustment must wait for the selection callback to finish")
        for _ in 0..<100 where clip.bounds.origin.y <= originBeforeReveal.y { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertGreaterThan(caret().midY, clip.bounds.minY)
        let previewTop = clip.bounds.maxY - editor.mathPreview.overlaySize.height - TeXMathPreviewStrip.bottomInset
        XCTAssertLessThanOrEqual(caret().maxY, previewTop)
        XCTAssertEqual(view.selectedRange(), insertion)
    }

    @MainActor func testSyncToSourceCentersExactMatchWhenEditorOpens() async throws {
        _ = NSApplication.shared
        let editor = MarkdownEditorController()
        editor.texTheme = .remile
        let lines = (0..<80).map { "Source line \($0)" }
        let source = lines.joined(separator: "\n")
        let range = (source as NSString).range(of: "line 45")
        editor.revealSync(.init(file: "body.tex", line: 45, range: range))

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = editor.makeView()
        window.contentView = scroll
        window.layoutIfNeeded()
        defer { editor.suspend(); window.close() }
        editor.update(source, size: 17, serif: false, document: "body.tex")

        let view = try XCTUnwrap(editor.textView)
        let layout = try XCTUnwrap(view.layoutManager)
        let container = try XCTUnwrap(view.textContainer)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let clip = scroll.contentView
        let origin = view.textContainerOrigin
        let bounds = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
        func distanceFromCenter() -> CGFloat { abs(clip.convert(bounds, from: view).midY - clip.bounds.midY) }
        for _ in 0..<100 where distanceFromCenter() > 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(view.selectedRange(), range)
        XCTAssertLessThanOrEqual(distanceFromCenter(), 2)
    }

    @MainActor func testFindRefreshDoesNotReplaceTheEditingSelection() async throws {
        _ = NSApplication.shared
        let editor = MarkdownEditorController()
        editor.texTheme = .remile
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.makeView()
        defer { editor.suspend(); window.close() }
        let view = try XCTUnwrap(editor.textView)
        editor.update("Edit here. Search result.", size: 17, serif: false, document: "test.tex")
        let find = editor.findState
        find.perform(.showFindInterface)
        find.query = "Search result"
        let editingRange = NSRange(location: 4, length: 0)
        XCTAssertTrue(window.makeFirstResponder(view))
        view.setSelectedRange(editingRange)
        for _ in 0..<150 where find.busy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(find.count, 1)
        XCTAssertEqual(view.selectedRange(), editingRange)

        view.setSelectedRange(editingRange)
        view.insertText("A", replacementRange: view.selectedRange())
        for _ in 0..<150 where find.busy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(find.visible)
        XCTAssertEqual(find.count, 1)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 5, length: 0))
        view.insertText("B", replacementRange: view.selectedRange())
        XCTAssertEqual(view.string, "EditAB here. Search result.")

        find.move(1)
        for _ in 0..<150 where find.busy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(view.selectedRange(), (view.string as NSString).range(of: "Search result"))
    }

    @MainActor func testFindKeepsNavigationPressedBeforeResultsArrive() async throws {
        let view = NSTextView()
        view.string = "alpha beta alpha beta alpha"
        let find = EditorFindState()
        find.view = view
        find.perform(.showFindInterface)
        view.setSelectedRange(NSRange(location: 12, length: 0))
        find.query = "alpha"
        XCTAssertTrue(find.busy)
        find.perform(.previousMatch)
        for _ in 0..<150 where find.busy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(view.selectedRange(), NSRange(location: 11, length: 5))

        view.setSelectedRange(NSRange(location: 0, length: 0))
        find.query = "beta"
        find.perform(.nextMatch)
        find.perform(.nextMatch)
        for _ in 0..<150 where find.busy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(view.selectedRange(), NSRange(location: 17, length: 4))
        find.close()
    }

    func testCompletionRanksCommandsByLaTeXContext() async throws {
        let index = TeXLocalCompletion()
        let file = "main.tex"
        let definitions = #"\newcommand{\civic}{}"#
        let cases: [(String, String)] = [
            (#"Following these studies~\ci"#, #"\cite{}"#),
            (#"\begin{align*}"# + "\n" + #"x \ci"#, #"\circ"#),
            (#"\begin{equation}"# + "\n" + #"x \ci"#, #"\circ"#),
            (#"\begin{multline*}"# + "\n" + #"x \ci"#, #"\circ"#),
            (#"$2 \ci"#, #"\circ"#),
            (#"\(x \ci"#, #"\circ"#),
            (#"\begin{align} x \end{align}"# + "\n" + #"Previous work~\ci"#, #"\cite{}"#),
            (#"% \begin{align}"# + "\n" + #"Previous work~\ci"#, #"\cite{}"#),
            (#"\begin{align} \text{Previous work~\ci"#, #"\cite{}"#),
            (#"\begin{verbatim} \begin{align} \end{verbatim}"# + "\n" + #"Previous work~\ci"#, #"\cite{}"#),
        ]
        for (source, expected) in cases {
            let caret = NSRange(location: source.utf16.count, length: 0)
            let generic = EditorCompletion.context(source, selection: caret, tex: true)
            let genericItems = try XCTUnwrap(generic?.items.map(\.label), source)
            XCTAssertEqual(genericItems.first, expected, source)
            XCTAssertTrue(genericItems.contains(#"\cite{}"#) && genericItems.contains(#"\circ"#), source)
            let project = await index.context(source, selection: caret, file: file, paths: [file],
                                              buffers: [file: definitions])
            let projectItems = try XCTUnwrap(project?.items.map(\.label), source)
            XCTAssertEqual(projectItems.first, expected, source)
            XCTAssertTrue(projectItems.contains(#"\civic"#), source)
        }
    }

    func testShortLaTeXPrefixesPrioritizeCommonCommandsAndNearbyUsage() async throws {
        let index = TeXLocalCompletion()
        let file = "main.tex"
        let setup = #"\usepackage{mhchem,xcolor}"# + "\n"
        let definitions = #"\newcommand{\cal}{} \newcommand{\capsdefault}{} \newcommand{\capsshape}{}"# + "\n" +
            #"\newcommand{\zonal}{} \newcommand{\zvalue}{} \newcommand{\frcoeff}[1]{}"#
        func labels(_ body: String, prefix: String) async throws -> [String] {
            let source = setup + body + prefix
            let selection = NSRange(location: source.utf16.count, length: 0)
            let context = await index.context(source, selection: selection, file: file, paths: [file, "journal.cls"],
                                              buffers: [file: source, "journal.cls": definitions])
            let completion = context ?? EditorCompletion.context(source, selection: selection, tex: true)
            return try XCTUnwrap(completion?.items.map(\.label), prefix)
        }

        let comments = "% " + String(repeating: #"\capsdefault "#, count: 8) + "\n"
        let normal = try await labels(comments + "See the other studies ", prefix: #"\c"#)
        XCTAssertEqual(Array(normal.prefix(5)), [#"\cite{}"#, #"\caption{}"#, #"\centering"#, #"\chapter{}"#, #"\color{}"#])
        XCTAssertTrue(normal.contains(#"\capsdefault"#))

        let chemistry = String(repeating: #"\ce{H2} "#, count: 5) + "\n"
        let used = try await labels(chemistry, prefix: #"\c"#)
        XCTAssertEqual(used.first, #"\ce{}"#)
        let exact = try await labels(chemistry, prefix: #"\cite"#)
        XCTAssertEqual(exact.first, #"\cite{}"#)
        let math = try await labels(chemistry + "$x ", prefix: #"\c"#)
        XCTAssertEqual(math.first, #"\cdot"#)
        let literal = try await labels("$x ", prefix: #"\frc"#)
        XCTAssertEqual(literal.first, #"\frcoeff{}"#)
        XCTAssertFalse(literal.contains(#"\frac{}{}"#))

        for (body, prefix, expected) in [("", #"\s"#, #"\section{}"#), ("", #"\r"#, #"\ref{}"#),
                                         ("", #"\i"#, #"\includegraphics{}"#), ("$x ", #"\f"#, #"\frac{}{}"#)] {
            let candidates = try await labels(body, prefix: prefix)
            XCTAssertEqual(candidates.first, expected, prefix)
        }
        let custom = try await labels(#"\zvalue \zvalue \zvalue "#, prefix: #"\z"#)
        XCTAssertEqual(custom.first, #"\zvalue"#)
        XCTAssertTrue(custom.contains(#"\zonal"#))
    }

    func testConfiguredTeXProvidesCompletionsForDeclaredPackages() async throws {
        let lookup = URL(fileURLWithPath: TeXConfiguration.current.directory).appendingPathComponent("kpsewhich")
        guard FileManager.default.isExecutableFile(atPath: lookup.path), TeXConfiguration.current.available else {
            throw XCTSkip("No configured TeX installation")
        }
        let index = TeXLocalCompletion()
        let file = "part.tex"
        let buffers = [
            "main.tex": #"\input{settings}\begin{document}\input{part}\end{document}"#,
            "settings.tex": #"\usepackage{acronym,booktabs,siunitx,tikz}"#,
        ]
        let report = TeXEnvironment.check(configuration: .current, buffers: buffers, root: nil)
        guard report.missingFiles.isEmpty && report.unverifiedFiles.isEmpty else { throw XCTSkip("Fixture packages are unavailable") }
        let cases = [(#"\newacro"#, #"\newacro{}"#, "acronym package"),
                     (#"\specialr"#, #"\specialrule{}{}{}"#, "booktabs package"),
                     (#"\qtyran"#, #"\qtyrange{}{}{}"#, "siunitx package"),
                     (#"\tikzsty"#, #"\tikzstyle"#, "tikz.code.tex")]
        for (source, expected, package) in cases {
            let range = NSRange(location: source.utf16.count, length: 0)
            let result = await index.context(source, selection: range, file: file, paths: buffers.keys.sorted(),
                                             buffers: buffers.merging([file: source], uniquingKeysWith: { $1 }), main: "main.tex")
            XCTAssertTrue(result?.items.contains { $0.insertion == expected && $0.detail == package } == true, source)
        }
        let absent = #"\qtyran"#
        let result = await index.context(absent, selection: NSRange(location: absent.utf16.count, length: 0), file: file,
                                         paths: [file], buffers: [file: absent])
        XCTAssertFalse(result?.items.contains { $0.detail == "siunitx package" } == true)
    }

    func testPackageDeclarationsKeepPublicCommandsAndExplicitArgumentSlots() {
        let source = #"""
        \RequirePackage [demo] {local-dependency}
        % \newcommand{\commented}{}
        \newcommand{\publicMacro}[2][default]{#1, #2}
        \NewDocumentCommand \modernMacro { O { {default} } m > { \TrimSpaces } m } {}
        \def\plainMacro#1#2{}
        \def\delimitedMacro#1,#2{}
        \newcommand{\internal@macro}{}
        \NewDocumentEnvironment{publicenv}{}{}{}
        """#
        let declarations = TeXCompletionDefinitions(TeXCompletionDefinitions.uncommented(source), publicOnly: true)
        XCTAssertEqual(declarations.commands, [#"\publicMacro{}"#, #"\modernMacro{}{}"#, #"\plainMacro{}{}"#, #"\delimitedMacro"#])
        XCTAssertEqual(declarations.environments, ["publicenv"])
        XCTAssertEqual(declarations.dependencies, ["local-dependency.sty"])
    }

    func testProjectAcronymsCompleteInProseWithPackageAndSentenceForms() async throws {
        let index = TeXLocalCompletion()
        var buffers = [
            "main.tex": #"\usepackage{acro,glossaries-extra}\input{sections/definitions}\include{body}"#,
            "sections/definitions.tex": """
                \\DeclareAcronym{les}{short=LES, long={large eddy simulation}}
                \\DeclareAcronym{dns}{short=DNS, short-plural-form=DNSes, long={direct numerical simulation, resolved}}
                \\newacronym{rms}{RMS}{root mean square}
                \\newabbreviation[shortplural=PDFs]{pdf}{PDF}{probability density function}
                \\acro{piv}[PIV]{particle image velocimetry}
                % \\acro{COMMENTED}{commented text}
                \\begin{verbatim}
                \\acro{EXAMPLE}{example text}
                \\end{verbatim}
                """,
            "unused.tex": #"\acro{DRAFT}{unrelated definition}"#,
        ]
        func context(_ source: String, caret: String? = nil) async -> EditorCompletion.Context? {
            await index.context(source, selection: NSRange(location: (caret ?? source).utf16.count, length: 0),
                                file: "body.tex", paths: [], buffers: buffers, main: "main.tex")
        }
        let cases: [(String, [String])] = [
            ("LES", [#"\Ac{les}"#, #"\ac{les}"#]),
            ("We used LES", [#"\ac{les}"#, #"\Ac{les}"#]),
            ("We used LES. LESs", [#"\Acp{les}"#, #"\acp{les}"#]),
            ("We used DNSes", [#"\acp{dns}"#, #"\Acp{dns}"#]),
            ("We used RMS", [#"\gls{rms}"#, #"\Gls{rms}"#]),
            ("PDFs", [#"\Glspl{pdf}"#, #"\glspl{pdf}"#]),
            ("We used PIV", [#"\ac{piv}"#, #"\Ac{piv}"#]),
        ]
        for (source, expected) in cases {
            let result = await context(source)
            XCTAssertEqual(result?.items.map(\.insertion), expected, source)
        }
        let result = await context("Used LES, here.", caret: "Used LES")
        XCTAssertEqual(result?.range, NSRange(location: 5, length: 3))
        XCTAssertEqual(result?.items.first?.detail, "large eddy simulation")
        for source in ["% LES", "We used LE", "DRAFT", "COMMENTED", "EXAMPLE", #"\label{LES"#, #"\ce{LES"#,
                       #"$LES"#, #"$$ LES"#, #"\( LES"#, #"\[ LES"#, "\\begin{align*}\nLES",
                       #"\begin{equation}\text{LES"#, #"\begin{math}LES"#, #"\begin{flalign*}LES"#, #"\verb|LES"#, "\\begin{lstlisting}\nLES"] {
            let unwanted = await context(source)
            XCTAssertNil(unwanted, source)
        }
        let midway = await context("Used LESsolver", caret: "Used LES")
        XCTAssertNil(midway)
        let preparations = await index.preparations
        _ = await context("Another LES")
        let currentPreparations = await index.preparations
        XCTAssertEqual(currentPreparations, preparations)
        buffers["sections/definitions.tex"] = #"\DeclareAcronym{les2}{short=LES,long=updated}"#
        let updated = await context("Used LES")
        XCTAssertEqual(updated?.items.first?.insertion, #"\ac{les2}"#)
    }

    @MainActor func testPlainAcronymPopupDismissesOnSpaceAndInsertsOnSelection() async throws {
        _ = NSApplication.shared
        let editor = MarkdownEditorController()
        editor.texTheme = .remile
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.makeView()
        defer { editor.suspend(); window.close() }
        let view = try XCTUnwrap(editor.textView)
        let index = TeXLocalCompletion()
        editor.citationCompletion = { source, range, _ in
            await index.context(source, selection: range, file: "main.tex", paths: [],
                                buffers: ["main.tex": #"\acro{les}[LES]{large eddy simulation}"#])
        }
        func key(_ characters: String, _ code: UInt16) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        }
        func typeAcronym() async throws {
            editor.update("Used ", size: 17, serif: false, document: "main.tex")
            XCTAssertTrue(window.makeFirstResponder(view))
            view.setSelectedRange(NSRange(location: 5, length: 0))
            for character in "LES" { view.insertText(String(character), replacementRange: view.selectedRange()) }
            for _ in 0..<80 where window.childWindows?.contains(where: \.isVisible) != true {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(window.childWindows?.contains(where: \.isVisible) == true)
        }
        try await typeAcronym()
        view.keyDown(with: try key(" ", 49))
        XCTAssertEqual(view.string, "Used LES ")
        XCTAssertFalse(window.childWindows?.contains(where: \.isVisible) == true)
        try await typeAcronym()
        view.keyDown(with: try key("\t", 48))
        XCTAssertTrue(view.string.hasPrefix("Used LES"))
        XCTAssertFalse(window.childWindows?.contains(where: \.isVisible) == true)

        editor.find(.showFindInterface)
        editor.findState.query = "Used"
        for _ in 0..<100 where editor.findState.busy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(editor.findState.count, 1)
        try await typeAcronym()
        view.keyDown(with: try key("\r", 36))
        XCTAssertEqual(view.string, #"Used \ac{les}"#)
        XCTAssertTrue(editor.findState.visible)
    }

    @MainActor func testAcronymCommandCompletionInsertsItsArgument() async throws {
        _ = NSApplication.shared
        let editor = MarkdownEditorController()
        editor.texTheme = .remile
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.makeView()
        defer { editor.suspend(); window.close() }
        let view = try XCTUnwrap(editor.textView)
        let completion = TeXLocalCompletion()
        let buffers = ["settings.tex": #"\usepackage[printonlyused,nolist,withpage]{acronym}"#]
        editor.citationCompletion = { source, range, _ in
            await completion.context(source, selection: range, file: "part.tex", paths: ["settings.tex", "part.tex"], buffers: buffers)
        }
        let accept = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        for source in ["", "{}"] {
            editor.update(source, size: 17, serif: false, document: "part.tex")
            XCTAssertTrue(window.makeFirstResponder(view))
            view.setSelectedRange(NSRange(location: 0, length: 0))
            view.insertText(#"\a"#, replacementRange: view.selectedRange())
            for _ in 0..<80 where window.childWindows?.contains(where: \.isVisible) != true {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(window.childWindows?.contains(where: \.isVisible) == true)
            view.keyDown(with: accept)
            XCTAssertEqual(view.string, #"\ac{}"#)
            XCTAssertEqual(view.selectedRange(), NSRange(location: 4, length: 0))
        }
    }

    @MainActor func testFastTeXAcceptanceBeforeProjectSuggestionsAppear() async throws {
        _ = NSApplication.shared
        let editor = MarkdownEditorController()
        editor.texTheme = .remile
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.makeView()
        defer { editor.suspend(); window.close() }
        let view = try XCTUnwrap(editor.textView)
        let completion = TeXLocalCompletion()
        let buffers = ["settings.tex": #"\usepackage{acronym,mhchem}\newcommand{\sample}[2]{}"#]
        editor.citationCompletion = { source, range, _ in
            do { try await Task.sleep(for: .milliseconds(30)) } catch { return nil }
            return await completion.context(source, selection: range, file: "part.tex",
                                            paths: ["settings.tex", "part.tex"], buffers: buffers)
        }
        func key(_ characters: String, _ code: UInt16) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        }
        let enter = try key("\r", 36), tab = try key("\t", 48), letter = try key("H", 4)
        func start(_ command: String, tail: String = "") {
            editor.update(tail, size: 17, serif: false, document: "part.tex")
            XCTAssertTrue(window.makeFirstResponder(view))
            view.setSelectedRange(NSRange(location: 0, length: 0))
            for character in command { view.insertText(String(character), replacementRange: view.selectedRange()) }
        }
        @MainActor func waitFor(_ expected: String, file: StaticString = #filePath, line: UInt = #line) async throws {
            for _ in 0..<100 where view.string != expected { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(view.string, expected, file: file, line: line)
        }
        for (command, tail, accept, expected) in [(#"\cite"#, "", enter, #"\cite{H}"#),
                                                (#"\ac"#, "", tab, #"\ac{H}"#),
                                                (#"\ce"#, "{}", enter, #"\ce{H}"#),
                                                (#"\sample"#, "", tab, #"\sample{H}{}"#)] {
            start(command, tail: tail)
            XCTAssertFalse(window.childWindows?.contains(where: \.isVisible) == true)
            view.keyDown(with: accept)
            view.keyDown(with: letter)
            try await waitFor(expected)
        }
        start(#"\unknowncommand"#)
        view.keyDown(with: enter)
        try await waitFor("\\unknowncommand\n")

        start(#"\a"#)
        for _ in 0..<100 where window.childWindows?.contains(where: \.isVisible) != true {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(window.childWindows?.contains(where: \.isVisible) == true)
        view.insertText("c", replacementRange: view.selectedRange())
        XCTAssertTrue(window.childWindows?.contains(where: \.isVisible) == true, "Typing keeps the popup in place during refresh")
        view.keyDown(with: enter)
        try await waitFor(#"\ac{}"#)

        start(#"\ce"#)
        view.keyDown(with: enter)
        view.keyDown(with: try key("\u{1b}", 53))
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(view.string, #"\ce"#, "Escape cancels an acceptance that has not resolved")
    }

    func testCitationShortlistPreservesContextAndKeyPriority() {
        let project = ReferenceCitationIndex([
            ReferenceRecord(key: "Galaxy", fields: ["title": "Observations of distant galaxies"]),
        ])
        let library = ReferenceCitationIndex([
            ReferenceRecord(key: "Combustion", fields: [
                "title": "Machine learning for turbulent combustion",
                "abstract": "Machine learning and turbulent combustion models.",
            ]),
            ReferenceRecord(key: "GalaxySurvey", fields: ["title": "A survey of distant galaxies"]),
        ])
        let context = "Recent research uses machine learning in turbulent combustion"
        func keys(_ query: String, limit: Int, context: String, excluding: Set<String> = []) -> [String] {
            ReferenceCitationCompletion.suggestions(query: query, project: project, library: library,
                                                    limit: limit, context: context, excluding: excluding)
                .map { $0.record.citationKey }
        }
        let ranked = keys("", limit: 3, context: context)
        XCTAssertEqual(ranked, ["Combustion", "Galaxy", "GalaxySurvey"])
        XCTAssertEqual(keys("", limit: 1, context: context), Array(ranked.prefix(1)))
        XCTAssertEqual(keys("Galaxy", limit: 1, context: context), ["Galaxy"])
        XCTAssertEqual(keys("", limit: 1, context: ""), ["Galaxy"])
        XCTAssertEqual(keys("", limit: 1, context: context, excluding: ["Combustion"]), ["Galaxy"])
    }

    @MainActor func testCitationCompletionInsertsASeparatorWhenTypingAnotherKey() async throws {
        _ = NSApplication.shared
        let editor = MarkdownEditorController()
        editor.texTheme = .remile
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.makeView()
        defer { editor.suspend(); window.close() }
        let view = try XCTUnwrap(editor.textView)
        let session = ReferenceCitationSession(context: UUID().uuidString)
        let bibliography = ["main.bib": "@misc{Alpha, title={First}}\n@misc{Beta, title={Second}}"]
        editor.citationCompletion = { source, range, appending in
            await session.completion(source: source, selection: range, buffers: bibliography, appending: appending)
        }
        let accept = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        let unfinished = #"\citep{Al"#
        let finished = #"\citep{Alpha}"#
        for (next, expected) in [("}", finished), ("B", #"\citep{Alpha, B}"#)] {
            editor.update(unfinished, size: 17, serif: false, document: "test.tex")
            view.setSelectedRange(NSRange(location: unfinished.utf16.count, length: 0))
            editor.complete()
            for _ in 0..<80 where window.childWindows?.contains(where: \.isVisible) != true {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(window.childWindows?.contains(where: \.isVisible) == true)
            view.keyDown(with: accept)
            XCTAssertEqual(view.string, finished)
            XCTAssertEqual(view.selectedRange().location, finished.utf16.count - 1)
            view.insertText(next, replacementRange: view.selectedRange())
            XCTAssertEqual(view.string, expected)
        }
    }

    @MainActor func testScrollableCitationPanelShowsWholeRowsAsSelectionMoves() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 560, height: 400))
        window.contentView = view
        let completion = EditorCompletionPanel()
        defer { completion.dismiss(); window.close() }
        let items = (1...9).map { number in
            EditorCompletion.Item(label: "A long reference title with repeated words · \(number)",
                                  insertion: "Key\(number)",
                                  citation: .init(metadata: "Example et al. · 2025",
                                                  fullMetadata: "Example et al. · 2025",
                                                  key: "Key\(number)", source: "main.bib", appends: false))
        }
        let caret = NSRange(location: 0, length: 0)
        let down = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125))
        for theme in [WorkspaceVisualTheme.retro, .pop] {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                window.appearance = NSAppearance(named: appearance)
                XCTAssertTrue(window.makeFirstResponder(view))
                completion.visualTheme = theme
                completion.show(in: view, tex: true, custom: .init(range: caret, items: items))
                let panel = try XCTUnwrap(window.childWindows?.first?.contentView)
                panel.layoutSubtreeIfNeeded()
                let stack = try XCTUnwrap(panel.subviews.first as? NSStackView)
                let scroll = try XCTUnwrap(stack.arrangedSubviews.compactMap { $0 as? NSScrollView }.first)
                let document = try XCTUnwrap(scroll.documentView)
                let rows = try XCTUnwrap(document.subviews.first as? NSStackView).arrangedSubviews
                let footer = try XCTUnwrap(stack.arrangedSubviews.last)
                XCTAssertFalse(scroll.frame.intersects(footer.frame))
                func checkVisible(_ row: NSView) {
                    let frame = row.convert(row.bounds, to: document)
                    XCTAssertTrue(scroll.documentVisibleRect.insetBy(dx: -0.5, dy: -0.5).contains(frame),
                                  "The selected citation must fit inside the scroll viewport.")
                }
                checkVisible(rows[4])
                for row in rows.dropFirst() {
                    XCTAssertTrue(completion.key(down))
                    checkVisible(row)
                }
                if let directory = ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] {
                    let bitmap = try XCTUnwrap(panel.bitmapImageRepForCachingDisplay(in: panel.bounds))
                    panel.cacheDisplay(in: panel.bounds, to: bitmap)
                    let name = "citations-\(theme.rawValue.lowercased())-\(appearance == .aqua ? "light" : "dark").png"
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                        to: URL(fileURLWithPath: directory).appendingPathComponent(name))
                }
                completion.dismiss()
            }
        }
    }

    @MainActor func testCitationPanelClosesWhenEditorIsHiddenOrCovered() async throws {
        _ = NSApplication.shared
        let editor = MarkdownEditorController()
        let source = #"\cite{Example"#
        let session = ReferenceCitationSession(context: UUID().uuidString)
        let bibliography = ["main.bib": "@misc{Example, title={Example citation}}"]
        var delaysCompletion = false
        var waitingForCompletion = false
        var completedRequest = false
        editor.citationCompletion = { text, range, appending in
            defer { if delaysCompletion { completedRequest = true } }
            if delaysCompletion {
                waitingForCompletion = true
                try? await Task.sleep(for: .seconds(1))
            }
            return await session.completion(source: text, selection: range, buffers: bibliography, appending: appending)
        }
        func content(foreground: Bool, covered: Bool = false) -> some View {
            MarkdownEditor(source: .constant(source), controller: editor, size: 17, serif: false,
                           texTheme: .remile, documentID: "main.tex")
                .environment(\.workspaceForeground, foreground)
                .environment(\.workspaceCoveredByModal, covered)
        }
        let host = NSHostingView(rootView: content(foreground: true))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { editor.suspend(); window.close() }
        host.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(editor.textView)
        let caret = NSRange(location: source.utf16.count, length: 0)
        func waitFor(_ condition: () -> Bool) async throws {
            for _ in 0..<80 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(condition())
        }
        func openCitation() {
            view.setSelectedRange(caret)
            editor.complete()
        }
        func showsCitation() -> Bool { window.childWindows?.contains(where: \.isVisible) == true }
        for covered in [false, true] {
            openCitation()
            try await waitFor { showsCitation() }
            host.rootView = content(foreground: covered, covered: covered)
            host.layoutSubtreeIfNeeded()
            try await waitFor { !showsCitation() }
            XCTAssertEqual(view.string, source)
            XCTAssertEqual(view.selectedRange(), caret)
            host.rootView = content(foreground: true)
            host.layoutSubtreeIfNeeded()
        }

        delaysCompletion = true
        openCitation()
        try await waitFor { waitingForCompletion }
        host.rootView = content(foreground: false)
        host.layoutSubtreeIfNeeded()
        try await waitFor { completedRequest }
        XCTAssertFalse(showsCitation())
        XCTAssertEqual(view.string, source)
    }

    @MainActor func testCitationsCloseAcrossWorkspaceNavigation() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = #"\cite{Example"#
        try source.write(to: directory.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try "@misc{Example, title={Example citation}}"
            .write(to: directory.appendingPathComponent("main.bib"), atomically: true, encoding: .utf8)
        let home = HomeModel(index: LibraryIndex(location: directory.appendingPathComponent("search.sqlite")),
                             overleaf: OverleafLibrary(directory: directory.appendingPathComponent("Overleaf")))
        let project = try TeXProject(directory, historyEnabled: false)
        home.texProject = project
        home.resumeEditor()
        let host = NSHostingView(rootView: ReadingShell(home: home, reader: home.reader))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { project.releaseEditorAssistance(); window.close() }
        host.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(project.sourceEditor.textView)
        let destinations: [() -> Void] = [
            { home.showWorkspace(.home) }, { home.showWorkspace(.search) },
            { home.showWorkspace(.reference) }, { home.overleaf.browsing = true },
            { home.showWorkspace(.shelter) }, { home.showWorkspace(.extensions) },
        ]
        func showsCitation() -> Bool { window.childWindows?.contains(where: \.isVisible) == true }
        for goTo in destinations {
            home.resumeEditor()
            host.layoutSubtreeIfNeeded()
            view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
            project.sourceEditor.complete()
            for _ in 0..<80 where !showsCitation() { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(showsCitation())
            goTo()
            for _ in 0..<80 where showsCitation() { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(showsCitation())
            XCTAssertEqual(view.string, source)
        }
    }

    @MainActor func testHiddenWorkspaceReleasesCompletionIndexAndRebuildsItOnDemand() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try #"\documentclass{article}\label{eq:initial}"#
            .write(to: root.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        weak var previous: TeXLocalCompletion?
        let source = #"\ref{eq:"#
        let selection = NSRange(location: source.utf16.count, length: 0)
        do {
            let index = project.localCompletion
            previous = index
            let result = await index.context(source, selection: selection, file: project.selected,
                                             paths: project.treeFiles, buffers: project.buffers)
            XCTAssertEqual(result?.items.first?.label, "eq:initial")
        }
        XCTAssertNotNil(previous)
        project.releaseEditorAssistance()
        XCTAssertNil(previous)

        let updated = #"\documentclass{article}\label{eq:updated}"#
        project.updateBuffer("main.tex", to: updated)
        let result = await project.localCompletion.context(source, selection: selection, file: project.selected,
                                                           paths: project.treeFiles, buffers: project.buffers)
        XCTAssertEqual(result?.items.first?.label, "eq:updated")
        XCTAssertEqual(project.buffers["main.tex"], updated)
    }

    @MainActor func testEditorBindingInvalidatesOnlyTheEditedSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = #"\documentclass{article}"#
        try original.write(to: root.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try "Another source".write(to: root.appendingPathComponent("part.tex"), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        let hashes = project.sourceHashes
        let binding = project.source
        let revision = project.editRevision
        binding.wrappedValue = original
        XCTAssertEqual(project.editRevision, revision)
        XCTAssertEqual(project.cachedSourceHashCount, 2)

        let edited = original + "\n% An edit"
        binding.wrappedValue = edited
        XCTAssertEqual(project.editRevision, revision + 1)
        XCTAssertEqual(project.cachedSourceHashCount, 1)
        XCTAssertEqual(project.sourceHashes["part.tex"], hashes["part.tex"])
        XCTAssertEqual(project.sourceHashes["main.tex"], SourceDigest.sha256(edited))
        XCTAssertTrue(project.save())
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("main.tex"), encoding: .utf8), edited)
        XCTAssertFalse(project.dirty)
    }

    @MainActor func testBuildLogSeparatesMessagesAndRevealsNestedSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let manager = FileManager.default
        let sections = root.appendingPathComponent("Sections")
        try manager.createDirectory(at: sections, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        try "\\documentclass{article}".write(to: root.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        let file = "Sections/Study design.tex"
        try String(repeating: "A line.\n", count: 25).write(to: root.appendingPathComponent(file), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        let log = #"""
        This is pdfTeX, Version 3
        (./main.tex
        ("./Sections/Study design.tex"
        LaTeX Font Warning: Font shape unavailable
        (Font)              size substituted on input line 7.
        Underfull \hbox (badness 10000) in paragraph at lines 12--18
        []\OT1/cmr/m/n/10 text ignored
        Overfull \vbox (4.56pt too high) has occurred while \output is active []
        )
        LaTeX Warning: Citation undefined on input line 2.
        )
        """#
        let diagnostics = TeXDiagnostics.parse(log)
        XCTAssertEqual(diagnostics.map(\.severity), [.warning, .info, .info, .warning])
        XCTAssertEqual(diagnostics.map(\.line), [7, 12, nil, 2])
        XCTAssertEqual(diagnostics.map(\.file), ["./" + file, "./" + file, "./" + file, "./main.tex"])
        XCTAssertEqual(diagnostics[0].displayMessage, "Font shape unavailable size substituted on input line 7.")
        XCTAssertFalse(diagnostics[1].message.contains("ignored"))
        XCTAssertFalse(diagnostics[2].message.contains("[]"))
        project.diagnostics = diagnostics
        XCTAssertEqual(project.diagnosticPanel.visible.map(\.id), TeXDiagnostics.displayed(diagnostics).map(\.id))
        XCTAssertEqual(project.diagnosticPanel.grouped[.warning]?.count, 2)
        XCTAssertEqual(project.diagnosticPanel.severity, .warning)
        project.diagnostics = TeXDiagnostics.parse("! Emergency stop.\n./main.tex:3: Undefined control sequence.")
        XCTAssertEqual(project.diagnosticPanel.visible.count, 1)
        XCTAssertEqual(project.diagnosticPanel.primaryError?.line, 3)
        XCTAssertNil(project.diagnosticPanel.grouped[.warning])
        project.diagnostics = []
        XCTAssertNil(project.diagnosticPanel.primaryError)
        XCTAssertNil(project.diagnosticPanel.severity)
        project.reveal(diagnostics[1])
        XCTAssertEqual(project.selected, file)
        XCTAssertEqual(project.sourceJump?.location.line, 11)
        project.reveal(diagnostics[2])
        XCTAssertEqual(project.sourceJump?.marksLine, false)
    }

    @MainActor func testRestoreBibliographyRequiresTheOriginalProjectFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let source = "\\documentclass{article}\n\\bibliographystyle{plain}\n\\bibliography{reference}\n"
        let compiled = "\\begin{thebibliography}{1}\n\\bibitem{demo} Example.\n\\end{thebibliography}"
        let embedded = try TeXSourceTools.inlineBibliography(source, bbl: compiled, keepOrigin: true)
        let main = root.appendingPathComponent("main.tex")
        let references = root.appendingPathComponent("reference.bib")
        try embedded.write(to: main, atomically: true, encoding: .utf8)
        try "@misc{demo, title={Example}}".write(to: references, atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        let edit = try TeXTools.prepare("restore-bibliography", project: project, file: "main.tex")
        XCTAssertEqual(edit.source, source)
        XCTAssertEqual(edit.references, ["reference.bib"])
        try manager.removeItem(at: references)
        XCTAssertThrowsError(try TeXTools.prepare("restore-bibliography", project: project, file: "main.tex"))
        XCTAssertEqual(project.buffers["main.tex"], embedded)
    }

    func testInputSuggestionsNarrowFromOpeningBraceAndReplaceAnExistingArgument() async throws {
        let completion = TeXLocalCompletion()
        let paths = ["code/sample.txt", "contents/0_acronyms.tex", "contents/1_introduction", "setup/settings.tex"]
        for (prefix, expected) in [("", paths), ("c", Array(paths.prefix(3))), ("co", Array(paths.prefix(3))), ("cont", Array(paths[1...2]))] {
            let text = "% Contents\n\\input{" + prefix
            let result = await completion.context(text, selection: NSRange(location: text.utf16.count, length: 0), file: "main.tex", paths: paths, buffers: [:])
            XCTAssertEqual(result?.items.map(\.label), expected)
        }
        let prefix = "\\input{contents/0_", source = prefix + "old} % keep"
        let result = await completion.context(source, selection: NSRange(location: prefix.utf16.count, length: 0), file: "main.tex", paths: paths, buffers: [:])
        let context = try XCTUnwrap(result)
        let item = try XCTUnwrap(context.items.first)
        XCTAssertEqual((source as NSString).replacingCharacters(in: context.range, with: item.insertion), "\\input{contents/0_acronyms} % keep")
    }

    func testGraphicPathsAfterOptionsAndLineBreak() async throws {
        let completion = TeXLocalCompletion()
        let prefix = "\\includegraphics[height=0.2\\textheight] % figure size\n  {figures/"
        let paths = ["figures/mesh_1.png", "figures/mesh_2.pdf", "figures/notes.tex"]
        let result = await completion.context(prefix + "}", selection: NSRange(location: prefix.utf16.count, length: 0), file: "main.tex", paths: paths, buffers: [:])
        let context = try XCTUnwrap(result)
        XCTAssertEqual(context.items.map(\.insertion), ["figures/mesh_1.png}", "figures/mesh_2.pdf}"])
        let comment = "% \\includegraphics{figures/"
        let insideComment = await completion.context(comment, selection: NSRange(location: comment.utf16.count, length: 0), file: "main.tex", paths: paths, buffers: [:])
        XCTAssertNil(insideComment)
    }

    @MainActor func testReplacingAnOverleafAttachmentKeepsItsPathAndRecoversTheOriginal() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = scratch.appendingPathComponent("Working")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let target = root.appendingPathComponent("figure.pdf")
        let updated = scratch.appendingPathComponent("updated.pdf")
        let previous = Data("%PDF original".utf8), incoming = Data("%PDF replacement".utf8)
        try previous.write(to: target)
        try incoming.write(to: updated)
        try Data("Main\n".utf8).write(to: root.appendingPathComponent("main.tex"))
        let project = try TeXProject(root, historyEnabled: false)
        let revision = project.fileRevision
        try project.replaceAttachment("figure.pdf", with: updated)
        XCTAssertEqual(project.fileRevision, revision + 1)
        XCTAssertEqual(try Data(contentsOf: target), incoming)
        XCTAssertTrue(project.treeFiles.contains("figure.pdf"))
        XCTAssertFalse(project.treeFiles.contains("updated.pdf"))

        let recovery = try XCTUnwrap(OverleafDraft.recoveredCopies(root))
        let copies = try FileManager.default.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil)
        let recovered = try XCTUnwrap(copies.first).appendingPathComponent("figure.pdf")
        XCTAssertEqual(try Data(contentsOf: recovered), previous)
    }

    @MainActor func testFolderDropPreservesNestedFilesAndUnsavedSource() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = folder.appendingPathComponent("Project"), incoming = folder.appendingPathComponent("Sections")
        let manager = FileManager.default
        try manager.createDirectory(at: root.appendingPathComponent("contents"), withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        try manager.createDirectory(at: incoming.appendingPathComponent("nested/empty"), withIntermediateDirectories: true)
        try "\\documentclass{article}".write(to: root.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try "Imported source".write(to: incoming.appendingPathComponent("nested/part.tex"), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        project.updateBuffer("main.tex", to: "Unsaved editing")

        await project.drop([incoming], into: "contents")
        let path = "contents/Sections/nested/part.tex"
        XCTAssertTrue(project.treeFiles.contains(path))
        XCTAssertTrue(project.treeFolders.contains("contents/Sections/nested/empty"))
        XCTAssertEqual(project.buffers[path], "Imported source")
        XCTAssertEqual(project.buffers["main.tex"], "Unsaved editing")
        XCTAssertEqual(project.fileRevision, 1)
        await project.drop([incoming], into: "contents")
        XCTAssertEqual(project.treeFiles.filter { $0 == path }.count, 1)
        XCTAssertEqual(project.fileRevision, 1)
    }
}
