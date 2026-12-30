import Foundation

enum ReferenceZenodoOpenAccess {
    private static let endpoint = URL(string: "https://zenodo.org/api/records")!

    static func recordID(for url: URL) -> Int? {
        guard url.host?.lowercased() == "zenodo.org" else { return nil }
        let parts = url.pathComponents.dropFirst()
        guard parts.count == 2, let route = parts.first, ["record", "records"].contains(route),
              let raw = parts.last, let id = Int(raw), id > 0, String(id) == raw else { return nil }
        return id
    }

    static func recordURL(id: Int) -> URL { endpoint.appendingPathComponent(String(id)) }

    private struct Deposit: Decodable {
        struct Metadata: Decodable {
            struct Identifier: Decodable {
                let scheme: String
                let relation: String
                let identifier: String
            }
            let doi: String?
            let access_right: String
            let related_identifiers: [Identifier]?
        }
        struct File: Decodable {
            let key: String
            let size: Int
        }
        let id: Int
        let metadata: Metadata
        let files: [File]?
    }

    static func pdfs(_ data: Data, id: Int, doi: String) throws -> [URL] {
        let deposit = try JSONDecoder().decode(Deposit.self, from: data)
        let expected = ReferenceDuplicates.normaliseDOI(doi)
        guard deposit.id == id, deposit.metadata.access_right == "open", expected.hasPrefix("10.") else { return [] }
        let sameRecord = deposit.metadata.doi.map(ReferenceDuplicates.normaliseDOI) == expected
        let linkedArticle = deposit.metadata.related_identifiers?.contains { link in
            link.scheme == "doi" && ["isIdenticalTo", "isVersionOf", "isPreprintOf"].contains(link.relation) &&
                ReferenceDuplicates.normaliseDOI(link.identifier) == expected
        } == true
        guard sameRecord || linkedArticle else { return [] }
        let files = recordURL(id: id).appendingPathComponent("files")
        return (deposit.files ?? []).filter {
            $0.key.lowercased().hasSuffix(".pdf") && $0.key.utf8.count <= 255 &&
                !$0.key.contains("/") && !$0.key.contains("\\") && $0.size > 0 && $0.size <= ReferencePaperLookup.pdfLimit
        }.prefix(3).map { files.appendingPathComponent($0.key).appendingPathComponent("content") }
    }
}
