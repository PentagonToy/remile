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
        XCTAssertEqual(boundary.proseSuffix(from: "indicate a clear trend under these conditions"), "indicate a clear trend under these")
        XCTAssertEqual(typed.proseSuffix(from: "indicate a clear trend"), "cate a")
        XCTAssertEqual(boundary.proseSuffix(from: "indicate\nanother line"), "indicate")
        XCTAssertEqual(typed.proseSuffix(from: "indicate, with reservations"), "cate")
        XCTAssertNil(boundary.proseSuffix(from: "NONE"))
        XCTAssertNil(boundary.proseSuffix(from: "the answer is NONE"))
        XCTAssertNil(boundary.proseSuffix(from: #"\cite{baseline}"#))
        XCTAssertNil(typed.proseSuffix(from: "show that"))
        XCTAssertNil(boundary.proseSuffix(from: "The sum of the samples", before: "It equals the sum of the samples divided by "))
        XCTAssertNil(boundary.proseSuffix(from: "obtained in three runs", after: " obtained in three runs."))
        XCTAssertEqual(boundary.proseSuffix(from: "the number of samples", before: "It equals the sum of the samples divided by "), "the number of samples")
    }

    func testRepeatedContinuationRequiresSpecificUnambiguousWording() throws {
        let before = "We estimate the filtered reaction rate from the model. We estimate the filtered reaction "
        let completion = try XCTUnwrap(InlineWordCompletion(before: before, allowNextWord: true))
        XCTAssertEqual(completion.repeatedContinuation(before: before), "rate from the model")
        XCTAssertNil(completion.repeatedContinuation(before: "We estimate the filtered reaction rate from the model. We capture the filtered reaction progress in the experiment. We estimate the filtered reaction "))
        XCTAssertNil(completion.repeatedContinuation(before: "We estimate the filtered reaction rate from the model. They estimate the "))
    }

    func testRepeatedTerminologyPreservesOnlyWordsSupportedByTheDocument() throws {
        let established = "We estimate the filtered reaction rate from the model. We estimate the filtered reaction ra"
        let completion = try XCTUnwrap(InlineWordCompletion(before: established, minimumLetters: 2))
        XCTAssertEqual(completion.repeatedContinuation(before: established), "te from")

        let diverging = "We estimate the filtered reaction rate first. We estimate the filtered reaction rate separately. We estimate the filtered reaction ra"
        XCTAssertEqual(completion.repeatedContinuation(before: diverging), "te")
        XCTAssertNil(completion.repeatedContinuation(before: "We estimate the filtered reaction rate first. We estimate the filtered reaction radius separately. We estimate the filtered reaction ra"))

        let boundary = try XCTUnwrap(InlineWordCompletion(before: "We estimate the filtered reaction ", allowNextWord: true))
        let shared = "We estimate the filtered reaction rate coefficient at each point. We estimate the filtered reaction rate coefficient locally. We estimate the filtered reaction "
        XCTAssertEqual(boundary.repeatedContinuation(before: shared), "rate coefficient")
        let sentence = "The test used the coarse mesh. We repeated the run in three stages. The test used the coarse mesh. "
        XCTAssertEqual(boundary.repeatedContinuation(before: sentence), "We repeated the run in three")
    }

    func testProseCompletionLeavesLaTeXArgumentsToTheEditor() {
        for input in [#"\citep[see][p. 10]{Smi"#, #"\ref{eq:ene"#, #"\ac{RAN"#, "\\cite{\n  Smi"] {
            XCTAssertFalse(InlineWordCompletion.canCompleteProse(after: input, latex: true), input)
        }
        XCTAssertTrue(InlineWordCompletion.canCompleteProse(after: #"Following \cite{Baseline}, we observed "#, latex: true))
        XCTAssertTrue(InlineWordCompletion.canCompleteProse(after: #"\\cite{Smi"#, latex: true))
        XCTAssertTrue(InlineWordCompletion.canCompleteProse(after: #"\ref{eq:ene"#, latex: false))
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

    @MainActor func testCompletingAProseWordKeepsFollowingTextIntact() async throws {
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
            XCTAssertEqual(after, " was measured.")
            XCTAssertEqual(completion.maximumWords, 1)
            return completion.proseSuffix(from: "viscosity increased")
        })
        let frame = NSRect(x: 0, y: 0, width: 650, height: 300)
        let view = NSTextView(frame: frame)
        view.font = .systemFont(ofSize: 15)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { assistance.cancel(); window.close() }
        window.contentView = view
        XCTAssertTrue(window.makeFirstResponder(view))
        let leading = "The viscos"
        view.string = "The viscosity was measured."
        view.setSelectedRange(NSRange(location: leading.utf16.count, length: 0))
        assistance.schedule(view, file: nil, latex: false)
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(requests, 0, "Leave the existing word alone when the caret is inside it")
        view.string = leading + " was measured."
        view.setSelectedRange(NSRange(location: leading.utf16.count, length: 0))
        assistance.schedule(view, file: nil, latex: false)
        for _ in 0..<150 where !view.subviews.contains(where: { ($0 as? NSTextField)?.stringValue == "ity" }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(requests, 1)
        XCTAssertTrue(assistance.accept(view))
        XCTAssertEqual(view.string, "The viscosity was measured.")
        XCTAssertFalse(view.subviews.contains { $0 is NSTextField })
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
