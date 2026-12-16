import CoreText
import AppKit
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
        let vocabulary = try await store.explorationVocabulary()
        XCTAssertTrue(vocabulary.contains("electrochemistry") && vocabulary.count <= 160, "AI search receives bounded vocabulary from the actual index")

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
        XCTAssertTrue(SearchExpansion.groundedQuery("electrode inhibition mechanism", vocabulary: ["electrode", "diffusion"]) == "electrode", "Expanded searches can drop absent qualifiers using actual library vocabulary")
        XCTAssertTrue(SearchExpansion.groundedQuery("imaginary mechanism", vocabulary: ["diffusion"]) == nil, "Grounding never introduces an unrelated vocabulary term")
        let literal = LibraryHit(path: "/A.pdf", folderID: "fixture", page: 1, excerpt: "electrode", score: -0.1)
        let additional = LibraryHit(path: "/B.md", folderID: "fixture", page: 2, excerpt: "diffusion", score: -999)
        let merged = SearchExpansion.merge([("electrode", [literal]), ("diffusion", [additional, literal])])
        XCTAssertTrue(merged.count == 2 && merged.first?.id == literal.id, "Rank fusion combines repeated evidence without comparing unrelated BM25 magnitudes")
        XCTAssertTrue(merged.first?.matchQuery == "electrode" && merged.last?.matchQuery == "diffusion", "Expanded hits retain the real matched terms for highlights")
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

    func testRankedPaginationAndEquationDeduplication() async throws {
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
        try Data("broken cache".utf8).write(to: cacheFile)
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
