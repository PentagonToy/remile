import Foundation
import PDFKit

enum SearchEvidence {
    enum Verdict: String, CaseIterable, Sendable {
        case direct, partial, contradictory, background

        var order: Int {
            switch self {
            case .direct: 0
            case .contradictory: 1
            case .partial: 2
            case .background: 3
            }
        }

        var label: String {
            switch self {
            case .direct: "Supports the claim"
            case .partial: "Supports part of the claim"
            case .contradictory: "Contradicts the claim"
            case .background: "Context only"
            }
        }
    }

    enum Basis: String, Sendable {
        case original, synthesis, explanation, unclear
        var label: String {
            switch self {
            case .original: "Original study"
            case .synthesis: "Cites earlier studies"
            case .explanation: "Explanation"
            case .unclear: "Unclear attribution"
            }
        }
    }

    struct Assessment: Sendable {
        let basis: Basis
        let reason: String
        let title: String?
        let publication: String?
        var doi: String? = nil
        var overview = false
    }

    private struct Decision: Decodable {
        let basis: String?
        let reason: String?
        let id: Int
        let verdict: String
        let quote: String
    }

    // Search all postings, then score the relationship within a short passage, not across a whole book.
    struct Retrieval: Sendable {
        let literal: [String]
        let terms: Set<String>
        let claim: Set<String>
        let groups: [[Set<String>]]
        let searches: [Set<String>]

        init(words: [String], queries: [String], concepts: [[String]]) {
            let usable = concepts.map { $0.filter { !SearchLexicon.terms($0).isEmpty } }.filter { !$0.isEmpty }
            groups = usable.map { $0.map { Set(SearchLexicon.terms($0)) } }
            searches = queries.map { Set(SearchLexicon.terms($0)) }.filter { !$0.isEmpty }
            literal = words
            claim = Set(words.map(SearchLexicon.stem))
            var vocabulary = Set(words)
            for phrase in queries + usable.flatMap({ $0 }) {
                let content = Set(SearchLexicon.terms(phrase))
                vocabulary.formUnion(SearchLexicon.words(phrase).filter { content.contains(SearchLexicon.stem($0)) })
            }
            terms = vocabulary
        }

        func score(_ present: Set<String>) -> (value: Double, complete: Bool) {
            let overlap = claim.intersection(present).count
            let matched = groups.filter { $0.contains { $0.isSubset(of: present) } }.count
            let complete = searches.filter { $0.isSubset(of: present) }
            let linked = complete.contains { $0.count > 1 }
            let ratio = Double(overlap) / Double(max(1, claim.count))
            // Retain a literal route even if planning misses a term. A single shared word is weak evidence.
            guard matched >= 2 || (linked && (groups.count < 2 || matched > 0)) ||
                    (overlap >= 2 && ratio >= 0.4) || (claim.count <= 1 && overlap > 0) ||
                    (groups.isEmpty && !complete.isEmpty) else { return (0, false) }
            let score = 3 * Double(matched) + 4 * ratio + Double(complete.count) + (linked ? 1 : 0)
            return (score, matched >= 2 && matched == groups.count)
        }

        // Rank compact explanations separately from broad page coverage.
        func proximity(_ text: String) -> Double {
            let words = SearchLexicon.terms(text)
            var best = 0.0
            for start in stride(from: 0, to: words.count, by: 12) {
                let present = Set(words.dropFirst(start).prefix(24))
                var coverage = 0.0
                for group in groups {
                    let fraction = group.map { Double($0.intersection(present).count) / Double($0.count) }.max() ?? 0
                    coverage += fraction
                }
                best = max(best, coverage + Double(claim.intersection(present).count))
            }
            return best
        }

        func rerank(_ hits: [LibraryHit]) throws -> [LibraryHit] {
            guard !groups.isEmpty, hits.count > 1 else { return hits }
            let scores = try hits.map { hit in
                try Task.checkCancellation()
                return proximity(SearchEvidence.brief(hit))
            }
            let compact = hits.indices.sorted { scores[$0] > scores[$1] }
            let fusion = SparseSearchRanker.reciprocalRanks(compact, Array(hits.indices))
            return hits.indices.sorted { fusion[$0]! > fusion[$1]! }.map { hits[$0] }
        }

