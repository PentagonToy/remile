import AppKit
import PDFKit
import SwiftUI
import WebKit
import XCTest
@testable import Remile

final class SurfTests: XCTestCase {
    @MainActor func testDirectPDFURLRequiresStablePublicHTTPS() throws {
        let publicPDF = "https://link.springer.com/content/pdf/10.1007/s10494-026-00745-z.pdf"
        XCTAssertEqual(SurfCLI.directPDFURL(publicPDF)?.absoluteString, publicPDF)
        XCTAssertNotNil(SurfCLI.directPDFURL("https://example.org/paper.PDF?download=1"))
        XCTAssertNil(SurfCLI.directPDFURL(publicPDF + "?X-Amz-Signature=temporary"))
        XCTAssertNil(SurfCLI.directPDFURL(publicPDF + "?token=temporary"))
        XCTAssertNil(SurfCLI.directPDFURL(publicPDF + "?api_key=temporary"))
        XCTAssertNil(SurfCLI.directPDFURL(publicPDF + "#temporary"))
        XCTAssertNil(SurfCLI.directPDFURL("http://example.org/paper.pdf"))
        XCTAssertNil(SurfCLI.directPDFURL("https://user:password@example.org/paper.pdf"))
        XCTAssertNil(SurfCLI.directPDFURL("https://localhost/paper.pdf"))
        XCTAssertNil(SurfCLI.directPDFURL("https://example.org/article"))
    }

