import AppKit
import XCTest
@testable import Remile

final class InlineWordCompletionTests: XCTestCase {
    @MainActor func testPausedTypingReplacesObsoleteRequestAndRejectsLateReply() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[EditorAssistance.inlinePreference] = true
        fixture[CopilotExtension.activationPreference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        var delayed: CheckedContinuation<String?, Never>?
        var prefixes: [String] = []
        let assistance = EditorAssistance(appleCompletion: { completion, _, _ in
            prefixes.append(completion.prefix)
            if prefixes.count == 1 { return await withCheckedContinuation { delayed = $0 } }
            return "bulence"
        })
        let frame = NSRect(x: 0, y: 0, width: 650, height: 300)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSTextView(frame: frame)
        window.contentView = view
        defer { assistance.cancel(); delayed?.resume(returning: nil); window.close() }
        XCTAssertTrue(window.makeFirstResponder(view))
        view.string = "Model t"
        view.setSelectedRange(NSRange(location: 7, length: 0))
        assistance.schedule(view, file: nil, latex: false)
        for _ in 0..<150 where delayed == nil { try await Task.sleep(for: .milliseconds(5)) }
        let first = try XCTUnwrap(delayed)
        view.insertText("ur", replacementRange: view.selectedRange())
        assistance.schedule(view, file: nil, latex: false)
        for _ in 0..<150 where prefixes.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(prefixes, ["t", "tur"])
        delayed = nil
        first.resume(returning: "emperature")
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(assistance.accept(view))
        XCTAssertEqual(view.string, "Model turbulence")
    }

