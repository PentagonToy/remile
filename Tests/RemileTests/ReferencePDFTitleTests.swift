import AppKit
import Combine
import CoreText
import PDFKit
import SwiftUI
import XCTest
@testable import Remile

final class ReferencePDFTitleTests: XCTestCase {
    private let productionTitle = "ef0c03685 1..66"
    private let articleTitle = "A synthetic study of reacting flows"

    func testOpenAlexUsesOnlyAnExactArticleAfterFreeSourcesFail() async throws {
        let json = Data(#"{"id":"https://openalex.org/W123","doi":"https://doi.org/10.1000/article","type":"article","has_content":{"pdf":true},"open_access":{"is_oa":true,"oa_url":"https://repo.example.org/open.pdf"}}"#.utf8)
        let doi = "10.1000/article"
        let paper = ReferenceRecord(type: "article", fields: ["title": articleTitle, "doi": doi])
        let bytes = try XCTUnwrap(makePDF(infoTitle: articleTitle).dataRepresentation())
        let candidates = try ReferencePDFResolver.parseLocations(json, doi: doi)
        XCTAssertEqual(candidates.count, 2)
        XCTAssertTrue(try ReferencePDFResolver.parseLocations(json, doi: "10.1000/other").isEmpty)
        let ordinary = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, _ in
            XCTAssertEqual(url.host(), "repo.example.org")
            return .init(data: bytes, url: url, html: false)
        }, locations: { _, _ in candidates }, openAlexKey: { XCTFail("Unnecessary key read"); return nil })
        XCTAssertEqual(ordinary.source.host(), "repo.example.org")

