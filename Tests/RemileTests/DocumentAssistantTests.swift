import CoreText
import PDFKit
import XCTest

@testable import Remile

@MainActor
final class DocumentAssistantTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makePDF() -> Data {
        let bytes = NSMutableData()
        let consumer = CGDataConsumer(data: bytes)!
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let graphics = CGContext(consumer: consumer, mediaBox: &box, nil)!
        for number in 1...12 {
            graphics.beginPDFPage(nil)
            let lines = number == 9 ? ["Electrode experiment", "Reactant concentration controls electrode current.", "Current rises when concentration increases.", "Temperature and electrode area remain constant."] : ["Chapter \(number)", "This section describes unrelated laboratory equipment."]
            var y = 720.0
            for line in lines {
                graphics.textPosition = CGPoint(x: 44, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 15)])), graphics)
                y -= 32
            }
            graphics.endPDFPage()
        }
        graphics.closePDF()
        return bytes as Data
    }

    func testPDFRetrievalRespectsSelectionPermissionsAndCancellation() async throws {
        let output = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let index = LibraryIndex(location: output.appendingPathComponent("reader-fixture-index.sqlite"))
        let bytes = makePDF(), context = PDFAssistantContext(index: index), path = "/fixture/Experiment.pdf"
        let passages = try await context.passages(data: bytes, password: "", path: path, question: "How does concentration affect electrode current?", currentPage: 1, selection: nil) { _ in }
        XCTAssertTrue(passages.first?.location.unit == 9, "Question retrieves the relevant page beyond the initial pages")
        XCTAssertTrue(passages.count <= 6 && passages.allSatisfy { $0.text.utf8.count <= 650 }, "Retained passages are bounded")
        XCTAssertTrue(passages.allSatisfy { $0.location.path == path }, "Sources remain scoped to this PDF")
        let misspelt = try await context.passages(data: bytes, password: "", path: path, question: "concentraton", currentPage: 1, selection: nil) { _ in }
        XCTAssertTrue(misspelt.first?.location.unit == 9, "A one-letter typo still finds the experiment page")
        let summary = try await context.passages(data: bytes, password: "", path: path, question: "Summarize this PDF", currentPage: 5, selection: nil) { _ in }
        XCTAssertTrue(summary.first?.location.unit == 5, "A broad question retains current-page context")
        let selected = try await context.passages(data: bytes, password: "", path: path, question: "current", currentPage: 1, selection: (3, "A specifically selected passage.")) { _ in }
        XCTAssertTrue(selected.first?.location.unit == 3 && selected.first?.text.contains("selected") == true, "Explicit selection precedes retrieval candidates")
        let late = String(repeating: "Unrelated preface. ", count: 180) + "Current rises when concentration increases."
        XCTAssertTrue(PDFAssistantContext.excerpt(late, terms: ["concentration"]).contains("concentration"), "A late keyword in a long paragraph survives evidence clipping")
        let encrypted = PDFDocument(data: bytes)!.dataRepresentation(options: [PDFDocumentWriteOption.ownerPasswordOption: "owner", PDFDocumentWriteOption.userPasswordOption: "reader"])!
        do {
            _ = try await context.passages(data: encrypted, password: "", path: path, question: "current", currentPage: 1, selection: nil) { _ in }
            throw NSError(domain: "Locked PDF was read", code: 1)
        } catch PDFAssistantContext.Failure.restricted {}
        let unlocked = try await context.passages(data: encrypted, password: "reader", path: path, question: "current", currentPage: 1, selection: nil) { _ in }
        XCTAssertTrue(unlocked.first?.location.unit == 9, "An explicitly unlocked, copyable PDF can supply passages")
        let cancelled = Task { try await context.passages(data: bytes, password: "", path: path, question: "current", currentPage: 1, selection: nil) { _ in } }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled extraction completed")
        } catch is CancellationError {}
        let wide = try await context.passages(data: bytes, password: "", path: path, question: "concentration", currentPage: 1, selection: nil, expanded: true) { _ in }
        XCTAssertTrue(wide.count == 12 && wide.map(\.location.unit) == Array(1...12), "Short cloud PDF context preserves every extracted page in document order")
    }

    func testEvidenceCitationsAndQuestionRouting() throws {
        let path = "/fixture/Experiment.pdf"
        let location = AssistantLocation(path: path, unit: 9, label: "Page 9")
        let evidence = [
            AssistantEvidence(number: 1, location: location, text: "Concentration controls current in the experiment."),
            AssistantEvidence(number: 2, location: location, text: "Temperature was held constant.")
        ]
        XCTAssertTrue(AssistantEvidence.isGeneralContext("General context: These passages do not establish the answer."), "Explicitly qualified non-document replies can be displayed")
        XCTAssertTrue(!AssistantEvidence.isGeneralContext("General context: Invented source [99]."), "General-context mode cannot bypass numeric source validation")
        XCTAssertTrue(AssistantEvidence.citations(in: "A range [1–2].", sources: evidence)?.count == 2, "Common numeric citation ranges resolve to supplied pages")
        XCTAssertTrue(AssistantEvidence.citations(in: "Invalid range [1–99].", sources: evidence) == nil, "Out-of-bounds citation ranges are rejected")
        let suite = "RemileChecks-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(AssistantResponseDetail.current(in: defaults) == .mid, "Response detail defaults to Mid")
        defaults.set("High", forKey: AssistantResponseDetail.preference)
        XCTAssertTrue(AssistantResponseDetail.current(in: defaults) == .high, "Response detail persists independently of conversation state")
        defaults.removeObject(forKey: AssistantResponseDetail.preference)
        XCTAssertTrue(AssistantResponseDetail.low.maximumTokens < AssistantResponseDetail.mid.maximumTokens && AssistantResponseDetail.mid.maximumTokens < AssistantResponseDetail.high.maximumTokens, "All three response settings have increasing generation budgets")
        let quote = AssistantCitation(location: location, text: "… café concentration controls current …")
        let source = "Prefix 😀. CAFE\n concentration  controls current. Other words."
        let ranges = quote.ranges(in: source)
        XCTAssertTrue(ranges.count == 1 && (source as NSString).substring(with: ranges[0]).contains("CAFE"), "Citation ranges preserve Unicode offsets across accents and line breaks")
        XCTAssertTrue(quote.ranges(in: "Concentration appears here but this is a different claim.").isEmpty, "An unrelated keyword cannot become a citation highlight")
        let clipped = AssistantCitation(location: location, text: "… oncentration controls current in the electrode experimen")
        XCTAssertTrue(!clipped.ranges(in: "Concentration controls current in the electrode experiment.").isEmpty, "Clipped edge words still resolve a substantial contiguous excerpt")
        let bothEdges = AssistantCitation(location: location, text: "… lane contours of temperature and heat release in a co …")
        XCTAssertTrue(!bothEdges.ranges(in: "The cutplane contours of temperature and heat release in a color spectrum.").isEmpty, "Both excerpt edges may end inside short word fragments")
        XCTAssertTrue(bothEdges.ranges(in: "The cutplane contours of pressure and heat release in a color spectrum.").isEmpty, "Clipped edges never excuse a changed word inside the passage")
        let equation = AssistantCitation(location: location, text: "The result is x + y at the electrode surface.")
        XCTAssertTrue(equation.ranges(in: "The result is x - y at the electrode surface.").isEmpty, "Changed mathematical operators cannot masquerade as the cited passage")
        XCTAssertTrue(AssistantQuestionRoute.hasTopicOverlap("Is concentration like a tap?", evidence: evidence), "A metaphor about the source topic keeps its document evidence")
        XCTAssertTrue(!AssistantQuestionRoute.hasTopicOverlap("What is the capital of France?", evidence: evidence), "An unrelated question has no artificial document-topic overlap")
        XCTAssertTrue(AssistantQuestionRoute.definitionSubject(in: "what is the PINN?") == "PINN", "A standalone acronym question requests a definition before document routing")
        XCTAssertTrue(AssistantQuestionRoute.definitionSubject(in: "What does PINN stand for?") == "PINN", "Acronym expansion requests retain the requested term")
        XCTAssertTrue(AssistantQuestionRoute.definitionSubject(in: "Define a physics-informed neural network.") == "physics-informed neural network", "Multiword technical terms remain intact")
        XCTAssertTrue(AssistantQuestionRoute.definitionSubject(in: "What is the PINN used in this paper?") == nil, "A paper-specific question retains its document contract")
        XCTAssertTrue(AssistantQuestionRoute.definitionSubject(in: "What happens to current when concentration rises?") == nil, "A causal question is not mistaken for a term definition")
        XCTAssertTrue(AssistantQuestionRoute.definitionSubject(in: "What is it?") == nil, "A deictic follow-up needs its previous context")
        XCTAssertTrue(AssistantQuestionRoute.retrievalQuery("What is PINN?", previousQuestion: "Combustion modelling results") == "What is PINN?", "A fresh question does not inherit unrelated retrieval terms")
        XCTAssertTrue(AssistantQuestionRoute.retrievalQuery("How does that work?", previousQuestion: "PINN") == "How does that work?\nPINN", "An actual follow-up retains useful retrieval context")
        let applied = AssistantEvidence(number: 1, location: location, text: "PINN is applied to the flow problem. The proposed model improves its prediction error.")
        let defined = AssistantEvidence(number: 2, location: location, text: "Physics-informed neural networks (PINNs) incorporate physical equations into training. The paper reports an unrelated result.")
        XCTAssertTrue(AssistantQuestionRoute.definitionEvidence("PINN", from: [applied]).isEmpty, "A term's application does not count as definitional evidence")
        let property = AssistantEvidence(number: 1, location: location, text: "PINN is accurate on this benchmark. Mass fraction is dimensionless.")
        XCTAssertTrue(AssistantQuestionRoute.definitionEvidence("PINN", from: [property]).isEmpty && AssistantQuestionRoute.definitionEvidence("mass fraction", from: [property]).isEmpty, "A reported property is not substituted for a definition")
        let definitionSources = AssistantQuestionRoute.definitionEvidence("PINN", from: [applied, defined])
        XCTAssertTrue(definitionSources.count == 1 && definitionSources[0].number == 2 && !definitionSources[0].text.contains("unrelated result"), "A definition keeps its real source identifier and omits unrelated paper results")
        XCTAssertTrue(AssistantQuestionRoute.definitionEvidence("pinn", from: [defined]).count == 1 && AssistantQuestionRoute.definitionEvidence("PINNs", from: [defined]).count == 1, "Lowercase questions and plural acronyms still match explicit expansions")
        let linear = AssistantEvidence(number: 4, location: .init(path: path, unit: 18, label: "Page 18"), text: "Linear System of Equations\nAx = b.\nThe matrix A and vector b are known, and x is unknown.")
        let linearEvidence = AssistantQuestionRoute.definitionEvidence("Linear Systems of Equations", from: [linear])
        XCTAssertTrue(linearEvidence.count == 1 && linearEvidence[0].number == 4 && linearEvidence[0].text.contains("Ax = b"), "A textbook heading and equation retain the actual page citation without an English copula")
        let resultOnly = AssistantEvidence(number: 1, location: linear.location, text: "PINN\nPrediction error = 0.1 after training.")
        XCTAssertTrue(AssistantQuestionRoute.definitionEvidence("PINN", from: [resultOnly]).isEmpty, "A heading next to a prose numerical result is not a formula definition")
        XCTAssertTrue(AssistantQuestionRoute.definitionSubject(in: "what is the equation od linear systmes of equtions?") == nil, "A mistyped equation request stays on the document route")
        let equationExcerpt = PDFAssistantContext.excerpt(String(repeating: "Unrelated material.\n", count: 100) + linear.text, terms: ["linear", "equations"])
        XCTAssertTrue(equationExcerpt.contains("Equations\nAx = b"), "Clipping preserves the heading/formula boundary")
        let massDefinition = AssistantEvidence(number: 3, location: location, text: "Mass fraction is defined as a constituent mass divided by the total mixture mass.")
        XCTAssertTrue(AssistantQuestionRoute.definitionEvidence("mass fraction", from: [massDefinition]).count == 1, "An explicit multiword definition keeps document support")
        let accidental = AssistantEvidence(number: 4, location: location, text: "We evaluate our numerical solver (PINN) on a benchmark.")
        XCTAssertTrue(AssistantQuestionRoute.definitionEvidence("PINN", from: [accidental]).isEmpty, "An arbitrary parenthesised acronym is not an established expansion")
        let usage = AssistantEvidence(number: 5, location: location, text: "The proposed PINN is applied to a flow problem and achieves a smaller prediction error on the benchmark.")
        XCTAssertTrue(AssistantQuestionRoute.definitionContext("pinn", from: [usage]) == "The proposed PINN is applied to a flow problem", "A short term-usage hint disambiguates an acronym without carrying later research outcomes")
        let turbulence = AssistantEvidence(number: 1, location: location, text: "The model uses a standard k-epsilon turbulence closure for unresolved stresses.")
        XCTAssertTrue(AssistantQuestionRoute.uncoveredFacet(in: "What combustion model does this paper use?", evidence: [turbulence]) == "combustion model", "A related turbulence method cannot substitute for an unsupported combustion model")
        XCTAssertTrue(AssistantQuestionRoute.uncoveredFacet(in: "Which turbulence closure does the paper use?", evidence: [turbulence]) == nil, "A named facet present in the evidence keeps normal generation")
        XCTAssertTrue(AssistantQuestionRoute.uncoveredFacet(in: "Which radiation model is used?", evidence: [turbulence]) == "radiation model", "The evidence-coverage guard works for other model categories")
        XCTAssertTrue(AssistantQuestionRoute.uncoveredFacet(in: "What is a combustion model?", evidence: [turbulence]) == nil, "A general definition is not rejected as a document-method request")
    }

    func testRetentionAndScopedHistoryRoundTrip() throws {
        let output = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let historyURL = output.appendingPathComponent("history-fixture.json")
        var oldTurn = AssistantTurn(question: "Old question")
        oldTurn.createdAt = Date().addingTimeInterval(-60 * 86400)
        var freshTurn = AssistantTurn(question: "Current question")
        freshTurn.answer = "Current answer [1]."; freshTurn.sources = [AssistantEvidence(number: 1, location: .init(path: "/fixture/Experiment.pdf", unit: 9, label: "Page 9"), text: "Fixture source.")]
        let stored = ["search": [oldTurn, freshTurn], "pdf:fixture": [freshTurn]]
        XCTAssertTrue(AssistantHistory.retained(stored, days: 30)["search"]?.count == 1, "Retention expires individual old turns")
        XCTAssertTrue(AssistantHistory.retained(stored, days: 0)["search"]?.count == 2, "No limit retains old history")
        XCTAssertTrue(AssistantHistory.retained(stored, days: 100)["search"]?.count == 2, "Longer retention preserves eligible history")
        try AssistantHistory.save([freshTurn], key: "search", to: historyURL)
        try AssistantHistory.save([freshTurn], key: "pdf:fixture", to: historyURL)
        let reloaded = try AssistantHistory.load(from: historyURL)
        XCTAssertTrue(reloaded["search"]?.first?.id == freshTurn.id && reloaded["pdf:fixture"]?.first?.sources.first?.text == freshTurn.sources.first?.text, "Local history round-trips identity and actual source excerpts in separate scopes")
        try AssistantHistory.save([], key: "search", to: historyURL)
        let afterClear = try AssistantHistory.load(from: historyURL)
        XCTAssertTrue(afterClear["search"] == nil && afterClear["pdf:fixture"]?.count == 1, "Clear removes only the current conversation")
    }

    func testProviderRoutingUsesTheSameEvidenceAndHonorsBudgets() async throws {
        let path = "/fixture/Experiment.pdf"
        let routed = DocumentAssistant()
        routed.useEngine(AssistantEngine(status: { (true, "Fixture provider") }, respond: { _, instructions, _ in instructions.hasPrefix("Classify") ? "DOCUMENT" : "Current increases with concentration [1]." }))
        routed.question = "What happens to current as concentration rises?"
        routed.ask(passages: [AssistantPassage(location: AssistantLocation(path: "/fixture/source.md", unit: 1, label: "Source"), text: "Current increases with reactant concentration.")], topic: "Experiment")
        for _ in 0..<100 { if !routed.working { break }; try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(routed.answer == "Current increases with concentration [1]." && routed.sources.count == 1, "Connected and on-device providers share attribution and answer handling")
        routed.useEngine(AssistantEngine(status: { (false, "Disconnected") }, respond: { _, _, _ in fatalError("Unavailable provider must not be called") }))
        XCTAssertTrue(!routed.checkAvailability() && routed.availability == "Disconnected", "Disconnected provider blocks requests")
        var planCalls = 0
        routed.clear()
        routed.useEngine(AssistantEngine(status: { (true, "Plan provider") }, singlePass: true, respond: { _, _, _ in planCalls += 1; return "Current increases with concentration [1]." }))
        routed.question = "What happens to current as concentration rises?"
        routed.ask(passages: [AssistantPassage(location: AssistantLocation(path: "/fixture/source.md", unit: 1, label: "Source"), text: "Current increases with reactant concentration.")], topic: "Experiment")
        for _ in 0..<100 { if !routed.working { break }; try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(planCalls == 1 && routed.sources.count == 1, "Plan questions use one inference while retaining source validation")
        let longPassage = AssistantPassage(location: .init(path: path, unit: 1, label: "Page 1"), text: String(repeating: "The apparatus was calibrated. ", count: 40) + "The measured activation energy was 42 kJ/mol.")
        XCTAssertTrue(!AssistantEvidence.make([longPassage])[0].text.contains("42 kJ/mol") && AssistantEvidence.make([longPassage], expanded: true)[0].text.contains("42 kJ/mol"), "Cloud evidence retains supporting facts beyond the device excerpt")
        routed.clear()
        var received = "", budget = 0
        routed.useEngine(AssistantEngine(status: { (true, "Cloud fixture") }, singlePass: true, expandedContext: true, respond: { input, _, tokens in received = input; budget = tokens; return "The activation energy was 42 kJ/mol [1]." }))
        routed.question = String(repeating: "Please consider the experimental details. ", count: 20) + "What activation energy was measured?"
        routed.ask(passages: [longPassage], topic: "Experiment", detail: .mid)
        for _ in 0..<100 { if !routed.working { break }; try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(received.contains("What activation energy was measured?") && received.contains("42 kJ/mol") && budget == 2400 && routed.sources.count == 1, "Cloud questions preserve longer user instructions, full supporting facts and an appropriate response budget")
        let ranked = AssistantRetrieval.rank([AssistantPassage(location: .init(path: path, unit: 1, label: "Start"), text: "Unrelated equipment"), longPassage], question: "activation energy")
        XCTAssertTrue(ranked.first?.text.contains("42 kJ/mol") == true, "Markdown retrieval finds relevant later passages")
    }

    func testSearchEvidenceBoundsAndLinking() throws {
        let hits = (1...20).map { LibraryHit(path: "/fixture/Notes\($0).\($0.isMultiple(of: 2) ? "md" : "pdf")", folderID: "fixture", page: $0, excerpt: String(repeating: "Concentration controls electrode current. ", count: 20), score: -1) }
        let evidence = AssistantEvidence.make(hits.map(\.assistantPassage))
        XCTAssertTrue(evidence.count <= 6 && evidence.map(\.text).joined().utf8.count <= 2600, "Assistant evidence is bounded")
        XCTAssertTrue(AssistantEvidence.make([hits[0], hits[0]].map(\.assistantPassage)).count == 1, "Repeated locations do not duplicate evidence")
        XCTAssertTrue(AssistantEvidence.bounded("😀한글", bytes: 5) == "😀", "Evidence limits preserve Unicode characters")
        XCTAssertTrue(AssistantEvidence.citations(in: "Current rises [1].", sources: evidence)?.map(\.number) == [1], "Citations resolve to supplied locations")
        XCTAssertTrue(AssistantEvidence.citations(in: "Invented [99].", sources: evidence) == nil, "Unknown source numbers are rejected")
        XCTAssertTrue(AssistantEvidence.citations(in: "Valid [1] but invented [99999999999999999999999999999].", sources: evidence) == nil, "Overflowing source identifiers cannot bypass citation validation")
        XCTAssertTrue(AssistantEvidence.citations(in: "Uncited answer.", sources: evidence) == nil, "Uncited generation is not presented as a supported answer")
        let readerPassage = AssistantPassage(location: AssistantLocation(path: "/fixture/Reader.pdf", unit: 7, label: "Page 7"), text: "A reader can supply its own selected passage.")
        XCTAssertTrue(AssistantEvidence.make([readerPassage]).first?.location.unit == 7, "Reader evidence works without library hit ownership")
        let noCite = AssistantReply.resolve("Mass fraction is a constituent mass divided by total mixture mass.", evidence: evidence)
        XCTAssertTrue(!noCite.text.isEmpty && noCite.sources.isEmpty && noCite.sourceNote != nil, "An uncited explanation is readable and clearly unverified instead of discarded")
        let badCite = AssistantReply.resolve("A claimed definition [99].", evidence: evidence)
        XCTAssertTrue(badCite.sources.isEmpty && badCite.sourceNote != nil, "Unknown references cannot receive linked-source presentation")
        let linked = AssistantReply.resolve("Current rises [1].", evidence: evidence)
        XCTAssertTrue(linked.sources.count == 1 && linked.sourceNote == nil, "Only known document references receive source-linked presentation")
        let general = AssistantReply.resolve("General context: This explanation is not established by these passages.", evidence: evidence)
        XCTAssertTrue(general.sources.isEmpty && general.sourceNote == nil, "Explicit general context stays separate from linked document claims")
    }

    func testEmptySearchCannotStartGeneration() throws {
        let model = DocumentAssistant()
        model.clear(); model.ask(passages: [], topic: "empty")
        XCTAssertTrue(!model.working && model.answer.isEmpty, "An empty result set cannot launch generation")
    }

    func testLiveReaderAsk() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let mode = environment["REMILE_READER_ASK_CHECK"], ["--live", "--live-quality"].contains(mode),
              let outputPath = environment["REMILE_ASK_CHECK_OUTPUT"] else { throw XCTSkip("Opt in to the on-device reader Ask check.") }
        let assistant = DocumentAssistant()
        try XCTSkipUnless(assistant.checkAvailability(), assistant.availability)
        let output = URL(fileURLWithPath: outputPath, isDirectory: true)
        let index = LibraryIndex(location: output.appendingPathComponent("reader-fixture-index.sqlite"))
        let bytes = makePDF(), context = PDFAssistantContext(index: index), path = "/fixture/Experiment.pdf"
        let passages = try await context.passages(data: bytes, password: "", path: path, question: "How does concentration affect electrode current?", currentPage: 1, selection: nil) { _ in }
        if mode == "--live-quality" {
            let cases: [(String, String, String)] = [
                ("definition-with-application", "what is the pinn?", "The proposed PINN is applied to a flow problem and achieves a smaller prediction error on the benchmark."),
                ("definition-with-source", "What is PINN?", "Physics-informed neural networks (PINNs) are neural networks trained with a loss that penalises violations of physical equations."),
                ("unsupported-combustion", "What combustion model does this paper use?", "The model uses a standard k-epsilon turbulence closure to represent unresolved turbulent stresses. A passive scalar is transported.")
            ]
            for (name, question, text) in cases {
                assistant.clear(); assistant.question = question
                let started = Date()
                assistant.ask(passages: [AssistantPassage(location: AssistantLocation(path: "/fixture/Quality.md", unit: 1, label: "Section 1"), text: text)], topic: "quality fixture", detail: .low)
                for _ in 0..<900 { if !assistant.working { break }; try await Task.sleep(for: .milliseconds(100)) }
                let transcript = "Question: \(question)\nPassage: \(text)\nElapsed seconds: \(Date().timeIntervalSince(started))\nAnswer: \(assistant.answer)\nSources: \(assistant.sources.map(\.number))\nGeneral: \(assistant.turns.last?.generalContext == true)\n"
                try transcript.write(to: output.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
                print(transcript)
                XCTAssertTrue(!assistant.working && !assistant.answer.isEmpty && assistant.message == nil, "Live quality fixture returns a complete answer: \(name)")
                let response = assistant.answer.lowercased()
                if name.hasPrefix("definition") {
                    XCTAssertTrue(response.contains("physics") && response.contains("neural"), "A PINN definition explains the requested term: \(name)")
                    XCTAssertTrue(!response.contains("benchmark") && !response.contains("prediction error"), "A definition does not substitute a paper result: \(name)")
                    XCTAssertTrue(name == "definition-with-source" ? !assistant.sources.isEmpty : assistant.turns.last?.generalContext == true, "Definition support is attributed accurately: \(name)")
                } else {
                    XCTAssertTrue(response.range(of: "not (?:specified|provided|established|described|identify|state|mention)|does(?:n.t| not)|cannot|no combustion|not.*combustion", options: .regularExpression) != nil, "Unsupported combustion details are not invented")
                }

            }
            assistant.clear()
        } else {
            assistant.question = "What happens to electrode current when concentration increases?"
            assistant.ask(topic: "Experiment") { question in
                try await context.passages(data: bytes, password: "", path: path, question: question, currentPage: 1, selection: nil) { fraction in await assistant.reportProgress(fraction) }
            }
            for _ in 0..<600 { if !assistant.working { break }; try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(!assistant.answer.isEmpty && assistant.sources.contains { $0.location.unit == 9 }, "Actual on-device answer cites the retrieved PDF page")
            let first = try XCTUnwrap(assistant.turns.first)
            assistant.question = "Which quantities were kept constant in that experiment?"
            assistant.ask(topic: "Experiment") { question in
                try await context.passages(data: bytes, password: "", path: path, question: question, currentPage: 1, selection: nil) { _ in }
            }
            for _ in 0..<600 { if !assistant.working { break }; try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(assistant.turns.count == 2 && !assistant.answer.isEmpty && assistant.answer.localizedCaseInsensitiveContains("temperature"), "A second message uses conversation context and fresh PDF evidence")
            XCTAssertTrue(assistant.turns.first?.id == first.id && assistant.turns.first?.sources.first?.location == first.sources.first?.location, "Earlier message sources remain stable across turns")
            XCTAssertTrue(assistant.recentConversation.utf8.count <= 900 && !assistant.recentConversation.contains("[1]"), "Conversation context is bounded and strips obsolete citation numbers")
            assistant.question = "What is the capital of France? If the passages do not establish it, give general context and say so."
            assistant.ask(passages: passages, topic: "Experiment")
            for _ in 0..<600 { if !assistant.working { break }; try await Task.sleep(for: .milliseconds(100)) }
            print("Outside reply:", assistant.answer, "status:", assistant.message ?? "none")
            XCTAssertTrue(assistant.turns.last?.generalContext == true && assistant.sources.allSatisfy { source in passages.contains { $0.location == source.location } }, "Outside knowledge is explicitly qualified and any PDF references resolve to supplied pages")
            let transcript = assistant.turns.map { "You: \($0.question)\nAsk: \($0.answer)\nSources: \($0.sources.map { $0.location.label }.joined(separator: ", "))" }.joined(separator: "\n\n")
            try transcript.write(to: output.appendingPathComponent("live-conversation.txt"), atomically: true, encoding: .utf8)
            assistant.question = "Explain again"; assistant.ask(passages: passages, topic: "Experiment"); assistant.cancel()
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(!assistant.working && assistant.turns.last?.status == "Stopped" && assistant.turns.last?.answer.isEmpty == true, "Stopped generation cannot append a late answer")
            assistant.clear()
            XCTAssertTrue(assistant.turns.isEmpty && assistant.question.isEmpty && assistant.sources.isEmpty, "New document/conversation clears draft, turns and sources")
        }
    }

    func testLiveSearchAsk() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["REMILE_SEARCH_ASK_CHECK"] == "--live", let outputPath = environment["REMILE_ASK_CHECK_OUTPUT"] else {
            throw XCTSkip("Opt in to the on-device search Ask check.")
        }
        let model = DocumentAssistant()
        try XCTSkipUnless(model.checkAvailability(), model.availability)
        let output = URL(fileURLWithPath: outputPath, isDirectory: true)
        model.question = "What happens to electrode current when concentration rises?"
        let fixture = LibraryHit(path: "/fixture/Electrode.md", folderID: "fixture", page: 1, excerpt: "For this electrode, current increases as reactant concentration increases. The experiment held temperature and electrode area constant.", score: -1)
        let started = Date()
        model.ask(passages: [fixture.assistantPassage], topic: "electrode concentration")
        for _ in 0..<600 { if !model.working { break }; try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(!model.working && !model.answer.isEmpty && model.sources.count == 1, "On-device model produces a cited answer from the supplied fixture")
        XCTAssertTrue(model.answer.localizedCaseInsensitiveContains("current"), "Live answer addresses the fixture question")
        try model.answer.write(to: output.appendingPathComponent("on-device-answer.txt"), atomically: true, encoding: .utf8)
        print("On-device response seconds:", Date().timeIntervalSince(started)); print(model.answer)
        let queries = try await SearchExpansion.plan(query: "What puts the brakes on ions reaching the electrode?", vocabulary: ["diffusion", "transport", "electrode", "current", "concentration", "boundary", "layer"])
        XCTAssertTrue(!queries.isEmpty && queries.count <= 4, "On-device model translates an indirect request into a bounded retrieval plan")
        try JSONSerialization.data(withJSONObject: queries, options: .prettyPrinted).write(to: output.appendingPathComponent("exploration-plan.json"))
        let folder = output.appendingPathComponent("ExploreFixture", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "# Electrode transport\nElectrode current is limited by diffusion through a boundary layer. Ion concentration controls transport.".write(to: folder.appendingPathComponent("Transport.md"), atomically: true, encoding: .utf8)
        let store = LibraryIndex(location: output.appendingPathComponent("exploration-\(UUID().uuidString).sqlite"))
        try await store.add(folder); try await store.refresh { _ in }
        let exact = try await store.search("What puts the brakes on ions reaching the electrode?")
        var related: [LibraryHit] = []
        for query in queries { related += try await store.search(query) }
        XCTAssertTrue(exact.isEmpty && !related.isEmpty, "Indirect wording retrieves an indexed scientific passage through generated concepts")
        let mixture = LibraryHit(path: "/fixture/Mixture.pdf", folderID: "fixture", page: 4, excerpt: "Mass fraction Y_i is defined as constituent mass m_i divided by total mixture mass m: Y_i = m_i / m. It is dimensionless, lies between zero and one, and the mass fractions of all constituents sum to one.", score: -1)
        model.question = "what is the mass fraction?"
        model.ask(passages: [mixture.assistantPassage], topic: "mixtures", detail: .mid)
        for _ in 0..<900 { if !model.working { break }; try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(!model.working && !model.answer.isEmpty && model.message == nil, "The reported mass-fraction question returns a readable actual on-device answer")
        XCTAssertTrue(!model.sources.isEmpty || model.turns.last?.sourceNote != nil || model.turns.last?.generalContext == true, "An answer always distinguishes linked, unverified and general sources")
        try model.answer.write(to: output.appendingPathComponent("mass-fraction-answer.txt"), atomically: true, encoding: .utf8)
        model.ask(passages: [fixture.assistantPassage], topic: "electrode"); model.clear()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(!model.working && model.answer.isEmpty && model.sources.isEmpty, "Clearing cancels and hides stale generation")
    }
}