    func testMarkdownCompletionRegionTracksEditsAndShelterSyntax() {
        var scanner = MathCompletion.Scanner()
        func region(_ text: String) -> MathCompletion.Region {
            scanner.region(in: text as NSString, caret: text.utf16.count)
        }
        let fence = "한글 🌊\n~~~tex\n"
        XCTAssertEqual(region(fence + "$" + #"\fr"#), .literal)
        XCTAssertEqual(region(fence + "$x$\n~~~\n$" + #"\fr"#), .maths)
        scanner.invalidate(from: 0)
        XCTAssertEqual(region("Heading\nWe analyse the flow"), .prose)
        for source in ["Code " + "`" + "foo", "[text](https://site", "[[wiki link", "    code", "~~~\nabc"] {
            scanner.invalidate(from: 0)
            XCTAssertEqual(region(source), .literal)
        }
        scanner.invalidate(from: 0)
        XCTAssertEqual(region("[[note]] then prose"), .prose)
        XCTAssertEqual(region("The cost is $10"), .prose)
    }

    func testLaTeXRequestBoundsAndCoordinates() throws {
        let leading = String(repeating: "% chapter\n", count: 3000) + "🌊 x = "
        let trailing = "\n" + String(repeating: "text ", count: 500)
        let context = try XCTUnwrap(CopilotCompletionContext(latex: leading + trailing,
            cursor: leading.utf16.count, prefix: nil, allowsCode: true))
        XCTAssertLessThanOrEqual(context.requestSource.count, 5000)
        XCTAssertEqual(context.column, 7)
        XCTAssertEqual(context.row, leading.suffix(4000).filter { $0 == "\n" }.count)
        XCTAssertEqual(context.requestSource, String(leading.suffix(4000)) + String(trailing.prefix(1000)))
    }

    @MainActor func testRepeatedTermDoesNotWaitForAI() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[EditorAssistance.inlinePreference] = true
        fixture[CopilotExtension.activationPreference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        var requests = 0
        let assistance = EditorAssistance(appleCompletion: { _, _, _ in
            requests += 1
            try? await Task.sleep(for: .milliseconds(500))
            return nil
        })
        let frame = NSRect(x: 0, y: 0, width: 720, height: 300)
        let view = NSTextView(frame: frame)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { assistance.cancel(); window.close() }
        window.contentView = view
        XCTAssertTrue(window.makeFirstResponder(view))
        view.string = "We measured transient turbulence. We analyse turbulent flow. We measured transient tur"
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        let start = ContinuousClock.now
        assistance.schedule(view, file: nil, latex: false)
        while !view.subviews.contains(where: { ($0 as? NSTextField)?.stringValue == "bulence" }) {
            guard start.duration(to: .now) < .seconds(2) else { return XCTFail("Missing local preview") }
            try await Task.sleep(for: .milliseconds(2))
        }
        print("Completion latency, repeated term: \(start.duration(to: .now))")
        XCTAssertEqual(requests, 0)
        XCTAssertTrue(assistance.accept(view))
        XCTAssertTrue(view.string.hasSuffix("transient turbulence"))
    }

    func testAcronymsKeepTheWritersNotation() {
        let bare = "We evaluated the solution in each DNS cell.\nThe closure runs in each"
        let macro = #"We evaluated the solution in each \ac{DNS} cell."# + "\nThe closure runs in each"
        let conflicting = #"We use values in each \ac{DNS} cell."# + "\n" + bare
        XCTAssertEqual(InlineStructuredCompletion.continuation(before: bare, after: "."), " DNS cell")
        XCTAssertEqual(InlineStructuredCompletion.continuation(before: macro, after: "."), #" \ac{DNS} cell"#)
        XCTAssertNil(InlineStructuredCompletion.continuation(before: conflicting, after: "."))
        XCTAssertEqual(InlineStructuredCompletion.formatAcronyms(in: "each DNS cell", before: macro, after: "", finishingWord: false),
                       #"each \ac{DNS} cell"#)
        XCTAssertEqual(InlineStructuredCompletion.formatAcronyms(in: " DNS cell", before: conflicting, after: "", finishingWord: false),
                       " DNS cell")
        XCTAssertEqual(InlineStructuredCompletion.formatAcronyms(in: "NS cell", before: macro, after: "", finishingWord: true),
                       "NS cell")
        let completion = InlineWordCompletion(before: "The closure runs in each ", allowNextWord: true)
        XCTAssertEqual(completion?.proseSuffix(from: #"\ac{DNS} cell"#, before: macro, latex: true), #"\ac{DNS} cell"#)
        XCTAssertNil(completion?.proseSuffix(from: #"\ac{LES} cell"#, before: macro, latex: true))
        XCTAssertNil(completion?.proseSuffix(from: #"\ac{DNS} cell"#, before: macro))
        let proposal = #" \ac{DNS} cell"#
        XCTAssertEqual(String(proposal[..<InlineStructuredCompletion.acceptanceEnd(in: proposal)]), #" \ac{DNS}"#)
    }

    func testQuantitiesReuseTheMatchingValuesAndLaTeXStyle() throws {
        let opening = "The flame area comparisons use temperature isosurfaces at"
        let values = #"$800$, $1000$, and $1200\,\mathrm{K}$"#
        let evidence = "We use temperature isosurfaces at " + values + ".\n"
        XCTAssertEqual(InlineStructuredCompletion.continuation(before: evidence + opening + " ", after: ""), values)
        XCTAssertEqual(InlineStructuredCompletion.continuation(before: evidence + opening, after: ""), " " + values)
        XCTAssertEqual(InlineStructuredCompletion.continuation(before: opening, after: "\n" + evidence), " " + values)
        XCTAssertEqual(InlineStructuredCompletion.continuation(before: evidence.dropLast() + "\r\n" + opening, after: ""), " " + values)
        XCTAssertNil(InlineStructuredCompletion.continuation(before: "Use temperature isosurfaces at $$900$$.\n" + opening, after: ""))
        XCTAssertNil(InlineStructuredCompletion.continuation(before: opening + " ", after: ""))
        XCTAssertNil(InlineStructuredCompletion.continuation(before: evidence + "% " + opening + " ", after: ""))
        XCTAssertNil(InlineStructuredCompletion.continuation(before: "% " + evidence + opening + " ", after: ""))
        let conflicting = #"We use temperature isosurfaces at $900$."# + "\n"
        XCTAssertNil(InlineStructuredCompletion.continuation(before: evidence + conflicting + opening + " ", after: ""))
        XCTAssertNil(InlineStructuredCompletion.continuation(before: evidence + opening, after: " " + values))
        let alternative = #"The limits were set at \(1.2\,\mathrm{m / s}\) and \(2.4\,\mathrm{m / s}\)."# + "\nThe limits were set at "
        XCTAssertEqual(InlineStructuredCompletion.continuation(before: alternative, after: ""), #"\(1.2\,\mathrm{m / s}\) and \(2.4\,\mathrm{m / s}\)"#)

        var remainder = " " + values
        let expected = [" $800$,", " $1000$,", " and", #" $1200\,\mathrm{K}$"#]
        for slice in expected {
            let end = InlineStructuredCompletion.acceptanceEnd(in: remainder)
            XCTAssertEqual(String(remainder[..<end]), slice)
            remainder = String(remainder[end...])
        }
        XCTAssertTrue(remainder.isEmpty)
    }

    @MainActor func testNativeEditorReusesQuantitiesBeforeCallingEitherProvider() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[EditorAssistance.inlinePreference] = true
        fixture[NetworkAccessGate.preference] = false
        let usage = AIUsage.shared
        let wasOnline = usage.online
        usage.online = true
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain); usage.online = wasOnline }
        let frame = NSRect(x: 0, y: 0, width: 650, height: 300)
        let view = NSTextView(frame: frame)
        view.textContainer?.replaceLayoutManager(EditorSpellingLayout())
        view.font = .systemFont(ofSize: 15)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        XCTAssertTrue(window.makeFirstResponder(view))
        let values = #"$800$, $1000$, and $1200\,\mathrm{K}$"#
        let leading = "Use temperature isosurfaces at " + values + ".\nThe comparisons use temperature isosurfaces at"
        let trailing = "."
        for copilotEnabled in [false, true] {
            fixture[CopilotExtension.activationPreference] = copilotEnabled
            fixture[CopilotExtension.preference] = copilotEnabled
            defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
            XCTAssertEqual(CopilotExtension.canComplete, copilotEnabled)
            let editor = EditorAssistance(copilot: { _, _, _ in
                XCTFail("An exact document match should not wait for Copilot")
                return nil
            }, appleCompletion: { _, _, _ in
                XCTFail("An exact document match should not wait for Apple Intelligence")
                return nil
            })
            view.string = leading + trailing
            view.setSelectedRange(NSRange(location: leading.utf16.count, length: 0))
            let start = ContinuousClock.now
            editor.schedule(view, file: nil, latex: true)
            while view.subviews.compactMap({ ($0 as? NSTextField)?.stringValue }).first == nil,
                  start.duration(to: .now) < .milliseconds(500) {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertEqual(view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.first, " " + values)
            XCTAssertEqual(view.string, leading + trailing)
            for _ in 0..<4 { XCTAssertTrue(editor.accept(view)) }
            XCTAssertEqual(view.string, leading + " " + values + trailing)
            editor.cancel()
        }
        XCTAssertNil(InlineWordCompletion.proseContext(after: "Use $800 + 900", latex: true))
        XCTAssertNil(InlineWordCompletion.proseContext(after: #"\begin{align} x &= x +"#, latex: true))
        XCTAssertNotNil(InlineWordCompletion.proseContext(after: leading + trailing, latex: true))
    }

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

    func testSingleLetterPrefixWithAIKeepsTheLocalAndLaTeXGuards() {
        XCTAssertNil(InlineWordCompletion(before: "The fl"))
        XCTAssertEqual(InlineWordCompletion(before: "The f", minimumLetters: 1)?.insertion(for: "flamelet"), "lamelet")
        XCTAssertNil(InlineWordCompletion(before: #"\f"#, minimumLetters: 1))
    }

    func testNeverPredictsTheNextWord() {
        XCTAssertNil(InlineWordCompletion(before: "Fuel-bound nitrogen."))
        XCTAssertNil(InlineWordCompletion(before: "Fuel-bound nitrogen. "))
        XCTAssertNil(InlineWordCompletion(before: "The flame "))
    }

    func testCompletionCanStartAfterSentencePunctuation() {
        for before in ["The run ended. ", "Are the results stable? ", "However, ", "解析完了。 "] {
            XCTAssertEqual(InlineWordCompletion(before: before, allowNextWord: true)?.maximumWords, 6, before)
        }
        XCTAssertNil(InlineWordCompletion(before: #"\cite. "#, allowNextWord: true))
        XCTAssertNil(InlineWordCompletion(before: "The run ended.\n", allowNextWord: true))
        XCTAssertNil(InlineWordCompletion(before: "The run ended. ", allowNextWord: true, finishesWordOnly: true))
    }

    func testBothProvidersUseTheSameProseLimits() throws {
        let boundary = try XCTUnwrap(InlineWordCompletion(before: "Results ", allowNextWord: true))
        let typed = try XCTUnwrap(InlineWordCompletion(before: "Results indi", minimumLetters: 2))
        XCTAssertEqual(boundary.proseSuffix(from: "indicate a clear trend under these conditions"), "indicate a clear trend")
        XCTAssertEqual(typed.proseSuffix(from: "indicate a clear trend"), "cate a clear trend")
        XCTAssertEqual(boundary.proseSuffix(from: "indicate\nanother line"), "indicate")
        XCTAssertEqual(typed.proseSuffix(from: "indicate, with reservations"), "cate")
        XCTAssertNil(boundary.proseSuffix(from: "NONE"))
        XCTAssertNil(boundary.proseSuffix(from: "the answer is NONE"))
        XCTAssertNil(boundary.proseSuffix(from: #"\cite{baseline}"#))
        XCTAssertNil(typed.proseSuffix(from: "show that"))
        XCTAssertNil(boundary.proseSuffix(from: "The sum of the samples", before: "It equals the sum of the samples divided by "))
        XCTAssertNil(boundary.proseSuffix(from: "obtained in three runs", after: " obtained in three runs."))
        XCTAssertNil(boundary.proseSuffix(from: "isosurfaces at", before: "The flame area comparisons use temperature isosurfaces at "))
        XCTAssertNil(boundary.proseSuffix(from: "forty degrees Celsius for twenty minutes"))
        XCTAssertEqual(boundary.proseSuffix(from: "forty degrees Celsius", after: ". The previous stage was also held at forty degrees Celsius."),
                       "forty degrees Celsius")
        XCTAssertEqual(boundary.proseSuffix(from: "one of the values"), "one of the values")
        XCTAssertEqual(boundary.proseSuffix(from: "the number of samples", before: "It equals the sum of the samples divided by "), "the number of samples")
    }

    func testNextWordWithoutSpaceUsesConsistentDocumentLanguage() throws {
        let before = "We use filtered DNS here. We use"
        let completion = try XCTUnwrap(InlineWordCompletion(before: before, allowNextWord: true))
        XCTAssertEqual(completion.contextualNextWord(before: before, after: ""), "filtered")
        XCTAssertNil(completion.contextualNextWord(before: before, after: "\nWe use experimental data."))
        XCTAssertEqual(completion.proseSuffix(from: "use filtered DNS"), " filtered DNS")
        XCTAssertNil(completion.proseSuffix(from: "use"))
        let wordOnly = try XCTUnwrap(InlineWordCompletion(before: before, allowNextWord: true, finishesWordOnly: true))
        XCTAssertNil(wordOnly.proseSuffix(from: "use filtered"))
    }

    @MainActor func testAppleAndCopilotShareProsePreviewAndAcceptance() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        let usage = AIUsage.shared
        let wasOnline = usage.online
        usage.online = true
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain); usage.online = wasOnline }
        for useCopilot in [false, true] {
            var fixture = original
            fixture[EditorAssistance.inlinePreference] = true
            fixture[CopilotExtension.activationPreference] = useCopilot
            fixture[CopilotExtension.preference] = useCopilot
            fixture[NetworkAccessGate.preference] = false
            defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
            let assistance = EditorAssistance(copilot: { context, _, _ in
                .init(text: context.prefix?.prefix == "mod" ? "el" : "flow is steady", accepted: { _ in })
            }, appleCompletion: { completion, _, _ in completion.prefix == "mod" ? "el" : "flow is steady" })
            let frame = NSRect(x: 0, y: 0, width: 650, height: 300)
            let view = NSTextView(frame: frame)
            view.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
            let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            defer { assistance.cancel(); window.close() }
            let before = "\\begin{itemize}\n  \\item The "
            view.string = before + "\n\\end{itemize}"
            XCTAssertTrue(window.makeFirstResponder(view))
            view.setSelectedRange(NSRange(location: before.utf16.count, length: 0))
            assistance.schedule(view, file: nil, latex: true)
            for _ in 0..<150 where !view.subviews.contains(where: { ($0 as? NSTextField)?.stringValue == "flow is steady" }) {
                try await Task.sleep(for: .milliseconds(5))
            }
            let ghost = try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "flow is steady" })
            XCTAssertFalse(ghost.drawsBackground)
            XCTAssertTrue(assistance.accept(view))
            XCTAssertEqual(view.string, before + "flow\n\\end{itemize}")
            XCTAssertTrue(assistance.accept(view, whole: true))
            XCTAssertEqual(view.string, before + "flow is steady\n\\end{itemize}")
            let middle = "The resutls show the mod"
            let trailing = " in the test."
            view.string = middle + trailing
            view.setSelectedRange(NSRange(location: middle.utf16.count, length: 0))
            assistance.schedule(view, file: nil, latex: true)
            for _ in 0..<150 where !view.subviews.contains(where: { ($0 as? NSTextField)?.stringValue == "el" }) {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(view.subviews.contains { ($0 as? NSTextField)?.stringValue == "el" })
            XCTAssertTrue(assistance.accept(view))
            XCTAssertEqual(view.string, "The resutls show the model" + trailing)
        }
    }

    @MainActor func testEditorShowsBothProvidersAsWrappedGhosts() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        let usage = AIUsage.shared
        let wasOnline = usage.online
        usage.online = true
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain); usage.online = wasOnline }
        let suggestion = #"flow remains \emph{steady} across \ac{LES} cases"#
        for useCopilot in [false, true] {
            var fixture = original
            fixture[EditorAssistance.inlinePreference] = true
            fixture[CopilotExtension.activationPreference] = useCopilot
            fixture[CopilotExtension.preference] = useCopilot
            fixture[NetworkAccessGate.preference] = false
            defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
            let assistance = EditorAssistance(copilot: { _, _, _ in .init(text: suggestion, accepted: { _ in }) },
                                              appleCompletion: { _, _, _ in suggestion })
            let editor = MarkdownEditorController(assistance: assistance)
            editor.texTheme = .remile
            let scroll = editor.makeView()
            let frame = NSRect(x: 0, y: 0, width: 420, height: 300)
            let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = scroll
            defer { editor.suspend(); window.close() }
            let before = "The objective is to\n\\begin{itemize}\n    \\item The "
            let after = "\n\\end{itemize}\nThe next paragraph stays."
            editor.update(before + after, size: 14, serif: false, document: "test.tex")
            let view = try XCTUnwrap(editor.textView as? MarkdownSourceTextView)
            XCTAssertTrue(window.makeFirstResponder(view))
            view.setSelectedRange(NSRange(location: before.utf16.count, length: 0))
            view.suggestAtCaret()
            for _ in 0..<150 where view.subviews.compactMap({ $0 as? NSTextField }).isEmpty {
                try await Task.sleep(for: .milliseconds(5))
            }
            let fields = view.subviews.compactMap { $0 as? NSTextField }.sorted { $0.frame.minY < $1.frame.minY }
            XCTAssertGreaterThan(fields.count, 1)
            XCTAssertTrue(fields.allSatisfy { !$0.drawsBackground })
            XCTAssertEqual(fields.map(\.stringValue).joined(separator: " "), suggestion)
            XCTAssertEqual(view.string, before + after)
            if let folder = ProcessInfo.processInfo.environment["REMILE_COMPLETION_CAPTURE"] {
                window.orderFront(nil)
                scroll.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.visibleRect))
                view.cacheDisplay(in: view.visibleRect, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(useCopilot ? "copilot-prose-ghost.png" : "apple-prose-ghost.png"))
            }
            XCTAssertTrue(assistance.accept(view, whole: true))
            XCTAssertEqual(view.string, before + suggestion + after)
        }
    }

    @MainActor func testClickingInSourceRequestsAppleAndCopilotCompletion() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        let usage = AIUsage.shared
        let wasOnline = usage.online
        usage.online = true
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain); usage.online = wasOnline }
        for latex in [false, true] {
            for useCopilot in [false, true] {
                var fixture = original
                fixture[EditorAssistance.inlinePreference] = true
                fixture[CopilotExtension.activationPreference] = useCopilot
                fixture[CopilotExtension.preference] = useCopilot
                fixture[NetworkAccessGate.preference] = false
                defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
                var requested = false
                let assistance = EditorAssistance(copilot: { _, _, _ in
                    requested = true
                    return .init(text: "el", accepted: { _ in })
                }, appleCompletion: { _, _, _ in
                    requested = true
                    return "el"
                })
                let editor = MarkdownEditorController(assistance: assistance)
                if latex { editor.texTheme = .remile }
                let scroll = editor.makeView()
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 300),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = scroll
                defer { editor.suspend(); window.close() }
                let before = "The results show the mod"
                let after = " in this test."
                editor.update(before + after, size: 14, serif: false, document: latex ? "test.tex" : "test.md")
                let view = try XCTUnwrap(editor.textView as? MarkdownSourceTextView)
                XCTAssertTrue(window.makeFirstResponder(view))
                view.setSelectedRange(NSRange(location: before.utf16.count, length: 0))
                view.suggestAtCaret()
                for _ in 0..<150 where !requested { try await Task.sleep(for: .milliseconds(5)) }
                XCTAssertTrue(requested, "Expected a request after clicking in \(latex ? "LaTeX" : "Markdown") with \(useCopilot ? "Copilot" : "Apple Intelligence")")
                XCTAssertEqual(view.string, before + after)
            }
        }
    }

    @MainActor func testEditorRetainsPendingGhostAcrossWidthChange() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[EditorAssistance.inlinePreference] = true
        fixture[CopilotExtension.activationPreference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        var calls = 0
        let assistance = EditorAssistance(appleCompletion: { _, _, _ in calls += 1; return "ady" })
        let editor = MarkdownEditorController(assistance: assistance)
        let scroll = editor.makeView()
        let frame = NSRect(x: 0, y: 0, width: 200, height: 240)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { editor.suspend(); window.close() }
        let before = "The flow is ste"
        let after = " today."
        editor.update(before + after, size: 14, serif: false, document: "test.md")
        let view = try XCTUnwrap(editor.textView as? MarkdownSourceTextView)
        XCTAssertTrue(window.makeFirstResponder(view))
        view.setFrameSize(NSSize(width: 30, height: 240))
        view.setSelectedRange(NSRange(location: before.utf16.count, length: 0))
        view.suggestAtCaret()
        for _ in 0..<150 where calls == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(view.subviews.compactMap { $0 as? NSTextField }.isEmpty)
        window.setContentSize(NSSize(width: 500, height: 240))
        scroll.layoutSubtreeIfNeeded()
        view.setFrameSize(NSSize(width: 500, height: 240))
        for _ in 0..<150 where view.subviews.compactMap({ $0 as? NSTextField }).isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        let field = try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(field.stringValue, "ady")
        XCTAssertFalse(field.drawsBackground)
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(assistance.accept(view))
        XCTAssertEqual(view.string, before + "ady" + after)
    }

    @MainActor func testInitiallyNarrowViewportKeepsBothProseProviders() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        let usage = AIUsage.shared
        let wasOnline = usage.online
        usage.online = true
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain); usage.online = wasOnline }
        for useCopilot in [false, true] {
            var fixture = original
            fixture[EditorAssistance.inlinePreference] = true
            fixture[CopilotExtension.activationPreference] = useCopilot
            fixture[CopilotExtension.preference] = useCopilot
            fixture[NetworkAccessGate.preference] = false
            defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
            var completed = false
            let assistance = EditorAssistance(copilot: { _, _, _ in
                completed = true
                return .init(text: "ady", accepted: { _ in })
            }, appleCompletion: { _, _, _ in
                completed = true
                return "ady"
            })
            let frame = NSRect(x: 0, y: 0, width: 30, height: 240)
            let view = MarkdownSourceTextView(frame: frame)
            view.textContainer?.replaceLayoutManager(EditorSpellingLayout())
            view.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
            view.textContainerInset = NSSize(width: 24, height: 24)
            let scroll = NSScrollView(frame: frame)
            scroll.documentView = view
            let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = scroll
            defer { assistance.cancel(); window.close() }
            let before = "The flow is ste"
            let after = " today."
            view.string = before + after
            XCTAssertTrue(window.makeFirstResponder(view))
            view.setSelectedRange(NSRange(location: before.utf16.count, length: 0))
            assistance.schedule(view, file: nil, latex: false)
            for _ in 0..<150 where !completed { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(completed)
            XCTAssertTrue(view.subviews.compactMap { $0 as? NSTextField }.isEmpty)
            window.setContentSize(NSSize(width: 500, height: 240))
            view.setFrameSize(NSSize(width: 500, height: 240))
            scroll.layoutSubtreeIfNeeded()
            view.scrollRangeToVisible(view.selectedRange())
            assistance.viewportChanged(view)
            XCTAssertTrue(view.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "ady" && !$0.drawsBackground })
            XCTAssertTrue(assistance.accept(view))
            XCTAssertEqual(view.string, before + "ady" + after)
        }
    }

    @MainActor func testAppleCanOfferMathsWithExistingClosingDelimiter() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[EditorAssistance.inlinePreference] = true
        fixture[CopilotExtension.activationPreference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        let frame = NSRect(x: 0, y: 0, width: 650, height: 300)
        let view = NSTextView(frame: frame)
        view.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        let assistance = EditorAssistance(appleCompletion: { _, _, _ in nil }, appleMathCompletion: { _, _ in #"\frac{a}{b}"# })
        defer { assistance.cancel(); window.close() }
        let leading = "$x = "
        view.string = leading + "$ remains."
        XCTAssertTrue(window.makeFirstResponder(view))
        view.setSelectedRange(NSRange(location: leading.utf16.count, length: 0))
        assistance.schedule(view, file: nil, latex: true)
        for _ in 0..<150 where !view.subviews.contains(where: { ($0 as? NSTextField)?.stringValue == #"\frac{a}{b}"# }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(view.subviews.contains { ($0 as? NSTextField)?.stringValue == #"\frac{a}{b}"# })
        XCTAssertTrue(assistance.accept(view))
        XCTAssertEqual(view.string, leading + #"\frac{a}{b}"# + "$ remains.")
    }

    @MainActor func testAppleWordReplyAcceptsOnlyPlausibleSuffixes() {
        XCTAssertEqual(EditorAssistance.appleWordReply("gradient", prefix: "grad"), "gradient")
        XCTAssertEqual(EditorAssistance.appleWordReply("NONE", prefix: "grad"), "NONE")
        XCTAssertEqual(EditorAssistance.appleWordReply("not a word", prefix: "grad"), "not a word")
        XCTAssertEqual(EditorAssistance.appleWordReply("processors", prefix: "pre"), "processors")
        XCTAssertEqual(EditorAssistance.appleWordReply("xyzq", prefix: "grad"), "xyzq")
        XCTAssertEqual(EditorAssistance.appleWordReply("DNS", prefix: "D"), "DNS")
    }

    @MainActor func testAppleMathResponseRemovesEchoedContext() {
        XCTAssertEqual(EditorAssistance.normaliseAppleMathResponse("$ma$", before: "Force $F = ", after: "$."), "ma")
        XCTAssertEqual(EditorAssistance.normaliseAppleMathResponse("\\[ \\pi r^2 \\]", before: "Area $A = ", after: "$."), "\\pi r^2")
        XCTAssertEqual(EditorAssistance.normaliseAppleMathResponse("\\[\nF = ma\n\\]", before: "\\[\nF = ", after: "\n\\]"), "ma")
        XCTAssertEqual(EditorAssistance.normaliseAppleMathResponse("$a + b = c$.", before: "For $c$, $a+b=", after: "$."), "c")
        XCTAssertNil(EditorAssistance.normaliseAppleMathResponse("$x$ and $y$", before: "$", after: "$"))
        let before = "\\begin{align}\n  F &= "
        let after = "\n\\end{align}\nNext paragraph."
        XCTAssertEqual(EditorAssistance.normaliseAppleMathResponse(before + #"\mathbf{r} \times \mathbf{F}"# + "\n\\end{align}",
                                                                    before: before, after: after), #"\mathbf{r} \times \mathbf{F}"#)
        XCTAssertEqual(EditorAssistance.normaliseAppleMathResponse(#"\frac{a}{b}"#, before: before, after: after), #"\frac{a}{b}"#)
        XCTAssertEqual(EditorAssistance.normaliseAppleMathResponse("F &= m a\n\\end{align}", before: before, after: after), "m a")
        XCTAssertEqual(EditorAssistance.normaliseAppleMathResponse(#"\frac{a}{b}$"#, before: "$E = ", after: "$ remains"), #"\frac{a}{b}"#)
        XCTAssertEqual(EditorAssistance.normaliseAppleMathResponse(#"\frac{a}{b}$"#, before: "$E = ", after: " remains"), #"\frac{a}{b}$"#)
        XCTAssertNil(EditorAssistance.normaliseAppleMathResponse("```latex\nx\n```", before: before, after: after))
        XCTAssertNil(EditorAssistance.normaliseAppleMathResponse("\\begin{align}\nx", before: before, after: after))
    }

    @MainActor func testDelayedAppleMathDoesNotOverwriteNewInput() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[EditorAssistance.inlinePreference] = true
        fixture[CopilotExtension.activationPreference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        var pending: CheckedContinuation<String?, Never>?
        let assistance = EditorAssistance(appleCompletion: { _, _, _ in nil }, appleMathCompletion: { _, _ in
            await withCheckedContinuation { pending = $0 }
        })
        defer { assistance.cancel(); pending?.resume(returning: nil) }
        let frame = NSRect(x: 0, y: 0, width: 500, height: 240)
        let view = NSTextView(frame: frame)
        view.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        view.string = "$x = $"
        XCTAssertTrue(window.makeFirstResponder(view))
        view.setSelectedRange(NSRange(location: 5, length: 0))
        assistance.schedule(view, file: nil, latex: true)
        for _ in 0..<150 where pending == nil { try await Task.sleep(for: .milliseconds(5)) }
        let reply = try XCTUnwrap(pending)
        pending = nil
        view.insertText("y", replacementRange: view.selectedRange())
        assistance.selectionChanged(view)
        reply.resume(returning: "z")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(assistance.accept(view))
        XCTAssertEqual(view.string, "$x = y$")
    }

    @MainActor func testAppleRevisesNextWordSuggestionAsTheWriterTypes() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[EditorAssistance.inlinePreference] = true
        fixture[CopilotExtension.activationPreference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        var prefixes: [String] = []
        let assistance = EditorAssistance(appleCompletion: { completion, before, after in
            prefixes.append(completion.prefix)
            let word = completion.prefix == "love" ? "love you" : "ChatGPT"
            return completion.proseSuffix(from: word, before: before, after: after)
        })
        let frame = NSRect(x: 0, y: 0, width: 650, height: 300)
        let view = NSTextView(frame: frame)
        view.font = .systemFont(ofSize: 15)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { assistance.cancel(); window.close() }
        window.contentView = view
        XCTAssertTrue(window.makeFirstResponder(view))

        func waitForSuggestion(_ suffix: String) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while !view.subviews.contains(where: { ($0 as? NSTextField)?.stringValue == suffix }),
                  ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(view.subviews.contains { ($0 as? NSTextField)?.stringValue == suffix })
        }

        view.string = "I love"
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        assistance.schedule(view, file: nil, latex: false)
        try await waitForSuggestion(" you")
        for (text, suffix) in [(" ", "you"), ("C", "hatGPT")] {
            view.insertText(text, replacementRange: view.selectedRange())
            assistance.selectionChanged(view)
            assistance.schedule(view, file: nil, latex: false)
            try await waitForSuggestion(suffix)
        }
        XCTAssertEqual(prefixes, ["love", "C"])
        XCTAssertTrue(assistance.accept(view))
        XCTAssertEqual(view.string, "I love ChatGPT")
    }

    func testProseCompletionLeavesLaTeXArgumentsToTheEditor() {
        for input in [#"\citep[see][p. 10]{Smi"#, #"\ref{eq:ene"#, #"\ac{RAN"#, "\\cite{\n  Smi",
                      #"\newacro{PD"#, #"\newacronym{pdf}{PD"#, #"\includegraphics[width={0.5\textw"#,
                      "% {comment", "\\begin{verbatim}\n{literal"] {
            XCTAssertNil(InlineWordCompletion.proseContext(after: input, latex: true), input)
        }
        XCTAssertNotNil(InlineWordCompletion.proseContext(after: #"Following \cite{Baseline}, we observed "#, latex: true))
        XCTAssertNotNil(InlineWordCompletion.proseContext(after: #"\\cite{Smi"#, latex: true))
        XCTAssertNotNil(InlineWordCompletion.proseContext(after: #"\ref{eq:ene"#, latex: false))
        for input in ["The values are {prob", #"\caption[Short]{prob"#, #"\newacro{PDF}[PDF]{prob"#,
                      #"\newacronym[plural=PDFs]{pdf}{PDF}{prob"#, #"\emph{\textbf{prob"#,
                      "\\begin{document}\n{prob", #"\section{Results} {prob"#] {
            XCTAssertEqual(InlineWordCompletion.proseContext(after: input, latex: true)?.text, "prob", input)
        }
    }

    @MainActor func testNativeEditorReusesSlowApplePhraseThroughTypingAndTab() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[EditorAssistance.inlinePreference] = true
        fixture[CopilotExtension.activationPreference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        var pending: CheckedContinuation<String?, Never>?
        var requests = 0
        let assistance = EditorAssistance(appleCompletion: { _, _, _ in
            requests += 1
            return await withCheckedContinuation { pending = $0 }
        })
        defer { pending?.resume(returning: nil) }
        let frame = NSRect(x: 0, y: 0, width: 650, height: 300)
        let view = NSTextView(frame: frame)
        view.font = .systemFont(ofSize: 15)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { assistance.cancel(); window.close() }
        window.contentView = view
        XCTAssertTrue(window.makeFirstResponder(view))
        let leading = "Résumé 🌊\nResults "
        let trailing = "\nThe next paragraph stays intact."
        view.string = leading + trailing
        view.setSelectedRange(NSRange(location: leading.utf16.count, length: 0))
        assistance.schedule(view, file: nil, latex: false)
        for _ in 0..<150 where pending == nil { try await Task.sleep(for: .milliseconds(5)) }
        let reply = try XCTUnwrap(pending)
        pending = nil
        try await Task.sleep(for: .milliseconds(520))
        let typed = "indicate a "
        for character in typed {
            view.insertText(String(character), replacementRange: view.selectedRange())
            assistance.selectionChanged(view)
            assistance.schedule(view, file: nil, latex: false)
            try await Task.sleep(for: .milliseconds(5))
        }
        reply.resume(returning: "indicate a clear trend across all")
        func ghost() -> NSTextField? { view.subviews.compactMap { $0 as? NSTextField }.first }
        for _ in 0..<100 where ghost() == nil { try await Task.sleep(for: .milliseconds(5)) }
        let shown = try XCTUnwrap(ghost())
        XCTAssertEqual(shown.stringValue, "clear trend across all")
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(view.string, leading + typed + trailing)
        view.insertText("c", replacementRange: view.selectedRange())
        assistance.selectionChanged(view)
        assistance.schedule(view, file: nil, latex: false)
        for _ in 0..<100 where ghost()?.stringValue != "lear trend across all" { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(ghost() === shown)
        XCTAssertEqual(shown.stringValue, "lear trend across all")
        XCTAssertEqual(requests, 1)
        XCTAssertTrue(assistance.accept(view))
        XCTAssertEqual(view.string, leading + typed + "clear" + trailing)
        XCTAssertEqual(ghost()?.stringValue, " trend across all")
        XCTAssertTrue(assistance.accept(view))
        XCTAssertEqual(view.string, leading + typed + "clear trend" + trailing)
    }

    @MainActor func testPendingAppleRequestDoesNotRetainEditorAssistance() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[EditorAssistance.inlinePreference] = true
        fixture[CopilotExtension.activationPreference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }

        var pending: CheckedContinuation<String?, Never>?
        var cancelled = false
        var assistance: EditorAssistance? = EditorAssistance(appleCompletion: { _, _, _ in
            let reply: String? = await withCheckedContinuation { pending = $0 }
            cancelled = Task.isCancelled
            return reply
        })
        defer { pending?.resume(returning: nil) }
        weak var owner = assistance
        let frame = NSRect(x: 0, y: 0, width: 650, height: 300)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSTextView(frame: frame)
        window.contentView = view
        XCTAssertTrue(window.makeFirstResponder(view))
        view.string = "The result is cons"
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        assistance?.schedule(view, file: nil, latex: false)
        for _ in 0..<150 where pending == nil { try await Task.sleep(for: .milliseconds(5)) }
        let reply = try XCTUnwrap(pending)
        pending = nil

        assistance = nil
        XCTAssertNil(owner, "A waiting provider must release the editor owner")
        reply.resume(returning: "istent")
        for _ in 0..<100 where !cancelled { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(cancelled)
        XCTAssertFalse(view.subviews.contains { $0 is NSTextField })
    }

    @MainActor func testWrappedProsePreviewReflowsFollowingTextOnlyWhileVisible() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[EditorAssistance.inlinePreference] = true
        fixture[CopilotExtension.activationPreference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }

        let proposal = " from the filtered values"
        var response = proposal
        let assistance = EditorAssistance(appleCompletion: { _, _, _ in response })
        let frame = NSRect(x: 0, y: 0, width: 480, height: 240)
        let view = NSTextView(frame: frame)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { assistance.cancel(); window.close() }
        window.contentView = view
        view.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        view.textContainerInset = NSSize(width: 24, height: 24)
        let leading = "The setup replicates the original experiment. A stable reaction rate is evaluated"
        XCTAssertTrue(window.makeFirstResponder(view))
        let selection = NSRange(location: leading.utf16.count, length: 0)
        func caretRect(_ range: NSRange) -> CGRect {
            view.convert(window.convertFromScreen(view.firstRect(forCharacterRange: range, actualRange: nil)), from: nil)
        }
        func previews() -> [NSTextField] { view.subviews.compactMap { $0 as? NSTextField } }
        func showPreview() async throws {
            assistance.schedule(view, file: nil, latex: true)
            for _ in 0..<150 where previews().isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(previews().count, 2)
        }
        let cases = [(" across several reference datasets.", true),
                     (" " + String(repeating: "x", count: 35) + " is the next word.", false),
                     ("\nKeep the rest of the derivation.", false)]
        for (trailing, fitsAlongside) in cases {
            view.string = leading + trailing
            view.setSelectedRange(selection)
            let caret = caretRect(selection)
            XCTAssertGreaterThan(caret.minY, caretRect(NSRange(location: 0, length: 0)).minY)
            let following = NSRange(location: leading.utf16.count + 1, length: 1)
            let original = caretRect(following)
            try await showPreview()
            let fields = previews().sorted { $0.frame.minY < $1.frame.minY }
            let shown = try XCTUnwrap(fields.first)
            let continuation = try XCTUnwrap(fields.last)
            XCTAssertEqual(fields.map(\.stringValue).joined(separator: " "), proposal)
            XCTAssertEqual(shown.frame.minX, caret.minX, accuracy: 1)
            XCTAssertEqual(shown.frame.minY, caret.minY, accuracy: 1)
            XCTAssertFalse(shown.drawsBackground)
            XCTAssertEqual(continuation.frame.minY, caret.maxY, accuracy: 1)
            let moved = caretRect(following)
            if fitsAlongside {
                XCTAssertEqual(moved.minY, continuation.frame.minY, accuracy: 1)
                XCTAssertGreaterThanOrEqual(moved.minX, continuation.frame.maxX - 0.5)
            } else {
                XCTAssertGreaterThanOrEqual(moved.minY, continuation.frame.minY + caret.height - 0.5)
            }
            XCTAssertEqual(caretRect(selection), caret)
            XCTAssertEqual(view.selectedRange(), selection)
            XCTAssertEqual(view.string, leading + trailing)
            XCTAssertTrue(assistance.cancel())
            XCTAssertTrue(previews().isEmpty)
            XCTAssertEqual(caretRect(following), original)
            XCTAssertTrue(view.textContainer?.exclusionPaths.isEmpty == true)

            try await showPreview()
            XCTAssertTrue(assistance.accept(view))
            XCTAssertEqual(view.string, leading + " from" + trailing)
            assistance.cancel()
        }

        response = " from"
        let trailing = " increase in volume."
        view.string = leading + trailing
        view.setSelectedRange(selection)
        let following = NSRange(location: leading.utf16.count + 1, length: 1)
        let originalPosition = caretRect(following)
        assistance.schedule(view, file: nil, latex: true)
        for _ in 0..<150 where previews().isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(previews().map(\.stringValue), [response])
        XCTAssertGreaterThan(caretRect(following).minY, originalPosition.minY)
        XCTAssertEqual(view.string, leading + trailing)
    }

    @MainActor func testWrappedProsePreviewFollowsSourceIndentation() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[EditorAssistance.inlinePreference] = true
        fixture[CopilotExtension.activationPreference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }

        let frame = NSRect(x: 0, y: 0, width: 480, height: 240)
        let view = NSTextView(frame: frame)
        view.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        view.textContainerInset = NSSize(width: 24, height: 24)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let assistance = EditorAssistance(appleCompletion: { _, _, _ in " from the filtered values" })
        defer { assistance.cancel(); window.close() }
        window.contentView = view
        XCTAssertTrue(window.makeFirstResponder(view))
        let leading = "    The setup replicates the original experiment. A stable reaction rate is evaluated across a range"
        let trailing = " across several reference datasets."
        view.string = leading + trailing
        EditorSoftWrapIndentation.apply(to: view)
        let selection = NSRange(location: leading.utf16.count, length: 0)
        view.setSelectedRange(selection)
        assistance.schedule(view, file: nil, latex: true)
        for _ in 0..<150 where view.subviews.compactMap({ $0 as? NSTextField }).count < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        let fields = view.subviews.compactMap { $0 as? NSTextField }.sorted { $0.frame.minY < $1.frame.minY }
        XCTAssertGreaterThanOrEqual(fields.count, 2)
        let continuation = try XCTUnwrap(fields.last)
        let style = try XCTUnwrap(view.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        let margin = view.textContainerOrigin.x + (view.textContainer?.lineFragmentPadding ?? 0)
        XCTAssertGreaterThan(style.headIndent, 0)
        XCTAssertEqual(continuation.frame.minX, margin + style.headIndent, accuracy: 1)
        XCTAssertFalse(continuation.drawsBackground)
        XCTAssertEqual(view.string, leading + trailing)
        XCTAssertTrue(assistance.cancel())
        XCTAssertEqual(view.string, leading + trailing)
    }

    @MainActor func testTruncatedGhostNeverAcceptsUnseenWords() {
        let text = "anding quickly "
        let end = EditorAssistance.acceptanceEnd(in: text, atomic: false, whole: true, truncated: true)
        XCTAssertEqual(String(text[..<end]), "anding ")
        let full = EditorAssistance.acceptanceEnd(in: text, atomic: false, whole: true, truncated: false)
        XCTAssertEqual(String(text[..<full]), text)
        XCTAssertEqual(EditorAssistance.shorterCodePrefix(#"\longcommand+z"#), #"\longcommand"#)
        XCTAssertEqual(EditorAssistance.shorterCodePrefix("😀😀😀😀"), "😀😀")
        XCTAssertEqual(EditorAssistance.shorterCodePrefix("first\r\nsecond"), "first")
    }

    @MainActor func testMixedTeXProseWrapsAfterTheWordAtTheCaret() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[EditorAssistance.inlinePreference] = true
        fixture[CopilotExtension.activationPreference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }

        let frame = NSRect(x: 0, y: 0, width: 510, height: 240)
        let view = NSTextView(frame: frame)
        view.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        view.textContainerInset = NSSize(width: 24, height: 24)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let assistance = EditorAssistance(appleCompletion: { _, _, _ in #"eusing \ac{DNS} data"# })
        defer { assistance.cancel(); window.close() }
        window.contentView = view
        XCTAssertTrue(window.makeFirstResponder(view))
        let leading = "The two studies served as examples of r"
        view.string = leading
        let selection = NSRange(location: leading.utf16.count, length: 0)
        view.setSelectedRange(selection)
        let caret = view.convert(window.convertFromScreen(view.firstRect(forCharacterRange: selection, actualRange: nil)), from: nil)
        func previews() -> [NSTextField] { view.subviews.compactMap { $0 as? NSTextField }.sorted { $0.frame.minY < $1.frame.minY } }
        assistance.schedule(view, file: nil, latex: true)
        for _ in 0..<150 where previews().isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let fields = previews()
        XCTAssertEqual(fields.map(\.stringValue), ["eusing", #"\ac{DNS} data"#])
        let first = try XCTUnwrap(fields.first)
        XCTAssertEqual(first.frame.minX, caret.minX, accuracy: 1)
        XCTAssertEqual(first.frame.minY, caret.minY, accuracy: 1)
        XCTAssertEqual(view.string, leading)
        XCTAssertTrue(assistance.accept(view))
        XCTAssertEqual(view.string, leading + "eusing")
    }

    @MainActor func testOverflowingLaTeXPreviewStartsAtTextMargin() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[EditorAssistance.inlinePreference] = true
        fixture[CopilotExtension.activationPreference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }

        let frame = NSRect(x: 0, y: 0, width: 440, height: 240)
        let view = NSTextView(frame: frame)
        view.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        view.textContainerInset = NSSize(width: 24, height: 24)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let assistance = EditorAssistance(appleCompletion: { _, _, _ in
            XCTFail("The acronym continuation should come from the document")
            return nil
        })
        defer { assistance.cancel(); window.close() }
        window.contentView = view
        XCTAssertTrue(window.makeFirstResponder(view))
        let expected = #" \ac{DNS} cell"#
        let evidence = #"We evaluated the solution in each \ac{DNS} cell."#
        let leading = "The interpolated closure runs in each"
        view.string = evidence + "\n" + leading
        let selection = NSRange(location: view.string.utf16.count, length: 0)
        view.setSelectedRange(selection)
        let caret = view.convert(window.convertFromScreen(view.firstRect(forCharacterRange: selection, actualRange: nil)), from: nil)
        func preview() -> NSTextField? { view.subviews.compactMap { $0 as? NSTextField }.first }
        assistance.schedule(view, file: nil, latex: true)
        for _ in 0..<150 where preview() == nil { try await Task.sleep(for: .milliseconds(5)) }
        let field = try XCTUnwrap(preview())
        let margin = view.textContainerOrigin.x + (view.textContainer?.lineFragmentPadding ?? 0)
        XCTAssertEqual(field.stringValue, expected)
        XCTAssertEqual(field.frame.minX, margin, accuracy: 1)
        XCTAssertGreaterThanOrEqual(field.frame.minY, caret.maxY)
        XCTAssertFalse(field.drawsBackground)
        XCTAssertTrue(assistance.accept(view))
        XCTAssertEqual(view.string, evidence + "\n" + leading + #" \ac{DNS}"#)
    }

    @MainActor func testInlineProvidersReserveAndRestoreSpaceBeforeExistingText() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        let usage = AIUsage.shared
        let wasOnline = usage.online
        usage.online = true
        defer {
            defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain)
            usage.online = wasOnline
        }
        let frame = NSRect(x: 0, y: 0, width: 650, height: 300)
        let cases = [("this is exac", " the way you left me", "tly", false),
                     (#"\newacro{LES}{large-eddy simul"#, "}", "ation", true),
                     (#"\newacro{PDF}{"#, "}", "probability density function", true),
                     ("The estimates are {", "}", "consistent", true),
                     ("The estimates are {cons", " with the model}", "istent", true)]
        for usesCopilot in [true, false] {
            for (leading, trailing, expected, latex) in cases {
                let source = leading + trailing
                let selection = NSRange(location: leading.utf16.count, length: 0)
                var fixture = original
                fixture[EditorAssistance.inlinePreference] = true
                fixture[CopilotExtension.activationPreference] = usesCopilot
                fixture[CopilotExtension.preference] = usesCopilot
                fixture[NetworkAccessGate.preference] = false
                defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
                var requests = 0
                let assistance = EditorAssistance(copilot: { context, _, inputIsTeX in
                    XCTAssertTrue(usesCopilot)
                    XCTAssertEqual(context.source, source)
                    XCTAssertEqual(inputIsTeX, latex)
                    requests += 1
                    return .init(text: expected, accepted: { _ in })
                }, appleCompletion: { _, _, after in
                    XCTAssertFalse(usesCopilot)
                    XCTAssertEqual(after, trailing)
                    requests += 1
                    return expected
                })

                let view = MarkdownSourceTextView(frame: frame)
                let layout = EditorSpellingLayout()
                view.textContainer?.replaceLayoutManager(layout)
                let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                defer { assistance.cancel(); window.close() }
                window.contentView = view
                view.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
                view.textContainerInset = NSSize(width: 24, height: 24)
                view.string = source
                XCTAssertTrue(window.makeFirstResponder(view))
                view.setSelectedRange(selection)
                let container = try XCTUnwrap(view.textContainer)
                let existing = NSBezierPath(rect: NSRect(x: 90, y: 155, width: 30, height: 20))
                container.exclusionPaths = [existing]
                func trailingRect() -> CGRect {
                    let characters = NSRange(location: selection.location + (latex ? 0 : 1), length: 1)
                    let glyphs = layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
                    return layout.boundingRect(forGlyphRange: glyphs, in: container)
                }
                let initial = trailingRect()
                func showSuggestion() async throws -> NSTextField? {
                    let before = requests
                    assistance.schedule(view, file: nil, latex: latex)
                    for _ in 0..<150 where requests == before { try await Task.sleep(for: .milliseconds(5)) }
                    XCTAssertEqual(requests, before + 1)
                    return view.subviews.compactMap { $0 as? NSTextField }.first
                }
                let pending = try await showSuggestion()
                if latex {
                    let field = try XCTUnwrap(pending)
                    XCTAssertEqual(field.stringValue, expected)
                    if trailing == "}" {
                        let screen = view.firstRect(forCharacterRange: selection, actualRange: nil)
                        let caret = view.convert(window.convertFromScreen(screen), from: nil)
                        let brace = layout.glyphIndexForCharacter(at: selection.location)
                        XCTAssertEqual(field.frame.minX, caret.minX, accuracy: 1)
                        XCTAssertEqual(field.frame.minY, caret.minY, accuracy: 1)
                        XCTAssertEqual(layout.inlineCompletionOffset(for: brace), field.frame.width, accuracy: 0.1)
                        XCTAssertFalse(field.drawsBackground)
                        if !usesCopilot, expected.hasPrefix("probability"),
                           let directory = ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] {
                            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                            view.cacheDisplay(in: view.bounds, to: bitmap)
                            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("inline-acronym.png"))
                        }
                    }
                    XCTAssertEqual(view.string, source)
                    XCTAssertTrue(assistance.cancel())
                    XCTAssertNil(layout.inlineCompletionTail)
                    XCTAssertEqual(trailingRect(), initial)
                    XCTAssertEqual(container.exclusionPaths.count, 1)
                    _ = try await showSuggestion()
                    XCTAssertTrue(assistance.accept(view, whole: true))
                    XCTAssertEqual(view.string, leading + expected + trailing)
                    continue
                }
                let ghost = try XCTUnwrap(pending)
                XCTAssertEqual(ghost.stringValue, expected)
                XCTAssertGreaterThan(trailingRect().minX, initial.minX + 10)
                XCTAssertGreaterThanOrEqual(trailingRect().minX + view.textContainerOrigin.x, ghost.frame.maxX - 0.5)
                XCTAssertEqual(view.string, source)
                XCTAssertEqual(view.selectedRange(), selection)
                XCTAssertTrue(assistance.cancel())
                XCTAssertEqual(trailingRect(), initial)
                XCTAssertTrue(container.exclusionPaths.first === existing)
                XCTAssertEqual(container.exclusionPaths.count, 1)
                _ = try await showSuggestion()
                XCTAssertTrue(assistance.accept(view))
                XCTAssertEqual(view.string, leading + expected + trailing)
                XCTAssertEqual(container.exclusionPaths.count, 1)
                XCTAssertEqual(requests, 2)
            }
        }
    }

    @MainActor func testAppleCompletesAProseWordFromOneLetterUsingFollowingText() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[EditorAssistance.inlinePreference] = true
        fixture[CopilotExtension.activationPreference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        var requests = 0
        let assistance = EditorAssistance(appleCompletion: { completion, _, after in
            requests += 1
            XCTAssertEqual(completion.maximumWords, 1)
            if after == "gases expand." {
                return completion.separatingInsertion("anding", from: after)
            }
            guard after == " was reported." else { return nil }
            XCTAssertEqual(completion.prefix, "v")
            return completion.proseSuffix(from: "viscosity increased")
        })
        let frame = NSRect(x: 0, y: 0, width: 650, height: 300)
        let view = NSTextView(frame: frame)
        view.textContainer?.replaceLayoutManager(EditorSpellingLayout())
        view.font = .systemFont(ofSize: 15)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { assistance.cancel(); window.close() }
        window.contentView = view
        XCTAssertTrue(window.makeFirstResponder(view))
        let earlier = "The measured dynamic viscoelasticity agreed with the literature.\n"
        let leading = earlier + "The measured dynamic v"
        let resolved = leading + "iscosity was reported."
        view.string = resolved
        view.setSelectedRange(NSRange(location: leading.utf16.count, length: 0))
        assistance.schedule(view, file: nil, latex: false)
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertFalse(assistance.accept(view))
        XCTAssertEqual(view.string, resolved, "Leave the existing word alone when the caret is inside it")
        view.string = leading + " was reported."
        view.setSelectedRange(NSRange(location: leading.utf16.count, length: 0))
        assistance.schedule(view, file: nil, latex: false)
        for _ in 0..<150 where !view.subviews.contains(where: { ($0 as? NSTextField)?.stringValue == "iscosity" }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(requests, 2)
        XCTAssertTrue(assistance.accept(view))
        XCTAssertEqual(view.string, resolved)
        XCTAssertFalse(view.subviews.contains { $0 is NSTextField })

        func expectPreview(_ suffix: String) async throws {
            assistance.schedule(view, file: nil, latex: false)
            for _ in 0..<150 {
                if view.subviews.contains(where: { ($0 as? NSTextField)?.stringValue == suffix }) { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTFail("Missing preview: \(suffix)")
        }
        let joined = "The hot exp"
        view.string = joined + "gases expand."
        view.setSelectedRange(NSRange(location: joined.utf16.count, length: 0))
        try await expectPreview("anding ")
        view.insertText("an", replacementRange: view.selectedRange())
        try await expectPreview("ding ")
        view.deleteBackward(nil)
        try await expectPreview("nding ")
        XCTAssertEqual(requests, 3, "Backspace replays the preview without a new request")
        XCTAssertTrue(assistance.accept(view))
        XCTAssertEqual(view.string, "The hot expanding gases expand.")
    }

    @MainActor func testAppleIntelligenceMathsWhenOptedIn() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_APPLE_WORD_LIVE"] == "1" else {
            throw XCTSkip("Opt in to the on-device Apple Intelligence smoke check")
        }
        guard AppleIntelligence.status().ready else { throw XCTSkip(AppleIntelligence.status().message) }
        let before = "\\begin{align}\n  F &= "
        let after = "\n\\end{align}"
        let answer = await EditorAssistance.appleMathSuffix(before: before, after: after)
        print("Apple Intelligence maths: \(answer ?? "NONE")")
        if let answer {
            let context = try XCTUnwrap(CopilotCompletionContext(latex: before + after, cursor: before.utf16.count, prefix: nil, allowsCode: true))
            let point = ["line": context.row, "character": context.column]
            XCTAssertNotNil(context.suffix(from: ["insertText": answer, "range": ["start": point, "end": point]], latex: true))
        }
    }

    @MainActor func testAppleIntelligenceCompletesSyntheticEnglishWhenOptedIn() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_APPLE_WORD_LIVE"] == "1" else {
            throw XCTSkip("Opt in to the on-device Apple Intelligence smoke check")
        }
        let status = AppleIntelligence.status()
        guard status.ready else { throw XCTSkip(status.message) }
        let cases = [
            (before: "The experiment measures the dynamic viscos", after: " of water.", required: "ity"),
            (before: "The capital city of Finland is Hel", after: ".", required: "sinki"),
            (before: "The capital city of Finland is Hel", after: "", required: "sinki"),
            (before: #"Following \cite{Baseline}, the mesh was refined until "#, after: "", required: ""),
            (before: "The mean is the sum of the values divided by ", after: ".", required: ""),
            (before: "We repeated the simulation three times to ", after: " of the measurements.", required: ""),
        ]
        var phrases = 0
        for fixture in cases {
            let completion = try XCTUnwrap(InlineWordCompletion(before: fixture.before, allowNextWord: true))
            let start = ContinuousClock.now
            let suffix = await EditorAssistance.appleSuffix(completion, before: fixture.before, after: fixture.after)
            print("Apple Intelligence (\(start.duration(to: .now))): \(fixture.before)<CURSOR>\(fixture.after) → \(suffix ?? "NONE")")
            if !fixture.required.isEmpty {
                XCTAssertTrue(try XCTUnwrap(suffix).hasPrefix(fixture.required))
            } else if let suffix {
                let words = suffix.split(separator: " ").count
                XCTAssertLessThanOrEqual(words, 6)
                if words >= 2 { phrases += 1 }
            }
        }
        XCTAssertGreaterThanOrEqual(phrases, 2)
        let passage = String(repeating: "The filtered reaction rate varies across the turbulent flame and depends on the local flow conditions. ", count: 25)
        let following = String(repeating: "The next section compares the results with the reference data. ", count: 8)
        for prefix in ["tur", "mod", "reac", "tur"] {
            let before = String((passage + "We examine the " + prefix).suffix(2400))
            let completion = try XCTUnwrap(InlineWordCompletion(before: before, allowNextWord: true, finishesWordOnly: true))
            let start = ContinuousClock.now
            let result = await EditorAssistance.appleSuffix(completion, before: before, after: String(following.prefix(480)))
            print("Completion latency, long paragraph \(prefix): \(start.duration(to: .now)), suffix=\(result ?? "NONE")")
        }
        let joined = "The train is app"
        let partial = try XCTUnwrap(InlineWordCompletion(before: joined, allowNextWord: true, finishesWordOnly: true))
        let insertion = await EditorAssistance.appleSuffix(partial, before: joined, after: "the station from the west.")
        XCTAssertEqual(insertion, "roaching ", "Complete the partial word and preserve the existing next word")

        let sentence = "We consider two sources of error. The first is sensor drift. "
        let boundary = try XCTUnwrap(InlineWordCompletion(before: sentence, allowNextWord: true))
        let opening = await EditorAssistance.appleSuffix(boundary, before: sentence, after: "")
        print("Apple Intelligence next sentence: \(opening ?? "NONE")")
        XCTAssertNotNil(opening)
        for (before, after) in [
            ("The experiments were performed in a wind tunnel at ", " for each run."),
            ("The sample was heated to ", " for twenty minutes.")
        ] {
            let completion = try XCTUnwrap(InlineWordCompletion(before: before, allowNextWord: true))
            let suggestion = await EditorAssistance.appleSuffix(completion, before: before, after: after)
            XCTAssertNil(suggestion, "An unstated experimental condition should not be suggested")
        }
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
