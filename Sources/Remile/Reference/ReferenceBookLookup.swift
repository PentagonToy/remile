import Foundation
import PDFKit

enum ReferenceBookLookup {
    struct Evidence: Sendable {
        let title: String
        let edition: String
        let contributorLines: [String]

        func matches(_ names: [String]) -> Bool {
            !names.isEmpty && names.allSatisfy { name in contributorLines.contains(personKey(name)) }
        }
    }

    private static let isbnLabel = try! NSRegularExpression(
        pattern: #"(?im)\bISBN(?:\h*[-–]\h*1[03]|\h+1[03](?=\h*:))?\h*:?\h*(?:\R\h*)?([0-9X][0-9X\h\-–]{8,26})(?![0-9X])"#)
    private static let editionMarker = try! NSRegularExpression(
        pattern: #"(?i)\b(first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|[1-9][0-9]?(?:st|nd|rd|th)?)\s+ed(?:ition)?\.?$"#)

    static func isbn(_ raw: String) -> String? {
        let token = raw.uppercased().filter { !$0.isWhitespace && !"-–".contains($0) }
        let digits = token.utf8.map { Int($0) - 48 }
        if digits.count == 13, token.hasPrefix("978") || token.hasPrefix("979"),
           digits.allSatisfy({ (0...9).contains($0) }), checkDigit(Array(digits.dropLast())) == digits.last {
            return token
        }
        guard digits.count == 10, digits.dropLast().allSatisfy({ (0...9).contains($0) }) else { return nil }
        let last = token.last == "X" ? 10 : digits[9]
        guard (0...10).contains(last), (last != 10 || token.last == "X"),
              (digits.dropLast().enumerated().reduce(last) { $0 + (10 - $1.offset) * $1.element }) % 11 == 0 else { return nil }
        let serial = [9, 7, 8] + digits.dropLast()
        return "978" + token.dropLast() + String(checkDigit(serial))
    }

    private static func checkDigit(_ digits: [Int]) -> Int {
        (10 - digits.enumerated().reduce(0) { $0 + $1.element * ($1.offset.isMultiple(of: 2) ? 1 : 3) } % 10) % 10
    }

    static func frontISBNs(in pages: [String]) -> Set<String> {
        let front = pages.flatMap { $0.split(whereSeparator: \.isNewline).prefix(40) }
            .prefix { !$0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("abstract") }
            .joined(separator: "\n")
        let values = isbnLabel.matches(in: front, range: NSRange(front.startIndex..., in: front)).compactMap { match in
            Range(match.range(at: 1), in: front).flatMap { isbn(String(front[$0])) }
        }
        return Set(values)
    }

    static func isbn(in pages: [String]) -> String? {
        let values = frontISBNs(in: pages)
        return values.count == 1 ? values.first : nil
    }

    static func frontMatter(_ pdf: PDFDocument, firstPages: [String], keywords: [String]) -> [String] {
        var front = firstPages
        let candidate = pdf.pageCount >= 40 || keywords.contains { isbn($0) != nil }
            || front.first?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
            || front.allSatisfy { $0.count < 1200 }
        if candidate && !front.contains(where: isCopyrightPage) {
            while front.count < min(10, pdf.pageCount), !Task.isCancelled {
                let page = String((pdf.page(at: front.count)?.string ?? "").prefix(6000))
                front.append(page)
                if isCopyrightPage(page) { break }
            }
        }
        return front
    }

    private static func isCopyrightPage(_ text: String) -> Bool {
        text.localizedCaseInsensitiveContains("isbn") && (text.contains("©") || text.contains("c⃝") || text.localizedCaseInsensitiveContains("copyright"))
    }

    static func copyrightDOI(in pages: [String], matching identifier: String) -> String? {
        guard let page = pages.first(where: isCopyrightPage), frontISBNs(in: [page]).contains(identifier) else { return nil }
        let matches = ReferencePDFMetadata.dois(in: page).filter { doi in
            isbn(String(doi.split(separator: "/", maxSplits: 1).last ?? "")) == identifier
        }
        return matches.count == 1 ? matches.first : nil
    }

    // A catalogue may list several formats on one copyright page. Pair the printed
    // publication date with a print identifier, never with an electronic edition.
    static func imprint(in pages: [String], fields: [String: String], keywords: [String]) -> [String: String]? {
        guard let index = pages.firstIndex(where: isCopyrightPage) else {
            let first = Array(pages.prefix(3))
            guard first.contains(where: { $0.range(of: #"(?im)^\h*(?:•\h*)?ISBN"#, options: .regularExpression) != nil }),
                  let id = isbn(in: first), frontISBNs(in: pages) == [id] else { return nil }
            return ["isbn": id]
        }
        let page = pages[index]
        let identifiers = frontISBNs(in: [page])
        guard !identifiers.isEmpty, identifiers == frontISBNs(in: pages) else { return nil }
        let hints = Set(keywords.flatMap { $0.components(separatedBy: .newlines) }.compactMap(isbn))
        guard hints.isEmpty || hints.isSubset(of: identifiers) else { return nil }
        let linked = Set(ReferencePDFMetadata.dois(in: page).compactMap { doi in
            isbn(String(doi.split(separator: "/", maxSplits: 1).last ?? ""))
        }).intersection(identifiers)
        if !linked.isEmpty, !hints.isEmpty, linked.isDisjoint(with: hints) { return nil }
        var printIDs = Set<String>()
        for match in isbnLabel.matches(in: page, range: NSRange(page.startIndex..., in: page)) {
            guard let range = Range(match.range(at: 1), in: page), let id = isbn(String(page[range])) else { continue }
            let suffix = page[range.upperBound...].prefix(48)
            if suffix.range(of: #"(?i)^\h*(?:\R\h*)?[\(:]?\h*(?:hardback|hardcover|paperback|print|cloth|hbk|pbk)\b"#, options: .regularExpression) != nil {
                printIDs.insert(id)
            }
        }
        let explicit = hints.isEmpty ? linked : hints
        let candidates = explicit.isEmpty ? identifiers : explicit
        let selected = candidates.count == 1 ? candidates.first : nil
        let preferred = selected ?? (explicit.isEmpty && printIDs.count == 1 && printIDs.isSubset(of: identifiers) ? printIDs.first : nil)
        var result: [String: String] = [:]
        result["isbn"] = preferred
        let printOnly = preferred.map(printIDs.contains) ?? identifiers.isSubset(of: printIDs)
        if printOnly, page.range(of: #"(?i)\bedition\b"#, options: .regularExpression) == nil,
           let date = page.range(of: #"(?i)\bfirst published(?: in print(?:ed)? format)?\s+((?:18|19|20)\d{2})\b"#, options: .regularExpression) {
            result["year"] = String(page[date].suffix(4))
        }
        let lines = page.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        for line in lines {
            guard let match = line.range(of: #"(?i)^[\p{L}][\p{L} .&’'-]{1,60} (?:university press|publishing|publishers|press)(?= *\d{4}$|$)"#, options: .regularExpression) else { continue }
            let publisher = String(line[match])
            result["publisher"] = publisher
            if publisher != publisher.lowercased() { break }
        }

        // Accept a printed title and byline only when independently corroborated.
        let preceding = pages[..<index]
        let copyright = lines.compactMap { $0.split(separator: "©", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().first }.map { key(String($0.prefix(while: { !$0.isNumber }))) }
        let headings = preceding.map { key(String($0.prefix(300).split(whereSeparator: \.isNewline).first ?? "")) }
        for (offset, source) in preceding.enumerated().reversed() where source.count <= 1200 {
            let lines = source.split(whereSeparator: \.isNewline).prefix(6).map { $0.trimmingCharacters(in: .whitespaces) }
            guard lines.count > 1 else { continue }
            if let title = fields["title"], let author = fields["author"],
               personKey(lines[0]) == personKey(author),
               (2...lines.count).contains(where: { key(lines[1..<$0].joined(separator: " ")) == key(title) }) {
                result["title"] = title
                result["author"] = author
                return result
            }
            for n in 1..<min(5, lines.count) {
                let title = lines.prefix(n).joined(separator: " ")
                let author = lines[n]
                guard title.count >= 5, title.count <= 250, author.count >= 4, author.count <= 100,
                      author.contains(" "), author.contains(where: \.isLetter), !author.contains(where: \.isNumber),
                      fields["title"].map({ key($0) == key(title) }) ?? headings.prefix(offset).contains(key(title)),
                      fields["author"].map({ personKey($0) == personKey(author) }) ?? copyright.contains(key(author)) else { continue }
                result["title"] = fields["title"] ?? (title == title.uppercased() ? title.capitalized : title)
                result["author"] = fields["author"] ?? (author == author.uppercased() ? author.capitalized : author)
                return result
            }
        }
        // A unique copyright-page ISBN can still be checked against a catalogue.
        if let selected { return ["isbn": selected] }
        return nil
    }

    static func evidence(in pages: [String], title: String) -> Evidence? {
        let expected = key(title)
        guard expected.count >= 8 else { return nil }
        for page in pages {
            let lines = Array(page.split(whereSeparator: \.isNewline).prefix(18).map {
                $0.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty })
            for index in lines.indices.prefix(8) where index > 0 {
                guard let (before, edition) = editionSuffix(lines[index]), before.isEmpty,
                      (0..<index).contains(where: { key(lines[$0..<index].joined(separator: " ")) == expected }) else { continue }
                let names = lines.dropFirst(index + 1).map(personKey)
                return Evidence(title: title.trimmingCharacters(in: .whitespacesAndNewlines), edition: edition, contributorLines: names)
            }
        }
        return nil
    }

    static func localEvidence(_ record: ReferenceRecord, repository: ReferenceRepository) throws -> ReferencePDFMetadata.Extraction? {
        guard canLookUp(record), record.fields["pii"].flatMap(ReferencePaperLookup.normalisePII) == nil else { return nil }
        for attachment in record.attachments.prefix(3) {
            try Task.checkCancellation()
            let url = repository.attachmentURL(attachment)
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 200_000_000,
                  let pdf = PDFDocument(url: url), !pdf.isLocked else { continue }
            let extraction = ReferencePDFMetadata.extract(pdf, fallback: record.title)
            if matchesLocalEvidence(extraction, for: record) { return extraction }
        }
        return nil
    }

    static func canLookUp(_ record: ReferenceRecord) -> Bool {
        record.fields["journal"]?.isEmpty != false && record.fields["booktitle"]?.isEmpty != false
            && record.fields["type"]?.isEmpty != false && ReferenceRecognition.archiveID(record) == nil
            && !ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "").hasPrefix("10.")
            && (record.type == "article" || record.type == "book" || record.type == "misc")
    }

    static func matchesLocalEvidence(_ extraction: ReferencePDFMetadata.Extraction, for record: ReferenceRecord) -> Bool {
        guard extraction.book != nil || extraction.fields["isbn"] != nil else { return false }
        if let identifier = record.fields["isbn"].flatMap(isbn) {
            return identifier == extraction.fields["isbn"] || (extraction.fields["isbn"] == nil
                && key(record.title) == key(extraction.fields["title"] ?? ""))
        }
        return key(record.title) == key(extraction.fields["title"] ?? "")
    }

    static func matchesPDF(_ fields: [String: String], for record: ReferenceRecord) -> Bool {
        let title = key(record.title)
        guard !ReferencePDFMetadata.placeholderTitle(record.title), !title.isEmpty, title == key(fields["title"] ?? "") else { return false }
        let wanted = isbn(record.fields["isbn"] ?? ""), found = isbn(fields["isbn"] ?? "")
        if let wanted, let found, wanted != found { return false }
        if let edition = record.fields["edition"], let actual = fields["edition"],
           editionNumber(edition) != editionNumber(actual) { return false }
        let authors = Set(ReferenceText.authors(record.contributors).map(personKey).filter { !$0.isEmpty })
        let printed = Set(ReferenceText.authors(fields["author"] ?? "").map(personKey))
        if !authors.isEmpty, !printed.isEmpty, authors != printed { return false }
        return title.count >= 20 || (wanted != nil && wanted == found) || (!authors.isEmpty && authors == printed)
    }

    static func hasPrintedTitle(_ title: String, in pdf: PDFDocument) -> Bool {
        let expected = key(title)
        guard expected.count >= 5, !ReferencePDFMetadata.placeholderTitle(title) else { return false }
        let pages = (0..<min(10, pdf.pageCount)).lazy.map { index in
            String((pdf.page(at: index)?.string ?? "").prefix(6000))
        }
        for page in pages {
            if Task.isCancelled || isCopyrightPage(page) { break }
            let lines = Array(page.split(whereSeparator: \.isNewline).prefix(24))
            for start in lines.indices {
                for end in (start + 1)...min(start + 4, lines.count) {
                    if key(lines[start..<end].joined(separator: " ")) == expected { return true }
                }
            }
        }
        return false
    }

    static let crossrefTypes = ["book", "monograph", "edited-book", "reference-book"]

    static func sameEdition(_ local: ReferenceRecord, _ fetched: ReferenceRecord) -> Bool {
        guard fetched.type == "book" else { return false }
        if let identifier = isbn(local.fields["isbn"] ?? "") {
            guard identifier == isbn(fetched.fields["isbn"] ?? "") else { return false }
        } else {
            guard !key(local.title).isEmpty, key(local.title) == key(fetched.title) else { return false }
        }
        if let edition = local.fields["edition"], let actual = fetched.fields["edition"],
           editionNumber(edition) != editionNumber(actual) { return false }
        if ReferencePDFMetadata.unreliableAuthor(local.authors, title: local.title), local.editors.isEmpty { return true }
        let names = Set(ReferenceText.authors(local.contributors).map(personKey))
        return names.isEmpty || names == Set(ReferenceText.authors(fetched.contributors).map(personKey))
    }

    static func titleMatchesAuthorList(_ local: ReferenceRecord, of fetched: ReferenceRecord) -> Bool {
        guard fetched.type == "book", let identifier = isbn(local.fields["isbn"] ?? ""),
              identifier == isbn(fetched.fields["isbn"] ?? ""), local.contributors.isEmpty,
              local.originalCitation.isEmpty, local.zotero == nil else { return false }
        let authors = ReferenceText.authors(fetched.authors)
        return authors.count > 1 && key(local.title) == authors.map(personKey).joined()
    }

    static func metadata(_ record: ReferenceRecord, evidence: Evidence?, doiHint: String? = nil, deadline: Date,
                         cache: ReferenceMetadataCache? = nil,
                         load: @Sendable (URL, Date) async throws -> Data = { try await ReferencePaperLookup.bookData($0, deadline: $1) }) async throws -> ReferenceRecord? {
        guard canLookUp(record) else { return nil }
        if let identifier = isbn(record.fields["isbn"] ?? "") {
            func matches(_ book: ReferenceRecord) -> Bool {
                sameEdition(record, book) && evidence?.matches(ReferenceText.authors(book.authors)) != false
            }
            let cached = await cache?.record(for: .isbn(identifier)).flatMap { matches($0) ? $0 : nil }
            if let cached, doiHint == nil || cached.fields["doi"] == doiHint { return cached }
            if let doiHint, let url = ReferencePaperLookup.crossrefDOIURL(doiHint),
               let bytes = try await available(url, deadline: min(deadline, Date().addingTimeInterval(3)), load: load),
               let book = try? ReferencePaperLookup.parseCrossref(bytes, single: true, matchingISBN: identifier).first,
               book.fields["doi"] == doiHint, matches(book) {
                await cache?.store(book, for: .isbn(identifier))
                return book
            }
            if let cached { return cached }
            let filters = (["isbn:" + identifier] + crossrefTypes.map { "type:" + $0 }).joined(separator: ",")
            for url in [catalogueISBN(identifier), endpoint("https://api.crossref.org/works", [
                .init(name: "filter", value: filters), .init(name: "rows", value: "5")
            ])] {
                guard let bytes = try await available(url, deadline: deadline, load: load) else { continue }
                if url.host == "openlibrary.org" {
                    if let book = try? catalogueRecord(bytes, isbn: identifier), matches(book) {
                        await cache?.store(book, for: .isbn(identifier))
                        return book
                    }
                } else if let results = try? ReferencePaperLookup.parseCrossref(bytes, single: false, matchingISBN: identifier) {
                    let exact = results.filter(matches)
                    if exact.count == 1, let book = exact.first {
                        await cache?.store(book, for: .isbn(identifier))
                        return book
                    }
                }
            }
            return nil
        }
        guard let evidence, evidence.title.count <= 250 else { return nil }
        let search = endpoint("https://openlibrary.org/search.json", [
            .init(name: "title", value: evidence.title), .init(name: "fields", value: "key,title,author_name,author_key"),
            .init(name: "limit", value: "6")
        ])
        guard let bytes = try await available(search, deadline: deadline, load: load) else { return nil }
        let response = try object(bytes)
        guard let works = response["docs"] as? [[String: Any]],
              (response["numFound"] as? Int ?? works.count) <= works.count else { return nil }
        let matching = works.prefix(6).filter { work in
            key(work["title"] as? String ?? "") == key(evidence.title) && evidence.matches(work["author_name"] as? [String] ?? [])
        }
        let count = matching.map { ($0["author_name"] as? [String] ?? []).count }.max() ?? 0
        let exact = matching.filter { ($0["author_name"] as? [String] ?? []).count == count }
        guard exact.count == 1, let work = exact.first, let id = work["key"] as? String,
              id.range(of: #"^/works/OL[0-9]+W$"#, options: .regularExpression) != nil else { return nil }
        let url = URL(string: "https://openlibrary.org" + id + "/editions.json?limit=20")!
        guard let data = try await available(url, deadline: deadline, load: load) else { return nil }
        let catalogue = try object(data)
        guard let editions = catalogue["entries"] as? [[String: Any]],
              (catalogue["size"] as? Int ?? editions.count) <= editions.count else { return nil }
        let authorKeys = Set(work["author_key"] as? [String] ?? [])
        let identities = Set(editions.prefix(20).compactMap { entry -> String? in
            let title = entry["title"] as? String ?? ""
            let (base, suffix) = editionSuffix(title) ?? (title, "")
            let edition = editionNumber(entry["edition_name"] as? String ?? suffix)
            let keys = (entry["authors"] as? [[String: String]] ?? []).compactMap { $0["key"]?.split(separator: "/").last.map(String.init) }
            guard key(base) == key(evidence.title), edition == evidence.edition,
                  !authorKeys.isEmpty, Set(keys) == authorKeys else { return nil }
            let isbns = Set(((entry["isbn_13"] as? [String] ?? []) + (entry["isbn_10"] as? [String] ?? [])).compactMap(isbn))
            return isbns.count == 1 ? isbns.first : nil
        })
        guard identities.count == 1, let identifier = identities.first,
              let result = try await available(catalogueISBN(identifier), deadline: deadline, load: load),
              var book = try catalogueRecord(result, isbn: identifier), evidence.matches(ReferenceText.authors(book.authors)),
              key(book.title) == key(evidence.title) else { return nil }
        book.fields["edition"] = evidence.edition
        return sameEdition(record, book) ? book : nil
    }

    static func surfBooks(_ title: String, deadline: Date,
                          load: @Sendable (URL, Date) async throws -> Data = { url, deadline in
        let precise = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "q" } == true
        return try await ReferencePaperLookup.bookData(url, deadline: deadline, timeout: precise ? 8 : 4)
    }) async throws -> [ReferenceRecord] {
        let mainTitle = String(title.prefix { $0 != ":" }).trimmingCharacters(in: .whitespacesAndNewlines)
        if let colon = title.firstIndex(of: ":") {
            let subtitle = String(title[title.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !mainTitle.isEmpty && !subtitle.isEmpty {
                let precise = endpoint("https://openlibrary.org/search.json", [
                    .init(name: "title", value: mainTitle), .init(name: "q", value: subtitle),
                    .init(name: "fields", value: "key,title,author_name,editions,editions.key,editions.title,editions.subtitle,editions.publish_date,editions.isbn"),
                    .init(name: "limit", value: "8"),
                ])
                if let data = try await available(precise, deadline: deadline, load: load) {
                    if let editions = try? surfEditions(data, title: mainTitle, subtitle: subtitle), !editions.isEmpty { return editions }
                }
            }
        }
        let search = endpoint("https://openlibrary.org/search.json", [
            .init(name: "title", value: mainTitle),
            .init(name: "fields", value: "key,title,author_name,first_publish_year"),
            .init(name: "limit", value: "8"),
        ])
        let data = try await load(search, deadline)
        let docs = try object(data)["docs"] as? [[String: Any]] ?? []
        return docs.prefix(8).compactMap { work in
            guard let title = work["title"] as? String, !title.isEmpty, title.count <= 500,
                  let id = work["key"] as? String, id.range(of: #"^/works/OL[0-9]+W$"#, options: .regularExpression) != nil
            else { return nil }
            var fields = ["title": title, "url": "https://openlibrary.org" + id]
            if let year = work["first_publish_year"] as? Int { fields["year"] = String(year) }
            if let authors = work["author_name"] as? [String], !authors.isEmpty {
                fields["author"] = authors.prefix(20).joined(separator: " and ")
            }
            return ReferenceRecord(type: "book", fields: fields)
        }
    }

    static func surfEditions(_ data: Data, title: String, subtitle: String) throws -> [ReferenceRecord] {
        guard !key(title).isEmpty, !key(subtitle).isEmpty else { return [] }
        let works = try object(data)["docs"] as? [[String: Any]] ?? []
        return works.prefix(8).compactMap { work in
            guard let workTitle = work["title"] as? String, key(workTitle) == key(title),
                  let editions = work["editions"] as? [String: Any],
                  let entries = editions["docs"] as? [[String: Any]] else { return nil }
            for entry in entries.prefix(10) {
                guard let id = entry["key"] as? String, id.range(of: #"^/books/OL[0-9]+M$"#, options: .regularExpression) != nil,
                      let editionTitle = entry["title"] as? String, key(editionTitle) == key(title),
                      let rawSubtitle = entry["subtitle"] as? String, rawSubtitle.count <= 500 else { continue }
                let cleaned = rawSubtitle.replacingOccurrences(of: #"(?i)\s*\([1-9][0-9]?(?:st|nd|rd|th)?\s+edition\)\s*$"#,
                                                               with: "", options: .regularExpression)
                guard key(cleaned) == key(subtitle) else { continue }
                var fields = ["title": editionTitle + ": " + cleaned, "url": "https://openlibrary.org" + id]
                if let names = work["author_name"] as? [String], !names.isEmpty { fields["author"] = names.prefix(20).joined(separator: " and ") }
                if let dates = entry["publish_date"] as? [String], let date = dates.first,
                   let range = date.range(of: #"\b(?:1[5-9]|20)[0-9]{2}\b"#, options: .regularExpression) {
                    fields["year"] = String(date[range])
                }
                if let numbers = entry["isbn"] as? [String], let identifier = numbers.compactMap({ isbn($0) }).first { fields["isbn"] = identifier }
                return ReferenceRecord(type: "book", fields: fields)
            }
            return nil
        }
    }

    private static func available(_ url: URL, deadline: Date, load: @Sendable (URL, Date) async throws -> Data) async throws -> Data? {
        do { return try await load(url, deadline) }
        catch { try Task.checkCancellation(); try NetworkAccess.requireOnline(); return nil }
    }

    private static func catalogueISBN(_ identifier: String) -> URL {
        endpoint("https://openlibrary.org/api/books", [
            .init(name: "bibkeys", value: "ISBN:" + identifier), .init(name: "jscmd", value: "data"), .init(name: "format", value: "json")
        ])
    }

    private static func catalogueRecord(_ data: Data, isbn identifier: String) throws -> ReferenceRecord? {
        guard let entry = try object(data)["ISBN:" + identifier] as? [String: Any],
              let raw = entry["title"] as? String, !raw.isEmpty, raw.count <= 500,
              let identifiers = entry["identifiers"] as? [String: [String]],
              ((identifiers["isbn_13"] ?? []) + (identifiers["isbn_10"] ?? [])).contains(where: { isbn($0) == identifier }) else { return nil }
        let (title, edition) = editionSuffix(raw) ?? (raw, "")
        var book = ReferenceRecord()
        book.type = "book"
        book.fields = ["title": title, "isbn": identifier]
        if !edition.isEmpty { book.fields["edition"] = edition }
        func names(_ field: String) -> [String] {
            (entry[field] as? [[String: Any]] ?? []).prefix(40).compactMap {
                guard let name = $0["name"] as? String, !name.isEmpty, name.count <= 200,
                      name.rangeOfCharacter(from: CharacterSet(charactersIn: "{}\\\n\r")) == nil else { return nil }
                return name
            }
        }
        let authors = names("authors")
        guard !authors.isEmpty else { return nil }
        book.fields["author"] = authors.joined(separator: " and ")
        book.fields["publisher"] = names("publishers").first
        if let date = entry["publish_date"] as? String, let range = date.range(of: #"\b[12][0-9]{3}\b"#, options: .regularExpression) {
            book.fields["year"] = String(date[range])
        }
        return book
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    private static func endpoint(_ base: String, _ query: [URLQueryItem]) -> URL {
        var url = URLComponents(string: base)!
        url.queryItems = query
        return url.url!
    }

    private static func editionSuffix(_ source: String) -> (String, String)? {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = editionMarker.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let token = Range(match.range(at: 1), in: text), let suffix = Range(match.range, in: text),
              let edition = editionNumber(String(text[token])) else { return nil }
        return (text[..<suffix.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: " ,:–-")), edition)
    }

    private static func editionNumber(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = editionMarker.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let token = Range(match.range(at: 1), in: text) {
            return editionNumber(String(text[token]))
        }
        if let range = text.range(of: #"^[1-9][0-9]?(?:(?:st|nd|rd|th))?$"#, options: [.regularExpression, .caseInsensitive]) {
            return String(text[range].prefix(while: \.isNumber))
        }
        let words = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"]
        return words.firstIndex(of: text.lowercased()).map { String($0 + 1) }
    }

    private static func personKey(_ value: String) -> String {
        let parts = value.split(separator: ",")
        return key(parts.count == 2 ? parts.reversed().joined(separator: " ") : value)
    }

    private static func key(_ value: String) -> String {
        String(ReferenceText.display(value).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")).filter { $0.isLetter || $0.isNumber })
    }
}
