import Foundation

/// Norwegian Research Information Repository. Keep presigned storage URLs out of Surf.
enum ReferenceNVAOpenAccess {
    private static let endpoint = "https://api.nva.unit.no/publication/"

    static func publication(_ identifier: String?) -> URL? {
        let prefix = "pmh:" + endpoint
        guard let identifier, identifier.hasPrefix(prefix) else { return nil }
        return endpointURL(String(identifier.dropFirst(prefix.count)))
    }

    private static func endpointURL(_ id: String) -> URL? {
        guard id.utf8.count == 49, id.prefix(12).allSatisfy(\.isHexDigit), id.dropFirst(12).first == "-",
              UUID(uuidString: String(id.suffix(36))) != nil else { return nil }
        return URL(string: endpoint + id)
    }

    static func file(_ data: Data, publication: URL, doi: String) throws -> (id: String, version: String)? {
        guard let item = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              item["status"] as? String == "PUBLISHED", item["identifier"] as? String == publication.lastPathComponent,
              let description = item["entityDescription"] as? [String: Any],
              let reference = description["reference"] as? [String: Any], let linked = reference["doi"] as? String,
              !doi.isEmpty, ReferenceDuplicates.normaliseDOI(linked) == ReferenceDuplicates.normaliseDOI(doi),
              let files = item["associatedArtifacts"] as? [[String: Any]] else { return nil }
        for file in files where file["type"] as? String == "OpenFile" && file["mimeType"] as? String == "application/pdf" {
            guard let id = file["identifier"] as? String, UUID(uuidString: id) != nil,
                  let size = file["size"] as? Int, (1...ReferencePaperLookup.pdfLimit).contains(size),
                  (file["allowedOperations"] as? [String])?.contains("download") == true else { continue }
            let version = file["publisherVersion"] as? String
            return (id, version == "AcceptedVersion" ? "Accepted manuscript" : "Open repository copy")
        }
        return nil
    }

    static func alias(_ data: Data, id: String) throws -> URL? {
        let prefix = endpoint + "file/"
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              result["type"] as? String == "PresignedUriResponse", result["fileIdentifier"] as? String == id,
              let alias = result["alias"] as? String, alias.hasPrefix(prefix),
              endpointURL(String(alias.dropFirst(prefix.count))) != nil else { return nil }
        return URL(string: alias)
    }
}
