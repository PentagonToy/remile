import Foundation
import PDFKit
import SQLite3

struct LibraryFolder: Identifiable, Sendable, Equatable {
    let id: String
    let path: String
    let bookmark: Data
    var name: String { URL(fileURLWithPath: path).lastPathComponent }
    func url() throws -> URL { try resolved().url }
    func resolved() throws -> (url: URL, renew: Bool) {
        var stale = false
        do {
            let url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI], bookmarkDataIsStale: &stale)
            return (url, stale)
        } catch {
            let failure = error as NSError
            guard failure.domain == NSCocoaErrorDomain, failure.code == CocoaError.fileReadCorruptFile.rawValue else { throw error }
            do { return (try Self.verifiedUnscopedURL(bookmark, path: path), true) }
            catch { throw LibraryIndex.Failure.inaccessible }
        }
    }
    static func verifiedUnscopedURL(_ bookmark: Data, path: String) throws -> URL {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], bookmarkDataIsStale: &stale)
        let expected = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        let actual = url.standardizedFileURL.resolvingSymlinksInPath()
        var directory: ObjCBool = false
        guard url.isFileURL, actual.path == expected.path,
              FileManager.default.fileExists(atPath: actual.path, isDirectory: &directory), directory.boolValue,
              FileManager.default.isReadableFile(atPath: actual.path) else { throw LibraryIndex.Failure.inaccessible }
        return actual
    }

}

struct LibrarySummary: Sendable, Equatable {
    var folders: [LibraryFolder] = []
    var documents = 0
    var pages = 0
    var needsOCR = 0
    var failed = 0
    var needsAttention = 0
}
struct LibraryIndexedDocument: Identifiable, Sendable {
    let path: String
    let folderID: String
    let emptyPages: Int
    let error: String?
    var failed: Bool { error != nil }
    var id: String { path }
    var name: String { URL(fileURLWithPath: path).lastPathComponent }
    var status: String { failed ? "Not indexed" : emptyPages == 1 ? "1 page may need OCR" : emptyPages > 1 ? "\(emptyPages) pages may need OCR" : "Indexed" }
}

enum LibraryCoverage: String, CaseIterable, Sendable {
    case attention = "Needs attention", failed = "Not indexed", textless = "May need OCR", all = "All files"

    var condition: String {
        switch self {
        case .attention: " AND (documents.error IS NOT NULL OR documents.empty_pages>0)"
        case .failed: " AND documents.error IS NOT NULL"
        case .textless: " AND documents.empty_pages>0"
        case .all: ""
        }
    }
}

struct LibrarySearchFilter: Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case all = "All formats", pdf = "PDF", markdown = "Markdown"
    }

    var folderID: String?
    var fileName = ""
    var kind: Kind = .all
    var requireAllWords = false
    var isActive: Bool { folderID != nil || !fileName.isEmpty || kind != .all || requireAllWords }

    // Both ranked retrieval and the FTS fallback apply this before ordering and paging.
    var predicate: (sql: String, values: [String]) {
        var sql = "", values: [String] = []
        if let folderID { sql += " AND documents.folder=?"; values.append(folderID) }
        if !fileName.isEmpty { sql += " AND remile_file_name_matches(documents.path,?)"; values.append(fileName) }
        switch kind {
        case .all: break
        case .pdf: sql += " AND lower(documents.path) LIKE '%.pdf'"
        case .markdown: sql += " AND lower(documents.path) NOT LIKE '%.pdf'"
        }
        return (sql, values)
    }
}

struct LibraryHit: Identifiable, Sendable {
    let path: String
    let folderID: String
    let page: Int
    let excerpt: String
    let score: Double
    var sectionTitle: String? = nil
    var matchQuery: String? = nil
    var evidence: SearchEvidence.Verdict? = nil
    var assessment: SearchEvidence.Assessment? = nil
    var indexedRow: Int64? = nil
    var excerptCentre: Int? = nil
    var evidenceLabel: String {
        [evidence?.label, assessment?.basis.label].compactMap { $0 }.joined(separator: " · ")
    }
    var id: String { path + "#" + String(page) }
    var name: String { assessment?.title ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }
    var isMarkdown: Bool { URL(fileURLWithPath: path).pathExtension.lowercased() != "pdf" }
    var location: String { isMarkdown ? (sectionTitle ?? "Section \(page)") : "Page \(page)" }
}

struct LibrarySearchPage: Sendable {
    let hits: [LibraryHit]
    let hasMore: Bool
    let base: LibrarySearchBase?

    init(hits: [LibraryHit], hasMore: Bool, base: LibrarySearchBase? = nil) {
        self.hits = hits
        self.hasMore = hasMore
        self.base = base
    }
}

struct LibrarySearchBase: Sendable {
    fileprivate let rankerID: UUID
    fileprivate let query: String
    fileprivate let filter: LibrarySearchFilter
    fileprivate let allowed: Set<Int64>?
    fileprivate let scores: [Float]
}

struct LibraryProgress: Sendable {
    let completed: Int
    let total: Int
    let name: String
    var preparingSearch = false
    var recognisingScans = false
}

struct LibraryOCRSummary: Sendable {
    var updated = 0
    var skipped = 0
    var failed = 0

    var message: String {
        var counts = [updated == 1 ? "1 PDF indexed" : "\(updated.formatted()) PDFs indexed"]
        if skipped > 0 { counts.append("\(skipped.formatted()) skipped") }
        if failed > 0 { counts.append("\(failed.formatted()) failed") }
        return counts.joined(separator: " · ")
    }
}

enum SearchScope {
    static let bibliographyPreference = "search.includeBibliography"
    static var includesBibliography: Bool { UserDefaults.standard.bool(forKey: bibliographyPreference) }
}

struct SearchPageStructure {
    let body: String
    let bibliography: String
    static func marginKey(_ line: String) -> String {
        line.lowercased().split(whereSeparator: { $0.isWhitespace || $0.isNumber }).joined(separator: " ")
    }
    static func marginLines(_ text: String) -> Set<String> {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.count >= 8 else { return [] }
        return Set((Array(lines.prefix(2)) + Array(lines.suffix(2))).map(marginKey).filter { (8...120).contains($0.count) })
    }
    private static let references = try! NSRegularExpression(pattern: "(?i)^(?:[0-9.]+[ .]+)?(?:references|bibliography|literature cited)$")
    private static let entry = try! NSRegularExpression(pattern: "^(?:\\s*\\[\\d+\\]|\\s*\\d+[.)]\\s)|\\b(?:19|20)\\d{2}[a-z]?\\b")
    private static let resume = try! NSRegularExpression(pattern: "(?i)^(?:appendix(?:[ .:]|$)|appendices$|chapter[ \\t]+[0-9]+|supplementary material)")
    static func analyse(_ text: String, repeatedMargins: Set<String> = [], inBibliography: inout Bool) -> Self {
        let lines = text.components(separatedBy: .newlines)
        var body: [String] = [], bibliography: [String] = []
        if inBibliography {
            let evidence = lines.filter { entry.firstMatch(in: $0, range: NSRange(location: 0, length: ($0 as NSString).length)) != nil }.count
            if evidence < 2 { inBibliography = false }
        }
        for (offset, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "# "))
            let range = NSRange(location: 0, length: (trimmed as NSString).length)
            if resume.firstMatch(in: trimmed, range: range) != nil { inBibliography = false }
            if references.firstMatch(in: trimmed, range: range) != nil {
                let following = lines.dropFirst(offset + 1).prefix(24)
                let evidence = following.filter { entry.firstMatch(in: $0, range: NSRange(location: 0, length: ($0 as NSString).length)) != nil }.count
                if evidence >= 2 { inBibliography = true }
            }
            let margin = offset < 2 || offset >= lines.count - 2
            if margin && repeatedMargins.contains(marginKey(line)) { continue }
            if margin && trimmed.allSatisfy(\.isNumber) && !trimmed.isEmpty { continue }
            if inBibliography { bibliography.append(line) } else { body.append(line) }
        }
        let content = body.joined(separator: "\n")
        // A page start is not evidence of a heading. Markdown headings are supplied separately.
        return Self(body: content, bibliography: bibliography.joined(separator: "\n"))
    }
}

