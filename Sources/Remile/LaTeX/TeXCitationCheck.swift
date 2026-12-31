import Foundation

enum TeXCitationCheck {
    struct Finding: Identifiable {
        let id: String
        let doi: String
        let summary: String
        let evidence: String
        let warning: Bool
    }

    static func check(_ records: [ReferenceRecord]) async throws -> [Finding] {
        let ids = Set(records.compactMap { ReferenceCitationLookup.validDOI($0.fields["doi"]) }).sorted()
        let deadline = Date().addingTimeInterval(30)
        var works: [String: ReferenceCitationLookup.Work] = [:]
        for start in stride(from: 0, to: ids.count, by: 20) {
            try Task.checkCancellation()
            guard Date() < deadline else { break }
            let chunk = Array(ids[start..<min(start + 20, ids.count)])
            do {
                for work in try await ReferenceCitationLookup.works(chunk, byDOI: true, deadline: deadline) {
                    if let id = ReferenceCitationLookup.validDOI(work.doi), chunk.contains(id) { works[id] = work }
                }
            } catch {
                try Task.checkCancellation()
                break
            }
        }
        let findings = records.map { report($0, work: works[ReferenceCitationLookup.validDOI($0.fields["doi"]) ?? ""]) }
        return findings.filter(\.warning) + findings.filter { !$0.warning }
    }

    static func report(_ record: ReferenceRecord, work: ReferenceCitationLookup.Work?) -> Finding {
        let id = ReferenceCitationLookup.validDOI(record.fields["doi"])
        guard let work, let id, ReferenceCitationLookup.validDOI(work.doi) == id else {
            return Finding(id: record.key, doi: id ?? "", summary: id == nil ? "No usable DOI" : "Could not verify DOI",
                           evidence: record.displayTitle, warning: true)
        }
        let family = ReferenceText.firstAuthorFamily(in:)
        let normalise = ReferencePaperLookup.identity
        var differences = [String]()
        var compared = 0
        for (field, local, remote) in [
            ("Title", record.fields["title"] ?? "", work.title ?? ""),
            ("First author", family(record.authors), family(work.authorships?.first?.author?.display_name ?? "")),
            ("Year", record.year, work.publication_year.map(String.init) ?? "")
        ] {
            let lhs = normalise(ReferenceText.display(local)), rhs = normalise(ReferenceText.display(remote))
            guard !lhs.isEmpty, !rhs.isEmpty else { continue }
            compared += 1
            if lhs != rhs { differences.append("\(field) · \(local) → \(remote)") }
        }
        let status = switch work.is_retracted {
        case true: "Flagged as retracted"
        case false: "No retraction flag"
        case nil: "Retraction status unknown"
        }
        let comparison = differences.isEmpty ? (compared == 3 ? "Metadata matches" : "Incomplete metadata") : "Review metadata"
        return Finding(id: record.key, doi: id, summary: status + " · " + comparison,
                       evidence: differences.joined(separator: "\n"), warning: !differences.isEmpty || compared < 3 || work.is_retracted != false)
    }
}
