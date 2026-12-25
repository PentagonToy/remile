import Foundation

struct SearchExpansion {
    /// Bounded adjacent-transposition edit distance for conservative spelling suggestions.
    static func distance(_ first: String, _ second: String, limit: Int = 2) -> Int {
        let a = Array(first), b = Array(second)
        guard abs(a.count - b.count) <= limit else { return limit + 1 }
        var prior = Array(0...b.count), earlier = prior
        for i in a.indices {
            var row = [i + 1] + Array(repeating: 0, count: b.count)
            for j in b.indices {
                row[j + 1] = min(row[j] + 1, prior[j + 1] + 1, prior[j] + (a[i] == b[j] ? 0 : 1))
                if i > 0 && j > 0 && a[i] == b[j - 1] && a[i - 1] == b[j] { row[j + 1] = min(row[j + 1], earlier[j - 1] + 1) }
            }
            if row.min()! > limit { return limit + 1 }
            earlier = prior; prior = row
        }
        return prior[b.count]
    }
    struct Plan: Decodable, Sendable {
        let queries: [String]
        var concepts: [[String]]?
        var intent: String?
    }
    static func queries(from response: String) throws -> [String] {
        try decode(response).queries
    }
    static func decode(_ response: String) throws -> Plan {
        let clean = response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.utf8.count <= 4000, let data = clean.data(using: .utf8),
              let plan = try? JSONDecoder().decode(Plan.self, from: data), plan.queries.count <= 6 else { throw LibraryIndex.Failure.invalidQuery }
        var seen = Set<String>()
        let queries: [String] = try plan.queries.compactMap { query in
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count <= 96, try LibraryIndex.queryTerms(text).count <= 6 else { throw LibraryIndex.Failure.invalidQuery }
            guard seen.insert(text.lowercased()).inserted else { return nil }
            return text
        }
        let groups = plan.concepts ?? []
        guard groups.count <= 4, groups.allSatisfy({ $0.count <= 4 && $0.allSatisfy { $0.count <= 96 } }) else {
            throw LibraryIndex.Failure.invalidQuery
        }
        return Plan(queries: queries, concepts: groups, intent: plan.intent)
    }
    @MainActor static func plan(query: String, engine: AssistantEngine) async throws -> Plan {
        let response = try await engine.respond(query, AssistantPrompts.evidenceQueries, 450)
        try Task.checkCancellation()
        return try decode(response)
    }
}