    func testLiveAaltoSessionFindsSelectedPaper() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_SURF_AALTO_LIVE"] == "1" else {
            throw XCTSkip("Set REMILE_SURF_AALTO_LIVE to check the existing Aalto session.")
        }
        let environment = ProcessInfo.processInfo.environment
        let paper = ReferenceRecord(type: "article", fields: [
            "doi": environment["REMILE_SURF_AALTO_DOI"] ?? "10.1063/1.869832",
            "title": environment["REMILE_SURF_AALTO_TITLE"] ?? "A dynamic model for subgrid-scale variance and dissipation rate of a conserved scalar",
        ])
        let address = try XCTUnwrap(SurfChromeSession.aaltoURL(for: paper))
        do {
            let start = Date()
            let interactive = ProcessInfo.processInfo.environment["REMILE_SURF_AALTO_SIGN_IN"] == "1"
            let pdf = try await SurfChromeSession.shared.acquire(address, paper: paper, allowSignIn: interactive)
            XCTAssertTrue(try ReferencePDFResolver.validate(pdf.data, for: paper))
            print("Aalto PDF verified in \(Date().timeIntervalSince(start)) seconds.")
        } catch is SurfChromeSession.SignInRequired {
            throw XCTSkip("The Aalto session needs sign-in.")
        }
    }

    @MainActor func testLiveSurfTiming() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_SURF_TIMING_LIVE"] == "1" else {
            throw XCTSkip("Set REMILE_SURF_TIMING_LIVE to measure public searches and PDF discovery.")
        }
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var isolated = original
        isolated[StoragePaths.referencePreference] = FileManager.default.temporaryDirectory
            .appendingPathComponent("absent-library-" + UUID().uuidString).path
        defaults.setVolatileDomain(isolated, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        for query in ["Parameter-Aware Ensemble SINDy", "Joint PDF reconstruction from low-order moments", "Turbulent combustion"] {
            let start = Date()
            var first: TimeInterval?
            let results = try await ReferencePaperLookup.surfSearch(query, deadline: Date().addingTimeInterval(20), onResults: { records in
                if first == nil && !records.isEmpty { first = Date().timeIntervalSince(start) }
            })
            print("SURF_TIMING search=\(query) first=\(first ?? -1) total=\(Date().timeIntervalSince(start)) count=\(results.count)")
        }
        let samples = [
            ReferenceRecord(type: "article", fields: ["title": "A priori investigation of subgrid correlation of mixture fraction and progress variable in partially premixed flames", "doi": "10.1080/13647830.2018.1459862"]),
            ReferenceRecord(type: "article", fields: ["title": "Parameter-Aware Ensemble SINDy for Interpretable Symbolic SGS Closure", "doi": "10.48550/arXiv.2508.14085"]),
        ]
        for paper in samples {
            let start = Date()
            do {
                let found = try await SurfDownloadTray.resolvePublic(paper, contactEmail: "pentagontoy@gmail.com")
                print("SURF_TIMING pdf=\(paper.fields["doi"] ?? "") total=\(Date().timeIntervalSince(start)) host=\(found.source.host ?? "")")
            } catch {
                print("SURF_TIMING pdf=\(paper.fields["doi"] ?? "") total=\(Date().timeIntervalSince(start)) error=\(error.localizedDescription)")
            }
        }
    }
    @MainActor func testSurfShowsEarlyArchiveHitsAndKeepsThePublishedVersion() async throws {
        let feed = Data("""
        <feed xmlns="http://www.w3.org/2005/Atom">
          <entry><id>http://arxiv.org/abs/2508.14085v2</id><title>Parameter-Aware Ensemble SINDy for Interpretable Symbolic SGS Closure</title>
            <published>2025-08-13T00:00:00Z</published><updated>2025-09-01T00:00:00Z</updated><author><name>Hanseul Kang</name></author></entry>
          <entry><id>http://arxiv.org/abs/2508.00001v1</id><title>A different study</title>
            <published>2025-08-01T00:00:00Z</published><author><name>Alex Example</name></author></entry>
        </feed>
        """.utf8)
        let archive = try ReferenceArxiv.parseSearch(feed)
        XCTAssertEqual(archive.map(\.authors), ["Hanseul Kang", "Alex Example"])
        let preprint = try XCTUnwrap(archive.first)
        XCTAssertEqual(preprint.fields["eprint"], "2508.14085")
        XCTAssertEqual(preprint.fields["doi"], "10.48550/arxiv.2508.14085")
        XCTAssertEqual(SurfSearch.kindLabel(preprint), "Preprint")
        XCTAssertEqual(SurfSearch.archiveIdentifier("arXiv:2508.14085v2"), "2508.14085v2")
        XCTAssertNil(SurfSearch.archiveIdentifier("2508.14085 notes"))
        let query = "Parameter-Aware Ensemble SINDy"
        XCTAssertEqual(SurfSearch.archiveTitleQuery(query), "ti:parameter AND ti:aware AND ti:ensemble AND ti:sindy")
        let published = ReferenceRecord(type: "article", fields: ["title": preprint.title, "doi": "10.1234/published"])
        let barrier = AsyncStream<Void>.makeStream()
        let timeout = Task {
            try? await Task.sleep(for: .seconds(2))
            barrier.continuation.finish()
        }
        defer { timeout.cancel() }
        var updates: [[UUID]] = []
        let hits = try await SurfSearch.collect([
            {
                for await _ in barrier.stream {}
                return [published]
            },
            { archive },
        ], query: query, onResults: { matches in
            updates.append(matches.map(\.id))
            barrier.continuation.finish()
        })
        XCTAssertEqual(updates.first, [preprint.id])
        XCTAssertEqual(hits.map(\.id), [published.id, preprint.id])
        XCTAssertEqual(SurfSearch.kindLabel(published), "Journal article")
    }

    @MainActor func testSurfRetainsAnEarlyThesisWhenAnotherSourceTimesOut() async throws {
        let thesis = ReferenceRecord(type: "thesis", fields: ["title": "Advanced PINN Integration with Multiple PINN Methods"])
        let barrier = AsyncStream<Void>.makeStream()
        let timeout = Task {
            try? await Task.sleep(for: .seconds(2))
            barrier.continuation.finish()
        }
        defer { timeout.cancel() }
        var updates: [[UUID]] = []
        var failures: [String] = []
        let results = try await SurfSearch.collect([
            { [thesis] },
            {
                for await _ in barrier.stream {}
                throw URLError(.timedOut)
            },
        ], query: thesis.title, sourceNames: ["repository", "other"], onFinished: { failures = $0 }) { records in
            updates.append(records.map(\.id))
            barrier.continuation.finish()
        }
        XCTAssertEqual(updates.first, [thesis.id])
        XCTAssertEqual(results.map(\.id), [thesis.id])
        XCTAssertEqual(failures, ["other"])
    }

    func testRepeatSearchKeepsEarlierResultsOnlyWhenIncomplete() {
        let thesis = ReferenceRecord(type: "thesis", fields: ["title": "A thesis", "url": "https://example.org/thesis"])
        let sameThesis = ReferenceRecord(type: "thesis", fields: ["title": "A thesis", "url": "https://example.org/thesis"])
        let other = ReferenceRecord(type: "thesis", fields: ["title": "Another thesis", "url": "https://example.org/other"])
        XCTAssertEqual(SurfSearch.settledResults([], earlier: [thesis], incomplete: true).map(\.id), [thesis.id])
        XCTAssertEqual(SurfSearch.settledResults([other], earlier: [thesis], incomplete: true).map(\.id), [other.id, thesis.id])
        XCTAssertEqual(SurfSearch.settledResults([sameThesis], earlier: [thesis], incomplete: true).map(\.id), [sameThesis.id])
        XCTAssertTrue(SurfSearch.settledResults([], earlier: [thesis], incomplete: false).isEmpty)
        let many = (0..<25).map { ReferenceRecord(type: "thesis", fields: ["title": "Thesis \($0)"]) }
        XCTAssertEqual(SurfSearch.settledResults(many, earlier: [thesis], incomplete: true).count, 20)
    }

    func testSurfMatchesGreekSymbolsAndSpelledOutNames() {
        let beta = ReferenceRecord(type: "article", fields: ["title": "An a priori DNS subgrid analysis of the presumed β-PDF model"])
        let alpha = ReferenceRecord(type: "article", fields: ["title": "An a priori DNS subgrid analysis of the presumed α-PDF model"])
        XCTAssertEqual(SurfSearch.relevant([alpha, beta], to: "An a priori DNS subgrid analysis of the presumed beta-PDF model").map(\.id), [beta.id])
        XCTAssertEqual(SurfSearch.relevant([beta], to: "An a priori DNS subgrid analysis of the presumed Β-PDF model").map(\.id), [beta.id])
        XCTAssertEqual(SurfSearch.relevant([alpha], to: "An a priori DNS subgrid analysis of the presumed alpha-PDF model").map(\.id), [alpha.id])
    }

    func testSurfLabelsBookChaptersSeparatelyFromBooks() {
        XCTAssertEqual(SurfSearch.kindLabel(ReferenceRecord(type: "incollection", fields: [:])), "Book chapter")
        XCTAssertEqual(SurfSearch.kindLabel(ReferenceRecord(type: "book", fields: [:])), "Book")
    }

    func testSurfBookSubtitleSelectsTheMatchingEdition() throws {
        let data = Data(#"""
        {"docs":[{"title":"Probabilistic Machine Learning","author_name":["Kevin Murphy"],"editions":{"docs":[
          {"key":"/books/OL1M","title":"Probabilistic Machine Learning","subtitle":"Advanced Topics","publish_date":["2023"]},
          {"key":"/books/OL2M","title":"Probabilistic Machine Learning","subtitle":"An Introduction","publish_date":["2022"],"isbn":["9780262046824"]}
        ]}}]}
        """#.utf8)
        let editions = try ReferenceBookLookup.surfEditions(data, title: "Probabilistic Machine Learning", subtitle: "An Introduction")
        let book = try XCTUnwrap(editions.first)
        XCTAssertEqual(editions.count, 1)
        XCTAssertEqual(book.fields["title"], "Probabilistic Machine Learning: An Introduction")
        XCTAssertEqual(book.fields["year"], "2022")
        XCTAssertEqual(book.fields["isbn"], "9780262046824")
        XCTAssertEqual(book.fields["url"], "https://openlibrary.org/books/OL2M")
        XCTAssertTrue(try ReferenceBookLookup.surfEditions(data, title: "Probabilistic Machine Learning", subtitle: "A different book").isEmpty)
        let parenthesised = Data(#"""
        {"docs":[{"title":"An introduction to computational fluid dynamics","editions":{"docs":[
          {"key":"/books/OL3M","title":"An Introduction to Computational Fluid Dynamics","subtitle":"The Finite Volume Method (2nd Edition)","publish_date":["February 16, 2007"],"isbn":["9780131274983"]}
        ]}}]}
        """#.utf8)
        let textbook = try XCTUnwrap(ReferenceBookLookup.surfEditions(parenthesised,
            title: "An introduction to computational fluid dynamics", subtitle: "the finite volume method").first)
        XCTAssertEqual(textbook.fields["isbn"], "9780131274983")
        XCTAssertEqual(textbook.fields["year"], "2007")
    }

    func testLiveSurfFindsBookEditionBySubtitle() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_SURF_BOOK_EDITION_LIVE"] == "1" else {
            throw XCTSkip("Set REMILE_SURF_BOOK_EDITION_LIVE to check the book catalogue.")
        }
        let books = try await ReferenceBookLookup.surfBooks("An introduction to computational fluid dynamics: the finite volume method",
                                                           deadline: Date().addingTimeInterval(20))
        XCTAssertEqual(books.first?.fields["isbn"], "9780131274983")
    }

    func testSurfBookFallsBackWhenTheEditionIsNotVerified() async throws {
        let broad = Data(#"{"docs":[{"key":"/works/OL3W","title":"An example book","first_publish_year":2001}]}"#.utf8)
        let results = try await ReferenceBookLookup.surfBooks("An example book: Missing subtitle", deadline: .distantFuture) { url, _ in
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return query.contains { $0.name == "q" } ? Data(#"{"docs":[]}"#.utf8) : broad
        }
        let book = try XCTUnwrap(results.first)
        XCTAssertEqual(book.fields["url"], "https://openlibrary.org/works/OL3W")
        XCTAssertEqual(book.fields["year"], "2001")
        XCTAssertNil(book.fields["isbn"])
    }

    func testSurfDeduplicatesBookISBNButKeepsDifferentEditions() {
        let first = ReferenceRecord(type: "book", fields: ["title": "An example book", "isbn": "9780131274983"])
        let duplicate = ReferenceRecord(type: "book", fields: ["title": "An example book", "isbn": "0131274988"])
        let otherEdition = ReferenceRecord(type: "book", fields: ["title": "An example book", "isbn": "9780470235157"])
        XCTAssertEqual(SurfSearch.relevant([first, duplicate, otherEdition], to: "An example book").map(\.id), [first.id, otherEdition.id])
    }

    func testSurfMatchesAmpersandAndSpelledOutAnd() {
        let book = ReferenceRecord(type: "book", fields: ["title": "Theoretical and numerical combustion", "author": "Poinsot, Thierry"])
        let unrelated = ReferenceRecord(type: "article", fields: ["title": "Theoretical and numerical analysis of combustion noise"])
        XCTAssertEqual(SurfSearch.relevant([unrelated, book], to: "Theoretical & numerical combustion").first?.id, book.id)
        XCTAssertEqual(SurfSearch.relevant([book], to: "Theoretical and numerical combustion").first?.id, book.id)
    }

    func testSurfFiltersComponentsAndRanksTitleMatchesWithoutPadding() throws {
        let data = Data(#"""
        {"message":{"items":[
            {"type":"journal-article","title":["Joint"],"DOI":"10.1234/1"},
            {"type":"component","title":["Joint PDF component"],"DOI":"10.1234/2"},
            {"type":"dataset","title":["Fig. S4. Joint PDF"],"DOI":"10.1234/3"},
            {"type":"journal-article","title":["PDFNet"],"DOI":"10.1234/4"},
            {"type":"journal-article","title":["Joint PDF reconstruction"],"DOI":"10.1234/5",
             "container-title":["Combustion and Flame"],"issued":{"date-parts":[[2026]]}},
            {"type":"dataset","title":["A Joint PDF dataset"],"DOI":"10.1234/6"},
            {"type":"proceedings-article","title":["Joint PDF"],"DOI":"10.1234/7"},
            {"type":"journal-article","title":["Figure of merit for joint PDF modelling"],"DOI":"10.1234/8"}
        ]}}
        """#.utf8)
        let candidates = try ReferencePaperLookup.parseCrossref(data, single: false, limit: 50, surf: true)
        let records = SurfSearch.relevant(candidates + Array(candidates.suffix(2)), to: "joint PDF")
        XCTAssertEqual(records.compactMap { $0.fields["doi"] }, ["10.1234/7", "10.1234/5", "10.1234/6", "10.1234/8"])
        XCTAssertEqual(records.map(SurfSearch.kindLabel), ["Conference paper", "Journal article", "Dataset", "Journal article"])
        let article = try XCTUnwrap(records.first { $0.fields["doi"] == "10.1234/5" })
        XCTAssertEqual(ReferenceColumn.publication.value(article), "Combustion and Flame")
        XCTAssertEqual(article.year, "2026")
    }

    func testOpenAlexSurfResultsKeepPublicationAndPreprintMetadata() throws {
        let data = Data(#"""
        {"results":[
          {"type":"article","doi":"https://doi.org/10.1016/j.jaecs.2026.100580",
           "title":"Joint PDF reconstruction from low-order moments via neural networks",
           "publication_year":2026,"primary_location":{"source":{"display_name":"Applications in Energy and Combustion Science"}},
           "authorships":[{"author":{"display_name":"Hanseul Kang"}}]},
          {"type":"preprint","doi":"https://doi.org/10.48550/arXiv.2508.14085","title":"Parameter-Aware Ensemble SINDy"},
          {"type":"article","doi":"https://doi.org/10.1000/component","title":"Fig. 2 Kinematic parameters"}
        ]}
        """#.utf8)
        let papers = try ReferencePaperLookup.parseSurfOpenAlex(data)
        XCTAssertEqual(papers.map(SurfSearch.kindLabel), ["Journal article", "Preprint"])
        XCTAssertEqual(papers[0].fields["journal"], "Applications in Energy and Combustion Science")
        XCTAssertEqual(papers[0].authors, "Hanseul Kang")
        XCTAssertEqual(papers[1].fields["doi"], "10.48550/arxiv.2508.14085")
    }

    func testSurfReadsDepositedSoftwareAndRejectsFigures() throws {
        let data = Data(#"""
        {"data":[
            {"attributes":{"doi":"10.5281/zenodo.1","titles":[{"title":"Cantera"}],"types":{"resourceTypeGeneral":"Software"},
             "publisher":{"name":"Zenodo"},"publicationYear":2025,"url":"https://zenodo.org/records/1",
             "creators":[{"familyName":"Goodwin","givenName":"David"}]}},
            {"attributes":{"doi":"10.5281/zenodo.2","titles":[{"title":"Cantera results"}],"types":{"resourceTypeGeneral":"Image"}}}
        ]}
        """#.utf8)
        let records = try ReferencePaperLookup.parseSurfDataCite(data, single: false)
        XCTAssertEqual(records.count, 1)
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(SurfSearch.kindLabel(record), "Software")
        XCTAssertEqual(record.fields["publisher"], "Zenodo")
        XCTAssertEqual(record.year, "2025")
        XCTAssertEqual(record.shortContributors, "Goodwin")
        XCTAssertEqual(record.fields["url"], "https://zenodo.org/records/1")
    }

    func testSurfConnectsLibraryAddressesWithoutAnInstitutionList() throws {
        let paper = ReferenceRecord(type: "article", fields: ["title": "Sample", "doi": "10.1234/example"])
        let home = "https://library.example.edu/"
        XCTAssertEqual(SurfLibrary.connection(for: home), .address)
        XCTAssertEqual(SurfLibrary.address.accessURL(for: paper, customResolver: home)?.absoluteString, home)
        let proxy = "https://library.example.edu/login?route=off-campus&url=https%3A%2F%2Fexample.org"
        let url = try XCTUnwrap(SurfLibrary.address.accessURL(for: paper, customResolver: proxy))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(items?.first(where: { $0.name == "url" })?.value, "https://doi.org/10.1234/example")
        XCTAssertEqual(items?.first(where: { $0.name == "route" })?.value, "off-campus")
        XCTAssertEqual(SurfLibrary.connection(for: "https://primo.aalto.fi/"), .aalto)
    }

    func testSurfUsesBareEZproxyAddressesOnlyForKnownProxyHosts() throws {
        let paper = ReferenceRecord(type: "article", fields: ["doi": "10.1234/flow+data(2026)"])
        for address in ["https://example.idm.oclc.org/",
                        "https://login.example.idm.oclc.org/login?route=off-campus",
                        "https://ezproxy.library.example.edu/login",
                        "https://whitman.idm.oclc.org/login?qurl=%u"] {
            let url = try XCTUnwrap(SurfLibrary.address.accessURL(for: paper, customResolver: address))
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(url.path(), "/login")
            XCTAssertEqual(items?.first(where: { $0.name == "qurl" })?.value, "https://doi.org/10.1234/flow%2Bdata(2026)")
            XCTAssertFalse(url.absoluteString.contains("%25u"))
            if address.contains("route=") { XCTAssertEqual(items?.first(where: { $0.name == "route" })?.value, "off-campus") }
        }
        for address in ["https://library.example.edu/login", "https://publisher.example.idm.oclc.org/"] {
            XCTAssertEqual(SurfLibrary.address.accessURL(for: paper, customResolver: address)?.absoluteString, address)
        }

        let address = "https://example.idm.oclc.org/login"
        let book = ReferenceRecord(type: "book", fields: ["url": "https://books.example.edu/book/123"])
        let url = try XCTUnwrap(SurfLibrary.address.accessURL(for: book, customResolver: address))
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value,
                       "https://books.example.edu/book/123")
        let privateLink = ReferenceRecord(fields: ["url": "https://books.example.edu/book/123?token=sample"])
        XCTAssertEqual(SurfLibrary.address.accessURL(for: privateLink, customResolver: address)?.absoluteString, address)
    }

    func testZenodoOnlyUsesPublicPDFsFromTheArticleDeposit() throws {
        let url = try XCTUnwrap(URL(string: "https://zenodo.org/record/12345"))
        XCTAssertEqual(ReferenceZenodoOpenAccess.recordID(for: url), 12345)
        XCTAssertNil(ReferenceZenodoOpenAccess.recordID(for: try XCTUnwrap(URL(string: "https://example.org/records/12345"))))
        let metadata = """
        {"id":12345,"metadata":{"doi":"10.5281/zenodo.12345","access_right":"open",
          "related_identifiers":[{"scheme":"doi","relation":"isIdenticalTo","identifier":"10.1000/article"}]},
          "files":[{"key":"paper copy.pdf","size":4096},{"key":"data.zip","size":2048},{"key":"path/other.pdf","size":4096}]}
        """
        let files = try ReferenceZenodoOpenAccess.pdfs(Data(metadata.utf8), id: 12345, doi: "10.1000/article")
        XCTAssertEqual(files.map(\.absoluteString), ["https://zenodo.org/api/records/12345/files/paper%20copy.pdf/content"])
        XCTAssertTrue(try ReferenceZenodoOpenAccess.pdfs(Data(metadata.utf8), id: 12345, doi: "10.1000/other").isEmpty)
        XCTAssertTrue(try ReferenceZenodoOpenAccess.pdfs(Data(metadata.replacingOccurrences(of: "isIdenticalTo", with: "isSupplementTo").utf8),
                                                        id: 12345, doi: "10.1000/article").isEmpty)
        XCTAssertTrue(try ReferenceZenodoOpenAccess.pdfs(Data(metadata.replacingOccurrences(of: "open", with: "restricted").utf8),
                                                        id: 12345, doi: "10.1000/article").isEmpty)
    }

    func testPMCOpenAccessRequiresTheRequestedArticleAndOfficialPDFObject() async throws {
        let id = "PMC1234567"
        let doi = "10.1000/article"
        let otherDOI = "10.1000/other"
        func article(_ version: Int, doi: String, open: Bool = true, bucket: String = "pmc-oa-opendata") -> Data {
            let key = "\(id).\(version)"
            return Data("""
            {"pmcid":"\(id)","version":\(version),"doi":"\(doi)","is_pmc_openaccess":\(open),
             "is_manuscript":false,"pdf_url":"s3://\(bucket)/\(key)/\(key).pdf?md5=unused"}
            """.utf8)
        }
        let landing = try XCTUnwrap(URL(string: "https://www.ncbi.nlm.nih.gov/pmc/articles/1234567"))
        XCTAssertEqual(ReferencePMCOpenAccess.identifier(in: landing), id)
        XCTAssertNil(ReferencePMCOpenAccess.identifier(in: try XCTUnwrap(URL(string: "https://example.org/articles/PMC1234567"))))
        XCTAssertNil(try ReferencePMCOpenAccess.pdf(article(2, doi: doi, open: false), id: id, version: 2, doi: doi))
        XCTAssertNil(try ReferencePMCOpenAccess.pdf(article(2, doi: doi, bucket: "other"), id: id, version: 2, doi: doi))
        XCTAssertNil(try ReferencePMCOpenAccess.pdf(article(3, doi: doi), id: id, version: 2, doi: doi))

        var metadataRequests: [String] = []
        let copy = try await ReferencePMCOpenAccess.candidate(id: id, doi: doi) { url, accept in
            XCTAssertEqual(url.host, "pmc-oa-opendata.s3.amazonaws.com")
            if accept == "application/xml" {
                XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "prefix" })?.value, id + ".")
                return Data("<ListBucketResult><CommonPrefixes><Prefix>\(id).2/</Prefix></CommonPrefixes><CommonPrefixes><Prefix>\(id).3/</Prefix></CommonPrefixes></ListBucketResult>".utf8)
            }
            metadataRequests.append(url.lastPathComponent)
            return url.lastPathComponent == id + ".3.json" ? article(3, doi: otherDOI) : article(2, doi: doi)
        }
        XCTAssertEqual(metadataRequests, [id + ".3.json", id + ".2.json"])
        XCTAssertEqual(copy?.url.absoluteString, "https://pmc-oa-opendata.s3.amazonaws.com/\(id).2/\(id).2.pdf")
        XCTAssertEqual(copy?.version, "Published version")
    }

    func testOpenURLPreservesInstitutionParametersAndEncodesPaperMetadata() throws {
        let paper = ReferenceRecord(fields: [
            "title": "Flow & combustion", "year": "2026", "journal": "Example journal",
            "author": "Jones, Alice", "doi": "https://doi.org/10.1000/a(b)"
        ])
        for library in [SurfLibrary.aalto, .kth, .ntnu, .hhu, .kit] {
            let url = try XCTUnwrap(library.accessURL(for: paper))
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            })
            XCTAssertEqual(items["rft_id"], "info:doi/10.1000/a(b)")
            XCTAssertEqual(items["rft.atitle"], "Flow & combustion")
            XCTAssertEqual(items["rft.jtitle"], "Example journal")
            if library == .aalto { XCTAssertEqual(items["vid"], "358AALTO_INST:MAIN") }
        }
        XCTAssertNil(SurfLibrary.none.accessURL(for: paper))
        XCTAssertNil(SurfLibrary.custom.accessURL(for: paper, customResolver: "http://example.org/openurl"))
        XCTAssertNil(SurfLibrary.custom.accessURL(for: paper, customResolver: "https://user:pass@example.org/openurl"))
        XCTAssertNotNil(SurfLibrary.custom.accessURL(for: paper, customResolver: "https://example.org/openurl"))
    }

    func testDTUUsesDOISearchInTheOfficialCatalogue() throws {
        let paper = ReferenceRecord(fields: ["title": "Flow", "doi": "10.1000/a(b)"])
        let url = try XCTUnwrap(SurfLibrary.dtu.accessURL(for: paper))
        XCTAssertEqual(url.host(), "findit.dtu.dk")
        XCTAssertEqual(url.path(), "/en/catalog")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value,
                       "doi:10.1000/a(b)")
    }

    func testLibraryHandoffTargetsTheSelectedArticle() throws {
        let doi = "10.1016/j.combustflame.2026.115433"
        let publisher = "https://www.sciencedirect.com/science/article/pii/S0010218026006693"
        let paper = ReferenceRecord(type: "article", fields: ["doi": doi, "url": publisher,
            "title": "Molecular interphase engineering of TiO2-decorated boron for accelerated ignition and sustained combustion"])
        let catalogue = try XCTUnwrap(SurfLibrary.aalto.accessURL(for: paper))
        XCTAssertEqual(catalogue.host(), "primo.aalto.fi")
        let query = URLComponents(url: catalogue, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "rft_id" }?.value, "info:doi/" + doi)

        let address = "https://login.aalto-libproxy.idm.oclc.org/login?url="
        let library = SurfLibrary.connection(for: address)
        let proxy = try XCTUnwrap(library.accessURL(for: paper, customResolver: address))
        XCTAssertEqual(library.savedAddress(address), address)
        XCTAssertEqual(proxy.host(), "login.aalto-libproxy.idm.oclc.org")
        let proxyQuery = URLComponents(url: proxy, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(proxyQuery?.first { $0.name == "qurl" }?.value, publisher)
    }

    func testInstitutionRoutesUseScienceDirectArticleWhenPIIIsAvailable() throws {
        var paper = ReferenceRecord(fields: ["doi": "10.1016/j.combustflame.2026.115433",
                                             "pii": "S0010218026006693"])
        for address in ["https://go.openathens.net/redirector/example.edu",
                        "https://login.example.idm.oclc.org/login", "https://libproxy.mit.edu/login?url=$@"] {
            let url = try XCTUnwrap(SurfLibrary.address.accessURL(for: paper, customResolver: address))
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first?.value, "https://www.sciencedirect.com/science/article/pii/S0010218026006693")
        }
        paper.fields["pii"] = "invalid/path"
        let url = try XCTUnwrap(SurfLibrary.address.accessURL(for: paper, customResolver: "https://ezproxy.example.edu"))
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value,
                       "https://doi.org/10.1016/j.combustflame.2026.115433")
    }

    func testBrowserHandoffUsesConfiguredLibraryAndKeepsDirectFallback() throws {
        let article = try XCTUnwrap(URL(string: "https://pubs.aip.org/article/example"))
        let paper = ReferenceRecord(type: "article", fields: ["doi": "10.1063/1.869832", "title": "Flow"])
        let browser = ReferencePDFResolver.BrowserPDF(article: article)
        let route = SurfLibrary.aalto.browserRoute(for: paper, browser: browser, customResolver: "")
        XCTAssertEqual(route.url.host(), "login.aalto-libproxy.idm.oclc.org")
        XCTAssertEqual(URLComponents(url: route.url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "qurl" }?.value, article.absoluteString)
        XCTAssertEqual(SurfLibrary.none.browserRoute(for: paper, browser: browser, customResolver: "").url, article)
        let direct = try XCTUnwrap(URL(string: "https://publisher.example/pdf"))
        let openAthens = SurfLibrary.address.browserRoute(for: paper,
            browser: ReferencePDFResolver.BrowserPDF(article: direct),
            customResolver: "https://go.openathens.net/redirector/example.edu")
        XCTAssertEqual(openAthens.url.host(), "go.openathens.net")
    }

    func testSurfChecksPublicIndexBeforePublisherPages() async throws {
        let openPDF = try XCTUnwrap(URL(string: "https://repository.example.org/open.pdf"))
        let publisher = "https://journal.example.org/article"
        let paper = ReferenceRecord(fields: ["title": "Flow", "doi": "10.1000/article", "url": publisher])

        do {
            _ = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, _ in
                XCTAssertEqual(url, openPDF)
                throw CancellationError()
            }, locations: { doi, _ in
                XCTAssertEqual(doi, "10.1000/article")
                return [.init(url: openPDF)]
            }, fallbackLocations: { _, _ in
                XCTFail("Do not search another index after cancellation.")
                return []
            })
            XCTFail("Expected the first candidate to cancel the test fetch.")
        } catch is CancellationError { }
    }

    func testSurfPrefetchesFallbackWhileThePublicIndexIsPending() async throws {
        actor Probe {
            var fallbackStarted = false
            var overlapped = false
            func startFallback() { fallbackStarted = true }
            func observe() -> Bool { if fallbackStarted { overlapped = true }; return fallbackStarted }
        }
        let probe = Probe()
        let openPDF = try XCTUnwrap(URL(string: "https://repository.example.org/open.pdf"))
        let paper = ReferenceRecord(fields: ["title": "Flow", "doi": "10.1000/article"])
        do {
            _ = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { _, _ in
                throw CancellationError()
            }, locations: { _, _ in
                for _ in 0..<100 {
                    if await probe.observe() { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                return [.init(url: openPDF)]
            }, fallbackLocations: { _, _ in
                await probe.startFallback()
                return []
            })
            XCTFail("Expected cancellation from the first PDF fetch.")
        } catch is CancellationError { }
        let overlapped = await probe.overlapped
        XCTAssertTrue(overlapped)
    }

    func testSurfTriesKnownArxivPDFBeforeRequestingOpenAccessIndex() async throws {
        let paper = ReferenceRecord(type: "misc", fields: [
            "title": "Parameter-Aware Ensemble SINDy", "doi": "10.48550/arxiv.2508.14085",
            "eprint": "2508.14085", "archiveprefix": "arXiv", "entrysubtype": "preprint",
        ])
        do {
            _ = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, _ in
                XCTAssertEqual(url.absoluteString, "https://arxiv.org/pdf/2508.14085")
                throw CancellationError()
            }, locations: { _, _ in
                XCTFail("The direct arXiv PDF must be tried before the index.")
                return []
            })
            XCTFail("Expected the first candidate to cancel the test fetch.")
        } catch is CancellationError {}
    }

    func testSurfKeepsRepositoryCandidatesWhenPublisherCopiesFail() async throws {
        let sources = (1...4).map { URL(string: "https://publisher.example.org/copy-\($0)")! }
        let repository = try XCTUnwrap(URL(string: "https://university.example.org/accepted.pdf"))
        let paper = ReferenceRecord(fields: ["title": "Flow", "doi": "10.1000/article"])

        do {
            _ = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, _ in
                if url == repository { throw CancellationError() }
                XCTAssertTrue(sources.contains(url), "Unexpected candidate: \(url)")
                throw ReferenceFailure("Test publisher refused access.")
            }, locations: { _, _ in
                (sources + [repository]).map { .init(url: $0) }
            })
            XCTFail("Expected to visit the repository candidate.")
        } catch is CancellationError { }
    }

    func testTimedOutHostDoesNotDelayAnotherRepository() async throws {
        actor Visits {
            var urls: [URL] = []
            func append(_ url: URL) { urls.append(url) }
        }
        let visits = Visits()
        let first = try XCTUnwrap(URL(string: "https://slow.example.org/first.pdf"))
        let second = try XCTUnwrap(URL(string: "https://slow.example.org/second.pdf"))
        let alternate = try XCTUnwrap(URL(string: "https://repository.example.org/open.pdf"))
        let paper = ReferenceRecord(fields: ["title": "Flow", "doi": "10.1000/article"])

        do {
            _ = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, _ in
                await visits.append(url)
                if url == first { throw URLError(.timedOut) }
                if url == second { throw CancellationError() }
                throw ReferenceFailure("No PDF")
            }, locations: { _, _ in
                [first, second, alternate].map { .init(url: $0) }
            })
            XCTFail("Expected to reach the second candidate from the slow host.")
        } catch is CancellationError { }
        let visited = await visits.urls
        XCTAssertEqual(visited.first, first)
        XCTAssertEqual(visited.dropFirst().first, alternate)
        XCTAssertEqual(visited.last, second)
    }

    func testTimedOutHostStaysDeferredWhenFallbackArrives() async throws {
        let first = try XCTUnwrap(URL(string: "https://slow.example.org/first.pdf"))
        let second = try XCTUnwrap(URL(string: "https://slow.example.org/second.pdf"))
        let alternate = try XCTUnwrap(URL(string: "https://repository.example.org/open.pdf"))
        let paper = ReferenceRecord(fields: ["title": "Flow", "doi": "10.1000/article"])

        do {
            _ = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, _ in
                if url == first { throw URLError(.timedOut) }
                XCTAssertEqual(url, alternate, "A fallback must not put a timed-out host first again.")
                throw CancellationError()
            }, locations: { _, _ in
                [.init(url: first), .init(url: second)]
            }, fallbackLocations: { _, _ in
                [.init(url: second), .init(url: alternate)]
            })
            XCTFail("Expected cancellation from the alternate repository.")
        } catch is CancellationError { }
    }

    func testTimedOutDOIAliasIsNotRetriedWithDifferentEvidence() async throws {
        actor Visits {
            var urls: [URL] = []
            func append(_ url: URL) { urls.append(url) }
        }
        let visits = Visits()
        let original = try XCTUnwrap(URL(string: "https://doi.org/10.17863/cam.59086"))
        let alias = try XCTUnwrap(URL(string: "https://dx.doi.org/10.17863/cam.59086"))
        let alternate = try XCTUnwrap(URL(string: "https://repository.example.org/open.pdf"))
        let paper = ReferenceRecord(fields: ["title": "Flow", "doi": "10.1000/article"])
        do {
            _ = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, _ in
                await visits.append(url)
                if url == original { throw URLError(.timedOut) }
                throw CancellationError()
            }, locations: { _, _ in [] }, fallbackLocations: { _, _ in
                [.init(url: original), .init(url: alias, alternateDOI: "10.17863/cam.59086"), .init(url: alternate)]
            })
            XCTFail("Expected cancellation from the alternate repository.")
        } catch is CancellationError { }
        let visited = await visits.urls
        XCTAssertEqual(visited, [original, alternate])
    }

    func testDOIAliasCanRetryAfterPDFValidationFailure() async throws {
        let original = try XCTUnwrap(URL(string: "https://doi.org/10.17863/cam.59086"))
        let alias = try XCTUnwrap(URL(string: "https://dx.doi.org/10.17863/cam.59086"))
        let paper = ReferenceRecord(fields: ["title": "Flow", "doi": "10.1000/article"])
        do {
            _ = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, _ in
                if url == original { return .init(data: Data("not a PDF".utf8), url: url, html: false) }
                XCTAssertEqual(url, alias)
                throw CancellationError()
            }, locations: { _, _ in [] }, fallbackLocations: { _, _ in
                [.init(url: original), .init(url: alias, alternateDOI: "10.17863/cam.59086")]
            })
            XCTFail("Expected the alias to be retried with new evidence.")
        } catch is CancellationError { }
    }

    func testTimedOutDOIAliasKeepsItsPublicBrowserLink() async throws {
        let original = try XCTUnwrap(URL(string: "https://doi.org/10.17863/cam.59086"))
        let alias = try XCTUnwrap(URL(string: "https://dx.doi.org/10.17863/cam.59086"))
        let paper = ReferenceRecord(fields: ["title": "Flow", "doi": "10.1000/article"])
        do {
            _ = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, _ in
                if url == original { throw URLError(.timedOut) }
                XCTAssertNotEqual(url, alias)
                throw ReferenceFailure("No PDF")
            }, locations: { _, _ in [] }, preserveTransientFailure: true, fallbackLocations: { _, _ in
                [.init(url: original), .init(url: alias, alternateDOI: "10.17863/cam.59086", isPublicPDF: true)]
            })
            XCTFail("Expected a browser action.")
        } catch let action as ReferencePDFResolver.BrowserPDF {
            XCTAssertEqual(action.directPDF, alias)
        }
    }

    func testBusyPublisherDoesNotBlockAnotherDOIOnTheSameResolver() async throws {
        let alternate = try XCTUnwrap(URL(string: "https://doi.org/10.1000/preprint"))
        let paper = ReferenceRecord(type: "article", fields: ["doi": "10.1000/article", "title": "Flow"])

        do {
            _ = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, _ in
                if url == alternate { throw CancellationError() }
                XCTAssertEqual(url.absoluteString, "https://doi.org/10.1000/article")
                throw ReferencePDFTransfer.Busy(host: "publisher.example.org")
            }, locations: { _, _ in [] }, fallbackLocations: { _, _ in
                [.init(url: alternate, alternateDOI: "10.1000/preprint")]
            })
            XCTFail("Expected to visit the alternate DOI.")
        } catch is CancellationError { }
    }

    func testIndexedAccessLabelsOnlyClassifyRequestedWorksWithEvidence() throws {
        let response = Data("""
        {"results":[
          {"doi":"https://doi.org/10.1000/open","open_access":{"is_oa":true},
           "best_oa_location":{"pdf_url":"https://example.org/article.pdf"}},
          {"doi":"https://doi.org/10.1000/library","open_access":{"is_oa":false}},
          {"doi":"https://doi.org/10.1000/no-link","open_access":{"is_oa":true}},
          {"doi":"https://doi.org/10.1000/other","open_access":{"is_oa":false}}
        ]}
        """.utf8)
        let requested: Set<String> = ["10.1000/open", "10.1000/library", "10.1000/no-link", "10.1000/unknown"]
        XCTAssertEqual(try ReferencePaperLookup.parseAccessBatch(response, requested: requested).access, [
            "10.1000/open": .open, "10.1000/library": .library
        ])
    }

    func testSurfReusesOnlyCompleteRequestedLocationsOnceAndChecksArchiveEvidence() async throws {
        let response = Data("""
        {"results":[
          {"doi":"https://doi.org/10.1000/paper","open_access":{"is_oa":true},
           "locations":[{"id":"pmh:oai:arXiv.org:2603.02751","is_oa":true,
             "pdf_url":"https://arxiv.org/pdf/2603.02751","landing_page_url":"https://arxiv.org/abs/2603.02752"}]},
          {"doi":"10.1000/other","open_access":{"is_oa":true},"locations":[]},
          {"doi":"10.1000/incomplete","open_access":{"is_oa":false}}
        ]}
        """.utf8)
        let doi = "10.1000/paper"
        let batch = try ReferencePaperLookup.parseAccessBatch(response, requested: [doi, "10.1000/incomplete"])
        XCTAssertEqual(Set(batch.locations.keys), [doi])
        let index = ReferencePDFResolver.LocationIndex()
        let now = Date()
        await index.store(batch.locations, now: now)
        let first = await index.take(doi, now: now)
        XCTAssertEqual(first?.map(\.relatedArchiveID), ["2603.02751", nil])
        let second = await index.take(doi, now: now)
        XCTAssertNil(second)
        await index.store(batch.locations, now: now)
        let expired = await index.take(doi, now: now.addingTimeInterval(181))
        XCTAssertNil(expired)
    }

    func testSurfPrefersAVerifiedHostOnlyAmongComparableCopies() async {
        let index = ReferencePDFResolver.LocationIndex()
        let doi = "10.1000/paper"
        let copies: [ReferencePDFResolver.Candidate] = [
            .init(url: URL(string: "https://first.example.org/a.pdf")!, isPublicPDF: true),
            .init(url: URL(string: "https://known.example.org/new.pdf")!, isPublicPDF: true),
            .init(url: URL(string: "https://publisher.example.org/a.pdf")!, version: "Published version", isPublicPDF: true)
        ]
        await index.remember("known.example.org", for: doi)
        let ordered = await index.ordered(copies, for: doi)
        XCTAssertEqual(ordered.map(\.url), [copies[2].url, copies[1].url, copies[0].url])
        let other = await index.ordered(copies, for: "10.1000/other")
        XCTAssertEqual(other.map(\.url), [copies[2].url, copies[0].url, copies[1].url])
    }

    @MainActor func testSurfNavigationPreservesSearchQuery() {
        let home = HomeModel()
        home.showWorkspace(.search)
        home.query = "differential diffusion"
        home.activateWorkspace(.surf)
        XCTAssertEqual(home.page, .surf)
        XCTAssertEqual(home.query, "differential diffusion")
    }

    @MainActor func testSurfRendersAtCompactAndStandardWidths() throws {
        _ = NSApplication.shared
        for width in [400, 560, 1160] {
            for theme in WorkspaceVisualTheme.allCases {
                for dark in [false, true] {
                    let host = NSHostingController(rootView: SurfWorkspace()
                        .environment(\.workspaceVisualTheme, theme).environment(\.colorScheme, dark ? .dark : .light))
                    let size = CGSize(width: width, height: width == 400 ? 320 : 600)
                    let view = host.view
                    view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    view.frame = CGRect(origin: .zero, size: size)
                    view.layoutSubtreeIfNeeded()
                    let fit = host.sizeThatFits(in: size)
                    XCTAssertLessThanOrEqual(fit.width, size.width)
                    XCTAssertLessThanOrEqual(fit.height, size.height)
                    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    if let path = ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] {
                        let output = URL(fileURLWithPath: path).appendingPathComponent("surf-\(theme.rawValue)-\(dark ? "dark" : "light")-\(width).png")
                        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output)
                    }
                }
            }
        }
        for theme in WorkspaceVisualTheme.allCases {
            for dark in [false, true] {
                let host = NSHostingController(rootView: SearchWaitingView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(theme.canvas)
                    .environment(\.workspaceVisualTheme, theme).environment(\.colorScheme, dark ? .dark : .light))
                let view = host.view
                view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                view.frame = CGRect(x: 0, y: 0, width: 560, height: 400)
                view.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                if let path = ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] {
                    let output = URL(fileURLWithPath: path).appendingPathComponent("search-wait-\(theme.rawValue)-\(dark ? "dark" : "light").png")
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output)
                }
            }
        }
    }

    @MainActor func testSurfTrayKeepsPapersAcrossSearchIDsAndReloads() throws {
        let suite = "remile-surf-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tray = SurfDownloadTray(defaults: defaults)
        let paper = ReferenceRecord(fields: ["title": "Sample", "doi": "10.1000/paper"])
        let duplicate = ReferenceRecord(fields: ["title": "Sample", "doi": "https://doi.org/10.1000/PAPER"])
        let id = tray.add(paper)
        XCTAssertEqual(tray.add(duplicate), id)
        let second = ReferenceRecord(fields: ["title": "Another paper", "doi": "10.1000/another"])
        let third = ReferenceRecord(fields: ["title": "Third paper"])
        let selection = tray.add([duplicate, second, third, second])
        XCTAssertEqual(selection, Set(tray.items.map(\.id)))
        XCTAssertTrue(selection.contains(id))
        XCTAssertEqual(tray.items.map(\.paper.id), [paper.id, second.id, third.id])
        let restored = SurfDownloadTray(defaults: defaults)
        XCTAssertEqual(restored.items.map(\.id), tray.items.map(\.id))
        XCTAssertEqual(restored.item(for: duplicate)?.id, id)
        restored.remove(id)
        XCTAssertNil(restored.item(for: paper))
        XCTAssertEqual(restored.item(for: third)?.id, tray.items.last?.id)
        let replacement = restored.add(duplicate)
        XCTAssertNotEqual(replacement, id)
        XCTAssertEqual(restored.item(for: paper)?.id, replacement)
        XCTAssertEqual(restored.add([paper, second, third]), Set(restored.items.map(\.id)))
        for id in selection { tray.remove(id) }
        XCTAssertTrue(SurfDownloadTray(defaults: defaults).items.isEmpty)
    }

    @MainActor func testSurfTrayMigratesSavedItemsWithoutDeletingFiles() throws {
        let suite = "remile-surf-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = folder.appendingPathComponent("saved.pdf")
        let missing = folder.appendingPathComponent("missing.pdf")
        try Data("saved".utf8).write(to: saved)

        let tray = SurfDownloadTray(defaults: defaults)
        let first = tray.add(ReferenceRecord(fields: ["title": "Saved paper"]))
        let second = tray.add(ReferenceRecord(fields: ["title": "Missing paper"]))
        let data = try XCTUnwrap(defaults.data(forKey: "surf.downloadTray"))
        var stored = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        stored[0]["saved"] = saved.absoluteString
        stored[1]["saved"] = missing.absoluteString
        defaults.set(try JSONSerialization.data(withJSONObject: stored), forKey: "surf.downloadTray")

        let restored = SurfDownloadTray(defaults: defaults)
        XCTAssertFalse(restored.items.contains { $0.id == first })
        XCTAssertEqual(restored.items.first { $0.id == second }?.status, .queued)
        XCTAssertEqual(try Data(contentsOf: saved), Data("saved".utf8))
        XCTAssertFalse(SurfDownloadTray(defaults: defaults).items.contains { $0.id == first })
    }

    func testArxivPublishedCopyRequiresTheExactArchiveURLAndTitle() throws {
        let paper = ReferenceRecord(fields: ["title": "A study of turbulent flow and combustion", "doi": "10.48550/arXiv.2201.00821"])
        let fields = ["title": paper.title, "doi": "10.1103/physrevresearch.5.023010"]
        let source = try XCTUnwrap(URL(string: "https://arxiv.org/pdf/2201.00821"))
        let otherSource = try XCTUnwrap(URL(string: "https://arxiv.org/pdf/2201.00822"))
        XCTAssertTrue(ReferencePDFResolver.matchesArxivDownload(fields, for: paper, source: source))
        XCTAssertFalse(ReferencePDFResolver.matchesArxivDownload(fields, for: paper, source: otherSource))
        XCTAssertFalse(ReferencePDFResolver.matchesArxivDownload(["title": "An unrelated paper", "doi": fields["doi"]!], for: paper, source: source))
    }

    func testLiveSurfDownloadsArxivDirectly() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_SURF_WEBKIT_LIVE"] == "1" else {
            throw XCTSkip("Set REMILE_SURF_WEBKIT_LIVE to verify arXiv download and browser handoff.")
        }
        let paper = ReferenceRecord(fields: [
            "title": "Parameter-Aware Ensemble SINDy for Interpretable Symbolic SGS Closure",
            "doi": "10.48550/arXiv.2508.14085"
        ])
        let found = try await SurfDownloadTray.resolvePublic(paper)
        XCTAssertEqual(found.source.absoluteString, "https://arxiv.org/pdf/2508.14085")
        XCTAssertTrue(found.isPreprint)
        XCTAssertTrue(try ReferencePDFResolver.validate(found.data, for: paper))

        let archiveWithPublishedCopy = ReferenceRecord(fields: [
            "title": "Observation of many-body scarring in a Bose-Hubbard quantum simulator",
            "doi": "10.48550/arXiv.2201.00821"
        ])
        let copy = try await SurfDownloadTray.resolvePublic(archiveWithPublishedCopy)
        XCTAssertEqual(copy.source.absoluteString, "https://arxiv.org/pdf/2201.00821")
        XCTAssertEqual(copy.version, "arXiv copy")
    }

    @MainActor func testLiveBrowserCollectsPDFOpenedFromArticlePage() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_SURF_WEBKIT_LIVE"] == "1" else {
            throw XCTSkip("Set REMILE_SURF_WEBKIT_LIVE to check navigation from an article page.")
        }
        _ = NSApplication.shared
        let paper = ReferenceRecord(fields: ["title": "Parameter-Aware Ensemble SINDy for Interpretable Symbolic SGS Closure",
                                             "eprint": "2508.14085", "archiveprefix": "arXiv"])
        let page = try XCTUnwrap(URL(string: "https://arxiv.org/abs/2508.14085"))
        var received: ReferencePDFResolver.Found?
        let session = ReferencePublisherSession(article: page, record: paper) { found in received = found }
        session.start(dataStore: .nonPersistent())
        defer { session.stop() }
        let pageDeadline = Date().addingTimeInterval(20)
        while (!session.hasPage || session.web?.isLoading != false) && session.issue == nil && Date() < pageDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(session.hasPage, session.issue ?? "Article page did not load.")
        let web = try XCTUnwrap(session.web)
        _ = try await web.evaluateJavaScript("document.querySelector('a[href*=\"/pdf/2508.14085\"]').click()")
        let pdfDeadline = Date().addingTimeInterval(35)
        while received == nil && session.issue == nil && Date() < pdfDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let found = try XCTUnwrap(received, session.issue ?? "PDF was not collected.")
        XCTAssertTrue(try ReferencePDFResolver.validate(found.data, for: paper))
    }

    func testTrayStatusTransitionsUseDistinctSectionRowIdentities() {
        let id = UUID()
        let paper = ReferenceRecord(fields: ["title": "Test paper"])
        let url = URL(string: "https://example.org/article")!
        let browser = ReferencePDFResolver.BrowserPDF(article: url, directPDF: nil)
        let statuses: [(SurfDownloadTray.Status, SurfTrayGroup)] = [
            (.queued, .checking), (.checking, .checking), (.browser(browser), .open),
            (.library, .open), (.retry, .retry), (.ready(url, version: "PDF", isPreprint: false), .ready)
        ]
        let ids = statuses.map { status, expected in
            let group = SurfTrayGroup(status: status)
            XCTAssertEqual(group, expected)
            return SurfTraySectionRow(group: group, item: .init(id: id, paper: paper, status: status)).id
        }
        XCTAssertEqual(ids[0], ids[1])
        XCTAssertNotEqual(ids[1], ids[2])
        XCTAssertEqual(ids[2], ids[3])
        XCTAssertNotEqual(ids[3], ids[4])
        XCTAssertNotEqual(ids[4], ids[5])
    }

    @MainActor func testLiveSurfBrowserStagesSelectedPublicPDFsAndCloses() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_SURF_WEBKIT_LIVE"] == "1" else {
            throw XCTSkip("Set REMILE_SURF_WEBKIT_LIVE to check WebKit download handoff.")
        }
        _ = NSApplication.shared
        let suite = "SurfTests.webKitHandoff." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tray = SurfDownloadTray(defaults: defaults)
        let paper = ReferenceRecord(fields: [
            "title": "Parameter-Aware Ensemble SINDy for Interpretable Symbolic SGS Closure",
            "eprint": "2508.14085", "archiveprefix": "arXiv"
        ])
        let second = ReferenceRecord(fields: [
            "title": "Observation of many-body scarring in a Bose-Hubbard quantum simulator",
            "doi": "10.1103/PhysRevResearch.5.023010"
        ])
        let papers = [paper, second]
        let selection = tray.add(papers)
        defer { for id in selection { tray.remove(id) } }
        for item in tray.items {
            let archive = item.paper.fields["eprint"] ?? "2201.00821"
            let url = try XCTUnwrap(URL(string: "https://arxiv.org/pdf/" + archive))
            tray.recordMissingPDF(item.id, error: ReferencePDFResolver.BrowserPDF(article: url, directPDF: url))
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let env = ProcessInfo.processInfo.environment
        let theme = env["REMILE_SURF_TEST_THEME"].flatMap(WorkspaceVisualTheme.init(rawValue:)) ?? .pop
        let dark = env["REMILE_SURF_TEST_DARK"] == "1"
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: SurfDownloadTrayView(
            tray: tray, selection: .constant(selection), library: .none, resolver: "", folder: nil,
            offline: false, chooseFolder: { nil }, importPDF: { _ in }, importPDFs: { _ in },
            collectPDFs: { _, _ in }
        ).background(theme.canvas)
            .environment(\.workspaceVisualTheme, theme).environment(\.colorScheme, dark ? .dark : .light)
            .frame(width: 900, height: 620))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 620)
        window.contentView = host
        window.setContentSize(NSSize(width: 900, height: 620))
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))

        func hasBrowser(_ view: NSView) -> Bool {
            view is WKWebView || view.subviews.contains(where: hasBrowser)
        }

        func capture(_ name: String) throws {
            if let folder = ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] {
                let view = host
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
            }
        }
        try capture("surf-browser-before")
        let top = host.isFlipped ? CGFloat(20) : host.bounds.height - 20
        let click = host.convert(CGPoint(x: 460, y: top), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: click, modifierFlags: [],
                                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil,
                                                        eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        for _ in 0..<20 where !hasBrowser(host) && tray.item(for: paper)?.isReady != true {
            try await Task.sleep(for: .milliseconds(25))
        }
        guard hasBrowser(host) else { return XCTFail("Surf should present its own browser.") }
        try await Task.sleep(for: .milliseconds(150))
        try capture("surf-browser-open")
        let deadline = Date().addingTimeInterval(35)
        while tray.items.filter(\.isReady).count < papers.count && Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(tray.items.filter(\.isReady).count, papers.count)
        XCTAssertTrue(hasBrowser(host), "Keep the browser visible long enough to show confirmation.")
        try await Task.sleep(for: .milliseconds(160))
        try capture("surf-browser-confirmation")
        for _ in 0..<100 where hasBrowser(host) {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(hasBrowser(host), "The browser should close after the PDF is staged.")
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        try capture("surf-browser-ready")
        for paper in papers {
            guard case .ready(let file, _, _) = tray.item(for: paper)?.status else {
                return XCTFail("The public PDF did not reach the tray before the deadline: " + paper.title)
            }
            XCTAssertTrue(try ReferencePDFResolver.validate(Data(contentsOf: file), for: paper))
        }
    }

    @MainActor func testSurfOpensSelectedBrowserLinksOnceAndKeepsRefusedLinksAvailable() async throws {
        let suite = "SurfTests.openBrowserLinks." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tray = SurfDownloadTray(defaults: defaults)
        let first = tray.add(ReferenceRecord(fields: ["title": "First article"]))
        let second = tray.add(ReferenceRecord(fields: ["title": "Second article"]))
        let third = tray.add(ReferenceRecord(fields: ["title": "Third article"]))
        let article = try XCTUnwrap(URL(string: "https://publisher.example.org/article"))
        let library = try XCTUnwrap(URL(string: "https://library.example.org/catalogue"))
        var opened: [URL] = []
        await tray.openBrowserLinks([(first, article), (second, library), (third, library)]) { url in
            opened.append(url)
            return url == library
        }
        XCTAssertEqual(opened, [article, library])
        XCTAssertEqual(tray.openedInBrowser, [second, third])
        defer { tray.remove(second) }
        try await tray.receiveBrowserPDF(.init(data: Data("%PDF-fixture".utf8), source: article,
                                               version: "Published PDF"), for: second)
        XCTAssertEqual(tray.openedInBrowser, [third])
    }

    @MainActor func testSurfTraySavesSelectedPDFsAndLeavesOtherPapers() async throws {
        let suite = "remile-surf-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tray = SurfDownloadTray(defaults: defaults)
        let first = tray.add(ReferenceRecord(fields: ["title": "First test paper"]))
        let second = tray.add(ReferenceRecord(fields: ["title": "Second test paper"]))
        let other = tray.add(ReferenceRecord(fields: ["title": "Paper without a public copy"]))
        tray.recordMissingPDF(other, error: ReferenceFailure("No public PDF."))

        // The resolver and the local importer validate the bytes before they reach the tray.
        let data = Data("%PDF-verified fixture".utf8)
        let source = try XCTUnwrap(URL(string: "https://repository.example.org/open.pdf"))
        for id in [first, second] {
            tray.acceptPreview(.init(data: data, source: source, version: "Accepted manuscript"), for: id)
        }
        let deadline = Date().addingTimeInterval(5)
        while tray.items.filter(\.isReady).count < 2 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(tray.items.filter(\.isReady).count, 2)
        tray.download([first, other], to: folder)
        while tray.saving && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files.first)), data)
        XCTAssertEqual(tray.items.first { $0.id == other }?.status, .library)
        XCTAssertTrue(tray.items.first { $0.id == second }?.isReady == true)
        XCTAssertFalse(tray.items.contains { $0.id == first })
        XCTAssertFalse(SurfDownloadTray(defaults: defaults).items.contains { $0.id == first })
        XCTAssertEqual(tray.downloadSummary, "Saved 1 PDF.")
        tray.download([second], to: folder.appendingPathComponent("missing"))
        while tray.saving && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tray.items.first { $0.id == second }?.isReady == true)
        XCTAssertNotNil(tray.items.first { $0.id == second }?.issue)
        tray.remove(second)
    }

    @MainActor func testSurfTrayRendersAtCompactAndStandardWidths() async throws {
        _ = NSApplication.shared
        let suite = "remile-surf-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tray = SurfDownloadTray(defaults: defaults)
        let paper = ReferenceRecord(fields: [
            "title": "Molecular interphase engineering of TiO2-decorated boron for accelerated ignition and sustained combustion",
            "doi": "10.1016/j.combustflame.2026.115433"
        ])
        let library = tray.add(paper)
        tray.recordMissingPDF(library, error: ReferenceFailure("No public PDF."))
        let retry = tray.add(ReferenceRecord(fields: ["title": "Filtered reaction rates in turbulent flames"]))
        tray.recordMissingPDF(retry, error: URLError(.timedOut))
        let browser = tray.add(ReferenceRecord(fields: ["title": "Joint PDF reconstruction from low-order moments"]))
        let article = try XCTUnwrap(URL(string: "https://www.sciencedirect.com/science/article/pii/S2666352X2600124X"))
        tray.recordMissingPDF(browser, error: ReferencePDFResolver.BrowserPDF(article: article))
        await tray.openBrowserLinks([(browser, article)]) { _ in true }
        XCTAssertTrue(tray.openedInBrowser.contains(browser))
        let ready = tray.add(ReferenceRecord(fields: ["title": "Accelerated numerical simulations of hydrogen flames"]))
        let source = try XCTUnwrap(URL(string: "https://repository.example.org/open.pdf"))
        tray.acceptPreview(.init(data: Data("%PDF-verified fixture".utf8), source: source,
                                 version: "Accepted manuscript"), for: ready)
        defer { tray.remove(ready) }
        let deadline = Date().addingTimeInterval(5)
        while !tray.items.contains(where: { $0.id == ready && $0.isReady }) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(tray.items.contains { $0.id == ready && $0.isReady })

        for width in [560, 1100] {
            for theme in WorkspaceVisualTheme.allCases {
                for dark in [false, true] {
                    for canDownload in [false, true] {
                        let selection: Set<UUID> = canDownload ? [browser, library, retry, ready] : [browser, library, retry]
                        let content = SurfDownloadTrayView(tray: tray, selection: .constant(selection),
                            library: theme == .retro ? .none : .address, resolver: "https://library.example.edu/openurl",
                            folder: URL(fileURLWithPath: "/tmp/Downloads", isDirectory: true), offline: false,
                            chooseFolder: { nil }, importPDF: { _ in }, importPDFs: { _ in }, collectPDFs: { _, _ in })
                        let host = NSHostingController(rootView: content.background(theme.canvas)
                            .environment(\.workspaceVisualTheme, theme).environment(\.colorScheme, dark ? .dark : .light))
                        let size = CGSize(width: width, height: 450)
                        let view = host.view
                        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                        view.frame = CGRect(origin: .zero, size: size)
                        view.layoutSubtreeIfNeeded()
                        XCTAssertLessThanOrEqual(host.sizeThatFits(in: size).width, size.width)
                        if let path = ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] {
                            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                            view.cacheDisplay(in: view.bounds, to: bitmap)
                            let name = "surf-tray-\(theme.rawValue)-\(dark ? "dark" : "light")-\(width)-\(canDownload ? "ready" : "waiting").png"
                            let output = URL(fileURLWithPath: path).appendingPathComponent(name)
                            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output)
                        }
                    }
                }
            }
        }
    }

    @MainActor func testSurfTrayRendersManualImportDuringPDFCheck() async throws {
        _ = NSApplication.shared
        let suite = "SurfCheckingLayout." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let waiting = AsyncStream<Void>.makeStream()
        defer { waiting.continuation.finish() }
        let tray = SurfDownloadTray(defaults: defaults) { _ in
            for await _ in waiting.stream {}
            throw URLError(.timedOut)
        }
        let paper = ReferenceRecord(fields: ["title": "A paper waiting for its PDF", "doi": "10.1000/example"])
        let id = tray.add(paper)
        defer { tray.remove(id) }
        tray.checkQueued()
        let deadline = Date().addingTimeInterval(5)
        while !tray.isCheckingPublicPDF(id) && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tray.isCheckingPublicPDF(id))
        for width in [560, 1100] {
            let content = SurfDownloadTrayView(tray: tray, selection: .constant([id]), library: .none, resolver: "",
                folder: URL(fileURLWithPath: "/tmp/Downloads", isDirectory: true), offline: false,
                chooseFolder: { nil }, importPDF: { _ in }, importPDFs: { _ in }, collectPDFs: { _, _ in })
            let host = NSHostingController(rootView: content.background(WorkspaceVisualTheme.retro.canvas)
                .environment(\.workspaceVisualTheme, .retro).environment(\.colorScheme, .dark))
            let size = CGSize(width: width, height: 450)
            let view = host.view
            view.appearance = NSAppearance(named: .darkAqua)
            view.frame = CGRect(origin: .zero, size: size)
            view.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(host.sizeThatFits(in: size).width, size.width)
            if let path = ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] {
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let output = URL(fileURLWithPath: path).appendingPathComponent("surf-checking-import-\(width).png")
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output)
            }
        }
    }

    func testSurfOffersAnArticleRouteWithoutAnInstitution() throws {
        let paper = ReferenceRecord(fields: ["title": "Sample", "doi": "10.1000/paper"])
        let personal = try XCTUnwrap(SurfLibrary.none.articleRoute(for: paper, customResolver: ""))
        XCTAssertEqual(personal.title, "Open article")
        XCTAssertEqual(personal.url.absoluteString, "https://doi.org/10.1000/paper")
        let institution = try XCTUnwrap(SurfLibrary.address.articleRoute(
            for: paper, customResolver: "https://library.example.edu/openurl"))
        XCTAssertEqual(institution.title, "Open in library")
        XCTAssertEqual(institution.url.host(), "library.example.edu")
    }

    func testBookBrowserFallbackUsesISBNWithoutOverridingInstitution() throws {
        let book = ReferenceRecord(type: "book", fields: ["title": "Turbulent Flows", "isbn": "0-521-59125-2"])
        let route = try XCTUnwrap(SurfLibrary.none.articleRoute(for: book, customResolver: ""))
        XCTAssertEqual(route.url.host(), "openlibrary.org")
        XCTAssertEqual(route.url.query, "q=isbn:9780521591256")
        let library = SurfLibrary.address.articleRoute(for: book, customResolver: "https://library.example.edu/openurl")
        XCTAssertEqual(library?.url.host(), "library.example.edu")
    }

    func testSurfPublishedVersionAvoidsThePreprintLocation() throws {
        let paper = ReferenceRecord(fields: ["title": "Sample", "doi": "10.1000/published",
            "url": "https://repository.example.org/preprint.pdf", "eprint": "2407.12345",
            "archiveprefix": "arXiv", "pmcid": "PMC1234567"])
        let published = try XCTUnwrap(SurfLibrary.none.publishedVersionURL(for: paper, customResolver: ""))
        XCTAssertEqual(published.absoluteString, "https://doi.org/10.1000/published")
        XCTAssertEqual(ReferencePDFResolver.copyVersion("Open repository copy",
            source: URL(string: "https://assets.researchsquare.com/sample.pdf")!, paper: paper), "Preprint")
        var preprint = paper
        preprint.fields["entrysubtype"] = "preprint"
        XCTAssertNil(SurfLibrary.none.publishedVersionURL(for: preprint, customResolver: ""))
    }

    func testSurfDirectorySurfacesOnlyValidLibraryAddresses() throws {
        let json = Data(#"[{"name":"Example University","url":"https://library.example.edu/proxy?url=$@"},{"name":"Insecure Library","url":"http://library.example.edu/login?url="}]"#.utf8)
        let candidates = try SurfLibraryDirectory.parse(json)
        XCTAssertEqual(candidates.map(\.name), ["Example University"])
        let paper = ReferenceRecord(fields: ["title": "Sample", "doi": "10.1000/paper"])
        let url = try XCTUnwrap(SurfLibrary.address.accessURL(for: paper, customResolver: candidates[0].url))
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value,
                       "https://doi.org/10.1000/paper")
    }

    func testInstitutionNamesAndDomainsSelectTheExpectedLibrary() throws {
        for (input, host) in [("UC Berkeley", "berkeley.edu"), ("Purdue", "purdue.edu"),
                              ("Harvard University", "library.harvard.edu"), ("KCL", "kcl.ac.uk"),
                              (" UCL.AC.UK ", "ucl.ac.uk"), ("harvard.edu", "library.harvard.edu"),
                              ("kth.se", "kth-ch.alma.exlibrisgroup.com"),
                              ("mit.edu", "libproxy.mit.edu"), ("aalto.fi", "primo.aalto.fi")] {
            let term = try XCTUnwrap(SurfLibraryDirectory.searchTerm(input))
            let match = try XCTUnwrap(SurfLibraryDirectory.localMatches(term).first, input)
            XCTAssertEqual(match.displayHost, host)
            let paper = ReferenceRecord(fields: ["doi": "10.1234/flow"])
            let route = SurfLibrary.connection(for: match.url).accessURL(for: paper, customResolver: match.url)
            XCTAssertTrue(try XCTUnwrap(route).absoluteString.contains("flow"))
        }
        XCTAssertEqual(SurfLibraryDirectory.searchTerm("reader@MIT.edu"), "mit.edu")
        XCTAssertNil(SurfLibraryDirectory.searchTerm("reader@"))
        XCTAssertNil(SurfLibraryDirectory.searchTerm("example.edu?token=x"))
        XCTAssertTrue(SurfLibraryDirectory.localMatches("notmit.edu").isEmpty)
    }

    func testProxyDirectoryTargetsTheArticleAcrossLoginFormats() throws {
        let sample = #"[{"name":"SNU","url":"https://lib.snu.ac.kr/user/login?proxyurl=$@"},{"name":"NTU","url":"https://remotexs.ntu.edu.sg/user/login?dest=$@"},{"name":"Broken","url":"https://library.example.edu/login?url=h$@"}]"#
        var entries = try SurfLibraryDirectory.parse(Data(sample.utf8))
        XCTAssertEqual(entries.map(\.name), ["SNU", "NTU"])
        if let path = ProcessInfo.processInfo.environment["REMILE_PROXY_CATALOGUE"] {
            let catalogue = try SurfLibraryDirectory.parse(Data(contentsOf: URL(fileURLWithPath: path)))
            print("Surf validated proxy templates", catalogue.count)
            entries += catalogue
        }
        let paper = ReferenceRecord(fields: ["doi": "10.1234/flow+data"])
        for entry in entries {
            let url = try XCTUnwrap(SurfLibrary.address.accessURL(for: paper, customResolver: entry.url), entry.name)
            let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertTrue(fields.contains { $0.value == "https://doi.org/10.1234/flow%2Bdata" }, entry.name)
        }
    }

    func testMITLibrarySearchUsesItsPublishedProxyRoute() throws {
        let entry = try XCTUnwrap(SurfLibraryDirectory.localMatches("MIT").first {
            $0.name == "MIT Massachusetts Institute of Technology"
        })
        let paper = ReferenceRecord(fields: ["doi": "10.1000/paper"])
        let url = try XCTUnwrap(SurfLibrary.address.accessURL(for: paper, customResolver: entry.url))
        XCTAssertEqual(url.host(), "libproxy.mit.edu")
        XCTAssertEqual(url.path(), "/login")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value,
                       "https://doi.org/10.1000/paper")
    }

    func testOpenAthensCatalogueFillsAnInstitutionRedirectorAndRetargetsIt() throws {
        let data = Data(#"{"results":[{"domain":"purdue.edu","name":"Purdue University Main Campus Libraries","redirectable":true},{"domain":"oops.example/path","name":"Invalid University","redirectable":true},{"domain":"gwu.edu","name":"Inactive branch (Inactive)","redirectable":true},{"domain":"other.edu","name":"Other University","redirectable":false}]}"#.utf8)
        let catalogue = try SurfLibraryDirectory.parseOpenAthens(data)
        let otherRoutes = [
            SurfLibraryDirectory.Entry(name: "Purdue University", url: "https://login.ezproxy.lib.purdue.edu/login?url=$@", country: nil),
            SurfLibraryDirectory.Entry(name: "Purdue University Fort Wayne", url: "https://ezproxy.library.pfw.edu/login?url=$@", country: nil),
            SurfLibraryDirectory.Entry(name: "Purdue University Global", url: "https://go.openathens.net/redirector/purdueglobal.edu", country: nil),
        ]
        let entry = try XCTUnwrap(SurfLibraryDirectory.rank(catalogue + otherRoutes, matching: "Purdue University").first)
        XCTAssertEqual(catalogue.count, 1)
        XCTAssertEqual(entry.connectionLabel, "OpenAthens")
        XCTAssertEqual(entry.url, "https://go.openathens.net/redirector/purdue.edu")
        let paper = ReferenceRecord(fields: ["doi": "10.1234/flow+data(2026)"])
        let url = try XCTUnwrap(SurfLibrary.address.accessURL(for: paper,
            customResolver: entry.url + "?url=https%3A%2F%2Fexample.org%2Fold"))
        XCTAssertEqual(url.host(), "go.openathens.net")
        XCTAssertEqual(url.path(), "/redirector/purdue.edu")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                       [.init(name: "url", value: "https://doi.org/10.1234/flow%2Bdata(2026)")])
        XCTAssertNil(SurfLibrary.address.accessURL(for: paper,
            customResolver: "https://go.openathens.net/redirector/a.example.edu/another"))
        XCTAssertFalse(SurfLibraryDirectory.localMatches("Aalto").isEmpty)
    }

    func testSurfDistinguishesFailedIdentifierSearchFromAnEmptyReply() async throws {
        let doi = "10.1234/paper"
        let paper = ReferenceRecord(fields: ["title": "Public paper", "doi": doi])
        let recovered = try await SurfSearch.firstIdentifierMatch([
            { throw URLError(.timedOut) }, { [] }, { [paper] },
        ], doi: doi)
        XCTAssertEqual(recovered?.id, paper.id)
        do {
            _ = try await SurfSearch.firstIdentifierMatch([{ [] }, { throw URLError(.timedOut) }], doi: doi)
            XCTFail("An unavailable source must not look like a missing DOI.")
        } catch { XCTAssertTrue(ReferencePDFResolver.isTransient(error)) }
        let missing = try await SurfSearch.firstIdentifierMatch([{ [] }, { [] }], doi: doi)
        XCTAssertNil(missing)
    }

    func testSurfRecognisesAnOpenPublishedVersionWithoutAnAccessIndex() throws {
        let data = Data(#"{"message":{"DOI":"10.1016/j.jaecs.2026.100580","type":"journal-article","title":["Joint PDF reconstruction"],"alternative-id":["S2666352X2600124X"],"license":[{"content-version":"tdm","URL":"https://www.elsevier.com/tdm/userlicense/1.0/","start":{"timestamp":0}},{"content-version":"vor","URL":"http://creativecommons.org/licenses/by/4.0/","start":{"timestamp":0}}]}}"#.utf8)
        let paper = try XCTUnwrap(ReferencePaperLookup.parseCrossref(data, single: true, surf: true).first)
        XCTAssertEqual(ReferencePublisherSource.openArticle(paper)?.absoluteString,
                       "https://www.sciencedirect.com/science/article/pii/S2666352X2600124X")
    }

    func testRepositoryTitleResultsPreferTheJournalArticleOverAnUncataloguedCopy() throws {
        let data = Data(#"{"results":[{"mainTitle":"Large-Eddy Simulation of Turbulent Combustion","type":"publication","pids":[{"scheme":"doi","value":"10.21236/ada448326"}],"instances":[{"type":"Report"}]},{"mainTitle":"LARGE-EDDY SIMULATION OF TURBULENT COMBUSTION","type":"publication","publicationDate":"2006-01-01","pids":[{"scheme":"doi","value":"10.1146/annurev.fluid.38.050304.092133"}],"instances":[{"type":"Article"}],"authors":[{"name":"Heinz","surname":"Pitsch"}],"container":{"name":"Annual Review of Fluid Mechanics"}}]}"#.utf8)
        let records = try ReferencePaperLookup.parseSurfOpenAIRE(data)
        let paper = try XCTUnwrap(SurfSearch.relevant(records, to: "Large-Eddy Simulation of Turbulent Combustion").first)
        XCTAssertEqual(paper.fields["doi"], "10.1146/annurev.fluid.38.050304.092133")
        XCTAssertEqual(paper.fields["journal"], "Annual Review of Fluid Mechanics")
        XCTAssertEqual(paper.year, "2006")
    }

    func testOpenAlexFindsAThesisWithoutADoi() throws {
        let data = Data(#"""
        {"results":[{"title":"Operationalizing Reliable Machine Learning: From Data Collection to Model Presentation",
          "type":"dissertation","doi":null,"publication_year":2025,
          "primary_location":{"landing_page_url":"https://hdl.handle.net/1721.1/164591"},
          "authorships":[{"author":{"display_name":"Example Author"}}]}]}
        """#.utf8)
        let result = try XCTUnwrap(ReferencePaperLookup.parseSurfOpenAlex(data).first)
        XCTAssertEqual(result.type, "thesis")
        XCTAssertEqual(result.fields["url"], "https://hdl.handle.net/1721.1/164591")
        XCTAssertNil(result.fields["doi"])
    }

    func testOpenAlexRecognisesRepositoryThesisUnderOtherType() throws {
        let data = Data(#"""
        {"results":[
          {"title":"Applications of machine learning","type":"other","doi":"https://doi.org/10.26267/unipi_dione/4543",
           "primary_location":{"raw_type":"Bachelor Dissertation","source":{"type":"repository"}}},
          {"title":"A doctoral thesis","type":"other","doi":null,
           "primary_location":{"raw_type":"Doctoral Thesis","source":{"type":"repository"},"landing_page_url":"https://example.org/thesis"}},
          {"title":"Dissertation abstract","type":"other","doi":null,
           "primary_location":{"raw_type":"Dissertation abstract","source":{"type":"repository"},"landing_page_url":"https://example.org/abstract"}},
          {"title":"Unverified type","type":"other","doi":null,
           "primary_location":{"raw_type":"Thesis","source":{"type":"journal"},"landing_page_url":"https://example.org/article"}}
        ]}
        """#.utf8)
        let results = try ReferencePaperLookup.parseSurfOpenAlex(data)
        XCTAssertEqual(results.map(\.type), ["thesis", "thesis"])
        XCTAssertEqual(results.map(\.title), ["Applications of machine learning", "A doctoral thesis"])
    }

    func testOpenAIREFindsThesesWithoutDOIsUsingPublicRepositoryLinks() throws {
        let data = Data(#"""
        {"results":[
          {"mainTitle":"A thesis on fluid dynamics","type":"publication","publicationDate":"2024-01-01",
           "authors":[{"name":"Alex","surname":"Example"}],"instances":[
             {"type":"Bachelor thesis","accessRight":{"label":"OPEN"},
              "urls":["http://repository.example.org/record/123"]}]},
          {"mainTitle":"Unsafe thesis","type":"publication","instances":[
             {"type":"Master thesis","urls":["https://127.0.0.1/record", "https://repository.example.org/file.pdf?token=secret"]}]},
          {"mainTitle":"Unidentified article","type":"publication","instances":[
             {"type":"Article","urls":["https://repository.example.org/article"]}]}
        ]}
        """#.utf8)
        let records = try ReferencePaperLookup.parseSurfOpenAIRE(data)
        let thesis = try XCTUnwrap(records.first)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(thesis.type, "thesis")
        XCTAssertEqual(SurfSearch.kindLabel(thesis), "Thesis")
        XCTAssertEqual(thesis.fields["url"], "https://repository.example.org/record/123")
        XCTAssertEqual(thesis.fields["author"], "Example, Alex")
        XCTAssertEqual(thesis.year, "2024")
        XCTAssertNil(thesis.fields["doi"])
    }

    func testLiveOpenAIREFindsAThesisWithoutADoi() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_SURF_OPENAIRE_LIVE"] == "1" else {
            throw XCTSkip("Set REMILE_SURF_OPENAIRE_LIVE to verify a public thesis record.")
        }
        let title = "Advanced PINN Integration with Multiple PINN Methods"
        let records = try await ReferencePaperLookup.searchOpenAIRE(title, deadline: Date().addingTimeInterval(15))
        let thesis = try XCTUnwrap(SurfSearch.relevant(records, to: title).first)
        XCTAssertEqual(thesis.type, "thesis")
        XCTAssertTrue(thesis.displayAuthors.contains("Kang"))
        XCTAssertEqual(thesis.year, "2024")
        XCTAssertEqual(URL(string: thesis.fields["url"] ?? "")?.host, "urn.kb.se")
    }

    @MainActor func testLiveThesisSearchKeepsItsEarlyResult() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_SURF_OPENAIRE_LIVE"] == "1" else {
            throw XCTSkip("Set REMILE_SURF_OPENAIRE_LIVE to check thesis search.")
        }
        let title = "Advanced PINN Integration with Multiple PINN Methods"
        var updates: [[ReferenceRecord]] = []
        let results = try await ReferencePaperLookup.surfSearch(title, deadline: Date().addingTimeInterval(20), onResults: {
            updates.append($0)
        })
        XCTAssertTrue(updates.contains { $0.contains { $0.title == title } })
        XCTAssertTrue(results.contains { $0.record.title == title })
    }

    @MainActor func testLiveThesisSearchAcrossRepositories() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_SURF_OPENAIRE_LIVE"] == "1" else {
            throw XCTSkip("Set REMILE_SURF_OPENAIRE_LIVE to check thesis discovery.")
        }
        for title in [
            "Turbulent partially premixed combustion: DNS analysis and RANS simulation",
            "Large-Scale Algorithms for Machine Learning: Efficiency, Estimation Errors, and Beyond",
            "Automated and verified deep learning",
            "Operationalizing Reliable Machine Learning: From Data Collection to Model Presentation",
        ] {
            let results = try await ReferencePaperLookup.surfSearch(title, deadline: Date().addingTimeInterval(20))
            XCTAssertTrue(results.contains { $0.record.title.caseInsensitiveCompare(title) == .orderedSame }, title)
        }
    }

    @MainActor func testLiveThesisKeepsAUsableSourceWhenPDFLookupFails() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_SURF_OPENAIRE_LIVE"] == "1" else {
            throw XCTSkip("Set REMILE_SURF_OPENAIRE_LIVE to check the public thesis route.")
        }
        let title = "Advanced PINN Integration with Multiple PINN Methods"
        let records = try await ReferencePaperLookup.searchOpenAIRE(title, deadline: Date().addingTimeInterval(15))
        let thesis = try XCTUnwrap(SurfSearch.relevant(records, to: title).first)
        do {
            let found = try await SurfDownloadTray.resolvePublic(thesis)
            XCTAssertTrue(try ReferencePDFResolver.validate(found.data, for: thesis))
        } catch let action as ReferencePDFResolver.BrowserPDF {
            XCTAssertEqual(action.article.host, "urn.kb.se")
            XCTAssertNil(action.directPDF)
            XCTAssertEqual(SurfDownloadTray.status(for: action), .browser(action))
        }
    }

    func testLiveConferenceSearchFindsAndDownloadsPaper() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_LIVE_CONFERENCE"] == "1" else {
            throw XCTSkip("Set REMILE_LIVE_CONFERENCE to run the public search check.")
        }
        let title = "Wasserstein Generative Adversarial Networks"
        let papers = try await ReferencePaperLookup.surfSearch(title, deadline: Date().addingTimeInterval(20))
        let paper = try XCTUnwrap(papers.first?.record)
        XCTAssertEqual(paper.title, title)
        XCTAssertTrue(paper.displayContributors.contains("Arjovsky"))
        let found = try await SurfDownloadTray.resolvePublic(paper)
        XCTAssertTrue(try ReferencePDFResolver.validate(found.data, for: paper))
    }

    func testLiveConferenceLandingFindsPublicPDF() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_LIVE_CONFERENCE"] == "1" else {
            throw XCTSkip("Set REMILE_LIVE_CONFERENCE to run the public landing page check.")
        }
        let title = "Wasserstein Generative Adversarial Networks"
        let paper = ReferenceRecord(type: "inproceedings", fields: ["title": title])
        let url = try XCTUnwrap(URL(string: "https://proceedings.mlr.press/v70/arjovsky17a.html"))
        let (_, found) = try await ReferencePDFResolver.fromLink(url, target: paper)
        let pdf = try XCTUnwrap(found)
        XCTAssertEqual(pdf.source.host, "proceedings.mlr.press")
        XCTAssertTrue(pdf.data.starts(with: Data("%PDF-".utf8)))
    }

    func testSurfExtractsDOIFromPublisherURLWithoutTrackingParameters() {
        let input = "https://publisher.example.org/doi/10.1000/example?tracking=abc"
        XCTAssertEqual(SurfSearch.doiIdentifier(input), "10.1000/example")
        XCTAssertEqual(SurfSearch.doiIdentifier("https://doi.org/10.1000/example?source=copy"), "10.1000/example")
        XCTAssertEqual(SurfSearch.doiIdentifier("10.1016/0360-1285(85)90002-4"), "10.1016/0360-1285(85)90002-4")
        XCTAssertEqual(SurfSearch.doiIdentifier("A paper about 10.1000/example"), "a paper about 10.1000/example")
    }

    func testLiveEuropePMCTitleSearchFindsArchiveCopy() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_LIVE_EUROPE_PMC"] == "1" else {
            throw XCTSkip("Set REMILE_LIVE_EUROPE_PMC to check Europe PMC.")
        }
        let title = "Sharing detailed research data is associated with increased citation rate"
        let records = try await ReferencePaperLookup.searchEuropePMC(title, deadline: Date().addingTimeInterval(15))
        let paper = try XCTUnwrap(records.first { $0.fields["doi"] == "10.1371/journal.pone.0000308" })
        XCTAssertEqual(paper.fields["pmcid"], "PMC1817752")
        let found = try await SurfDownloadTray.resolvePublic(paper)
        XCTAssertTrue(try ReferencePDFResolver.validate(found.data, for: paper))
    }

    func testEuropePMCSearchPreservesDOIAndArchiveIdentity() throws {
        let data = Data(#"{"resultList":{"result":[{"title":"A biomedical article.","doi":"10.1234/example","pmcid":"PMC1234","pubYear":"2024","authorList":{"author":[{"fullName":"Jane Doe"}]}},{"title":"Unidentified","source":"MED"},{"title":"A preprint","pmcid":"PMC999","source":"PPR"}]}}"#.utf8)
        let records = try ReferencePaperLookup.parseSurfEuropePMC(data)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records[0].fields["doi"], "10.1234/example")
        XCTAssertEqual(records[0].fields["pmcid"], "PMC1234")
        XCTAssertEqual(records[0].authors, "Jane Doe")
        XCTAssertEqual(records[1].fields["entrysubtype"], "preprint")
    }

    func testDBLPIncludesDOILessConferencePaperAndRejectsUnsafeLinks() throws {
        let data = Data(#"{"result":{"hits":{"hit":[{"info":{"title":"A conference paper.","type":"Conference and Workshop Papers","year":"2017","authors":{"author":[{"text":"First Author"},{"text":"Second Author"}]},"ee":"http://proceedings.example.org/paper.html"}},{"info":{"title":"Unsafe","type":"Journal Articles","ee":"http://127.0.0.1/paper"}}]}}}"#.utf8)
        let records = try ReferencePaperLookup.parseSurfDBLP(data)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.title, "A conference paper")
        XCTAssertEqual(records.first?.type, "inproceedings")
        XCTAssertEqual(records.first?.fields["url"], "https://proceedings.example.org/paper.html")
        XCTAssertEqual(records.first?.fields["author"], "First Author and Second Author")
    }

    func testProceedingsMatchRequiresUniqueTitleYearAndAuthor() {
        var paper = ReferenceRecord(type: "article", fields: ["title": "Learning from turbulent simulations",
                                    "year": "2021", "author": "Jones, Anna"])
        var hit = paper
        hit.type = "inproceedings"
        hit.fields["author"] = "Anna Jones"
        XCTAssertNotNil(ReferencePaperLookup.proceedingsMatch(paper, in: [hit]))
        XCTAssertNil(ReferencePaperLookup.proceedingsMatch(paper, in: [hit, hit]))
        paper.fields["year"] = "2024"
        XCTAssertNil(ReferencePaperLookup.proceedingsMatch(paper, in: [hit]))
        hit.fields["year"] = "2024"
        hit.fields["author"] = "Smith, John"
        XCTAssertNil(ReferencePaperLookup.proceedingsMatch(paper, in: [hit]))
    }

    func testNVARequiresPublicDownloadRightsMatchingDOIAndSafeAlias() throws {
        let id = "0123456789ab-" + UUID().uuidString
        let file = UUID().uuidString
        let root = "https://api.nva.unit.no/publication/"
        let publication = try XCTUnwrap(ReferenceNVAOpenAccess.publication("pmh:" + root + id))
        XCTAssertNil(ReferenceNVAOpenAccess.publication("pmh:" + root + id + "/extra"))
        let record = """
        {"identifier":"\(id)","status":"PUBLISHED","entityDescription":{"reference":{"doi":"https://doi.org/10.1000/paper"}},
         "associatedArtifacts":[{"type":"OpenFile","mimeType":"application/pdf","size":300000,"publisherVersion":"AcceptedVersion",
         "allowedOperations":["download"],"identifier":"\(file)"}]}
        """
        let data = Data(record.utf8)
        let copy = try ReferenceNVAOpenAccess.file(data, publication: publication, doi: "10.1000/paper")
        XCTAssertEqual(copy?.version, "Accepted manuscript")
        XCTAssertEqual(copy?.id, file)
        XCTAssertNil(try ReferenceNVAOpenAccess.file(data, publication: publication, doi: "10.1000/other"))
        for token in ["download", "OpenFile", "PUBLISHED"] {
            let restricted = Data(record.replacingOccurrences(of: token, with: "restricted").utf8)
            XCTAssertNil(try ReferenceNVAOpenAccess.file(restricted, publication: publication, doi: "10.1000/paper"))
        }
        let alias = root + "file/" + id
        let response = #"{"fileIdentifier":"\#(file)","type":"PresignedUriResponse","alias":"\#(alias)"}"#
        XCTAssertEqual(try ReferenceNVAOpenAccess.alias(Data(response.utf8), id: file)?.absoluteString, alias)
        XCTAssertNil(try ReferenceNVAOpenAccess.alias(Data(response.utf8), id: "other"))
        let external = response.replacingOccurrences(of: "api.nva.unit.no", with: "other.example.org")
        XCTAssertNil(try ReferenceNVAOpenAccess.alias(Data(external.utf8), id: file))
    }

    func testOpenAlexKeepsConferencePaperWithoutDOIWhenPublicLandingExists() throws {
        let data = Data(#"{"results":[{"type":"conference-paper","title":"A conference paper","doi":null,"primary_location":{"landing_page_url":"https://proceedings.example.org/paper"}},{"type":"article","title":"Unsafe","doi":null,"primary_location":{"landing_page_url":"http://127.0.0.1/paper"}}]}"#.utf8)
        let records = try ReferencePaperLookup.parseSurfOpenAlex(data)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.type, "inproceedings")
        XCTAssertEqual(records.first?.fields["url"], "https://proceedings.example.org/paper")
        XCTAssertNil(records.first?.fields["doi"])
    }

    func testLiveUnpaywallFindsAndVerifiesLinkedPreprint() async throws {
        guard let email = ProcessInfo.processInfo.environment["REMILE_UNPAYWALL_TEST_EMAIL"], !email.isEmpty else {
            throw XCTSkip("Set REMILE_UNPAYWALL_TEST_EMAIL to check Unpaywall.")
        }
        let doi = "10.1080/13647830.2025.2492571"
        let paper = ReferenceRecord(type: "article", fields: [
            "doi": doi,
            "title": "On-the-fly reduced-order modelling of the filter density function with time-dependent subspaces",
        ])
        let candidates = try await ReferencePaperLookup.unpaywallPDFs(doi, email: email, deadline: Date().addingTimeInterval(15))
        XCTAssertTrue(candidates.contains { $0.relatedArchiveID == "2503.18271" })
        let found = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true,
            locations: { _, _ in [] }, preserveTransientFailure: true, fallbackLocations: { _, _ in candidates })
        XCTAssertEqual(found.source.host, "arxiv.org")
        XCTAssertTrue(found.isPreprint)
    }

    func testLiveUnpaywallFindsAndVerifiesDSpaceCopy() async throws {
        guard let email = ProcessInfo.processInfo.environment["REMILE_UNPAYWALL_TEST_EMAIL"], !email.isEmpty else {
            throw XCTSkip("Set REMILE_UNPAYWALL_TEST_EMAIL to check Unpaywall.")
        }
        let doi = "10.1016/j.combustflame.2023.112916"
        let record = ReferenceRecord(type: "article", fields: ["doi": doi,
            "title": "A pairwise mixing model with kernel constraint and its appraisal in transported PDF simulations of ethylene flames"])
        let candidates = try await ReferencePaperLookup.unpaywallPDFs(doi, email: email, deadline: Date().addingTimeInterval(15))
        let found = try await ReferencePDFResolver.resolve(record, preferOpenAccessIndex: true,
            locations: { _, _ in [] }, preserveTransientFailure: true, fallbackLocations: { _, _ in candidates })
        XCTAssertEqual(found.source.host, "unsworks.unsw.edu.au")
        XCTAssertTrue(try ReferencePDFResolver.validate(found.data, for: record))
    }

    func testDSpaceFallbackAcceptsOnlyPublicBitstreamDownloadURLs() throws {
        let id = "6d5633fe-1629-484b-9c7c-0b4f0fbc19ff"
        let download = try XCTUnwrap(URL(string: "https://repository.example.org/bitstreams/\(id)/download"))
        XCTAssertEqual(ReferencePDFResolver.dspaceContentURL(download)?.absoluteString,
                       "https://repository.example.org/server/api/core/bitstreams/\(id)/content")
        for path in ["/bitstreams/not-a-uuid/download", "/item/\(id)/download", "/bitstreams/\(id)/download?token=abc"] {
            XCTAssertNil(ReferencePDFResolver.dspaceContentURL(try XCTUnwrap(URL(string: "https://repository.example.org" + path))))
        }
        XCTAssertNil(ReferencePDFResolver.dspaceContentURL(try XCTUnwrap(URL(string: "https://127.0.0.1/bitstreams/\(id)/download"))))
    }

    func testUnpaywallRequiresMatchingDOIAndPublicURLs() throws {
        let data = Data(#"{"doi":"10.1000/article","is_oa":true,"best_oa_location":{"url_for_pdf":"http://arxiv.org/pdf/2503.18271","version":"submittedVersion"},"oa_locations":[{"url_for_pdf":"https://127.0.0.1/private.pdf"},{"url_for_landing_page":"https://repository.example.org/item"}]}"#.utf8)
        let results = try ReferencePDFResolver.parseUnpaywallLocations(data, doi: "10.1000/article")
        XCTAssertEqual(results.map { $0.url.absoluteString },
                       ["https://arxiv.org/pdf/2503.18271", "https://repository.example.org/item"])
        XCTAssertEqual(results[0].relatedArchiveID, "2503.18271")
        XCTAssertEqual(results[0].version, "Preprint")
        XCTAssertTrue(results[0].isPublicPDF)
        XCTAssertFalse(results[1].isPublicPDF)
        XCTAssertTrue(try ReferencePDFResolver.parseUnpaywallLocations(data, doi: "10.1000/other").isEmpty)
    }

    func testOpenWorkCanInspectRepositoryLandingWithoutAnOpenFlag() throws {
        let data = Data(#"{"locations":[{"is_oa":true,"pdf_url":"https://publisher.example.org/article.pdf"},{"is_oa":false,"source":{"type":"repository"},"landing_page_url":"https://repository.example.org/article"}]}"#.utf8)
        let candidates = try ReferencePDFResolver.parseLocations(data)
        XCTAssertEqual(candidates.map { $0.url.absoluteString },
                       ["https://publisher.example.org/article.pdf", "https://repository.example.org/article"])
        XCTAssertFalse(candidates[1].isPublicPDF)
    }

    func testOpenAlexUpgradesPublicHTTPRepositoryLinks() throws {
        let data = Data(#"{"locations":[{"is_oa":true,"landing_page_url":"http://hdl.handle.net/2013/ULB-DIPOT:oai:dipot.ulb.ac.be:2013/315373"},{"is_oa":true,"landing_page_url":"https://hdl.handle.net/2013/ULB-DIPOT:oai:dipot.ulb.ac.be:2013/315373"},{"is_oa":true,"pdf_url":"http://127.0.0.1/private.pdf"}]}"#.utf8)
        let candidates = try ReferencePDFResolver.parseLocations(data)
        XCTAssertEqual(candidates.map { $0.url.absoluteString },
                       ["https://hdl.handle.net/2013/ULB-DIPOT:oai:dipot.ulb.ac.be:2013/315373"])
        XCTAssertFalse(candidates[0].isPublicPDF)
    }

    func testLandingUpgradesPublicPDFMetadataToHTTPS() throws {
        let html = Data(#"<meta name="citation_pdf_url" content="http://repository.example.org/fulltext.pdf"><meta property="og:pdf" content="/copy.pdf">"#.utf8)
        let base = try XCTUnwrap(URL(string: "https://repository.example.org/article"))
        let links = ReferencePaperLookup.landing(html, base: base, includeReference: false).pdfs
        XCTAssertEqual(links.map(\.absoluteString), ["https://repository.example.org/fulltext.pdf", "https://repository.example.org/copy.pdf"])
    }

    func testExactTitlePrefersNamedBookOverAnonymousDataset() {
        let dataset = ReferenceRecord(type: "dataset", fields: ["title": "Turbulent combustion"])
        let book = ReferenceRecord(type: "book", fields: ["title": "Turbulent combustion", "author": "Peters, Norbert"])
        XCTAssertEqual(SurfSearch.relevant([dataset, book], to: "Turbulent combustion").first?.id, book.id)
    }

    func testExactBookPrecedesSameTitleArticleAndBookMainTitleMatchesSubtitle() {
        let review = ReferenceRecord(type: "article", fields: [
            "title": "Turbulent combustion", "author": "Reviewer, A", "journal": "Fluid Mechanics",
        ])
        let book = ReferenceRecord(type: "book", fields: [
            "title": "Turbulent combustion", "author": "Peters, Norbert",
        ])
        XCTAssertEqual(SurfSearch.relevant([review, book], to: "Turbulent combustion").map(\.id),
                       [book.id, review.id])
        XCTAssertEqual(SurfSearch.relevant([book], to: "Turbulent combustion: an introduction").first?.id, book.id)
        XCTAssertTrue(SurfSearch.relevant([book], to: "Turbulent flows: an introduction").isEmpty)
    }

    func testSurfMatchesClippedAndJoinedWordsInImportedTitles() throws {
        let berger = ReferenceRecord(type: "article", fields: [
            "title": "LES combustion model for premixed turbulent hydrogen flames with thermodiffusive instabilities: a priori and a posteriori analysis",
        ])
        let porcarelli = ReferenceRecord(type: "article", fields: [
            "title": "Assessment of tabulated-chemistry models for lean premixed strained hydrogen flames with low-dimensional manifolds",
        ])
        let joined = "LES combustion model for premixed turbulent hydrogen flames with thermodiﬀusive instabilities: aprioriand a posteriori analysis"
        let clipped = "Assessment of tabulated-chemistry models for lean premixed strained hydrogen flames with low-dimensi"
        XCTAssertEqual(SurfSearch.relevant([porcarelli, berger], to: joined).map(\.id), [berger.id])
        XCTAssertEqual(SurfSearch.relevant([berger, porcarelli], to: clipped).map(\.id), [porcarelli.id])
        XCTAssertTrue(SurfSearch.relevant([porcarelli], to: clipped.replacingOccurrences(of: "low-", with: "high-")).isEmpty)
        XCTAssertTrue(SurfSearch.relevant([porcarelli], to: "tabulated chemi").isEmpty)
        XCTAssertEqual(SurfSearch.discoveryTitleQuery(joined),
                       "les combustion model for premixed turbulent hydrogen flames with thermodiffusive instabilities")
        XCTAssertTrue(SurfSearch.discoveryTitleQuery(clipped).hasSuffix("hydrogen flames with low"))
    }

    func testSurfUsesPublicationDOIRatherThanDroppingAMergedRepositoryRecord() throws {
        let data = Data(#"""
        {"results":[
          {"mainTitle":"Application of machine learning for filtered density function closure in MILD combustion",
           "type":"publication","container":{"name":"Combustion and Flame"},
           "pids":[{"scheme":"doi","value":"10.17863/cam.59086"},{"scheme":"doi","value":"10.1016/j.combustflame.2020.10.043"}],
           "instances":[
             {"type":"Article","collectedFrom":{"value":"Datacite"},"urls":["https://doi.org/10.17863/cam.59086"]},
             {"type":"Article","collectedFrom":{"value":"Crossref"},"urls":["https://doi.org/10.1016/j.combustflame.2020.10.043"]}]},
          {"mainTitle":"A Priori Analysis on Deep Learning of Filtered Reaction Rate",
           "type":"publication","container":{"name":"Flow, Turbulence and Combustion"},
           "pids":[{"scheme":"doi","value":"10.21203/rs.3.rs-1032753/v1"},{"scheme":"doi","value":"10.1007/s10494-022-00330-0"}],
           "instances":[
             {"type":"Article","collectedFrom":{"value":"Crossref"},"hostedBy":{"value":"Unknown Repository"},
              "urls":["https://doi.org/10.21203/rs.3.rs-1032753/v1"]},
             {"type":"Article","collectedFrom":{"value":"Crossref"},"hostedBy":{"value":"Flow Turbulence and Combustion"},
              "urls":["https://doi.org/10.1007/s10494-022-00330-0"]}]},
          {"mainTitle":"Unresolved record with two DOIs","type":"publication",
           "pids":[{"scheme":"doi","value":"10.1234/one"},{"scheme":"doi","value":"10.1234/two"}],
           "instances":[{"type":"Article","collectedFrom":{"value":"Crossref"},"urls":["https://doi.org/10.1234/other"]}]}
        ]}
        """#.utf8)
        let records = try ReferencePaperLookup.parseSurfOpenAIRE(data)
        let article = try XCTUnwrap(records.first)
        XCTAssertEqual(records.compactMap { $0.fields["doi"] },
                       ["10.1016/j.combustflame.2020.10.043", "10.1007/s10494-022-00330-0"])
        XCTAssertEqual(SurfSearch.kindLabel(article), "Journal article")
    }

    func testSurfKeepsPublicScienceDirectPDFAsABrowserAction() async throws {
        let data = Data(#"{"locations":[{"is_oa":true,"pdf_url":"https://www.sciencedirect.com/science/article/pii/S2666352X2600124X/pdf"}]}"#.utf8)
        let candidates = try ReferencePDFResolver.parseLocations(data)
        XCTAssertTrue(try XCTUnwrap(candidates.first).isPublicPDF)
        let paper = ReferenceRecord(fields: ["doi": "10.1016/j.jaecs.2026.100580"])
        do {
            _ = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true,
                load: { url, _ in
                    XCTAssertNotEqual(url.host(), "www.sciencedirect.com")
                    throw ReferenceFailure("No direct PDF.")
                }, locations: { _, _ in candidates }, preserveTransientFailure: true)
            XCTFail("Expected a browser action.")
        } catch let action as ReferencePDFResolver.BrowserPDF {
            XCTAssertEqual(action.article.absoluteString, "https://www.sciencedirect.com/science/article/pii/S2666352X2600124X")
            XCTAssertEqual(action.actionTitle, "Open PDF")
            XCTAssertEqual(action.actionURL.absoluteString, "https://www.sciencedirect.com/science/article/pii/S2666352X2600124X/pdf")
            let articleOnly = ReferencePDFResolver.BrowserPDF(article: action.article)
            XCTAssertEqual(articleOnly.actionTitle, "Open source")
            XCTAssertEqual(articleOnly.actionURL, action.article)
        }
    }

    @MainActor
    func testTrayCanPrepareAThirdPDFWhileTwoSourcesWait() async throws {
        let suite = "SurfTests.parallelTray." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = ReferenceRecord(fields: ["title": "First source"])
        let second = ReferenceRecord(fields: ["title": "Second source"])
        let ready = ReferenceRecord(fields: ["title": "Ready"])
        let firstWait = AsyncStream<Void>.makeStream()
        let secondWait = AsyncStream<Void>.makeStream()
        defer { firstWait.continuation.finish(); secondWait.continuation.finish() }
        let source = try XCTUnwrap(URL(string: "https://example.org/copy.pdf"))
        let tray = SurfDownloadTray(defaults: defaults) { paper in
            if paper.id != ready.id {
                let pending = paper.id == first.id ? firstWait.stream : secondWait.stream
                for await _ in pending {}
                throw URLError(.timedOut)
            }
            return .init(data: Data([1]), source: source, version: "Published version")
        }
        let selection = tray.add([first, second, ready])
        defer { for id in selection { tray.remove(id) } }
        tray.checkQueued()
        for _ in 0..<50 {
            if tray.item(for: ready)?.isReady == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(tray.item(for: first)?.status, .checking)
        XCTAssertEqual(tray.item(for: second)?.status, .checking)
        XCTAssertEqual(tray.item(for: ready)?.isReady, true)
    }

    @MainActor
    func testLibraryCanOpenDuringCheckWithoutLateResultReplacingIt() async throws {
        let suite = "SurfTests.libraryDuringCheck." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let paper = ReferenceRecord(fields: ["title": "Waiting paper"])
        let waiting = AsyncStream<Void>.makeStream()
        defer { waiting.continuation.finish() }
        let source = try XCTUnwrap(URL(string: "https://example.org/copy.pdf"))
        let tray = SurfDownloadTray(defaults: defaults) { _ in
            for await _ in waiting.stream {}
            return .init(data: Data([1]), source: source, version: "Public PDF")
        }
        let id = tray.add(paper)
        defer { tray.remove(id) }
        tray.checkQueued()
        for _ in 0..<50 {
            if tray.item(for: paper)?.status == .checking { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(tray.item(for: paper)?.status, .checking)
        tray.useLibraryWhileChecking(id)
        XCTAssertEqual(tray.item(for: paper)?.status, .library)
        waiting.continuation.finish()
        for _ in 0..<50 {
            if !tray.checking { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(tray.checking)
        XCTAssertEqual(tray.item(for: paper)?.status, .library)
    }

    @MainActor
    func testOpeningLibraryCancelsTheActivePDFRequest() async throws {
        let suite = "SurfTests.cancelPublicCheck." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cancelled = expectation(description: "The active PDF request is cancelled")
        let paper = ReferenceRecord(fields: ["title": "Waiting paper"])
        let tray = SurfDownloadTray(defaults: defaults) { _ in
            do { try await Task.sleep(for: .seconds(60)) }
            catch { cancelled.fulfill(); throw error }
            throw URLError(.timedOut)
        }
        let id = tray.add(paper)
        defer { tray.remove(id) }
        tray.checkQueued()
        let deadline = Date().addingTimeInterval(5)
        while !tray.isCheckingPublicPDF(id) && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(tray.isCheckingPublicPDF(id))
        tray.useLibraryWhileChecking(id)
        await fulfillment(of: [cancelled], timeout: 2)
        while tray.checking && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(tray.checking)
        XCTAssertEqual(tray.item(for: paper)?.status, .library)
    }

    @MainActor
    func testAaltoBatchKeepsPublicResultsFromOverwritingItsItems() async throws {
        let suite = "SurfTests.aaltoBatch." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let waiting = AsyncStream<Void>.makeStream()
        defer { waiting.continuation.finish() }
        let source = try XCTUnwrap(URL(string: "https://example.org/copy.pdf"))
        let tray = SurfDownloadTray(defaults: defaults) { _ in
            for await _ in waiting.stream {}
            return .init(data: Data([1]), source: source, version: "Public PDF")
        }
        let first = ReferenceRecord(fields: ["title": "First", "doi": "10.1000/first"])
        let second = ReferenceRecord(fields: ["title": "Second", "doi": "10.1000/second"])
        let firstID = tray.add(first)
        tray.checkQueued()
        for _ in 0..<50 {
            if tray.item(for: first)?.status == .checking { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(tray.item(for: first)?.status, .checking)
        let secondID = tray.add(second)
        let browserPaper = ReferenceRecord(fields: ["title": "Browser", "doi": "10.1000/browser"])
        let browserID = tray.add(browserPaper)
        let route = ReferencePDFResolver.BrowserPDF(article: source, directPDF: source)
        tray.recordMissingPDF(browserID, error: route)
        let retryPaper = ReferenceRecord(fields: ["title": "Retry", "doi": "10.1000/retry"])
        let retryID = tray.add(retryPaper)
        tray.recordMissingPDF(retryID, error: ReferenceFailure("Unavailable"))
        tray.recordAaltoFailure(retryID, error: ReferenceFailure("Earlier failure."))
        let prepared = tray.prepareAaltoBatch([firstID, secondID, browserID, retryID])
        XCTAssertEqual(Set(prepared.map(\.id)), [firstID, secondID, browserID, retryID])
        XCTAssertEqual(tray.item(for: first)?.status, .retry)
        XCTAssertEqual(tray.item(for: second)?.status, .retry)
        XCTAssertEqual(tray.item(for: second)?.issue, SurfDownloadTray.aaltoCheckingMessage)
        XCTAssertEqual(tray.item(for: browserPaper)?.status, .browser(route))
        XCTAssertEqual(tray.item(for: retryPaper)?.issue, "Earlier failure.")
        waiting.continuation.finish()
        for _ in 0..<50 {
            if !tray.checking { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(tray.checking)
        XCTAssertEqual(tray.item(for: first)?.status, .retry)
        try await tray.receiveBrowserPDF(.init(data: Data([2]), source: source, version: "Aalto"), for: firstID)
        tray.recordAaltoFailure(secondID, error: ReferenceFailure("PDF unavailable."))
        tray.recordAaltoFailure(firstID, error: ReferenceFailure("Late failure."))
        XCTAssertTrue(tray.item(for: first)?.isReady == true)
        XCTAssertEqual(tray.item(for: second)?.status, .retry)
        XCTAssertEqual(tray.item(for: second)?.issue, "PDF unavailable.")
        tray.recordAaltoFailure(browserID, error: ReferenceFailure("PDF unavailable."))
        XCTAssertEqual(tray.item(for: browserPaper)?.status, .browser(route))
        XCTAssertEqual(tray.item(for: browserPaper)?.issue, "PDF unavailable.")
        tray.stopAaltoBatch([secondID, retryID])
        XCTAssertEqual(tray.item(for: second)?.issue, "PDF unavailable.")
        XCTAssertEqual(tray.item(for: retryPaper)?.issue, "Earlier failure.")
        tray.remove(firstID)
        tray.remove(secondID)
        tray.remove(browserID)
        tray.remove(retryID)
    }

    @MainActor
    func testAaltoBatchCancellationRestoresRetryMessage() throws {
        let suite = "SurfTests.aaltoCancel." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tray = SurfDownloadTray(defaults: defaults)
        let paper = ReferenceRecord(fields: ["title": "Pending", "doi": "10.1000/pending"])
        let id = tray.add(paper)
        _ = tray.prepareAaltoBatch([id])
        XCTAssertEqual(tray.item(for: paper)?.issue, SurfDownloadTray.aaltoCheckingMessage)
        tray.stopAaltoBatch([id])
        XCTAssertEqual(tray.item(for: paper)?.issue, "PDF check stopped. Try again.")
        _ = tray.prepareAaltoBatch([id])
        XCTAssertEqual(tray.item(for: paper)?.status, .retry)
        XCTAssertEqual(tray.item(for: paper)?.issue, SurfDownloadTray.aaltoCheckingMessage)
    }

    func testChromePDFCandidatesStayOnAuthenticatedPublisher() throws {
        let page = try XCTUnwrap(URL(string: "https://journals-example-org.aalto-libproxy.idm.oclc.org/article"))
        let matches = SurfChromeSession.pdfCandidates(
            declared: ["https://journals.example.org/reader/43?format=pdf", "/reader/43?format=pdf",
                       "https://unrelated.example.net/paper.pdf", "http://journals.example.org/paper.pdf"],
            paths: ["/policies/access.pdf", "/reader/pdf/10.1000%2Farticle"],
            on: page, doi: "10.1000/article")
        XCTAssertEqual(matches.map(\.absoluteString), [
            "https://journals-example-org.aalto-libproxy.idm.oclc.org/reader/43?format=pdf",
            "https://journals-example-org.aalto-libproxy.idm.oclc.org/reader/pdf/10.1000%2Farticle"
        ])
    }

    func testChromePDFDownloadRequiresARecordedPublicRedirect() throws {
        let article = try XCTUnwrap(URL(string: "https://pubs-aip-org.aalto-libproxy.idm.oclc.org/article"))
        let pdf = try XCTUnwrap(URL(string: "https://pubs-aip-org.aalto-libproxy.idm.oclc.org/article.pdf"))
        let delivered = try XCTUnwrap(URL(string: "https://watermark02.silverchair.com/paper.pdf?token=sample"))
        let unrelated = try XCTUnwrap(URL(string: "https://other.example/paper.pdf"))
        let unsafe = try XCTUnwrap(URL(string: "http://other.example/paper.pdf"))
        var navigation = SurfChromeSession.PDFNavigation(article: article, destination: pdf, frameID: "main")
        XCTAssertFalse(navigation.permitsDownload(delivered, frameID: "main"))
        navigation.receiveRedirect(from: pdf, to: delivered, frameID: "child", status: 302)
        XCTAssertFalse(navigation.permitsDownload(delivered, frameID: "main"))
        navigation.receiveRedirect(from: pdf, to: unsafe, frameID: "main", status: 302)
        XCTAssertFalse(navigation.permitsDownload(unsafe, frameID: "main"))
        navigation.receiveRedirect(from: pdf, to: delivered, frameID: "main", status: 302)
        XCTAssertTrue(navigation.permitsDownload(delivered, frameID: "main"))
        XCTAssertFalse(navigation.permitsDownload(unrelated, frameID: "main"))
        XCTAssertFalse(navigation.permitsDownload(delivered, frameID: "child"))
    }

    func testChromePDFNavigationAcceptsOnlyTrustedSameOriginScriptTransitions() throws {
        let article = try XCTUnwrap(URL(string: "https://publisher.example/article"))
        let viewer = try XCTUnwrap(URL(string: "https://publisher.example/viewer"))
        let pdf = try XCTUnwrap(URL(string: "https://publisher.example/paper.pdf?token=sample"))
        let otherHost = try XCTUnwrap(URL(string: "https://other.example/paper.pdf"))
        let untrusted = try XCTUnwrap(URL(string: "https://publisher.example/untrusted"))
        var navigation = SurfChromeSession.PDFNavigation(article: article, destination: viewer, frameID: "main")
        navigation.receiveScriptNavigation(from: viewer, to: pdf, frameID: "main")
        XCTAssertFalse(navigation.permitsDownload(pdf, frameID: "main"))
        navigation.receiveDocument(at: viewer, frameID: "main", status: 200, mimeType: "text/html")
        navigation.receiveScriptNavigation(from: untrusted, to: pdf, frameID: "main")
        navigation.receiveScriptNavigation(from: viewer, to: pdf, frameID: "child")
        navigation.receiveScriptNavigation(from: viewer, to: otherHost, frameID: "main")
        XCTAssertFalse(navigation.permitsDownload(pdf, frameID: "main"))
        XCTAssertFalse(navigation.permitsDownload(otherHost, frameID: "main"))
        navigation.receiveScriptNavigation(from: viewer, to: pdf, frameID: "main")
        XCTAssertTrue(navigation.permitsDownload(pdf, frameID: "main"))
        XCTAssertFalse(navigation.permitsDownload(pdf, frameID: "child"))
    }

    func testChromePDFNavigationDetectsReturnToArticle() throws {
        let article = try XCTUnwrap(URL(string: "https://journals.example.org/article/123"))
        let pdf = try XCTUnwrap(URL(string: "https://journals.example.org/article/123?download=1"))
        var navigation = SurfChromeSession.PDFNavigation(article: article, destination: pdf, frameID: "main")
        navigation.receiveRedirect(from: pdf, to: article, frameID: "child", status: 302)
        XCTAssertFalse(navigation.returnedToArticle)
        navigation.receiveRedirect(from: pdf, to: article, frameID: "main", status: 302)
        XCTAssertTrue(navigation.returnedToArticle)

        var documentNavigation = SurfChromeSession.PDFNavigation(article: article, destination: pdf, frameID: "main")
        documentNavigation.receiveDocument(at: pdf, frameID: "main", status: 200, mimeType: "text/html")
        documentNavigation.receiveDocument(at: article, frameID: "main", status: 200, mimeType: "text/html")
        XCTAssertTrue(documentNavigation.returnedToArticle)
    }

    func testChromeCookieTransferPreservesProxyScopeAndFlags() throws {
        let valid: [String: Any] = ["name": "session", "value": "synthetic", "domain": ".aalto-libproxy.idm.oclc.org",
                                    "path": "/", "secure": true, "httpOnly": true, "sameSite": "Lax", "expires": -1.0]
        let cookie = try XCTUnwrap(SurfChromeSession.ProxyCookie(valid)?.httpCookie())
        XCTAssertTrue(cookie.isSecure)
        XCTAssertTrue(cookie.isHTTPOnly)
        XCTAssertTrue(cookie.domain.hasSuffix("aalto-libproxy.idm.oclc.org"))
        var other = valid
        other["domain"] = ".example.org"
        XCTAssertNil(SurfChromeSession.ProxyCookie(other))
        var partitioned = valid
        partitioned["partitionKey"] = ["topLevelSite": "https://example.org"]
        XCTAssertNil(SurfChromeSession.ProxyCookie(partitioned))
        var malformed = valid
        malformed["value"] = "bad\r\nheader"
        XCTAssertNil(SurfChromeSession.ProxyCookie(malformed))
    }

    func testZenodoTitleSearchKeepsCanonicalSoftwareAndRanksCurrentVersions() throws {
        let data = Data(#"{"hits":{"hits":[{"id":48735,"doi":"10.5281/zenodo.48735","metadata":{"title":"Cantera: An Object-oriented Software Toolkit. Version 2.2.0","publication_date":"2016-01-01","resource_type":{"type":"software"}}},{"id":17620923,"doi":"10.5281/zenodo.17620923","metadata":{"title":"Cantera: An Object-oriented Software Toolkit for Chemical Kinetics, Thermodynamics, and Transport Processes","publication_date":"2025-11-17","resource_type":{"type":"software"}}},{"id":42,"doi":"10.5281/zenodo.42","metadata":{"title":"Cantera: supplementary image","resource_type":{"type":"image"}}}]}}"#.utf8)
        let results = try ReferencePaperLookup.parseSurfZenodo(data)
        let software = try XCTUnwrap(SurfSearch.relevant(results, to: "Cantera").first)
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(software.fields["doi"], "10.5281/zenodo.17620923")
        XCTAssertEqual(software.fields["url"], "https://zenodo.org/records/17620923")
        XCTAssertTrue(SurfSearch.opensAtSource(software))
    }

    func testZenodoRetainsAndOrdersVersionsOfTheSameSoftware() throws {
        let data = Data(#"{"hits":{"hits":[{"id":11,"doi":"10.5281/zenodo.11","metadata":{"title":"A research toolkit for combustion","version":"3.1.0","publication_date":"2024-12-14","resource_type":{"type":"software"}}},{"id":12,"doi":"10.5281/zenodo.12","metadata":{"title":"A research toolkit for combustion","version":"3.2.0","publication_date":"2025-11-17","resource_type":{"type":"software"}}}]}}"#.utf8)
        let records = try ReferencePaperLookup.parseSurfZenodo(data)
        let duplicate = ReferenceRecord(type: "software", fields: ["title": "A research toolkit for combustion",
            "doi": "10.5281/zenodo.11", "year": "2024", "date": "2024-12-14", "author": "Doe, Jane"])
        let results = SurfSearch.relevant(records, to: "A research toolkit for combustion")
        XCTAssertEqual(results.map { $0.fields["version"] }, ["3.2.0", "3.1.0"])
        XCTAssertEqual(results.map { $0.fields["doi"] }, ["10.5281/zenodo.12", "10.5281/zenodo.11"])
        let merged = SurfSearch.relevant([duplicate] + records, to: "A research toolkit for combustion")
        XCTAssertEqual(merged.first { $0.fields["doi"] == "10.5281/zenodo.11" }?.fields["version"], "3.1.0")
    }

    @MainActor func testLiveZenodoShowsTheCitedSoftwareVersion() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_SURF_ZENODO_LIVE"] == "1" else {
            throw XCTSkip("Set REMILE_SURF_ZENODO_LIVE to check public version metadata.")
        }
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var isolated = original
        isolated[StoragePaths.referencePreference] = FileManager.default.temporaryDirectory
            .appendingPathComponent("absent-library-" + UUID().uuidString).path
        defaults.setVolatileDomain(isolated, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        XCTAssertEqual(StoragePaths.reference().path, isolated[StoragePaths.referencePreference] as? String)
        let title = "Cantera: An object-oriented software toolkit for chemical kinetics, thermodynamics, and transport processes"
        let found = try await ReferencePaperLookup.surfSearch(title, deadline: Date().addingTimeInterval(20))
        let cited = try XCTUnwrap(found.first { $0.record.fields["doi"] == "10.5281/zenodo.14455267" })
        XCTAssertEqual(cited.record.fields["version"], "3.1.0")
        let newer = try XCTUnwrap(found.firstIndex { $0.record.fields["doi"] == "10.5281/zenodo.17620923" })
        let older = try XCTUnwrap(found.firstIndex { $0.record.fields["doi"] == "10.5281/zenodo.14455267" })
        XCTAssertLessThan(newer, older)
    }

    func testSurfResolutionKeepsTemporaryFailureAfterOtherSourcesMiss() async throws {
        let paper = ReferenceRecord(fields: ["title": "Sample article", "doi": "10.1000/paper"])
        do {
            _ = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true,
                load: { _, _ in throw ReferenceFailure("No PDF here.") },
                locations: { _, _ in throw URLError(.timedOut) }, preserveTransientFailure: true)
            XCTFail("Expected temporary lookup failure")
        } catch {
            XCTAssertTrue(ReferencePDFResolver.isTransient(error))
        }
    }

    func testLivePublicPublisherSamples() async throws {
        guard let input = ProcessInfo.processInfo.environment["REMILE_SURF_PUBLIC_PUBLISHERS"] else {
            throw XCTSkip("Set REMILE_SURF_PUBLIC_PUBLISHERS to a public DOI sample catalogue.")
        }
        struct Sample: Decodable, Sendable {
            let label: String
            let doi: String?
            let title: String?
        }
        let catalogue = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: URL(fileURLWithPath: input)))
        let samples = catalogue.filter { $0.doi != nil && $0.title != nil }
        XCTAssertFalse(samples.isEmpty)
        var verified = 0

        for offset in stride(from: 0, to: samples.count, by: 3) {
            let batch = samples[offset..<min(offset + 3, samples.count)]
            let results = await withTaskGroup(of: (String, String).self) { tasks in
                for sample in batch {
                    tasks.addTask {
                        guard let doi = sample.doi, let title = sample.title else { return (sample.label, "No DOI") }
                        let paper = ReferenceRecord(fields: ["doi": doi, "title": title])
                        let deadline = Date().addingTimeInterval(18)
                        do {
                            let found = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, limit in
                                try await ReferencePDFTransfer.fetch(url, deadline: min(limit, deadline))
                            }, locations: { doi, limit in
                                try await ReferencePDFResolver.openLocations(doi, deadline: min(limit, deadline))
                            })
                            guard try ReferencePDFResolver.validate(found.data, for: paper) else {
                                return (sample.label, "Identity check failed")
                            }
                            return (sample.label, "Verified PDF · \(found.source.host ?? "unknown host")")
                        } catch {
                            return (sample.label, "Public PDF unavailable · \(error.localizedDescription)")
                        }
                    }
                }
                var outcomes: [(String, String)] = []
                for await outcome in tasks { outcomes.append(outcome) }
                return outcomes
            }
            for (label, outcome) in results.sorted(by: { $0.0 < $1.0 }) {
                print("Surf publisher sample | \(label) | \(outcome)")
                if outcome.hasPrefix("Verified PDF") { verified += 1 }
            }
        }
        XCTAssertGreaterThan(verified, 0)
    }

    func testCrossrefPublicPDFRequiresAnActivePublishedLicenceAndTheExactDOI() throws {
        let data = Data(#"""
        {"message":{"DOI":"10.1000/article",
          "license":[{"content-version":"vor","start":{"timestamp":0},"URL":"https://creativecommons.org/licenses/by/4.0/"}],
          "link":[
            {"content-version":"am","content-type":"application/pdf","URL":"https://publisher.example.org/manuscript.pdf"},
            {"content-version":"vor","content-type":"text/html","URL":"https://publisher.example.org/article"},
            {"content-version":"vor","content-type":"application/pdf","URL":"https://publisher.example.org/article.pdf"},
            {"content-version":"vor","content-type":"application/pdf","URL":"https://publisher.example.org/article.pdf"}]}}
        """#.utf8)
        let copies = try ReferencePaperLookup.parseCrossrefPublicPDFs(data, doi: "10.1000/article")
        XCTAssertEqual(copies.map(\.url.absoluteString), ["https://publisher.example.org/article.pdf"])
        XCTAssertEqual(copies.first?.version, "Published version")
        XCTAssertEqual(copies.first?.isPublicPDF, true)
        XCTAssertTrue(try ReferencePaperLookup.parseCrossrefPublicPDFs(data, doi: "10.1000/other").isEmpty)

        let miningOnly = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: #""license":[{"content-version":"vor""#, with: #""license":[{"content-version":"tdm""#)
        XCTAssertTrue(try ReferencePaperLookup.parseCrossrefPublicPDFs(Data(miningOnly.utf8), doi: "10.1000/article").isEmpty)
    }

    func testSurfOffersKnownOpenPDFInBrowserWhenTheSourceRefusesTheTransfer() async throws {
        let doi = "10.1000/article"
        let paper = ReferenceRecord(fields: ["doi": doi, "title": "Flow"])
        let pdf = try XCTUnwrap(URL(string: "https://repository.example.org/open.pdf"))
        do {
            _ = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, load: { url, _ in
                if url == pdf { throw ReferencePDFTransfer.BrowserRequired() }
                throw ReferenceFailure("No PDF")
            }, locations: { _, _ in [] }, preserveTransientFailure: true, fallbackLocations: { _, _ in
                [.init(url: pdf, isPublicPDF: true)]
            })
            XCTFail("Expected a browser link for the public copy.")
        } catch let action as ReferencePDFResolver.BrowserPDF {
            XCTAssertEqual(action.directPDF, pdf)
            XCTAssertEqual(action.article.absoluteString, "https://doi.org/" + doi)
        }
    }

    @MainActor func testSurfOffersRepositoryPageWhenDirectAccessIsRefused() async throws {
        let url = try XCTUnwrap(URL(string: "https://repository.example.org/record/123"))
        let paper = ReferenceRecord(type: "thesis", fields: ["title": "A thesis on fluid dynamics", "url": url.absoluteString])
        do {
            _ = try await ReferencePDFResolver.resolve(paper, load: { _, _ in
                throw ReferencePDFTransfer.BrowserRequired()
            }, locations: { _, _ in [] }, metadata: { record, _ in record }, preserveTransientFailure: true,
                fallbackLocations: { _, _ in [] })
            XCTFail("Expected a browser action for the repository page.")
        } catch let action as ReferencePDFResolver.BrowserPDF {
            XCTAssertEqual(action.article, url)
            XCTAssertNil(action.directPDF)
            XCTAssertEqual(SurfDownloadTray.status(for: action), .browser(action))
        }
        do {
            _ = try await ReferencePDFResolver.resolve(paper, load: { url, _ in
                .init(data: Data("<html></html>".utf8), url: url, html: true)
            }, locations: { _, _ in [] }, metadata: { record, _ in record }, preserveTransientFailure: true,
                fallbackLocations: { _, _ in [] })
            XCTFail("Expected the repository page when it has no direct PDF link.")
        } catch let action as ReferencePDFResolver.BrowserPDF {
            XCTAssertEqual(action.article, url)
            XCTAssertNil(action.directPDF)
        }
        let privateURL = try XCTUnwrap(URL(string: "https://repository.example.org/record/123?token=private"))
        let privatePaper = ReferenceRecord(type: "thesis", fields: ["title": "A thesis on fluid dynamics", "url": privateURL.absoluteString])
        do {
            _ = try await ReferencePDFResolver.resolve(privatePaper, load: { _, _ in
                throw ReferencePDFTransfer.BrowserRequired()
            }, locations: { _, _ in [] }, metadata: { record, _ in record }, preserveTransientFailure: true,
                fallbackLocations: { _, _ in [] })
            XCTFail("A private token must not become a browser action.")
        } catch is ReferencePDFTransfer.BrowserRequired { }
    }

    func testVerifiedRepositoryLandingIsOfferedWhenPDFIsUnavailable() async throws {
        let doi = "10.1000/example"
        let page = try XCTUnwrap(URL(string: "https://repository.example.org/item/123"))
        let paper = ReferenceRecord(type: "article", fields: ["title": "An example of a repository article", "doi": doi])
        let html = Data("""
            <html><head><meta name="citation_title" content="An example of a repository article">
            <meta name="citation_doi" content="10.1000/example"></head></html>
            """.utf8)
        do {
            _ = try await ReferencePDFResolver.resolve(paper, load: { url, _ in
                if url == page { return .init(data: html, url: url, html: true) }
                throw ReferencePDFTransfer.BrowserRequired()
            }, locations: { _, _ in [.init(url: page)] }, preserveTransientFailure: true)
            XCTFail("Expected the verified repository page.")
        } catch let action as ReferencePDFResolver.BrowserPDF {
            XCTAssertEqual(action.article, page)
            XCTAssertNil(action.directPDF)
        }
        let unrelated = Data(String(decoding: html, as: UTF8.self).replacingOccurrences(of: doi, with: "10.1000/unrelated").utf8)
        do {
            _ = try await ReferencePDFResolver.resolve(paper, load: { url, _ in
                if url == page { return .init(data: unrelated, url: url, html: true) }
                throw ReferencePDFTransfer.BrowserRequired()
            }, locations: { _, _ in [.init(url: page)] }, preserveTransientFailure: true)
            XCTFail("Expected the original source for a mismatched repository page.")
        } catch let action as ReferencePDFResolver.BrowserPDF {
            XCTAssertNotEqual(action.article, page)
        }
        let wrongTitle = Data(String(decoding: html, as: UTF8.self)
            .replacingOccurrences(of: paper.title, with: "A completely different research article").utf8)
        do {
            _ = try await ReferencePDFResolver.resolve(paper, load: { url, _ in
                if url == page { return .init(data: wrongTitle, url: url, html: true) }
                throw ReferencePDFTransfer.BrowserRequired()
            }, locations: { _, _ in [.init(url: page)] }, preserveTransientFailure: true)
            XCTFail("Expected the original source for a mismatched title.")
        } catch let action as ReferencePDFResolver.BrowserPDF {
            XCTAssertNotEqual(action.article, page)
        }
        let bytes = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 300, height: 300)
        let consumer = try XCTUnwrap(CGDataConsumer(data: bytes))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &bounds,
            [kCGPDFContextTitle as String: paper.title] as CFDictionary))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        let data = bytes as Data
        let pdfURL = try XCTUnwrap(URL(string: "https://repository.example.org/item/123.pdf"))
        let found = try await ReferencePDFResolver.resolve(paper, load: { url, _ in
            if url == page { return .init(data: html, url: url, html: true) }
            if url == pdfURL { return .init(data: data, url: url, html: false) }
            throw ReferencePDFTransfer.BrowserRequired()
        }, locations: { _, _ in [.init(url: page), .init(url: pdfURL, isPublicPDF: true)] }, preserveTransientFailure: true)
        XCTAssertEqual(found.source, pdfURL)
    }

    func testOpenAIREUsesOnlyPublicCopiesOfTheRequestedDOI() throws {
        let data = Data(#"""
        {"results":[
          {"pids":[{"scheme":"doi","value":"10.1000/unrelated"}],"instances":[
            {"accessRight":{"label":"OPEN"},"urls":["https://repository.example.org/unrelated.pdf"]}]},
          {"pids":[{"scheme":"doi","value":"10.1000/article"},{"scheme":"doi","value":"10.1000/preprint"}],"instances":[
            {"accessRight":{"label":"CLOSED"},"urls":["https://repository.example.org/closed.pdf"]},
            {"accessRight":{"code":"c_abf2"},"urls":["https://repository.example.org/article",
              "https://doi.org/10.1000/article","https://doi.org/10.1000/preprint","https://www.sciencedirect.com/article"]},
            {"accessRight":{"label":"OPEN"},"pids":[{"scheme":"doi","value":"10.1000/preprint"}],
              "urls":["https://doi.org/10.1000/preprint","https://doi.org/10.1000/unrelated"]},
            {"accessRight":{"label":"OPEN"},"urls":["https://repository.example.org/article",
              "https://repository.example.org/article.pdf","http://repository.example.org/copy.pdf"]}]}
        ]}
        """#.utf8)
        let copies = try ReferencePDFResolver.parseOpenAIRERepositoryCopies(data, doi: "10.1000/article")
        XCTAssertEqual(copies.map { $0.url.absoluteString }, [
            "https://repository.example.org/article.pdf", "https://repository.example.org/article", "https://doi.org/10.1000/preprint"
        ])
        XCTAssertEqual(copies.map(\.alternateDOI), [nil, nil, "10.1000/preprint"])
    }

    func testLiveLinkedArchiveForPublishedArticle() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_LIVE_LINKED_ARCHIVE"] == "1" else {
            throw XCTSkip("Set REMILE_LIVE_LINKED_ARCHIVE to check the linked archive.")
        }
        let doi = "10.1080/13647830.2025.2492571"
        let paper = ReferenceRecord(type: "article", fields: [
            "doi": doi,
            "title": "On-the-fly reduced-order modelling of the filter density function with time-dependent subspaces",
        ])
        let copies = try await ReferencePDFResolver.openAIRERepositoryCopies(doi, deadline: Date().addingTimeInterval(15))
        XCTAssertTrue(copies.contains { $0.relatedArchiveID == "2503.18271" })
        let found = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true,
            locations: { _, _ in [] }, preserveTransientFailure: true, fallbackLocations: { _, _ in copies })
        XCTAssertEqual(found.source.host, "arxiv.org")
        XCTAssertTrue(found.isPreprint || found.version == "arXiv copy")
    }

    func testLinkedArchiveCanRetryPreviouslySeenURLWithNewEvidence() async throws {
        guard let path = ProcessInfo.processInfo.environment["REMILE_ARCHIVE_PDF"] else {
            throw XCTSkip("Set REMILE_ARCHIVE_PDF to inspect the downloaded archive copy.")
        }
        let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        let url = try XCTUnwrap(URL(string: "https://arxiv.org/pdf/2503.18271"))
        let paper = ReferenceRecord(type: "article", fields: [
            "doi": "10.1080/13647830.2025.2492571",
            "title": "On-the-fly reduced-order modelling of the filter density function with time-dependent subspaces",
        ])
        let result = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true,
            load: { request, _ in
                guard request == url else { throw ReferenceFailure("No PDF") }
                return .init(data: bytes, url: url, html: false)
            }, locations: { _, _ in [.init(url: url)] }, preserveTransientFailure: true,
            fallbackLocations: { _, _ in [.init(url: url, relatedArchiveID: "2503.18271")] })
        XCTAssertEqual(result.source, url)
        XCTAssertTrue(result.isPreprint)
    }

    func testLocalLinkedArchiveContainsItsIdentifier() throws {
        guard let path = ProcessInfo.processInfo.environment["REMILE_ARCHIVE_PDF"] else {
            throw XCTSkip("Set REMILE_ARCHIVE_PDF to inspect the downloaded archive copy.")
        }
        let pdf = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: path)))
        let fields = ReferencePDFMetadata.extract(pdf, fallback: "").fields
        print("Archive evidence", fields["eprint"] ?? "missing", fields["title"] ?? "missing")
        XCTAssertEqual(fields["eprint"].map(ReferenceArxiv.base), "2503.18271")
    }

    func testLinkedArchiveRequiresIdentifierAndNearlyIdenticalTitle() {
        let paper = ReferenceRecord(type: "article", fields: [
            "title": "On-the-fly reduced-order modelling of the filter density function with time-dependent subspaces",
        ])
        let fields = ["eprint": "2503.18271v1",
                      "title": "On-the-fly Reduced-Order Modeling of the Filter Density Function with Time-Dependent Subspaces"]
        XCTAssertTrue(ReferencePDFResolver.matchesLinkedArchive(fields, for: paper, archiveID: "2503.18271"))
        XCTAssertFalse(ReferencePDFResolver.matchesLinkedArchive(fields, for: paper, archiveID: "2503.18272"))
        XCTAssertFalse(ReferencePDFResolver.matchesLinkedArchive(["eprint": "2503.18271", "title": "An unrelated paper citing this work"], for: paper, archiveID: "2503.18271"))
    }

    func testOpenAIRELinksArchiveOnlyWhenRecordAndInstanceAgree() throws {
        let data = Data(#"{"results":[{"pids":[{"scheme":"doi","value":"10.1000/article"},{"scheme":"arXiv","value":"2503.18271"}],"instances":[{"accessRight":{"label":"OPEN"},"pids":[{"scheme":"arXiv","value":"2503.18271"}],"urls":["https://arxiv.org/abs/2503.18271"]},{"accessRight":{"label":"OPEN"},"pids":[{"scheme":"arXiv","value":"2503.18272"}],"urls":["https://arxiv.org/abs/2503.18272"]},{"accessRight":{"label":"OPEN"},"pids":[{"scheme":"arXiv","value":"2503.18271"}],"urls":["https://example.org/arxiv.org/abs/2503.18271"]}]}]}"#.utf8)
        let copies = try ReferencePDFResolver.parseOpenAIRERepositoryCopies(data, doi: "10.1000/article")
        XCTAssertEqual(copies.first?.relatedArchiveID, "2503.18271")
        XCTAssertNil(copies[1].relatedArchiveID)
        XCTAssertNil(copies[2].relatedArchiveID)
    }

    func testOpenAIREExposesPublicPublisherManuscriptsInBrowser() throws {
        let manuscript = "https://www.sciencedirect.com/science/article/am/pii/S0010218019303773"
        let data = Data("""
        {"results":[{"pids":[{"scheme":"doi","value":"10.1000/article"}],"instances":[
          {"accessRight":{"label":"OPEN"},"urls":["\(manuscript)"]}]}]}
        """.utf8)
        let copy = try XCTUnwrap(ReferencePDFResolver.parseOpenAIRERepositoryCopies(data, doi: "10.1000/article").first)
        XCTAssertTrue(copy.isPublicPDF)
        XCTAssertEqual(ReferencePublisherSource.directBrowserPDF(copy.url)?.absoluteString, manuscript)
        XCTAssertEqual(ReferencePublisherSource.browserArticle(forPublicPDF: copy.url)?.absoluteString,
            "https://www.sciencedirect.com/science/article/pii/S0010218019303773")
    }

    func testOpenAIREVersionRequiresBothDOIAndTitle() {
        let paper = ReferenceRecord(type: "article", fields: ["doi": "10.1000/article",
            "title": "A sufficiently distinctive research title"])
        let doi = "10.1000/preprint"
        let pdf = PDFDocument()
        XCTAssertTrue(ReferencePDFResolver.matchesOpenAIREVersion(pdf, fields: ["title": paper.title, "doi": doi], for: paper, doi: doi))
        XCTAssertFalse(ReferencePDFResolver.matchesOpenAIREVersion(pdf, fields: ["title": paper.title], for: paper, doi: doi))
        XCTAssertFalse(ReferencePDFResolver.matchesOpenAIREVersion(pdf, fields: ["title": "Other research", "doi": doi], for: paper, doi: doi))
    }

    func testLiveSurfFindsTheAaltodocCopyThroughOpenAIRE() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_SURF_OPENAIRE_LIVE"] == "1" else {
            throw XCTSkip("Set REMILE_SURF_OPENAIRE_LIVE to verify a public Aaltodoc copy.")
        }
        let paper = ReferenceRecord(type: "article", fields: [
            "doi": "10.1016/j.ijhydene.2025.152115",
            "title": "Accelerated numerical simulations of hydrogen flames: Open-source implementation of an advanced diffusion model library in OpenFOAM",
        ])
        let result = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true,
            locations: { _, _ in [] }, fallbackLocations: { doi, deadline in
                try await ReferencePDFResolver.openAIRERepositoryCopies(doi, deadline: deadline)
            })
        XCTAssertEqual(result.source.host(), "aaltodoc.aalto.fi")
        XCTAssertTrue(try ReferencePDFResolver.validate(result.data, for: paper))
    }

    func testLiveSurfFindsTheSpringerArticlesResearchSquareCopy() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_SURF_OPENAIRE_LIVE"] == "1" else {
            throw XCTSkip("Set REMILE_SURF_OPENAIRE_LIVE to verify a public preprint.")
        }
        let paper = ReferenceRecord(type: "article", fields: ["doi": "10.1007/s10494-022-00330-0",
            "title": "A Priori Analysis on Deep Learning of Filtered Reaction Rate"])
        let result = try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true,
            locations: { _, _ in [] }, fallbackLocations: { doi, deadline in
                try await ReferencePDFResolver.openAIRERepositoryCopies(doi, deadline: deadline)
            })
        XCTAssertTrue(result.source.host()?.hasSuffix(".researchsquare.com") == true)
        XCTAssertEqual(result.version, "Preprint")
    }

    func testLiveSurfPreviewsAndSavesClosureTransferPDFs() throws {
        guard let input = ProcessInfo.processInfo.environment["REMILE_SURF_LOCAL_PDF_FIXTURE"] else {
            throw XCTSkip("Set REMILE_SURF_LOCAL_PDF_FIXTURE to local PDFs with their reference metadata.")
        }
        struct Sample: Decodable {
            let label: String
            let type: String
            let fields: [String: String]
            let paths: [String]
        }
        let fixture = URL(fileURLWithPath: input)
        let samples = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: fixture))
        XCTAssertFalse(samples.isEmpty)
        let folder = fixture.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }

        for sample in samples {
            let paper = ReferenceRecord(type: sample.type, fields: sample.fields)
            let previews = sample.paths.lazy.compactMap {
                try? SurfFolder.preview(localPDF: URL(fileURLWithPath: $0), for: paper)
            }
            guard let preview = previews.first else {
                let diagnostic = sample.paths.compactMap { path -> String? in
                    guard let pdf = PDFDocument(url: URL(fileURLWithPath: path)) else { return nil }
                    let value = ReferencePDFMetadata.extract(pdf, fallback: "")
                    let relevant = value.fields.filter { ["title", "doi", "isbn", "edition"].contains($0.key) }
                    return "\(value.kind) \(relevant), copyright DOI: \(value.bookDOI ?? "none")"
                }
                XCTFail("\(sample.label) did not match its stored reference. \(diagnostic)")
                continue
            }
            let saved = try SurfFolder.save(preview.data, title: paper.displayTitle, in: folder)
            XCTAssertEqual(try Data(contentsOf: saved), preview.data)
            print("Verified local PDF preview and save | \(sample.label)")
        }
    }

    func testLiveReferenceTitlesWithoutLocalLibrary() async throws {
        guard let input = ProcessInfo.processInfo.environment["REMILE_SURF_REFERENCE_CORPUS"],
              let output = ProcessInfo.processInfo.environment["REMILE_SURF_TITLE_REPORT"] else {
            throw XCTSkip("Set the public metadata corpus and title report paths.")
        }
        struct Sample: Decodable, Sendable {
            let label: String
            let type: String
            let fields: [String: String]
        }
        struct Outcome: Encodable, Sendable {
            let label: String
            let doiRank: Int?
            let titleRank: Int?
            let firstTitle: String?
            let firstType: String?
            let firstAuthors: String?
            let firstYear: String?
            let error: String?
        }
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var isolated = original
        isolated[StoragePaths.referencePreference] = URL(fileURLWithPath: output).deletingLastPathComponent()
            .appendingPathComponent("absent-library-" + UUID().uuidString).path
        defaults.setVolatileDomain(isolated, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        XCTAssertEqual(StoragePaths.reference().path, isolated[StoragePaths.referencePreference] as? String)
        let corpus = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: URL(fileURLWithPath: input)))
        XCTAssertFalse(corpus.isEmpty)
        func titleKey(_ title: String) -> String {
            ReferenceText.display(title).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .filter { $0.isLetter || $0.isNumber }
        }
        var outcomes: [Outcome] = []
        for offset in stride(from: 0, to: corpus.count, by: 2) {
            let batch = corpus[offset..<min(offset + 2, corpus.count)]
            let results = await withTaskGroup(of: Outcome.self) { tasks in
                for sample in batch {
                    tasks.addTask {
                        let title = ReferenceText.display(sample.fields["title"] ?? "")
                        let doi = ReferenceDuplicates.normaliseDOI(sample.fields["doi"] ?? "")
                        do {
                            let hits = try await ReferencePaperLookup.surfSearch(title, deadline: Date().addingTimeInterval(20))
                            let doiIndex = doi.isEmpty ? nil : hits.firstIndex {
                                ReferenceDuplicates.normaliseDOI($0.record.fields["doi"] ?? "") == doi
                            }
                            let titleIndex = hits.firstIndex { titleKey($0.record.title) == titleKey(title) }
                            return Outcome(label: sample.label, doiRank: doiIndex.map { $0 + 1 },
                                           titleRank: titleIndex.map { $0 + 1 }, firstTitle: hits.first?.record.displayTitle,
                                           firstType: hits.first.map { SurfSearch.kindLabel($0.record) },
                                           firstAuthors: hits.first?.record.displayContributors, firstYear: hits.first?.record.year, error: nil)
                        } catch {
                            return Outcome(label: sample.label, doiRank: nil, titleRank: nil,
                                           firstTitle: nil, firstType: nil, firstAuthors: nil, firstYear: nil, error: error.localizedDescription)
                        }
                    }
                }
                var values: [Outcome] = []
                for await value in tasks { values.append(value) }
                return values
            }
            outcomes.append(contentsOf: results)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(outcomes.sorted { $0.label < $1.label }).write(to: URL(fileURLWithPath: output), options: .atomic)
        }
        XCTAssertEqual(outcomes.count, corpus.count)
    }

    func testLiveReferenceLibraryCorpus() async throws {
        guard let input = ProcessInfo.processInfo.environment["REMILE_SURF_REFERENCE_CORPUS"],
              let output = ProcessInfo.processInfo.environment["REMILE_SURF_REFERENCE_REPORT"] else {
            throw XCTSkip("Set the public metadata corpus and audit report paths.")
        }
        struct Sample: Decodable, Sendable {
            let label: String
            let type: String
            let fields: [String: String]
        }
        struct Outcome: Encodable, Sendable {
            let label: String
            let type: String
            let search: String
            let indexedAccess: String
            let download: String
            let host: String?
            let version: String?
            let detail: String?
            var pages: Int? = nil
            var elapsedSeconds: Double? = nil
        }
        // A corpus run must never silently use the user's saved key.
        let key = ProcessInfo.processInfo.environment["REMILE_SURF_AUDIT_OPENALEX_KEY"]
        let corpus = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: URL(fileURLWithPath: input)))
        XCTAssertFalse(corpus.isEmpty)
        let titleOnly = ProcessInfo.processInfo.environment["REMILE_SURF_AUDIT_TITLE_ONLY"] == "1"
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        // A missing identifier also triggers title search in a mixed corpus.
        var isolated = original
        isolated[StoragePaths.referencePreference] = URL(fileURLWithPath: output).deletingLastPathComponent()
            .appendingPathComponent("absent-library-" + UUID().uuidString).path
        defaults.setVolatileDomain(isolated, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        XCTAssertEqual(StoragePaths.reference().path, isolated[StoragePaths.referencePreference] as? String)
        var index: [String: ReferencePaperLookup.IndexedAccess] = [:]
        for offset in stride(from: 0, to: corpus.count, by: 20) {
            let batch = corpus[offset..<min(offset + 20, corpus.count)].map {
                ReferencePaperLookup.Paper(record: ReferenceRecord(type: $0.type, fields: $0.fields))
            }
            if let states = try? await ReferencePaperLookup.indexedAccess(for: batch, deadline: Date().addingTimeInterval(10)) {
                index.merge(states) { _, moreRecent in moreRecent }
            }
        }

        var outcomes: [Outcome] = []
        for offset in stride(from: 0, to: corpus.count, by: 3) {
            let batch = corpus[offset..<min(offset + 3, corpus.count)]
            let access = index
            let results = await withTaskGroup(of: Outcome.self) { tasks in
                for sample in batch {
                    tasks.addTask {
                        let record = ReferenceRecord(type: sample.type, fields: sample.fields)
                        let doi = ReferenceDuplicates.normaliseDOI(sample.fields["doi"] ?? "")
                        let isbn = ReferenceBookLookup.isbn(sample.fields["isbn"] ?? "")
                        let query = titleOnly ? ReferenceText.display(record.title) : (doi.hasPrefix("10.") ? doi : isbn ?? record.title)
                        let search: String
                        var selected: ReferenceRecord?
                        do {
                            let hits = try await ReferencePaperLookup.surfSearch(query, deadline: Date().addingTimeInterval(titleOnly ? 20 : 10))
                            selected = hits.first { hit in
                                if ReferencePaperLookup.matches(record, fields: hit.record.fields) { return true }
                                guard sample.type == "book", hit.record.type == "book" else { return false }
                                if let isbn, ReferenceBookLookup.isbn(hit.record.fields["isbn"] ?? "") == isbn { return true }
                                return record.title.caseInsensitiveCompare(hit.record.title) == .orderedSame
                                    && record.year == hit.record.year
                                    && ReferenceText.firstAuthorFamily(in: record.authors)
                                    == ReferenceText.firstAuthorFamily(in: hit.record.authors)
                            }?.record
                            search = selected == nil ? "No exact match" : "Matched"
                        } catch { search = "Search unavailable" }

                        let indexed: String
                        switch access[doi] {
                        case .open: indexed = "Open access"
                        case .library: indexed = "Library access"
                        case nil: indexed = "Unknown"
                        }
                        var host: String?, version: String?, detail: String?
                        var pages: Int?
                        let start = Date()
                        let download: String
                        do {
                            if titleOnly && selected == nil {
                                return Outcome(label: sample.label, type: sample.type, search: search,
                                               indexedAccess: indexed, download: "No selected result",
                                               host: nil, version: nil, detail: nil)
                            }
                            let downloadRecord = titleOnly ? selected! : record
                            if SurfSearch.opensAtSource(downloadRecord) {
                                return Outcome(label: sample.label, type: sample.type, search: search,
                                               indexedAccess: indexed, download: "Open source",
                                               host: nil, version: nil, detail: nil)
                            }
                            let found = try await SurfDownloadTray.resolvePublic(downloadRecord,
                                contactEmail: ProcessInfo.processInfo.environment["REMILE_SURF_AUDIT_CONTACT_EMAIL"],
                                openAlexKey: { key })
                            host = found.source.host
                            version = found.version
                            pages = PDFDocument(data: found.data)?.pageCount
                            guard (pages ?? 0) > 0 else { throw ReferenceFailure("The PDF has no readable pages.") }
                            download = "Verified PDF"
                        } catch {
                            detail = error.localizedDescription
                            switch await SurfDownloadTray.status(for: error) {
                            case .browser(let route):
                                download = "Open in browser"
                                host = route.actionURL.host
                            case .retry: download = "Retry"
                            default: download = "No verified public PDF"
                            }
                        }
                        return Outcome(label: sample.label, type: sample.type, search: search, indexedAccess: indexed,
                                       download: download, host: host, version: version, detail: detail,
                                       pages: pages, elapsedSeconds: Date().timeIntervalSince(start))
                    }
                }
                var results: [Outcome] = []
                for await result in tasks { results.append(result) }
                return results
            }
            outcomes.append(contentsOf: results)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(outcomes.sorted { $0.label < $1.label }).write(to: URL(fileURLWithPath: output), options: .atomic)
        }
        XCTAssertEqual(outcomes.count, corpus.count)
    }

    func testSurfLeavesScienceDirectPDFDownloadsToTheBrowserUser() throws {
        for host in ["www.sciencedirect.com", "www-sciencedirect-com.aalto-libproxy.idm.oclc.org",
                     "www-sciencedirect-com.example-university.idm.oclc.org",
                     "www.sciencedirect.com.example-university.idm.oclc.org",
                     "www.sciencedirect.com.aalto-libproxy.idm.oclc.org", "pdf.sciencedirectassets.com"] {
            XCTAssertTrue(ReferencePublisherSource.requiresManualPDFDownload(try XCTUnwrap(URL(string: "https://" + host))))
        }
        for host in ["www.sciencedirect.com.example.org", "publisher.example.org", "onlinelibrary-wiley-com.aalto-libproxy.idm.oclc.org"] {
            XCTAssertFalse(ReferencePublisherSource.requiresManualPDFDownload(try XCTUnwrap(URL(string: "https://" + host))))
        }
    }

    func testSurfDoesNotFetchScienceDirectPDFURLsInTheBackground() async throws {
        let pdf = try XCTUnwrap(URL(string: "https://pdf.sciencedirectassets.com/example.pdf"))
        do {
            _ = try await ReferencePDFTransfer.fetch(pdf, deadline: .distantFuture)
            XCTFail("ScienceDirect PDF downloads should stay in the user's browser.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("ScienceDirect"))
        }
    }

    func testFolderSaveKeepsExistingFilesAndTreatsTitlesAsSingleNames() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        XCTAssertEqual(try SurfFolder.resolve(SurfFolder.bookmark(directory))?.standardizedFileURL, directory.standardizedFileURL)
        let first = try SurfFolder.save(Data([1]), title: "../Flow: Test", in: directory)
        let second = try SurfFolder.save(Data([2]), title: "../Flow: Test", in: directory)
        XCTAssertEqual(first.deletingLastPathComponent().path(), directory.path())
        XCTAssertEqual(second.deletingLastPathComponent().path(), directory.path())
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first.pathExtension, "pdf")
        XCTAssertEqual(try Data(contentsOf: first), Data([1]))
        XCTAssertEqual(try Data(contentsOf: second), Data([2]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 2)
    }
}
