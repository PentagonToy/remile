import Foundation

struct ReferenceAttachment: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String
    var sha256: String
    var bytes: Int
    var previousIDs: [UUID]? = nil
    func matches(_ value: UUID) -> Bool { id == value || previousIDs?.contains(value) == true }
    var relativePath: String { "Attachments/\(id.uuidString).pdf" }
}

struct ReferenceRecord: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var revision: UUID = UUID()
    var key: String = ""
    var citationKeyLocked: Bool?
    var citationKeyManuallySet: Bool?
    var reviewPDFImport: Bool?
    var citationKeyPending: Bool?
    var availableCitationKey: String {
        citationKeyPending == true ? "" : citationKey
    }
    var type: String = "article"
    var fields: [String: String] = [:]
    var attachments: [ReferenceAttachment] = []
    var originalCitation: String = ""
    var originalKey: String?
    var remarkable: RemarkableReference?
    var zotero: ZoteroReference?
    var linkedReferences: [UUID]?
    var disconnectedReferences: [UUID]?
    var detachedPDFs: [String]?
    var libraryID: UUID?
    var collectionID: UUID?
    var created = Date()
    var modified = Date()
    var trashed: Date?
    var title: String { fields["title"].flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled reference" }
    var authors: String { fields["author"] ?? "" }
    var editors: String { fields["editor"] ?? "" }
    var usesEditors: Bool { authors.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !editors.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var contributors: String { usesEditors ? editors : authors }
    var year: String { fields["year"] ?? "" }
    var citationKey: String { key.isEmpty ? "ref" + id.uuidString.replacingOccurrences(of: "-", with: "").prefix(12) : key }
    func matchesSearch(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        // Keep phrase and Unicode matching across fields for queries beyond a plain word.
        guard query.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else {
            return ([citationKey, displayTitle, displayAuthors] + Array(fields.values))
                .joined(separator: " ").localizedCaseInsensitiveContains(query)
        }
        if citationKey.localizedCaseInsensitiveContains(query)
            || fields.values.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
        // Only TeX markup can join or introduce letters missing from a plain field.
        func needsDisplay(_ text: String) -> Bool {
            text.utf8.contains { "\\{}$".utf8.contains($0) }
        }
        return ((fields["title"]?.isEmpty != false || needsDisplay(title)) && displayTitle.localizedCaseInsensitiveContains(query))
            || (needsDisplay(authors) && displayAuthors.localizedCaseInsensitiveContains(query))
    }
}

struct ReferenceFailure: LocalizedError {
    let errorDescription: String?
    let retryable: Bool
    init(_ message: String, retryable: Bool = false) {
        errorDescription = message
        self.retryable = retryable
    }
}

struct RemarkableReference: Codable, Equatable, Sendable {
    var id: String
    var revision: String
    var title: String
    var fileType: String
    var attachmentID: UUID? = nil
    var generatedKey: String? = nil
    var sha256: String? = nil
    var created: Date? = nil
    var sourceModified: Date? = nil
    var ink: RemarkableInk? = nil
    func isNewer(than item: RemarkableCloudItem) -> Bool {
        guard let sourceModified, let incoming = item.modifiedDate else { return false }
        return sourceModified > incoming
    }
    var item: RemarkableCloudItem {
        RemarkableCloudItem(id: id, title: title, revision: revision, fileType: fileType)
    }
}

struct ZoteroReference: Codable, Equatable, Sendable {
    var source: String
    var version: Int?
    var files: [ZoteroReferenceFile] = []
    var mergedSources: [ZoteroReference]? = nil
    var sources: [ZoteroReference] {
        var primary = self
        primary.mergedSources = nil
        return [primary] + (mergedSources ?? [])
    }
}
struct ZoteroReferenceFile: Codable, Equatable, Sendable {
    var key: String
    var attachment: UUID
    var sha256: String
    var sourceVersion: Int? = nil
    var sourceBytes: Int? = nil
    var sourceModified: Date? = nil
}