        func bestWindow(_ positions: [(Int, String)]) -> (score: Double, centre: Int, complete: Bool) {
            var complete = false
            var counts: [String: Int] = [:]
            var left = 0, centre = 0, best = 0.0
            for (position, term) in positions {
                while positions[left].0 < position - 72 {
                    let old = positions[left].1
                    counts[old, default: 0] -= 1
                    if counts[old] == 0 { counts.removeValue(forKey: old) }
                    left += 1
                }
                counts[term, default: 0] += 1
                if counts[term] != 1 { continue }
                let score = score(Set(counts.keys))
                let improves = complete == score.complete ? score.value > best : score.complete
                if improves {
                    complete = score.complete
                    best = score.value
                    centre = (positions[left].0 + position) / 2
                }
            }
            return (best, centre, complete)
        }
    }

    static func keywords(_ claim: String) -> [String] {
        let plain = claim.replacingOccurrences(of: #"\\(?:[a-zA-Z]*cite[a-zA-Z]*|label|ref)\*?(?:\[[^\]]*\])*\{[^}]*\}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\\[a-zA-Z]+\*?\s*(?=\{)"#, with: " ", options: .regularExpression)
        let content = Set(SearchLexicon.terms(plain))
        var seen = Set<String>()
        return SearchLexicon.words(plain).filter {
            $0.count <= 30 && content.contains(SearchLexicon.stem($0)) && seen.insert($0).inserted
        }
    }

    static func candidates(for claim: String, queries: [String], concepts: [[String]] = [], index: LibraryIndex,
                           filter: LibrarySearchFilter) async throws -> [LibraryHit] {
        let retrieval = Retrieval(words: keywords(claim), queries: queries, concepts: concepts)
        let ranked = try await index.evidencePages(retrieval, filter: filter)
        return try diverse(retrieval.rerank(ranked))
    }

    // Prefer a PDF over a matching export, without merging unrelated files with short generic names.
    static func diverse(_ ranked: [LibraryHit]) throws -> [LibraryHit] {
        var spans: [ArraySlice<Substring>: (path: String, words: [Substring], start: Int)] = [:]
        var overlapping = Set<String>()
        var first: [LibraryHit] = [], extra: [LibraryHit] = []
        var paths = Set<String>()
        var passages = Set<String>()
        let preferred = ranked.filter { !$0.isMarkdown } + ranked.filter(\.isMarkdown)
        for hit in preferred {
            try Task.checkCancellation()
            // Detect shifted copies with different titles. Do not equate short quotations or generic file names.
            let normal = readable(hit.excerpt)
            guard !normal.isEmpty, passages.insert(normal).inserted else { overlapping.insert(hit.id); continue }
            var words = normal.split(separator: " ")
            if hit.excerpt.utf16.count >= 800, words.count > 2 {
                // A fixed-width excerpt can cut through its first and last words.
                words.removeLast()
                words.removeFirst()
            }
            guard words.count >= 40 else { continue }
            // Align overlapping excerpts. A shared introduction can precede opposite results.
            for start in 0...(words.count - 12) {
                guard let owner = spans[words[start..<(start + 12)]], owner.path != hit.path else { continue }
                let a = max(0, start - owner.start), b = max(0, owner.start - start)
                let length = min(words.count - a, owner.words.count - b)
                guard length >= 32 else { continue }
                if words[a..<(a + length)] == owner.words[b..<(b + length)] {
                    overlapping.insert(hit.id)
                    break
                }
            }
            if !overlapping.contains(hit.id) {
                for start in stride(from: 0, through: words.count - 12, by: 12) {
                    spans[words[start..<(start + 12)]] = (hit.path, words, start)
                }
            }
        }
        for hit in ranked where !overlapping.contains(hit.id) {
            if paths.insert(hit.path).inserted { first.append(hit) }
            else { extra.append(hit) }
        }
        // Keep later pages available. Fill gaps with strong repeat hits without crowding out other sources.
        let priority = Set(first.prefix(batchSize * 3 / 4).map(\.id) + extra.prefix(batchSize / 4).map(\.id))
        let eligible = Set((first + extra).map(\.id))
        return ranked.filter { priority.contains($0.id) } + ranked.filter { eligible.contains($0.id) && !priority.contains($0.id) }
    }

    static let batchSize = 24
    struct Key: Equatable, Sendable {
        let claim: String
        let filter: LibrarySearchFilter
        let scope: String
        let generation: Int64
    }

    struct Batch: Sendable {
        var reused = false
        var hits: [LibraryHit] = []
        var checked = 0
        var total = 0
        var reviewed = 0
        var skipped = 0
    }

    // Pack by text size as well as result count. The screen only chooses which excerpts need full review.
    static func chunks(_ hits: [LibraryHit], screening: Bool) -> [[LibraryHit]] {
        var groups: [[LibraryHit]] = [], group: [LibraryHit] = []
        var bytes = 0
        for hit in hits {
            let cost = (screening ? brief(hit) : hit.excerpt).utf8.count + 48
            if !group.isEmpty && (bytes + cost > (screening ? 48000 : 24000) || (!screening && group.count == batchSize)) {
                groups.append(group)
                group = []; bytes = 0
            }
            group.append(hit); bytes += cost
        }
        if !group.isEmpty { groups.append(group) }
        return groups
    }

    private static func brief(_ hit: LibraryHit) -> String {
        let text = hit.excerpt as NSString
        let centre = hit.excerptCentre ?? text.length / 2
        let start = max(0, min(centre - 140, text.length - 280))
        let range = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: min(text.length, 280)))
        return readable(text.substring(with: range))
    }

    private static func input(_ claim: String, _ candidates: [LibraryHit], screening: Bool) throws -> String {
        var sources: [String: Int] = [:]
        let passages: [Any] = candidates.enumerated().map { id, hit -> Any in
            if sources[hit.path] == nil { sources[hit.path] = sources.count }
            let source = sources[hit.path]!
            if screening { return [id, source, brief(hit)] as [Any] }
            return ["id": id, "source": source, "text": readable(hit.excerpt)] as [String: Any]
        }
        let data = try JSONSerialization.data(withJSONObject: ["claim": claim, "passages": passages])
        return String(decoding: data, as: UTF8.self)
    }

    @MainActor static func find(_ claim: String, index: LibraryIndex, filter: LibrarySearchFilter, engine: AssistantEngine,
                                cacheScope: String? = nil,
                                finding: () -> Void = {},
                                progress: (_ checked: Int, _ total: Int) -> Void = { _, _ in }) async throws -> Batch {
        try Task.checkCancellation()
        var key: Key?
        if let scope = cacheScope {
            let request = Key(claim: claim, filter: filter, scope: scope, generation: try await index.evidenceGeneration())
            if var cached = try await index.cachedEvidence(request) {
                try Task.checkCancellation()
                cached.reused = true
                return cached
            }
            key = request
        }
        let plan = try await SearchExpansion.plan(query: claim, engine: engine)
        try Task.checkCancellation()
        finding()
        let pool = try await Self.candidates(for: claim, queries: plan.queries, concepts: plan.concepts ?? [],
                                             index: index, filter: filter)
        var state = Batch(total: pool.count)
        progress(state.checked, state.total)
        func current(_ hits: [LibraryHit]) async throws -> [LibraryHit] {
            var valid: [LibraryHit] = []
            for hit in hits {
                try Task.checkCancellation()
                if try await index.stillIndexed(hit) { valid.append(hit) }
                else { state.skipped += 1; state.checked += 1 }
            }
            return valid
        }
        func review(_ batch: [LibraryHit]) async throws {
            let candidates = try await current(batch)
            guard !candidates.isEmpty else { return }
            try Task.checkCancellation()
            let reply = try await engine.respond(input(claim, candidates, screening: false),
                                                 AssistantPrompts.evidenceVerdicts, max(500, candidates.count * 210))
            try Task.checkCancellation()
            let hits = try await DocumentWorkerPool.shared.run { try verified(reply, candidates: candidates, topic: plan.intent == "topic") }
            try Task.checkCancellation()
            state.hits.append(contentsOf: hits)
            state.reviewed += candidates.count
            state.checked += candidates.count
            progress(state.checked, state.total)
        }

        // Only screen when it could save multiple calls.
        let groups = chunks(pool, screening: false)
        if groups.count <= 2 {
            for group in groups { try await review(group) }
        } else {
            struct Selection: Decodable { let keep: [Int] }
            try await review(groups[0])
            var queue: [LibraryHit] = []
            let tail = groups.dropFirst().flatMap { $0 }
            let bySource = Dictionary(grouping: tail, by: \.path)
            var seen = Set<String>()
            let clustered = tail.flatMap { seen.insert($0.path).inserted ? bySource[$0.path] ?? [] : [] }
            for group in chunks(clustered, screening: true) {
                let candidates = try await current(group)
                guard !candidates.isEmpty else { continue }
                try Task.checkCancellation()
                let reply = try await engine.respond(input(claim, candidates, screening: true),
                                                     AssistantPrompts.evidenceScreen, max(400, candidates.count * 5))
                let ids = try JSONDecoder().decode(Selection.self, from: Data(reply.utf8)).keep
                guard ids.allSatisfy(candidates.indices.contains) else { throw LibraryIndex.Failure.invalidQuery }
                let selected = Set(ids)
                state.checked += candidates.count - selected.count
                progress(state.checked, state.total)
                let retained = candidates.indices.filter { selected.contains($0) }.map { candidates[$0] }
                queue.append(contentsOf: retained)
                let pending = chunks(queue, screening: false)
                for batch in pending.dropLast() { try await review(batch) }
                queue = pending.last ?? []
            }
            if !queue.isEmpty { try await review(queue) }
        }
        try Task.checkCancellation()
        state.hits = ordered(state.hits, principle: plan.intent == "principle")
        if let key {
            try await index.rememberEvidence(state, key: key, paths: Set(pool.map(\.path)))
        }
        return state
    }

    static func ordered(_ hits: [LibraryHit], principle: Bool) -> [LibraryHit] {
        let preferred: Basis = principle ? .explanation : .original
        func priority(_ hit: LibraryHit) -> Int {
            if principle, hit.evidence == .direct, hit.assessment?.overview == true,
               hit.assessment?.basis == .explanation || hit.assessment?.basis == .synthesis { return -2 }
            if hit.evidence == .direct && hit.assessment?.basis == preferred { return -1 }
            return hit.evidence?.order ?? 4
        }
        var seen = Set<String>(), seenQuotes = Set<String>()
        var first: [LibraryHit] = [], extra: [LibraryHit] = []
        for hit in hits.sorted(by: { priority($0) < priority($1) }) {
            // Different exports can share a title. Keep all passages, with a first result per work and verdict.
            let words = SearchLexicon.terms(hit.name)
            let work = hit.assessment?.doi ?? (words.count >= 6 ? words.joined(separator: " ") : hit.path)
            let verdict = hit.evidence?.rawValue ?? ""
            let newWork = seen.insert(verdict + "\n" + work).inserted
            // A truncated title can hide a copy. Defer identical quotations without discarding either source.
            let newQuote = hit.excerpt.isEmpty || seenQuotes.insert(verdict + "\n" + readable(hit.excerpt)).inserted
            if newWork && newQuote { first.append(hit) }
            else { extra.append(hit) }
        }
        return (first + extra).sorted { ($0.evidence?.order ?? 4) < ($1.evidence?.order ?? 4) }
    }

    private static func compact(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // PDF extraction can split words and preserve typographic ligatures. Never fold digits, signs or case.
    private static let layout = try! NSRegularExpression(pattern: #"(?<=\p{Ll})[-\u00AD]\r?\n[ \t]*(?=\p{Ll})|\s+|[ﬀ-ﬆ]"#)

    // Track offsets only for shortlisted excerpts, so the preview highlights the original PDF text.
    private static func readable(_ text: String, matching quote: String? = nil) -> String {
        let source = text as NSString
        var output = "", cursor = 0, offsets: [Int] = []
        func append(_ value: String, from start: Int, literal: Bool) {
            output += value
            if quote != nil {
                for i in 0..<value.utf16.count { offsets.append(literal ? start + i : start) }
            }
        }
        for match in layout.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let range = match.range
            append(source.substring(with: NSRange(location: cursor, length: range.location - cursor)), from: cursor, literal: true)
            let token = source.substring(with: range)
            if token.first?.isWhitespace == true { append(" ", from: range.location, literal: false) }
            else if token.count == 1 { append(token.precomposedStringWithCompatibilityMapping, from: range.location, literal: false) }
            cursor = NSMaxRange(range)
        }
        append(source.substring(from: cursor), from: cursor, literal: true)
        guard let quote else { return output }
        let range = (output as NSString).range(of: quote, options: .literal)
        guard range.location != NSNotFound, range.length > 0 else { return "" }
        let begin = offsets[range.location], end = offsets[NSMaxRange(range) - 1] + 1
        let original = source.substring(with: NSRange(location: begin, length: end - begin))
        return readable(original) == quote ? compact(original) : ""
    }

    // Only the local hit supplies identity, file and page. Recheck the live source after the request.
    static func verified(_ reply: String, candidates: [LibraryHit], topic: Bool = false) throws -> [LibraryHit] {
        struct Response: Decodable { let results: [Decision] }
        guard reply.utf8.count <= 32000 else { throw LibraryIndex.Failure.invalidQuery }
        let response = try JSONDecoder().decode(Response.self, from: Data(reply.utf8))
        guard response.results.count <= batchSize else { throw LibraryIndex.Failure.invalidQuery }
        let counts = Dictionary(grouping: response.results, by: \.id)
        var hits: [LibraryHit] = []
        var quotes = Set<String>()
        var metadata: [String: [String: String]] = [:]
        for verdict in Verdict.allCases {
            for decision in response.results where decision.verdict == verdict.rawValue {
                try Task.checkCancellation()
                guard candidates.indices.contains(decision.id), counts[decision.id]?.count == 1 else { continue }
                let source = candidates[decision.id], quote = compact(decision.quote)
                guard (16...500).contains(quote.count) else { continue }
                let original = readable(source.excerpt, matching: quote)
                guard !original.isEmpty, let basis = decision.basis.flatMap(Basis.init(rawValue:)),
                      let explanation = decision.reason.map(compact), (1...320).contains(explanation.count),
                      autoreleasepool(invoking: { contains(original, in: source, metadata: &metadata) }),
                      quotes.insert(source.path + "\n" + quote).inserted else { continue }
                let fields = metadata[source.path] ?? [:]
                let publication = [fields["journal"], fields["year"]].compactMap { $0 }.joined(separator: " · ")
                let assessment = Assessment(basis: basis, reason: explanation, title: fields["title"],
                                            publication: publication.isEmpty ? nil : publication, doi: fields["doi"]?.lowercased(),
                                            overview: isOverview(fields))
                let support: Verdict = basis == .unclear && verdict == .direct ? .partial : verdict
                hits.append(LibraryHit(path: source.path, folderID: source.folderID, page: source.page, excerpt: original,
                                       score: source.score, sectionTitle: source.sectionTitle,
                                       matchQuery: "\"" + quote.replacingOccurrences(of: "\"", with: " ") + "\"", evidence: topic ? .background : support, assessment: assessment))
            }
        }
        return hits
    }

    static func isOverview(_ fields: [String: String]) -> Bool {
        if fields["isbn"] != nil || fields["edition"] != nil || fields["hasBookISBN"] != nil { return true }
        let title = SearchLexicon.words(fields["title"] ?? "")
        let journal = SearchLexicon.words(fields["journal"] ?? "")
        return journal.starts(with: ["annual", "review"]) || title.contains("review") || title.contains("overview") || title.contains("survey")
            || title.starts(with: ["state", "of", "the", "art"])
    }

    private static func contains(_ quote: String, in hit: LibraryHit, metadata: inout [String: [String: String]]) -> Bool {
        let url = URL(fileURLWithPath: hit.path)
        if hit.isMarkdown {
            guard let text = try? SearchMarkdown.read(url),
                  let section = SearchMarkdown.sections(text).first(where: { $0.number == hit.page }) else { return false }
            return compact(SearchMarkdown.searchText(section.source)).contains(quote)
        }
        guard let pdf = PDFDocument(url: url), pdf.allowsCopying, hit.page > 0, hit.page <= pdf.pageCount,
              let text = pdf.page(at: hit.page - 1)?.string else { return false }
        guard compact(text).contains(quote) else { return false }
        if metadata[hit.path] == nil {
            var fields = ReferencePDFMetadata.fields(pdf, fallback: hit.name)
            if pdf.pageCount > 6, fields["journal"] == nil, fields["isbn"] == nil, fields["type"] == nil {
                // Multiple editions identify a book without selecting an ISBN for the bibliography.
                let front = (0..<6).compactMap { pdf.page(at: $0)?.string.map { String($0.prefix(6000)) } }
                if !ReferenceBookLookup.frontISBNs(in: front).isEmpty { fields["hasBookISBN"] = "true" }
            }
            metadata[hit.path] = fields
        }
        return true
    }
}
