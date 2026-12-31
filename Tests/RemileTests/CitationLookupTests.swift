import XCTest
@testable import Remile

final class CitationLookupTests: XCTestCase {
    func testFilteredSelectionsPreserveHiddenReferencesAndExcludeUnavailableRows() {
        let new = ReferenceRecord(fields: ["title": "Flow", "author": "Muñoz", "year": "2021", "doi": "10.1234/a"])
        let cited = ReferenceRecord(fields: ["title": "Flames", "doi": "10.1234/b"])
        let local = ReferenceRecord(fields: ["title": "Flow", "doi": "10.1234/c"])
        let book = ReferenceRecord(fields: ["title": "Printed book"])
        func results(_ query: String, missing: Bool = false) -> SurfReferenceResults {
            SurfReferenceResults([new, cited, local, book], holdings: ["10.1234/b": .citation, "10.1234/c": .pdf],
                                 query: query, missingOnly: missing)
        }
        XCTAssertEqual(results("", missing: true).visible.map(\.id), [new.id, cited.id])
        XCTAssertEqual(results("FLOW").visible.map(\.id), [new.id, local.id])
        XCTAssertEqual(results("10.1234/B").eligible, [cited.id])
        let filtered = results("2021 munoz")
        var selection: Set<UUID> = [cited.id]
        filtered.toggleVisible(in: &selection)
        XCTAssertEqual(selection, [new.id, cited.id])
        filtered.toggleVisible(in: &selection)
        XCTAssertEqual(selection, [cited.id])
        XCTAssertTrue(results("book").eligible.isEmpty)
    }

    func testReferencesExcludeParentCollapseDOIsAndRetainUnidentifiedSources() throws {
        let data = Data(#"{"message":{"DOI":"10.1234/AB","reference":[{"DOI":"10.1234/ab"},{"DOI":"10.1234/C","article-title":"Example"},{"DOI":"https://doi.org/10.1234/c"},{"unstructured":"Printed book"}]}}"#.utf8)
        let papers = try ReferenceCitationLookup.parseReferences(data, doi: "10.1234/ab")
        XCTAssertEqual(papers.map(\.title), ["Example", "Printed book"])
        XCTAssertNil(papers.last?.fields["doi"])
        XCTAssertThrowsError(try ReferenceCitationLookup.parseReferences(data, doi: "10.1234/other"))
        XCTAssertNil(ReferenceCitationLookup.validDOI("10.1234/a|b"))
    }

    func testReviewDistinguishesMissingEvidenceAndRetractionsDespiteMatchingDOI() throws {
        let source = ReferenceRecord(key: "key", fields: ["doi": "10.1234/a", "title": "Title", "author": "Jones, A.", "year": "2003"])
        let data = Data(#"{"doi":"https://doi.org/10.1234/A","title":"Title","publication_year":2003,"authorships":[{"author":{"display_name":"A. Jones"}}],"is_retracted":false}"#.utf8)
        let ok = try JSONDecoder().decode(ReferenceCitationLookup.Work.self, from: data)
        XCTAssertFalse(TeXCitationCheck.report(source, work: ok).warning)
        XCTAssertTrue(TeXCitationCheck.report(source, work: nil).warning)
        let bad = ReferenceCitationLookup.Work(doi: ok.doi, title: "Different", publication_year: 2005, authorships: nil, is_retracted: true)
        let finding = TeXCitationCheck.report(source, work: bad)
        XCTAssertTrue(finding.warning)
        XCTAssertTrue(finding.summary.contains("retracted"))
        XCTAssertTrue(finding.evidence.contains("Different"))
    }

    func testPublicReferences() async throws {
        guard let doi = ProcessInfo.processInfo.environment["REMILE_REFERENCE_DOI"] else { throw XCTSkip("Opt-in public lookup") }
        var rows: [ReferenceRecord] = []
        for try await results in ReferenceCitationLookup.references(doi) { rows = results }
        let identified = rows.filter { $0.fields["doi"] != nil }
        XCTAssertFalse(identified.isEmpty)
        let reports = try await TeXCitationCheck.check(Array(identified.prefix(5)))
        let answers = reports.filter { !$0.summary.contains("Could not verify") }.count
        print("References \(rows.count), with DOI \(identified.count), OpenAlex responses \(answers)/\(reports.count)")
        XCTAssertGreaterThan(answers, 0)
    }
}