        actor Visits {
            var hosts: [String] = []
            func add(_ url: URL) { hosts.append(url.host() ?? "") }
        }
        let visits = Visits()
        let found = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, _ in
            await visits.add(url)
            guard url.host() == "content.openalex.org" else {
                XCTAssertFalse(url.absoluteString.contains("dummy"))
                throw ReferenceFailure("No direct PDF")
            }
            XCTAssertEqual(url.query, "api_key=dummy")
            let redirected = URL(string: "https://storage.example.org/download?signature=temporary")!
            XCTAssertTrue(ReferencePDFDownload.allowsContentRedirect(from: url, to: redirected))
            XCTAssertFalse(ReferencePDFDownload.allowsContentRedirect(from: url, to: URL(string: "https://example.org/?echo=dummy")!))
            return .init(data: bytes, url: redirected, html: false)
        }, locations: { _, _ in candidates }, fallbackLocations: { _, _ in [] }, useArchiveFallback: true,
           openAlexKey: { "dummy" })
        let hosts = await visits.hosts
        XCTAssertEqual(hosts, ["repo.example.org", "doi.org", "scholar.archive.org", "content.openalex.org"])
        XCTAssertEqual(found.source.absoluteString, "https://content.openalex.org/works/W123.pdf")
    }

    func testOpenAlexFailurePreservesBrowserRouteAndNeverReturnsItsErrorURL() async throws {
        let paper = ReferenceRecord(type: "article", fields: ["title": articleTitle, "doi": "10.1000/article"])
        let content = URL(string: "https://content.openalex.org/works/W123.pdf")!
        for key in [nil, "dummy"] as [String?] {
            do {
                _ = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, _ in
                    if url.host() == "doi.org" { throw ReferencePDFTransfer.BrowserRequired() }
                    XCTAssertNotNil(key)
                    throw ReferenceFailure(url.absoluteString)
                }, locations: { _, _ in [.init(url: content, isOpenAlexContent: true)] },
                   preserveTransientFailure: true, openAlexKey: { key })
                XCTFail("Expected a browser action")
            } catch let action as ReferencePDFResolver.BrowserPDF {
                XCTAssertEqual(action.actionURL.absoluteString, "https://doi.org/10.1000/article")
            }
        }
    }

    func testAcceptedManuscriptSkipsPublicationBannerAndDate() throws {
        let pdf = try makePDF(infoTitle: "", printedTitle: "Accepted for publication in Journal of Flows",
                              body: ["on 21/October/2020", articleTitle, "Abstract"], bodySize: 12)
        let extraction = ReferencePDFMetadata.extract(pdf, fallback: "")
        XCTAssertTrue(extraction.acceptedManuscript)
        XCTAssertEqual(extraction.fields["title"], articleTitle)
    }

    func testLocalManuscriptAndSubmissionCoverWhenProvided() throws {
        let env = ProcessInfo.processInfo.environment
        guard let manuscript = env["REMILE_MANUSCRIPT_FIXTURE"], let cover = env["REMILE_SUBMISSION_COVER_FIXTURE"] else {
            throw XCTSkip("Set both manuscript and submission cover fixtures for the same article.")
        }
        let title = "Application of machine learning for filtered density function closure in MILD combustion"
        let record = ReferenceRecord(type: "article", fields: ["title": title, "doi": "10.1016/j.combustflame.2020.10.043"])
        let pdf = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: manuscript)))
        XCTAssertTrue(ReferencePDFMetadata.extract(pdf, fallback: "").acceptedManuscript)
        XCTAssertTrue(try ReferencePDFResolver.validate(Data(contentsOf: URL(fileURLWithPath: manuscript)), for: record))
        XCTAssertFalse(try ReferencePDFResolver.validate(Data(contentsOf: URL(fileURLWithPath: cover)), for: record))
    }

    func testSurfRetriesOneUnthrottledPublicPDF503() async throws {
        let pdf = try makePDF(infoTitle: articleTitle, printedTitle: articleTitle)
        let bytes = try XCTUnwrap(pdf.dataRepresentation())
        let source = try XCTUnwrap(URL(string: "https://repository.example.org/open.pdf"))
        let paper = ReferenceRecord(type: "article", fields: ["title": articleTitle, "doi": "10.1000/article"])
        actor Attempts {
            var count = 0
            func next() -> Int { count += 1; return count }
        }
        let attempts = Attempts()
        let found = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, _ in
            XCTAssertEqual(url, source)
            if await attempts.next() == 1 {
                throw ReferencePDFTransfer.Busy(host: "repository.example.org", statusCode: 503)
            }
            return .init(data: bytes, url: url, html: false)
        }, locations: { _, _ in [.init(url: source, isPublicPDF: true)] }, fallbackLocations: { _, _ in [] })
        XCTAssertEqual(found.source, source)
        let count = await attempts.count
        XCTAssertEqual(count, 2)
        XCTAssertFalse(ReferencePDFTransfer.Busy(host: "repository.example.org", statusCode: 429).allowsQuickRetry)
        XCTAssertFalse(ReferencePDFTransfer.Busy(host: "repository.example.org", statusCode: 503, hasRetryAfter: true).allowsQuickRetry)
    }

    func testSurfChecksOneIndependentPDFDuringPublisherRetry() async throws {
        let bytes = try XCTUnwrap(makePDF(infoTitle: articleTitle).dataRepresentation())
        let publisher = URL(string: "https://publisher.example.org/article.pdf")!
        let alternate = URL(string: "https://repository.example.org/open.pdf")!
        let paper = ReferenceRecord(type: "article", fields: ["title": articleTitle, "doi": "10.1000/retry"])
        actor Visits {
            var urls: [URL] = []
            func visit(_ url: URL) { urls.append(url) }
        }
        let visits = Visits()
        let found = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, _ in
            await visits.visit(url)
            if url == publisher { throw ReferencePDFTransfer.Busy(host: "publisher.example.org", statusCode: 503) }
            return .init(data: bytes, url: url, html: false)
        }, locations: { _, _ in
            [.init(url: publisher, version: "Published version", isPublicPDF: true), .init(url: alternate, isPublicPDF: true)]
        }, fallbackLocations: { _, _ in [] })
        XCTAssertEqual(found.source, alternate)
        let order = await visits.urls
        XCTAssertEqual(order, [publisher, alternate, publisher])
    }

    func testSurfArchiveFallbackFindsMatchingPDFAfterPublisher() async throws {
        let pdf = try makePDF(infoTitle: articleTitle, printedTitle: articleTitle)
        let bytes = try XCTUnwrap(pdf.dataRepresentation())
        let doi = "10.1000/article"
        let paper = ReferenceRecord(type: "article", fields: ["title": articleTitle, "doi": doi])
        let capture = try XCTUnwrap(URL(string: "https://web.archive.org/web/20200325083744/https://repository.example.org/paper.pdf"))
        let found = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, _ in
            if url.host() == "doi.org" { throw ReferenceFailure("No publisher PDF") }
            XCTAssertEqual(url.host(), "scholar.archive.org")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first { $0.name == "id_value" }?.value, doi)
            let raw = ReferencePDFDownload.archiveReplayURL(from: url, to: capture)
            XCTAssertTrue(raw.absoluteString.contains("/20200325083744id_/"))
            return .init(data: bytes, url: raw, html: false)
        }, locations: { _, _ in [] }, fallbackLocations: { _, _ in [] }, useArchiveFallback: true)
        XCTAssertEqual(found.source.host(), "web.archive.org")
        XCTAssertEqual(found.version, "Archived copy")
    }

    func testSubmissionCoverIsNotAnArticlePDF() throws {
        let record = ReferenceRecord(fields: ["title": articleTitle])
        let cover = try makePDF(infoTitle: articleTitle, printedTitle: articleTitle,
                                body: ["--Manuscript Draft--", "Manuscript Number: TEST-123", "First Author: Jane Doe"])
        XCTAssertFalse(try ReferencePDFResolver.validate(XCTUnwrap(cover.dataRepresentation()), for: record))

        let paper = try makePDF(infoTitle: articleTitle, printedTitle: articleTitle,
                                body: ["Abstract", "A brief study of reacting flows.", "Corresponding author: Jane Doe"])
        XCTAssertTrue(try ReferencePDFResolver.validate(XCTUnwrap(paper.dataRepresentation()), for: record))
    }

    @MainActor func testManualImportWinsOverAnInFlightPDFSearch() async throws {
        let suite = "SurfManualDuringCheck." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("paper.pdf")
        try XCTUnwrap(makePDF(infoTitle: articleTitle, printedTitle: articleTitle).dataRepresentation()).write(to: file)
        let waiting = AsyncStream<Void>.makeStream()
        defer { waiting.continuation.finish() }
        let tray = SurfDownloadTray(defaults: defaults) { _ in
            for await _ in waiting.stream {}
            return .init(data: Data([1]), source: URL(string: "https://example.org/late.pdf")!, version: "Late PDF")
        }
        let paper = ReferenceRecord(fields: ["title": articleTitle])
        let id = tray.add(paper)
        defer { tray.remove(id) }
        tray.checkQueued()
        let deadline = Date().addingTimeInterval(6)
        while !tray.isCheckingPublicPDF(id) && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tray.isCheckingPublicPDF(id))
        var updates = 0
        let observation = tray.objectWillChange.sink { updates += 1 }
        tray.importPDF(file, for: try XCTUnwrap(tray.item(for: paper)))
        XCTAssertGreaterThan(updates, 0)
        withExtendedLifetime(observation) {}
        while tray.item(for: paper)?.isReady != true && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(tray.item(for: paper)?.isReady, true)
        waiting.continuation.finish()
        while tray.checking && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(tray.checking)
        XCTAssertEqual(tray.item(for: paper)?.isReady, true)
    }

    func testBookEvidenceReadsFrontMatterAndDoesNotGuessDamagedISBN() throws {
        let title = "Theoretical and Numerical Combustion"
        let pdf = try makePDF(infoTitle: title, body: ["Theoretical and", "Numerical Combustion",
            "Second Edition", "Thierry Poinsot", "Denis Veynante", "[SBN: 1-9302 [7- [0-2"])
        let extraction = ReferencePDFMetadata.extract(pdf, fallback: "scan")
        XCTAssertNil(extraction.fields["isbn"])
        XCTAssertEqual(extraction.fields["edition"], "2")
        XCTAssertTrue(try XCTUnwrap(extraction.book).matches(["Thierry Poinsot", "Denis Veynante"]))
        XCTAssertFalse(try XCTUnwrap(extraction.book).matches(["Another Author"]))
        XCTAssertEqual(ReferenceBookLookup.isbn(in: ["ISBN-10: 1-930217-10-2\nISBN-13: 978-1-930217-10-2"]), "9781930217102")
        XCTAssertNil(ReferenceBookLookup.isbn(in: ["ISBN: 9781930217103"]))
        XCTAssertNil(ReferenceBookLookup.isbn(in: ["ISBN: 9781930217102\nISBN: 9782746639904"]))
        XCTAssertNil(ReferenceBookLookup.isbn(in: ["Abstract\nThis is an article.", "ISBN: 9781930217102"]))
    }

    func testLateCopyrightPageRepairsFilenameBookAndKeepsCitationKey() throws {
        let pdf = try makePDF(infoTitle: "")
        for lines in [[""], ["FLUID MECHANICS", "A short introduction"], [""],
                      ["FLUID", "MECHANICS", "JANE K. DOE", "University of Example"],
                      ["Example University Press", "© Jane K. Doe 2012", "First published in print format", "2012",
                       "ISBN-13 978-0-511-24584-8", "eBook", "ISBN-10 0-521-87052-6", "hardback"]] {
            let page = try makePDF(infoTitle: "", body: lines)
            pdf.insert(try XCTUnwrap(page.page(at: 0)), at: pdf.pageCount)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("scanned-volume.pdf")
        try XCTUnwrap(pdf.dataRepresentation()).write(to: file)
        let repository = ReferenceRepository(root: root.appendingPathComponent("Library"))
        var old = try XCTUnwrap(repository.importFiles([file]).first)
        XCTAssertEqual(old.type, "book")
        XCTAssertEqual(old.title, "Fluid Mechanics")
        XCTAssertEqual(old.authors, "Jane K. Doe")
        XCTAssertEqual(old.fields["isbn"], "9780521870528")
        XCTAssertEqual(old.fields["publisher"], "Example University Press")
        XCTAssertEqual(old.year, "2012")
        old.type = "misc"
        old.fields = ["title": "scanned-volume"]
        let change = try XCTUnwrap(ReferenceCleanup.proposals([old], repository: repository).first)
        XCTAssertEqual(change.after.type, "book")
        XCTAssertEqual(change.after.title, "Fluid Mechanics")
        XCTAssertEqual(change.after.key, old.key)
        var identified = old
        identified.fields["isbn"] = "9780521870528"
        let online = try XCTUnwrap(ReferenceCleanup.onlineChange(old, local: identified, fetched: change.after))
        XCTAssertEqual(online.after.title, "Fluid Mechanics")
        XCTAssertEqual(online.after.key, old.key)
        old.fields = ["title": "Fluid mechanics", "author": "Jane K. Doe"]
        let partial = try XCTUnwrap(ReferenceCleanup.proposals([old], repository: repository).first)
        XCTAssertEqual(partial.after.type, "book")
        XCTAssertEqual(partial.after.title, "Fluid mechanics")
        XCTAssertEqual(partial.after.year, "2012")
        XCTAssertEqual(partial.after.fields["isbn"], "9780521870528")
        old.fields["title"] = "My own title"
        XCTAssertTrue(try ReferenceCleanup.proposals([old], repository: repository).isEmpty)
    }

    func testPrintIdentifierAndYearMustAgreeWithFormat() throws {
        let fields = ["title": "Heat transfer", "author": "Alex Jones"]
        let title = "HEAT TRANSFER\nALEX JONES"
        let page = "©\nExample University Press 2004\nFirst published in printed format\n2000\nISBN 0-511-01927-0 eBook\nISBN 0-521-66082-3 hardback"
        let printBook = try XCTUnwrap(ReferenceBookLookup.imprint(in: [title, page], fields: fields, keywords: ["9780521660822"]))
        XCTAssertEqual(printBook["year"], "2000")
        XCTAssertEqual(printBook["publisher"], "Example University Press")
        XCTAssertEqual(printBook["isbn"], "9780521660822")
        let digital = try XCTUnwrap(ReferenceBookLookup.imprint(in: [title, page], fields: fields, keywords: ["9780511019272"]))
        XCTAssertNil(digital["year"])
        let ambiguous = try XCTUnwrap(ReferenceBookLookup.imprint(in: [title, page + "\nISBN 9781930217102 paperback"], fields: fields, keywords: []))
        XCTAssertNil(ambiguous["isbn"])
        XCTAssertNil(ambiguous["year"])
        XCTAssertEqual(ambiguous["title"], fields["title"])
        XCTAssertNil(ReferenceBookLookup.imprint(in: [title, page], fields: fields, keywords: ["9781930217102"]))
        XCTAssertNil(ReferenceBookLookup.imprint(in: ["Abstract", title, page], fields: fields, keywords: []))
    }

    func testBookFormatsShareALineAndOnlyExactDOISuffixDisambiguates() throws {
        let page = "© Publisher 2010\nISBN 978-0-521-66082-2 ISBN 978-0-511-01927-2 (eBook)"
        let pages = ["", "", "", "Title page", page]
        XCTAssertNil(ReferenceBookLookup.isbn(in: pages))
        XCTAssertNil(ReferenceBookLookup.imprint(in: pages, fields: [:], keywords: []))
        let doi = "\nhttps://doi.org/10.1234/978-0-511-01927-2"
        let linked = try XCTUnwrap(ReferenceBookLookup.imprint(in: [page + doi], fields: [:], keywords: []))
        XCTAssertEqual(linked, ["isbn": "9780511019272"])
        XCTAssertNil(ReferenceBookLookup.imprint(in: [page + doi + "_1"], fields: [:], keywords: []))
        XCTAssertNil(ReferenceBookLookup.imprint(in: [page + doi], fields: [:], keywords: ["9780521660822"]))
        XCTAssertEqual(ReferenceBookLookup.isbn(in: ["ISBN\n978-0-511-01927-2"]), "9780511019272")
    }

    func testAuthorBeforeTitleAndMultiplePrintBindings() throws {
        let fields = ["title": "Wave mechanics", "author": "Alex Jones"]
        let page = "Copyright 2011\nFirst published 2000\nISBN 9780521591256 hardback\nISBN 9780521598866 paperback"
        let book = try XCTUnwrap(ReferenceBookLookup.imprint(in: ["Alex Jones\nWave\nMechanics", page], fields: fields, keywords: []))
        XCTAssertEqual(book["title"], fields["title"])
        XCTAssertEqual(book["year"], "2000")
        XCTAssertNil(book["isbn"])
        XCTAssertTrue(ReferencePDFMetadata.placeholderTitle("print.indd"))
        XCTAssertTrue(ReferencePDFMetadata.unreliableAuthor("u12345", title: "build.dvi"))
    }

    func testShortBookTitleNeedsCorroborationForLocalAndDownloadedPDFs() throws {
        let pdf = try makePDF(infoTitle: "Wave mechanics", infoAuthor: "Alex Jones")
        let bytes = try XCTUnwrap(pdf.dataRepresentation())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        try bytes.write(to: file)
        var record = ReferenceRecord(type: "book", fields: ["title": "Wave Mechanics"])
        XCTAssertFalse(try ReferencePDFResolver.validate(bytes, for: record))
        record.fields["author"] = "Jones, Alex"
        XCTAssertTrue(try ReferencePDFResolver.validate(bytes, for: record))
        XCTAssertEqual(try ReferencePaperLookup.localPDFs(for: record, candidates: [file]), [file])
        record.fields["author"] = "Taylor, Alex"
        XCTAssertFalse(try ReferencePDFResolver.validate(bytes, for: record))
        XCTAssertTrue(try ReferencePaperLookup.localPDFs(for: record, candidates: [file]).isEmpty)
        record.fields = ["title": "Wave mechanics", "isbn": "9780521591256"]
        XCTAssertFalse(ReferencePDFResolver.matchesPDF(["title": record.title, "isbn": "9780521598866"], for: record))
        XCTAssertTrue(ReferencePDFResolver.matchesPDF(["title": record.title, "isbn": "0-521-59125-2"], for: record))
        XCTAssertFalse(ReferencePDFResolver.matchesPDF(["title": "Chapter 1", "isbn": "0-521-59125-2"], for: record))
    }

    func testProductionMetadataDoesNotBlockBookCatalogueLookup() throws {
        let pdf = try makePDF(infoTitle: "Untitled-20", infoAuthor: "0000123", body: ["ISBN 9780521591256"])
        let fields = ReferencePDFMetadata.fields(pdf, fallback: "scan")
        XCTAssertEqual(fields["title"], "scan")
        XCTAssertNil(fields["author"])
        XCTAssertEqual(fields["isbn"], "9780521591256")
        XCTAssertTrue(ReferencePDFMetadata.placeholderTitle(#"E:\Archive\Book"#))
    }

    func testBookLookupConfirmsEditionAcrossWorkAndISBNRecords() async throws {
        let title = "Theoretical and Numerical Combustion"
        let evidence = try XCTUnwrap(ReferenceBookLookup.evidence(in: [title + "\nSecond Edition\nThierry Poinsot\nDenis Veynante"], title: title))
        let draft = ReferenceRecord(fields: ["title": title, "edition": "2"])
        let deadline = Date().addingTimeInterval(6)
        let result = try await ReferenceBookLookup.metadata(draft, evidence: evidence, deadline: deadline) { url, _ in
            let json: String
            switch url.path {
            case "/search.json":
                json = #"""
                {"docs":[
                {"title":"Theoretical and numerical combustion","key":"/works/OL1W","author_name":["Thierry Poinsot","Denis Veynante"],"author_key":["OL1A","OL2A"]},
                {"title":"Theoretical and numerical combustion","key":"/works/OL2W","author_name":["Thierry Poinsot"],"author_key":["OL1A"]}
                ]}
                """#
            case "/works/OL1W/editions.json":
                json = #"""
                {"entries":[
                {"title":"Theoretical and Numerical Combustion","edition_name":"3rd ed.","isbn_13":["9782746639904"],"authors":[{"key":"/authors/OL1A"},{"key":"/authors/OL2A"}]},
                {"title":"Theoretical and Numerical Combustion, Second Edition","edition_name":"2 edition","isbn_13":["9781930217102"],"authors":[{"key":"/authors/OL1A"},{"key":"/authors/OL2A"}]},
                {"title":"Theoretical and Numerical Combustion","edition_name":"2nd ed.","isbn_10":["1930217102"],"authors":[{"key":"/authors/OL1A"},{"key":"/authors/OL2A"}]}
                ]}
                """#
            case "/api/books":
                XCTAssertTrue(url.absoluteString.contains("9781930217102"))
                json = #"""
                {"ISBN:9781930217102":{"title":"Theoretical and numerical combustion","identifiers":{"isbn_10":["1930217102"]},
                "authors":[{"name":"Thierry Poinsot"},{"name":"Denis Veynante"}],"publishers":[{"name":"Edwards"}],"publish_date":"2005"}}
                """#
            default:
                XCTFail("Unexpected bibliographic request: \(url)")
                json = "{}"
            }
            return Data(json.utf8)
        }
        let book = try ReferenceRecognition.merged(draft, with: XCTUnwrap(result))
        XCTAssertEqual(book.type, "book")
        XCTAssertEqual(book.fields["year"], "2005")
        XCTAssertEqual(book.fields["edition"], "2")
        XCTAssertEqual(book.fields["isbn"], "9781930217102")
        XCTAssertThrowsError(try ReferenceRecognition.merged(ReferenceRecord(fields: ["title": title, "edition": "3"]), with: book))
    }

    func testBookISBNLookupFallsBackToCrossrefAndRejectsChapters() async throws {
        let draft = ReferenceRecord(fields: ["title": "Theoretical and Numerical Combustion", "isbn": "1930217102"])
        let result = try await ReferenceBookLookup.metadata(draft, evidence: nil, deadline: Date().addingTimeInterval(6)) { url, _ in
            if url.host == "openlibrary.org" { return Data("{}".utf8) }
            XCTAssertEqual(url.host, "api.crossref.org")
            return Data(#"""
            {"message":{"items":[
                {"title":["A chapter"],"type":"book-chapter","ISBN":["9781930217102"]},
                {"title":["Another book"],"type":"book","ISBN":["9782746639904"]},
                {"title":["Theoretical and Numerical Combustion"],"type":"monograph","ISBN":["9782746639904","1-930217-10-2"],
                 "isbn-type":[{"value":"9781930217102","type":"electronic"}],"published-print":{"date-parts":[[2000]]},"published-online":{"date-parts":[[2004]]}}
            ]}}
            """#.utf8)
        }
        XCTAssertEqual(result?.type, "book")
        XCTAssertEqual(result?.title, draft.title)
        XCTAssertEqual(result?.fields["isbn"], "9781930217102")
        XCTAssertEqual(result?.year, "2004")
    }

    func testExactBookISBNRecoversATitleImportedAsAnAuthorList() async throws {
        let draft = ReferenceRecord(key: "saved-key", type: "misc", fields: [
            "title": "Joel H. Ferziger Milovan Perić Robert L. Street", "isbn": "9783319996936"
        ])
        let result = try await ReferenceBookLookup.metadata(draft, evidence: nil, deadline: Date().addingTimeInterval(6)) { url, _ in
            if url.host == "openlibrary.org" { return Data("{}".utf8) }
            let filters = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "filter" })?.value?.split(separator: ",") ?? []
            XCTAssertEqual(Set(filters), ["isbn:9783319996936", "type:book", "type:monograph", "type:edited-book", "type:reference-book"])
            return Data(#"""
            {"message":{"items":[{
                "type":"book","title":["Computational Methods for Fluid Dynamics"],"DOI":"10.1007/978-3-319-99693-6",
                "ISBN":["9783319996912","9783319996936"],"isbn-type":[{"value":"9783319996936","type":"electronic"}],
                "publisher":"Springer International Publishing","issued":{"date-parts":[[2020]]},
                "author":[{"given":"Joel H.","family":"Ferziger"},{"given":"Milovan","family":"Perić"},{"given":"Robert L.","family":"Street"}]
            }]}}
            """#.utf8)
        }
        let fetched = try XCTUnwrap(result)
        let change = try XCTUnwrap(ReferenceCleanup.onlineChange(draft, local: draft, fetched: fetched, reviewExisting: true))
        XCTAssertEqual(change.after.title, "Computational Methods for Fluid Dynamics")
        XCTAssertEqual(change.after.type, "book")
        XCTAssertEqual(change.after.fields["doi"], "10.1007/978-3-319-99693-6")
        XCTAssertEqual(change.after.year, "2020")
        XCTAssertEqual(change.after.key, draft.key)

        var curated = draft
        curated.fields["title"] = "My fluid dynamics textbook"
        XCTAssertEqual(try ReferenceRecognition.merged(curated, with: fetched).title, curated.title)
    }

    func testImportedBookUsesCopyrightDOIBeforeCatalogueAndReusesVerifiedEdition() async throws {
        let doi = "10.1007/978-3-319-99693-6"
        let title = "Joel H. Ferziger Milovan Perić Robert L. Street"
        let pdf = try makePDF(infoTitle: title, body: ["Copyright Springer", "ISBN: 9783319996912 (hardback)",
                                                       "ISBN: 9783319996936 (eBook)", "https://doi.org/" + doi])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("volume.pdf")
        try XCTUnwrap(pdf.dataRepresentation()).write(to: file)
        let repository = ReferenceRepository(root: folder.appendingPathComponent("Reference"))
        let imported = try repository.importWithResult([file])
        let record = try XCTUnwrap(imported.records.first)
        let extraction = try XCTUnwrap(imported.pdfMetadata[record.id])
        XCTAssertEqual(extraction.bookDOI, doi)
        XCTAssertEqual(record.fields["isbn"], "9783319996936")
        XCTAssertNil(record.fields["doi"])
        XCTAssertNil(ReferenceBookLookup.copyrightDOI(in: [
            "Copyright Springer\nISBN: 9783319996936\nhttps://doi.org/" + doi + "_1"
        ], matching: "9783319996936"))

        let cache = ReferenceMetadataCache()
        let deadline = Date().addingTimeInterval(30)
        let result = try await ReferenceBookLookup.metadata(record, evidence: extraction.book, doiHint: extraction.bookDOI,
                                                             deadline: deadline, cache: cache) { url, _ in
            XCTAssertEqual(url, ReferencePaperLookup.crossrefDOIURL(doi))
            return Data(#"""
            {"message":{"type":"monograph","title":["Computational Methods for Fluid Dynamics"],"DOI":"10.1007/978-3-319-99693-6",
              "ISBN":["9783319996912","9783319996936"],"isbn-type":[{"value":"9783319996936","type":"electronic"}],
              "published-print":{"date-parts":[[2019]]},"issued":{"date-parts":[[2020]]},
              "author":[{"given":"Joel H.","family":"Ferziger"},{"given":"Milovan","family":"Perić"},{"given":"Robert L.","family":"Street"}]}}
            """#.utf8)
        }
        let fetched = try XCTUnwrap(result)
        XCTAssertEqual(fetched.year, "2020")
        XCTAssertEqual(try ReferenceRecognition.merged(record, with: fetched).title, "Computational Methods for Fluid Dynamics")
        let cached = try await ReferenceBookLookup.metadata(record, evidence: nil, deadline: deadline, cache: cache) { _, _ in
            XCTFail("A verified ISBN should use the cached edition")
            return Data()
        }
        XCTAssertEqual(cached, fetched)
    }

    func testOptionalAbstractHasItsOwnDeadlineAndReusesVerifiedText() async throws {
        let record = ReferenceRecord(fields: ["title": "A verified paper", "doi": "10.1234/abstract"])
        let deadline = Date().addingTimeInterval(30)
        let cache = ReferenceMetadataCache()
        let result = try await ReferencePaperLookup.fillingAbstract(record, deadline: deadline, cache: cache) { doi, budget in
            XCTAssertEqual(doi, "10.1234/abstract")
            XCTAssertLessThanOrEqual(budget.timeIntervalSinceNow, 3)
            return Data(#"{"doi":"https://doi.org/10.1234/abstract","abstract_inverted_index":{"A":[0],"short":[1],"but":[2],"complete":[3],"abstract.":[4]}}"#.utf8)
        }
        XCTAssertEqual(result.fields["abstract"], "A short but complete abstract.")
        let cached = try await ReferencePaperLookup.fillingAbstract(record, deadline: deadline, cache: cache) { _, _ in
            XCTFail("A verified abstract should use the cache")
            return Data()
        }
        XCTAssertEqual(cached, result)
        let unavailable = try await ReferencePaperLookup.fillingAbstract(record, deadline: deadline) { _, _ in
            throw URLError(.timedOut)
        }
        XCTAssertEqual(unavailable, record)
    }

    @MainActor func testSearchReusesTheSavedPublicationYearWhenRepairingAPreviousKey() throws {
        let defaults = UserDefaults.standard
        let domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var offline = domain
        offline[NetworkAccessGate.preference] = true
        defaults.setVolatileDomain(offline, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain) }
        let title = "LARGE-EDDY SIMULATION OF TURBULENT COMBUSTION"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("paper.pdf")
        let pdf = try makePDF(infoTitle: title, infoAuthor: "Heinz Pitsch", body: ["DOI: 10.1000/pitsch"])
        try XCTUnwrap(pdf.dataRepresentation()).write(to: file)
        let library = ReferenceLibrary.primaryID
        let repository = ReferenceRepository(root: folder.appendingPathComponent("Reference"), keyRule: .surnameYearWord)
        var old = try ReferenceCollect.save(file, library: library, repository: repository)
        XCTAssertEqual(old.key, "Pitsch_nd_LARGE")
        old.fields["year"] = "2006"
        old = try repository.update(old, expected: old.revision)
        let proposal = try XCTUnwrap(ReferenceCleanup.proposals([old], repository: repository).first)
        XCTAssertEqual(proposal.fields, ["@key"])
        XCTAssertEqual(proposal.after.key, "Pitsch_2006_LARGE")

        let saved = try ReferenceCollect.saveAndQueueMetadata(file, library: library, repository: repository) { _ in
            XCTFail("The saved year should be enough to repair the citation key")
            throw CancellationError()
        }
        XCTAssertEqual(saved.id, old.id)
        XCTAssertEqual(saved.attachments, old.attachments)
        XCTAssertEqual(saved.key, "Pitsch_2006_LARGE")
        XCTAssertEqual(try repository.records().map(\.key), [saved.key])
    }

    @MainActor func testImportAssignsKeyAfterRecognitionAndKeepsExistingKeys() async throws {
        let defaults = UserDefaults.standard
        let domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var online = domain
        online[NetworkAccessGate.preference] = false
        defaults.setVolatileDomain(online, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain) }
        let DOI = "10.1000/reference-case"
        let title = "LES combustion model for premixed flames"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Manuscript.pdf")
        let pdf = try makePDF(infoTitle: title, body: ["doi: " + DOI, "Abstract"])
        try XCTUnwrap(pdf.dataRepresentation()).write(to: file)
        let repository = ReferenceRepository(root: root.appendingPathComponent("Library"), keyRule: .surnameYearTwoWords)
        var existing = try XCTUnwrap(repository.add([ReferenceRecord(fields: ["doi": DOI])]).first)
        existing.key = "MyExistingKey"
        let manual = try repository.update(existing, expected: existing.revision, renameKey: true)
        let lookup: @Sendable (ReferenceRecord) async throws -> ReferenceRecord = { draft in
            XCTAssertEqual(draft.fields["doi"], DOI)
            XCTAssertEqual(try repository.records().map(\.citationKey), [manual.citationKey])
            return ReferenceRecord(fields: ["title": title, "doi": DOI, "author": "Berger, Lukas", "year": "2025"])
        }
        let attached = try await ReferenceRecognition.importFiles([file], repository: repository, library: ReferenceLibrary.primaryID, matchingExisting: true, lookup: lookup)
        XCTAssertEqual(attached.records.first?.citationKey, "MyExistingKey")
        XCTAssertEqual(attached.records.first?.authors, "Berger, Lukas")
        XCTAssertEqual(attached.message, "1 PDF attached")
        let retry = try repository.importWithResult([file], attachingTo: manual.id, expected: attached.records.first?.revision)
        XCTAssertEqual(retry.message, "1 PDF already attached")
        XCTAssertEqual(retry.records.first?.attachments.count, 1)
        let imported = try await ReferenceRecognition.importFiles([file], repository: repository, library: ReferenceLibrary.primaryID, matchingExisting: false, lookup: lookup)
        XCTAssertEqual(imported.records.map(\.citationKey), ["Berger_2025_LES_combustion"])
        XCTAssertEqual(imported.records.first?.attachments.count, 1)
        XCTAssertEqual(imported.message, "1 reference added")
        XCTAssertEqual(try repository.records().first { $0.id == existing.id }?.key, "MyExistingKey")
        online[NetworkAccessGate.preference] = true
        defaults.setVolatileDomain(online, forName: UserDefaults.argumentDomain)
        let offline = try await ReferenceRecognition.importFiles([file], repository: repository, library: ReferenceLibrary.primaryID, matchingExisting: false, lookup: { _ in
            XCTFail("Offline import attempted metadata lookup")
            throw CancellationError()
        })
        XCTAssertEqual(offline.records.map(\.citationKey), ["Reference_nd_LES_combustion"])
        XCTAssertEqual(offline.records.first?.attachments.count, 1)
    }

    @MainActor func testImportDiscardsPreparedMetadataWhenPDFChangesDuringLookup() async throws {
        let defaults = UserDefaults.standard
        let domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var online = domain
        online[NetworkAccessGate.preference] = false
        defaults.setVolatileDomain(online, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Paper.pdf")
        let originalDOI = "10.1000/reference-case"
        let original = try makePDF(infoTitle: "The original study of reacting flows", body: ["doi: " + originalDOI])
        try XCTUnwrap(original.dataRepresentation()).write(to: file)
        let replacementTitle = "A replacement study of acoustic resonance"
        let replacement = try XCTUnwrap(try makePDF(infoTitle: replacementTitle, body: [replacementTitle]).dataRepresentation())
        let repository = ReferenceRepository(root: root.appendingPathComponent("Library"))

        let imported = try await ReferenceRecognition.importFiles([file], repository: repository, library: ReferenceLibrary.primaryID, matchingExisting: false) { draft in
            XCTAssertEqual(draft.fields["doi"], originalDOI)
            try replacement.write(to: file, options: .atomic)
            return ReferenceRecord(fields: ["doi": originalDOI, "author": "Original, Author", "year": "2025"])
        }
        let record = try XCTUnwrap(imported.records.first)
        XCTAssertEqual(record.title, replacementTitle)
        XCTAssertNil(record.fields["doi"])
        XCTAssertTrue(record.authors.isEmpty)
        let attachment = try XCTUnwrap(record.attachments.first)
        XCTAssertEqual(try Data(contentsOf: repository.attachmentURL(attachment)), replacement)
    }

    @MainActor func testInactiveImportDestinationSkipsMetadataLookup() async throws {
        let defaults = UserDefaults.standard
        let domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var online = domain
        online[NetworkAccessGate.preference] = false
        defaults.setVolatileDomain(online, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = ReferenceRepository(root: root.appendingPathComponent("Library"))
        let file = root.appendingPathComponent("Paper.pdf")
        let pdf = try makePDF(infoTitle: "A test paper with an embedded identifier", body: ["doi: 10.1000/reference-case"])
        try XCTUnwrap(pdf.dataRepresentation()).write(to: file)

        do {
            _ = try await ReferenceRecognition.importFiles([file], repository: repository, library: UUID(), matchingExisting: false) { _ in
                XCTFail("An invalid destination must be rejected before lookup")
                return ReferenceRecord()
            }
            XCTFail("An invalid destination must fail import")
        } catch is ReferenceRepository.InactiveLibrary {
            XCTAssertTrue(try repository.records().isEmpty)
        }
    }

    @MainActor func testSearchCollectionSavesBeforeLookingUpAnOlderPaperByTitle() async throws {
        let defaults = UserDefaults.standard
        let domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var online = domain
        online[NetworkAccessGate.preference] = false
        defaults.setVolatileDomain(online, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain) }
        let title = "Evaluation of subgrid-scale models using an accurately simulated turbulent flow"
        let doi = "10.1017/s002211207900001x"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = ProcessInfo.processInfo.environment["REMILE_LEGACY_PAPER_FIXTURE"]
        let file = root.appendingPathComponent(fixture.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "clark1979.pdf")
        if let fixture {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: fixture), to: file)
        } else {
            let pdf = try makePDF(infoTitle: title, infoAuthor: "Clark RA, Ferziger JH and Reynolds WC",
                                  body: ["J. Fluid Mech. (1979), vol. 91, part 1, pp. 1–16"])
            try XCTUnwrap(pdf.dataRepresentation()).write(to: file)
        }
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let stub: @Sendable (ReferenceRecord) async throws -> ReferenceRecord = { draft in
            var iterator = gate.stream.makeAsyncIterator()
            _ = await iterator.next()
            XCTAssertNil(draft.fields["doi"])
            XCTAssertEqual(draft.title, title)
            XCTAssertTrue(draft.authors.contains("Clark RA, Ferziger JH and Reynolds WC"))
            return ReferenceRecord(fields: [
                "title": title, "doi": doi, "author": "Clark, R. A. and Ferziger, J. H. and Reynolds, W. C.",
                "year": "1979", "journal": "Journal of Fluid Mechanics"
            ])
        }
        let repository = ReferenceRepository(root: root.appendingPathComponent("Library"), keyRule: .surnameYearTwoWords)
        let saved = try ReferenceCollect.saveAndQueueMetadata(file, library: ReferenceLibrary.primaryID,
                                                              repository: repository, lookup: fixture == nil ? stub : nil)
        XCTAssertNil(saved.fields["doi"])
        XCTAssertEqual(try repository.records().first?.id, saved.id)
        XCTAssertEqual(saved.attachments.count, 1)
        if fixture == nil {
            let pending = try XCTUnwrap(repository.records().first)
            XCTAssertEqual(pending.availableCitationKey, "")
            XCTAssertTrue(ReferenceCitationIndex([pending]).entries.isEmpty)
            XCTAssertThrowsError(try ReferenceCitation.text(pending, format: .latex))
            XCTAssertThrowsError(try ReferenceExport.bibtex([pending]))
        }
        gate.continuation.finish()
        let deadline = ContinuousClock.now.advanced(by: .seconds(fixture == nil ? 5 : 55))
        var record = saved
        while record.fields["doi"] == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            record = try XCTUnwrap(repository.records().first)
        }
        XCTAssertEqual(ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? ""), doi)
        XCTAssertEqual(record.year, "1979")
        XCTAssertEqual(ReferenceText.firstAuthorFamily(in: record.authors), "Clark")
        XCTAssertEqual(record.citationKey, "Clark_1979_Evaluation_of")
        XCTAssertEqual(ReferenceCitationIndex([record]).entries.first?.record.availableCitationKey, record.citationKey)
        XCTAssertEqual(try ReferenceCitation.text(record, format: .latex), "\\cite{Clark_1979_Evaluation_of}")
        XCTAssertEqual(ReferenceText.authors(record.authors).count, 3)
        XCTAssertEqual(record.attachments.count, 1)
    }

    func testFailedLookupMakesTheStoredFallbackKeyAvailable() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = ReferenceRepository(root: folder)
        let draft = ReferenceRecord(citationKeyPending: true, fields: [
            "title": "A study awaiting publication metadata", "author": "Doe, Jane", "doi": "10.1000/fallback"
        ])
        let saved = try XCTUnwrap(repository.add([draft]).first)
        XCTAssertEqual(saved.availableCitationKey, "")
        let result = await ReferenceRecognition.enrich([saved], repository: repository, lookup: { _ in
            throw URLError(.timedOut)
        })
        XCTAssertEqual(result.first?.availableCitationKey, saved.key)
        let available = try XCTUnwrap(repository.records().first)
        XCTAssertEqual(try ReferenceCitation.text(available, format: .latex), "\\cite{\(saved.key)}")
    }

    func testAutomaticTitleMatchRejectsConflictingBibliographicEvidence() {
        let record = ReferenceRecord(fields: ["title": "Models for an accurately simulated flow", "author": "R. A. Clark", "year": "1979"])
        var remote = ReferenceRecord(fields: ["title": record.title, "doi": "10.1000/test", "author": "Clark, R. A.", "year": "1979"])
        XCTAssertTrue(ReferencePaperLookup.matchesImportedPaper(record, with: remote))
        remote.fields["year"] = "1980"
        XCTAssertFalse(ReferencePaperLookup.matchesImportedPaper(record, with: remote))
        remote.fields["year"] = "1979"
        remote.fields["author"] = "Reynolds, W. C."
        XCTAssertFalse(ReferencePaperLookup.matchesImportedPaper(record, with: remote))
        remote.fields["author"] = "Clark, R. A."
        remote.type = "book"
        XCTAssertFalse(ReferencePaperLookup.matchesImportedPaper(record, with: remote))

        var legacy = record
        legacy.fields["author"] = "{Clark RA, Ferziger JH and Reynolds WC}"
        remote.type = "article"
        remote.fields["author"] = "Clark, Robert A. and Ferziger, Joel H. and Reynolds, William C."
        XCTAssertTrue(ReferencePaperLookup.matchesImportedPaper(legacy, with: remote))
        legacy.fields["author"] = "{Clark RA, Ferziger JW and Reynolds WC}"
        XCTAssertFalse(ReferencePaperLookup.matchesImportedPaper(legacy, with: remote))
        legacy.fields["author"] = "{Clark RA, Reynolds WC and Ferziger JH}"
        XCTAssertFalse(ReferencePaperLookup.matchesImportedPaper(legacy, with: remote))
    }

    func testManualCoverOverridesEmbeddedMetadataAndOffersAnUncheckedCorrection() throws {
        let embeddedTitle = "Fluent Theory Guide"
        let embeddedAuthor = "S. Wallin and A. Johansson"
        let coverTitle = "Ansys Fluent Theory Guide"
        let pdf = try makePDF(infoTitle: embeddedTitle, printedTitle: coverTitle, infoAuthor: embeddedAuthor,
                              creators: [embeddedAuthor], body: ["ANSYS, Inc.", "Southpointe", "Release 2025 R1", "January 2025"])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Guide.pdf")
        try XCTUnwrap(pdf.dataRepresentation()).write(to: file)
        let repository = ReferenceRepository(root: root.appendingPathComponent("Library"), keyRule: .surnameYearWord)
        let imported = try XCTUnwrap(repository.importFiles([file]).first)
        XCTAssertEqual(ReferenceKind.classify(imported), .manual)
        XCTAssertEqual(imported.fields, ["title": coverTitle, "organization": "ANSYS, Inc.", "year": "2025", "edition": "2025 R1"])
        XCTAssertTrue(imported.citationKey.hasPrefix("ANSYS_2025_"))
        XCTAssertFalse(ReferenceRecognition.eligible(imported))
        XCTAssertEqual(ReferenceColumn.publication.value(imported), "ANSYS, Inc.")

        var old = imported
        old.type = "article"
        old.fields = ["title": embeddedTitle, "author": embeddedAuthor]
        old.key = "Wallin_nd_Fluent"
        old = try repository.update(old, expected: imported.revision, renameKey: true)
        let matched = try XCTUnwrap(repository.importFiles([file], matchingExisting: true).first)
        XCTAssertEqual(matched.fields, old.fields)
        let proposal = try XCTUnwrap(ReferenceCleanup.proposals([matched], repository: repository).first)
        XCTAssertTrue(proposal.requiresReview)
        XCTAssertEqual(proposal.after.fields, imported.fields)
        XCTAssertEqual(proposal.after.type, "manual")
        XCTAssertEqual(proposal.after.citationKey, old.citationKey)
        XCTAssertEqual(try repository.records().first?.fields, old.fields)
        try repository.applyCleanup([proposal])
        XCTAssertEqual(try repository.records().first?.citationKey, old.citationKey)
        XCTAssertEqual(try repository.records().first?.attachments, old.attachments)

        var edited = matched
        edited.fields["author"] = "Verified Contributor"
        let editedProposal = try XCTUnwrap(ReferenceCleanup.proposals([edited], repository: repository).first)
        XCTAssertEqual(editedProposal.after.authors, "Verified Contributor")
    }

    func testAWeakGuideTitleStaysOtherAndArticleHeadersTakePrecedence() throws {
        let title = "Experimental Measurements User Guide"
        let ambiguous = try makePDF(infoTitle: title, printedTitle: title, body: ["Version 3.2"])
        XCTAssertEqual(ReferencePDFMetadata.extract(ambiguous, fallback: "").kind, .other)

        let articleTitle = "A model validation guide"
        let article = try makePDF(infoTitle: articleTitle, printedTitle: articleTitle, infoAuthor: "L. Berger",
                                  body: ["Example Publishing, Inc.", "Release 2025 R1", "Abstract", "We studied a new model."])
        let extracted = ReferencePDFMetadata.extract(article, fallback: "")
        XCTAssertEqual(extracted.kind, .article)
        XCTAssertEqual(extracted.fields["author"], "L. Berger")
    }

    func testLegacyPIIReadsPrintedMetadataAndValidatesThePublisherRecord() async throws {
        let pii = "0010218090901228"
        let title = "On Reduced Mechanisms for Methane-Air Combustion in Nonpremixed Flames"
        let doi = "10.1016/0010-2180(90)90122-8"
        let pdf = try makePDF(infoTitle: "PII: 0010-2180(90)90122-8", printedTitle: title, printedTitleSize: 12.9,
                              body: ["COMBUSTION AND FLAME 80: 135-149 (1990) 135", "R. W. BILGER and S. H. ST/~RNER"])
        let local = ReferencePDFMetadata.extract(pdf, fallback: "bilger1990").draft
        XCTAssertEqual(local.type, "article")
        XCTAssertEqual(local.title, title)
        XCTAssertEqual(local.fields["pii"], pii)
        XCTAssertEqual(local.fields["pages"], "135-149")
        XCTAssertEqual(local.year, "1990")
        XCTAssertTrue(local.authors.isEmpty)
        XCTAssertTrue(ReferenceRecognition.eligible(local))
        let url = try XCTUnwrap(URL(string: "https://www.sciencedirect.com/science/article/abs/pii/" + pii))
        XCTAssertEqual(ReferencePaperLookup.scienceDirectPII(url), pii)

        let response = Data("""
        {"message":{"total-results":1,"items":[{"alternative-id":["\(pii)"],"DOI":"\(doi)",
        "type":"journal-article","title":["\(title)"],"container-title":["Combustion and Flame"],
        "volume":"80","issue":"2","page":"135–149","issued":{"date-parts":[[1990]]},
        "author":[{"given":"R. W.","family":"Bilger"},{"given":"S. H.","family":"Stårner"},{"given":"R. J.","family":"Kee"}]}]}}
        """.utf8)
        let deadline = Date().addingTimeInterval(6)
        let paper = try await ReferencePaperLookup.publisherPaper(pii: pii, deadline: deadline) { url, actualDeadline in
            XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "alternative-id:" + pii)
            XCTAssertEqual(actualDeadline, deadline)
            return response
        }
        let remote = try XCTUnwrap(paper?.record)
        let reduced = try ReferenceRecognition.merged(local, with: remote)
        XCTAssertEqual(reduced.fields["doi"], doi)
        XCTAssertEqual(reduced.fields["number"], "2")
        XCTAssertTrue(reduced.authors.contains("Stårner"))
        var mismatch = remote
        mismatch.fields["pages"] = "150-162"
        XCTAssertThrowsError(try ReferenceRecognition.merged(local, with: mismatch))
        let ambiguous = try await ReferencePaperLookup.publisherPaper(pii: pii, deadline: deadline) { _, _ in
            Data(String(decoding: response, as: UTF8.self).replacingOccurrences(of: "total-results\":1", with: "total-results\":2").utf8)
        }
        XCTAssertNil(ambiguous)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("bilger1990.pdf")
        try XCTUnwrap(pdf.dataRepresentation()).write(to: file)
        let repository = ReferenceRepository(root: root.appendingPathComponent("Library"))
        let imported = try XCTUnwrap(repository.importFiles([file]).first)
        var old = imported
        old.type = "misc"
        old.fields = ["title": "PII: 0010-2180(90)90122-8"]
        old.key = "Reference_nd_PII"
        old = try repository.update(old, expected: imported.revision, renameKey: true)
        let correction = try XCTUnwrap(ReferenceCleanup.proposals([old], repository: repository).first)
        XCTAssertTrue(correction.requiresReview)
        let online = try XCTUnwrap(ReferenceCleanup.onlineChange(old, local: correction.after, fetched: remote, reviewExisting: true))
        XCTAssertTrue(online.requiresReview)
        try repository.applyCleanup([online])
        XCTAssertEqual(try repository.records().first?.citationKey, old.key)
        XCTAssertEqual(try repository.records().first?.fields["doi"], doi)
    }

    func testProductionTitleUsesXMPOrPrintedTitle() throws {
        let embedded = try makePDF(infoTitle: productionTitle, xmpTitle: articleTitle)
        XCTAssertEqual(embedded.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, productionTitle)
        XCTAssertEqual(ReferencePDFMetadata.fields(embedded, fallback: "File name")["title"], articleTitle)

        let printed = try makePDF(infoTitle: productionTitle, printedTitle: articleTitle)
        XCTAssertEqual(ReferencePDFMetadata.fields(printed, fallback: "File name")["title"], articleTitle)

        let ordinary = try makePDF(infoTitle: "A report on material ef0c03685", xmpTitle: articleTitle)
        XCTAssertEqual(ReferencePDFMetadata.fields(ordinary, fallback: "File name")["title"], "A report on material ef0c03685")
    }

    func testTeXProductionMetadataAndWrappedDOIAreRepairedWithoutChangingTheKey() throws {
        let pdf = try makePDF(infoTitle: "AR266-FL38-17.tex", printedTitle: articleTitle, infoAuthor: "typesetter",
                              body: ["doi: 10.1234/annurev.fluid.", "38.050304.092133", "Abstract"])
        let extracted = ReferencePDFMetadata.fields(pdf, fallback: "File name")
        let completeDOI = "10.1234/annurev.fluid.38.050304.092133"
        XCTAssertEqual(extracted["title"], articleTitle)
        XCTAssertEqual(extracted["doi"], completeDOI)
        XCTAssertNil(extracted["author"])

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("download.pdf")
        try XCTUnwrap(pdf.dataRepresentation()).write(to: file)
        let repository = ReferenceRepository(root: root.appendingPathComponent("Library"))
        var stored = try XCTUnwrap(repository.importFiles([file]).first)
        stored.fields = ["title": "AR266-FL38-17.tex", "doi": "10.1234/annurev.fluid", "author": "typesetter"]
        let recovered = try XCTUnwrap(ReferenceCleanup.proposals([stored], repository: repository).first?.after)
        XCTAssertEqual(recovered.title, articleTitle)
        XCTAssertEqual(recovered.fields["doi"], completeDOI)
        let fetched = ReferenceRecord(fields: ["title": articleTitle, "doi": completeDOI, "author": "Example, Ada"])
        let updated = try XCTUnwrap(ReferenceCleanup.onlineChange(stored, local: recovered, fetched: fetched)?.after)
        XCTAssertEqual(updated.authors, "Example, Ada")
        XCTAssertEqual(updated.citationKey, stored.citationKey)

        stored.fields["doi"] = "10.1234/manually-set"
        let curated = try XCTUnwrap(ReferenceCleanup.proposals([stored], repository: repository).first?.after)
        XCTAssertEqual(curated.fields["doi"], stored.fields["doi"])
    }

    func testCorruptedPDFAuthorsCanBeReplacedAfterMatchingTheDOI() throws {
        let corrupted = "L. NistaⰠ\u{FEFF}M. VivenzoⰠ\u{FEFF}C. D. K. SchumannⰠ整\u{2061}氮"
        let pdf = try makePDF(infoTitle: articleTitle, infoAuthor: corrupted)
        XCTAssertNil(ReferencePDFMetadata.fields(pdf, fallback: "File name")["author"])
        let authors = "Nista, Ludovico and Vivenzo, Marco and Schumann, Christoph"
        let fetched = ReferenceRecord(fields: ["title": articleTitle, "doi": "10.1234/paper", "author": authors])
        var stored = ReferenceRecord(fields: ["title": articleTitle, "doi": "10.1234/paper", "author": corrupted])
        XCTAssertEqual(try ReferenceRecognition.merged(stored, with: fetched).authors, authors)
        stored.fields["author"] = "王小明 and Zoë Example"
        XCTAssertEqual(try ReferenceRecognition.merged(stored, with: fetched).authors, stored.authors)
        let valid = try makePDF(infoTitle: articleTitle, infoAuthor: stored.authors)
        XCTAssertEqual(ReferencePDFMetadata.fields(valid, fallback: "File name")["author"], stored.authors)
    }

    func testRepositoryCoverRecoversPublishedMetadataOnImportAndDuringReview() throws {
        let journalDOI = "10.1234/published.2025"
        let cover = try makePDF(infoTitle: productionTitle, body: [
            "Institutional repository", "Permanent link: https://doi.org/10.5678/archive", "Preprint: arXiv:2408.16709",
            "Originally published in: Example Journal, https://doi.org/" + journalDOI
        ])
        let article = try makePDF(infoTitle: productionTitle, printedTitle: articleTitle, body: [
            "doi: " + journalDOI, "Abstract", "Related work: 10.1234/unrelated"
        ])
        cover.insert(try XCTUnwrap(article.page(at: 0)), at: 1)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Reference 2 - downloaded paper.pdf")
        let bytes = try XCTUnwrap(cover.dataRepresentation())
        try bytes.write(to: file)
        let repository = ReferenceRepository(root: root.appendingPathComponent("Library"))
        let imported = try XCTUnwrap(repository.importFiles([file]).first)
        XCTAssertEqual(imported.title, articleTitle)
        XCTAssertEqual(imported.fields["doi"], journalDOI)
        XCTAssertNil(imported.fields["eprint"])
        XCTAssertTrue(ReferenceRecognition.automaticEligible(imported))
        XCTAssertEqual(try Data(contentsOf: repository.attachmentURL(imported.attachments[0])), bytes)

        var existing = imported
        existing.fields = ["title": file.deletingPathExtension().lastPathComponent]
        let proposal = try XCTUnwrap(ReferenceCleanup.proposals([existing], repository: repository).first?.after)
        XCTAssertEqual(proposal.title, articleTitle)
        XCTAssertEqual(proposal.fields["doi"], journalDOI)
        XCTAssertEqual(proposal.key, existing.key)

        existing.fields["title"] = "My edited title"
        XCTAssertEqual(try ReferenceCleanup.proposals([existing], repository: repository).first?.after.title, existing.title)
    }

    func testRepositoryCoverRequiresAgreementAndOneArticleDOI() throws {
        let cover = try makePDF(infoTitle: productionTitle, body: [
            "Citation for the published version:", articleTitle, "Permanent link: https://doi.org/10.5678/archive"
        ])
        let unrelated = try makePDF(infoTitle: productionTitle, printedTitle: "An unrelated article on something else",
                                    body: ["doi: 10.1234/unrelated", "Abstract"])
        cover.insert(try XCTUnwrap(unrelated.page(at: 0)), at: 1)
        XCTAssertNil(ReferencePDFMetadata.fields(cover, fallback: "File name")["doi"])
        cover.removePage(at: 1)

        let overprinted = try makePDF(infoTitle: productionTitle, printedTitle: articleTitle,
                                      body: ["doi: 10.1234/one", "doi: 10.1234/two", "Abstract"])
        cover.insert(try XCTUnwrap(overprinted.page(at: 0)), at: 1)
        XCTAssertNil(ReferencePDFMetadata.fields(cover, fallback: "File name")["doi"])
        cover.removePage(at: 1)

        let matching = try makePDF(infoTitle: productionTitle, printedTitle: articleTitle,
                                   body: ["doi: 10.1234/paper", "Abstract"])
        cover.insert(try XCTUnwrap(matching.page(at: 0)), at: 1)
        XCTAssertEqual(ReferencePDFMetadata.fields(cover, fallback: "File name")["doi"], "10.1234/paper")
    }

    func testAcceptedManuscriptUsesTheCoverDOIWithMatchingBodyTitle() throws {
        let doi = "10.1234/flammability.2026"
        let cover = try makePDF(infoTitle: productionTitle, body: [
            articleTitle, "Citation for published version:", "DOI: " + doi,
            "Document Version:", "Peer reviewed version"
        ])
        let unrelated = try makePDF(infoTitle: productionTitle, printedTitle: "An unrelated article on something else",
                                    body: ["Abstract", "A summary of an unrelated work."])
        cover.insert(try XCTUnwrap(unrelated.page(at: 0)), at: 1)
        XCTAssertNil(ReferencePDFMetadata.repositoryArticle(cover))
        cover.removePage(at: 1)

        let matching = try makePDF(infoTitle: productionTitle, printedTitle: articleTitle,
                                   body: ["Abstract", "A summary of the research."])
        cover.insert(try XCTUnwrap(matching.page(at: 0)), at: 1)
        let extraction = ReferencePDFMetadata.extract(cover, fallback: "")
        XCTAssertEqual(extraction.fields["doi"], doi)
        XCTAssertEqual(extraction.fields["title"], articleTitle)
        XCTAssertTrue(extraction.acceptedManuscript)
    }

    func testRepositoryCoverMatchesFooterDOIAndIndexesTheArticlePage() async throws {
        let title = "A novel framework for theoretical flames"
        let doi = "10.1234/flammability.2026"
        let cover = try makePDF(infoTitle: productionTitle, body: [
            "A novel framework for", "theoretical flames", "Citation for published version (APA):",
            "DOI: " + doi, "Archive rights policy"
        ])
        let unrelated = try makePDF(infoTitle: productionTitle, printedTitle: "An unrelated article on something else",
                                    body: ["Abstract", "https://doi.org/" + doi])
        cover.insert(try XCTUnwrap(unrelated.page(at: 0)), at: 1)
        XCTAssertNil(ReferencePDFMetadata.repositoryArticle(cover))
        cover.removePage(at: 1)

        let article = try makePDF(infoTitle: productionTitle, printedTitle: "A novelframeworkfortheoretical flames",
                                  body: ["Abstract", "A summary of the research.", "https://doi.org/" + doi])
        cover.insert(try XCTUnwrap(article.page(at: 0)), at: 1)
        let fields = ReferencePDFMetadata.fields(cover, fallback: "")
        XCTAssertEqual(fields["title"], title)
        XCTAssertEqual(fields["doi"], doi)
        XCTAssertEqual(ReferencePDFMetadata.repositoryArticle(cover)?.page, 1)
        try await checkRepositoryCoverIndex(XCTUnwrap(cover.dataRepresentation()), titleQuery: "framework theoretical flames", coverOnlyQuery: "archive rights policy")
    }

    func testLocalRepositoryCoverFixtureWhenProvided() async throws {
        guard let path = ProcessInfo.processInfo.environment["REMILE_REPOSITORY_COVER_FIXTURE"] else {
            throw XCTSkip("Set REMILE_REPOSITORY_COVER_FIXTURE to verify the local repository PDF")
        }
        let pdf = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: path)))
        let fields = ReferencePDFMetadata.fields(pdf, fallback: "")
        XCTAssertEqual(fields["title"], "State-of-the-art in premixed combustion modeling using flamelet generated manifolds")
        XCTAssertEqual(fields["doi"], "10.1016/j.pecs.2016.07.001")
        XCTAssertEqual(fields["journal"], "Progress in Energy and Combustion Science")
        try await checkRepositoryCoverIndex(Data(contentsOf: URL(fileURLWithPath: path)), titleQuery: "premixed combustion modeling using flamelet generated manifolds",
                                            coverOnlyQuery: #""take down policy""#)
    }

    private func checkRepositoryCoverIndex(_ pdf: Data, titleQuery: String, coverOnlyQuery: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let documents = root.appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try pdf.write(to: documents.appendingPathComponent("Paper.pdf"))
        let index = LibraryIndex(location: root.appendingPathComponent("Index.sqlite"))
        try await index.add(documents)
        try await index.refresh { _ in }
        let titleHits = try await index.rankedPage(titleQuery).hits
        XCTAssertEqual(titleHits.first?.page, 2)
        let coverHits = try await index.rankedPage(coverOnlyQuery).hits
        XCTAssertFalse(coverHits.contains { $0.page == 1 })
    }

    func testOrderedXMPCreatorsSurvivePDFImportAndBibTeXExport() throws {
        let expected = "Ada Example and Zoë Coauthor and {Research and Development Lab}"
        let pdf = try makePDF(infoTitle: articleTitle, infoAuthor: "Ada Example",
                              creators: ["Ada Example", "Zoë Coauthor", "Research and Development Lab"])
        XCTAssertEqual(pdf.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String, "Ada Example")
        XCTAssertEqual(ReferencePDFMetadata.fields(pdf, fallback: "")["author"], expected)
        let fallback = try makePDF(infoTitle: articleTitle, infoAuthor: "Ada Example")
        XCTAssertEqual(ReferencePDFMetadata.fields(fallback, fallback: "")["author"], "Ada Example")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("paper.pdf")
        try XCTUnwrap(pdf.dataRepresentation()).write(to: file)
        let repository = ReferenceRepository(root: root.appendingPathComponent("Library"))
        let imported = try XCTUnwrap(repository.importFiles([file]).first)
        let bibtex = try ReferenceBibTeX.export([imported])
        XCTAssertEqual(try ReferenceBibTeX.parse(bibtex).first?.authors, expected)

        var legacy = imported
        legacy.fields["author"] = "Ada Example"
        let repaired = try XCTUnwrap(ReferenceCleanup.proposals([legacy], repository: repository).first?.after)
        XCTAssertEqual(repaired.authors, expected)
        XCTAssertEqual(repaired.citationKey, legacy.citationKey)
        XCTAssertEqual(repaired.attachments, legacy.attachments)

        for name in ["A manually corrected name", "Ada Example and A retained coauthor"] {
            legacy.fields["author"] = name
            XCTAssertTrue(try ReferenceCleanup.proposals([legacy], repository: repository).isEmpty)
        }
        legacy.fields["author"] = "Ada Example"
        legacy.fields["title"] = "A different paper about reaction kinetics"
        XCTAssertTrue(try ReferenceCleanup.proposals([legacy], repository: repository).isEmpty)
    }

    @MainActor func testMetadataUpdateLooksUpOnlySelectedRecordsAfterReadingPDF() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var online = domain
        online[NetworkAccessGate.preference] = false
        defaults.setVolatileDomain(online, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain) }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) } }
        let repository = ReferenceRepository(root: root)
        let pdf = try makePDF(infoTitle: articleTitle, infoAuthor: "Ada Example", creators: ["Ada Example", "Zoë Coauthor"])
        let incomplete = ReferenceRecord(fields: ["title": articleTitle, "author": "Ada Example", "doi": "10.1000/one"])
        let first = try repository.addFetched(incomplete, pdf: XCTUnwrap(pdf.dataRepresentation()), libraryID: ReferenceLibrary.primaryID)
        let rows = try repository.add([
            ReferenceRecord(fields: ["title": "Another selected study", "doi": "10.1000/two"]),
            ReferenceRecord(fields: ["title": "A paper outside the selection", "doi": "10.1000/three"])
        ])
        let before = try repository.records()
        let lookups = MetadataLookups()
        let model = ReferenceModel(repository: repository, recognitionLookup: { record in
            await lookups.record(record)
            var result = record
            result.fields["year"] = "2026"
            return result
        })
        let host = NSHostingView(rootView: ReferenceCleanupReview(model: model, targets: [first, rows[0]]))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 430), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        _ = host.bitmapImageRepForCachingDisplay(in: host.bounds)
        for _ in 0..<100 {
            if await lookups.inputs.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let inputs = await lookups.inputs
        XCTAssertEqual(Set(inputs.map(\.id)), [first.id, rows[0].id])
        XCTAssertEqual(inputs.first { $0.id == first.id }?.authors, "Ada Example and Zoë Coauthor")
        XCTAssertEqual(try repository.records(), before)
    }

    @MainActor func testFiftyPDFsAreAvailableBeforeBoundedMetadataLookupAndReceiveUniqueKeys() async throws {
        let defaults = UserDefaults.standard
        let domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var online = domain
        online[NetworkAccessGate.preference] = false
        defaults.setVolatileDomain(online, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain) }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try (1...50).map { number in
            let url = root.appendingPathComponent("paper-\(number).pdf")
            let title = "A synthetic study of reacting flows number \(number)"
            let pdf = try makePDF(infoTitle: title, body: [title, "doi: 10.1000/remile-\(number)"])
            try XCTUnwrap(pdf.dataRepresentation()).write(to: url)
            return url
        }
        let lookup = DelayedImportLookup()
        let repository = ReferenceRepository(root: root.appendingPathComponent("Library"))
        let model = ReferenceModel(repository: repository, recognitionLookup: { try await lookup.metadata($0) })
        defer { model.cancelRecognition() }

        let imported = await withCheckedContinuation { result in
            model.importFiles(urls) { result.resume(returning: $0) }
        }
        XCTAssertTrue(imported)
        let before = try repository.records()
        XCTAssertEqual(model.records.count, 50)
        XCTAssertEqual(before.count, 50)
        XCTAssertTrue(before.allSatisfy { $0.year.isEmpty && $0.attachments.count == 1 })
        XCTAssertTrue(before.allSatisfy { $0.availableCitationKey.isEmpty })
        XCTAssertTrue(model.recognising)
        for _ in 0..<200 {
            if await lookup.peak == 3 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let peak = await lookup.peak
        XCTAssertEqual(peak, 3)
        var edited = try XCTUnwrap(before.first)
        edited.fields["year"] = "1999"
        _ = try repository.update(edited, expected: edited.revision)
        await lookup.release()

        for _ in 0..<300 {
            if !model.recognising && !model.busy { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let after = try repository.records()
        XCTAssertEqual(Set(after.map(\.citationKey)).count, 50)
        XCTAssertEqual(after.first { $0.id == edited.id }?.key, edited.key)
        XCTAssertTrue(after.filter { $0.id != edited.id }.allSatisfy { $0.key.hasPrefix("Example_2026") })
        XCTAssertTrue(after.filter { $0.id != edited.id }.allSatisfy { $0.availableCitationKey == $0.key })
        XCTAssertEqual(after.first { $0.id == edited.id }?.year, "1999")
        XCTAssertEqual(after.filter { $0.year == "2026" }.count, 49)
        let finalPeak = await lookup.peak
        XCTAssertEqual(finalPeak, 3)
    }

    private actor DelayedImportLookup {
        private var active = 0
        private var released = false
        private(set) var peak = 0

        func release() { released = true }

        func metadata(_ record: ReferenceRecord) async throws -> ReferenceRecord {
            active += 1
            peak = max(active, peak)
            defer { active -= 1 }
            while !released { try await Task.sleep(for: .milliseconds(5)) }
            var updated = record
            updated.fields["year"] = "2026"
            updated.fields["author"] = "Ada Example"
            return updated
        }
    }

    private actor MetadataLookups {
        var inputs: [ReferenceRecord] = []
        func record(_ input: ReferenceRecord) { inputs.append(input) }
    }

    func testCleanupRepairsStoredProductionTitleAndKeepsEstablishedCitationKey() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("ef0c03685.pdf")
        let pdf = try makePDF(infoTitle: productionTitle, xmpTitle: articleTitle)
        try XCTUnwrap(pdf.dataRepresentation()).write(to: file)
        let repository = ReferenceRepository(root: root.appendingPathComponent("Library"))
        var record = try XCTUnwrap(repository.importFiles([file]).first)
        XCTAssertEqual(record.title, articleTitle)
        record.key = "Sample_2021_synthetic"
        record.fields = ["title": productionTitle, "doi": "10.1000/example", "author": "Sample, A.", "year": "2021"]

        XCTAssertTrue(ReferenceRecognition.automaticEligible(record))
        let change = try XCTUnwrap(ReferenceCleanup.proposals([record], repository: repository).first)
        XCTAssertEqual(change.after.title, articleTitle)
        XCTAssertEqual(change.after.key, record.key)
        XCTAssertEqual(change.after.attachments, record.attachments)
        XCTAssertEqual(change.after.authors, record.authors)

        var fetched = record
        fetched.fields["title"] = articleTitle
        XCTAssertEqual(try ReferenceRecognition.merged(record, with: fetched).title, articleTitle)
        record.fields["title"] = "My edited title"
        XCTAssertEqual(try ReferenceRecognition.merged(record, with: fetched).title, record.title)
    }

    func testPaperLinkFollowsAdvertisedPDFWithoutStoringItsSignedURL() async throws {
        let page = URL(string: "https://papers.example.org/article")!
        let download = URL(string: "https://papers.example.org/main.pdf?X-Amz-Signature=sample")!
        let pdf = try XCTUnwrap(makePDF(infoTitle: articleTitle).dataRepresentation())
        let (record, found) = try await ReferencePDFResolver.fromLink(page, target: nil, load: { url, _ in
            if url == page {
                let html = """
                <meta name='citation_title' content='A synthetic study of reacting flows'>
                <meta name='citation_doi' content='10.1000/example'>
                <meta name='citation_pdf_url' content='\(download.absoluteString)'>
                """
                return .init(data: Data(html.utf8), url: url, html: true)
            }
            XCTAssertEqual(url, download)
            return .init(data: pdf, url: url, html: false)
        })
        XCTAssertEqual(record.title, articleTitle)
        XCTAssertNil(record.fields["url"])
        XCTAssertEqual(found?.data, pdf)

        let otherPaper = ReferenceRecord(fields: ["title": "A different paper about combustion"])
        do {
            _ = try await ReferencePDFResolver.fromLink(download, target: otherPaper, load: { url, _ in
                XCTAssertEqual(url, download)
                return .init(data: pdf, url: url, html: false)
            })
            XCTFail("A link to another paper must not attach to an existing reference.")
        } catch is ReferenceFailure {}
    }

    func testBrowserDownloadMustMatchSelectedPaper() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let data = try XCTUnwrap(makePDF(infoTitle: articleTitle).dataRepresentation())
        try data.write(to: url)
        let selected = ReferenceRecord(fields: ["title": articleTitle])
        XCTAssertEqual(try ReferencePDFResolver.readLocal(url, for: selected), data)
        let other = ReferenceRecord(fields: ["title": "A different study about combustion"])
        XCTAssertThrowsError(try ReferencePDFResolver.readLocal(url, for: other))
    }

    func testBookValidationUsesPrintedTitleWhenTheEmbeddedTitleIsTheByline() throws {
        let title = "Computational Methods for Fluid Dynamics"
        let doi = "10.1007/978-3-319-99693-6"
        let byline = "Joel H. Ferziger Milovan Perić Robert L. Street"
        let cover = try makePDF(infoTitle: byline, body: ["Computational Methods", "for Fluid Dynamics", byline])
        let copyright = try makePDF(infoTitle: byline, body: [
            "Copyright Springer", "ISBN: 9783319996912 (hardback)",
            "ISBN: 9783319996936 (eBook)", "https://doi.org/" + doi
        ])
        cover.insert(try XCTUnwrap(copyright.page(at: 0)), at: 1)
        let data = try XCTUnwrap(cover.dataRepresentation())
        let book = ReferenceRecord(type: "book", fields: ["title": title, "doi": doi, "isbn": "9783319996936"])
        XCTAssertTrue(try ReferencePDFResolver.validate(data, for: book))
        var other = book
        other.fields["title"] = "Computational Methods for Solid Mechanics"
        XCTAssertFalse(try ReferencePDFResolver.validate(data, for: other))
        other = book
        other.fields["isbn"] = "9783319996912"
        XCTAssertFalse(try ReferencePDFResolver.validate(data, for: other))
        other = book
        other.fields["doi"] = doi + "_1"
        XCTAssertFalse(try ReferencePDFResolver.validate(data, for: other))
    }

    func testSurfPreviewsAndSavesOnlyTheSelectedPapersLocalPDF() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("Downloaded.pdf")
        let data = try XCTUnwrap(makePDF(infoTitle: articleTitle).dataRepresentation())
        try data.write(to: source)

        let other = ReferenceRecord(fields: ["title": "A different study about combustion"])
        XCTAssertThrowsError(try SurfFolder.preview(localPDF: source, for: other))
        let paper = ReferenceRecord(fields: ["title": articleTitle])
        let preview = try SurfFolder.preview(localPDF: source, for: paper)
        XCTAssertEqual(preview.source, source)
        XCTAssertEqual(preview.version, "Local PDF")
        let saved = try SurfFolder.save(preview.data, title: paper.displayTitle, in: folder)
        XCTAssertNotEqual(saved, source)
        XCTAssertEqual(try Data(contentsOf: saved), data)
        XCTAssertEqual(try Data(contentsOf: source), data)
    }

    func testSurfReusesSearchAndPrefersMatchingReferenceAttachment() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let documents = root.appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let doi = "10.1000/reacting-flows"
        let paper = ReferenceRecord(fields: ["title": articleTitle, "doi": doi])
        let pdf = try makePDF(infoTitle: articleTitle, printedTitle: articleTitle, body: ["DOI: " + doi, "Abstract"])
        let source = documents.appendingPathComponent("Study.pdf")
        try XCTUnwrap(pdf.dataRepresentation()).write(to: source)

        let otherTitle = "An independent paper that cites another study"
        let other = try makePDF(infoTitle: otherTitle, printedTitle: otherTitle,
                                body: ["DOI: 10.1000/other", "Abstract", "References", doi])
        try XCTUnwrap(other.dataRepresentation()).write(to: documents.appendingPathComponent("Citing.pdf"))

        let repository = ReferenceRepository(root: root.appendingPathComponent("Reference"))
        let index = LibraryIndex(location: root.appendingPathComponent("Search.sqlite"))
        try await index.add(documents)
        try await index.refresh { _ in }
        let lookup = SurfLocalPDF(repository: repository, index: index)
        let cached = ReferenceRecord(fields: ["doi": "10.1000/test-cached"])
        await ReferencePDFResolver.index.store(["10.1000/test-cached": []])
        let missingIDs = try await lookup.missingDOIs([paper, cached])
        XCTAssertTrue(missingIDs.isEmpty)
        _ = await ReferencePDFResolver.index.take("10.1000/test-cached")
        let indexed = try await lookup.find(paper)
        XCTAssertEqual(indexed?.origin, .search)
        XCTAssertEqual(indexed?.source.resolvingSymlinksInPath(), source.resolvingSymlinksInPath())

        let imported = try XCTUnwrap(repository.importFiles([source]).first)
        let attached = try XCTUnwrap(imported.attachments.first)
        let localHits = await lookup.search(articleTitle)
        XCTAssertEqual(localHits.map(\.id), [imported.id])
        let holdings = await lookup.holdings(for: [ReferenceDuplicates.normaliseDOI(doi)])
        XCTAssertEqual(holdings[ReferenceDuplicates.normaliseDOI(doi)], .pdf)
        let managed = try await lookup.find(paper)
        XCTAssertEqual(managed?.origin, .reference)
        XCTAssertEqual(managed?.source, repository.attachmentURL(attached))

        try FileManager.default.removeItem(at: source)
        try Data("changed".utf8).write(to: repository.attachmentURL(attached))
        let missing = try await lookup.find(paper)
        XCTAssertNil(missing, "Missing, changed and merely citing files must not be offered as a local copy.")
    }

    func testWebLinkWithoutPDFImportsPageMetadata() async throws {
        let page = URL(string: "https://agency.example.org/air/no2?tracking=1")!
        let html = """
        <head>
        <link rel="canonical" href="/air/no2">
        <meta property="DC.title" content="Basic Information about NO2">
        <meta property="og:title" content="Basic Information about NO2 | Agency">
        <meta property="og:site_name" content="Environmental Agency">
        <meta property="DC.date.modified" content="2026-06-24">
        <meta property="article:published_time" content="2016-07-06T14:19:54-04:00">
        <script>const example = '<meta name="citation_pdf_url" content="/unrelated.pdf">';</script>
        </head>
        """
        let (record, found) = try await ReferencePDFResolver.fromLink(page, target: nil, load: { url, _ in
            XCTAssertEqual(url, page)
            return .init(data: Data(html.utf8), url: url, html: true)
        })
        XCTAssertNil(found)
        XCTAssertEqual(record.type, "online")
        XCTAssertEqual(record.title, "Basic Information about NO2")
        XCTAssertEqual(record.fields["organization"], "Environmental Agency")
        XCTAssertEqual(record.fields["date"], "2026-06-24")
        XCTAssertEqual(record.fields["year"], "2026")
        XCTAssertEqual(record.fields["url"], "https://agency.example.org/air/no2")
        XCTAssertNotNil(record.fields["urldate"])
        XCTAssertTrue(try ReferenceBibTeX.export([record]).hasPrefix("@online{"))
    }

    func testWebMetadataIsNotSavedForSignedLinksOrAsAnAttachment() async throws {
        let page = URL(string: "https://agency.example.org/air/no2")!
        let signed = URL(string: "https://agency.example.org/download?X-Amz-Signature=sample")!
        let html = Data("<title>Basic Information about NO2</title>".utf8)
        let target = ReferenceRecord(fields: ["title": "Basic Information about NO2"])
        for (url, record) in [(signed, nil), (page, target)] {
            do {
                _ = try await ReferencePDFResolver.fromLink(url, target: record, load: { _, _ in
                    .init(data: html, url: page, html: true)
                })
                XCTFail("This link must still require a PDF.")
            } catch is ReferenceFailure {}
        }
    }

    func testArticlePageRejectsAnAdvertisedPDFForAnotherPaper() async throws {
        let page = URL(string: "https://journal.example.org/article")!
        let html = """
        <meta name="citation_title" content="A synthetic study of reacting flows">
        <meta name="citation_journal_title" content="Example Journal">
        <meta name="citation_doi" content="10.1000/example">
        <meta name="citation_pdf_url" content="/wrong.pdf">
        """
        let wrong = try XCTUnwrap(makePDF(infoTitle: "An unrelated study of diffusion").dataRepresentation())
        let (record, found) = try await ReferencePDFResolver.fromLink(page, target: nil, load: { url, _ in
            if url == page { return .init(data: Data(html.utf8), url: url, html: true) }
            return .init(data: wrong, url: url, html: false)
        })
        XCTAssertNil(found)
        XCTAssertEqual(record.type, "article")
        XCTAssertEqual(record.fields["doi"], "10.1000/example")
    }

    func testScienceDirectArticleLinkUsesItsPublisherID() throws {
        let article = try XCTUnwrap(URL(string: "https://www.sciencedirect.com/science/article/pii/S1540748918306345?via%3Dihub"))
        let other = try XCTUnwrap(URL(string: "https://example.org/science/article/pii/S1540748918306345"))
        XCTAssertEqual(ReferencePaperLookup.scienceDirectPII(article), "S1540748918306345")
        XCTAssertNil(ReferencePaperLookup.scienceDirectPII(other))
    }

    func testPublisherAccessOpensCanonicalArticleWithoutLinkCredentials() throws {
        let url = try XCTUnwrap(URL(string: "https://sciencedirect.com/science/article/pii/S1540748918306345?tracking=sample#pdf"))
        let source = try XCTUnwrap(ReferencePublisherSource(url))
        XCTAssertEqual(source.article.absoluteString, "https://www.sciencedirect.com/science/article/pii/S1540748918306345")
        XCTAssertNil(ReferencePublisherSource(URL(string: "https://reader:secret@sciencedirect.com/science/article/pii/S1540748918306345")))
        XCTAssertNil(ReferencePublisherSource(URL(string: "https://sciencedirect.com.example.org/science/article/pii/S1540748918306345")))
        XCTAssertNil(ReferencePublisherSource(URL(string: "https://pdf.sciencedirectassets.com/main.pdf")))
    }

    func testAutomaticPDFUsesTheCurrentAaltoPublisherProxy() throws {
        let page = try XCTUnwrap(URL(string: "https://pubs-aip-org.aalto-libproxy.idm.oclc.org/article/123"))
        let canonical = try XCTUnwrap(URL(string: "https://pubs.aip.org/article/123/pdf?download=1"))
        let proxied = try XCTUnwrap(URL(string: "https://pubs-aip-org.aalto-libproxy.idm.oclc.org/article/123/pdf?download=1"))
        XCTAssertEqual(ReferencePublisherSource.automaticPDFURL(canonical, on: page), proxied)
        XCTAssertEqual(ReferencePublisherSource.automaticPDFURL(proxied, on: page), proxied)
        XCTAssertNil(ReferencePublisherSource.automaticPDFURL(try XCTUnwrap(URL(string: "https://other.example/pdf")), on: page))
        XCTAssertNil(ReferencePublisherSource.automaticPDFURL(try XCTUnwrap(URL(string: "http://pubs.aip.org/pdf")), on: page))
        XCTAssertNil(ReferencePublisherSource.automaticPDFURL(try XCTUnwrap(URL(string: "https://user:pass@pubs.aip.org/pdf")), on: page))
    }

    func testAutomaticPDFUsesOnlyTheCurrentInstitutionsHostedProxy() throws {
        let canonical = try XCTUnwrap(URL(string: "https://link.springer.com/content/paper.pdf"))
        for host in ["link-springer-com.example-university.idm.oclc.org",
                     "link.springer.com.example-university.idm.oclc.org"] {
            let page = try XCTUnwrap(URL(string: "https://\(host)/article/paper"))
            let result = try XCTUnwrap(ReferencePublisherSource.automaticPDFURL(canonical, on: page))
            XCTAssertEqual(result.host, host)
            XCTAssertEqual(result.path, canonical.path)
        }
        let wrongPublisher = try XCTUnwrap(URL(string: "https://other-publisher.example-university.idm.oclc.org/article/paper"))
        let fakeProxy = try XCTUnwrap(URL(string: "https://link-springer-com.example-university.idm.oclc.org.example.net/article/paper"))
        XCTAssertNil(ReferencePublisherSource.automaticPDFURL(canonical, on: wrongPublisher))
        XCTAssertNil(ReferencePublisherSource.automaticPDFURL(canonical, on: fakeProxy))
        let scienceDirectPDF = try XCTUnwrap(URL(string: "https://www.sciencedirect.com/science/article/pii/S123/pdfft"))
        for host in ["www-sciencedirect-com.aalto-libproxy.idm.oclc.org",
                     "www-sciencedirect-com.example-university.idm.oclc.org"] {
            let page = try XCTUnwrap(URL(string: "https://\(host)/science/article/pii/S123"))
            XCTAssertEqual(ReferencePublisherSource.automaticPDFURL(scienceDirectPDF, on: page)?.host, host)
        }
    }

    func testPublisherDownloadRejectsErrorPagesAndOtherFileTypes() throws {
        let url = try XCTUnwrap(URL(string: "https://publisher.example.org/download"))
        func response(_ status: Int, _ type: String) throws -> HTTPURLResponse {
            try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type]))
        }
        XCTAssertTrue(ReferencePublisherSource.isPDFResponse(try response(200, "application/pdf")))
        XCTAssertTrue(ReferencePublisherSource.isPDFResponse(try response(200, "application/octet-stream"), filename: "paper.pdf"))
        XCTAssertFalse(ReferencePublisherSource.isPDFResponse(try response(403, "application/pdf")))
        XCTAssertFalse(ReferencePublisherSource.isPDFResponse(try response(200, "text/html"), filename: "paper.pdf"))
        XCTAssertFalse(ReferencePublisherSource.isPDFResponse(try response(200, "application/octet-stream"), filename: "data.zip"))
    }

    @MainActor
    func testSurfImportsSeveralSelectedPDFsByTheirContents() async throws {
        let suite = "surf-bulk-import-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tray = SurfDownloadTray(defaults: defaults)
        let titles = ["Study of flame surface density under strain",
                      "Numerical assessment of turbulent entrainment",
                      "Resolution of reacting shear layer structure"]
        let ids = titles.map { tray.add(ReferenceRecord(type: "article", fields: ["title": $0])) }
        defer { for id in ids { tray.remove(id) } }
        let urls = try titles.enumerated().map { index, title in
            let url = folder.appendingPathComponent("download-\(index).pdf")
            let pdf = try makePDF(infoTitle: title, printedTitle: title, body: ["Abstract: An independent research paper."])
            try XCTUnwrap(pdf.dataRepresentation()).write(to: url)
            return url
        }

        tray.importPDFs(Array(urls.reversed()), matching: Set(ids.prefix(2)))
        let deadline = Date().addingTimeInterval(5)
        while tray.importing && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(tray.importing)
        XCTAssertEqual(tray.items.filter(\.isReady).map(\.id), Array(ids.prefix(2)))
        XCTAssertEqual(tray.importSummary, "Imported 2 of 3 PDFs.")
        XCTAssertTrue(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    @MainActor
    func testSurfWatchesBeforeBrowserHandoffAndStopsAfterLastMatch() async throws {
        let suite = "surf-handoff-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        defaults.set(try SurfFolder.bookmark(folder), forKey: "surf.browserDownloadFolder")
        let tray = SurfDownloadTray(defaults: defaults)
        let titles = ["A numerical study of turbulent mixing in jets", "Heat transfer in premixed hydrogen flames"]
        let ids = titles.map { tray.add(ReferenceRecord(type: "article", fields: ["title": $0])) }
        let files = try titles.map {
            try XCTUnwrap(makePDF(infoTitle: $0, printedTitle: $0, body: ["Abstract: A research paper."]).dataRepresentation())
        }
        defer {
            tray.stopCollectingBrowserPDFs()
            for id in ids { tray.remove(id) }
        }
        let article = try XCTUnwrap(URL(string: "https://example.org/article"))
        await tray.openBrowserLinks([(ids[0], article)]) { _ in
            XCTAssertNil(tray.collectingFolder)
            return true
        }
        defaults.set(true, forKey: "surf.autoImportOnOpen")
        await tray.openBrowserLinks([(ids[1], article)]) { _ in false }
        XCTAssertNil(tray.collectingFolder)
        await tray.openBrowserLinks([(ids[0], article)]) { _ in true }
        XCTAssertTrue(tray.isCollecting(ids[0]))
        XCTAssertFalse(tray.isCollecting(ids[1]))
        defaults.set(false, forKey: "surf.autoImportOnOpen")
        await tray.openBrowserLinks([(ids[1], article)]) { _ in true }
        XCTAssertFalse(tray.isCollecting(ids[1]))
        defaults.set(true, forKey: "surf.autoImportOnOpen")
        await tray.openBrowserLinks([(ids[1], article)]) { _ in
            XCTAssertTrue(tray.isCollecting(ids[1]))
            for (index, data) in files.enumerated() {
                do { try data.write(to: folder.appendingPathComponent("paper-\(index).pdf"), options: .atomic) }
                catch { XCTFail("Could not save browser fixture") }
            }
            return true
        }
        let deadline = Date().addingTimeInterval(6)
        while tray.collectingFolder != nil && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(tray.items.filter(\.isReady).map(\.id), ids)
        XCTAssertFalse(tray.isCollecting(ids[0]))
        XCTAssertFalse(tray.isCollecting(ids[1]))
        XCTAssertEqual(tray.importSummary, "Collected 2 PDFs.")
        XCTAssertNil(tray.collectingFolder)
        XCTAssertTrue(tray.openedInBrowser.isEmpty)
    }

    @MainActor
    func testSurfCollectsCompletedBrowserDownloadsDuringTheSession() async throws {
        let suite = "surf-auto-import-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }

        let oldTitle = "Study of flame surface density under strain"
        let newTitle = "Numerical assessment of turbulent entrainment"
        let rendered = try [oldTitle, newTitle].map { title in
            try XCTUnwrap(makePDF(infoTitle: title, printedTitle: title, body: ["Abstract: An independent research paper."]).dataRepresentation())
        }
        let existing = folder.appendingPathComponent("existing.pdf")
        try rendered[0].write(to: existing)
        let tray = SurfDownloadTray(defaults: defaults)
        let old = tray.add(ReferenceRecord(type: "article", fields: ["title": oldTitle]))
        let new = tray.add(ReferenceRecord(type: "article", fields: ["title": newTitle]))
        defer {
            tray.stopCollectingBrowserPDFs()
            tray.remove(old)
            tray.remove(new)
        }

        await tray.startCollectingBrowserPDFs(in: folder, matching: [old, new])
        let deadline = Date().addingTimeInterval(6)
        while tray.preparingCollection && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(tray.collectingFolder, folder)
        let partial = folder.appendingPathComponent("output.pdf.crdownload")
        try rendered[1].write(to: partial)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("foreign.pdf"), withDestinationURL: existing)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(tray.items.filter(\.isReady).isEmpty)
        let finished = folder.appendingPathComponent("output.pdf")
        try FileManager.default.moveItem(at: partial, to: finished)
        while !tray.items.contains(where: { $0.id == new && $0.isReady }) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(tray.items.filter(\.isReady).map(\.id), [new])
        XCTAssertEqual(tray.importSummary, "Collected 1 PDF.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: finished.path))

        tray.stopCollectingBrowserPDFs()
        try rendered[0].write(to: folder.appendingPathComponent("after.pdf"))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(tray.collectingFolder)
        XCTAssertEqual(tray.items.filter(\.isReady).map(\.id), [new])
    }

    private func makePDF(infoTitle: String, xmpTitle: String? = nil, printedTitle: String? = nil, printedTitleSize: CGFloat = 18, infoAuthor: String? = nil, creators: [String] = [], body: [String] = [], bodySize: CGFloat = 10) throws -> PDFDocument {
        let bytes = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        var attributes = [kCGPDFContextTitle as String: infoTitle]
        attributes[kCGPDFContextAuthor as String] = infoAuthor
        let context = try XCTUnwrap(CGContext(consumer: try XCTUnwrap(CGDataConsumer(data: bytes)), mediaBox: &bounds, attributes as CFDictionary))
        if xmpTitle != nil || !creators.isEmpty {
            let creatorEntries = creators.map { "<rdf:li>\($0)</rdf:li>" }.joined()
            let xml = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/">
              <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/">
                  <dc:title><rdf:Alt>
                    <rdf:li xml:lang="fr">Un autre titre</rdf:li>
                    <rdf:li xml:lang="x-default">\(xmpTitle ?? infoTitle)</rdf:li>
                  </rdf:Alt></dc:title>
                  <dc:creator><rdf:Seq>\(creatorEntries)</rdf:Seq></dc:creator>
                </rdf:Description>
              </rdf:RDF>
            </x:xmpmeta>
            """
            context.addDocumentMetadata(Data(xml.utf8) as CFData)
        }
        context.beginPDFPage(nil)
        if let printedTitle {
            context.textPosition = CGPoint(x: 48, y: 700)
            let line = NSAttributedString(string: printedTitle, attributes: [.font: NSFont.systemFont(ofSize: printedTitleSize)])
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
        }
        for (index, text) in body.enumerated() {
            context.textPosition = CGPoint(x: 48, y: 670 - index * 24)
            let line = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: bodySize)])
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
        }
        context.endPDFPage()
        context.closePDF()
        return try XCTUnwrap(PDFDocument(data: bytes as Data))
    }
}
