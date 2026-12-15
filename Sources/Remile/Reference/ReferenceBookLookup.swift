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
        pattern: #"(?im)^\h*ISBN(?:\h*[-–]\h*1[03]|\h+1[03](?=\h*:))?\h*:?\h*([0-9X][0-9X\h\-–]{8,26})(?![0-9X])"#)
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

    static func isbn(in pages: [String]) -> String? {
        let front = pages.flatMap { $0.split(whereSeparator: \.isNewline).prefix(40) }
            .prefix { !$0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("abstract") }
            .joined(separator: "\n")
        let values = isbnLabel.matches(in: front, range: NSRange(front.startIndex..., in: front)).compactMap { match in
            Range(match.range(at: 1), in: front).flatMap { isbn(String(front[$0])) }
        }
        return Set(values).count == 1 ? values.first : nil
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
        guard canLookUp(record) else { return nil }
        for attachment in record.attachments.prefix(3) {
            try Task.checkCancellation()
            let url = repository.attachmentURL(attachment)
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 200_000_000,
                  let pdf = PDFDocument(url: url), !pdf.isLocked else { continue }
            let extraction = ReferencePDFMetadata.extract(pdf, fallback: record.title)
            if extraction.book != nil || extraction.fields["isbn"] != nil {
                guard key(record.title) == key(extraction.fields["title"] ?? "") else { continue }
                return extraction
            }
        }
        return nil
    }

    static func canLookUp(_ record: ReferenceRecord) -> Bool {
        record.fields["journal"]?.isEmpty != false && record.fields["booktitle"]?.isEmpty != false
            && record.fields["type"]?.isEmpty != false && ReferenceRecognition.archiveID(record) == nil
            && !ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "").hasPrefix("10.")
            && (record.type == "article" || record.type == "book" || record.type == "misc")
    }

    static func sameEdition(_ local: ReferenceRecord, _ fetched: ReferenceRecord) -> Bool {
        guard fetched.type == "book" else { return false }
        if let identifier = isbn(local.fields["isbn"] ?? "") {
            guard identifier == isbn(fetched.fields["isbn"] ?? "") else { return false }
        } else {
            guard !key(local.title).isEmpty, key(local.title) == key(fetched.title) else { return false }
        }
        if let edition = local.fields["edition"], let actual = fetched.fields["edition"],
           editionNumber(edition) != editionNumber(actual) { return false }
        let names = Set(ReferenceText.authors(local.contributors).map(personKey))
        return names.isEmpty || names == Set(ReferenceText.authors(fetched.contributors).map(personKey))
    }

    static func metadata(_ record: ReferenceRecord, evidence: Evidence?, deadline: Date,
                         load: @Sendable (URL, Date) async throws -> Data = { try await ReferencePaperLookup.bookData($0, deadline: $1) }) async throws -> ReferenceRecord? {
        guard canLookUp(record) else { return nil }
        if let identifier = isbn(record.fields["isbn"] ?? "") {
            for url in [catalogueISBN(identifier), endpoint("https://api.crossref.org/works", [
                .init(name: "filter", value: "isbn:" + identifier), .init(name: "rows", value: "5")
            ])] {
                guard let bytes = try await available(url, deadline: deadline, load: load) else { continue }
                if url.host == "openlibrary.org" {
                    if let book = try? catalogueRecord(bytes, isbn: identifier), sameEdition(record, book),
                       evidence?.matches(ReferenceText.authors(book.authors)) != false { return book }
                } else if let results = try? ReferencePaperLookup.parseCrossref(bytes, single: false) {
                    let matches = results.filter { sameEdition(record, $0) && evidence?.matches(ReferenceText.authors($0.authors)) != false }
                    if matches.count == 1 { return matches.first }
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
