import AppKit
import XCTest
@testable import Remile

final class EditorSpellingSuggestionTests: XCTestCase {
    func testFastSpellingRangeOnlyContainsTheCompletedWord() throws {
        for (text, word) in [("🌊 Résumé ", "Résumé"), ("We model flamelet-based.", "flamelet-based"), ("It wasn’t\n", "wasn’t")] {
            let source = text as NSString
            let range = try XCTUnwrap(EditorSpellcheck.completedWord(in: source, caret: source.length))
            XCTAssertEqual(source.substring(with: range), word)
        }
        for text in ["unfinished", "word  ", "grid12 ", "flamelet-", "wasn’", String(repeating: "a", count: 160) + " "] {
            let source = text as NSString
            XCTAssertNil(EditorSpellcheck.completedWord(in: source, caret: source.length), text)
        }
        XCTAssertNil(EditorSpellcheck.completedWord(in: "text", caret: NSNotFound))
    }

    @MainActor func testCompletedTypoGetsANativeSpellingMark() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture["editor.spellcheck"] = true
        fixture["editor.language"] = "en"
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        let editor = MarkdownEditorController()
        editor.texTheme = .remile
        let frame = NSRect(x: 0, y: 0, width: 650, height: 190)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { editor.suspend(); window.close() }
        window.contentView = editor.makeView()
        let source = "The model has "
        editor.update(source, size: 15, serif: false, document: "test.tex")
        let view = try XCTUnwrap(editor.textView)
        let layout = try XCTUnwrap(view.layoutManager)
        XCTAssertTrue(window.makeFirstResponder(view))
        view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
        view.insertText("imporved", replacementRange: view.selectedRange())
        let start = ContinuousClock.now
        view.insertText(" ", replacementRange: view.selectedRange())
        func marked() -> Bool {
            let state = layout.temporaryAttribute(.spellingState, atCharacterIndex: source.utf16.count, effectiveRange: nil) as? Int ?? 0
            return state & EditorSpellingMarks.spellingFlag != 0
        }
        while !marked(), start.duration(to: .now) < .seconds(2) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(marked(), "AppKit should mark the completed word")
        print("Completed-word spelling mark: \(start.duration(to: .now))")
        XCTAssertEqual(view.string, source + "imporved ")

