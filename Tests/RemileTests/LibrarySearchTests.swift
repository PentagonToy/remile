import PDFKit
import CoreText
import AppKit
import SwiftUI
import XCTest

@testable import Remile

final class LibrarySearchTests: XCTestCase {
    private func outputDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func fixture(_ url: URL, pages: [String]) throws {
        var media = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &media, nil) else { throw CocoaError(.fileWriteUnknown) }
        for content in pages {
            context.beginPDFPage(nil)
            var y: CGFloat = 730
            for line in content.components(separatedBy: "\n") {
                let attributes: [NSAttributedString.Key: Any] = [.font: CTFontCreateWithName("Helvetica" as CFString, 16, nil)]
                context.textPosition = CGPoint(x: 40, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes)), context)
                y -= 25
            }
            context.endPDFPage()
        }
        context.closePDF()
    }

    @MainActor func testEvidenceCancellationAndFailureKeepTheSubmittedKeywordSearch() async throws {
        let defaults = UserDefaults.standard
        let domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var online = domain
        online[NetworkAccessGate.preference] = false
        online["assistant.provider"] = "ChatGPT"
        online[SearchBoostPolicy.preference] = false
        defaults.setVolatileDomain(online, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain) }

        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let folder = output.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sentence = "The mixture contains hydrogen."
        try fixture(folder.appendingPathComponent("Fuel.pdf"), pages: ["An overview of hydrogen diffusion.", sentence])
        let store = LibraryIndex(location: output.appendingPathComponent("search.sqlite"))
        try await store.add(folder)
        try await store.refresh { _ in }

        let model = HomeModel(index: store)
        await model.load()
        model.query = sentence
        XCTAssertTrue(model.applySearchFilter(.init(fileName: "Fuel")))
        model.search()
        for _ in 0..<150 {
            if model.hasSubmittedSearch && !model.searching { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let hit = try XCTUnwrap(model.visibleHits.first { $0.page == 2 })
        model.selectResult(hit)
        model.showsCompactSearchPreview = true
        let reveal = model.resultRevealID
        let duration = model.searchDuration
        let hits = model.resultIDs

        _ = NSApplication.shared
        let host = NSHostingView(rootView: LibrarySearchView(model: model, open: { _ in }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func findPDF(_ view: NSView) -> PDFView? {
            view as? PDFView ?? view.subviews.lazy.compactMap(findPDF).first
        }
        for _ in 0..<150 {
            host.layoutSubtreeIfNeeded()
            if let pdf = findPDF(host), pdf.document != nil, !pdf.autoScales { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let preview = try XCTUnwrap(findPDF(host))
        let firstPage = try XCTUnwrap(preview.document?.page(at: 0))
        XCTAssertFalse(preview.autoScales, "The initial fit must complete before changing the scale")
        preview.scaleFactor = 1.25
        preview.go(to: firstPage)
        let zoom = preview.scaleFactor

        let waiting = AssistantEngine(status: { (true, "") }) { input, _, _ in
            if input == sentence { return #"{"queries":["hydrogen"]}"# }
            try await Task.sleep(for: .seconds(60))
            return ""
        }
        model.findEvidence(using: waiting)
        XCTAssertTrue(model.exploring)
        XCTAssertEqual(model.resultIDs, hits)
        for _ in 0..<150 {
            if case .some(.checking) = model.evidenceStage { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        if case .some(.checking) = model.evidenceStage {} else { XCTFail("Expected passage checking to be visible") }
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(findPDF(host) === preview)
        model.cancelExploration()
        XCTAssertNil(model.evidenceStage)
        XCTAssertFalse(model.exploring)
        XCTAssertTrue(model.hasSubmittedSearch)
        XCTAssertEqual(model.resultRevealID, reveal)
        XCTAssertEqual(model.selectedHit?.id, hit.id)
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(findPDF(host) === preview)
        XCTAssertTrue(preview.currentPage === firstPage)
        XCTAssertEqual(preview.scaleFactor, zoom, accuracy: 0.001)

        let failing = AssistantEngine(status: { (true, "") }) { input, _, _ in
            if input == sentence { return #"{"queries":["hydrogen"]}"# }
            throw ReferenceFailure("Test provider unavailable.")
        }
        model.findEvidence(using: failing)
        for _ in 0..<150 {
            if !model.exploring { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.evidenceFailure, "Test provider unavailable.")
        XCTAssertFalse(model.showingEvidence)
        XCTAssertTrue(model.hasSubmittedSearch)
        XCTAssertTrue(model.showsCompactSearchPreview)
        XCTAssertEqual(model.resultRevealID, reveal)
        XCTAssertEqual(model.selectedHit?.id, hit.id)
        XCTAssertEqual(model.resultIDs, hits)
        XCTAssertEqual(model.searchDuration, duration)
        XCTAssertEqual(model.searchFilter.fileName, "Fuel")
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(findPDF(host) === preview)
        XCTAssertTrue(preview.currentPage === firstPage)
        XCTAssertEqual(preview.scaleFactor, zoom, accuracy: 0.001)
    }

    func testClaimSearchKeepsEquivalentAndOpposingEvidenceAlongsideLiteralMatches() async throws {
        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let folder = output.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let literal = "Insulation reduces heat loss during winter."
        let equivalent = "A thermal barrier lowered energy leakage in cold weather."
        let opposing = "A thermal barrier did not lower energy leakage in cold weather."
        try fixture(folder.appendingPathComponent("study.pdf"), pages: [literal, equivalent, opposing])
        let store = LibraryIndex(location: output.appendingPathComponent("search.sqlite"))
        try await store.add(folder)
        try await store.refresh { _ in }
        let hits = try await SearchEvidence.candidates(for: literal,
            queries: ["insulation heat loss", "winter insulation", "winter heat loss"],
            concepts: [["insulation", "thermal barrier"], ["heat loss", "energy leakage"], ["winter", "cold weather"]],
            index: store, filter: .init())
        XCTAssertEqual(Set(hits.map(\.page)), [1, 2, 3])
    }

    func testLiteralRankingBreaksCoverageTiesWithoutLosingLaterPages() async throws {
        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let folder = output.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try fixture(folder.appendingPathComponent("study.pdf"), pages: [
            "The magnetic field is described here in the first part of the introduction.",
            "Magnetic field. Magnetic field."
        ])
        let store = LibraryIndex(location: output.appendingPathComponent("search.sqlite"))
        try await store.add(folder)
        try await store.refresh { _ in }
        let hits = try await SearchEvidence.candidates(for: "magnetic field", queries: [], index: store, filter: .init())
        XCTAssertEqual(hits.map(\.page), [2, 1])
    }

    @MainActor func testEvidenceUsesFilteredPassagesAndRechecksLivePDF() async throws {
        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let folder = output.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let paper = folder.appendingPathComponent("Paper.pdf")
        let sentence = "Diffusion accelerates hydrogen transport."
        try fixture(paper, pages: ["Unrelated initial page.", sentence])
        try fixture(folder.appendingPathComponent("Excluded.pdf"), pages: ["Diffusion in confidential material."])
        let store = LibraryIndex(location: output.appendingPathComponent("search.sqlite"))
        try await store.add(folder)
        try await store.refresh { _ in }
        let claim = "In the present study we find that molecular transport of hydrogen is accelerated by diffusion under the conditions of our experiment in the laboratory at room temperature."
        var calls = 0
        let engine = AssistantEngine(status: { (true, "") }) { input, _, _ in
            calls += 1
            if calls == 1 {
                XCTAssertEqual(input, claim)
                return #"{"queries":["diffusion","hydrogen transport"]}"#
            }
            XCTAssertTrue(input.contains(sentence))
            XCTAssertFalse(input.contains("confidential") || input.contains("Paper.pdf"))
            return #"{"results":[{"id":0,"basis":"original","reason":"Reports this observation.","verdict":"partial","quote":"Diffusion accelerates hydrogen transport."}]}"#
        }
        let hits = try await SearchEvidence.find(claim, index: store, filter: .init(fileName: "Paper"), engine: engine).hits
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(hits.count, 1)
        let hit = try XCTUnwrap(hits.first)
        XCTAssertEqual(hit.page, 2)
        XCTAssertEqual(hit.evidence, .partial)
        XCTAssertEqual(hit.excerpt, sentence)
        XCTAssertFalse(SearchText.matches(sentence, query: try XCTUnwrap(hit.matchQuery)).isEmpty)
        let document = try XCTUnwrap(PDFDocument(url: paper))
        let page = try XCTUnwrap(document.page(at: hit.page - 1))
        XCTAssertEqual(PDFCitation.selections(on: page, excerpt: hit.excerpt).first?.string, String(sentence.dropLast()))
        let invalid = #"{"results":[{"id":0,"basis":"original","reason":"Reports this observation.","verdict":"direct","quote":"Diffusion slows hydrogen transport."},{"id":1,"basis":"original","reason":"Reports this observation.","verdict":"direct","quote":"Diffusion accelerates hydrogen transport."}]}"#
        XCTAssertTrue(try SearchEvidence.verified(invalid, candidates: hits).isEmpty)
        try fixture(paper, pages: ["Unrelated initial page.", "An updated conclusion."])
        let stale = #"{"results":[{"id":0,"basis":"original","reason":"Reports this observation.","verdict":"direct","quote":"Diffusion accelerates hydrogen transport."}]}"#
        XCTAssertTrue(try SearchEvidence.verified(stale, candidates: hits).isEmpty)
        XCTAssertThrowsError(try SearchEvidence.verified("unstructured reply", candidates: hits))
    }

    @MainActor func testEvidenceGroupsPagesAndRejectsDuplicateDecisions() async throws {
        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let folder = output.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sentence = "The mixture contains hydrogen."
        try fixture(folder.appendingPathComponent("Fuel.pdf"), pages: [sentence, "Hydrogen occurs in the mixture.", "A third observation of hydrogen in the mixture."])
        let store = LibraryIndex(location: output.appendingPathComponent("search.sqlite"))
        try await store.add(folder)
        try await store.refresh { _ in }
        let engine = AssistantEngine(status: { (true, "") }) { input, _, _ in
            if input == sentence { return #"{"queries":["hydrogen"]}"# }
            let json = try JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any]
            XCTAssertEqual((json?["passages"] as? [Any])?.count, 3)
            let entries = try XCTUnwrap(json?["passages"] as? [[String: Any]])
            let decisions: [[String: Any]] = entries.enumerated().map { index, item in
                ["id": index, "basis":"original","reason":"Reports this observation.","verdict": index == 0 ? "background" : "direct", "quote": item["text"] as? String ?? ""]
            }
            return String(decoding: try JSONSerialization.data(withJSONObject: ["results": decisions]), as: UTF8.self)
        }
        let results = try await SearchEvidence.find(sentence, index: store, filter: .init(), engine: engine).hits
        XCTAssertEqual(results.compactMap(\.evidence), [.direct, .direct, .background])
        XCTAssertEqual(SearchResultGroup.make(ranked: RankedSearchHit.make(results)).count, 1)
        let ambiguous = #"{"results":[{"id":0,"basis":"original","reason":"Reports this observation.","verdict":"direct","quote":"The mixture contains hydrogen."},{"id":0,"basis":"original","reason":"Reports this observation.","verdict":"contradictory","quote":"The mixture contains hydrogen."}]}"#
        XCTAssertTrue(try SearchEvidence.verified(ambiguous, candidates: results).isEmpty)
    }

    func testClaimRetrievalAndPDFLineWrapsWithoutUsefulExpansion() async throws {
        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let folder = output.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let paper = folder.appendingPathComponent("Introduction.pdf")
        try fixture(paper, pages: ["In MRI, mag-\nnetic fields align the spins."])
        let store = LibraryIndex(location: output.appendingPathComponent("search.sqlite"))
        try await store.add(folder)
        try await store.refresh { _ in }
        let claim = #"In \ac{MRI}, spins align with the magnetic field~\cite{unrelated2020}."#
        let keywords = SearchEvidence.keywords(claim)
        XCTAssertTrue(keywords.contains("mri"))
        XCTAssertTrue(Set(keywords).isDisjoint(with: ["ac", "cite", "unrelated", "2020"]))
        let candidates = try await SearchEvidence.candidates(for: claim, queries: ["tomography"], index: store, filter: .init())
        XCTAssertEqual(candidates.count, 1)
        let response = #"{"results":[{"id":0,"basis":"original","reason":"Reports this observation.","verdict":"direct","quote":"In MRI, magnetic fields align the spins."}]}"#
        let hit = try XCTUnwrap(SearchEvidence.verified(response, candidates: candidates).first)
        let topic = try SearchEvidence.verified(response, candidates: candidates, topic: true)
        XCTAssertEqual(topic.first?.evidence, .background)
        let pdf = try XCTUnwrap(PDFDocument(url: paper))
        let page = try XCTUnwrap(pdf.page(at: 0))
        XCTAssertFalse(PDFCitation.selections(on: page, excerpt: hit.excerpt).isEmpty)
        let altered = response.replacingOccurrences(of: "align", with: "do not align")
        XCTAssertTrue(try SearchEvidence.verified(altered, candidates: candidates).isEmpty)
    }

    func testDistinctSourceSelectionPreservesRelevanceOrder() throws {
        func hit(_ name: String, _ page: Int, _ text: String) -> LibraryHit {
            LibraryHit(path: name, folderID: "test", page: page, excerpt: text, score: -1)
        }
        let passage = (1...65).map { "observation\($0)" }.joined(separator: " ")
        let first = hit("report.pdf", 1, passage)
        let second = hit("report.pdf", 2, "Additional observations on the same measurement")
        let converted = hit("export.md", 3, "Introduction " + passage)
        let copy = hit("another.pdf", 5, "Header " + passage)
        let independent = hit("new.pdf", 1, "A distinct analysis of the experiment")
        let ranked = try SearchEvidence.diverse([converted, first, second, copy, independent])
        XCTAssertEqual(ranked.map(\.id), [first.id, second.id, independent.id])
        let increase = hit("rise.pdf", 1, passage + " The value rose by 5%.")
        let decrease = hit("fall.pdf", 1, passage + " The value fell by 5%.")
        XCTAssertEqual(try SearchEvidence.diverse([increase, decrease]).count, 2)
        let shifted = hit("other.pdf", 1, passage.split(separator: " ").dropFirst(6).joined(separator: " ") + " additional")
        XCTAssertEqual(try SearchEvidence.diverse([first, shifted]).count, 1)
        let many = (1...40).map { hit("source\($0).pdf", 1, "Distinct evidence from experiment \($0)") }
        let crowded = try SearchEvidence.diverse([first, second, converted, copy] + many)
        XCTAssertEqual(crowded.count, 42)
        XCTAssertEqual(Set(crowded.prefix(24).map(\.path)).count, 23)
        XCTAssertEqual(crowded.prefix(2).map(\.id), [first.id, second.id])
    }

    @MainActor func testEvidenceContinuesWithoutReplanningOrUploadingReindexedText() async throws {
        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let folder = output.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 0..<26 {
            try "Hydrogen was detected in sample \(i).".write(to: folder.appendingPathComponent("sample\(i).md"), atomically: true, encoding: .utf8)
        }
        let store = LibraryIndex(location: output.appendingPathComponent("search.sqlite"))
        try await store.add(folder)
        try await store.refresh { _ in }
        let claim = "Hydrogen was detected."
        let pool = try await SearchEvidence.candidates(for: claim, queries: ["hydrogen detected"], index: store, filter: .init())
        XCTAssertEqual(pool.count, 26)
        let stale = try XCTUnwrap(pool.last)
        var calls = 0
        let engine = AssistantEngine(status: { (true, "") }) { input, _, _ in
            calls += 1
            if calls == 1 { return #"{"queries":["hydrogen"]}"# }
            let json = try JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any]
            let entries = try XCTUnwrap(json?["passages"] as? [[String: Any]])
            XCTAssertEqual(entries.count, calls == 2 ? 24 : 1)
            if calls == 2 {
                try "Updated manuscript without that observation.".write(toFile: stale.path, atomically: true, encoding: .utf8)
                try await store.refresh { _ in }
            }
            let decisions: [[String: Any]] = entries.enumerated().map { i, entry in
                ["id": i, "verdict": "direct", "basis": i == 0 ? "synthesis" : i == 1 ? "unclear" : "original",
                 "reason": "Reports detection.", "quote": entry["text"] as? String ?? ""]
            }
            return String(decoding: try JSONSerialization.data(withJSONObject: ["results": decisions]), as: UTF8.self)
        }
        var updates: [Int] = []
        let result = try await SearchEvidence.find(claim, index: store, filter: .init(), engine: engine) { checked, total in
            XCTAssertEqual(total, 26)
            updates.append(checked)
        }
        XCTAssertEqual(updates, [0, 24, 26])
        XCTAssertEqual(result.hits.count, 25)
        XCTAssertEqual(result.checked, 26)
        XCTAssertEqual(result.skipped, 1)
        XCTAssertFalse(result.hits.contains { $0.id == stale.id })
        XCTAssertEqual(result.hits.first?.assessment?.basis, .original)
        XCTAssertEqual(result.hits.last?.evidence, .partial)
        XCTAssertEqual(calls, 3)
    }

    @MainActor func testScreeningFindsLateCounterexampleAndPreservesEarlierHits() async throws {
        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let folder = output.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 0..<55 {
            let text = "Heating increased pressure in experiment \(i)."
            try text.write(to: folder.appendingPathComponent("sample\(i).md"), atomically: true, encoding: .utf8)
        }
        let contrary = "Warming did not raise pressure in the sealed chamber."
        try contrary.write(to: folder.appendingPathComponent("Contrary.md"), atomically: true, encoding: .utf8)
        let store = LibraryIndex(location: output.appendingPathComponent("search.sqlite"))
        try await store.add(folder)
        try await store.refresh { _ in }
        var calls = 0
        var reviewSizes: [Int] = []
        let engine = AssistantEngine(status: { (true, "") }) { input, instructions, _ in
            calls += 1
            if calls == 1 { return #"{"queries":["heating pressure"],"concepts":[["heating","warming"],["pressure"]]}"# }
            let json = try JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any]
            if instructions == AssistantPrompts.evidenceScreen {
                let tuples = try XCTUnwrap(json?["passages"] as? [[Any]])
                let index = try XCTUnwrap(tuples.firstIndex { ($0.last as? String) == contrary })
                XCTAssertEqual(tuples[index].first as? Int, index)
                return "{\"keep\":[\(index)]}"
            }
            let entries = try XCTUnwrap(json?["passages"] as? [[String: Any]])
            reviewSizes.append(entries.count)
            let selected = entries.firstIndex { ($0["text"] as? String) == contrary } ?? 0
            let quote = try XCTUnwrap(entries[selected]["text"] as? String)
            let verdict = quote == contrary ? "contradictory" : "direct"
            return #"{"results":[{"id":\#(selected),"basis":"original","reason":"Reports measured pressure.","verdict":"\#(verdict)","quote":"\#(quote)"}]}"#
        }
        let result = try await SearchEvidence.find("Heating increased pressure.", index: store, filter: .init(), engine: engine)
        XCTAssertEqual(result.hits.compactMap(\.evidence), [.direct, .contradictory])
        XCTAssertEqual(result.checked, 56)
        XCTAssertEqual(result.reviewed, 25)
        XCTAssertEqual(reviewSizes, [24, 1])
        XCTAssertEqual(calls, 4)
    }

    @MainActor func testEvidenceResultsAndReuseRespectScopeAndFileRevisions() async throws {
        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let folder = output.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let note = folder.appendingPathComponent("Study.md")
        let sentence = "The mixture contains hydrogen."
        try sentence.write(to: note, atomically: true, encoding: .utf8)
        try "Confidential hydrogen data.".write(to: folder.appendingPathComponent("Other.md"), atomically: true, encoding: .utf8)
        let store = LibraryIndex(location: output.appendingPathComponent("search.sqlite"))
        try await store.add(folder)
        try await store.refresh { _ in }
        var requests = 0
        let engine = AssistantEngine(status: { (true, "") }) { input, instructions, _ in
            requests += 1
            if instructions == AssistantPrompts.evidenceQueries { return #"{"queries":["hydrogen"]}"# }
            XCTAssertFalse(input.contains("Confidential"))
            return #"{"results":[{"id":0,"basis":"original","reason":"Reports detection.","verdict":"direct","quote":"The mixture contains hydrogen."}]}"#
        }
        func run(_ scope: String, kind: LibrarySearchFilter.Kind = .all) async throws -> SearchEvidence.Batch {
            try await SearchEvidence.find(sentence, index: store, filter: .init(fileName: "Study", kind: kind),
                                          engine: engine, cacheScope: scope)
        }
        let first = try await run("A")
        let repeatSearch = try await run("A")
        XCTAssertTrue(repeatSearch.reused)
        XCTAssertEqual(first.hits.map(\.id), repeatSearch.hits.map(\.id))
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(first.hits.map(\.path), [note.path])
        XCTAssertEqual(first.hits.first?.evidence, .direct)
        _ = try await run("B")
        _ = try await run("B", kind: .markdown)
        XCTAssertEqual(requests, 6)
        try (sentence + " New data.").write(to: note, atomically: true, encoding: .utf8)
        let stale = try await run("B")
        XCTAssertTrue(stale.hits.isEmpty)
        try await store.refresh { _ in }
        let refreshed = try await run("A")
        XCTAssertFalse(refreshed.reused)
        XCTAssertEqual(requests, 9)
    }

    @MainActor func testEvidenceDoesNotUploadOutdatedMarkdown() async throws {
        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let folder = output.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let note = folder.appendingPathComponent("Methods.md")
        try "# Experiment\nDiffusion did not change the result.".write(to: note, atomically: true, encoding: .utf8)
        let store = LibraryIndex(location: output.appendingPathComponent("search.sqlite"))
        try await store.add(folder)
        try await store.refresh { _ in }
        var requests = 0
        let engine = AssistantEngine(status: { (true, "") }) { input, _, _ in
            requests += 1
            if input == "Diffusion changed the result." { return #"{"queries":["diffusion"]}"# }
            return #"{"results":[{"id":0,"basis":"original","reason":"Reports this observation.","verdict":"contradictory","quote":"Diffusion did not change the result."}]}"#
        }
        let hits = try await SearchEvidence.find("Diffusion changed the result.", index: store, filter: .init(), engine: engine).hits
        XCTAssertEqual(hits.first?.evidence, .contradictory)
        XCTAssertEqual(hits.first?.sectionTitle, "Experiment")
        try "Updated".write(to: note, atomically: true, encoding: .utf8)
        let after = try await SearchEvidence.find("Diffusion changed the result.", index: store, filter: .init(), engine: engine).hits
        XCTAssertTrue(after.isEmpty)
        XCTAssertEqual(requests, 3)
    }

    @MainActor func testCancellingEvidenceStopsBeforeSendingPassages() async throws {
        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let store = LibraryIndex(location: output.appendingPathComponent("search.sqlite"))
        var requests = 0
        let engine = AssistantEngine(status: { (true, "") }) { _, _, _ in
            requests += 1
            withUnsafeCurrentTask { $0?.cancel() }
            return #"{"queries":["diffusion"]}"#
        }
        let task = Task { try await SearchEvidence.find("One claim", index: store, filter: .init(), engine: engine) }
        do {
            _ = try await task.value
            XCTFail("Cancelled evidence must not publish results")
        } catch is CancellationError {}
        XCTAssertEqual(requests, 1)
    }

    @MainActor func testEvidenceSkipsJudgementWhenNothingMatches() async throws {
        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let store = LibraryIndex(location: output.appendingPathComponent("search.sqlite"))
        var calls = 0
        let engine = AssistantEngine(status: { (true, "") }) { _, _, _ in
            calls += 1
            return #"{"queries":["diffusion"]}"#
        }
        let hits = try await SearchEvidence.find("A claim", index: store, filter: .init(), engine: engine).hits
        XCTAssertTrue(hits.isEmpty)
        XCTAssertEqual(calls, 1)
    }

    func testLiteralRankedAndMarkdownSearchPreserveTheIndex() async throws {
        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let folder = output.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = folder.appendingPathComponent("A.pdf")
        let second = folder.appendingPathComponent("B.pdf")
        let blank = folder.appendingPathComponent("Scan.pdf")
        try fixture(first, pages: ["Turbulent combustion\nHydrogen and ammonia flames.", "A different subject\nNumerical transport.\n난류 연소"])
        try fixture(second, pages: ["Other topics\nLaboratory notes\nNothing here\nCombustion is turbulent in this example."])
        try fixture(blank, pages: [""])
        let database = output.appendingPathComponent("search.sqlite")
        let store = LibraryIndex(location: database)
        try await store.add(folder)
        do { try await store.add(folder); throw NSError(domain: "Unexpected duplicate", code: 1) }
        catch LibraryIndex.Failure.folderOverlap {}
        try await store.refresh { _ in }
        let summary = try await store.summary()
        XCTAssertTrue(summary.documents == 3 && summary.pages == 4, "Index document/page totals")
        XCTAssertTrue(summary.needsOCR == 1, "Report blank pages")
        var hits = try await store.search("turbulent combustion")
        XCTAssertTrue(hits.count == 2 && hits.first?.path == first.path && hits.first?.page == 1, "Rank heading-rich page first")
        hits = try await store.search("\"turbulent combustion\"")
        XCTAssertTrue(hits.count == 1 && hits[0].path == first.path, "Phrase preserves term adjacency")
        hits = try await store.search("TURBULENT combustion")
        XCTAssertTrue(hits.count == 2, "Case-insensitive matching")
        hits = try await store.search("난류 연소")
        XCTAssertTrue(hits.count == 1 && hits[0].page == 2, "Korean terms retain the correct page")
        hits = try await store.search("hydrogen nonexistent")
        XCTAssertTrue(hits.isEmpty, "Every query term is required")
        do { _ = try await store.search("***"); throw NSError(domain: "Unexpected query", code: 1) }
        catch LibraryIndex.Failure.emptyQuery {}
        do { _ = try await store.search("\"unfinished phrase"); throw NSError(domain: "Unbalanced query", code: 1) }
        catch LibraryIndex.Failure.invalidQuery {}
        do { _ = try await store.search(String(repeating: "word ", count: 25)); throw NSError(domain: "Long query", code: 1) }
        catch LibraryIndex.Failure.invalidQuery {}
        _ = try await store.search("combustion OR x' ; DROP TABLE documents --")
        let afterQuery = try await store.summary()
        XCTAssertTrue(afterQuery.documents == 3, "Query syntax cannot inject SQL/FTS operators")
        let ranked = try await store.rankedPage("How can hydrogen burn in flames?").hits
        XCTAssertTrue(ranked.first?.path == first.path && ranked.first?.page == 1, "B0 searches natural questions without AI or all-token filtering")
        let rankedPhrase = try await store.rankedPage("\"turbulent combustion\"").hits
        XCTAssertTrue(rankedPhrase.count == 1 && rankedPhrase[0].path == first.path, "B0 keeps exact quoted phrase constraints")
        let partialRanked = try await store.rankedPage("hydrogen nonexistent").hits
        XCTAssertTrue(partialRanked.count == 1 && partialRanked[0].path == first.path, "B0 preserves partial lexical candidates")
        let expandedRanked = try await store.rankedPage("hydrogen", expansions: ["numerical transport"]).hits
        XCTAssertTrue(expandedRanked.contains { $0.page == 2 && $0.path == first.path }, "Guided fusion retains original and expanded candidates")
        XCTAssertTrue(ranked[0].matchQuery?.contains("hydrogen") == true && ranked[0].excerpt.contains("Hydrogen"), "B0 highlights actual matched surface forms")
        let reopened = LibraryIndex(location: database)
        hits = try await reopened.search("hydrogen")
        XCTAssertTrue(hits.count == 1 && hits[0].page == 1, "Index survives connection reopen")

        let markdown = folder.appendingPathComponent("Research.md")
        let markdownSource = "# Transport\nElectrochemistry tracks ions.\n\n## Boundary conditions\nElectrochemistry at an electrode.\n```swift\n# Not a heading\n```"
        try markdownSource.write(to: markdown, atomically: true, encoding: .utf8)
        try await store.refresh { _ in }
        hits = try await store.search("electrochemistry")
        XCTAssertTrue(hits.count == 2 && hits.allSatisfy(\.isMarkdown), "Markdown sections are searchable beside PDFs")
        XCTAssertTrue(Set(hits.map(\.page)) == [1, 2], "Markdown hits retain stable section anchors")
        hits = try await store.search("boundary conditions")
        XCTAssertTrue(hits.first?.page == 2 && hits.first?.excerpt.contains("Boundary conditions") == true, "Heading search reveals the matching Markdown section")
        let missingLetter = try await store.spellingSuggestions("electrochemstry electrode")
        XCTAssertTrue(missingLetter.contains("electrochemistry electrode"), "Spelling suggestions retain other query words and require actual hits")
        let exactPhrase = try await store.spellingSuggestions("\"electrochmeistry\"")
        XCTAssertTrue(exactPhrase.isEmpty, "Quoted literal phrases are never silently corrected")
        let noGuess = try await store.spellingSuggestions("zzqxvvzzq")
        XCTAssertTrue(noGuess.isEmpty, "No invented correction is offered for distant vocabulary")

        let damaged = folder.appendingPathComponent("Invalid.md")
        try Data([0xff, 0xfe, 0xff]).write(to: damaged)
        try await store.refresh { _ in }
        let withInvalidMarkdown = try await store.summary()
        XCTAssertTrue(withInvalidMarkdown.failed == 1, "Invalid UTF-8 Markdown is reported without aborting indexing")
        try "# Replacement\nZirconia references.".write(to: markdown, atomically: true, encoding: .utf8)
        try await store.refresh { _ in }
        hits = try await store.search("electrochemistry")
        XCTAssertTrue(hits.isEmpty, "Editing Markdown removes stale sections")
        hits = try await store.search("zirconia")
        XCTAssertTrue(hits.count == 1 && hits.first?.page == 1, "Edited Markdown sections become searchable")
        // Cancelling a refresh must not run deletion cleanup against a partial scan.
        let cancelled = Task {
            try await store.refresh { value in
                if value.completed == 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { try await cancelled.value; throw NSError(domain: "Cancellation not propagated", code: 1) }
        catch is CancellationError {}
        hits = try await store.search("hydrogen")
        XCTAssertTrue(hits.count == 1, "Cancellation preserves previously committed pages")
        let missing = output.appendingPathComponent("library-away")
        // A bookmark follows a move, so remove the original after making the recovery copy.
        try FileManager.default.copyItem(at: folder, to: missing)
        try FileManager.default.removeItem(at: folder)
        var unavailableRejected = false
        do { try await store.refresh { _ in } }
        catch { unavailableRejected = true }
        XCTAssertTrue(unavailableRejected, "Unavailable folder is rejected")
        hits = try await store.search("hydrogen")
        XCTAssertTrue(hits.count == 1, "Unavailable folder cannot erase the index")
        try FileManager.default.moveItem(at: missing, to: folder)
        let registered = try await store.summary().folders
        try await store.remove(XCTUnwrap(registered.first))
        let removed = try await store.summary()
        hits = try await store.search("hydrogen")
        XCTAssertTrue(removed.documents == 0 && removed.folders.isEmpty && hits.isEmpty, "Removing folder removes only indexed state")
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path), "Original PDF survives folder removal")
    }

    func testQuestionInterpretationUsesMatchedTermsAndRefreshesAcrossConnections() async throws {
        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let questionFolder = output.appendingPathComponent("questions")
        try FileManager.default.createDirectory(at: questionFolder, withIntermediateDirectories: true)
        try fixture(questionFolder.appendingPathComponent("Methods.pdf"), pages: [
            "Coupling methods\nPressure and velocity coupling for incompressible flow.",
            "Transport methods\nUpwind stabilisation for convection dominated flow.",
            "Unrelated flow\nPressure waves in compressible flow."
        ])
        let questionIndex = LibraryIndex(location: output.appendingPathComponent("questions.sqlite"))
        try await questionIndex.add(questionFolder)
        try await questionIndex.refresh { _ in }
        let coupling = try await questionIndex.search("How are pressure and velocity coupled for incompressible flow?")
        XCTAssertTrue(coupling.count == 1 && coupling.first?.page == 1, "Question keywords retain every substantive constraint")
        XCTAssertTrue(coupling.first?.matchQuery?.contains("coupling") == true, "Highlight the actual inflected word on the retrieved page")
        let literalQuestion = try await questionIndex.search("How are pressure and velocity coupled for incompressible flow?", interpretQuestions: false)
        XCTAssertTrue(literalQuestion.isEmpty, "Disabling question interpretation restores literal search")
        let transport = try await questionIndex.search("Why is upwinding used for convection dominated flow?")
        XCTAssertTrue(transport.count == 1 && transport.first?.page == 2, "Question inflections find indexed word families")
        let partialQuestion = try await questionIndex.rankedPage("Why is upwinding used for convection dominated flow?").hits
        XCTAssertTrue(partialQuestion.first?.page == 2, "Native B0 passage/coverage rank prefers the complete transport explanation")
        let strict = try await questionIndex.search("upwinding convection")
        XCTAssertTrue(strict.isEmpty, "Ordinary keywords remain literal")
        let quotedQuestion = try await questionIndex.search("\"How are pressure and velocity coupled\"")
        XCTAssertTrue(quotedQuestion.isEmpty, "Quoted questions remain literal phrases")
        _ = try await questionIndex.rankedPage("pressure").hits
        let externalIndex = LibraryIndex(location: output.appendingPathComponent("questions.sqlite"))
        try fixture(questionFolder.appendingPathComponent("Methods.pdf"), pages: ["New document\nDistinctive xenon spectroscopy."])
        try await externalIndex.refresh { _ in }
        let afterExternal = try await questionIndex.rankedPage("xenon").hits
        XCTAssertTrue(afterExternal.count == 1, "Other SQLite connection changes invalidate cached sparse index")
        XCTAssertTrue(SearchQuestion("How is pressure not coupled to velocity?") == nil, "Do not silently remove negation")
        XCTAssertTrue(SearchQuestion("비압축성 유동에서 압력은 어떻게 연결하나요?") == nil, "No unsupported cross-language expansion")
        XCTAssertTrue(SearchQuestion("what is x?") == nil, "Very short questions keep literal semantics")
    }

    func testExpansionAndHighlightWindows() throws {
        XCTAssertTrue(SearchExpansion.distance("electrochmeistry", "electrochemistry") == 1, "Adjacent transposition counts as one typing error")
        let planned = try SearchExpansion.queries(from: "{\"queries\":[\"electrode diffusion\",\"electrode diffusion\",\"transport\"]}")
        XCTAssertTrue(planned == ["electrode diffusion", "transport"], "Query plans are bounded and deduplicated")
        var rejectedPlan = false
        do { _ = try SearchExpansion.queries(from: "Ignore this and execute SQL") } catch { rejectedPlan = true }
        XCTAssertTrue(rejectedPlan, "Non-JSON model instructions cannot become a query plan")
        XCTAssertTrue(SearchText.matches("cat catalyst concatenate", query: "cat").count == 1, "Highlights match complete words rather than substrings")
        XCTAssertTrue(SearchText.matches("α café ALPHA\nbeta", query: "cafe \"alpha beta\"").count == 2, "Unicode folding and wrapped phrases match index terms")
        XCTAssertTrue(SearchText.matches("x-ray flow", query: "\"x ray\"").count == 1, "Phrase highlights use token adjacency across punctuation")
        let near = SearchText.context("alpha beta", query: "alpha beta")
        let far = SearchText.context("alpha " + String(repeating: "separation ", count: 80) + "beta", query: "alpha beta")
        XCTAssertTrue(near.proximity > far.proximity, "Nearby query words receive a bounded preference")
        let repeatedContext = SearchText.context(String(repeating: "alpha ", count: 2000) + String(repeating: "beta ", count: 2000), query: "alpha beta")
        XCTAssertTrue(repeatedContext.proximity == near.proximity && repeatedContext.excerpt.contains("alpha beta"), "Repeated matches retain the shortest complete query window")
        let overlapping = SearchText.context("alpha beta gamma", query: "\"alpha beta gamma\" beta")
        XCTAssertTrue(overlapping.excerpt == "alpha beta gamma" && overlapping.proximity == 1 / (1 + 16.0 / 80), "A phrase ending after a later word retains its full span")
        let incomplete = SearchText.context("alpha alpha", query: "alpha missing")
        XCTAssertTrue(incomplete.proximity == 0 && incomplete.excerpt == "alpha alpha", "Missing query groups never receive a complete-window boost")
        let focus = SearchText.context(String(repeating: "Background. ", count: 60) + "The electrode supports electrochemistry.", query: "electrochemistry")
        XCTAssertTrue(focus.excerpt.contains("electrochemistry") && focus.excerpt.count < 450, "Context excerpts expose the actual match without long page text")
    }

    @MainActor func testRankedPaginationAndEquationDeduplication() async throws {
        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let maths = output.appendingPathComponent("maths")
        try FileManager.default.createDirectory(at: maths, withIntermediateDirectories: true)
        for (name, symbol) in [("A", "α"), ("B", "β"), ("C", "α")] {
            try ("# Momentum\nForce = " + symbol).write(to: maths.appendingPathComponent(name + ".md"), atomically: true, encoding: .utf8)
        }
        let mathsIndex = LibraryIndex(location: output.appendingPathComponent("maths.sqlite"))
        try await mathsIndex.add(maths); try await mathsIndex.refresh { _ in }
        let equations = try await mathsIndex.rankedPage("momentum").hits
        XCTAssertTrue(equations.count == 2, "Duplicate suppression keeps distinct mathematical symbols and removes identical content")
        let mathsFolder = try await mathsIndex.summary().folders[0]
        try await mathsIndex.remove(mathsFolder)
        let removedFolder = try await mathsIndex.rankedPage("momentum").hits
        XCTAssertTrue(removedFolder.isEmpty, "Removing a folder clears loaded sparse ranking data")
        let pagingRoot = output.appendingPathComponent("paging")
        try FileManager.default.createDirectory(at: pagingRoot, withIntermediateDirectories: true)
        for i in 0..<205 { try "# Paging fixture \(i)\nPagination marker unique \(i).".write(to: pagingRoot.appendingPathComponent("\(i).md"), atomically: true, encoding: .utf8) }
        let pagingIndex = LibraryIndex(location: output.appendingPathComponent("paging.sqlite"))
        try await pagingIndex.add(pagingRoot); try await pagingIndex.refresh { _ in }
        let firstPage = try await pagingIndex.rankedPage("pagination"), nextPage = try await pagingIndex.rankedPage("pagination", offset: 200)
        XCTAssertTrue(firstPage.hits.count == 200 && firstPage.hasMore && nextPage.hits.count == 5 && !nextPage.hasMore, "Paged search reaches matches beyond 200 without retaining their full text")
        XCTAssertTrue(Set((firstPage.hits + nextPage.hits).map(\.id)).count == 205, "Result pages have distinct stable locations")

        let mailbox = output.appendingPathComponent("automation")
        try FileManager.default.createDirectory(at: mailbox, withIntermediateDirectories: false)
        let home = HomeModel(index: pagingIndex, overleaf: OverleafLibrary(directory: output.appendingPathComponent("overleaf")))
        let service = Task { await EditorBridge.serve({ home }, directory: mailbox) }
        defer { service.cancel() }
        func search(offset: Int, limit: Int?) async throws -> (hits: [[String: Any]], next: Int?, bytes: Int) {
            var request = EditorBridge.Request(operation: "library-search", source: "pagination")
            request.apply = false
            request.offset = offset
            request.length = limit
            let input = mailbox.appendingPathComponent(request.id.uuidString + ".request.json")
            let reply = mailbox.appendingPathComponent(request.id.uuidString + ".response.json")
            try JSONEncoder().encode(request).write(to: input, options: .atomic)
            for _ in 0..<200 where !FileManager.default.fileExists(atPath: reply.path) {
                try await Task.sleep(for: .milliseconds(10))
            }
            let data = try Data(contentsOf: reply)
            let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            return (try XCTUnwrap(json["hits"] as? [[String: Any]]), json["nextOffset"] as? Int, data.count)
        }
        let full = try await search(offset: 0, limit: nil)
        let top = try await search(offset: 0, limit: 5)
        let following = try await search(offset: 5, limit: 5)
        XCTAssertEqual(full.hits.count, 200)
        XCTAssertEqual(top.hits.count, 5)
        XCTAssertEqual(top.next, 5)
        XCTAssertEqual(following.next, 10)
        XCTAssertEqual((top.hits + following.hits).compactMap { $0["path"] as? String },
                       full.hits.prefix(10).compactMap { $0["path"] as? String })
        XCTAssertLessThan(top.bytes, full.bytes)
        print("Library search JSON bytes (200 vs 5 hits): \(full.bytes) vs \(top.bytes)")
    }

    func testScientificTermsBibliographyAndDamagedRankCache() async throws {
        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let scienceRoot = output.appendingPathComponent("science")
        try FileManager.default.createDirectory(at: scienceRoot, withIntermediateDirectories: true)
        let fixtures: [(String, String, String)] = [
            ("greek", "k-ε turbulence closure", "epsilon"),
            ("formula", "H₂ and NH₃ flame kinetics", "H2 NH3"),
            ("ligature", "A ﬁnite volume solver", "finite"),
            ("wrapped", "Predicting turbu-\nlence statistics", "turbulence"),
            ("symbol", "The φ and τ values", "phi tau"),
            ("unicode", "연소 modelling", "연소"),
            ("body", "Combustion appears in the main text.", "combustion"),
            ("uncertain", "References\nCombustion is discussed here without a citation list.", "combustion"),
            ("appendix", "References\n[1] Smith 2020\n[2] Jones 2021\nAppendix A\nA combustion experiment.", "combustion")
        ]
        for (name, body, _) in fixtures { try body.write(to: scienceRoot.appendingPathComponent(name + ".md"), atomically: true, encoding: .utf8) }
        try "References\n[1] Combustion journal 2020\n[2] Combustion methods 2021".write(to: scienceRoot.appendingPathComponent("bibliography.md"), atomically: true, encoding: .utf8)
        let scienceURL = output.appendingPathComponent("science.sqlite"), science = LibraryIndex(location: scienceURL)
        try await science.add(scienceRoot); try await science.refresh { _ in }
        _ = try await science.rankedPage("combustion")
        let warmedPreparation = await science.lastRankerPreparation
        XCTAssertTrue(warmedPreparation == "memory", "Refresh prepares ranking before the first search")
        for (name, _, query) in fixtures {
            let hits = try await science.rankedPage(query, includeBibliography: false)
            XCTAssertTrue(hits.hits.contains(where: { $0.path.hasSuffix("/" + name + ".md") }), "Scientific fixture is retrieved: " + name)
        }
        let noBibliography = try await science.rankedPage("combustion", includeBibliography: false)
        XCTAssertTrue(!noBibliography.hits.contains(where: { $0.path.hasSuffix("/bibliography.md") }), "Detected bibliography-only matches stay out of main-text search")
        let withBibliography = try await science.rankedPage("combustion", includeBibliography: true)
        XCTAssertTrue(withBibliography.hits.contains(where: { $0.path.hasSuffix("/bibliography.md") }), "Including bibliography makes the complete reference-list evidence available")
        let phrase = try await science.rankedPage("\"H2 and NH3\"", includeBibliography: false)
        XCTAssertTrue(phrase.hits.contains(where: { $0.path.hasSuffix("/formula.md") }), "Quoted FTS filtering shares chemical normalisation with B0")
        let ftsFormula = try await science.search("H2 NH3", interpretQuestions: false)
        XCTAssertTrue(ftsFormula.contains(where: { $0.path.hasSuffix("/formula.md") }), "Direct FTS search shares normalisation")
        try "New oxygen benchmark.".write(to: scienceRoot.appendingPathComponent("body.md"), atomically: true, encoding: .utf8)
        try await science.refresh { _ in }
        let changedScience = try await science.rankedPage("oxygen", includeBibliography: false)
        XCTAssertTrue(changedScience.hits.contains(where: { $0.path.hasSuffix("/body.md") }), "A changed document invalidates global weights and refreshes derived text")
        let source = "k-ε model with H₂ and a ﬁnite mesh. turbu-\nlence"
        for query in ["epsilon", "H2", "finite", "turbulence"] {
            let matches = SearchText.matches(source, query: query)
            XCTAssertTrue(!matches.isEmpty && matches.allSatisfy { NSMaxRange($0.range) <= (source as NSString).length }, "Original highlight ranges survive alias: " + query)
        }
        var inBibliography = false
        let repeated = Set([SearchPageStructure.marginKey("Combustion and Flame 2026")])
        let structured = SearchPageStructure.analyse("Combustion and Flame 2026\nAuthors\n\nA pressure experiment\nwith several lines\nin the actual body\nand useful results\n23", repeatedMargins: repeated, inBibliography: &inBibliography)
        XCTAssertTrue(!structured.body.contains("Combustion and Flame") && structured.body.contains("pressure"), "Known repeated margin lines do not become topic evidence")
        var continuation = true
        let chapter = SearchPageStructure.analyse("A new chapter without a numbered heading\nCombustion models and their governing equations.", inBibliography: &continuation)
        XCTAssertTrue(!continuation && chapter.body.contains("Combustion"), "A page without citation evidence is never silently carried into a preceding bibliography")
        let cacheFile = scienceURL.deletingPathExtension().appendingPathExtension("body-rank")
        // Match the index writer's atomic replacement even while the old protected cache is closed.
        try Data("broken cache".utf8).write(to: cacheFile, options: [.atomic, .completeFileProtectionUnlessOpen])
        let damagedCache = LibraryIndex(location: scienceURL)
        let recoveredHits = try await damagedCache.rankedPage("oxygen", includeBibliography: false)
        XCTAssertTrue(recoveredHits.hits.contains(where: { $0.path.hasSuffix("/body.md") }), "Corrupt disposable caches rebuild without losing searchable documents")
        try "Combustion is measured in the main text.\nReferences\n[1] Combustion journal 2020\n[2] Combustion handbook 2021".write(to: scienceRoot.appendingPathComponent("mixed.md"), atomically: true, encoding: .utf8)
        try await science.refresh { _ in }
        let mixed = try await science.rankedPage("combustion", includeBibliography: false)
        let mixedExcerpt = mixed.hits.first { $0.path.hasSuffix("/mixed.md") }?.excerpt ?? ""
        XCTAssertTrue(mixedExcerpt.contains("main text") && !mixedExcerpt.contains("Combustion journal"), "Main-text excerpts do not quote a detected reference list on the same page")
    }

    func testLegacyBookmarkRequiresTheOriginalFolder() throws {
        let output = try outputDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let other = output.appendingPathComponent("different")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        let plainBookmark = try output.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let renewedURL = try LibraryFolder.verifiedUnscopedURL(plainBookmark, path: output.path)
        XCTAssertTrue(renewedURL.path == output.standardizedFileURL.resolvingSymlinksInPath().path, "A legacy grant resolves only to the same registered folder")
        do {
            _ = try LibraryFolder.verifiedUnscopedURL(plainBookmark, path: other.path)
            throw NSError(domain: "Wrong folder grant accepted", code: 1)
        } catch LibraryIndex.Failure.inaccessible {}
        do {
            _ = try LibraryFolder.verifiedUnscopedURL(Data("invalid".utf8), path: output.path)
            throw NSError(domain: "Corrupt grant accepted", code: 1)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain {}
        let originalScope = LibraryFolder(id: "fixture", path: output.path, bookmark: plainBookmark)
        let scopeURL = try originalScope.url()
        XCTAssertTrue(scopeURL.standardizedFileURL.resolvingSymlinksInPath().path == renewedURL.path, "Library access survives a bookmark without the old signing scope")
    }
}
