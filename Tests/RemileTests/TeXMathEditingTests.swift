import XCTest
@testable import Remile

final class TeXMathEditingTests: XCTestCase {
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