/// Serial ownership of one SQLite connection.
actor LibraryIndex {
    static let shared = LibraryIndex()

    enum Failure: LocalizedError {
        case database(String), folderOverlap, inaccessible, invalidPDF, emptyQuery, invalidQuery, refreshing
        var errorDescription: String? {
            switch self {
            case .database(let message): return "The search index could not be updated: \(message)"
            case .folderOverlap: return "This folder is already covered by the library. Choose a separate folder."
            case .inaccessible: return "The folder is unavailable. Reconnect its drive or add it again."
            case .invalidPDF: return "This PDF is locked, damaged or does not allow text extraction."
            case .emptyQuery: return "Enter words or a phrase in quotation marks."
            case .invalidQuery: return "Use balanced quotation marks and no more than 24 terms or 512 characters."
            case .refreshing: return "The search index is already being updated in another window."
            }
        }
    }
    private var database: OpaquePointer?
    private var recentEvidence: [(key: SearchEvidence.Key, paths: Set<String>, batch: SearchEvidence.Batch)] = []
    private var sparseRanker: SparseSearchRanker?
    private var sparseVersion: Int32 = -1
    private var sparseKey = ""
    private(set) var lastRankerPreparation = "none"
    private let managedLocation: Bool
    private let location: URL
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private var refreshing = false
    private let indexWorkers: Int
    private let excerptWorkers: Int

    init(location: URL? = nil, indexWorkers: Int? = nil, excerptWorkers: Int? = nil) {
        self.location = location ?? StorageLocation.search
        self.managedLocation = location == nil
        let available = min(DocumentWorkerPool.limit, max(1, ProcessInfo.processInfo.activeProcessorCount))
        self.indexWorkers = min(available, max(1, indexWorkers ?? available))
        self.excerptWorkers = min(available, max(1, excerptWorkers ?? available))
    }
    deinit { if let database { sqlite3_close(database) } }

    private func connect() throws {
        guard database == nil else { return }
        if managedLocation { try StoragePaths.restoreLocalSearch(to: location) }
        try FileManager.default.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        guard sqlite3_open_v2(location.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open storage."
            if let handle { sqlite3_close(handle) }
            throw Failure.database(message)
        }
        database = handle
        sqlite3_busy_timeout(handle, 1500)
        do {
            let result = sqlite3_create_function_v2(handle, "remile_file_name_matches", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { context, _, inputs in
                guard let inputs, let path = sqlite3_value_text(inputs[0]), let term = sqlite3_value_text(inputs[1]) else {
                    sqlite3_result_int(context, 0)
                    return
                }
                let name = String(cString: path).split(separator: "/").last ?? ""
                let match = name.range(of: String(cString: term), options: [.caseInsensitive, .diacriticInsensitive]) != nil
                sqlite3_result_int(context, match ? 1 : 0)
            }, nil, nil, nil)
            guard result == SQLITE_OK else { throw failure() }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: location.path)
            try execute("PRAGMA journal_mode=WAL")
            try execute("PRAGMA foreign_keys=ON")
            try execute("CREATE TABLE IF NOT EXISTS folders(id TEXT PRIMARY KEY, path TEXT NOT NULL UNIQUE, bookmark BLOB NOT NULL)")
            try execute("CREATE TABLE IF NOT EXISTS documents(path TEXT PRIMARY KEY, folder TEXT NOT NULL REFERENCES folders(id) ON DELETE CASCADE, revision TEXT NOT NULL, pages INTEGER NOT NULL, empty_pages INTEGER NOT NULL, error TEXT)")
            try execute("CREATE INDEX IF NOT EXISTS documents_by_folder ON documents(folder)")
            try execute("CREATE VIRTUAL TABLE IF NOT EXISTS pages USING fts5(path UNINDEXED, page UNINDEXED, heading, body, tokenize='unicode61 remove_diacritics 2')")
            try execute("CREATE VIRTUAL TABLE IF NOT EXISTS search_pages USING fts5(path UNINDEXED,page UNINDEXED,heading,body,bibliography,tokenize='unicode61 remove_diacritics 2')")
            try execute("CREATE TABLE IF NOT EXISTS search_identity(id TEXT NOT NULL)")
            try execute("INSERT INTO search_identity SELECT lower(hex(randomblob(16))) WHERE NOT EXISTS(SELECT 1 FROM search_identity)")
            try execute("CREATE TABLE IF NOT EXISTS search_metadata(key TEXT PRIMARY KEY,value INTEGER NOT NULL)")
            try execute("INSERT OR IGNORE INTO search_metadata VALUES('generation',0)")
            try execute("CREATE VIRTUAL TABLE IF NOT EXISTS search_vocabulary USING fts5vocab(search_pages, 'row')")
            try execute("CREATE VIRTUAL TABLE IF NOT EXISTS vocabulary USING fts5vocab(pages, 'row')")
        } catch {
            sqlite3_close(handle); database = nil; throw error
        }
    }

    private func statement(_ sql: String, _ values: [String] = []) throws -> OpaquePointer {
        var result: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &result, nil) == SQLITE_OK, let result else { throw failure() }
        do { try bind(values, to: result) }
        catch { sqlite3_finalize(result); throw error }
        return result
    }
    private func bind(_ values: [String], to statement: OpaquePointer) throws {
        for (offset, value) in values.enumerated() {
            guard sqlite3_bind_text(statement, Int32(offset + 1), value, -1, transient) == SQLITE_OK else { throw failure() }
        }
    }
    private func failure() -> Failure { .database(database.map { String(cString: sqlite3_errmsg($0)) } ?? "Storage is closed.") }
    private func text(_ row: OpaquePointer, _ column: Int32) -> String { sqlite3_column_text(row, column).map { String(cString: $0) } ?? "" }
    private func execute(_ sql: String, _ values: [String] = []) throws {
        let row = try statement(sql, values); defer { sqlite3_finalize(row) }
        let status = sqlite3_step(row)
        guard status == SQLITE_DONE || status == SQLITE_ROW else { throw failure() }
    }

    func indexedDocuments(issuesOnly: Bool = false) throws -> [LibraryIndexedDocument] {
        try indexedDocuments(coverage: issuesOnly ? .attention : .all)
    }

    func indexedDocuments(coverage: LibraryCoverage, filter: LibrarySearchFilter = .init(), offset: Int = 0, limit: Int = 2000) throws -> [LibraryIndexedDocument] {
        try connect()
        let scope = filter.predicate
        let rows = try statement("""
            SELECT path,folder,empty_pages,error FROM documents WHERE 1=1
            \(coverage.condition) \(scope.sql)
            ORDER BY error IS NOT NULL DESC,empty_pages DESC,path LIMIT ? OFFSET ?
            """, scope.values + [String(limit), String(offset)])
        defer { sqlite3_finalize(rows) }
        var result: [LibraryIndexedDocument] = []
        var status = sqlite3_step(rows)
        while status == SQLITE_ROW {
            try Task.checkCancellation()
            let error = sqlite3_column_type(rows, 3) == SQLITE_NULL ? nil : text(rows, 3)
            result.append(LibraryIndexedDocument(path: text(rows, 0), folderID: text(rows, 1), emptyPages: Int(sqlite3_column_int(rows, 2)), error: error))
            status = sqlite3_step(rows)
        }
        guard status == SQLITE_DONE else { throw failure() }
        return result
    }

    func foldersWithCoverageIssues() throws -> Set<String> {
        try connect()
        let rows = try statement("SELECT DISTINCT folder FROM documents WHERE error IS NOT NULL OR empty_pages>0")
        defer { sqlite3_finalize(rows) }
        var result = Set<String>()
        var status = sqlite3_step(rows)
        while status == SQLITE_ROW {
            try Task.checkCancellation()
            result.insert(text(rows, 0))
            status = sqlite3_step(rows)
        }
        guard status == SQLITE_DONE else { throw failure() }
        return result
    }
    func surfPDFCandidates(for paper: ReferenceRecord) throws -> [(file: URL, folder: LibraryFolder)] {
        let doi = ReferenceDuplicates.normaliseDOI(paper.fields["doi"] ?? "")
        let title = paper.title.replacingOccurrences(of: "\"", with: " ").split(whereSeparator: \.isWhitespace)
            .prefix(12).joined(separator: " ")
        let phrases = [doi, title].filter { (12...512).contains($0.count) && !$0.contains("\"") }
        guard !phrases.isEmpty else { return [] }
        try connect(); try ensureSearchText()
        var pdf = LibrarySearchFilter()
        pdf.kind = .pdf
        let scope = pdf.predicate
        let limit = 12, frontPages = 3
        let row = try statement("""
            SELECT pages.path,documents.folder
            \(Self.searchMatchSQL)\(scope.sql) AND CAST(pages.page AS INTEGER) <= CAST(? AS INTEGER)
            ORDER BY bm25(search_pages,0,0,4,1,0.15),pages.path,CAST(pages.page AS INTEGER) LIMIT ?
            """)
        defer { sqlite3_finalize(row) }
        var seen = Set<String>()
        var hits: [(path: String, folderID: String)] = []
        for phrase in phrases {
            let expression = try Self.expression("\"" + phrase + "\"")
            let match = Self.searchMatchExpression(expression, includeBibliography: false)
            sqlite3_reset(row)
            try bind([match] + scope.values + [String(frontPages), String(limit * frontPages)], to: row)
            var status = sqlite3_step(row)
            while status == SQLITE_ROW {
                try Task.checkCancellation()
                let path = text(row, 0)
                if seen.insert(path).inserted { hits.append((path, text(row, 1))) }
                if hits.count == limit { break }
                status = sqlite3_step(row)
            }
            if hits.count == limit { break }
            guard status == SQLITE_DONE else { throw failure() }
        }
        guard !hits.isEmpty else { return [] }
        sqlite3_reset(row)
        let roots = Dictionary(uniqueKeysWithValues: try folders(ids: Set(hits.map(\.folderID))).map { ($0.id, $0) })
        return hits.compactMap { hit in
            guard let folder = roots[hit.folderID] else { return nil }
            return (URL(fileURLWithPath: hit.path), folder)
        }
    }

    private func folders(ids: Set<String>? = nil) throws -> [LibraryFolder] {
        let ids = ids?.sorted()
        let scope = ids.map { " WHERE id IN (" + Array(repeating: "?", count: $0.count).joined(separator: ",") + ")" } ?? ""
        var result: [LibraryFolder] = []
        let folders = try statement("SELECT id,path,bookmark FROM folders" + scope + " ORDER BY path", ids ?? [])
        defer { sqlite3_finalize(folders) }
        while sqlite3_step(folders) == SQLITE_ROW {
            let bytes = sqlite3_column_bytes(folders, 2)
            guard let blob = sqlite3_column_blob(folders, 2), bytes > 0 else { continue }
            var folder = LibraryFolder(id: text(folders, 0), path: text(folders, 1), bookmark: Data(bytes: blob, count: Int(bytes)))
            if let resolved = try? folder.resolved(), resolved.renew {
                let scope = resolved.url.startAccessingSecurityScopedResource()
                defer { if scope { resolved.url.stopAccessingSecurityScopedResource() } }
                if let renewed = try? resolved.url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
                    let update = try statement("UPDATE folders SET bookmark=? WHERE id=?", ["", folder.id])
                    let binding = renewed.withUnsafeBytes { sqlite3_bind_blob(update, 1, $0.baseAddress, Int32($0.count), transient) }
                    let saved = binding == SQLITE_OK && sqlite3_step(update) == SQLITE_DONE
                    sqlite3_finalize(update)
                    if saved { folder = LibraryFolder(id: folder.id, path: folder.path, bookmark: renewed) }
                }
            }
            result.append(folder)
        }
        return result
    }

    func summary() throws -> LibrarySummary {
        try connect()
        var result = LibrarySummary(folders: try folders())
        let totals = try statement("SELECT COUNT(*),COALESCE(SUM(pages),0),COALESCE(SUM(empty_pages),0),COALESCE(SUM(error IS NOT NULL),0),COALESCE(SUM(error IS NOT NULL OR empty_pages>0),0) FROM documents")
        defer { sqlite3_finalize(totals) }
        if sqlite3_step(totals) == SQLITE_ROW {
            result.documents = Int(sqlite3_column_int(totals, 0)); result.pages = Int(sqlite3_column_int(totals, 1))
            result.needsOCR = Int(sqlite3_column_int(totals, 2)); result.failed = Int(sqlite3_column_int(totals, 3)); result.needsAttention = Int(sqlite3_column_int(totals, 4))
        }
        return result
    }

    @discardableResult func add(_ url: URL) throws -> String {
        try connect()
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        for folder in try folders() {
            let path = folder.path
            if canonical.path == path || canonical.path.hasPrefix(path + "/") || path.hasPrefix(canonical.path + "/") { throw Failure.folderOverlap }
        }
        let scope = url.startAccessingSecurityScopedResource(); defer { if scope { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        let id = UUID().uuidString
        let row = try statement("INSERT INTO folders VALUES(?,?,?)", [id, canonical.path])
        defer { sqlite3_finalize(row) }
        let status = bookmark.withUnsafeBytes { sqlite3_bind_blob(row, 3, $0.baseAddress, Int32($0.count), transient) }
        guard status == SQLITE_OK, sqlite3_step(row) == SQLITE_DONE else { throw failure() }
        return id
    }

    private func invalidateRanker() {
        recentEvidence.removeAll()
        sparseRanker = nil
        for suffix in ["body-rank", "all-rank"] { try? FileManager.default.removeItem(at: location.deletingPathExtension().appendingPathExtension(suffix)) }
    }
    func remove(_ folder: LibraryFolder) throws {
        guard !refreshing else { throw Failure.refreshing }
        try connect(); invalidateRanker(); try execute("BEGIN IMMEDIATE")
        do {
            try execute("UPDATE search_metadata SET value=value+1 WHERE key='generation'")
            try execute("DELETE FROM search_pages WHERE path IN (SELECT path FROM documents WHERE folder=?)", [folder.id])
            try execute("DELETE FROM pages WHERE path IN (SELECT path FROM documents WHERE folder=?)", [folder.id])
            try execute("DELETE FROM folders WHERE id=?", [folder.id])
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// A removed folder leaves reusable SQLite pages. Compact material slack on explicit removal.
    func reclaimIndexSpace() {
        guard !refreshing, (try? connect()) != nil else { return }
        let minimum = 4 * 1024 * 1024
        defer { try? execute("PRAGMA wal_checkpoint(TRUNCATE)") }
        let sql = "SELECT freelist_count * page_size, page_count * page_size FROM pragma_freelist_count, pragma_page_size, pragma_page_count"
        guard let sizes = try? statement(sql) else { return }
        let available: Int64
        let total: Int64
        if sqlite3_step(sizes) == SQLITE_ROW {
            available = sqlite3_column_int64(sizes, 0)
            total = sqlite3_column_int64(sizes, 1)
        } else {
            sqlite3_finalize(sizes)
            return
        }
        sqlite3_finalize(sizes)
        guard available >= Int64(minimum), available >= total / 4 else { return }
        // A busy reader or a full volume can defer compaction. The committed index remains reusable.
        try? execute("VACUUM")
    }

    @discardableResult
    func refresh(folderID: String? = nil, force: Bool = false, retryFailures: Bool = false, recogniseScans: Bool = false,
                 excludingOCRPaths: Set<String> = [], progress: @Sendable (LibraryProgress) async -> Void) async throws -> LibraryOCRSummary {
        guard !refreshing else { throw Failure.refreshing }
        refreshing = true
        defer { refreshing = false }
        try connect(); try ensureSearchText()
        var ocrSummary = LibraryOCRSummary()
        for folder in try folders() where folderID == nil || folder.id == folderID {
            try Task.checkCancellation()
            let failed = retryFailures ? try indexedDocuments(coverage: .failed, filter: .init(folderID: folder.id), limit: -1) : []
            if retryFailures && failed.isEmpty { continue }
            await progress(LibraryProgress(completed: 0, total: 0, name: "Checking for changes…"))
            let url = try folder.url()
            let scope = url.startAccessingSecurityScopedResource(); defer { if scope { url.stopAccessingSecurityScopedResource() } }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw Failure.inaccessible }
            if retryFailures {
                let root = url.resolvingSymlinksInPath().path
                let prefix = root.hasSuffix("/") ? root : root + "/"
                let files = failed.compactMap { document -> URL? in
                    let file = URL(fileURLWithPath: document.path)
                    let resolved = file.resolvingSymlinksInPath().path
                    return resolved == file.path && resolved.hasPrefix(prefix) ? file : nil
                }
                try await indexFiles(files, folder: folder.id, force: false, progress: progress)
                continue
            }
            // An incomplete traversal must never remove files from the previous index.
            var traversalError: Error?
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey, .fileResourceIdentifierKey]
            guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in
                traversalError = error; return false
            }) else { throw Failure.inaccessible }
            let previous = try statement("SELECT path,revision FROM documents WHERE folder=? AND error IS NULL", [folder.id])
            var revisions: [String: String] = [:]
            while sqlite3_step(previous) == SQLITE_ROW { revisions[text(previous, 0)] = text(previous, 1) }
            sqlite3_finalize(previous)
            var files: [URL] = []
            var seen = Set<String>()
            while let file = walker.nextObject() as? URL {
                try Task.checkCancellation()
                if ["pdf", "md", "markdown", "mdown"].contains(file.pathExtension.lowercased()), try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                    let canonical = file.resolvingSymlinksInPath()
                    guard seen.insert(canonical.path).inserted else { continue }
                    if try force || revisions[canonical.path] != Self.revision(canonical) { files.append(canonical) }
                }
            }
            if let traversalError { throw traversalError }
            try await indexFiles(files.sorted { $0.path < $1.path }, folder: folder.id, force: force, progress: progress)
            try Task.checkCancellation()
            let existing = try statement("SELECT path FROM documents WHERE folder=?", [folder.id])
            var removed: [String] = []
            while sqlite3_step(existing) == SQLITE_ROW { let path = text(existing, 0); if !seen.contains(path) { removed.append(path) } }
            sqlite3_finalize(existing)
            if !removed.isEmpty { invalidateRanker() }
            try execute("BEGIN IMMEDIATE")
            do {
                for path in removed { try execute("DELETE FROM search_pages WHERE path=?", [path]); try execute("DELETE FROM pages WHERE path=?", [path]); try execute("DELETE FROM documents WHERE path=?", [path]) }
                if !removed.isEmpty { try execute("UPDATE search_metadata SET value=value+1 WHERE key='generation'") }
                try execute("COMMIT")
            } catch { try? execute("ROLLBACK"); throw error }
            if recogniseScans {
                let result = try await recogniseIndexedScans(folder: folder, root: url, excluding: excludingOCRPaths, progress: progress)
                ocrSummary.updated += result.updated
                ocrSummary.skipped += result.skipped
                ocrSummary.failed += result.failed
            }
        }
        try Task.checkCancellation()
        await progress(LibraryProgress(completed: 0, total: 1, name: "Preparing search…", preparingSearch: true))
        try prepareSearch()
        return ocrSummary
    }

    private func recogniseIndexedScans(folder: LibraryFolder, root: URL, excluding: Set<String>,
                                       progress: @Sendable (LibraryProgress) async -> Void) async throws -> LibraryOCRSummary {
        let candidates = try indexedDocuments(coverage: .textless, filter: .init(folderID: folder.id), limit: -1)
            .filter { !$0.failed && URL(fileURLWithPath: $0.path).pathExtension.lowercased() == "pdf" }
        let directory = root.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = directory.hasSuffix("/") ? directory : directory + "/"
        var summary = LibraryOCRSummary()
        var ordinary: [URL] = [], large: [URL] = []
        for candidate in candidates {
            try Task.checkCancellation()
            let file = URL(fileURLWithPath: candidate.path)
            guard candidate.path.hasPrefix(prefix), !excluding.contains(candidate.path),
                  file.resolvingSymlinksInPath().path == candidate.path else { summary.skipped += 1; continue }
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max
            if size > 64 * 1024 * 1024 { large.append(file) }
            else { ordinary.append(file) }
        }
        var completed = summary.skipped
        let batches = [(files: ordinary, workers: min(2, indexWorkers)), (files: large, workers: 1)]
        for batch in batches where !batch.files.isEmpty {
            await progress(LibraryProgress(completed: completed, total: candidates.count, name: batch.files[0].lastPathComponent,
                                           recognisingScans: true))
            try await withThrowingTaskGroup(of: OCRFile.self) { group in
                var pending = batch.files.makeIterator()
                for _ in 0..<min(batch.workers, batch.files.count) {
                    if let file = pending.next() { _ = group.addTaskUnlessCancelled { try await Self.recogniseFile(file) } }
                }
                while let result = try await group.next() {
                    try Task.checkCancellation()
                    if let entry = result.indexed {
                        if try storeIndexDocument(entry.document, at: entry.url, folder: folder.id, force: true) {
                            summary.updated += 1
                        } else { summary.failed += 1 }
                    } else if result.failed { summary.failed += 1 }
                    else { summary.skipped += 1 }
                    if let file = pending.next() { _ = group.addTaskUnlessCancelled { try await Self.recogniseFile(file) } }
                    completed += 1
                    await progress(LibraryProgress(completed: completed, total: candidates.count, name: result.name, recognisingScans: true))
                }
            }
        }
        return summary
    }

    private struct OCRFile: Sendable {
        let name: String
        var indexed: PreparedFile?
        var failed = false
    }

    private static func recogniseFile(_ url: URL) async throws -> OCRFile {
        let name = url.lastPathComponent
        do {
            guard let mixed = try await recogniseAndSave(url) else { return OCRFile(name: name) }
            let indexed = await Self.prepareIndexFile(URL(fileURLWithPath: url.path), mixed: mixed)
            return OCRFile(name: name, indexed: indexed)
        } catch is CancellationError {
            throw CancellationError()
        } catch PDFPageOCR.Failure.protected {
            return OCRFile(name: name)
        } catch PDFPageOCR.Failure.signed {
            return OCRFile(name: name)
        } catch {
            return OCRFile(name: name, failed: true)
        }
    }

    private static func recogniseAndSave(_ url: URL) async throws -> [Int: String]? {
        let source = try await DocumentWorkerPool.shared.run {
            try StorageFileAccess.requireWritable(url)
            let version = try PDFFileAccess.Version(url)
            guard version.size <= UInt64(PDFPageOCR.maximumBytes) else { throw PDFPageOCR.Failure.tooLarge }
            guard let snapshot = try PDFFileAccess.read(url, since: nil), snapshot.version == version else {
                throw PDFPageOCR.Failure.changed
            }
            return snapshot
        }
        let recognised = try await PDFPageOCR.searchable(data: source.data, includeMixedForIndex: true)
        guard recognised.data != nil || !recognised.indexText.isEmpty else { return nil }
        try await DocumentWorkerPool.shared.run {
            try Task.checkCancellation()
            guard url.resolvingSymlinksInPath() == url.standardizedFileURL,
                  try PDFFileAccess.Version(url) == source.version else { throw PDFPageOCR.Failure.changed }
            if let output = recognised.data { try PDFFileAccess.replace(url, with: output) { $0 == source.data } }
        }
        return recognised.indexText
    }

    private func indexFiles(_ files: [URL], folder: String, force: Bool,
                            progress: @Sendable (LibraryProgress) async -> Void) async throws {
        guard let first = files.first else { return }
        let clock = ContinuousClock()
        await progress(LibraryProgress(completed: 0, total: files.count, name: first.lastPathComponent))
        var nextProgress = clock.now.advanced(by: .milliseconds(100))
        var completed = 0
        try await withThrowingTaskGroup(of: PreparedFile.self) { group in
            var pending = files.makeIterator()
            for _ in 0..<min(indexWorkers, files.count) {
                guard let file = pending.next() else { break }
                _ = group.addTaskUnlessCancelled { await Self.prepareIndexFile(file) }
            }
            while let entry = try await group.next() {
                try Task.checkCancellation()
                try storeIndexDocument(entry.document, at: entry.url, folder: folder, force: force)
                // Refill after storing so decoded PDFs stay within the worker budget.
                if let file = pending.next() {
                    _ = group.addTaskUnlessCancelled { await Self.prepareIndexFile(file) }
                }
                completed += 1
                if clock.now >= nextProgress || completed == files.count {
                    await progress(LibraryProgress(completed: completed, total: files.count, name: entry.url.lastPathComponent))
                    nextProgress = clock.now.advanced(by: .milliseconds(100))
                }
            }
        }
        try Task.checkCancellation()
    }

    private struct PreparedFile: Sendable {
        let url: URL
        let document: Result<IndexDocument, Error>
    }

    private static func prepareIndexFile(_ file: URL, mixed: [Int: String] = [:]) async -> PreparedFile {
        do {
            let document = try await DocumentWorkerPool.shared.run { try Self.readIndexDocument(file, mixed: mixed) }
            return PreparedFile(url: file, document: .success(document))
        } catch { return PreparedFile(url: file, document: .failure(error)) }
    }

    private struct IndexDocument: Sendable {
        struct Page: Sendable {
            let number: Int
            let heading: String
            let body: String
            var searchable: [String] = []
        }

        let revision: String
        let pageCount: Int
        let emptyPages: Int
        let pages: [Page]
    }

    private static func revision(_ url: URL) throws -> String {
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .fileResourceIdentifierKey])
        let format = url.pathExtension.lowercased() == "pdf" ? "search-v6" : "search-v4"
        return "\(format):\(values.contentModificationDate?.timeIntervalSince1970 ?? 0):\(values.fileSize ?? 0):\(String(describing: values.fileResourceIdentifier))"
    }

    private static func readIndexDocument(_ url: URL, mixed: [Int: String] = [:]) throws -> IndexDocument {
        try Task.checkCancellation()
        let stamp = try Self.revision(url)
        let isPDF = url.pathExtension.lowercased() == "pdf"
        let (pageCount, empty, extracted) = try autoreleasepool { () throws -> (Int, Int, [IndexDocument.Page]) in
            if !isPDF {
                let sections = SearchMarkdown.sections(try SearchMarkdown.read(url))
                let pages = try sections.map { section in
                    try Task.checkCancellation()
                    return IndexDocument.Page(number: section.number, heading: section.title, body: SearchMarkdown.searchText(section.source))
                }
                return (pages.count, 0, pages)
            }
            guard let pdf = PDFDocument(url: url), !pdf.isLocked, pdf.allowsCopying else { throw Failure.invalidPDF }
            let article = ReferencePDFMetadata.repositoryArticle(pdf)
            var pages: [IndexDocument.Page] = [], empty = 0
            let count = pdf.pageCount
            for number in (article?.page ?? 0)..<count {
                try Task.checkCancellation()
                autoreleasepool {
                    guard let page = pdf.page(at: number) else { empty += 1; return }
                    var body = page.string ?? ""
                    let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.isEmpty { empty += 1; return }
                    if let additional = mixed[number] { body += "\n" + additional }
                    else if PDFPageOCR.needsBodyText(page, text: text) { empty += 1 }
                    let heading = article?.page == number ? (article?.title ?? "") : ""
                    pages.append(.init(number: number + 1, heading: heading, body: body))
                }
            }
            return (count, empty, pages)
        }
        var repeated = Set<String>()
        if isPDF {
            var counts: [String: Int] = [:]
            for page in extracted {
                try Task.checkCancellation()
                for key in SearchPageStructure.marginLines(page.body) { counts[key, default: 0] += 1 }
            }
            repeated = Set(counts.filter { $0.value >= max(3, (extracted.count + 1) / 2) }.map(\.key))
        }
        var bibliography = false
        let pages = try extracted.map { page in
            try Task.checkCancellation()
            var page = page
            let analysis = SearchPageStructure.analyse(page.body, repeatedMargins: repeated, inBibliography: &bibliography)
            page.searchable = [page.heading, analysis.body, analysis.bibliography].map(SearchNormalisation.indexText)
            return page
        }
        return IndexDocument(revision: stamp, pageCount: pageCount, emptyPages: empty, pages: pages)
    }

    @discardableResult
    private func storeIndexDocument(_ result: Result<IndexDocument, Error>, at url: URL, folder: String, force: Bool) throws -> Bool {
        let previous = try statement("SELECT revision,error FROM documents WHERE path=?", [url.path])
        let exists = sqlite3_step(previous) == SQLITE_ROW
        let previousRevision = exists && sqlite3_column_type(previous, 1) == SQLITE_NULL ? text(previous, 0) : nil
        sqlite3_finalize(previous)
        let latest = try? Self.revision(URL(fileURLWithPath: url.path))
        if !force, let latest, previousRevision == latest { return true }
        invalidateRanker()
        do {
            let document = try result.get()
            guard latest == document.revision else { throw CocoaError(.fileReadUnknown) }
            try execute("BEGIN IMMEDIATE")
            do {
                if exists {
                    try execute("DELETE FROM search_pages WHERE path=?", [url.path])
                    try execute("DELETE FROM pages WHERE path=?", [url.path])
                }
                for page in document.pages {
                    try Task.checkCancellation()
                    let number = String(page.number)
                    try execute("INSERT INTO pages(path,page,heading,body) VALUES(?,?,?,?)", [url.path, number, page.heading, page.body])
                    let row = String(sqlite3_last_insert_rowid(database))
                    try execute("INSERT INTO search_pages(rowid,path,page,heading,body,bibliography) VALUES(?,?,?,?,?,?)",
                                [row, url.path, number] + page.searchable)
                }
                try execute("INSERT OR REPLACE INTO documents VALUES(?,?,?,?,?,NULL)",
                            [url.path, folder, document.revision, String(document.pageCount), String(document.emptyPages)])
                try execute("UPDATE search_metadata SET value=value+1 WHERE key='generation'")
                try execute("COMMIT")
                return true
            } catch { try? execute("ROLLBACK"); throw error }
        } catch {
            if error is CancellationError { throw error }
            // Preserve old pages for retry, but hide stale results until a successful refresh.
            try execute("INSERT OR REPLACE INTO documents VALUES(?,?,?,0,0,?)", [url.path, folder, "", error.localizedDescription])
            try execute("UPDATE search_metadata SET value=value+1 WHERE key='generation'")
            return false
        }
    }

    /// Quoted phrases stay together; all terms are required and FTS syntax is escaped.
    static func queryTerms(_ query: String) throws -> [String] {
        guard query.count <= 512, query.filter({ $0 == "\"" }).count.isMultiple(of: 2) else { throw Failure.invalidQuery }
        let regex = try NSRegularExpression(pattern: "\"([^\"]+)\"|([^\\s\"]+)")
        let source = query as NSString
        let matches = regex.matches(in: query, range: NSRange(location: 0, length: source.length))
        guard matches.count <= 24 else { throw Failure.invalidQuery }
        let groups = matches.compactMap { match -> String? in
            let range = match.range(at: match.range(at: 1).location != NSNotFound ? 1 : 2)
            let term = source.substring(with: range)
            guard term.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return nil }
            return term
        }
        guard !groups.isEmpty else { throw Failure.emptyQuery }
        return groups
    }

    static func expression(_ query: String) throws -> String {
        try queryTerms(query).map { "\"" + SearchNormalisation.indexText($0) + "\"" }.joined(separator: " AND ")
    }

    func spellingSuggestions(_ query: String, includeBibliography: Bool = SearchScope.includesBibliography, filter: LibrarySearchFilter = .init()) throws -> [String] {
        try connect(); try ensureSearchText()
        guard !query.contains("\""), let groups = try? Self.queryTerms(query), groups.count <= 6,
              groups.allSatisfy({ $0.allSatisfy { $0.isLetter || $0.isNumber } }) else { return [] }
        let words = groups.map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")) }
        var choices = [[String]](), changed = 0
        for word in words {
            try Task.checkCancellation()
            let exact = try statement("SELECT term FROM search_vocabulary WHERE term=?", [word])
            let known = sqlite3_step(exact) == SQLITE_ROW; sqlite3_finalize(exact)
            if known || word.count < 4 || word.count > 32 { choices.append([word]); continue }
            changed += 1; guard changed <= 2 else { return [] }
            let limit = word.count >= 7 ? 2 : 1
            let row = try statement("SELECT term,doc FROM search_vocabulary WHERE length(term) BETWEEN CAST(? AS INTEGER) AND CAST(? AS INTEGER) ORDER BY doc DESC,term LIMIT 4000", [String(word.count - limit), String(word.count + limit)])
            defer { sqlite3_finalize(row) }
            var candidates: [(String, Int, Int)] = []
            var status = sqlite3_step(row)
            while status == SQLITE_ROW {
                try Task.checkCancellation()
                let term = text(row, 0), distance = SearchExpansion.distance(word, term, limit: limit)
                if distance <= limit { candidates.append((term, distance, Int(sqlite3_column_int(row, 1)))) }
                status = sqlite3_step(row)
            }
            guard status == SQLITE_DONE else { throw failure() }
            candidates.sort { a, b in a.1 == b.1 ? (a.2 == b.2 ? a.0 < b.0 : a.2 > b.2) : a.1 < b.1 }
            guard !candidates.isEmpty else { return [] }
            choices.append(candidates.prefix(2).map { $0.0 })
        }
        guard changed > 0 else { return [] }
        var variants: [[String]] = [[]]
        for choice in choices { variants = variants.flatMap { prefix in choice.map { prefix + [$0] } }.prefix(3).map { $0 } }
        var suggestions: [String] = []
        for variant in variants {
            let text = variant.joined(separator: " ")
            if try hasSearchMatch(text, includeBibliography: includeBibliography, filter: filter) { suggestions.append(text) }
        }
        return suggestions
    }
    func isCurrentDocument(_ path: String) throws -> Bool {
        try connect()
        guard let stamp = try? Self.revision(URL(fileURLWithPath: path)) else { return false }
        let document = try statement("SELECT revision FROM documents WHERE path=? AND error IS NULL", [path])
        defer { sqlite3_finalize(document) }
        return sqlite3_step(document) == SQLITE_ROW && text(document, 0) == stamp
    }

    func evidenceGeneration() throws -> Int64 {
        try connect()
        return try metadata("generation")
    }

    func cachedEvidence(_ key: SearchEvidence.Key) throws -> SearchEvidence.Batch? {
        guard !refreshing, let entry = recentEvidence.first(where: { $0.key == key }) else { return nil }
        for path in entry.paths {
            try Task.checkCancellation()
            guard try isCurrentDocument(path) else {
                recentEvidence.removeAll { $0.key == key }
                return nil
            }
        }
        guard try evidenceGeneration() == key.generation else { return nil }
        return entry.batch
    }

    func rememberEvidence(_ batch: SearchEvidence.Batch, key: SearchEvidence.Key, paths: Set<String>) throws {
        guard !refreshing, batch.skipped == 0, batch.checked == batch.total, !batch.hits.isEmpty,
              batch.hits.count <= 200, try evidenceGeneration() == key.generation else { return }
        try Task.checkCancellation()
        recentEvidence.removeAll { $0.key == key }
        recentEvidence.insert((key, paths, batch), at: 0)
        if recentEvidence.count > 4 { recentEvidence.removeLast() }
    }

    // fts5vocab reads the existing positional index. No second corpus or rebuild is required.
    func evidencePages(_ retrieval: SearchEvidence.Retrieval, filter: LibrarySearchFilter) throws -> [LibraryHit] {
        try connect()
        try ensureSearchText()
        try execute("CREATE VIRTUAL TABLE IF NOT EXISTS temp.evidence_terms USING fts5vocab(main,search_pages,instance)")
        let allowed = try matchingRows(expression: nil, includeBibliography: false, filter: filter)
        var postings: [Int64: [(Int, String)]] = [:]
        var stems = Set<String>()
        for term in retrieval.terms.sorted() {
            try Task.checkCancellation()
            let stem = SearchLexicon.stem(term)
            let prefix = stem.count >= 4 ? stem : term
            guard stems.insert(prefix).inserted else { continue }
            let variants = try statement("SELECT term FROM search_vocabulary WHERE term>=? AND term<?",
                                         [prefix, prefix + "\u{10ffff}"])
            defer { sqlite3_finalize(variants) }
            var status = sqlite3_step(variants)
            while status == SQLITE_ROW {
                let word = text(variants, 0)
                if SearchLexicon.stem(word) == stem {
                    let rows = try statement("SELECT doc,offset FROM evidence_terms WHERE term=? AND col='body'", [word])
                    defer { sqlite3_finalize(rows) }
                    var result = sqlite3_step(rows)
                    while result == SQLITE_ROW {
                        try Task.checkCancellation()
                        let id = sqlite3_column_int64(rows, 0)
                        if allowed?.contains(id) != false {
                            postings[id, default: []].append((Int(sqlite3_column_int(rows, 1)), stem))
                        }
                        result = sqlite3_step(rows)
                    }
                    guard result == SQLITE_DONE else { throw failure() }
                }
                status = sqlite3_step(variants)
            }
            guard status == SQLITE_DONE else { throw failure() }
        }

        var windows: [(id: Int64, score: Double, centre: Int, complete: Bool)] = []
        for (id, positions) in postings {
            try Task.checkCancellation()
            let best = retrieval.bestWindow(positions.sorted { $0.0 < $1.0 })
            if best.score > 0 { windows.append((id, best.score, best.centre, best.complete)) }
        }
        guard let strongest = windows.map(\.score).max() else { return [] }
        // Break coverage ties using corpus rarity without penalizing paraphrases at the cutoff.
        var relevance: [Int64: Double] = [:]
        if !retrieval.literal.isEmpty {
            let terms = retrieval.literal.map { "\"\($0)\"" }.joined(separator: " OR ")
            let ranks = try statement("SELECT rowid,bm25(search_pages) FROM search_pages WHERE search_pages MATCH ?", ["body : (\(terms))"])
            defer { sqlite3_finalize(ranks) }
            var status = sqlite3_step(ranks)
            while status == SQLITE_ROW {
                try Task.checkCancellation()
                let id = sqlite3_column_int64(ranks, 0)
                if postings[id] != nil { relevance[id] = sqlite3_column_double(ranks, 1) }
                status = sqlite3_step(ranks)
            }
            guard status == SQLITE_DONE else { throw failure() }
        }
        let row = try statement("""
            SELECT pages.path,pages.page,pages.body,documents.folder,pages.heading FROM pages
            JOIN documents ON documents.path=pages.path WHERE pages.rowid=? AND documents.error IS NULL
            """)
        defer { sqlite3_finalize(row) }
        var bestByFile: [String: Double] = [:], current: [String: Bool] = [:]
        var hits: [LibraryHit] = []
        for window in windows.sorted(by: {
            if $0.score != $1.score { return $0.score > $1.score }
            return (relevance[$0.id] ?? 0, $0.id) < (relevance[$1.id] ?? 0, $1.id)
        }) {
            try Task.checkCancellation()
            // Relative coverage keeps a weak query searchable while dropping incidental mentions on broad searches.
            // Preserve complete concept matches even when a paraphrase shares no words with the claim.
            if !window.complete && window.score < strongest * 0.48 { continue }
            sqlite3_reset(row)
            sqlite3_bind_int64(row, 1, window.id)
            guard sqlite3_step(row) == SQLITE_ROW else { throw failure() }
            let path = text(row, 0)
            if !window.complete, let best = bestByFile[path], window.score < best * 0.70 { continue }
            if current[path] == nil { current[path] = try isCurrentDocument(path) }
            guard current[path] == true else { continue }
            if bestByFile[path] == nil { bestByFile[path] = window.score }
            autoreleasepool {
                let body = text(row, 2)
                let tokens = SearchNormalisation.tokens(body)
                guard !tokens.isEmpty else { return }
                let centre = tokens[min(window.centre, tokens.count - 1)].range.location
                let source = body as NSString
                let start = max(0, min(centre - 400, source.length - 800))
                let range = source.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: min(800, source.length)))
                let heading = text(row, 4)
                hits.append(LibraryHit(path: path, folderID: text(row, 3), page: Int(sqlite3_column_int(row, 1)),
                                       excerpt: source.substring(with: range), score: -window.score,
                                       sectionTitle: heading.isEmpty ? nil : heading, indexedRow: window.id,
                                       excerptCentre: centre - range.location))
            }
        }
        return hits
    }

    // A queued passage can outlive an index refresh. Check both the file and indexed page before sending it.
    func stillIndexed(_ hit: LibraryHit) throws -> Bool {
        guard try isCurrentDocument(hit.path) else { return false }
        guard let id = hit.indexedRow else { return false }
        let row = try statement("SELECT body FROM pages WHERE rowid=? AND path=? AND page=?", [String(id), hit.path, String(hit.page)])
        defer { sqlite3_finalize(row) }
        return sqlite3_step(row) == SQLITE_ROW && text(row, 0).contains(hit.excerpt)
    }

    /// Candidate page numbers from this exact, current file; the reader re-reads its live PDF text.
    func assistantPages(path: String, terms: [String]) throws -> [Int]? {
        guard !terms.isEmpty, FileManager.default.fileExists(atPath: location.path) else { return nil }
        guard try isCurrentDocument(path) else { return nil }
        let expression = terms.prefix(24).map { "\"" + SearchNormalisation.indexText($0) + "\"" + ($0.count >= 4 ? "*" : "") }.joined(separator: " OR ")
        let row = try statement("SELECT page FROM pages WHERE pages MATCH ? AND path=? ORDER BY bm25(pages,0,0,4,1),CAST(page AS INTEGER) LIMIT 12", [expression, path])
        defer { sqlite3_finalize(row) }
        var result: [Int] = []
        var status = sqlite3_step(row)
        while status == SQLITE_ROW {
            try Task.checkCancellation()
            result.append(Int(sqlite3_column_int(row, 0))); status = sqlite3_step(row)
        }
        guard status == SQLITE_DONE else { throw failure() }
        return result.isEmpty ? nil : result
    }

    /// Re-read complete indexed passages only for explicit cloud questions.
    func answerContext(_ hits: [LibraryHit]) throws -> [LibraryHit] {
        try connect()
        return try hits.prefix(12).compactMap { hit in
            let row = try statement("SELECT body FROM pages WHERE path=? AND page=? AND path IN (SELECT path FROM documents WHERE error IS NULL)", [hit.path, String(hit.page)])
            defer { sqlite3_finalize(row) }
            guard sqlite3_step(row) == SQLITE_ROW else { return nil }
            return LibraryHit(path: hit.path, folderID: hit.folderID, page: hit.page, excerpt: String(text(row, 0).prefix(8000)), score: hit.score, sectionTitle: hit.sectionTitle)
        }
    }

    private func metadata(_ key: String) throws -> Int64 {
        let row = try statement("SELECT value FROM search_metadata WHERE key=?", [key]); defer { sqlite3_finalize(row) }
        return sqlite3_step(row) == SQLITE_ROW ? sqlite3_column_int64(row, 0) : 0
    }
    func snapshot() throws -> (summary: LibrarySummary, generation: Int64) {
        try connect()
        let generation = try metadata("generation")
        return (try summary(), generation)
    }
    private func ensureSearchText() throws {
        guard try metadata("format") != 1 else { return }
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("DELETE FROM search_pages")
            let paths = try statement("SELECT path FROM documents WHERE error IS NULL ORDER BY path")
            defer { sqlite3_finalize(paths) }
            while sqlite3_step(paths) == SQLITE_ROW { try Task.checkCancellation(); try prepareSearchText(text(paths, 0)) }
            try execute("INSERT OR REPLACE INTO search_metadata VALUES('format',1)")
            try execute("UPDATE search_metadata SET value=value+1 WHERE key='generation'")
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    private func prepareSearchText(_ path: String) throws {
        let pdf = URL(fileURLWithPath: path).pathExtension.lowercased() == "pdf"
        var repeated = Set<String>()
        if pdf {
            let rows = try statement("SELECT body FROM pages WHERE path=?", [path]); defer { sqlite3_finalize(rows) }
            var counts: [String: Int] = [:], pageCount = 0
            while sqlite3_step(rows) == SQLITE_ROW {
                try Task.checkCancellation(); pageCount += 1
                for key in SearchPageStructure.marginLines(text(rows, 0)) { counts[key, default: 0] += 1 }
            }
            repeated = Set(counts.filter { $0.value >= max(3, (pageCount + 1) / 2) }.map(\.key))
        }
        let rows = try statement("SELECT rowid,page,heading,body FROM pages WHERE path=? ORDER BY CAST(page AS INTEGER)", [path]); defer { sqlite3_finalize(rows) }
        var bibliography = false
        while sqlite3_step(rows) == SQLITE_ROW {
            try Task.checkCancellation()
            let raw = text(rows, 3), analysis = SearchPageStructure.analyse(raw, repeatedMargins: repeated, inBibliography: &bibliography)
            let heading = text(rows, 2)
            try execute("INSERT OR REPLACE INTO search_pages(rowid,path,page,heading,body,bibliography) VALUES(?,?,?,?,?,?)", [String(sqlite3_column_int64(rows, 0)), path, text(rows, 1), SearchNormalisation.indexText(heading), SearchNormalisation.indexText(analysis.body), SearchNormalisation.indexText(analysis.bibliography)])
        }
    }

    func prepareSearch(includeBibliography: Bool = SearchScope.includesBibliography) throws {
        try connect(); try ensureSearchText()
        let identityRow = try statement("SELECT id FROM search_identity"); defer { sqlite3_finalize(identityRow) }
        guard sqlite3_step(identityRow) == SQLITE_ROW else { throw failure() }
        let key = "rank-v2:\(text(identityRow, 0)):\(try metadata("generation")):\(includeBibliography)"
        let versionRow = try statement("PRAGMA data_version")
        let version = sqlite3_step(versionRow) == SQLITE_ROW ? sqlite3_column_int(versionRow, 0) : -1
        sqlite3_finalize(versionRow)
        if sparseRanker == nil || sparseVersion != version || sparseKey != key {
            let cache = location.deletingPathExtension().appendingPathExtension(includeBibliography ? "all-rank" : "body-rank")
            if let restored = try? SparseSearchRanker.load(from: cache, key: key) {
                sparseRanker = restored; sparseVersion = version; sparseKey = key; lastRankerPreparation = "disk"
            } else {
            let ranker = SparseSearchRanker()
            let rows = try statement("SELECT search_pages.rowid,heading,body || CASE WHEN ?='1' THEN ' ' || bibliography ELSE '' END FROM search_pages JOIN documents ON documents.path=search_pages.path WHERE documents.error IS NULL ORDER BY search_pages.path,CAST(page AS INTEGER)", [includeBibliography ? "1" : "0"])
            // Prepared normalised search text.
            defer { sqlite3_finalize(rows) }
            var status = sqlite3_step(rows)
            while status == SQLITE_ROW {
                try Task.checkCancellation()
                autoreleasepool { ranker.append(rowID: sqlite3_column_int64(rows, 0), heading: text(rows, 1), body: text(rows, 2)) }
                status = sqlite3_step(rows)
            }
            guard status == SQLITE_DONE else { throw failure() }
            try ranker.finish(); sparseRanker = ranker; sparseVersion = version; sparseKey = key; lastRankerPreparation = "rebuilt"
            try? ranker.save(to: cache, key: key)
            }
        } else { lastRankerPreparation = "memory" }
    }

    /// Native B0 over the complete current library; no FTS candidate truncation before ranking.
    func rankedPage(_ query: String, expansions: [String] = [], offset: Int = 0, limit: Int = 200, includeBibliography: Bool = SearchScope.includesBibliography, filter: LibrarySearchFilter = .init(), retainingBase: Bool = false, reuse base: LibrarySearchBase? = nil) async throws -> LibrarySearchPage {
        guard offset >= 0, limit > 0, offset <= Int.max - limit - 1 else { throw CocoaError(.coderInvalidValue) }
        try Task.checkCancellation()
        _ = try Self.queryTerms(query)
        if SearchLexicon.terms(query).isEmpty {
            let hits = try search(query, interpretQuestions: false, offset: offset, limit: limit + 1, includeBibliography: includeBibliography, filter: filter)
            return LibrarySearchPage(hits: Array(hits.prefix(limit)), hasMore: hits.count > limit)
        }
        try prepareSearch(includeBibliography: includeBibliography)
        let ranker = sparseRanker!
        let previous = base.flatMap { value in
            value.rankerID == ranker.id && value.query == query && value.filter == filter ? value : nil
        }
        let allowed: Set<Int64>?
        if let previous { allowed = previous.allowed }
        else { allowed = try matchingRows(query: query, includeBibliography: includeBibliography, filter: filter) }
        let scores = try previous?.scores ?? (retainingBase && allowed?.isEmpty != true ? ranker.baseScores(query, allowed: allowed) : nil)
        let ranked = try ranker.search(query, expansions: expansions, allowed: allowed,
                                       offset: offset, limit: limit + 1, baseScores: scores)
        let retained = retainingBase ? scores.map {
            LibrarySearchBase(rankerID: ranker.id, query: query, filter: filter, allowed: allowed, scores: $0)
        } : nil
        let sources = try hitSources(ranked.prefix(limit))
        let hits = try await Self.renderHits(sources, query: query, expansions: expansions,
                                            includeBibliography: includeBibliography, maxWorkers: excerptWorkers)
        try Task.checkCancellation()
        return LibrarySearchPage(hits: hits, hasMore: ranked.count > limit, base: retained)
    }

    private func matchingRows(query: String, includeBibliography: Bool, filter: LibrarySearchFilter) throws -> Set<Int64>? {
        let regex = try NSRegularExpression(pattern: "\"([^\"]+)\"")
        let source = query as NSString
        let phrases = regex.matches(in: query, range: NSRange(location: 0, length: source.length)).map { source.substring(with: $0.range(at: 1)) }
        let constraint: String?
        if filter.requireAllWords { constraint = try Self.expression(query) }
        else if phrases.isEmpty { constraint = nil }
        else { constraint = phrases.map { "\"" + SearchNormalisation.indexText($0) + "\"" }.joined(separator: " AND ") }
        return try matchingRows(expression: constraint, includeBibliography: includeBibliography, filter: filter)
    }

    private func matchingRows(expression: String?, includeBibliography: Bool, filter: LibrarySearchFilter) throws -> Set<Int64>? {
        let scope = filter.predicate
        guard !scope.sql.isEmpty || expression != nil else { return nil }
        var sql = "SELECT rowid FROM search_pages WHERE 1=1"
        if !scope.sql.isEmpty {
            sql += " AND path IN (SELECT path FROM documents WHERE error IS NULL" + scope.sql + ")"
        }
        var values = scope.values
        if let expression {
            let columns = includeBibliography ? "{heading body bibliography}" : "{heading body}"
            sql += " AND search_pages MATCH ?"
            values.append(columns + " : (" + expression + ")")
        }
        let rows = try statement(sql, values)
        defer { sqlite3_finalize(rows) }
        var allowed = Set<Int64>()
        var status = sqlite3_step(rows)
        while status == SQLITE_ROW {
            try Task.checkCancellation()
            allowed.insert(sqlite3_column_int64(rows, 0))
            status = sqlite3_step(rows)
        }
        guard status == SQLITE_DONE else { throw failure() }
        return allowed
    }

    private struct HitSource: Sendable {
        let path: String
        let folder: String
        let page: Int
        let heading: String
        let body: String
        let score: Double
    }

    private func hitSources(_ ranked: ArraySlice<SparseSearchRanker.Match>) throws -> [HitSource] {
        var sources: [HitSource] = [], seen = Set<String>(), seenRawBodies = Set<String>()
        let rows = try statement("SELECT pages.path,page,body,folder,heading FROM pages JOIN documents ON documents.path=pages.path WHERE pages.rowid=? AND documents.error IS NULL")
        defer { sqlite3_finalize(rows) }
        for match in ranked {
            try Task.checkCancellation()
            sqlite3_reset(rows); sqlite3_clear_bindings(rows); sqlite3_bind_int64(rows, 1, match.rowID)
            guard sqlite3_step(rows) == SQLITE_ROW else { continue }
            let body = text(rows, 2), path = text(rows, 0)
            guard seenRawBodies.insert(body).inserted,
                  seen.insert(body.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")).inserted else { continue }
            sources.append(HitSource(path: path, folder: text(rows, 3), page: Int(sqlite3_column_int(rows, 1)),
                                     heading: text(rows, 4), body: body, score: -match.score))
        }
        return sources
    }

    private static func renderHits(_ sources: [HitSource], query: String, expansions: [String],
                                   includeBibliography: Bool, maxWorkers: Int) async throws -> [LibraryHit] {
        let matchQuery = ([query] + expansions).joined(separator: " ")
        let stems = Set(SearchLexicon.terms(matchQuery))
        @Sendable func render(_ source: HitSource) throws -> LibraryHit {
            try Task.checkCancellation()
            return autoreleasepool {
                let matched = SearchLexicon.matchedQuery(source.body, query: matchQuery, stems: stems)
                let highlight = matched.isEmpty ? query : matched
                var startsInBibliography = false
                let body = includeBibliography ? source.body : SearchPageStructure.analyse(source.body, inBibliography: &startsInBibliography).body
                return LibraryHit(path: source.path, folderID: source.folder, page: source.page,
                                  excerpt: SearchText.context(body, query: highlight).excerpt, score: source.score,
                                  sectionTitle: URL(fileURLWithPath: source.path).pathExtension.lowercased() == "pdf" ? nil : source.heading,
                                  matchQuery: highlight)
            }
        }
        guard !sources.isEmpty else { return [] }
        let workers = min(maxWorkers, max(1, sources.count / 12))
        guard workers > 1 else { return try await DocumentWorkerPool.shared.run { try sources.map(render) } }
        let batch = (sources.count + workers - 1) / workers
        return try await withThrowingTaskGroup(of: (Int, [LibraryHit]).self) { group in
            for start in stride(from: 0, to: sources.count, by: batch) {
                let pages = sources[start..<min(start + batch, sources.count)]
                group.addTask { (start, try await DocumentWorkerPool.shared.run { try pages.map(render) }) }
            }
            var results: [(Int, [LibraryHit])] = []
            for try await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }
    }

    private func hasSearchMatch(_ query: String, includeBibliography: Bool, filter: LibrarySearchFilter) throws -> Bool {
        try Task.checkCancellation()
        let literal = try Self.expression(query)
        let expression = (filter.requireAllWords ? nil : SearchQuestion(query))?.expression ?? literal
        let scope = filter.predicate
        let row = try statement("SELECT 1 " + Self.searchMatchSQL + scope.sql + " LIMIT 1",
                                [Self.searchMatchExpression(expression, includeBibliography: includeBibliography)] + scope.values)
        defer { sqlite3_finalize(row) }
        switch sqlite3_step(row) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw failure()
        }
    }

    private static let searchMatchSQL = """
        FROM search_pages JOIN pages ON pages.rowid=search_pages.rowid JOIN documents ON documents.path=pages.path
        WHERE search_pages MATCH ? AND documents.error IS NULL
        """

    private static func searchMatchExpression(_ expression: String, includeBibliography: Bool) -> String {
        let columns = includeBibliography ? "{heading body bibliography}" : "{heading body}"
        return columns + " : (" + expression + ")"
    }

    func search(_ query: String, interpretQuestions: Bool = true, offset: Int = 0, limit: Int = 200, includeBibliography: Bool = SearchScope.includesBibliography, filter: LibrarySearchFilter = .init()) throws -> [LibraryHit] {
        // Release temporary Foundation text objects between successive searches.
        return try autoreleasepool {
            try connect(); try ensureSearchText()
            let literal = try Self.expression(query)
            let question = interpretQuestions && !filter.requireAllWords ? SearchQuestion(query) : nil
            let expression = question?.expression ?? literal
            let scope = filter.predicate
            let match = Self.searchMatchExpression(expression, includeBibliography: includeBibliography)
            let bindings = [match] + scope.values
            let row = try statement("""
                SELECT pages.path,pages.page,pages.body,bm25(search_pages,0,0,4,1,0.15),documents.folder,pages.heading
                \(Self.searchMatchSQL)\(scope.sql)
                ORDER BY bm25(search_pages,0,0,4,1,0.15),pages.path,CAST(pages.page AS INTEGER) LIMIT ? OFFSET ?
                """, bindings + [String(limit), String(offset)])
            defer { sqlite3_finalize(row) }
            var results: [LibraryHit] = []
            var status = sqlite3_step(row)
            while status == SQLITE_ROW {
                try Task.checkCancellation()
                let body = text(row, 2)
                let matchedQuery = question?.matchedQuery(in: body)
                let context = SearchText.context(body, query: matchedQuery ?? query)
                results.append(LibraryHit(path: text(row, 0), folderID: text(row, 4), page: Int(sqlite3_column_int(row, 1)), excerpt: context.excerpt, score: sqlite3_column_double(row, 3) * (1 + 0.25 * context.proximity), sectionTitle: URL(fileURLWithPath: text(row, 0)).pathExtension.lowercased() == "pdf" ? nil : text(row, 5), matchQuery: matchedQuery))
                status = sqlite3_step(row)
            }
            guard status == SQLITE_DONE else { throw failure() }
            return results.sorted { $0.score == $1.score ? $0.id < $1.id : $0.score < $1.score }
        }
    }
}
