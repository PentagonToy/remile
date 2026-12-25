import AppKit
import Foundation
import XCTest
@testable import Remile

final class CopilotCompletionTests: XCTestCase {
    @MainActor func testWriterTabAcceptsCopilotFromOneLetterInBodyAndTextObjects() async {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[CopilotExtension.activationPreference] = true
        fixture[CopilotExtension.preference] = true
        fixture[EditorAssistance.inlinePreference] = true
        fixture[NetworkAccessGate.preference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        let usage = AIUsage.shared
        let wasOnline = usage.online
        usage.online = true
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain); usage.online = wasOnline }

        var requests = 0, accepted = 0, cellMoves = 0
        let assistance = EditorAssistance(copilot: { context, file, latex in
            XCTAssertEqual(context.prefix?.prefix, "t")
            XCTAssertTrue(file?.lastPathComponent.hasPrefix("Writer-") == true)
            XCTAssertFalse(latex)
            requests += 1
            return .init(text: "urbulence", accepted: { _ in accepted += 1 })
        })
        let frame = NSRect(x: 0, y: 0, width: 720, height: 800)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let model = WriterModel()
        let canvas = WriterCanvas(model: model, assistance: assistance)
        window.contentView = canvas
        canvas.paginate()
        defer { canvas.suspend(); window.close() }
        guard let body = canvas.sheets.first?.text else { return XCTFail("Writer did not create its first page") }
        let cell = WriterBoxText(frame: NSRect(x: 20, y: 100, width: 200, height: 40))
        cell.font = NSFont.systemFont(ofSize: 14)
        cell.isRichText = false
        cell.allowsUndo = false
        canvas.configureCompletion(cell)
        cell.tab = { _ in cellMoves += 1 }
        canvas.addSubview(cell)
        for view in [body, cell] as [WriterCompletionText] {
            XCTAssertTrue(window.makeFirstResponder(view))
            view.setSelectedRange(NSRange(location: 0, length: 0))
            view.insertText("t", replacementRange: view.selectedRange())
            XCTAssertEqual(view.selectedRange(), NSRange(location: 1, length: 0))
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while !view.subviews.contains(where: { ($0 as? NSTextField)?.stringValue == "urbulence" }),
                  ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(view.subviews.contains { ($0 as? NSTextField)?.stringValue == "urbulence" })
            view.insertTab(nil)
            XCTAssertEqual(view.string, "turbulence")
        }
        XCTAssertEqual(model.storage.string, "turbulence")
        XCTAssertEqual(model.undo.undoActionName, "Accept Suggestion")
        model.undo.undo()
        XCTAssertEqual(model.storage.string, "t")
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(accepted, 2)
        XCTAssertEqual(cellMoves, 0)
        cell.insertTab(nil)
        XCTAssertEqual(cellMoves, 1)
    }

    func testCompletionUsesUTF16PositionsAndLimitsProseToThreeWords() throws {
        let before = "Heading\nThe 🌊 tur"
        let prefix = try XCTUnwrap(InlineWordCompletion(before: before))
        let context = CopilotCompletionContext(before: before, after: "", prefix: prefix)
        XCTAssertEqual(context.row, 1)
        XCTAssertEqual(context.column, 10)

        func item(_ insertion: String, start: Int, end: Int) -> [String: Any] {
            ["insertText": insertion, "range": [
                "start": ["line": 1, "character": start], "end": ["line": 1, "character": end]
            ]]
        }
        let result = try XCTUnwrap(context.suffix(from: item("turbulence increases rapidly here", start: 7, end: 10)))
        XCTAssertEqual(result.text, "bulence increases rapidly")
        XCTAssertEqual(result.acceptedLength, "turbulence increases rapidly".utf16.count)
        XCTAssertTrue(result.partial)
        XCTAssertEqual(context.suffix(from: item("turbulence increases", start: 7, end: 10))?.partial, false)
        XCTAssertEqual(context.suffix(from: item("turbulence\nincreases", start: 7, end: 10))?.text, "bulence")
        XCTAssertEqual(context.suffix(from: item("bulent", start: 10, end: 10))?.text, "bulent")
        XCTAssertNil(context.suffix(from: item("laminar", start: 7, end: 10)))
        XCTAssertNil(context.suffix(from: item("turbulence", start: 7, end: 11)))
        XCTAssertNil(context.suffix(from: item(" will increase", start: 10, end: 10)))

        let completeWord = "I love"
        let completePrefix = try XCTUnwrap(InlineWordCompletion(before: completeWord, allowNextWord: true))
        let continuationContext = CopilotCompletionContext(before: "Heading\n" + completeWord, after: "", prefix: completePrefix)
        XCTAssertEqual(continuationContext.suffix(from: item(" you", start: 6, end: 6))?.text, " you")
        XCTAssertEqual(continuationContext.suffix(from: item("love you", start: 2, end: 6))?.acceptedLength, 8)

        let initialWord = "Results "
        let boundary = try XCTUnwrap(InlineWordCompletion(before: initialWord, allowNextWord: true))
        let next = CopilotCompletionContext(before: "Heading\n" + initialWord, after: "", prefix: boundary)
        XCTAssertEqual(next.suffix(from: item("Results indicate that", start: 0, end: 8))?.text, "indicate that")
        let phrase = "indicate a trend beyond the expected range"
        let continuation = try XCTUnwrap(next.suffix(from: item("Results " + phrase, start: 0, end: 8)))
        XCTAssertEqual(continuation.text, boundary.proseSuffix(from: phrase))
        XCTAssertEqual(continuation.text, "indicate a trend beyond")
        XCTAssertEqual(continuation.acceptedLength, "Results indicate a trend beyond".utf16.count)
        XCTAssertTrue(continuation.partial)
        XCTAssertEqual(context.suffix(from: item("turbulence increases the mixing", start: 7, end: 10))?.text, "bulence increases the mixing")
        XCTAssertNil(next.suffix(from: item("Results \\cite{example}", start: 0, end: 8)))
        XCTAssertNil(InlineWordCompletion(before: #"\cite "#, allowNextWord: true))
        XCTAssertNil(InlineWordCompletion(before: "Results\n", allowNextWord: true))
    }

    func testLaTeXCompletionPreservesTextAcrossTheServerEditRange() throws {
        func item(_ text: String, _ start: (Int, Int), _ end: (Int, Int)) -> [String: Any] {
            ["insertText": text, "range": [
                "start": ["line": start.0, "character": start.1],
                "end": ["line": end.0, "character": end.1],
            ]]
        }

        let header = String(repeating: "% context\r\n", count: 300)
        let before = header + "\\begin{align}\r\n  🌊 x &= "
        let after = "\r\n\\end{align}"
        let maths = try XCTUnwrap(CopilotCompletionContext(latex: before + after, cursor: before.utf16.count, prefix: nil, allowsCode: true))
        XCTAssertTrue(maths.source.hasPrefix("% context\n"))
        XCTAssertEqual(maths.row, 301)
        XCTAssertEqual(maths.column, 10)
        let formula = #"\frac{a}{b}"# + "\n  &+ c"
        let tail = "\n\\end{align}"
        let reply = item("  🌊 x &= " + formula + tail, (301, 0), (302, 11))
        let insertion = try XCTUnwrap(maths.suffix(from: reply))
        XCTAssertEqual(insertion.text, formula.replacingOccurrences(of: "\n", with: "\r\n"))
        XCTAssertTrue(insertion.atomic)
        XCTAssertNil(maths.suffix(from: item("  🌊 y &= " + formula + tail, (301, 0), (302, 11))))
        XCTAssertNil(maths.suffix(from: item("  🌊 x &= " + formula + "\n\\end{equation}", (301, 0), (302, 11))))
        XCTAssertNil(maths.suffix(from: item("x", (301, 3), (301, 10))))

        let prose = "This is the reason why "
        let word = InlineWordCompletion(before: prose, allowNextWord: true)
        let mixed = try XCTUnwrap(CopilotCompletionContext(latex: prose + #" is cool! See \ac{LES}."#, cursor: prose.utf16.count, prefix: word))
        XCTAssertEqual(mixed.suffix(from: item(#"\ac{LES} is cool!"#, (0, mixed.column), (0, mixed.column + 9)), latex: true)?.text, #"\ac{LES}"#)
        let plain = try XCTUnwrap(CopilotCompletionContext(latex: prose, cursor: prose.utf16.count, prefix: word))
        XCTAssertEqual(plain.suffix(from: item("this works", (0, plain.column), (0, plain.column)))?.atomic, false)

        let definition = #"\newacro{TCI}{"#
        let column = definition.utf16.count
        let argument = try XCTUnwrap(CopilotCompletionContext(latex: definition + "}", cursor: column, prefix: nil, allowsCode: true))
        XCTAssertEqual(argument.suffix(from: item("text}", (0, column), (0, column)))?.text, "text")
        XCTAssertEqual(argument.suffix(from: item(#"\emph{text}"#, (0, column), (0, column)))?.text, #"\emph{text}"#)
        XCTAssertNil(argument.suffix(from: item("}", (0, column), (0, column))))
        let blankBody = "\\section{Methods}\n"
        XCTAssertNil(CopilotCompletionContext(latex: blankBody, cursor: blankBody.utf16.count, prefix: nil))
    }

    @MainActor func testCopilotShowsCodeBlocksAndLimitsManuscriptSuggestions() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[CopilotExtension.activationPreference] = true
        fixture[CopilotExtension.preference] = true
        fixture[EditorAssistance.inlinePreference] = true
        fixture[NetworkAccessGate.preference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        let usage = AIUsage.shared
        let wasOnline = usage.online
        usage.online = true
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain); usage.online = wasOnline }

        let block = "\\newacro{SGS}{subgrid scale}\n\\newacro{DNS}{direct numerical simulation}"
        let longContinuation = #"\ac{LES} model for the flow"# + "\n" + #"See \cite{next}."#
        let cases = [("$x = ", "$ remains.", #"\frac{a}{b} + c"#, #"\frac{a}{b} + c"#, true),
                     ("\\newacro{LES}{large-eddy simulation}\n", "", block, block, true),
                     (#"Results from \ac{LES} confirm the value of the "#, "\n", longContinuation, #"\ac{LES} model for"#, false)]
        for (before, after, addition, expected, atomic) in cases {
            let frame = NSRect(x: 0, y: 0, width: 650, height: 300)
            let view = NSTextView(frame: frame)
            view.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
            let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            let source = before + after
            var accepted: Int?
            let assistance = EditorAssistance(copilot: { context, _, latex in
                XCTAssertTrue(latex)
                XCTAssertEqual(context.source, source)
                let caret = ["line": context.row, "character": context.column]
                guard let result = context.suffix(from: ["insertText": addition, "range": ["start": caret, "end": caret]], latex: true)
                else { return nil }
                XCTAssertEqual(result.atomic, atomic)
                return .init(text: result.text, accepted: { accepted = $0 }, atomic: result.atomic)
            }, appleCompletion: { _, _, _ in
                XCTFail("Only the selected provider should run")
                return nil
            })
            defer { assistance.cancel(); window.close() }
            view.string = source
            XCTAssertTrue(window.makeFirstResponder(view))
            view.setSelectedRange(NSRange(location: before.utf16.count, length: 0))
            assistance.schedule(view, file: nil, latex: true)
            for _ in 0..<120 where !view.subviews.contains(where: { ($0 as? NSTextField)?.stringValue == expected }) {
                try await Task.sleep(for: .milliseconds(5))
            }
            let preview = try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == expected })
            if atomic && addition == block {
                XCTAssertGreaterThan(preview.frame.height, 30)
                XCTAssertTrue(view.visibleRect.contains(preview.frame))
            }
            if !atomic { XCTAssertEqual(preview.maximumNumberOfLines, 1) }
            XCTAssertEqual(view.string, source)
            XCTAssertTrue(assistance.accept(view))
            let inserted = atomic ? expected : #"\ac{LES}"#
            XCTAssertEqual(view.string, before + inserted + after)
            XCTAssertEqual(accepted, inserted.utf16.count)
        }
    }

    func testLaTeXCodeRequiresSyntaxAtTheCaret() {
        for before in [#"\newacro{LES}{large-eddy simul"#, #"\usepackage[version=4]{mhc"#,
                       "\\usepackage[numbers,\n  sort", #"\renewcommand\bibfont{"#,
                       "\\newacro{LES}{large-eddy simulation}\n"] {
            XCTAssertTrue(CopilotCompletionContext.isLaTeXCode(before: before, file: nil), before)
        }
        for before in ["\\section{Methods}\n", #"\ac{LES} resolves the larger eddies "#,
                       "\\usepackage{natbib}\n\\begin{document}\nThe flow", "The flow ",
                       #"% \usepackage{a}"#] {
            XCTAssertFalse(CopilotCompletionContext.isLaTeXCode(before: before, file: nil), before)
        }
    }

    func testDownloadDigestRejectsMismatchedData() throws {
        let archive = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: archive) }
        try Data("abc".utf8).write(to: archive)
        XCTAssertNoThrow(try CopilotRuntime.verify(archive,
            checksum: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        XCTAssertThrowsError(try CopilotRuntime.verify(archive, checksum: String(repeating: "0", count: 64)))
    }

    func testRangeMayCoverIdenticalFollowingTextButCannotRewriteIt() throws {
        let before = "The dynamic v"
        let after = " was measured. 🌊"
        let prefix = try XCTUnwrap(InlineWordCompletion(before: before, minimumLetters: 1, finishesWordOnly: true))
        let context = CopilotCompletionContext(before: before, after: after, prefix: prefix)
        func item(_ text: String, tail: Int) -> [String: Any] {
            ["insertText": text, "range": [
                "start": ["line": 0, "character": context.column - 1],
                "end": ["line": 0, "character": context.column + tail]
            ]]
        }
        let match = try XCTUnwrap(context.suffix(from: item("viscosity was measured.", tail: 14)))
        XCTAssertEqual(match.text, "iscosity")
        XCTAssertTrue(match.partial)
        XCTAssertNil(context.suffix(from: item("viscosity was computed.", tail: 14)))
        XCTAssertNil(context.suffix(from: item("viscosity" + after, tail: after.utf16.count - 1)))
        let spaced = try XCTUnwrap(InlineWordCompletion(before: "The result is", minimumLetters: 1, allowNextWord: true))
        XCTAssertNil(spaced.proseSuffix(from: "is stable", after: " stable."))
    }

    @MainActor func testEditorSwitchKeepsExtensionAvailable() throws {
        let suite = "remile.copilot.switch." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let copilot = CopilotExtension(defaults: defaults)
        copilot.selectCompletion(copilot: true)
        XCTAssertFalse(CopilotExtension.isEnabled(in: defaults))
        copilot.setActivated(true)
        defaults.set(false, forKey: EditorAssistance.inlinePreference)
        copilot.selectCompletion(copilot: true)
        XCTAssertFalse(defaults.bool(forKey: EditorAssistance.inlinePreference))
        XCTAssertTrue(CopilotExtension.isEnabled(in: defaults))
        copilot.selectCompletion(copilot: false)
        XCTAssertFalse(CopilotExtension.isEnabled(in: defaults))
        XCTAssertTrue(defaults.bool(forKey: CopilotExtension.activationPreference))
        copilot.selectCompletion(copilot: true)
        copilot.setActivated(false)
        XCTAssertFalse(CopilotExtension.isEnabled(in: defaults))
    }

    @MainActor func testOfflineAndReconnectChangeTheEditorProviderWithoutChangingThePreference() {
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[CopilotExtension.activationPreference] = true
        fixture[CopilotExtension.preference] = true
        fixture[EditorAssistance.inlinePreference] = true
        fixture[NetworkAccessGate.preference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        let usage = AIUsage.shared
        let wasOnline = usage.online
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain); usage.online = wasOnline }
        usage.online = true
        let editor = EditorAssistance()
        XCTAssertTrue(CopilotExtension.canComplete)

        usage.online = false
        XCTAssertTrue(editor.preferencesChanged())
        XCTAssertTrue(CopilotExtension.enabled)
        XCTAssertFalse(CopilotExtension.canComplete)

        usage.online = true
        XCTAssertTrue(editor.preferencesChanged())
        XCTAssertTrue(CopilotExtension.canComplete)

        fixture[NetworkAccessGate.preference] = true
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        XCTAssertTrue(editor.preferencesChanged())
        XCTAssertFalse(CopilotExtension.canComplete)
        fixture[NetworkAccessGate.preference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        XCTAssertTrue(editor.preferencesChanged())
        XCTAssertTrue(CopilotExtension.canComplete)
    }

    @MainActor func testOfficialServerHandshakeWhenFixtureIsProvided() async throws {
        guard let path = ProcessInfo.processInfo.environment["REMILE_COPILOT_FIXTURE"] else {
            throw XCTSkip("Set REMILE_COPILOT_FIXTURE for the official server smoke check")
        }
        let client = try CopilotRPC(executable: URL(fileURLWithPath: path))
        defer { client.stop() }
        client.serverRequest = { method, _ in method == "workspace/configuration" ? [] : nil }
        let response = try await client.request("initialize", [
            "processId": ProcessInfo.processInfo.processIdentifier,
            "rootUri": NSNull(), "workspaceFolders": [], "capabilities": [:],
            "initializationOptions": [
                "editorInfo": ["name": "remile", "version": "0.3"],
                "editorPluginInfo": ["name": "remile Copilot smoke check", "version": "1.0"]
            ]
        ]) as? [String: Any]
        XCTAssertNotNil(response?["capabilities"])
        client.notify("initialized")
        let status = try await client.request("checkStatus") as? [String: Any]
        XCTAssertNotNil(status?["status"] as? String)
    }

    @MainActor func testEditorUsesOnlyTheActiveCompletionProvider() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[CopilotExtension.activationPreference] = true
        fixture[CopilotExtension.preference] = true
        fixture[EditorAssistance.inlinePreference] = true
        fixture[NetworkAccessGate.preference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        let usage = AIUsage.shared
        let wasOnline = usage.online
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain); usage.online = wasOnline }
        usage.online = true

        var copilotHasSuggestion = true
        var copilotRequests = 0
        var appleRequests = 0
        var pending: CheckedContinuation<CopilotExtension.Proposal?, Never>?
        var pendingApple: CheckedContinuation<String?, Never>?
        var waitForApple = false
        var acceptedLengths: [Int] = []
        defer { pending?.resume(returning: nil); pendingApple?.resume(returning: nil) }
        let assistance = EditorAssistance(copilot: { context, _, _ in
            copilotRequests += 1
            if copilotRequests == 1 {
                if context.prefix?.prefix.isEmpty == true {
                    return copilotHasSuggestion ? .init(text: "indicate", accepted: { _ in }) : nil
                }
                return await withCheckedContinuation { pending = $0 }
            }
            return context.prefix?.prefix == "turx" ? .init(text: "ample", accepted: { _ in }) : nil
        }, appleCompletion: { completion, _, _ in
            appleRequests += 1
            if waitForApple { return await withCheckedContinuation { pendingApple = $0 } }
            return completion.insertion(for: completion.prefix.isEmpty ? "suggest" : "turbulent")
        })
        let frame = NSRect(x: 0, y: 0, width: 550, height: 300)
        let view = NSTextView(frame: frame)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { assistance.cancel(); window.close() }
        window.contentView = view
        XCTAssertTrue(window.makeFirstResponder(view))
        let source = "An experiment characterised turbulence.\nThe experiment measures tur"
        let cases = [
            (enabled: true, online: true, typed: "b", expected: "bulence increases", copilot: 1, apple: 0),
            (enabled: true, online: true, typed: "bulence ", expected: "bulence increases", copilot: 1, apple: 0),
            (enabled: true, online: true, typed: "bulence in", expected: "bulence increases", copilot: 1, apple: 0),
            (enabled: true, online: true, typed: "x", expected: "xample", copilot: 2, apple: 0),
            (enabled: true, online: false, typed: "", expected: "bulent", copilot: 0, apple: 1),
            (enabled: false, online: true, typed: "", expected: "bulent", copilot: 0, apple: 1)
        ]
        for scenario in cases {
            fixture[CopilotExtension.activationPreference] = scenario.enabled
            defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
            usage.online = scenario.online
            copilotHasSuggestion = true
            copilotRequests = 0
            appleRequests = 0
            acceptedLengths = []
            view.string = source
            view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
            assistance.schedule(view, file: nil, latex: false)

            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            if scenario.copilot > 0 {
                while pending == nil, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(5))
                }
                let reply = try XCTUnwrap(pending)
                pending = nil
                XCTAssertTrue(view.subviews.compactMap { $0 as? NSTextField }.isEmpty, "Do not preview a different suggestion while waiting")
                XCTAssertEqual(appleRequests, 0)
                view.insertText(scenario.typed, replacementRange: view.selectedRange())
                assistance.selectionChanged(view)
                assistance.schedule(view, file: nil, latex: false)
                reply.resume(returning: .init(text: "bulence increases", accepted: {
                    acceptedLengths.append($0)
                }))
            }
            while !view.subviews.contains(where: { $0 is NSTextField }), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }, [String(scenario.expected.dropFirst(scenario.typed.count))])
            XCTAssertEqual(copilotRequests, scenario.copilot)
            XCTAssertEqual(appleRequests, scenario.apple)
            if scenario.typed == "b" {
                view.insertText("u", replacementRange: view.selectedRange())
                assistance.selectionChanged(view)
                assistance.schedule(view, file: nil, latex: false)
                let nextFrame = ContinuousClock.now.advanced(by: .milliseconds(150))
                while !view.subviews.contains(where: { ($0 as? NSTextField)?.stringValue == "lence increases" }),
                      ContinuousClock.now < nextFrame {
                    try await Task.sleep(for: .milliseconds(5))
                }
                XCTAssertEqual(view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }, ["lence increases"])
                XCTAssertEqual(copilotRequests, 1)
            }
            XCTAssertTrue(assistance.accept(view))
            if scenario.typed == "b" {
                XCTAssertEqual(view.string, source + "bulence")
                XCTAssertEqual(acceptedLengths, [7])
                XCTAssertEqual(view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }, [" increases"])
                XCTAssertTrue(assistance.accept(view))
                XCTAssertEqual(acceptedLengths, [7, 17])
                XCTAssertEqual(copilotRequests, 1)
            }
            XCTAssertEqual(view.string, source + scenario.expected)
        }

        fixture[CopilotExtension.activationPreference] = true
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        copilotHasSuggestion = false
        copilotRequests = 0
        appleRequests = 0
        view.string = "Results "
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        assistance.schedule(view, file: nil, latex: false)
        for _ in 0..<100 where copilotRequests == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(copilotRequests, 1)
        XCTAssertEqual(appleRequests, 0)
        XCTAssertFalse(view.subviews.contains { $0 is NSTextField })

        for useCopilot in [true, false] {
            fixture[CopilotExtension.activationPreference] = useCopilot
            defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
            copilotHasSuggestion = true
            copilotRequests = 0
            appleRequests = 0
            view.string = "The run ended. "
            view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
            assistance.schedule(view, file: nil, latex: false)
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while !view.subviews.contains(where: { $0 is NSTextField }), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            let expected = useCopilot ? "indicate" : "suggest"
            XCTAssertEqual(view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }, [expected])
            XCTAssertEqual(copilotRequests, useCopilot ? 1 : 0)
            XCTAssertEqual(appleRequests, useCopilot ? 0 : 1)
            XCTAssertTrue(assistance.accept(view))
            XCTAssertEqual(view.string, "The run ended. " + expected)
        }

        waitForApple = true
        appleRequests = 0
        view.string = "Results "
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        assistance.schedule(view, file: nil, latex: false)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while pendingApple == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let reply = try XCTUnwrap(pendingApple)
        pendingApple = nil
        view.insertText("s", replacementRange: view.selectedRange())
        assistance.selectionChanged(view)
        assistance.schedule(view, file: nil, latex: false)
        reply.resume(returning: "suggest")
        for typed in ["", "u"] {
            if !typed.isEmpty {
                view.insertText(typed, replacementRange: view.selectedRange())
                assistance.selectionChanged(view)
                assistance.schedule(view, file: nil, latex: false)
            }
            let expected = typed.isEmpty ? "uggest" : "ggest"
            while !view.subviews.contains(where: { ($0 as? NSTextField)?.stringValue == expected }),
                  ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertEqual(view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }, [expected])
            XCTAssertEqual(appleRequests, 1)
        }
        XCTAssertTrue(assistance.accept(view))
        XCTAssertEqual(view.string, "Results suggest")
    }

    @MainActor func testAuthenticatedServerCompletesSyntheticEnglish() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["REMILE_COPILOT_ALLOW_LIVE"] == "1", let path = environment["REMILE_COPILOT_FIXTURE"] else {
            throw XCTSkip("Opt in to the authenticated Copilot smoke check")
        }
        let suite = "remile.copilot.smoke." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let executable = URL(fileURLWithPath: environment["REMILE_COPILOT_INSTALL_FIXTURE"] ?? path)
        let copilot = CopilotExtension(executable: executable, defaults: defaults)
        defer { copilot.stop(); defaults.removePersistentDomain(forName: suite) }
        await copilot.checkConnection()
        guard copilot.status == .ready else { throw XCTSkip("GitHub Copilot is not connected on this Mac") }
        defaults.set(true, forKey: CopilotExtension.activationPreference)
        defaults.set(true, forKey: CopilotExtension.preference)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executable.path))
        let examples = [
            (false, "The large-eddy simulation resolves the dominant eddies. The filtered equations describe homogeneous isotropic tur"),
            (true, "\\section{Methods}\nThe results are consistent with fully developed tur"),
            (false, "The capital city of Finland is ")
        ]
        for (latex, before) in examples {
            let prefix = try XCTUnwrap(InlineWordCompletion(before: before, allowNextWord: true))
            let context = CopilotCompletionContext(before: before, after: "", prefix: prefix)
            let start = ContinuousClock.now
            let proposal = await copilot.complete(context, file: nil, latex: latex)
            print("GitHub Copilot (\(start.duration(to: .now))): \(before)<CURSOR> → \(proposal?.text ?? "NONE")")
            let suffix = try XCTUnwrap(proposal?.text, "GitHub returned no suffix for the synthetic document")
            let words = suffix.split(separator: " ")
            XCTAssertTrue((1...prefix.maximumWords).contains(words.count))
            let first = try XCTUnwrap(words.first)
            XCTAssertEqual(prefix.insertion(for: prefix.prefix + first), String(first))
        }
    }
}
