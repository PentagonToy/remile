import Foundation

/// Look up managed attachments by exact DOI and verify indexed Search candidates against the PDF.
actor SurfLocalPDF {
    static let shared = SurfLocalPDF()

    private let repository: ReferenceRepository
    private let index: LibraryIndex
    private var version: ReferenceRepository.Version?
    private var byDOI: [String: [ReferenceAttachment]] = [:]
    private var attachedRecords: [ReferenceRecord] = []
    private var catalogueDOIs = Set<String>()

    init(repository: ReferenceRepository = .init(), index: LibraryIndex = .shared) {
        self.repository = repository
        self.index = index
    }

    func search(_ query: String) -> [ReferenceRecord] {
        guard refreshCatalogue() != nil else { return [] }
        return SurfSearch.relevant(attachedRecords.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(query)
        }, to: query)
    }

    func find(_ paper: ReferenceRecord) async throws -> ReferencePDFResolver.Found? {
        try Task.checkCancellation()
        if let match = try await referencePDF(paper) { return match }
        let candidates = (try? await index.surfPDFCandidates(for: paper)) ?? []
        guard !candidates.isEmpty else {
            try Task.checkCancellation()
            return nil
        }
        return try await DocumentWorkerPool.shared.run {
            for (file, folder) in candidates {
                try Task.checkCancellation()
                guard let root = try? folder.url() else { continue }
                let scope = root.startAccessingSecurityScopedResource()
                defer { if scope { root.stopAccessingSecurityScopedResource() } }
                let folderPath = root.standardizedFileURL.resolvingSymlinksInPath().path
                let filePath = file.standardizedFileURL.resolvingSymlinksInPath().path
                guard filePath.hasPrefix(folderPath.hasSuffix("/") ? folderPath : folderPath + "/"),
                      !StoragePaths.isPlaceholder(file),
                      let data = try? ReferencePDFResolver.readLocal(file, for: paper) else { continue }
                return .init(data: data, source: file, version: "Indexed local PDF", origin: .search)
            }
            try Task.checkCancellation()
            return nil
        }
    }

    private func refreshCatalogue() -> ReferenceRepository.Version? {
        let current = repository.version()
        if current != version {
            let reader = ReferenceRepository(root: current.root, readOnly: true)
            guard !StoragePaths.isPlaceholder(current.root.appendingPathComponent("library.json")),
                  let snapshot = try? reader.snapshot() else { return nil }
            let active = Set(snapshot.libraries.filter { $0.trashed == nil }.map(\.id))
            var attachments: [String: [ReferenceAttachment]] = [:], records: [ReferenceRecord] = []
            var dois = Set<String>()
            for record in snapshot.records where record.trashed == nil && active.contains(record.library) {
                let key = ReferenceDuplicates.normaliseDOI(record.fields["doi"] ?? "")
                if key.hasPrefix("10.") { dois.insert(key) }
                if key.hasPrefix("10."), !record.attachments.isEmpty {
                    attachments[key, default: []].append(contentsOf: record.attachments)
                    records.append(record)
                }
            }
            byDOI = attachments
            catalogueDOIs = dois
            attachedRecords = records
            version = current
        }
        return current
    }

    enum Holding: String, Sendable {
        case pdf = "PDF in library", citation = "Citation only", missing = "New"
    }

    func holdings(for dois: [String]) -> [String: Holding] {
        guard let current = refreshCatalogue() else { return [:] }
        let reader = ReferenceRepository(root: current.root, readOnly: true)
        var result: [String: Holding] = [:]
        for doi in dois where catalogueDOIs.contains(doi) {
            let present = byDOI[doi]?.contains { FileManager.default.fileExists(atPath: reader.attachmentURL($0).path) } == true
            result[doi] = present ? .pdf : .citation
        }
        return result
    }

    func missingDOIs(_ papers: [ReferenceRecord]) async throws -> [String] {
        _ = refreshCatalogue()
        var dois: [String] = []
        for paper in papers {
            try Task.checkCancellation()
            guard let doi = ReferencePaperLookup.batchDOI(paper), byDOI[doi] == nil,
                  !(await ReferencePDFResolver.index.contains(doi)),
                  try await index.surfPDFCandidates(for: paper).isEmpty else { continue }
            dois.append(doi)
        }
        return dois
    }

    private func referencePDF(_ paper: ReferenceRecord) async throws -> ReferencePDFResolver.Found? {
        let doi = ReferenceDuplicates.normaliseDOI(paper.fields["doi"] ?? "")
        guard doi.hasPrefix("10."), let current = refreshCatalogue(), let attachments = byDOI[doi] else { return nil }
        return try await DocumentWorkerPool.shared.run {
            let reader = ReferenceRepository(root: current.root, readOnly: true)
            for attachment in attachments {
                try Task.checkCancellation()
                let file = reader.attachmentURL(attachment)
                guard attachment.bytes <= ReferencePaperLookup.pdfLimit, !StoragePaths.isPlaceholder(file),
                      let data = try? reader.verifiedBytes(attachment),
                      try ReferencePDFResolver.validate(data, for: paper) else { continue }
                return .init(data: data, source: file, version: "Library attachment", origin: .reference)
            }
            return nil
        }
    }
}
