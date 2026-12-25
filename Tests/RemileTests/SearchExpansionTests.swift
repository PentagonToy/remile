import XCTest
@testable import Remile

final class SearchExpansionTests: XCTestCase {
    func testSparseQueryDoesNotCarryPositionsBetweenPages() throws {
        let ranker = SparseSearchRanker()
        for (i, body) in ["velocity", "velocity pressure", "velocity", "temperature", "velocity pressure"].enumerated() {
            ranker.append(rowID: Int64(i), heading: "", body: body)
        }
        try ranker.finish()
        let query = "velocity pressure temperature"
        let scores = try ranker.baseScores(query, allowed: nil)
        XCTAssertEqual(scores[0], scores[2])
        XCTAssertEqual(scores[1], scores[4])
        XCTAssertGreaterThan(scores[1], scores[0])
        let results = try ranker.search(query, allowed: [0, 2, 4])
        XCTAssertEqual(results.map(\.rowID), [4, 0, 2])
        XCTAssertTrue(try ranker.search("missing").isEmpty)
    }

    func testClaimPlanKeepsAliasesTogether() throws {
        let plan = try SearchExpansion.decode(#"{"intent":"principle","queries":["method target","Method target"],"concepts":[["method","alternative"],["target"]]}"#)
        XCTAssertEqual(plan.intent, "principle")
        XCTAssertEqual(plan.queries, ["method target"])
        XCTAssertEqual(plan.concepts, [["method","alternative"],["target"]])
        XCTAssertThrowsError(try SearchExpansion.decode(#"{"queries":[],"concepts":[["a","b","c","d","e"]]}"#))
    }

    func testParaphraseSurvivesLiteralCutoffAndCloselyRelatedTermsRankFirst() throws {
        let search = SearchEvidence.Retrieval(words: ["noise", "reduction"], queries: ["noise reduction"],
                                              concepts: [["noise", "sound"], ["reduction", "attenuation"]])
        let positions = ["sound", "attenuation"].enumerated().map { ($0.offset, SearchLexicon.stem($0.element)) }
        XCTAssertTrue(search.bestWindow(positions).complete)
        let scattered = "Noise " + String(repeating: "sample ", count: 30) + "reduction"
        XCTAssertGreaterThan(search.proximity("Noise reduction"), search.proximity(scattered))
        let hits = [scattered, "Noise reduction"].enumerated().map {
            LibraryHit(path: "paper.pdf", folderID: "", page: $0.offset + 1, excerpt: $0.element, score: -1)
        }
        XCTAssertEqual(try search.rerank(hits).map(\.page), [2, 1])
    }

    func testPrinciplesAndApplicationsPrioritiseDifferentSources() {
        func hit(_ name: String, _ page: Int, _ basis: SearchEvidence.Basis) -> LibraryHit {
            LibraryHit(path: name, folderID: "", page: page, excerpt: "", score: 0, evidence: .direct,
                       assessment: .init(basis: basis, reason: "", title: nil, publication: nil))
        }
        let hits = [hit("study.pdf", 1, .original), hit("study.pdf", 2, .original), hit("book.pdf", 1, .explanation)]
        XCTAssertEqual(SearchEvidence.ordered(hits, principle: true).first?.path, "book.pdf")
        XCTAssertEqual(SearchEvidence.ordered(hits, principle: false).map(\.path), ["study.pdf", "book.pdf", "study.pdf"])
    }

    func testPrinciplesPreferBooksAndReviewsOnlyWithinDirectEvidence() {
        let front = ["ISBN 978-0-521-59125-6 Hardback\nISBN 978-0-521-59886-6 Paperback"]
        XCTAssertEqual(ReferenceBookLookup.frontISBNs(in: front).count, 2)
        XCTAssertNil(ReferenceBookLookup.isbn(in: front))
        func hit(_ name: String, _ verdict: SearchEvidence.Verdict, _ fields: [String: String]) -> LibraryHit {
            LibraryHit(path: name, folderID: "", page: 1, excerpt: name, score: -1, evidence: verdict,
                       assessment: .init(basis: .explanation, reason: "", title: nil, publication: nil,
                                         overview: SearchEvidence.isOverview(fields)))
        }
        let hits = [hit("ordinary", .direct, [:]), hit("context", .background, ["isbn":"9780521591256"]),
                    hit("review", .direct, ["title":"A review of thermal transport"]),
                    hit("book", .direct, ["isbn":"9780521591256"])]
        XCTAssertEqual(SearchEvidence.ordered(hits, principle: true).map(\.path), ["review","book","ordinary","context"])
        XCTAssertEqual(SearchEvidence.ordered(hits, principle: false).first?.path, "ordinary")
    }

    func testRepeatedQuoteAndDOICannotOccupyTopRanks() {
        let quote = "The CNN is then integrated into an analytical reaction rate closure relying on a single-step chemical source term formulation and a presumed beta PDF (probability density function) approach."
        func hit(_ name: String, _ text: String, _ doi: String? = nil) -> LibraryHit {
            LibraryHit(path: name, folderID: "", page: 1, excerpt: text, score: -1, evidence: .direct,
                       assessment: .init(basis: .original, reason: "", title: nil, publication: nil, doi: doi))
        }
        let hits = [hit("short.pdf", quote, "10.0000/example"), hit("full.pdf", quote),
                    hit("export.pdf", "Another finding", "10.0000/example"), hit("other.pdf", "Independent study")]
        let ordered = SearchEvidence.ordered(hits, principle: false)
        XCTAssertEqual(ordered.map(\.path), ["short.pdf", "other.pdf", "full.pdf", "export.pdf"])
    }

    func testRelatedTermsMustOccurTogether() {
        let retrieval = SearchEvidence.Retrieval(words: ["heat","pressure"], queries: ["heat pressure"], concepts: [["heating","heat"],["pressure"]])
        XCTAssertGreaterThan(retrieval.bestWindow([(10,"heat"),(14,"pressure")].map { ($0.0, SearchLexicon.stem($0.1)) }).score, 0)
        XCTAssertEqual(retrieval.bestWindow([(10,"heat"),(400,"pressure")].map { ($0.0, SearchLexicon.stem($0.1)) }).score, 0)
    }
}
