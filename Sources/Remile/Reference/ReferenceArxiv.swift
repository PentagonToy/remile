import Foundation

/// The submission date belongs to the preprint. A revision is not a new publication year.
enum ReferenceArxiv {
    static func parse(_ data: Data, expectedID: String) throws -> ReferenceRecord {
        let entries = try read(data)
        guard entries.count == 1, let entry = entries.first, let id = entry.id,
              base(id) == base(expectedID), (!expectedID.contains("v") || id == expectedID),
              let record = record(entry, id: expectedID) else {
            throw ReferenceFailure("The archive record did not match this paper.")
        }
        return record
    }

    static func parseSearch(_ data: Data) throws -> [ReferenceRecord] {
        try read(data).compactMap { entry in
            guard let id = entry.id, var record = record(entry, id: base(id)) else { return nil }
            record.fields["doi"] = "10.48550/arxiv." + base(id).lowercased()
            return record
        }
    }

    private static func read(_ data: Data) throws -> [Entry] {
        let reader = EntryReader(), parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false; parser.delegate = reader
        guard parser.parse() else { throw ReferenceFailure("The archive returned an unreadable response.") }
        return reader.entries
    }

    private static func record(_ entry: Entry, id: String) -> ReferenceRecord? {
        guard let title = entry.fields["title"], !title.isEmpty,
              let published = entry.fields["published"],
              published.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T"#, options: .regularExpression) != nil,
              !entry.authors.isEmpty else { return nil }
        var record = ReferenceRecord(); record.type = "misc"
        record.fields = ["title": title, "author": entry.authors.joined(separator: " and "), "year": String(published.prefix(4)), "date": String(published.prefix(10)), "eprint": id, "archiveprefix": "arXiv", "entrysubtype": "preprint", "url": "https://arxiv.org/abs/" + id]
        if let abstract = entry.fields["summary"], !abstract.isEmpty { record.fields["abstract"] = abstract }
        return record
    }

    static func base(_ id: String) -> String { id.replacingOccurrences(of: #"v[0-9]+$"#, with: "", options: .regularExpression) }

    private struct Entry {
        var fields: [String: String] = [:]
        var authors: [String] = []
        var id: String? { ReferencePDFMetadata.arxivID(in: fields["id"] ?? "") }
    }

    private final class EntryReader: NSObject, XMLParserDelegate {
        var entries: [Entry] = []
        private var entry: Entry?, stack: [String] = [], value = ""
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            stack.append(name); value = ""
            if name == "entry" { entry = Entry() }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { value += string }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let text = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if name == "entry", let entry { entries.append(entry); self.entry = nil }
            else if entry != nil {
                if name == "name", stack.dropLast().last == "author", !text.isEmpty { entry?.authors.append(text) }
                else if stack.dropLast().last == "entry", ["id", "title", "published", "summary"].contains(name) { entry?.fields[name] = text }
            }
            _ = stack.popLast(); value = ""
        }
    }
}

actor ReferenceArchivePacing {
    static let shared = ReferenceArchivePacing()
    private var next = ContinuousClock.now
    func wait(deadline: Date = .distantFuture) async throws {
        while next > .now {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0, ContinuousClock.now.duration(to: next) < .seconds(remaining) else {
                throw ReferenceFailure("arXiv lookup timed out.", retryable: true)
            }
            try await Task.sleep(until: next, clock: .continuous)
        }
        try Task.checkCancellation()
        guard deadline > Date() else { throw ReferenceFailure("arXiv lookup timed out.", retryable: true) }
        next = ContinuousClock.now.advanced(by: .seconds(3))
    }
}
