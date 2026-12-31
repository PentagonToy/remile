import Foundation

/// Shared, read-only metadata for Surf and the manuscript checker.
enum ReferenceCitationLookup {
    struct Work: Decodable, Sendable {
        struct Authorship: Decodable {
            struct Author: Decodable { let display_name: String? }
            let author: Author?
        }
        let doi: String?
        let title: String?
        let publication_year: Int?
        let authorships: [Authorship]?
        let is_retracted: Bool?

        var record: ReferenceRecord? {
            guard let doi = ReferenceCitationLookup.validDOI(doi), let title, !title.isEmpty else { return nil }
            var fields = ["doi": doi, "title": title]
            if let year = publication_year { fields["year"] = String(year) }
            if let first = authorships?.first?.author?.display_name { fields["author"] = first }
            return ReferenceRecord(type: "article", fields: fields)
        }
    }
    private struct Response: Decodable { let results: [Work] }
    private struct References: Decodable { let referenced_works: [String] }

    static func validDOI(_ raw: String?) -> String? {
        let doi = ReferenceDuplicates.normaliseDOI(raw ?? "")
        guard doi.utf8.count <= 200, let slash = doi.firstIndex(of: "/"), doi.prefix(upTo: slash).count >= 7,
              doi[..<slash].dropFirst(3).allSatisfy(\.isNumber), !doi.hasSuffix("/"),
              !doi.contains(where: { "|,!".contains($0) }), ReferencePaperLookup.crossrefDOIURL(doi) != nil else { return nil }
        return doi
    }

    static func works(_ ids: [String], byDOI: Bool, deadline: Date) async throws -> [Work] {
        let data = try await ReferencePaperLookup.openAlexBatch(
            ids, byDOI: byDOI, fields: "doi,title,publication_year,authorships,is_retracted", limit: 3_000_000, deadline: deadline
        )
        return try JSONDecoder().decode(Response.self, from: data).results
    }

    static func parseReferences(_ data: Data, doi: String) throws -> [ReferenceRecord] {
        guard let message = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? [String: Any],
              validDOI(message["DOI"] as? String) == doi else { throw ReferenceFailure("The source identifier did not match.") }
        let rows = message["reference"] as? [[String: Any]] ?? []
        var seen = Set([doi])
        return rows.prefix(500).compactMap { row in
            var fields = [String: String]()
            if let id = validDOI(row["DOI"] as? String) {
                guard seen.insert(id).inserted else { return nil }
                fields["doi"] = id
            }
            for (field, key) in [("author", "author"), ("year", "year"), ("journal", "journal-title"), ("title", "article-title")] {
                if let value = row[key] as? String, !value.isEmpty { fields[field] = value }
            }
            if fields["title"] == nil {
                fields["title"] = row["unstructured"] as? String ?? row["volume-title"] as? String ?? fields["doi"]
            }
            guard fields["title"]?.isEmpty == false else { return nil }
            return ReferenceRecord(type: "article", fields: fields)
        }
    }

    static func references(_ parent: String) -> AsyncThrowingStream<[ReferenceRecord], Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { stream in
            let task = Task {
                do {
                    guard let doi = validDOI(parent), let url = ReferencePaperLookup.crossrefDOIURL(doi) else {
                        throw ReferenceFailure("A DOI is required.")
                    }
                    let deadline = Date().addingTimeInterval(25)
                    var papers: [ReferenceRecord] = []
                    var sourceError: Error?
                    do {
                        let data = try await ReferencePaperLookup.request(url, limit: 4_000_000, accept: "application/json",
                                                                         deadline: min(deadline, Date().addingTimeInterval(8)))
                        papers = try parseReferences(data, doi: doi)
                    } catch { sourceError = error }
                    try Task.checkCancellation()
                    stream.yield(papers)
                    var positions = Dictionary(uniqueKeysWithValues: papers.enumerated().compactMap { index, paper in
                        paper.fields["doi"].map { ($0, index) }
                    })
                    let missing = papers.filter { $0.title == $0.fields["doi"] }.compactMap { $0.fields["doi"] }
                    var ids = missing
                    let expand = papers.isEmpty || positions.count * 2 < papers.count
                    if expand {
                        var endpoint = URLComponents(string: "https://api.openalex.org")!
                        endpoint.path = "/works/https://doi.org/" + doi
                        endpoint.queryItems = [.init(name: "select", value: "referenced_works")]
                        let data = try await ReferencePaperLookup.request(endpoint.url!, limit: 500_000, accept: "application/json", deadline: deadline)
                        ids = try JSONDecoder().decode(References.self, from: data).referenced_works.prefix(500).compactMap {
                            guard let id = $0.split(separator: "/").last, id.first == "W", id.count > 1, id.dropFirst().allSatisfy(\.isNumber) else { return nil }
                            return String(id)
                        }
                    }
                    for start in stride(from: 0, to: ids.count, by: 20) {
                        try Task.checkCancellation()
                        let chunk = Array(ids[start..<min(start + 20, ids.count)])
                        for work in try await works(chunk, byDOI: !expand, deadline: deadline) {
                            guard let record = work.record, let key = record.fields["doi"], key != doi else { continue }
                            if let index = positions[key] {
                                if papers[index].title == key {
                                    papers[index].fields.merge(record.fields) { _, value in value }
                                }
                            } else if expand, papers.count < 500 {
                                positions[key] = papers.count
                                papers.append(record)
                            }
                        }
                        stream.yield(papers)
                    }
                    if papers.isEmpty, let sourceError { throw sourceError }
                    stream.finish()
                } catch { stream.finish(throwing: error) }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }
}
