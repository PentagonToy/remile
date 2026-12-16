import Foundation
import PDFKit
import CryptoKit

/// Fill missing fields without overwriting edits. reMarkable PDFs may also use an exact title match.
enum ReferenceRecognition {
    static let maxReusablePDFBytes = 16 * 1024 * 1024
    struct PreparedPDF: Sendable {
        let digest: String
        let draft: ReferenceRecord
        let book: ReferenceBookLookup.Evidence?

        fileprivate init(digest: String, draft: ReferenceRecord, book: ReferenceBookLookup.Evidence? = nil) {
            self.digest = digest
            self.draft = draft
            self.book = book
        }
    }

    actor Receipt {
        private(set) var imported: ReferenceRepository.ImportResult?
        private var problem: String?
        func fail(_ message: String) { if problem == nil { problem = message } }
        func failure() -> String? { problem }
        func store(_ result: ReferenceRepository.ImportResult) { imported = result }
    }
    static func eligible(_ record: ReferenceRecord) -> Bool {
        guard ReferenceKind.classify(record) != .manual else { return false }
        let minimum = ReferenceBookLookup.canLookUp(record) && record.fields["edition"] != nil ? 8 : 20
        return record.trashed == nil && (identifier(record) || (!ReferencePDFMetadata.placeholderTitle(record.title) && record.title != "Untitled reference" && record.title.count >= minimum && record.title.count <= 500))
    }
    static func automaticEligible(_ record: ReferenceRecord) -> Bool {
        !record.attachments.isEmpty && needsAutomaticMetadata(record)
    }
    private static func needsAutomaticMetadata(_ record: ReferenceRecord) -> Bool {
        let pendingPaper = record.remarkable?.fileType == "pdf" && ReferenceKind.classify(record) == .note
        let invalidTitle = ReferencePDFMetadata.placeholderTitle(record.title, journal: record.fields["journal"])
        let needsMetadata = record.contributors.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || record.year.isEmpty || pendingPaper || invalidTitle
            || ReferencePDFMetadata.unreliableAuthor(record.authors, title: record.title)
            || (record.fields["pii"] != nil && record.fields["doi"] == nil)
        let exactTitleCandidate = pendingPaper && record.title.split(whereSeparator: \.isWhitespace).count >= 3
        return eligible(record) && needsMetadata && (identifier(record) || exactTitleCandidate
            || (ReferenceBookLookup.canLookUp(record) && record.fields["edition"] != nil))
    }
    private static func identifier(_ record: ReferenceRecord) -> Bool {
        archiveID(record) != nil || ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "").hasPrefix("10.")
            || record.fields["pii"].flatMap(ReferencePaperLookup.normalisePII) != nil
            || (ReferenceBookLookup.canLookUp(record) && ReferenceBookLookup.isbn(record.fields["isbn"] ?? "") != nil)
    }
    private static func canLookUpImportedPaperByTitle(_ pdf: PreparedPDF) -> Bool {
        let record = pdf.draft
        let kind = ReferenceKind.classify(record)
        // An older article can lack both an identifier and a recognisable journal header.
        return (kind == .article || kind == .other) && pdf.book == nil && !identifier(record)
            && eligible(record) && record.title.split(whereSeparator: \.isWhitespace).count >= 4
            && (record.authors.isEmpty || record.year.isEmpty || record.fields["journal"]?.isEmpty != false)
    }
    static func archiveID(_ record: ReferenceRecord) -> String? {
        ReferencePDFMetadata.arxivID(in: "arXiv:" + (record.fields["eprint"] ?? "") + " " + record.title + " " + (record.fields["url"] ?? ""))
    }
    static func merged(_ local: ReferenceRecord, with fetched: ReferenceRecord, originalTitle: String? = nil) throws -> ReferenceRecord {
        let arxiv = archiveID(local).map(ReferenceArxiv.base)
        if local.fields["pii"] != nil, fetched.fields["pii"] != nil {
            guard ReferencePaperLookup.matchesPublisherItem(local, with: fetched) else {
                throw ReferenceFailure("The publisher item did not match the PDF metadata.")
            }
        } else if let arxiv {
            guard fetched.fields["eprint"].map(ReferenceArxiv.base) == arxiv else { throw ReferenceFailure("The archive record did not match this paper.") }
        } else {
            let doi = ReferenceDuplicates.normaliseDOI(local.fields["doi"] ?? "")
            if !doi.isEmpty {
                guard doi == ReferenceDuplicates.normaliseDOI(fetched.fields["doi"] ?? "") else { throw ReferenceFailure("The DOI record did not match this paper.") }
            } else if fetched.type == "book" || (ReferenceBookLookup.canLookUp(local) && ReferenceBookLookup.isbn(local.fields["isbn"] ?? "") != nil) {
                guard ReferenceBookLookup.canLookUp(local), ReferenceBookLookup.sameEdition(local, fetched) else { throw ReferenceFailure("The book edition did not match this reference.") }
            } else {
                guard ReferencePaperLookup.matches(local, fields: fetched.fields) else { throw ReferenceFailure("The title did not match this paper.") }
            }
        }
        var next = local
        for (key, value) in fetched.fields where !value.isEmpty {
            let missing = local.fields[key]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
            let damagedAuthor = key == "author" && ReferencePDFMetadata.unreliableAuthor(local.authors, title: originalTitle ?? local.title)
            guard missing || damagedAuthor else { continue }
            if key == "author", ReferencePDFMetadata.unreliableAuthor(value, title: fetched.title) { continue }
            if ReferenceMergePlan.published(local), fetched.fields["entrysubtype"] == "preprint", ["year", "date", "entrysubtype", "journal", "booktitle", "publisher", "volume", "number", "pages", "doi", "url"].contains(key) { continue }
            next.fields[key] = value
        }
        let placeholder = ReferencePDFMetadata.placeholderTitle(local.title, journal: local.fields["journal"])
            || ReferencePDFMetadata.placeholderTitle(local.title, journal: fetched.fields["journal"])
        if !fetched.title.isEmpty, local.title == "Untitled reference" || placeholder { next.fields["title"] = fetched.title }
        if !ReferenceMergePlan.published(local) {
            next.type = fetched.type
            if local.remarkable?.fileType == "pdf", ReferenceKind.classify(local) == .note {
                if ReferenceKind.classify(fetched) == .other {
                    next.type = local.type
                    next.fields["entrysubtype"] = "note"
                } else {
                    next.fields["entrysubtype"] = fetched.fields["entrysubtype"]
                }
            }
        }
        return next
    }
    static func enrich(_ records: [ReferenceRecord], repository: ReferenceRepository, lookup: (@Sendable (ReferenceRecord) async throws -> ReferenceRecord)? = nil, onFailure: @escaping @Sendable (String) async -> Void = { _ in }) async -> [ReferenceRecord] {
        guard !NetworkAccess.offline else { return records }
        let load = lookup ?? { try await ReferencePaperLookup.metadata(for: $0, repository: repository) }
        let work = Task { await process(records, repository: repository, lookup: load, onFailure: onFailure) }
        guard let lease = try? NetworkAccess.gate.watch({ work.cancel() }) else { work.cancel(); return records }
        defer { NetworkAccess.gate.release(lease) }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }
    private static func process(_ records: [ReferenceRecord], repository: ReferenceRepository, lookup: @escaping @Sendable (ReferenceRecord) async throws -> ReferenceRecord, onFailure: @escaping @Sendable (String) async -> Void) async -> [ReferenceRecord] {
        var result = records
        var cache: [String: ReferenceRecord] = [:], attempted = Set<String>()
        for (index, record) in records.enumerated() where eligible(record) {
            guard !NetworkAccess.offline, !Task.isCancelled else { break }
            do {
                let doi = ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "")
                let key = lookupKey(record, doi: doi, fallback: record.id.uuidString)
                if attempted.contains(key), cache[key] == nil { continue }
                attempted.insert(key)
                let fetched: ReferenceRecord
                if let saved = cache[key] { fetched = saved }
                else { fetched = try await lookup(record); cache[key] = fetched }
                try Task.checkCancellation(); try NetworkAccess.requireOnline()
                let next = try merged(record, with: fetched)
                guard next.fields != record.fields || next.type != record.type else { continue }
                try repository.applyCleanup([.init(before: record, after: next)])
                result[index] = try repository.records().first { $0.id == record.id } ?? record
            } catch is CancellationError { break }
            catch { if !NetworkAccess.offline, !Task.isCancelled { await onFailure(error.localizedDescription) } }
        }
        return result
    }
    static func importFiles(_ urls: [URL], repository: ReferenceRepository, library: UUID, matchingExisting: Bool,
                            rejectAmbiguous: Bool = false, lookup: (@Sendable (ReferenceRecord) async throws -> ReferenceRecord)? = nil) async throws -> ReferenceRepository.ImportResult {
        guard !urls.isEmpty, urls.count <= 100, urls.allSatisfy(\.isFileURL) else { throw ReferenceFailure("Choose up to 100 PDF or BibTeX files.") }
        try repository.requireStorage()
        guard !repository.isReadOnly else { throw ReferenceFailure("Reference is read only. Select Enable Editing.") }
        _ = try repository.destination(library)
        let root = repository.root
        var metadata: [URL: PreparedPDF] = [:]
        var fetched: [String: ReferenceRecord] = [:]
        var attempted = Set<String>()
        var titleCandidates: [URL] = []
        let deadline = Date().addingTimeInterval(6)
        func recognise(_ url: URL, prepared: PreparedPDF, byTitle: Bool = false) async throws {
            let draft = prepared.draft
            let doi = ReferenceDuplicates.normaliseDOI(draft.fields["doi"] ?? "")
            let identifier = lookupKey(draft, doi: doi, fallback: url.absoluteString)
            do {
                let result: ReferenceRecord
                if let cached = fetched[identifier] { result = cached }
                else {
                    guard attempted.insert(identifier).inserted else { return }
                    if let lookup { result = try await lookup(draft) }
                    else { result = try await ReferencePaperLookup.pdfMetadata(draft, book: prepared.book, deadline: deadline) }
                    fetched[identifier] = result
                }
                try Task.checkCancellation()
                guard !NetworkAccess.offline, !byTitle || ReferencePaperLookup.matchesImportedPaper(draft, with: result) else { return }
                var recognised = try merged(draft, with: result)
                if byTitle, ReferencePaperLookup.matchesCompactAuthors(draft.authors, with: result.authors) {
                    recognised.fields["author"] = result.authors
                }
                if draft.title == url.deletingPathExtension().lastPathComponent,
                   let title = result.fields["title"], !ReferencePDFMetadata.placeholderTitle(title) {
                    recognised.fields["title"] = title
                }
                metadata[url] = PreparedPDF(digest: prepared.digest, draft: recognised)
            } catch { try Task.checkCancellation() }
        }
        for url in urls where url.pathExtension.lowercased() == "pdf" {
            guard !NetworkAccess.offline, Date() < deadline else { break }
            try Task.checkCancellation()
            guard let prepared = pdfCandidate(url) else { continue }
            metadata[url] = prepared
            if needsAutomaticMetadata(prepared.draft) {
                try await recognise(url, prepared: prepared)
            } else if canLookUpImportedPaperByTitle(prepared) {
                titleCandidates.append(url)
            }
        }
        for url in titleCandidates {
            guard !NetworkAccess.offline, Date() < deadline else { break }
            if let prepared = metadata[url] { try await recognise(url, prepared: prepared, byTitle: true) }
        }
        try Task.checkCancellation()
        guard repository.root == root else { throw ReferenceFailure("Storage changed. Import the files again.") }
        return try repository.importWithResult(urls, libraryID: library, matchingExisting: matchingExisting,
                                               rejectAmbiguous: rejectAmbiguous, recognisedPDFs: metadata)
    }

    private static func lookupKey(_ record: ReferenceRecord, doi: String, fallback: String) -> String {
        archiveID(record).map { "arxiv:" + $0 } ?? record.fields["pii"].map { "pii:" + $0 }
            ?? (doi.hasPrefix("10.") ? "doi:" + doi : fallback)
    }

    private static func pdfCandidate(_ url: URL) -> PreparedPDF? {
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        return autoreleasepool {
            guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size <= 200_000_000,
                  let bytes = try? Data(contentsOf: url, options: size <= maxReusablePDFBytes ? [] : .mappedIfSafe), bytes.count <= 200_000_000,
                  let pdf = PDFDocument(data: bytes), !pdf.isLocked, pdf.pageCount > 0 else { return nil }
            let extraction = ReferencePDFMetadata.extract(pdf, fallback: url.deletingPathExtension().lastPathComponent)
            let digest = SourceDigest.hex(SHA256.hash(data: bytes))
            return PreparedPDF(digest: digest, draft: extraction.draft, book: extraction.book)
        }
    }
}
