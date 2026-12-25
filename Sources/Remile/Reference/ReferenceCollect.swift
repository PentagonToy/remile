import Foundation

/// Collect a PDF while preserving the catalogue's duplicate checks.
enum ReferenceCollect {
    static func save(_ source: URL, library: UUID, repository: ReferenceRepository = ReferenceRepository()) throws -> ReferenceRecord {
        try requirePDF(source)
        guard let record = try repository.importFiles([source], libraryID: library, matchingExisting: true, rejectAmbiguous: true).first else { throw ReferenceFailure("Could not save this reference.") }
        return record
    }

    static func saveWithMetadata(_ source: URL, library: UUID, repository: ReferenceRepository = ReferenceRepository(),
                                 lookup: (@Sendable (ReferenceRecord) async throws -> ReferenceRecord)? = nil) async throws -> ReferenceRecord {
        try requirePDF(source)
        let result = try await ReferenceRecognition.importFiles([source], repository: repository, library: library,
                                                                matchingExisting: true, rejectAmbiguous: true, lookup: lookup)
        guard let record = result.records.first else { throw ReferenceFailure("Could not save this reference.") }
        return record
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
