import Foundation

enum SurfSearch {
    typealias Source = @Sendable () async throws -> [ReferenceRecord]

    static func trace(_ message: @autoclosure () -> String) {
        guard ProcessInfo.processInfo.environment["REMILE_SURF_DIAGNOSTICS"] == "1" else { return }
        FileHandle.standardError.write(Data(("[Surf] " + message() + "\n").utf8))
    }

    static let crossrefTypes = Set(ReferenceBookLookup.crossrefTypes + [
        "journal-article", "proceedings-article", "proceedings", "book-chapter", "posted-content",
        "dataset", "software", "report", "standard", "dissertation",
    ])
    static let dataCiteTypes: [String: String] = [
        "journalarticle": "article", "book": "book", "bookchapter": "incollection",
        "conferencepaper": "inproceedings", "conferenceproceeding": "proceedings",
        "dataset": "dataset", "software": "software", "computationalnotebook": "software",
        "preprint": "misc", "report": "techreport", "standard": "manual",
        "dissertation": "thesis", "webpage": "online",
    ]

    static func kindLabel(_ record: ReferenceRecord) -> String {
        if isPreprint(record) { return "Preprint" }
        return switch record.type {
        case "dataset": "Dataset"
        case "software": "Software"
        case "proceedings": "Proceedings"
        case "inbook", "incollection": "Book chapter"
        case "thesis": "Thesis"
        default: ReferenceKind.classify(record).label
        }
    }

