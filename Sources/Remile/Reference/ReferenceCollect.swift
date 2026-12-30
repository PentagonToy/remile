import Foundation

/// Collect a PDF while preserving the catalogue's duplicate checks.
enum ReferenceCollect {
    static func save(_ source: URL, library: UUID, repository: ReferenceRepository = ReferenceRepository(),
                     reviewPDFImports: Bool = false) throws -> ReferenceRecord {
        try imported(source, library: library, repository: repository, reviewPDFImports: reviewPDFImports).record
    }

    static func saveAndQueueMetadata(_ source: URL, library: UUID, repository: ReferenceRepository,
                                     lookup: (@Sendable (ReferenceRecord) async throws -> ReferenceRecord)? = nil) throws -> ReferenceRecord {
        let (record, pdfMetadata) = try imported(source, library: library, repository: repository, deferCitationKeys: !NetworkAccess.offline, reviewPDFImports: true)
        if record.citationKeyPending == true || (!NetworkAccess.offline && ReferenceRecognition.importedEligible(record)) {
            Task(priority: .utility) {
                _ = await ReferenceRecognition.enrich([record], repository: repository, pdfMetadata: pdfMetadata, lookup: lookup)
            }
        }
        return record
    }

    private static func imported(_ source: URL, library: UUID, repository: ReferenceRepository, deferCitationKeys: Bool = false, reviewPDFImports: Bool = false)
        throws -> (record: ReferenceRecord, pdfMetadata: [UUID: ReferencePDFMetadata.Extraction]) {
        try requirePDF(source)
        let result = try repository.importWithResult([source], libraryID: library, matchingExisting: true, rejectAmbiguous: true,
                                                     deferCitationKeys: deferCitationKeys, reviewPDFImports: reviewPDFImports)
        guard let record = result.records.first else { throw ReferenceFailure("Could not save this reference.") }
        return (record, result.pdfMetadata)
    }

    static func existing(fingerprint: String, preferred: UUID?, repository: ReferenceRepository = ReferenceRepository()) throws -> ReferenceRecord? {
        let matches = try ReferenceEvidence.active(repository).filter { record in
            record.attachments.contains { $0.sha256 == fingerprint }
        }
        let preferredMatches = matches.filter { $0.library == preferred || ($0.collectionID != nil && $0.collectionID == preferred) }
        if preferredMatches.count == 1 { return preferredMatches[0] }
        return matches.count == 1 ? matches[0] : nil
    }

    @discardableResult static func savePassage(_ citation: AssistantCitation, source: URL, record: ReferenceRecord,
                            repository: ReferenceRepository = ReferenceRepository()) throws -> ReferencePassage {
        guard citation.location.path == source.path else { throw ReferenceFailure("Select the passage again before saving.") }
        let digest = try sourceFingerprint(source)
        guard let attachment = record.attachments.first(where: { $0.sha256 == digest }) else {
            throw ReferenceFailure("Reference saved. The passage could not be verified.")
        }
        // The managed attachment is byte-identical. Open only that copy for extract-and-save.
        return try ReferencePassages.save(citation, recordID: record.id, attachment: attachment, repository: repository)
    }

    private static func sourceFingerprint(_ source: URL) throws -> String {
        let bytes = try Data(contentsOf: source, options: .mappedIfSafe)
        return SourceDigest.hex(try SourceDigest.cancellableSHA256(bytes))
    }

    private static func requirePDF(_ source: URL) throws {
        guard source.isFileURL, source.pathExtension.lowercased() == "pdf" else { throw ReferenceFailure("Choose a PDF to save as a reference.") }
    }
}