        let typo = NSRange(location: source.utf16.count, length: "imporved ".utf16.count)
        view.insertText("improved ", replacementRange: typo)
        while marked(), start.duration(to: .now) < .seconds(2) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(marked(), "Editing the word should clear its temporary spelling mark")
        XCTAssertEqual(view.string, source + "improved ")
    }

    func testPersonalDictionaryKeepsTerminologyAndChecksOtherGrammar() throws {
        let stored = try XCTUnwrap(EditorDictionary("").adding("  flamelet "))
        let dictionary = EditorDictionary(stored)
        XCTAssertNil(dictionary.adding("Flamelet"))
        XCTAssertNil(dictionary.adding("two words"))
        XCTAssertNil(dictionary.adding(#"\cite"#))
        XCTAssertNotNil(dictionary.adding("CO2"))
        let source = "Flamelet and flamelet-based correlations has limits." as NSString
        let term = source.range(of: "Flamelet")
        let compoundPart = source.range(of: "flamelet", options: .backwards)
        let verb = source.range(of: "has")
        XCTAssertTrue(dictionary.protects(term, in: source))
        XCTAssertTrue(dictionary.protects(compoundPart, in: source))
        XCTAssertFalse(dictionary.protects(verb, in: source))
        XCTAssertEqual(dictionary.terms(in: source as String), ["Flamelet", "flamelet-based"])
        let grammar = NSTextCheckingResult.grammarCheckingResult(range: NSRange(location: 0, length: source.length), details: [
            [NSGrammarRange: NSValue(range: term)],
            [NSGrammarRange: NSValue(range: verb)]
        ])
        let results = dictionary.checkingResults([.spellCheckingResult(range: term), grammar], in: source)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual((results.first?.grammarDetails?.first?[NSGrammarRange] as? NSValue)?.rangeValue, verb)
    }

    func testPersonalDictionaryKeepsRegularPlurals() {
        let dictionary = EditorDictionary("flamelet\nwall-flamelet\nreflex\nslurry")
        let sentence = "Flamelets and wall-flamelets, flamelets-based models, reflexes and slurries. Flamelates, flameletes, reflexs and slurrys."
        let source = sentence as NSString
        let accepted = ["Flamelets", "wall-flamelets", "flamelets", "reflexes", "slurries"]
        let misspelled = ["Flamelates", "flameletes", "reflexs", "slurrys"]
        let results = (accepted + misspelled).map {
            NSTextCheckingResult.spellCheckingResult(range: source.range(of: $0, options: .backwards))
        }

        XCTAssertEqual(dictionary.checkingResults(results, in: source).map { source.substring(with: $0.range) }, misspelled)
        XCTAssertEqual(dictionary.terms(in: sentence), ["Flamelets", "wall-flamelets", "flamelets-based", "reflexes", "slurries"])
        XCTAssertFalse(EditorDictionary("flamelets").protects(NSRange(location: 0, length: 8), in: "flamelet"))
        XCTAssertFalse(EditorDictionary("").protects(source.range(of: "Flamelets"), in: source))
    }

    @MainActor func testMacsMergeExistingTermsAndSynchroniseRemoval() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let names = [UUID().uuidString, UUID().uuidString]
        let defaults = try names.map { try XCTUnwrap(UserDefaults(suiteName: $0)) }
        defer {
            for (name, store) in zip(names, defaults) { store.removePersistentDomain(forName: name) }
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(#"{"schema":1}"#.utf8).write(to: root.appendingPathComponent("remile-storage.json"))
        for (index, store) in defaults.enumerated() {
            store.set(root.path, forKey: StorageLocation.preference)
            store.set(names[index], forKey: StorageLocation.machinePreference)
            store.set(index == 0 ? "flamelet" : "subfilter", forKey: EditorDictionary.preference)
        }
        let stores = defaults.map { EditorDictionaryStore(defaults: $0) }
        stores.forEach { $0.refresh() }

        func expectWords(_ words: Set<String>) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while ContinuousClock.now < deadline {
                if defaults.allSatisfy({ Set(EditorDictionary($0.string(forKey: EditorDictionary.preference) ?? "").words) == words }) { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            for store in defaults {
                XCTAssertEqual(Set(EditorDictionary(store.string(forKey: EditorDictionary.preference) ?? "").words), words)
            }
        }

        try await expectWords(["flamelet", "subfilter"])
        stores[0].change("Flamelet", remove: true)
        stores[1].change("thermodiffusive")
        try await expectWords(["subfilter", "thermodiffusive"])

        let reopened = EditorDictionaryStore(defaults: defaults[0])
        reopened.refresh()
        try await expectWords(["subfilter", "thermodiffusive"])
    }

    @MainActor func testWriterUsesDictionaryForSpellingResults() {
        let canvas = WriterCanvas(model: WriterModel())
        let view = NSTextView(frame: .zero)
        view.string = "flamelets flamelates"
        let source = view.string as NSString
        let results = ["flamelets", "flamelates"].map { NSTextCheckingResult.spellCheckingResult(range: source.range(of: $0)) }
        XCTAssertEqual(canvas.spellingResults(results, in: view).count, 2)
        canvas.updateSpelling("flamelet", enabled: true)
        XCTAssertEqual(canvas.spellingResults(results, in: view).map(\.range), [source.range(of: "flamelates")])
        canvas.updateSpelling("", enabled: true)
        XCTAssertEqual(canvas.spellingResults(results, in: view).count, 2)
    }

    @MainActor func testLaTeXWritingReviewUsesThemedSpellingDots() async throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 650, height: 190)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let editor = MarkdownEditorController(), review = EditorWritingReview()
        editor.texTheme = .remile
        window.contentView = editor.makeView()
        let source = #"\section{Methods}"# + "\n\nThe model has imporved the estimate."
        editor.update(source, size: 17, serif: false)
        let view = try XCTUnwrap(editor.textView)
        let layout = try XCTUnwrap(view.layoutManager as? EditorSpellingLayout)
        let marks = try XCTUnwrap(layout.delegate as? EditorSpellingMarks)
        let offset = (source as NSString).range(of: "imporved").location
        await review.check(source, enabled: true, language: "en", editor: editor)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while layout.temporaryAttribute(EditorSpellingMarks.reviewSpelling, atCharacterIndex: offset, effectiveRange: nil) == nil,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let attrs = layout.temporaryAttributes(atCharacterIndex: offset, effectiveRange: nil)
        XCTAssertEqual(attrs[EditorSpellingMarks.reviewSpelling] as? Bool, true)
        XCTAssertNil(attrs[.underlineColor])
        let drawing = marks.layoutManager(layout, shouldUseTemporaryAttributes: attrs,
            forDrawingToScreen: true, atCharacterIndex: offset, effectiveRange: nil)
        XCTAssertEqual(drawing?[.underlineColor] as? NSColor, marks.ink)
        XCTAssertEqual(drawing?[.underlineStyle] as? Int, EditorSpellingMarks.style.rawValue)
    }

    @MainActor func testSpellingInkOnlyChangesScreenDrawing() throws {
        _ = NSApplication.shared
        let view = NSTextView(frame: .zero)
        view.string = "flamelates"
        let range = NSRange(location: 0, length: view.string.utf16.count)
        let spelling = EditorSpellingMarks.spellingFlag
        let layout = try XCTUnwrap(view.layoutManager)
        layout.addTemporaryAttribute(.spellingState, value: spelling, forCharacterRange: range)
        let native = layout.temporaryAttributes(atCharacterIndex: 0, effectiveRange: nil)
        let marks = EditorSpellingMarks.paper
        let drawing = try XCTUnwrap(marks.layoutManager(layout, shouldUseTemporaryAttributes: native,
            forDrawingToScreen: true, atCharacterIndex: 0, effectiveRange: nil))
        XCTAssertEqual(drawing[.spellingState] as? Int, 0)
        XCTAssertEqual(drawing[.underlineStyle] as? Int, NSUnderlineStyle.single.union(.patternDot).rawValue)
        XCTAssertEqual(drawing[.underlineColor] as? NSColor, RemileStyle.gold)
        XCTAssertEqual(layout.temporaryAttribute(.spellingState, atCharacterIndex: 0, effectiveRange: nil) as? Int, spelling)
        XCTAssertNil(view.textStorage?.attribute(.underlineStyle, at: 0, effectiveRange: nil))
        XCTAssertNil(marks.layoutManager(layout, shouldUseTemporaryAttributes: native,
            forDrawingToScreen: false, atCharacterIndex: 0, effectiveRange: nil))
    }

    @MainActor func testSourceMenuKeepsEditingAndSpellingActions() throws {
        _ = NSApplication.shared
        let view = MarkdownSourceTextView(frame: .zero)
        view.string = "An example"
        let selection = NSRange(location: 3, length: 7)
        view.setSelectedRange(selection)
        let nativeItems = [
            NSMenuItem(title: "Ask Siri", action: nil, keyEquivalent: ""),
            NSMenuItem(title: "examples", action: #selector(NSTextCheckingController.changeSpelling(_:)), keyEquivalent: "")
        ]
        for markdown in [true, false] {
            view.markdownMode = markdown
            let menu = view.sourceMenu(near: selection, spelling: nativeItems)
            XCTAssertEqual(Array(menu.items.filter { !$0.isSeparatorItem }.prefix(4).map(\.title)),
                           ["examples", "Cut", "Copy", "Paste"])
            XCTAssertNil(menu.item(withTitle: "Ask Siri"))
            XCTAssertNil(menu.item(withTitle: "Complete Math Command"))
            XCTAssertTrue(try XCTUnwrap(menu.item(withTitle: "Copy")).target === view)
        }
        view.isEditable = false
        let menu = view.sourceMenu(near: selection)
        XCTAssertEqual(menu.items.map(\.title), ["Copy"])
    }

    @MainActor func testShowsCorrectionOnlyForEditableProse() throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var isolated = original
        isolated["editor.language"] = "en_US"
        isolated["markdown.spellcheck"] = true
        isolated["editor.spellcheck"] = true
        isolated[EditorDictionary.preference] = ""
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
        isolated[EditorDictionary.preference] = "delicous"
        defaults.setVolatileDomain(isolated, forName: UserDefaults.argumentDomain)
        XCTAssertFalse(view.suggestSpelling(misspelled))
        isolated[EditorDictionary.preference] = ""
        defaults.setVolatileDomain(isolated, forName: UserDefaults.argumentDomain)
        XCTAssertTrue(view.suggestSpelling(misspelled))
        review.dismissSuggestion()
        view.isEditable = false
        XCTAssertFalse(view.suggestSpelling(misspelled))
        view.isEditable = true
        isolated["markdown.spellcheck"] = false
        defaults.setVolatileDomain(isolated, forName: UserDefaults.argumentDomain)
        XCTAssertFalse(view.suggestSpelling(misspelled))
    }
}
