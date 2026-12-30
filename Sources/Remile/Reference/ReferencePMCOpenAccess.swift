import Foundation

/// Official PMC Open Access Subset copies advertised by a public index.
enum ReferencePMCOpenAccess {
    private static let bucket = "pmc-oa-opendata"
    private static let endpoint = URL(string: "https://pmc-oa-opendata.s3.amazonaws.com")!

    static func identifier(in url: URL) -> String? {
        guard let host = url.host?.lowercased(), ["pmc.ncbi.nlm.nih.gov", "www.ncbi.nlm.nih.gov"].contains(host) else { return nil }
        let parts = url.pathComponents
        guard let articles = parts.firstIndex(of: "articles"), articles + 1 < parts.count else { return nil }
        let component = parts[articles + 1].uppercased()
        let id = component.hasPrefix("PMC") ? component : "PMC" + component
        return id.range(of: #"^PMC[0-9]{1,10}$"#, options: .regularExpression) == nil ? nil : id
    }

    static func candidate(id: String, doi: String, request: (URL, String) async throws -> Data) async throws -> ReferencePDFResolver.Candidate? {
        guard id.range(of: #"^PMC[0-9]{1,10}$"#, options: .regularExpression) != nil,
              var listing = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return nil }
        listing.queryItems = [.init(name: "list-type", value: "2"), .init(name: "prefix", value: id + "."),
                              .init(name: "delimiter", value: "/"), .init(name: "max-keys", value: "32")]
        guard let url = listing.url else { return nil }
        let xml = String(decoding: try await request(url, "application/xml"), as: UTF8.self)
        let expression = try NSRegularExpression(pattern: "<Prefix>" + id + #"\.([1-9][0-9]{0,5})/</Prefix>"#)
        let versions: [Int] = expression.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)).compactMap { match in
            Range(match.range(at: 1), in: xml).flatMap { Int(xml[$0]) }
        }
        for version in Set(versions).sorted(by: >).prefix(3) {
            try Task.checkCancellation()
            let key = id + "." + String(version)
            let metadata = endpoint.appendingPathComponent(key).appendingPathComponent(key + ".json")
            let data = try await request(metadata, "application/json")
            if let result = try pdf(data, id: id, version: version, doi: doi) { return result }
        }
        return nil
    }

    private struct Article: Decodable {
        let pmcid: String
        let version: Int
        let doi: String?
        let is_pmc_openaccess: Bool
        let is_manuscript: Bool
        let pdf_url: String?
    }

    static func pdf(_ data: Data, id: String, version: Int, doi: String) throws -> ReferencePDFResolver.Candidate? {
        let article = try JSONDecoder().decode(Article.self, from: data)
        let key = id + "." + String(version)
        guard article.pmcid == id, article.version == version, article.is_pmc_openaccess,
              let indexedDOI = article.doi, ReferenceDuplicates.normaliseDOI(indexedDOI) == ReferenceDuplicates.normaliseDOI(doi),
              let raw = article.pdf_url, let object = URLComponents(string: raw),
              object.scheme == "s3", object.host == bucket, object.user == nil, object.password == nil, object.port == nil,
              object.path == "/\(key)/\(key).pdf" else { return nil }
        let url = endpoint.appendingPathComponent(key).appendingPathComponent(key + ".pdf")
        return .init(url: url, version: article.is_manuscript ? "Accepted manuscript" : "Published version")
    }
}
