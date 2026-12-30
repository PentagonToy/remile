import Foundation
import PDFKit

/// Reversible formatting proposals. Applying them is an explicit, revision-checked action.
enum ReferenceCleanup {
    struct Change: Identifiable, Sendable {
        let before: ReferenceRecord
        let after: ReferenceRecord
        var requiresReview = false
        var id: UUID { before.id }
        var fields: [String] {
            var changed = Set(before.fields.keys).union(after.fields.keys).filter { before.fields[$0] != after.fields[$0] }
            if before.type != after.type { changed.insert("@type") }
            if before.key != after.key { changed.insert("@key") }
            return changed.sorted()
        }

        func value(_ field: String, in record: ReferenceRecord) -> String? {
            switch field {
            case "@type": return record.type
            case "@key": return record.availableCitationKey
            default: return record.fields[field]
            }
        }
    }
    /// Independent public lookups share a small concurrency window, preserving provider pacing.
    @MainActor static func lookup(_ records: [ReferenceRecord], load: @escaping @Sendable (ReferenceRecord) async throws -> ReferenceRecord = { try await ReferencePaperLookup.metadata(for: $0) }, receive: (ReferenceRecord, ReferenceRecord?) -> Void) async throws {
        try Task.checkCancellation(); try NetworkAccess.requireOnline()
        try await withThrowingTaskGroup(of: (Int, ReferenceRecord?).self) { group in
            var next = 0
            while next < min(3, records.count) {
                let index = next, record = records[next]
                group.addTask { (index, try await lookupOne(record, load: load)) }
                next += 1
            }
            while let (index, fetched) = try await group.next() {
                try Task.checkCancellation(); try NetworkAccess.requireOnline()
                receive(records[index], fetched)
                if next < records.count {
                    let index = next, record = records[next]
                    group.addTask { (index, try await lookupOne(record, load: load)) }
                    next += 1
                }
            }
        }
    }
    private static func lookupOne(_ record: ReferenceRecord, load: @Sendable (ReferenceRecord) async throws -> ReferenceRecord) async throws -> ReferenceRecord? {
        do { try Task.checkCancellation(); return try await load(record) }
        catch is CancellationError { throw CancellationError() }
        catch { try Task.checkCancellation(); return nil }
    }
    static func needsLookup(_ record: ReferenceRecord) -> Bool {
        ReferenceRecognition.eligible(record) && (record.contributors.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || record.year.isEmpty || ReferencePDFMetadata.placeholderTitle(record.title, journal: record.fields["journal"]) || ReferencePDFMetadata.unreliableAuthor(record.authors, title: record.title) || (record.fields["abstract"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    /// Preview only. Applying keeps the existing revision check and Undo boundary.
    static func onlineChange(_ before: ReferenceRecord, local: ReferenceRecord, fetched: ReferenceRecord, reviewExisting: Bool = false,
                             keyRule: ReferenceKeyRule = .current) throws -> Change? {
        let filled = try ReferenceRecognition.merged(local, with: fetched, originalTitle: before.title)
        var after = filled
        if fetched.type == "book", before.attachments.count == 1, let file = before.attachments.first?.name,
           before.title == file || before.title == (file as NSString).deletingPathExtension,
           !ReferencePDFMetadata.placeholderTitle(fetched.title) {
            after.fields["title"] = fetched.title
        }
        let doi = ReferenceDuplicates.normaliseDOI(local.fields["doi"] ?? "")
        if reviewExisting, doi.hasPrefix("10."), doi == ReferenceDuplicates.normaliseDOI(fetched.fields["doi"] ?? ""),
           !(ReferenceMergePlan.published(local) && fetched.fields["entrysubtype"] == "preprint") {
            for field in ["title", "author", "editor", "year", "journal", "booktitle", "publisher", "volume", "number", "pages"] {
                guard let value = fetched.fields[field], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      ReferenceText.display(value) != ReferenceText.display(after.fields[field] ?? "") else { continue }
                if field == "author", ReferencePDFMetadata.unreliableAuthor(value, title: fetched.title) { continue }
                after.fields[field] = value
            }
            if fetched.editors.isEmpty, after.authors != local.authors, !local.editors.isEmpty {
                // A missing editor list only supports removing names that moved into the author list.
                let promoted = Set(ReferenceText.authors(after.authors).map(personName))
                    .subtracting(ReferenceText.authors(local.authors).map(personName))
                let editors = ReferenceText.authors(local.editors)
                let remaining = editors.filter { !promoted.contains(personName($0)) }
                if remaining.count != editors.count {
                    after.fields["editor"] = remaining.isEmpty ? nil : remaining.joined(separator: " and ")
                }
            }
        }
        after.key = keyRule.provisionalReplacement(for: after) ?? after.key
        if after.key != before.key { after.citationKeyPending = nil }
        guard after.fields != before.fields || after.type != before.type || after.key != before.key else { return nil }
        return Change(before: before, after: after, requiresReview: after.fields != filled.fields || (reviewExisting && local.fields["pii"] != nil))
    }

    private static func personName(_ source: String) -> String {
        let name = ReferenceText.display(source)
        let parts = name.split(separator: ",")
        let ordered = parts.count == 2 ? parts.reversed().joined(separator: " ") : name
        return ordered.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
    static func proposals(_ records: [ReferenceRecord], repository: ReferenceRepository) throws -> [Change] {
        var result: [Change] = [], cached: [UUID: ReferencePDFMetadata.Extraction] = [:]
        let keyRule = repository.citationKeyRule
        for record in records where record.trashed == nil {
            try Task.checkCancellation()
            var next = record
            for field in ["title", "author", "editor", "journal", "booktitle", "publisher", "year", "volume", "number", "pages", "doi", "url", "isbn", "issn"] {
                if let value = next.fields[field] { next.fields[field] = value.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            }
            if let doi = next.fields["doi"], !doi.isEmpty { next.fields["doi"] = ReferenceDuplicates.normaliseDOI(doi) }
            let singlePDFName = record.originalCitation.isEmpty && record.zotero == nil
                && ReferenceText.authors(next.authors).count == 1 ? next.authors : nil
            let manualCandidate = record.attachments.count == 1 && record.originalCitation.isEmpty
                && record.zotero == nil && record.remarkable == nil
                && [.article, .other, .manual].contains(ReferenceKind.classify(record))
                && ["doi", "eprint", "isbn", "journal", "booktitle"].allSatisfy { next.fields[$0]?.isEmpty != false }
            var requiresReview = false
            for attachment in record.attachments {
                let needsFields = next.fields["doi"]?.isEmpty != false || next.authors.isEmpty
                    || ReferencePDFMetadata.placeholderTitle(next.title, journal: next.fields["journal"])
                    || next.title == attachment.name || next.title == (attachment.name as NSString).deletingPathExtension
                let needsAuthors = singlePDFName == next.authors
                guard needsFields || needsAuthors || manualCandidate else { continue }
                let extraction: ReferencePDFMetadata.Extraction
                if let saved = cached[attachment.id] { extraction = saved }
                else {
                    let url = repository.attachmentURL(attachment)
                    guard (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map({ $0 <= 200_000_000 }) == true, let pdf = PDFDocument(url: url), !pdf.isLocked else { continue }
                    extraction = ReferencePDFMetadata.extract(pdf, fallback: "")
                    cached[attachment.id] = extraction
                }
                if extraction.kind == .manual {
                    if manualCandidate, let proposed = manualCorrection(next, attachment: attachment, extraction: extraction), proposed != next {
                        next = proposed
                        requiresReview = true
                    }
                    continue
                }
                let fields = extraction.fields
                if extraction.kind == .book || fields["isbn"] != nil {
                    var candidate = extraction.draft
                    candidate.type = "book"
                    guard record.attachments.count == 1, ReferenceBookLookup.canLookUp(next),
                          next.title == attachment.name || next.title == (attachment.name as NSString).deletingPathExtension
                            || ReferencePDFMetadata.placeholderTitle(next.title) || ReferenceBookLookup.sameEdition(next, candidate)
                    else { continue }
                    if let isbn = next.fields["isbn"], !isbn.isEmpty, ReferenceBookLookup.isbn(isbn) != fields["isbn"] { continue }
                    if extraction.kind == .book, ReferenceKind.classify(next) == .other { next = ReferenceKind.book.applying(to: next) }
                }
                if needsFields, fields["pii"] != nil, ReferencePDFMetadata.placeholderTitle(next.title) {
                    requiresReview = true
                }
                for (field, value) in fields where !value.isEmpty {
                    let replacesTitle = field == "title" && (ReferencePDFMetadata.placeholderTitle(next.title, journal: next.fields["journal"]) || next.title == attachment.name || next.title == (attachment.name as NSString).deletingPathExtension)
                    let completesDOI = field == "doi" && extraction.truncatedDOI.map { next.fields["doi"] == $0 } == true
                    let completesAuthors = field == "author" && needsAuthors
                        && ReferencePaperLookup.matches(record, fields: fields)
                        && completesPDFAuthors(next.authors, with: value)
                    if completesDOI || completesAuthors || (needsFields && (next.fields[field]?.isEmpty != false || replacesTitle)) {
                        next.fields[field] = value
                    }
                }
            }
            if let degree = ReferenceKind.thesisKind(next.fields["type"] ?? ""),
                [ReferenceKind.note, .other].contains(ReferenceKind.classify(next)) {
                next = degree.applying(to: next)
            }
            if next.fields["archiveprefix"]?.lowercased() == "arxiv", next.fields["journal"]?.isEmpty != false, next.type == "article" { next.type = "misc" }
            if [.article, .other].contains(ReferenceKind.classify(next)), next.fields["pii"] != nil,
               next.fields["journal"]?.isEmpty == false, ReferenceKind.classify(next) != .article {
                next = ReferenceKind.article.applying(to: next)
                requiresReview = true
            }
            if keyRule.provisionalReplacement(for: record) != nil {
                next.key = keyRule.provisionalReplacement(for: next) ?? next.key
                if next.key != record.key { next.citationKeyPending = nil }
            }
            if next.fields != record.fields || next.type != record.type || next.key != record.key {
                result.append(Change(before: record, after: next, requiresReview: requiresReview))
            }
        }
        return result
    }

    private static func manualCorrection(_ record: ReferenceRecord, attachment: ReferenceAttachment, extraction: ReferencePDFMetadata.Extraction) -> ReferenceRecord? {
        guard let title = extraction.fields["title"] else { return nil }
        let current = ReferenceText.display(record.title)
        let sourceTitles = [title, extraction.embeddedTitle ?? "", attachment.name, (attachment.name as NSString).deletingPathExtension]
        guard record.title == "Untitled reference" || ReferencePDFMetadata.placeholderTitle(record.title)
            || sourceTitles.contains(where: { current.localizedCaseInsensitiveCompare(ReferenceText.display($0)) == .orderedSame }) else { return nil }
        var proposed = ReferenceKind.manual.applying(to: record)
        proposed.fields["title"] = title
        for (field, value) in extraction.fields where proposed.fields[field]?.isEmpty != false {
            proposed.fields[field] = value
        }
        if let embeddedAuthor = extraction.embeddedAuthor,
           ReferenceText.display(record.authors) == ReferenceText.display(embeddedAuthor) {
            proposed.fields.removeValue(forKey: "author")
        }
        return proposed
    }

    private static func completesPDFAuthors(_ local: String, with extracted: String) -> Bool {
        let names = ReferenceText.authors(extracted)
        return names.count > 1 && ReferenceText.display(local) == ReferenceText.display(names[0])
    }
}
