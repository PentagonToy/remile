import AppKit
import XCTest
@testable import Remile

final class TeXMathEditingTests: XCTestCase {
    func testFractionWrapsOnlyABalancedMathSelection() throws {
        let source = #"😀 $x^{2}+y$"#
        let selection = (source as NSString).range(of: "x^{2}+y")
        let change = try XCTUnwrap(TeXMathEditing.fraction(source, selection: selection))
        let result = (source as NSString).replacingCharacters(in: change.range, with: change.text)
        XCTAssertEqual(result, #"😀 $\frac{x^{2}+y}{}$"#)
        XCTAssertEqual((result as NSString).substring(from: change.selection.location), "}$")
        for text in ["path/pdf", "% $path$", #"\verb|$path$|"#, #"$\text{path}$"#] {
            XCTAssertNil(TeXMathEditing.fraction(text, selection: (text as NSString).range(of: "path")))
        }
        XCTAssertNil(TeXMathEditing.fraction(source, selection: (source as NSString).range(of: "x^{2")))
    }

    @MainActor func testSlashKeyWrapsSelectionInOneUndoStep() throws {
        _ = NSApplication.shared
        let editor = MarkdownEditorController()
        editor.texTheme = .remile
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 360), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.makeView()
        defer { editor.suspend(); window.close() }
        editor.update("$x+y$", size: 15, serif: false, document: "main.tex")
        let view = try XCTUnwrap(editor.textView)
        XCTAssertTrue(window.makeFirstResponder(view))
        view.setSelectedRange(NSRange(location: 1, length: 3))
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "/", charactersIgnoringModifiers: "/", isARepeat: false, keyCode: 44))
        view.keyDown(with: event)
        XCTAssertEqual(view.string, #"$\frac{x+y}{}$"#)
        XCTAssertEqual(view.selectedRange().location, 12)
        view.undoManager?.undo()
        XCTAssertEqual(view.string, "$x+y$")
    }

    func testMatrixNavigationSkipsEscapesAndNestedCells() {
        let (source, selection) = input(#"$\begin{pmatrix}a\&b & c¦ \\[2pt] d & e\end{pmatrix}$"#)
        let text = source as NSString
        XCTAssertEqual(TeXMathEditing.matrixDestination(source, selection: selection, backwards: false), text.range(of: "d &").location)
        XCTAssertEqual(TeXMathEditing.matrixDestination(source, selection: selection, backwards: true), text.range(of: #"a\&"#).location)
        for example in [#"$a¦ & b$"#, #"% $\begin{matrix}a¦ & b\end{matrix}$"#, #"$\begin{cases}a¦ & b$"#] {
            let (source, selection) = input(example)
            XCTAssertNil(TeXMathEditing.matrixDestination(source, selection: selection, backwards: false))
        }
    }

    func testCompletionUsesCommandBoundariesAndPreservesArguments() throws {
        func context(_ text: String, tex: Bool = true) -> EditorCompletion.Context? {
            let (source, selection) = input(text)
            return EditorCompletion.context(source, selection: selection, tex: tex)
        }
        XCTAssertEqual(context(#"See \¦"#)?.items.first?.insertion, #"\begin{}"#)
        XCTAssertNil(context(#"See \¦"#, tex: false))
        XCTAssertNil(context(#"line \\¦"#))
        XCTAssertNil(context(#"% \¦"#))
        XCTAssertNil(context("\\begin{verbatim}\n\\fr¦\n\\end{verbatim}"))
        XCTAssertNil(context("Email editor@a¦"))
        XCTAssertNil(context("Use @a¦"))
        XCTAssertNil(context("List @/¦", tex: false))
        XCTAssertNil(context(#"\fr¦other"#))
        XCTAssertNil(context(#"\¦existing"#))
        for tex in [true, false] {
            XCTAssertEqual(context("$@/¦$", tex: tex)?.items.first?.insertion, #"\frac{}{}"#)
            XCTAssertEqual(context("$@a¦$", tex: tex)?.items.first?.insertion, #"\alpha"#)
            XCTAssertEqual(context(#"$\¦$"#, tex: tex)?.items.first?.insertion, #"\frac{}{}"#)
            XCTAssertTrue(context(#"$\frc¦$"#, tex: tex)?.items.contains { $0.insertion == #"\frac{}{}"# } == true)
            let current = try XCTUnwrap(context(#"$\fr¦c{a}{b}$"#, tex: tex))
            let fraction = try XCTUnwrap(current.items.first { $0.label == #"\frac{}{}"# })
            let edited = (#"$\frc{a}{b}$"# as NSString).replacingCharacters(in: current.range, with: fraction.insertion)
            XCTAssertEqual(edited, #"$\frac{a}{b}$"#)
        }
    }

    @MainActor func testCompletionInSourceNotesAndWriterEquation() async throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        func key(_ text: String, _ code: UInt16) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code))
        }
        func exercise(_ view: NSTextView, equation: Bool) async throws {
            XCTAssertTrue(window.makeFirstResponder(view))
            view.setSelectedRange(NSRange(location: equation ? 0 : 1, length: 0))
            view.insertText("\\", replacementRange: view.selectedRange())
            for _ in 0..<100 where window.childWindows?.contains(where: \.isVisible) != true {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(window.childWindows?.contains(where: \.isVisible) == true)
            view.keyDown(with: try key("\u{1B}", 53))
            XCTAssertFalse(window.childWindows?.contains(where: \.isVisible) == true)
            view.insertText("fr", replacementRange: view.selectedRange())
            for _ in 0..<100 where window.childWindows?.contains(where: \.isVisible) != true {
                try await Task.sleep(for: .milliseconds(5))
            }
            if equation { XCTAssertTrue(view.performKeyEquivalent(with: try key("\r", 36))) }
            else { view.keyDown(with: try key("\t", 48)) }
            XCTAssertEqual(view.string, equation ? #"\frac{}{}"# : #"$\frac{}{}$"#)
            XCTAssertEqual(view.selectedRange().location, equation ? 6 : 7)
        }
        for mode in ["tex", "markdown", "shelter"] {
            let editor = MarkdownEditorController()
            if mode == "tex" { editor.texTheme = .remile }
            editor.liveFormatting = mode == "shelter"
            window.contentView = editor.makeView()
            defer { editor.suspend() }
            editor.update("$$", size: 15, serif: false)
            try await exercise(XCTUnwrap(editor.textView), equation: false)
        }
        let equation = WriterEquationText(frame: frame)
        window.contentView = equation
        try await exercise(equation, equation: true)
        equation.insertText("\\", replacementRange: equation.selectedRange())
        XCTAssertTrue(equation.completion.visible)
        equation.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertFalse(equation.completion.visible)
    }

    private func input(_ markedSource: String) -> (String, NSRange) {
        let marker = (markedSource as NSString).range(of: "¦")
        precondition(marker.location != NSNotFound)
        return (markedSource.replacingOccurrences(of: "¦", with: ""), NSRange(location: marker.location, length: 0))
    }

    func testRendererCommandsAppearInDisplayMathCompletion() throws {
        for tex in [false, true] {
            for (prefix, template) in [
                (#"\textr"#, #"\textrm{}"#),
                (#"\textsf"#, #"\textsf{}"#),
                (#"\texttt"#, #"\texttt{}"#),
                (#"\mathfr"#, #"\mathfrak{}"#),
                (#"\dbin"#, #"\dbinom{}{}"#),
                (#"\underrighta"#, #"\underrightarrow{}"#),
            ] {
                let (source, selection) = input("$$\n\(prefix)¦\n$$")
                let context = try XCTUnwrap(EditorCompletion.context(source, selection: selection, tex: tex))
                XCTAssertEqual(context.items.filter { $0.label == template }.map(\.insertion), [template])
                let caret = try XCTUnwrap(template.firstIndex(of: "{"))
                XCTAssertEqual(context.items.first?.insertion, template)
                XCTAssertEqual(context.items.first?.caret, template[...caret].utf16.count)
            }

            let (existing, caret) = input("$$\n\\textrm¦{}\n$$")
            let exact = try XCTUnwrap(EditorCompletion.context(existing, selection: caret, tex: tex))
            XCTAssertEqual(exact.exactArgumentCommand(in: existing)?.insertion, #"\textrm"#)
            XCTAssertEqual(exact.exactArgumentCommand(in: existing)?.caret, #"\textrm{"#.utf16.count)
        }
    }

    func testMathCompletionTemplatesRenderWithSampleArguments() {
        for template in MathCompletion.commands {
            let formula = template.replacingOccurrences(of: "{}", with: "{x}")
            XCTAssertNoThrow(try MathMarkup.render(formula, display: true), template)
        }
    }

    func testTabUsesRendererArgumentsAndKeepsLiteralTextOutOfMath() {
        for (markedSource, advance) in [
            (#"$\text{word¦}$"#, 1),
            (#"$\textrm{word¦}$"#, 1),
            (#"$\textup{word¦}$"#, 1),
            (#"$\dbinom{x¦}{y}$"#, 2),
            (#"$\dbinom{x}{y¦}$"#, 1),
        ] {
            let (source, selection) = input(markedSource)
            XCTAssertEqual(TeXMathEditing.tabDestination(source, selection: selection), selection.location + advance)
        }
        let (source, selection) = input(#"$\textup{word¦}$"#)
        XCTAssertFalse(TeXMathEditing.isInMath(source as NSString, caret: selection.location))
        XCTAssertNil(TeXMathEditing.scriptChange(source, selection: selection, marker: "_"))
        let (prose, proseCaret) = input(#"\textrm{word¦}"#)
        XCTAssertNil(TeXMathEditing.tabDestination(prose, selection: proseCaret))
    }

    func testLongMathContextReusesOnlyUneditedCheckpoints() throws {
        let prefix = String(repeating: "Background text with $x$ and a comment. % abc\n", count: 12_000)
        let (source, selection) = input(prefix + "$$\nx¦+1\n$$")
        let cache = TeXMathEditing.Checkpoints()
        let old = cache.ticket()
        XCTAssertGreaterThan(selection.location, 512_000)
        let original = try XCTUnwrap(TeXMathEditing.formula(source, selection: selection, checkpoint: old))
        XCTAssertEqual(original.source, "x+1")
        XCTAssertTrue(TeXMathEditing.isInMath(source as NSString, caret: selection.location, checkpoint: old))
        XCTAssertEqual(TeXMathEditing.formula(source, selection: selection, checkpoint: old), original)

        let opening = (prefix as NSString).length
        cache.invalidate(from: opening)
        let (edited, caret) = input(prefix + "\\begin{verbatim}\nx¦+1\n\\end{verbatim}")
        XCTAssertNil(TeXMathEditing.formula(edited, selection: caret, checkpoint: cache.ticket()))
        XCTAssertNil(TeXMathEditing.formula(edited, selection: caret, checkpoint: old))

        cache.invalidate(from: 0)
        let (commented, commentedCaret) = input("\\begin{verbatim}\n" + source + "¦")
        XCTAssertFalse(TeXMathEditing.isInMath(commented as NSString, caret: commentedCaret.location, checkpoint: cache.ticket()))
    }

    func testVeryLongUnclosedVerbStillExcludesMath() {
        let (source, selection) = input(#"$\verb|$x¦$"# + String(repeating: "a", count: 10_000))
        XCTAssertFalse(TeXMathEditing.isInMath(source as NSString, caret: selection.location))
        XCTAssertNil(TeXMathEditing.formula(source, selection: selection))
    }

    func testSubscriptPairsInTeXMathAndUsesUTF16Offsets() throws {
        for example in [#"한글 🌊 $u¦$"#, "$$\nu¦\n$$", #"\(u¦\)"#, #"\[u¦\]"#, #"\begin{equation}u¦\end{equation}"#, #"\begin{align*}u¦ &= v\end{align*}"#] {
            let (source, selection) = input(example)
            let change = try XCTUnwrap(TeXMathEditing.scriptChange(source, selection: selection, marker: "_"), example)
            XCTAssertEqual(change.range, selection)
            XCTAssertEqual(change.text, "_{}")
            XCTAssertEqual(change.selection, NSRange(location: selection.location + 2, length: 0))
        }
    }

    func testSubscriptLeavesPlainTextAndLiteralArgumentsAlone() {
        for example in [#"file¦name"#, #"$u$ file¦name"#, #"$u\¦$"#, #"$u¦{t}$"#, #"$\text{a{b¦c}}$"#,
                        #"$u \label{eq¦name}$"#, #"\verb|$u¦$|"#, #"\begin{verbatim}$u¦$\end{verbatim}"#,
                        #"$u % ignore¦$"#, #"% $u¦"#, #"\$u¦"#] {
            let (source, selection) = input(example)
            XCTAssertNil(TeXMathEditing.scriptChange(source, selection: selection, marker: "_"), example)
        }
    }

    func testSuperscriptAndTabNavigation() throws {
        let (power, insertion) = input(#"$x¦$"#)
        let change = try XCTUnwrap(TeXMathEditing.scriptChange(power, selection: insertion, marker: "^"))
        XCTAssertEqual(change.text, "^{}")

        for (example, distance) in [
            (#"$x_{t¦}$"#, 1), (#"$x^{n¦}$"#, 1),
            (#"$\frac{\sqrt{x}¦}{y}$"#, 2), (#"$\frac{x}{y¦}$"#, 1),
            (#"$\sqrt{x¦}$"#, 1)
        ] {
            let (source, selection) = input(example)
            XCTAssertEqual(TeXMathEditing.tabDestination(source, selection: selection), selection.location + distance, example)
        }

        for example in [#"x_{t¦}"#, #"$\label{eq¦}$"#, #"$x_{t¦i}$"#, #"$x {t¦}$"#] {
            let (source, selection) = input(example)
            XCTAssertNil(TeXMathEditing.tabDestination(source, selection: selection), example)
        }
    }

    func testSizedDelimitersInsertTheirMatchingRightSide() throws {
        for (example, key, expected) in [
            (#"한글 🌊 $\left¦$"#, "[", #"[\right]"#),
            (#"$\left ¦$"#, "(", #"(\right)"#),
            (#"$\left\¦$"#, "{", #"{\right\}"#),
            (#"$\left\langl¦$"#, "e", #"e\right\rangle"#),
            (#"$\left¦$"#, "|", #"|\right|"#),
            (#"$\Biggl¦$"#, "[", #"[\Biggr]"#),
            (#"$\left¦\right]$"#, "[", "["),
            (#"$\left¦  \right]$"#, "[", "[")
        ] {
            let (source, selection) = input(example)
            let change = try XCTUnwrap(TeXMathEditing.delimiterChange(source, selection: selection, replacement: key), example)
            XCTAssertEqual(change.range, selection)
            XCTAssertEqual(change.text, expected, example)
            XCTAssertEqual(change.selection, NSRange(location: selection.location + 1, length: 0))
        }
        let (source, selection) = input(#"$\left¦x$"#)
        XCTAssertNil(TeXMathEditing.delimiterChange(source, selection: selection, replacement: "["))
        let selected = NSRange(location: selection.location, length: 1)
        let wrapped = try XCTUnwrap(TeXMathEditing.delimiterChange(source, selection: selected, replacement: "["))
        XCTAssertEqual(wrapped.text, #"[x\right]"#)
        XCTAssertEqual(wrapped.selection, NSRange(location: selection.location + 1, length: 1))
    }

    func testPlainBracesPairAtTheEndOfMathAndEscapedOpenersStayBalanced() throws {
        for (example, key, expected) in [
            ("$x¦$", "{", "{}"),
            (#"\(x¦\)"#, "[", "[]"),
            (#"\begin{equation}x¦\end{equation}"#, "(", "()"),
            (#"Text \¦"#, "(", #"(\)"#),
            (#"Text \¦"#, "[", #"[\]"#),
            (#"$\¦$"#, "{", #"{\}"#)
        ] {
            let (source, selection) = input(example)
            let change = try XCTUnwrap(TeXMathEditing.delimiterChange(source, selection: selection, replacement: key), example)
            XCTAssertEqual(change.text, expected, example)
        }
        for example in [#"\left¦"#, #"$\left¦$"#, #"\verb|$\left¦$|"#, #"$x % \left¦$"#] {
            let (source, selection) = input(example)
            XCTAssertNil(TeXMathEditing.delimiterChange(source, selection: selection, replacement: "."), example)
        }
        for example in [#"\left¦"#, #"\verb|$\left¦$|"#, #"$x % \left¦$"#] {
            let (source, selection) = input(example)
            XCTAssertNil(TeXMathEditing.delimiterChange(source, selection: selection, replacement: "["), example)
        }
    }

    func testCanMovePastAnInsertedMathCloserWithoutDuplicatingIt() throws {
        let (source, selection) = input(#"$\left[x¦\right]$"#)
        let skip = try XCTUnwrap(TeXMathEditing.delimiterChange(source, selection: selection, replacement: "]"))
        XCTAssertEqual(skip.text, "")
        XCTAssertEqual(skip.selection.location, selection.location + #"\right]"#.utf16.count)
        XCTAssertEqual(TeXMathEditing.tabDestination(source, selection: selection), skip.selection.location)

        let (named, caret) = input(#"$\left\langle valu¦\right\rangle$"#)
        XCTAssertNil(TeXMathEditing.delimiterChange(named, selection: caret, replacement: "e"))
        XCTAssertEqual(TeXMathEditing.tabDestination(named, selection: caret), caret.location + #"\right\rangle"#.utf16.count)

        for (example, key, closer) in [
            (#"$\left[x\right¦\right]$"#, "]", #"\right]"#),
            (#"$\left\langle x\right\rangl¦\right\rangle$"#, "e", #"\right\rangle"#)
        ] {
            let (source, selection) = input(example)
            let change = try XCTUnwrap(TeXMathEditing.delimiterChange(source, selection: selection, replacement: key))
            XCTAssertEqual(change.range.length, closer.utf16.count - key.utf16.count)
            XCTAssertEqual(change.text, "")
            XCTAssertEqual(change.selection.location, selection.location + 1)
        }
    }

    func testPreviewRendersTheWholeActiveFormula() throws {
        let (source, selection) = input("Text $a$.\n\\begin{align}\nu_{¦t} &= v % ignore this\n\\label{eq:velocity}\\end{align}\n")
        let formula = try XCTUnwrap(TeXMathEditing.formula(source, selection: selection))
        XCTAssertTrue(formula.display)
        XCTAssertEqual(formula.source, #"\begin{align}u_{t} &= v\end{align}"#)
        let markup = try MathMarkup.render(formula.source, display: formula.display)
        XCTAssertTrue(markup.contains("<mtable"))
        XCTAssertTrue(markup.contains("<msub>"))
        let (inline, caret) = input(#"Text $x¦=2$ and $y=3$."#)
        XCTAssertEqual(TeXMathEditing.formula(inline, selection: caret)?.source, "x=2")
    }

    func testAlignHighlightsTheActiveEquationRowAndPreservesLiteralIndices() throws {
        let (source, caret) = input("\\begin{align}\nu_{xx} &= 1 \\\\ % comment\n v¦ &= 2\\end{align}")
        let formula = try XCTUnwrap(TeXMathEditing.formula(source, selection: caret))
        let markup = try MathMarkup.render(formula.source, display: true, highlightOffset: formula.highlightOffset)
        let firstRow = try XCTUnwrap(markup.range(of: "<msub>"))
        let highlight = try XCTUnwrap(markup.range(of: "active-equation-row"))
        let secondRow = try XCTUnwrap(markup.range(of: "<mi>v</mi>"))
        XCTAssertLessThan(firstRow.lowerBound, highlight.lowerBound)
        XCTAssertLessThan(highlight.lowerBound, secondRow.lowerBound)
        XCTAssertTrue(markup.contains("<mi>x</mi><mi>x</mi>"))
        XCTAssertFalse(markup.contains("×"))
    }

    func testPreviewCanFollowAnUnclosedFormulaWhileTyping() throws {
        let (source, selection) = input(#"Text $u_{¦}"#)
        let formula = try XCTUnwrap(TeXMathEditing.formula(source, selection: selection))
        XCTAssertEqual(formula.source, "u_{}")
        XCTAssertTrue(try MathMarkup.render(formula.source, display: formula.display).contains("<msub>"))
        let (prose, caret) = input(#"$u_t$ prose¦"#)
        XCTAssertNil(TeXMathEditing.formula(prose, selection: caret))
    }
}
