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

    private static func requirePDF(_ source: URL) throws {
        guard source.isFileURL, source.pathExtension.lowercased() == "pdf" else { throw ReferenceFailure("Choose a PDF to save as a reference.") }
    }
}
