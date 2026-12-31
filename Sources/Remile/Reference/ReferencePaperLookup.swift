import Foundation
import PDFKit

/// Explicit, bounded public lookups. No account cookies, background polling or automatic library writes.
enum ReferencePaperLookup {
    static let pdfLimit = 50 * 1024 * 1024
    struct Paper: Identifiable, Sendable { let record: ReferenceRecord; var id: UUID { record.id } }
    static func matches(_ record: ReferenceRecord, fields: [String: String]) -> Bool {
        let wanted = ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "")
        let actual = ReferenceDuplicates.normaliseDOI(fields["doi"] ?? "")
        if !wanted.isEmpty && !actual.isEmpty { return wanted == actual }
        let expected = identity(record.title)
        return expected.count >= 20 && expected == identity(fields["title"] ?? "")
    }
    static func matchesImportedPaper(_ local: ReferenceRecord, with remote: ReferenceRecord) -> Bool {
        let kind = ReferenceKind.classify(remote)
        guard kind == .article || (kind == .conference && ReferenceKind.classify(local) == .other),
              ReferenceDuplicates.normaliseDOI(remote.fields["doi"] ?? "").hasPrefix("10."),
              matches(local, fields: remote.fields) else { return false }
        let year = local.year.trimmingCharacters(in: .whitespacesAndNewlines)
        guard year.isEmpty || year == remote.year else { return false }
        if ReferencePDFMetadata.unreliableAuthor(local.authors, title: local.title) { return true }
        let family = identity(ReferenceText.firstAuthorFamily(in: local.authors))
        return family.isEmpty || family == identity(ReferenceText.firstAuthorFamily(in: remote.authors))
            || matchesCompactAuthors(local.authors, with: remote.authors)
    }

    static func matchesCompactAuthors(_ local: String, with remote: String) -> Bool {
        let value = local.trimmingCharacters(in: .whitespacesAndNewlines)
        // Some PDF producers store the entire surname-initials list as one literal author.
        let list = value.hasPrefix("{") && value.hasSuffix("}") ? String(value.dropFirst().dropLast()) : value
        let compact = ReferenceText.authors(list).flatMap { $0.split(separator: ",") }
            .map { identity(String($0)) }
        let authors = ReferenceText.authors(remote)
        let expected = authors.compactMap { author -> String? in
            let parts = author.split(separator: ",", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let family = identity(ReferenceText.display(String(parts[0])))
            let given = ReferenceText.display(String(parts[1]))
            let initials = given.components(separatedBy: CharacterSet.letters.inverted).compactMap(\.first)
            guard !family.isEmpty, !initials.isEmpty else { return nil }
            return family + identity(String(initials))
        }
        return !compact.isEmpty && expected.count == authors.count && compact == expected
    }

    static func identity(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(String.init).joined()
    }
    static func localPDFs(for record: ReferenceRecord, candidates: [URL]) throws -> [URL] {
        var result: [URL] = [], seen = Set<URL>()
        for url in candidates.prefix(20) where url.isFileURL && url.pathExtension.lowercased() == "pdf" {
            try Task.checkCancellation()
            guard seen.insert(url.standardizedFileURL).inserted,
                  let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= pdfLimit,
                  let pdf = PDFDocument(url: url), !pdf.isLocked, pdf.pageCount > 0,
                  ReferencePDFResolver.matchesPDF(ReferencePDFMetadata.fields(pdf, fallback: record.type == "book" ? "" : url.deletingPathExtension().lastPathComponent), for: record) else { continue }
            result.append(url)
        }
        return result
    }
    static func metadata(for record: ReferenceRecord, repository: ReferenceRepository? = nil,
                         extracted: ReferencePDFMetadata.Extraction? = nil) async throws -> ReferenceRecord {
        try Task.checkCancellation()
        try NetworkAccess.requireOnline()
        let deadline = Date().addingTimeInterval(50)
        let local: ReferencePDFMetadata.Extraction?
        if let extracted, record.attachments.count == 1, ReferenceBookLookup.canLookUp(record) {
            local = ReferenceBookLookup.matchesLocalEvidence(extracted, for: record) ? extracted : nil
        } else {
            local = try repository.flatMap { try ReferenceBookLookup.localEvidence(record, repository: $0) }
        }
        var candidate = record
        candidate.fields["isbn"] = record.fields["isbn"] ?? local?.fields["isbn"]
        candidate.fields["edition"] = record.fields["edition"] ?? local?.fields["edition"]
        return try await pdfMetadata(candidate, book: local?.book, bookDOI: local?.bookDOI, deadline: deadline)
    }
    static func pdfMetadata(_ record: ReferenceRecord, deadline: Date) async throws -> ReferenceRecord {
        try await pdfMetadata(record, book: nil, deadline: deadline)
    }
    // Proceedings without a DOI may only have a publisher landing page in DBLP.
    static func surfPDFMetadata(_ record: ReferenceRecord, deadline: Date) async throws -> ReferenceRecord {
        do { return try await pdfMetadata(record, deadline: deadline) }
        catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            guard ["article", "conference", "inproceedings"].contains(record.type),
                  (record.fields["doi"] ?? "").isEmpty, !record.year.isEmpty, !record.authors.isEmpty else { throw error }
            let candidates = try await searchDBLP(ReferenceText.display(record.title),
                                                  deadline: min(deadline, Date().addingTimeInterval(5)))
            guard let match = proceedingsMatch(record, in: candidates) else { throw error }
            return match
        }
    }

    static func proceedingsMatch(_ paper: ReferenceRecord, in candidates: [ReferenceRecord]) -> ReferenceRecord? {
        let family = identity(ReferenceText.firstAuthorFamily(in: paper.authors))
        let exact = candidates.filter {
            $0.type == "inproceedings" && matches(paper, fields: $0.fields) && $0.year == paper.year &&
                !family.isEmpty && family == identity(ReferenceText.firstAuthorFamily(in: $0.authors))
        }
        return exact.count == 1 ? exact.first : nil
    }
    static func pdfMetadata(_ record: ReferenceRecord, book: ReferenceBookLookup.Evidence?, bookDOI: String? = nil, deadline: Date) async throws -> ReferenceRecord {
        try Task.checkCancellation()
        try NetworkAccess.requireOnline()
        let cache = ReferenceMetadataCache.shared
        if let pii = record.fields["pii"].flatMap(normalisePII) {
            if let cached = await cache.record(for: .pii(pii)), matchesPublisherItem(record, with: cached) { return cached }
            guard let paper = try await publisherPaper(pii: pii, deadline: deadline),
                  matchesPublisherItem(record, with: paper.record) else {
                throw ReferenceFailure("No publisher item matched the PDF metadata.")
            }
            await cache.store(paper.record, for: .pii(pii))
            return paper.record
        }
        if let id = ReferenceRecognition.archiveID(record) {
            if let cached = await cache.record(for: .arxiv(id)) { return cached }
            let data = try await archiveData([.init(name: "id_list", value: id)], deadline: deadline)
            let result = try ReferenceArxiv.parse(data, expectedID: id)
            await cache.store(result, for: .arxiv(id))
            return result
        }
        if let result = try await ReferenceBookLookup.metadata(record, evidence: book, doiHint: bookDOI,
                                                             deadline: deadline, cache: cache) { return result }
        if ReferenceBookLookup.canLookUp(record), record.type == "book" || book != nil || ReferenceBookLookup.isbn(record.fields["isbn"] ?? "") != nil {
            throw ReferenceFailure("No unique book edition matched the PDF.")
        }
        let doi = ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "")
        let identifier = crossrefDOIURL(doi) != nil
        let query = identifier ? doi : record.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let editionISBN = identifier && record.type == "book" ? record.fields["isbn"].flatMap(ReferenceBookLookup.isbn) : nil
        let key: ReferenceMetadataCache.Key = editionISBN.map { .isbn($0) } ?? (identifier ? .doi(doi) : .title(query))
        func matchesQuery(_ fetched: ReferenceRecord) -> Bool {
            identifier ? fetched.fields["doi"] == doi : matches(record, fields: fetched.fields)
        }
        let fetched: ReferenceRecord
        if let cached = await cache.record(for: key), matchesQuery(cached) {
            fetched = cached
        } else {
            let papers = try await search(query, deadline: deadline, matchingISBN: editionISBN)
            let exact = papers.filter { matchesQuery($0.record) }
            guard exact.count == 1, let paper = exact.first else {
                throw ReferenceFailure("No unique match. Add a DOI or arXiv ID and try again.")
            }
            fetched = paper.record
            await cache.store(fetched, for: key)
        }
        if (record.fields["abstract"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try await fillingAbstract(fetched, deadline: deadline, cache: cache)
        }
        return fetched
    }
    static func bookData(_ url: URL, deadline: Date, timeout: TimeInterval = 4) async throws -> Data {
        try await ReferencePDFPacing.shared.wait(url.host ?? "", deadline: deadline)
        let duration: TimeInterval = url.host == "api.crossref.org" ? 15 : timeout
        return try await request(url, limit: 500_000, accept: "application/json", deadline: min(deadline, Date().addingTimeInterval(duration)))
    }
    static func fillingAbstract(_ record: ReferenceRecord, deadline: Date, cache: ReferenceMetadataCache? = nil,
                                load: @Sendable (String, Date) async throws -> Data = { doi, deadline in try await openAccessData(doi: doi, deadline: deadline, abstractOnly: true) }) async throws -> ReferenceRecord {
        guard (record.fields["abstract"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return record }
        let doi = ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "")
        guard doi.hasPrefix("10.") else { return record }
        var result = record
        if let abstract = await cache?.record(for: .abstract(doi))?.fields["abstract"] {
            result.fields["abstract"] = abstract
            return result
        }
        let budget = min(deadline, Date().addingTimeInterval(3))
        guard budget > Date() else { return result }
        do {
            let data = try await load(doi, budget)
            try Task.checkCancellation()
            if let abstract = try openAbstract(data, doi: doi) {
                result.fields["abstract"] = abstract
                await cache?.store(result, for: .abstract(doi))
            }
        } catch is CancellationError { throw CancellationError() }
        catch { /* Optional abstract availability must not discard other recognised fields. */ }
        try Task.checkCancellation()
        return result
    }
    static func openAbstract(_ data: Data, doi: String) throws -> String? {
        guard data.count <= 200_000, let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let index = object["abstract_inverted_index"] as? [String: [Int]], !index.isEmpty, index.count <= 3000 else { return nil }
        let identifiers = [object["doi"] as? String].compactMap { $0 } + (object["locations"] as? [[String: Any]] ?? []).compactMap { $0["doi"] as? String }
        guard identifiers.contains(where: { ReferenceDuplicates.normaliseDOI($0) == ReferenceDuplicates.normaliseDOI(doi) }) else { return nil }
        var words: [Int: String] = [:], characters = 0
        for (word, positions) in index {
            guard !word.isEmpty, word.count <= 500, positions.count <= 3000 else { return nil }
            for position in positions {
                characters += word.count + 1
                guard position >= 0, position < 3000, characters <= 12_000, words.updateValue(word, forKey: position) == nil else { return nil }
            }
        }
        guard !words.isEmpty, words.count == (words.keys.max() ?? -1) + 1 else { return nil }
        let abstract = (0..<words.count).compactMap { words[$0] }.joined(separator: " ")
        return abstract.count >= 20 ? abstract : nil
    }
    static func search(_ query: String, deadline: Date = .distantFuture, matchingISBN: String? = nil, limit: Int = 5) async throws -> [Paper] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 500 else { throw ReferenceFailure("Enter a DOI or a title of up to 500 characters.") }
        let doi = ReferenceDuplicates.normaliseDOI(query)
        if let url = crossrefDOIURL(doi) {
            let data = try await request(url, limit: 1_500_000, accept: "application/json", deadline: deadline)
            return try parseCrossref(data, single: true, matchingISBN: matchingISBN).map { Paper(record: $0) }
        }
        var url = URLComponents(string: "https://api.crossref.org/works")!
        let rows = min(max(limit, 1), 25)
        url.queryItems = [URLQueryItem(name: "query.bibliographic", value: query), URLQueryItem(name: "rows", value: String(rows))]
        let data = try await request(url.url!, limit: 1_500_000, accept: "application/json", deadline: deadline)
        return try parseCrossref(data, single: false, limit: rows).map { Paper(record: $0) }
    }

    static func surfSearch(_ query: String, deadline: Date,
                           onFinished: (@MainActor ([String]) -> Void)? = nil,
                           onResults: (@MainActor ([ReferenceRecord]) -> Void)? = nil) async throws -> [Paper] {
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, input.count <= 500 else {
            throw ReferenceFailure("Enter a DOI or a title of up to 500 characters.")
        }
        if let identifier = SurfSearch.archiveIdentifier(input) {
            let data = try await archiveData([.init(name: "id_list", value: identifier)], deadline: deadline)
            return [Paper(record: try ReferenceArxiv.parse(data, expectedID: identifier))]
        }
        let doi = SurfSearch.doiIdentifier(input)
        if let crossref = crossrefDOIURL(doi) {
            var dataCite = URLComponents(string: "https://api.datacite.org/dois")!
            dataCite.percentEncodedPath += "/" + encoded(doi)
            let depositURL = dataCite.url!
            let depositDeadline = min(deadline, Date().addingTimeInterval(8))
            let found = try await SurfSearch.firstIdentifierMatch([
                { try await crossrefSurfRecords(crossref, single: true, deadline: deadline) },
                { try await dataCiteSurfRecords(depositURL, single: true, deadline: depositDeadline) },
                { try await searchOpenAlex(doi, exactDOI: true, deadline: depositDeadline) },
            ], doi: doi)
            return found.map { [Paper(record: $0)] } ?? []
        }

        if let isbn = ReferenceBookLookup.isbn(input) {
            let input = ReferenceRecord(type: "book", fields: ["isbn": isbn])
            let book = try await ReferenceBookLookup.metadata(input, evidence: nil, deadline: deadline)
            return book.map { [Paper(record: $0)] } ?? []
        }

        let query = ReferenceText.display(input)
        let titleQuery = SurfSearch.discoveryTitleQuery(query)
        let crossrefField = titleQuery == query ? "query.bibliographic" : "query.title"
        var crossref = URLComponents(string: "https://api.crossref.org/works")!
        crossref.queryItems = [.init(name: crossrefField, value: titleQuery), .init(name: "rows", value: "30"),
                              .init(name: "select", value: "DOI,title,type,author,editor,container-title,publisher,published,published-print,published-online,issued,URL,ISBN,ISSN,volume,issue,page,license,alternative-id")]
        var dataCite = URLComponents(string: "https://api.datacite.org/dois")!
        let escaped = searchLiteral(query)
        dataCite.queryItems = [.init(name: "query", value: "titles.title:\"\(escaped)\""),
                               .init(name: "page[size]", value: "25")]
        let worksURL = crossref.url!, depositURL = dataCite.url!
        let additionalDeadline = min(deadline, Date().addingTimeInterval(6))
        let repositoryDeadline = min(deadline, Date().addingTimeInterval(12))
        let dataCiteDeadline = min(deadline, Date().addingTimeInterval(15))
        let sources: [SurfSearch.Source] = [
            { try await crossrefSurfRecords(worksURL, single: false, deadline: deadline) },
            { try await searchArchive(query, deadline: additionalDeadline) },
            { try await dataCiteSurfRecords(depositURL, single: false, deadline: dataCiteDeadline) },
            { try await searchOpenAlex(query, deadline: repositoryDeadline) },
            { try await searchOpenAIRE(titleQuery, deadline: repositoryDeadline) },
            { try await searchZenodo(escaped, deadline: additionalDeadline) },
            { try await searchDBLP(query, deadline: additionalDeadline) },
            { try await searchEuropePMC(query, deadline: additionalDeadline) },
            { try await ReferenceBookLookup.surfBooks(query, deadline: min(deadline, Date().addingTimeInterval(12))) },
            { await SurfLocalPDF.shared.search(query) },
        ]
        let names = ["crossref", "arxiv", "datacite", "openalex", "openaire", "zenodo", "dblp", "europepmc", "openlibrary", "local"]
        return try await SurfSearch.collect(sources, query: query, sourceNames: names, onFinished: onFinished, onResults: onResults).map { Paper(record: $0) }
    }

    static func searchEuropePMC(_ query: String, deadline: Date) async throws -> [ReferenceRecord] {
        var url = URLComponents(string: "https://www.ebi.ac.uk/europepmc/webservices/rest/search")!
        url.queryItems = [.init(name: "query", value: "TITLE:\"\(searchLiteral(query))\""),
                          .init(name: "format", value: "json"), .init(name: "resultType", value: "core"),
                          .init(name: "pageSize", value: "20")]
        let data = try await request(url.url!, limit: 900_000, accept: "application/json", deadline: deadline)
        return try parseSurfEuropePMC(data)
    }

    static func parseSurfEuropePMC(_ data: Data) throws -> [ReferenceRecord] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["resultList"] as? [String: Any],
              let results = list["result"] as? [[String: Any]] else {
            throw ReferenceFailure("The metadata service returned an unreadable response.")
        }
        return results.prefix(20).compactMap { item in
            guard let rawTitle = item["title"] as? String, !rawTitle.isEmpty,
                  !SurfSearch.isSupplement(rawTitle) else { return nil }
            let title = text(rawTitle).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            let doi = ReferenceDuplicates.normaliseDOI(item["doi"] as? String ?? "")
            let pmcid = item["pmcid"] as? String ?? ""
            let validPMC = pmcid.range(of: #"^PMC[0-9]{1,10}$"#, options: .regularExpression) != nil
            guard crossrefDOIURL(doi) != nil || validPMC else { return nil }
            var fields = ["title": title]
            if crossrefDOIURL(doi) != nil { fields["doi"] = doi; fields["url"] = "https://doi.org/" + doi }
            if validPMC {
                fields["pmcid"] = pmcid
                if fields["url"] == nil { fields["url"] = "https://pmc.ncbi.nlm.nih.gov/articles/" + pmcid + "/" }
            }
            if let year = item["pubYear"] as? String { fields["year"] = year }
            let authors = ((item["authorList"] as? [String: Any])?["author"] as? [[String: Any]] ?? [])
                .prefix(40).compactMap { $0["fullName"] as? String }.map(text)
            if !authors.isEmpty { fields["author"] = authors.joined(separator: " and ") }
            if let info = item["journalInfo"] as? [String: Any],
               let journal = info["journal"] as? [String: Any], let name = journal["title"] as? String {
                fields["journal"] = text(name)
            }
            let preprint = (item["pubTypeList"] as? [String: Any])?["pubType"] as? [String] ?? []
            if item["source"] as? String == "PPR" || preprint.contains(where: { $0.lowercased() == "preprint" }) {
                fields["entrysubtype"] = "preprint"
                return ReferenceRecord(type: "misc", fields: fields)
            }
            return ReferenceRecord(type: "article", fields: fields)
        }
    }

    private static func searchDBLP(_ query: String, deadline: Date) async throws -> [ReferenceRecord] {
        var url = URLComponents(string: "https://api.dblp.org/v1/search/publ/api")!
        url.queryItems = [.init(name: "q", value: query), .init(name: "format", value: "json"),
                          .init(name: "h", value: "100"), .init(name: "c", value: "0"),
                          .init(name: "app", value: "remile_" + RemileRelease.current)]
        try await ReferencePDFPacing.shared.wait("api.dblp.org", deadline: deadline)
        let data = try await request(url.url!, limit: 900_000, accept: "application/json", deadline: deadline)
        return try parseSurfDBLP(data)
    }

    static func parseSurfDBLP(_ data: Data) throws -> [ReferenceRecord] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let hits = result["hits"] as? [String: Any] else {
            throw ReferenceFailure("The metadata service returned an unreadable response.")
        }
        let rawHits: [[String: Any]]
        if let many = hits["hit"] as? [[String: Any]] { rawHits = many }
        else if let one = hits["hit"] as? [String: Any] { rawHits = [one] }
        else { return [] }
        return rawHits.prefix(100).compactMap { hit in
            guard let info = hit["info"] as? [String: Any],
                  let rawTitle = info["title"] as? String, !rawTitle.isEmpty,
                  !SurfSearch.isSupplement(rawTitle), let kind = info["type"] as? String else { return nil }
            let types = ["Journal Articles": "article", "Conference and Workshop Papers": "inproceedings",
                         "Books and Theses": "book", "Informal and Other Publications": "misc"]
            guard let type = types[kind] else { return nil }
            let title = text(rawTitle).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            let doi = ReferenceDuplicates.normaliseDOI(info["doi"] as? String ?? "")
            let addresses = (info["ee"] as? [String]) ?? (info["ee"] as? String).map { [$0] } ?? []
            let landing = addresses.compactMap { raw -> URL? in
                guard var parts = URLComponents(string: raw) else { return nil }
                if parts.scheme?.lowercased() == "http" { parts.scheme = "https" }
                guard let url = parts.url, citableWebURL(url) else { return nil }
                return url
            }.first
            guard crossrefDOIURL(doi) != nil || landing != nil else { return nil }
            var fields = ["title": title]
            if crossrefDOIURL(doi) != nil { fields["doi"] = doi }
            if let landing { fields["url"] = landing.absoluteString }
            else if !doi.isEmpty { fields["url"] = "https://doi.org/" + doi }
            if let year = info["year"] as? String { fields["year"] = year }
            if let venue = info["venue"] as? String {
                fields[type == "inproceedings" ? "booktitle" : "journal"] = text(venue)
            }
            if let authors = (info["authors"] as? [String: Any])?["author"] {
                let entries = (authors as? [[String: Any]]) ?? (authors as? [String: Any]).map { [$0] } ?? []
                let names = entries.prefix(40).compactMap { $0["text"] as? String }.map(text)
                if !names.isEmpty { fields["author"] = names.joined(separator: " and ") }
            }
            return ReferenceRecord(type: type, fields: fields)
        }
    }

    private static func searchOpenAlex(_ query: String, exactDOI: Bool = false, deadline: Date) async throws -> [ReferenceRecord] {
        var url = URLComponents(string: "https://api.openalex.org/works")!
        url.queryItems = [.init(name: "select", value: "doi,title,authorships,primary_location,publication_year,type")]
        if exactDOI {
            url.percentEncodedPath += "/doi:" + encoded(query)
        } else {
            url.queryItems?.append(contentsOf: [.init(name: "search.title", value: query),
                                                .init(name: "per_page", value: "20"),
                                                .init(name: "corpus", value: "all")])
        }
        let data = try await request(url.url!, limit: 900_000, accept: "application/json",
                                     deadline: deadline, missingIsEmpty: exactDOI)
        return try parseSurfOpenAlex(data, single: exactDOI)
    }

    static func parseSurfOpenAlex(_ data: Data, single: Bool = false) throws -> [ReferenceRecord] {
        if data.isEmpty && single { return [] }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let works = single ? [object] : object["results"] as? [[String: Any]] else {
            throw ReferenceFailure("The metadata service returned an unreadable response.")
        }
        let types = ["article": "article", "preprint": "misc", "book": "book", "book-chapter": "incollection",
                     "dataset": "dataset", "software": "software", "report": "techreport", "dissertation": "thesis",
                     "conference-paper": "inproceedings"]
        return works.prefix(20).compactMap { work in
            guard let kind = work["type"] as? String,
                  let rawTitle = work["title"] as? String, !rawTitle.isEmpty, !SurfSearch.isSupplement(rawTitle)
            else { return nil }
            let location = work["primary_location"] as? [String: Any]
            let source = location?["source"] as? [String: Any]
            let rawType = (location?["raw_type"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let repositoryThesis = kind == "other" && source?["type"] as? String == "repository" &&
                rawType.range(of: #"(?i)^(?:(?:bachelor|master|doctoral|doctorate|ph\.?d\.?)\s+)?(?:thesis|dissertation)$"#, options: .regularExpression) != nil
            guard let type = types[kind] ?? (repositoryThesis ? "thesis" : nil) else { return nil }
            let doi = ReferenceDuplicates.normaliseDOI(work["doi"] as? String ?? "")
            let landing = (location?["landing_page_url"] as? String).flatMap(URL.init(string:))
            var fields = ["title": text(rawTitle)]
            if crossrefDOIURL(doi) != nil {
                fields["doi"] = doi
                fields["url"] = "https://doi.org/" + doi
            } else {
                guard !single, let landing, citableWebURL(landing) else { return nil }
                fields["url"] = landing.absoluteString
            }
            if let year = work["publication_year"] as? Int { fields["year"] = String(year) }
            if let location = work["primary_location"] as? [String: Any],
               let source = location["source"] as? [String: Any], let name = source["display_name"] as? String {
                fields[type == "book" ? "publisher" : type == "incollection" ? "booktitle" : "journal"] = text(name)
            }
            let authors = (work["authorships"] as? [[String: Any]] ?? []).prefix(40).compactMap {
                ($0["author"] as? [String: Any])?["display_name"] as? String
            }.map(text)
            if !authors.isEmpty { fields["author"] = authors.joined(separator: " and ") }
            if kind == "preprint" || doi.hasPrefix("10.48550/arxiv.") { fields["entrysubtype"] = "preprint" }
            return ReferenceRecord(type: type, fields: fields)
        }
    }

    static func searchOpenAIRE(_ query: String, deadline: Date) async throws -> [ReferenceRecord] {
        let escaped = searchLiteral(query)
        var url = URLComponents(string: "https://api.openaire.eu/graph/v3/research-products")!
        url.queryItems = [.init(name: "mainTitle", value: "\"\(escaped)\""),
                          .init(name: "pageSize", value: "12")]
        try await ReferencePDFPacing.shared.wait("api.openaire.eu", deadline: deadline)
        let data = try await request(url.url!, limit: 1_500_000, accept: "application/json", deadline: deadline)
        return try parseSurfOpenAIRE(data)
    }

    static func parseSurfOpenAIRE(_ data: Data) throws -> [ReferenceRecord] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let records = object["results"] as? [[String: Any]] else {
            throw ReferenceFailure("The metadata service returned an unreadable response.")
        }
        let publicationTypes = ["article": "article", "preprint": "misc", "book": "book", "part of book": "incollection",
                                "conference paper": "inproceedings", "report": "techreport", "technical report": "techreport"]
        return records.prefix(12).compactMap { item in
            guard let rawTitle = item["mainTitle"] as? String, !rawTitle.isEmpty,
                  let kind = item["type"] as? String, !SurfSearch.isSupplement(rawTitle) else { return nil }
            let instances = (item["instances"] as? [[String: Any]] ?? [])
            let identifiers = Set((item["pids"] as? [[String: String]] ?? []).compactMap { value -> String? in
                guard value["scheme"]?.lowercased() == "doi", let raw = value["value"] else { return nil }
                let doi = ReferenceDuplicates.normaliseDOI(raw)
                return crossrefDOIURL(doi) != nil ? doi : nil
            })
            let venue = (item["container"] as? [String: Any])?["name"] as? String ?? ""
            let venueKey = identity(venue)
            let registered = instances.flatMap { instance -> [(String, [String: Any])] in
                guard (instance["collectedFrom"] as? [String: String])?["value"]?.lowercased() == "crossref" else { return [] }
                return (instance["urls"] as? [String] ?? []).compactMap { address in
                    let doi = ReferenceDuplicates.normaliseDOI(address)
                    return identifiers.contains(doi) ? (doi, instance) : nil
                }
            }
            // Crossref can register both versions. The instance hosted by the named venue identifies the published one.
            let hosted = registered.filter { _, instance in
                let host = (instance["hostedBy"] as? [String: String])?["value"] ?? ""
                return !venueKey.isEmpty && identity(host) == venueKey
            }
            let candidates = hosted.isEmpty ? registered : hosted
            let candidateDOIs = candidates.isEmpty ? identifiers : Set(candidates.map(\.0))
            guard candidateDOIs.count <= 1 else { return nil }
            let kinds = (candidates.isEmpty ? instances : candidates.map(\.1))
                .compactMap { ($0["type"] as? String)?.lowercased() }
            let type: String
            if kind == "dataset" || kind == "software" { type = kind }
            else if kind == "publication", let matched = kinds.compactMap({ publicationTypes[$0] }).first { type = matched }
            else if kind == "publication", kinds.contains(where: { $0.contains("thesis") || $0 == "dissertation" }) { type = "thesis" }
            else { return nil }
            let title = text(rawTitle).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            var fields = ["title": title]
            if let doi = candidateDOIs.first {
                fields["doi"] = doi
                fields["url"] = "https://doi.org/" + doi
            } else {
                guard type == "thesis" else { return nil }
                let thesisInstances = instances.filter {
                    let value = ($0["type"] as? String ?? "").lowercased()
                    return value.contains("thesis") || value == "dissertation"
                }
                let open = thesisInstances.filter {
                    let right = $0["accessRight"] as? [String: Any]
                    return right?["code"] as? String == "c_abf2" || right?["label"] as? String == "OPEN"
                }
                let addresses = (open + thesisInstances).flatMap { $0["urls"] as? [String] ?? [] }
                let source = addresses.lazy.compactMap { address -> URL? in
                    guard var parts = URLComponents(string: address) else { return nil }
                    if parts.scheme?.lowercased() == "http" { parts.scheme = "https" }
                    parts.fragment = nil
                    guard let url = parts.url, citableWebURL(url) ||
                            (publicURL(url) && url.pathExtension.lowercased() == "pdf" && url.query == nil) else { return nil }
                    return url
                }.first
                guard let source else { return nil }
                fields["url"] = source.absoluteString
            }
            if let date = item["publicationDate"] as? String { fields["year"] = String(date.prefix(4)) }
            if let publisher = item["publisher"] as? String { fields["publisher"] = text(publisher) }
            if !venue.isEmpty {
                fields[type == "incollection" || type == "inproceedings" ? "booktitle" : "journal"] = text(venue)
            }
            let contributors = (item["authors"] as? [[String: Any]] ?? []).prefix(40).compactMap { author -> String? in
                if let surname = author["surname"] as? String, !surname.isEmpty {
                    let given = author["name"] as? String ?? ""
                    return text(given.isEmpty ? surname : surname + ", " + given)
                }
                return (author["fullName"] as? String).map(text)
            }
            if !contributors.isEmpty { fields["author"] = contributors.joined(separator: " and ") }
            if type == "misc" && kinds.contains("preprint") { fields["entrysubtype"] = "preprint" }
            return ReferenceRecord(type: type, fields: fields)
        }
    }

    private static func searchZenodo(_ escaped: String, deadline: Date) async throws -> [ReferenceRecord] {
        var url = URLComponents(string: "https://zenodo.org/api/records")!
        let query = "metadata.title:\"\(escaped)\" AND (resource_type.type:software OR resource_type.type:dataset)"
        url.queryItems = [.init(name: "q", value: query), .init(name: "size", value: "16"),
                          .init(name: "all_versions", value: "true")]
        let data = try await request(url.url!, limit: 1_500_000, accept: "application/json", deadline: deadline)
        return try parseSurfZenodo(data)
    }

    static func parseSurfZenodo(_ data: Data) throws -> [ReferenceRecord] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hits = object["hits"] as? [String: Any],
              let records = hits["hits"] as? [[String: Any]] else {
            throw ReferenceFailure("The repository returned an unreadable response.")
        }
        return records.prefix(16).compactMap { item in
            guard let metadata = item["metadata"] as? [String: Any],
                  let resource = metadata["resource_type"] as? [String: Any],
                  let type = resource["type"] as? String, type == "software" || type == "dataset",
                  let id = item["id"] as? Int, id > 0,
                  let raw = item["doi"] as? String, ReferenceDuplicates.normaliseDOI(raw) == "10.5281/zenodo.\(id)",
                  let title = metadata["title"] as? String, !title.isEmpty, !SurfSearch.isSupplement(title) else { return nil }
            var fields = ["title": text(title), "doi": "10.5281/zenodo.\(id)",
                          "url": "https://zenodo.org/records/\(id)", "publisher": "Zenodo"]
            if let date = metadata["publication_date"] as? String { fields["year"] = String(date.prefix(4)); fields["date"] = date }
            if let version = metadata["version"] as? String, !version.isEmpty, version.count <= 80 { fields["version"] = text(version) }
            let creators = (metadata["creators"] as? [[String: Any]] ?? []).prefix(40)
                .compactMap { ($0["name"] as? String).map(text) }
            if !creators.isEmpty { fields["author"] = creators.joined(separator: " and ") }
            return ReferenceRecord(type: type, fields: fields)
        }
    }

    private static func searchArchive(_ query: String, deadline: Date) async throws -> [ReferenceRecord] {
        let title = SurfSearch.archiveTitleQuery(query)
        guard !title.isEmpty else { return [] }
        let data = try await archiveData([.init(name: "search_query", value: title),
                                          .init(name: "max_results", value: "10")], deadline: deadline)
        return try ReferenceArxiv.parseSearch(data)
    }

    private static func archiveData(_ parameters: [URLQueryItem], deadline: Date) async throws -> Data {
        try await ReferenceArchivePacing.shared.wait(deadline: deadline)
        var url = URLComponents(string: "https://export.arxiv.org/api/query")!
        url.queryItems = parameters
        return try await request(url.url!, limit: 200_000, accept: "application/atom+xml", deadline: deadline)
    }

    static func crossrefPublicPDFs(_ doi: String, deadline: Date) async throws -> [ReferencePDFResolver.Candidate] {
        guard let endpoint = crossrefDOIURL(doi) else { return [] }
        let data = try await request(endpoint, limit: 2_500_000, accept: "application/json",
                                     deadline: deadline, missingIsEmpty: true)
        return data.isEmpty ? [] : try parseCrossrefPublicPDFs(data, doi: doi)
    }

    static func parseCrossrefPublicPDFs(_ data: Data, doi: String) throws -> [ReferencePDFResolver.Candidate] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let work = root["message"] as? [String: Any],
              ReferenceDuplicates.normaliseDOI(work["DOI"] as? String ?? "") == doi,
              openPublishedLicense(work) != nil else { return [] }
        if doi.hasPrefix("10.1016/"), let ids = work["alternative-id"] as? [String],
           let pii = ids.lazy.compactMap(normalisePII).first,
           let url = URL(string: "https://www.sciencedirect.com/science/article/pii/" + pii) {
            return [.init(url: url, version: "Published version", isPublicPDF: true)]
        }
        var seen = Set<URL>()
        let links = work["link"] as? [[String: Any]] ?? []
        return links.compactMap { link -> ReferencePDFResolver.Candidate? in
            guard link["content-version"] as? String == "vor", link["content-type"] as? String == "application/pdf",
                  let raw = link["URL"] as? String, let url = URL(string: raw), publicURL(url),
                  seen.insert(url).inserted else { return nil }
            return .init(url: url, version: "Published version", isPublicPDF: true)
        }
    }

    private static func openPublishedLicense(_ work: [String: Any]) -> String? {
        let licenses = work["license"] as? [[String: Any]] ?? []
        return licenses.first { license in
            guard license["content-version"] as? String == "vor",
                  let start = license["start"] as? [String: Any],
                  let timestamp = start["timestamp"] as? Double,
                  Date(timeIntervalSince1970: timestamp / 1_000) <= Date(),
                  let raw = license["URL"] as? String, let url = URL(string: raw) else { return false }
            return ReferencePublisherSource.isOpenLicense(url)
        }?["URL"] as? String
    }

    private static func crossrefSurfRecords(_ url: URL, single: Bool, deadline: Date) async throws -> [ReferenceRecord] {
        let data = try await request(url, limit: 2_500_000, accept: "application/json",
                                     deadline: deadline, missingIsEmpty: single)
        return data.isEmpty ? [] : try parseCrossref(data, single: single, limit: single ? 1 : 30, surf: true)
    }

    private static func dataCiteSurfRecords(_ url: URL, single: Bool, deadline: Date) async throws -> [ReferenceRecord] {
        let data = try await request(url, limit: 4_000_000, accept: "application/json",
                                     deadline: deadline, missingIsEmpty: single)
        return data.isEmpty ? [] : try parseSurfDataCite(data, single: single)
    }

    static func parseSurfDataCite(_ data: Data, single: Bool) throws -> [ReferenceRecord] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ReferenceFailure("The metadata service returned an unreadable response.")
        }
        let items: [[String: Any]]
        if single, let item = object["data"] as? [String: Any] {
            items = [item]
        } else if let list = object["data"] as? [[String: Any]] {
            items = list
        } else {
            throw ReferenceFailure("The metadata service returned an unreadable response.")
        }
        return items.compactMap { item in
            guard let attributes = item["attributes"] as? [String: Any],
                  let types = attributes["types"] as? [String: Any],
                  let kind = (types["resourceTypeGeneral"] as? String)?.lowercased(),
                  let bibType = SurfSearch.dataCiteTypes[kind],
                  let rawDOI = attributes["doi"] as? String,
                  let titles = attributes["titles"] as? [[String: Any]],
                  let rawTitle = (titles.first { $0["titleType"] == nil } ?? titles.first)?["title"] as? String
            else { return nil }
            let doi = ReferenceDuplicates.normaliseDOI(rawDOI)
            let title = text(rawTitle)
            guard doi.hasPrefix("10."), doi.contains("/"), !title.isEmpty, !SurfSearch.isSupplement(title) else { return nil }
            let source = (attributes["url"] as? String).flatMap { URL(string: $0) }
            let url = source.flatMap { citableWebURL($0) ? $0.absoluteString : nil } ?? "https://doi.org/" + doi
            var fields = ["title": title, "doi": doi, "url": url]
            let publisher = attributes["publisher"]
            if let name = (publisher as? [String: Any])?["name"] as? String ?? publisher as? String {
                fields["publisher"] = text(name)
            }
            if let year = attributes["publicationYear"] as? Int { fields["year"] = String(year) }
            if let container = attributes["container"] as? [String: Any], let name = container["title"] as? String {
                fields[bibType == "inproceedings" || bibType == "incollection" ? "booktitle" : "journal"] = text(name)
            }
            let creators = (attributes["creators"] as? [[String: Any]] ?? []).compactMap { person -> String? in
                if let family = person["familyName"] as? String, !family.isEmpty {
                    let given = person["givenName"] as? String ?? ""
                    return text(given.isEmpty ? family : family + ", " + given)
                }
                return (person["name"] as? String).map { name in
                    person["nameType"] as? String == "Organizational" ? "{" + text(name) + "}" : text(name)
                }
            }
            if !creators.isEmpty { fields["author"] = creators.joined(separator: " and ") }
            if kind == "preprint" || doi.hasPrefix("10.48550/arxiv.") { fields["entrysubtype"] = "preprint" }
            var record = ReferenceRecord(type: bibType, fields: fields)
            record.originalCitation = (try? ReferenceBibTeX.export([record])) ?? ""
            return record
        }
    }

    static func crossrefDOIURL(_ doi: String) -> URL? {
        guard doi.hasPrefix("10."), !doi.contains(where: \.isWhitespace) else { return nil }
        var url = URLComponents(string: "https://api.crossref.org/works")!
        url.percentEncodedPath += "/" + encoded(doi)
        return url.url
    }
    static func scienceDirectPII(_ url: URL) -> String? {
        guard ["www.sciencedirect.com", "sciencedirect.com"].contains(url.host?.lowercased() ?? ""),
              url.pathComponents.dropFirst().dropLast().elementsEqual(["science", "article", "pii"])
                || url.pathComponents.dropFirst().dropLast().elementsEqual(["science", "article", "abs", "pii"]),
              let pii = url.pathComponents.last else { return nil }
        return normalisePII(pii)
    }

    static func normalisePII(_ source: String) -> String? {
        let value = source.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            .filter { $0 != "-" && $0 != "(" && $0 != ")" }
        guard value.range(of: #"^S?[0-9]{7}[0-9X][0-9]{7}[0-9X]$"#, options: .regularExpression) != nil else { return nil }
        return value
    }

    static func publisherPaper(at url: URL) async throws -> Paper? {
        guard let pii = scienceDirectPII(url) else { return nil }
        return try await publisherPaper(pii: pii, deadline: .distantFuture)
    }

    static func publisherPaper(
        pii: String, deadline: Date,
        load: @Sendable (URL, Date) async throws -> Data = { url, deadline in
            try await request(url, limit: 1_500_000, accept: "application/json", deadline: deadline)
        }
    ) async throws -> Paper? {
        var endpoint = URLComponents(string: "https://api.crossref.org/works")!
        endpoint.queryItems = [URLQueryItem(name: "filter", value: "alternative-id:" + pii), URLQueryItem(name: "rows", value: "2")]
        let data = try await load(endpoint.url!, deadline)
        try Task.checkCancellation()
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = object["message"] as? [String: Any],
              message["total-results"] as? Int == 1,
              let items = message["items"] as? [[String: Any]], items.count == 1,
              (items[0]["alternative-id"] as? [String])?.contains(where: { normalisePII($0) == pii }) == true,
              var record = try parseCrossref(data, single: false).first,
              record.fields["doi"]?.hasPrefix("10.") == true else { return nil }
        record.fields["pii"] = pii
        return Paper(record: record)
    }

    static func matchesPublisherItem(_ local: ReferenceRecord, with remote: ReferenceRecord) -> Bool {
        guard let pii = local.fields["pii"].flatMap(normalisePII),
              pii == remote.fields["pii"].flatMap(normalisePII) else { return false }
        let localDOI = ReferenceDuplicates.normaliseDOI(local.fields["doi"] ?? "")
        let remoteDOI = ReferenceDuplicates.normaliseDOI(remote.fields["doi"] ?? "")
        if !localDOI.isEmpty, localDOI != remoteDOI { return false }
        let locator = ["journal", "year", "volume", "pages"]
        func key(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .filter { $0.isLetter || $0.isNumber }
        }
        for field in locator {
            if let a = local.fields[field], let b = remote.fields[field],
               !a.isEmpty, !b.isEmpty, key(a) != key(b) { return false }
        }
        return matches(local, fields: remote.fields) || locator.allSatisfy {
            local.fields[$0]?.isEmpty == false && remote.fields[$0]?.isEmpty == false
        }
    }
    static func openAccessData(doi: String, deadline: Date, abstractOnly: Bool = false) async throws -> Data {
        let doi = ReferenceDuplicates.normaliseDOI(doi)
        guard doi.hasPrefix("10.") else { throw ReferenceFailure("Add a DOI to search public repositories.") }
        var url = URLComponents(string: "https://api.openalex.org")!
        url.percentEncodedPath = "/works/https://doi.org/" + encoded(doi)
        let fields = abstractOnly ? "doi,locations,abstract_inverted_index" : openAccessFields
        url.queryItems = [.init(name: "select", value: fields)]
        return try await request(url.url!, limit: abstractOnly ? 200_000 : 2_000_000, accept: "application/json", deadline: deadline)
    }

    static func unpaywallPDFs(_ doi: String, email: String, deadline: Date) async throws -> [ReferencePDFResolver.Candidate] {
        let doi = ReferenceDuplicates.normaliseDOI(doi)
        guard crossrefDOIURL(doi) != nil, !email.isEmpty else { return [] }
        var url = URLComponents(string: "https://api.unpaywall.org")!
        url.percentEncodedPath = "/v2/" + encoded(doi)
        url.queryItems = [.init(name: "email", value: email)]
        do {
            let data = try await request(url.url!, limit: 1_000_000, accept: "application/json", deadline: deadline, missingIsEmpty: true)
            return data.isEmpty ? [] : try ReferencePDFResolver.parseUnpaywallLocations(data, doi: doi)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw ReferenceFailure("The open-access lookup is unavailable. Try again.", retryable: true)
        }
    }

    static func openAIREData(doi: String, deadline: Date) async throws -> Data {
        guard crossrefDOIURL(doi) != nil, deadline.timeIntervalSinceNow > 0 else {
            throw ReferenceFailure("Enter a DOI to check public repositories.")
        }
        var url = URLComponents(string: "https://api.openaire.eu/graph/v3/research-products")!
        url.queryItems = [.init(name: "pid", value: doi), .init(name: "pageSize", value: "3")]
        try await ReferencePDFPacing.shared.wait("api.openaire.eu", deadline: deadline)
        return try await request(url.url!, limit: 900_000, accept: "application/json", deadline: deadline)
    }

    static func pmcOpenPDF(id: String, doi: String, deadline: Date) async throws -> ReferencePDFResolver.Candidate? {
        try await ReferencePMCOpenAccess.candidate(id: id, doi: doi) { url, accept in
            try await request(url, limit: 64_000, accept: accept, deadline: deadline)
        }
    }

    static func nvaOpenPDF(_ publication: URL, doi: String, deadline: Date) async throws -> ReferencePDFResolver.Candidate? {
        let data = try await request(publication, limit: 500_000, accept: "application/json", deadline: deadline)
        guard let file = try ReferenceNVAOpenAccess.file(data, publication: publication, doi: doi) else { return nil }
        let link = publication.appendingPathComponent("filelink").appendingPathComponent(file.id)
        let response = try await request(link, limit: 16_000, accept: "application/json", deadline: deadline)
        guard let alias = try ReferenceNVAOpenAccess.alias(response, id: file.id) else { return nil }
        return .init(url: alias, version: file.version, isPublicPDF: true)
    }

    static func zenodoOpenPDFs(id: Int, doi: String, deadline: Date) async throws -> [URL] {
        let data = try await request(ReferenceZenodoOpenAccess.recordURL(id: id), limit: 256_000,
                                     accept: "application/json", deadline: deadline)
        return try ReferenceZenodoOpenAccess.pdfs(data, id: id, doi: doi)
    }
    private static let openAccessFields = "id,doi,type,has_content,open_access,best_oa_location,locations"

    enum IndexedAccess: Equatable, Sendable {
        case open
        case library
    }

    static func batchDOI(_ record: ReferenceRecord) -> String? {
        guard record.attachments.isEmpty, !SurfSearch.opensAtSource(record),
              ReferencePDFResolver.archiveID(record) == nil,
              ReferencePublisherSource.openArticle(record) == nil else { return nil }
        return ReferenceCitationLookup.validDOI(record.fields["doi"])
    }

    static func indexedAccess(for papers: [Paper], deadline: Date) async throws -> [String: IndexedAccess] {
        let hits = papers.compactMap { batchDOI($0.record) }
        return try await indexedAccess(dois: hits, deadline: deadline)
    }

    static func openAlexBatch(_ ids: [String], byDOI: Bool, fields: String, limit: Int, deadline: Date) async throws -> Data {
        guard (1...20).contains(ids.count), var url = URLComponents(string: "https://api.openalex.org/works") else {
            throw URLError(.badURL)
        }
        url.queryItems = [
            .init(name: "filter", value: (byDOI ? "doi:" : "openalex:") + ids.joined(separator: "|")),
            .init(name: "select", value: fields),
            .init(name: "per_page", value: String(ids.count))
        ]
        guard let endpoint = url.url else { throw URLError(.badURL) }
        return try await request(endpoint, limit: limit, accept: "application/json", deadline: deadline)
    }

    static func indexedAccess(dois hits: [String], deadline: Date) async throws -> [String: IndexedAccess] {
        let dois = Array(Set(hits).sorted().prefix(20))
        guard !dois.isEmpty else { return [:] }
        let data = try await openAlexBatch(dois, byDOI: true, fields: openAccessFields, limit: 2_000_000, deadline: deadline)
        let batch = try parseAccessBatch(data, requested: Set(dois))
        try Task.checkCancellation()
        await ReferencePDFResolver.index.store(batch.locations)
        return batch.access
    }

    static func parseAccessBatch(_ data: Data, requested: Set<String>) throws
        -> (access: [String: IndexedAccess], locations: [String: [ReferencePDFResolver.Candidate]]) {
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let works = object?["results"] as? [[String: Any]] ?? []
        var result: [String: IndexedAccess] = [:]
        var locations: [String: [ReferencePDFResolver.Candidate]] = [:]
        for work in works.prefix(20) {
            let doi = ReferenceDuplicates.normaliseDOI(work["doi"] as? String ?? "")
            guard requested.contains(doi),
                  let availability = work["open_access"] as? [String: Any],
                  let open = availability["is_oa"] as? Bool else { continue }
            if work["locations"] is [[String: Any]] {
                locations[doi] = ReferencePDFResolver.parseLocations(work, doi: doi)
            }
            if !open {
                result[doi] = .library
            } else {
                let location = work["best_oa_location"] as? [String: Any]
                let links = [location?["pdf_url"], location?["landing_page_url"], availability["oa_url"]]
                if links.compactMap({ ($0 as? String).flatMap(URL.init(string:)) }).contains(where: publicURL) {
                    result[doi] = .open
                }
            }
        }
        return (result, locations)
    }

    static func parseCrossref(_ data: Data, single: Bool, matchingISBN: String? = nil, limit: Int = 5, surf: Bool = false) throws -> [ReferenceRecord] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let message = object["message"] as? [String: Any] else { throw ReferenceFailure("The metadata service returned an unreadable response.") }
        let items = single ? [message] : message["items"] as? [[String: Any]] ?? []
        return items.prefix(limit).compactMap { item in
            guard let raw = (item["title"] as? [String])?.first else { return nil }
            let title = text(raw); guard !title.isEmpty else { return nil }
            var record = ReferenceRecord()
            let kind = item["type"] as? String ?? ""
            if surf, !SurfSearch.crossrefTypes.contains(kind) || SurfSearch.isSupplement(title) { return nil }
            record.type = ReferenceBookLookup.crossrefTypes.contains(kind) ? "book"
                : ["journal-article": "article", "proceedings-article": "inproceedings", "book-chapter": "incollection"][kind] ?? "misc"
            if surf {
                record.type = ["proceedings": "proceedings", "dataset": "dataset", "software": "software",
                               "report": "techreport", "standard": "manual", "dissertation": "thesis"][kind] ?? record.type
            }
            record.fields["title"] = title
            if let abstract = item["abstract"] as? String {
                let paragraphs = abstract.replacingOccurrences(of: #"(?i)</(?:[\w.-]+:)?(?:title|p)\s*>"#, with: "$0\n\n", options: .regularExpression)
                let cleaned = ReferenceText.abstract(text(paragraphs))
                if !cleaned.isEmpty { record.fields["abstract"] = String(cleaned.prefix(12_000)) }
            }
            for role in ["author", "editor"] {
                let names = (item[role] as? [[String: Any]] ?? []).compactMap { person -> String? in
                    let family = (person["family"] as? String).map(text) ?? "", given = (person["given"] as? String).map(text) ?? ""
                    if !family.isEmpty { return family + (given.isEmpty ? "" : ", " + given) }
                    return (person["name"] as? String).map { "{" + text($0) + "}" }
                }
                if !names.isEmpty { record.fields[role] = names.joined(separator: " and ") }
            }
            if let doi = item["DOI"] as? String { record.fields["doi"] = ReferenceDuplicates.normaliseDOI(doi); record.fields["url"] = "https://doi.org/" + doi }
            if surf, record.fields["doi"]?.hasPrefix("10.1016/") == true,
               let identifiers = item["alternative-id"] as? [String],
               let pii = identifiers.lazy.compactMap(normalisePII).first {
                record.fields["pii"] = pii
                record.fields["license"] = openPublishedLicense(item)
            }
            for (source, target) in ["publisher": "publisher", "volume": "volume", "issue": "number", "page": "pages"] { if let value = item[source] as? String, !value.isEmpty { record.fields[target] = text(value) } }
            if let venue = (item["container-title"] as? [String])?.first, !venue.isEmpty { record.fields[kind == "proceedings-article" || kind == "book-chapter" ? "booktitle" : "journal"] = text(venue) }
            let identifiers = item["ISBN"] as? [String] ?? []
            if let matchingISBN {
                guard record.type == "book", identifiers.contains(where: { ReferenceBookLookup.isbn($0) == matchingISBN }) else { return nil }
                record.fields["isbn"] = matchingISBN
            } else { record.fields["isbn"] = identifiers.first }
            record.fields["issn"] = (item["ISSN"] as? [String])?.first
            var dates = ["published-print", "published-online", "issued"]
            if let matchingISBN, let formats = item["isbn-type"] as? [[String: String]],
               let format = formats.first(where: { ReferenceBookLookup.isbn($0["value"] ?? "") == matchingISBN })?["type"],
               format == "electronic" || format == "print" {
                dates = [format == "electronic" ? "published-online" : "published-print", "issued"]
            }
            for name in dates {
                if let date = item[name] as? [String: Any], let parts = date["date-parts"] as? [[Int]], let year = parts.first?.first { record.fields["year"] = String(year); break }
            }
            if kind == "posted-content" { record.fields["entrysubtype"] = "preprint" }
            record.originalCitation = (try? ReferenceBibTeX.export([record])) ?? ""
            return record
        }
    }
    static func parseOpenPDFs(_ data: Data) throws -> [URL] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ReferenceFailure("The open-access service returned an unreadable response.") }
        var locations = object["locations"] as? [[String: Any]] ?? []
        if let best = object["best_oa_location"] as? [String: Any] { locations.insert(best, at: 0) }
        func priority(_ location: [String: Any]) -> Int { switch location["version"] as? String { case "publishedVersion": 0; case "acceptedVersion": 1; default: 2 } }
        var seen = Set<URL>()
        return locations.filter { $0["is_oa"] as? Bool == true }.sorted { priority($0) < priority($1) }.compactMap {
            guard let raw = $0["pdf_url"] as? String, let url = URL(string: raw), publicURL(url), seen.insert(url).inserted else { return nil }; return url
        }
    }
    static func landingPDFs(_ data: Data, base: URL) -> [URL] {
        landing(data, base: base, includeReference: false).pdfs
    }

    private static let headTags = try! NSRegularExpression(
        pattern: #"(?is)<!--.*?-->|<script\b[^>]*>.*?</script\s*>|<(meta|link)\b((?:"[^"]*"|'[^']*'|[^"'<>]){0,4000})>|<title\b[^>]*>(.*?)</title\s*>"#
    )
    private static let headAttributes = try! NSRegularExpression(
        pattern: #"([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>]+))"#
    )

    static func landing(_ data: Data, base: URL, includeReference: Bool) -> (pdfs: [URL], reference: ReferenceRecord?) {
        guard data.count <= 192_000 else { return ([], nil) }
        let html = String(decoding: data, as: UTF8.self)
        let end = html.range(of: "</head", options: .caseInsensitive)?.lowerBound ?? html.endIndex
        let head = String(html[..<end]) as NSString
        var citationPDFs: [URL] = [], alternatePDFs: [URL] = []
        var metadata: [String: [String]] = [:], title: String?, canonical: URL?
        for match in headTags.matches(in: head as String, range: NSRange(location: 0, length: head.length)).prefix(250) {
            if match.range(at: 3).location != NSNotFound {
                title = title ?? text(head.substring(with: match.range(at: 3)))
                continue
            }
            guard match.range(at: 1).location != NSNotFound else { continue }
            let isMeta = head.substring(with: match.range(at: 1)).lowercased() == "meta"
            let tag = head.substring(with: match.range(at: 2)) as NSString
            var values: [String: String] = [:]
            for attribute in headAttributes.matches(in: tag as String, range: NSRange(location: 0, length: tag.length)) {
                guard let range = (2...4).map({ attribute.range(at: $0) }).first(where: { $0.location != NSNotFound }) else { continue }
                values[tag.substring(with: attribute.range(at: 1)).lowercased()] = tag.substring(with: range)
            }
            let name = (values["name"] ?? values["property"])?.lowercased()
            let relations = (values["rel"] ?? "").lowercased().split(whereSeparator: \.isWhitespace)
            if includeReference {
                if isMeta, let name, let content = values["content"], !content.isEmpty {
                    metadata[name, default: []].append(text(content))
                } else if !isMeta, relations.contains("canonical"), let href = values["href"],
                          let url = URL(string: text(href), relativeTo: base)?.absoluteURL,
                          url.host?.lowercased() == base.host?.lowercased(), url.port == base.port, citableWebURL(url) {
                    canonical = canonical ?? url
                }
            }
            let meta = isMeta && (name == "citation_pdf_url" || name == "og:pdf")
            let alternate = !isMeta && values["type"]?.lowercased() == "application/pdf" && relations.contains("alternate")
            guard meta || alternate, let raw = values[meta ? "content" : "href"],
                  let resolved = URL(string: text(raw), relativeTo: base)?.absoluteURL,
                  var components = URLComponents(url: resolved, resolvingAgainstBaseURL: false) else { continue }
            if components.scheme?.lowercased() == "http" { components.scheme = "https" }
            guard let url = components.url, publicURL(url) else { continue }
            if meta, citationPDFs.count < 3, !citationPDFs.contains(url) { citationPDFs.append(url) }
            if alternate, alternatePDFs.count < 3, !alternatePDFs.contains(url) { alternatePDFs.append(url) }
        }
        var seen = Set<URL>()
        let result = Array((citationPDFs + alternatePDFs).filter { seen.insert($0).inserted }.prefix(3))
        guard includeReference, citableWebURL(base) else { return (result, nil) }
        return (result, webReference(metadata, title: title, url: canonical ?? base))
    }

    static func citableWebURL(_ url: URL) -> Bool {
        url.pathExtension.lowercased() != "pdf" && stablePublicURL(url)
    }

    static func stablePublicURL(_ url: URL) -> Bool {
        guard publicURL(url) else { return false }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return !query.contains {
            let name = $0.name.lowercased()
            return name.hasPrefix("x-amz-") || name.hasPrefix("x-goog-") ||
                ["token", "api_key", "access_token", "auth", "authorization", "signature", "sig", "session", "sessionid", "code"].contains(name)
        }
    }

    private static func webReference(_ metadata: [String: [String]], title: String?, url: URL) -> ReferenceRecord? {
        func first(_ names: String...) -> String? {
            names.lazy.compactMap { metadata[$0]?.first(where: { !$0.isEmpty }) }.first
        }
        guard let title = first("citation_title", "dc.title", "og:title", "twitter:title") ?? title,
              !title.isEmpty, !["just a moment...", "access denied", "are you a robot?", "attention required! | cloudflare"].contains(title.lowercased()) else { return nil }
        let publication = first("citation_journal_title")
        var cleanURL = URLComponents(url: url, resolvingAgainstBaseURL: false)
        cleanURL?.fragment = nil
        guard let citationURL = cleanURL?.url else { return nil }
        var fields = ["title": title, "url": citationURL.absoluteString]
        if let publication { fields["journal"] = publication }
        if let site = first("og:site_name", "dc.publisher") { fields["organization"] = site }
        if let raw = first("citation_doi", "dc.identifier") {
            let doi = ReferenceDuplicates.normaliseDOI(raw)
            if doi.hasPrefix("10."), doi.contains("/") { fields["doi"] = doi }
        }
        let authors = (metadata["citation_author"] ?? []).filter { !$0.isEmpty }
        fields["author"] = authors.isEmpty ? first("author", "dc.creator") : authors.joined(separator: " and ")
        let updated = first("dc.date.modified", "article:modified_time", "og:updated_time")
        let published = first("article:published_time", "dc.date.created", "dc.date")
        if let raw = first("citation_publication_date") ?? (publication == nil ? updated ?? published : published ?? updated) {
            let date = raw.replacingOccurrences(of: "/", with: "-")
            if let range = date.range(of: #"^\d{4}(?:-\d{2}(?:-\d{2})?)?(?=$|T|\s)"#, options: .regularExpression) {
                fields["date"] = String(date[range])
                fields["year"] = String(date[range].prefix(4))
            }
        }
        fields["urldate"] = Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash))
        return ReferenceRecord(type: publication == nil ? "online" : "article", fields: fields)
    }
    static func publicURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil, let host = url.host?.lowercased(), !host.isEmpty else { return false }
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        return name.contains(".") && !["local", "localhost", "internal", "home", "lan"].contains(name.split(separator: ".").last.map(String.init) ?? "") && !name.contains(":") && name.split(separator: ".").last.map { $0.range(of: #"^[a-z][a-z0-9-]{1,62}$"#, options: .regularExpression) != nil } == true
    }
    private static func searchLiteral(_ query: String) -> String {
        query.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func encoded(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~")))! }
    private static func text(_ value: String) -> String {
        value.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression).replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private final class Redirects: NSObject, URLSessionTaskDelegate {
        private var count = 0
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { count += 1; completionHandler(count <= 8 && request.url.map(publicURL) == true ? request : nil) }
    }
    static func request(_ url: URL, limit: Int, accept: String, deadline: Date = .distantFuture,
                                missingIsEmpty: Bool = false) async throws -> Data {
        try await fetch(url, limit: limit, accept: accept, deadline: deadline, missingIsEmpty: missingIsEmpty).0
    }

    private static func fetch(_ url: URL, limit: Int, accept: String, headOnly: Bool = false,
                              deadline: Date = .distantFuture, missingIsEmpty: Bool = false) async throws -> (Data, URL) {
        try NetworkAccess.requireOnline(); guard publicURL(url) else { throw ReferenceFailure("Choose a public HTTPS source.") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil; configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false; configuration.urlCredentialStorage = nil
        guard deadline.timeIntervalSinceNow > 0 else { throw ReferenceFailure("PDF lookup timed out. Try again.", retryable: true) }
        configuration.timeoutIntervalForRequest = min(15, deadline.timeIntervalSinceNow); configuration.timeoutIntervalForResource = min(40, deadline.timeIntervalSinceNow)
        let session = URLSession(configuration: configuration, delegate: Redirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let lease = try NetworkAccess.gate.watch(session); defer { NetworkAccess.gate.release(lease) }
        var request = URLRequest(url: url); request.setValue(accept, forHTTPHeaderField: "Accept"); request.setValue("remile/\(RemileRelease.current) Reference", forHTTPHeaderField: "User-Agent")
        SurfSearch.trace("request=metadata host=\(url.host ?? "-")")
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if ProcessInfo.processInfo.environment["REMILE_SURF_DIAGNOSTICS"] == "1" {
            let host = url.host ?? "unknown"
            let used = http.value(forHTTPHeaderField: "x-ratelimit-used") ?? "-"
            let limit = http.value(forHTTPHeaderField: "x-ratelimit-limit") ?? "-"
            SurfSearch.trace("http host=\(host) status=\(http.statusCode) rateUsed=\(used) rateLimit=\(limit)")
        }
        if http.statusCode == 404 && missingIsEmpty { return (Data(), response.url ?? url) }
        if http.statusCode == 429 { throw ReferenceFailure("The service is busy. Try again shortly.", retryable: true) }
        if http.statusCode == 401 || http.statusCode == 403 { throw ReferenceFailure("The source requires access. You can add the reference without a PDF.") }
        guard http.statusCode == 200 else { throw ReferenceFailure(http.statusCode == 404 ? "No matching record was found." : "The source is unavailable. Try again later.", retryable: http.statusCode >= 500) }
        guard headOnly || response.expectedContentLength <= limit else { throw ReferenceFailure(accept == "application/pdf" ? "Choose a PDF smaller than 50 MB." : "The metadata response is too large.") }
        if accept == "application/pdf", !["application/pdf", "application/octet-stream"].contains(response.mimeType?.lowercased() ?? "") { throw ReferenceFailure("The source did not return a PDF.") }
        if headOnly && response.mimeType?.lowercased() != "text/html" { return (Data(), response.url ?? url) }
        var bytes = Data()
        for try await byte in stream {
            if bytes.count % 16_384 == 0 { try Task.checkCancellation() }
            if headOnly && bytes.count % 8192 == 0 && String(decoding: bytes, as: UTF8.self).localizedCaseInsensitiveContains("</head>") { break }
            guard bytes.count < limit else { if headOnly { break }; throw ReferenceFailure("The response is too large.") }
            bytes.append(byte)
        }
        try NetworkAccess.requireOnline(); return (bytes, response.url ?? url)
    }
}