    static func isPreprint(_ record: ReferenceRecord) -> Bool {
        ReferenceKind.classify(record) == .preprint
            || ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "").hasPrefix("10.48550/arxiv.")
    }

    static func archiveTitleQuery(_ query: String) -> String {
        tokens(query).filter { !stopWords.contains($0) }.map { "ti:" + $0 }.joined(separator: " AND ")
    }

    static func discoveryTitleQuery(_ query: String) -> String {
        let words = tokens(query)
        guard words.count > 8 else { return query }
        let mainTitle = tokens(String(query.prefix { $0 != ":" }))
        // Keep distinctive terms while allowing for a clipped last word or garbled subtitle.
        let phrase = mainTitle.count >= 8 && mainTitle.count < words.count ? mainTitle[...] : words.dropLast()
        return phrase.joined(separator: " ")
    }

    static func doiIdentifier(_ query: String) -> String {
        if let components = URLComponents(string: query),
           components.scheme?.lowercased() == "https", components.host != nil {
            let identifiers = ReferencePDFMetadata.dois(in: components.path)
            if identifiers.count == 1, let doi = identifiers.first { return doi }
        }
        return ReferenceDuplicates.normaliseDOI(query)
    }

    static func archiveIdentifier(_ query: String) -> String? {
        let value = query.lowercased().hasPrefix("arxiv:") ? String(query.dropFirst(6)) : query
        let identifier = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return ReferencePDFMetadata.arxivID(in: "arXiv:" + identifier) == identifier ? identifier : nil
    }

    static func firstIdentifierMatch(_ sources: [Source], doi: String) async throws -> ReferenceRecord? {
        try await withThrowingTaskGroup(of: (Int, Result<[ReferenceRecord], Error>).self) { group in
            for (index, load) in sources.enumerated() {
                group.addTask {
                    do { return (index, .success(try await load())) }
                    catch { return (index, .failure(error)) }
                }
            }
            var failures: [Int: Error] = [:]
            for try await (index, outcome) in group {
                try Task.checkCancellation()
                switch outcome {
                case .success(let records):
                    if let record = records.first(where: { $0.fields["doi"] == doi && !isSupplement($0.displayTitle) }) {
                        group.cancelAll()
                        return record
                    }
                case .failure(let error):
                    failures[index] = error
                }
            }
            try Task.checkCancellation()
            if let error = orderedFailure(failures) { throw error }
            return nil
        }
    }

    private static func orderedFailure(_ failures: [Int: Error]) -> Error? {
        let errors = failures.sorted { $0.key < $1.key }.map(\.value)
        return errors.first(where: ReferencePDFResolver.isTransient) ?? errors.first
    }

    static func collect(_ sources: [Source], query: String, sourceNames: [String] = [],
                        onFinished: (@MainActor ([String]) -> Void)? = nil,
                        onResults: (@MainActor ([ReferenceRecord]) -> Void)? = nil) async throws -> [ReferenceRecord] {
        try await withThrowingTaskGroup(of: (Int, Result<[ReferenceRecord], Error>).self) { group in
            for (index, load) in sources.enumerated() {
                group.addTask {
                    let start = Date()
                    let name = sourceNames.indices.contains(index) ? sourceNames[index] : String(index)
                    do {
                        let records = try await load()
                        trace("source=\(name) outcome=success count=\(records.count) seconds=\(Date().timeIntervalSince(start))")
                        return (index, .success(records))
                    } catch {
                        let failure = error as NSError
                        trace("source=\(name) outcome=error domain=\(failure.domain) code=\(failure.code) seconds=\(Date().timeIntervalSince(start))")
                        return (index, .failure(error))
                    }
                }
            }
            var batches = Array(repeating: [ReferenceRecord](), count: sources.count)
            var ranked: [ReferenceRecord] = []
            var failures: [Int: Error] = [:]
            for try await (index, result) in group {
                try Task.checkCancellation()
                switch result {
                case .success(let records) where !records.isEmpty:
                    batches[index] = records
                    let updated = relevant(batches.flatMap { $0 }, to: query)
                    trace("source=\(index) candidates=\(batches.reduce(0) { $0 + $1.count }) ranked=\(updated.count)")
                    if updated != ranked { await onResults?(updated) }
                    ranked = updated
                case .failure(let error): failures[index] = error
                default: break
                }
            }
            let failedSources = failures.keys.sorted().map { sourceNames.indices.contains($0) ? sourceNames[$0] : String($0) }
            await onFinished?(failedSources)
            if ranked.isEmpty, let error = orderedFailure(failures) { throw error }
            trace("final=\(ranked.count) failedSources=\(failures.count)")
            return ranked
        }
    }

    static func settledResults(_ latest: [ReferenceRecord], earlier: [ReferenceRecord], incomplete: Bool, limit: Int = 20) -> [ReferenceRecord] {
        guard incomplete else { return latest }
        var dois = Set<String>(), isbns = Set<String>(), urls = Set<String>(), ids = Set<UUID>()
        var records: [ReferenceRecord] = []
        for record in latest + earlier {
            let doi = ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "")
            let isbn = record.type == "book" ? ReferenceBookLookup.isbn(record.fields["isbn"] ?? "") : nil
            let url = record.fields["url"] ?? ""
            let urlKey = url.isEmpty ? "" : record.type + "|" + tokens(record.displayTitle).joined(separator: " ") + "|" + url
            if ids.contains(record.id) || (!doi.isEmpty && dois.contains(doi)) ||
                (isbn.map { isbns.contains($0) } ?? false) || (!urlKey.isEmpty && urls.contains(urlKey)) { continue }
            guard records.count < limit else { break }
            ids.insert(record.id)
            if !doi.isEmpty { dois.insert(doi) }
            if let isbn { isbns.insert(isbn) }
            if !urlKey.isEmpty { urls.insert(urlKey) }
            records.append(record)
        }
        return records
    }

    static func opensAtSource(_ record: ReferenceRecord) -> Bool {
        record.type == "dataset" || record.type == "software" || ReferenceKind.classify(record) == .webpage
    }

    static func isSupplement(_ title: String) -> Bool {
        title.range(
            of: #"(?i)^\s*(?:(?:supplement(?:al|ary)?|supporting)\s+(?:information|material|file|figure|table)\b|(?:fig(?:ure)?\.?|table)\s*[a-z]?\d+[a-z]?\b)"#,
            options: .regularExpression
        ) != nil
    }

    static func relevant(_ candidates: [ReferenceRecord], to query: String, limit: Int = 20) -> [ReferenceRecord] {
        let phrase = tokens(query)
        let terms = Set(phrase).subtracting(stopWords)
        let required = terms.isEmpty ? Set(phrase) : terms
        guard !required.isEmpty else { return [] }
        let phraseKey = phrase.joined(separator: " ")
        let joinedPhrase = phrase.count >= 6 ? phrase.joined() : nil
        let ranked = candidates.enumerated().compactMap { index, record -> (Int, Int, ReferenceRecord)? in
            guard !isSupplement(record.displayTitle) else { return nil }
            let title = tokens(record.displayTitle)
            let titleTerms = Set(title)
            let matches = required.intersection(titleTerms).count
            let metadata = tokens([record.displayContributors, ReferenceColumn.publication.value(record), record.year]
                .joined(separator: " "))
            let titleKey = title.joined(separator: " ")
            let score: Int
            if titleKey == phraseKey || joinedPhrase.map({ $0 == title.joined() }) == true {
                score = 1_000
            } else if record.type == "book", let colon = query.firstIndex(of: ":"),
                      tokens(String(query[..<colon])) == title {
                score = 800
            } else if let colon = record.displayTitle.firstIndex(of: ":"),
                      tokens(String(record.displayTitle[..<colon])) == phrase {
                score = 800
            } else if (titleKey + " ").hasPrefix(phraseKey + " ") || matchesClippedTitle(phrase, title) {
                score = 650
            } else if (" " + titleKey + " ").contains(" " + phraseKey + " ") {
                score = 500
            } else if required.isSubset(of: titleTerms.union(metadata)) {
                score = matches
            } else {
                return nil
            }
            return (score, index, record)
        }.sorted { a, b in
            if a.0 != b.0 { return a.0 > b.0 }
            if a.0 == 1_000 {
                if isPreprint(a.2) != isPreprint(b.2) { return !isPreprint(a.2) }
                let namedBookA = a.2.type == "book" && !a.2.displayContributors.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let namedBookB = b.2.type == "book" && !b.2.displayContributors.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if namedBookA != namedBookB { return namedBookA }
                let journalA = a.2.type == "article" && a.2.fields["journal"]?.isEmpty == false
                let journalB = b.2.type == "article" && b.2.fields["journal"]?.isEmpty == false
                if journalA != journalB { return journalA }
                let versionedA = ["software", "dataset"].contains(a.2.type)
                let versionedB = ["software", "dataset"].contains(b.2.type)
                if versionedA != versionedB { return versionedA }
                if versionedA {
                    let dateA = a.2.fields["date"] ?? a.2.year
                    let dateB = b.2.fields["date"] ?? b.2.year
                    if dateA != dateB { return dateA > dateB }
                }
                let namedA = !a.2.displayContributors.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let namedB = !b.2.displayContributors.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if namedA != namedB { return namedA }
            }
            if a.0 == 800 {
                let newerA = ["software", "dataset"].contains(a.2.type) ? a.2.year : ""
                let newerB = ["software", "dataset"].contains(b.2.type) ? b.2.year : ""
                if newerA != newerB { return newerA > newerB }
            }
            return a.1 < b.1
        }

        var seen: [String: Int] = [:]
        var seenISBN = Set<String>()
        var results: [ReferenceRecord] = []
        for (_, _, record) in ranked {
            let doi = ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "")
            let isbn = record.type == "book" ? ReferenceBookLookup.isbn(record.fields["isbn"] ?? "") : nil
            if !doi.isEmpty, let position = seen[doi] {
                if results[position].type == record.type, ["software", "dataset"].contains(record.type) {
                    for field in ["version", "date"] where results[position].fields[field]?.isEmpty != false {
                        if let value = record.fields[field], !value.isEmpty { results[position].fields[field] = value }
                    }
                }
                continue
            }
            if results.count >= limit { continue }
            if let isbn, seenISBN.contains(isbn) { continue }
            if !doi.isEmpty { seen[doi] = results.count }
            if let isbn { seenISBN.insert(isbn) }
            results.append(record)
        }
        return results
    }

    private static func matchesClippedTitle(_ query: [String], _ title: [String]) -> Bool {
        guard query.count >= 6, title.count >= query.count, let last = query.last,
              last.count >= 4, last.allSatisfy(\.isLetter) else { return false }
        let continuation = title[query.count - 1]
        return continuation.count > last.count && continuation.hasPrefix(last)
            && title.prefix(query.count - 1).elementsEqual(query.dropLast())
    }

    private static let stopWords: Set<String> = ["a", "an", "and", "by", "for", "in", "of", "on", "the", "to", "with"]

    private static func tokens(_ value: String) -> [String] {
        let normalised = value.precomposedStringWithCompatibilityMapping.replacingOccurrences(of: "&", with: " and ")
        let expanded: String
        if normalised.unicodeScalars.contains(where: { (0x0370...0x03FF).contains($0.value) }) {
            expanded = normalised.unicodeScalars.map { scalar -> String in
                guard (0x0370...0x03FF).contains(scalar.value), let name = scalar.properties.name else { return String(scalar) }
                for prefix in ["GREEK SMALL LETTER ", "GREEK CAPITAL LETTER "] where name.hasPrefix(prefix) {
                    let letter = name.dropFirst(prefix.count)
                    if !letter.contains(" ") { return String(letter).lowercased() }
                }
                return String(scalar)
            }.joined()
        } else {
            expanded = normalised
        }
        return expanded
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }
}
