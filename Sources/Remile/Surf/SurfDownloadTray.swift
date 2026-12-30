import Foundation
import Combine

@MainActor
final class SurfDownloadTray: ObservableObject {
    static let shared = SurfDownloadTray()
    static let aaltoCheckingMessage = "Checking through Aalto."

    enum Status: Equatable, Sendable {
        case queued, checking, ready(URL, version: String, isPreprint: Bool), browser(ReferencePDFResolver.BrowserPDF), library, retry
    }

    struct Item: Identifiable, Sendable {
        let id: UUID
        let paper: ReferenceRecord
        var status: Status
        var issue: String?
    }

    private struct StoredItem: Codable {
        let id: UUID
        let paper: ReferenceRecord
        let saved: URL?
    }

    @Published private(set) var items: [Item]
    @Published private(set) var checking = false
    @Published private(set) var saving = false
    @Published private(set) var importing = false
    @Published private(set) var importSummary: String?
    @Published private(set) var downloadSummary: String?
    @Published private(set) var collectingFolder: URL?
    @Published private(set) var preparingCollection = false
    private var browserDownloadTask: Task<Void, Never>?
    private var browserDownloadSession: UUID?
    private var activeChecks: [UUID: UUID] = [:]
    private var publicCheckTasks: [UUID: Task<ReferencePDFResolver.Found, Error>] = [:]

    @Published private(set) var openedInBrowser: Set<UUID> = []

    private let defaults: UserDefaults
    private let resolvePDF: @Sendable (ReferenceRecord) async throws -> ReferencePDFResolver.Found
    private let storageKey = "surf.downloadTray"
    private let cache = FileManager.default.temporaryDirectory
        .appendingPathComponent("remile-surf-tray-" + UUID().uuidString, isDirectory: true)

    init(defaults: UserDefaults = .standard,
         resolvePDF: @escaping @Sendable (ReferenceRecord) async throws -> ReferencePDFResolver.Found = {
             try await SurfDownloadTray.resolve($0)
         }) {
        self.defaults = defaults
        self.resolvePDF = resolvePDF
        let stored = defaults.data(forKey: storageKey).flatMap {
            try? JSONDecoder().decode([StoredItem].self, from: $0)
        } ?? []
        items = stored.compactMap { item in
            if let saved = item.saved, FileManager.default.fileExists(atPath: saved.path) { return nil }
            return Item(id: item.id, paper: item.paper, status: .queued)
        }
        if items.count != stored.count { persist() }
    }

    func item(for paper: ReferenceRecord) -> Item? {
        let key = Self.identity(paper)
        return items.first { Self.identity($0.paper) == key }
    }

    @discardableResult
    func add(_ paper: ReferenceRecord) -> UUID {
        if let item = item(for: paper) { return item.id }
        let item = Item(id: UUID(), paper: paper, status: .queued)
        downloadSummary = nil
        items.append(item)
        persist()
        return item.id
    }

    func add(_ papers: [ReferenceRecord]) -> Set<UUID> {
        var existing = Dictionary(items.map { (Self.identity($0.paper), $0) }, uniquingKeysWith: { first, _ in first })
        var added: [Item] = []
        var selection = Set<UUID>()
        for paper in papers {
            let key = Self.identity(paper)
            let item: Item
            if let current = existing[key] {
                item = current
            } else {
                item = Item(id: UUID(), paper: paper, status: .queued)
                existing[key] = item
                added.append(item)
            }
            selection.insert(item.id)
        }
        if !added.isEmpty {
            downloadSummary = nil
            items.append(contentsOf: added)
            persist()
        }
        return selection
    }

    func remove(_ id: UUID) {
        guard !saving, let item = items.first(where: { $0.id == id }) else { return }
        cancelPublicCheck(id)
        if case .ready(let file, _, _) = item.status { try? FileManager.default.removeItem(at: file) }
        items.removeAll { $0.id == id }
        openedInBrowser.remove(id)
        persist()
    }

    static func resolve(_ paper: ReferenceRecord) async throws -> ReferencePDFResolver.Found {
        if let local = try await SurfLocalPDF.shared.find(paper) { return local }
        return try await resolvePublic(paper)
    }

    static func resolvePublic(_ paper: ReferenceRecord, contactEmail: String? = nil,
                              openAlexKey: @Sendable () -> String? = { SurfOpenAlexKey.load() }) async throws -> ReferencePDFResolver.Found {
        try await ReferencePDFResolver.resolve(paper, preferOpenAccessIndex: true, preserveTransientFailure: true,
            fallbackLocations: { doi, deadline in
                try await ReferencePDFResolver.additionalOpenLocations(doi, deadline: deadline, contactEmail: contactEmail)
            }, useArchiveFallback: true, openAlexKey: openAlexKey)
    }

    func checkQueued() {
        guard !checking else { return }
        let queued = items.filter { $0.status == .queued }
        guard !queued.isEmpty else { return }
        checking = true
        Task {
            await withTaskGroup(of: Void.self) { workers in
                var remaining = queued.makeIterator()
                for _ in 0..<min(queued.count, DocumentWorkerPool.limit) {
                    if let item = remaining.next() { workers.addTask { await self.checkPDF(item) } }
                }
                for await _ in workers {
                    if let item = remaining.next() { workers.addTask { await self.checkPDF(item) } }
                }
            }
            checking = false
            if !NetworkAccess.offline { checkQueued() }
        }
    }

    private func checkPDF(_ item: Item) async {
        guard items.contains(where: { $0.id == item.id && $0.status == .queued }) else { return }
        let token = UUID()
        activeChecks[item.id] = token
        let task = Task { try await resolvePDF(item.paper) }
        publicCheckTasks[item.id] = task
        defer {
            if activeChecks[item.id] == token {
                activeChecks[item.id] = nil
                publicCheckTasks[item.id] = nil
            }
        }
        update(item.id, .checking)
        do {
            let found = try await task.value
            guard activeChecks[item.id] == token else { return }
            do { try await prepare(found, for: item.id, checkToken: token) }
            catch { if activeChecks[item.id] == token { update(item.id, .retry, issue: error.localizedDescription) } }
        } catch {
            if activeChecks[item.id] == token {
                update(item.id, NetworkAccess.offline ? .queued : Self.status(for: error))
            }
        }
    }

    func isCheckingPublicPDF(_ id: UUID) -> Bool { activeChecks[id] != nil }

    private func cancelPublicCheck(_ id: UUID) {
        activeChecks[id] = nil
        publicCheckTasks.removeValue(forKey: id)?.cancel()
    }

    func useLibraryWhileChecking(_ id: UUID) {
        guard activeChecks[id] != nil, items.contains(where: { $0.id == id && $0.status == .checking }) else { return }
        cancelPublicCheck(id)
        update(id, .library)
    }

    func prepareAaltoBatch(_ ids: Set<UUID>) -> [Item] {
        guard !saving, !importing, collectingFolder == nil, !preparingCollection else { return [] }
        let candidates = items.filter { item in
            guard ids.contains(item.id), SurfChromeSession.aaltoURL(for: item.paper) != nil else { return false }
            if item.status == .checking { return activeChecks[item.id] != nil }
            return item.acceptsPDF
        }
        for item in candidates {
            if item.status == .checking || item.status == .queued {
                cancelPublicCheck(item.id)
                update(item.id, .retry, issue: Self.aaltoCheckingMessage)
            } else if item.status == .retry, item.issue == "PDF check stopped. Try again." {
                update(item.id, .retry, issue: Self.aaltoCheckingMessage)
            }
        }
        return candidates
    }

    func stopAaltoBatch(_ ids: Set<UUID>) {
        for item in items where ids.contains(item.id) && item.status == .retry
            && item.issue == Self.aaltoCheckingMessage {
            update(item.id, .retry, issue: "PDF check stopped. Try again.")
        }
    }

    func recordAaltoFailure(_ id: UUID, error: Error) {
        guard let item = items.first(where: { $0.id == id }), item.acceptsPDF else { return }
        if case .browser = item.status {
            update(id, item.status, issue: error.localizedDescription)
        } else {
            update(id, .retry, issue: error.localizedDescription)
        }
    }

    static func status(for error: Error) -> Status {
        if let browser = error as? ReferencePDFResolver.BrowserPDF { return .browser(browser) }
        return ReferencePDFResolver.isTransient(error) ? .retry : .library
    }

    func recordMissingPDF(_ id: UUID, error: Error) {
        guard items.contains(where: { $0.id == id && $0.status == .queued }) else { return }
        update(id, Self.status(for: error))
    }

    func retry(_ ids: Set<UUID>) {
        guard !NetworkAccess.offline else { return }
        for item in items where ids.contains(item.id) {
            switch item.status {
            case .retry, .library, .browser: update(item.id, .queued)
            default: break
            }
        }
        checkQueued()
    }

    func acceptPreview(_ preview: ReferencePDFResolver.Found, for id: UUID) {
        guard let item = items.first(where: { $0.id == id }),
              item.acceptsPDF else { return }
        update(id, .checking)
        Task {
            do { try await prepare(preview, for: id) }
            catch { update(id, .retry, issue: error.localizedDescription) }
        }
    }

    func receiveBrowserPDF(_ found: ReferencePDFResolver.Found, for id: UUID) async throws {
        guard let item = items.first(where: { $0.id == id }), item.acceptsPDF else {
            throw ReferenceFailure("This paper is no longer waiting for a PDF.")
        }
        update(id, .checking)
        do {
            try await prepare(found, for: id)
            guard items.contains(where: { $0.id == id && $0.isReady }) else {
                throw ReferenceFailure("This paper is no longer in the tray.")
            }
        } catch {
            update(id, item.status, issue: item.issue)
            throw error
        }
    }

    func importPDF(_ url: URL, for item: Item) {
        guard let current = items.first(where: { $0.id == item.id }),
              current.acceptsPDF || (current.status == .checking && activeChecks[item.id] != nil) else { return }
        let fallback: Status = current.status == .checking ? .retry : current.status
        if activeChecks[item.id] != nil { objectWillChange.send() }
        cancelPublicCheck(item.id)
        update(item.id, .checking)
        Task {
            do {
                let found = try await DocumentWorkerPool.shared.run { try SurfFolder.preview(localPDF: url, for: item.paper) }
                try await prepare(found, for: item.id)
            } catch {
                update(item.id, fallback, issue: error.localizedDescription)
            }
        }
    }

    func openBrowserLinks(_ links: [(id: UUID, url: URL)], using open: (URL) async -> Bool) async {
        var itemsByURL: [URL: [UUID]] = [:]
        for (id, url) in links where ReferencePaperLookup.publicURL(url) {
            itemsByURL[url, default: []].append(id)
        }
        for (_, url) in links {
            guard !Task.isCancelled, !NetworkAccess.offline else { return }
            guard let ids = itemsByURL.removeValue(forKey: url) else { continue }
            let active = ids.filter { id in items.contains { $0.id == id && $0.acceptsPDF } }
            guard !active.isEmpty, await open(url) else { continue }
            openedInBrowser.formUnion(active.filter { id in items.contains { $0.id == id && $0.acceptsPDF } })
        }
    }

    func importPDFs(_ urls: [URL], matching ids: Set<UUID>) {
        guard !importing, !saving, !urls.isEmpty else { return }
        let targets = items.filter { ids.contains($0.id) && $0.acceptsPDF }
        guard !targets.isEmpty else { return }
        importing = true
        importSummary = nil
        let papers = targets.map(\.paper)
        Task {
            var imported = 0
            for url in urls {
                let match = try? await DocumentWorkerPool.shared.run { () -> (Int, Data)? in
                    guard let data = try? ReferencePDFResolver.loadLocalPDF(url),
                          let index = try? ReferencePDFResolver.matchingLocalPDF(data, among: papers) else { return nil }
                    return (index, data)
                }
                guard let (index, data) = match,
                      let item = items.first(where: { $0.id == targets[index].id }) else { continue }
                if await stageImportedPDF(.init(data: data, source: url, version: "Local PDF"), for: item) {
                    imported += 1
                }
            }
            if imported == 0 { importSummary = "Couldn’t import the PDFs. Check the files or use Import PDF… on a paper for details." }
            else if imported < urls.count { importSummary = "Imported \(imported) of \(urls.count) PDFs." }
            else { importSummary = imported == 1 ? "Imported 1 PDF." : "Imported \(imported) PDFs." }
            importing = false
        }
    }

    func startCollectingBrowserPDFs(in folder: URL, matching ids: Set<UUID>) {
        guard browserDownloadSession == nil,
              items.contains(where: { ids.contains($0.id) && !$0.isReady }) else { return }
        let session = UUID()
        browserDownloadSession = session
        preparingCollection = true
        importSummary = nil
        browserDownloadTask = Task { await watchBrowserDownloads(folder, ids: ids, session: session) }
    }

    func stopCollectingBrowserPDFs() {
        browserDownloadSession = nil
        collectingFolder = nil
        preparingCollection = false
        browserDownloadTask?.cancel()
        browserDownloadTask = nil
    }

    private func watchBrowserDownloads(_ folder: URL, ids: Set<UUID>, session: UUID) async {
        defer { if browserDownloadSession == session { stopCollectingBrowserPDFs() } }
        let accessible = folder.startAccessingSecurityScopedResource()
        defer { if accessible { folder.stopAccessingSecurityScopedResource() } }
        var seen: Set<URL>
        do {
            seen = try await Task.detached(priority: .utility) {
                Set(try SurfBrowserDownloads.pdfs(in: folder))
            }.value
        } catch {
            if browserDownloadSession == session { importSummary = "Could not read the download folder." }
            return
        }
        var count = 0
        do {
            try Task.checkCancellation()
            let changes = try DirectoryChanges(folder)
            defer { changes.cancel() }
            collectingFolder = folder
            preparingCollection = false
            for await _ in changes.events {
                // A browser can finish writing after creating the final filename.
                for _ in 0..<20 {
                    try Task.checkCancellation()
                    let targets = items.filter { ids.contains($0.id) && !$0.isReady }
                    guard !targets.isEmpty else { return }
                    let files = try await Task.detached(priority: .utility) {
                        try SurfBrowserDownloads.pdfs(in: folder)
                    }.value
                    let papers = targets.map(\.paper)
                    var waiting = false
                    for url in files where !seen.contains(url) {
                        try Task.checkCancellation()
                        let result = try await DocumentWorkerPool.shared.run { () -> (complete: Bool, pdf: ReferencePDFResolver.Found?, match: Int?) in
                            guard let data = try? SurfBrowserDownloads.completedPDF(at: url) else { return (false, nil, nil) }
                            guard let index = try? ReferencePDFResolver.matchingLocalPDF(data, among: papers) else {
                                return (true, nil, nil)
                            }
                            return (true, .init(data: data, source: url, version: "Local PDF"), index)
                        }
                        try Task.checkCancellation()
                        guard result.complete else { waiting = true; continue }
                        if let found = result.pdf, let index = result.match,
                           let item = items.first(where: { $0.id == targets[index].id }) {
                            if item.status == .checking { waiting = true; continue }
                            if await stageImportedPDF(found, for: item) {
                                count += 1
                                if browserDownloadSession == session {
                                    importSummary = count == 1 ? "Collected 1 PDF." : "Collected \(count) PDFs."
                                }
                            }
                        }
                        seen.insert(url)
                    }
                    guard items.contains(where: { ids.contains($0.id) && !$0.isReady }) else { return }
                    if !waiting { break }
                    try await Task.sleep(for: .seconds(1))
                }
            }
        } catch {
            if browserDownloadSession == session { importSummary = "Could not read the download folder." }
        }
    }

    private func stageImportedPDF(_ found: ReferencePDFResolver.Found, for item: Item) async -> Bool {
        guard !Task.isCancelled, item.acceptsPDF else { return false }
        update(item.id, .checking)
        do {
            try await prepare(found, for: item.id)
            return items.contains { $0.id == item.id && $0.isReady }
        } catch {
            update(item.id, item.status, issue: Task.isCancelled ? item.issue : error.localizedDescription)
            return false
        }
    }

    func download(_ ids: Set<UUID>, to folder: URL) {
        guard !saving else { return }
        let ready = items.filter { ids.contains($0.id) && $0.isReady }
        guard !ready.isEmpty else { return }
        saving = true
        downloadSummary = nil
        Task {
            defer { saving = false }
            var savedCount = 0
            for item in ready {
                guard case .ready(let file, _, _) = item.status else { continue }
                do {
                    _ = try await Task.detached {
                        try SurfFolder.save(stagedPDF: file, title: item.paper.displayTitle, in: folder)
                    }.value
                    items.removeAll { $0.id == item.id }
                    openedInBrowser.remove(item.id)
                    try? FileManager.default.removeItem(at: file)
                    persist()
                    savedCount += 1
                } catch {
                    update(item.id, item.status, issue: error.localizedDescription)
                }
            }
            if savedCount > 0 {
                downloadSummary = savedCount == 1 ? "Saved 1 PDF." : "Saved \(savedCount) PDFs."
            }
        }
    }

    private func prepare(_ found: ReferencePDFResolver.Found, for id: UUID, checkToken: UUID? = nil) async throws {
        let directory = cache
        let file = directory.appendingPathComponent(id.uuidString + "-" + UUID().uuidString + ".pdf")
        try await Task.detached {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try found.data.write(to: file, options: .atomic)
        }.value
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: file)
            throw CancellationError()
        }
        if let checkToken, activeChecks[id] != checkToken {
            try? FileManager.default.removeItem(at: file)
            return
        }
        if items.contains(where: { $0.id == id }) {
            let source = found.source.host() ?? ""
            let evidence: String
            switch found.origin {
            case .reference: evidence = "Already in Reference"
            case .search: evidence = "Indexed in Search"
            case .download:
                evidence = [found.version, source].filter { !$0.isEmpty }.joined(separator: " · ")
            }
            update(id, .ready(file, version: evidence.isEmpty ? "Verified PDF" : evidence,
                              isPreprint: found.isPreprint))
        } else {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func update(_ id: UUID, _ status: Status, issue: String? = nil) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[index]
        guard item.status != status || item.issue != issue else { return }
        if case .ready = status { openedInBrowser.remove(id) }
        item.status = status
        item.issue = issue
        items[index] = item
    }

    private func persist() {
        let stored = items.map { StoredItem(id: $0.id, paper: $0.paper, saved: nil) }
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: storageKey) }
    }

    private static func identity(_ paper: ReferenceRecord) -> String {
        let doi = ReferenceDuplicates.normaliseDOI(paper.fields["doi"] ?? "")
        if !doi.isEmpty { return "doi:" + doi }
        if let isbn = ReferenceBookLookup.isbn(paper.fields["isbn"] ?? "") { return "isbn:" + isbn }
        if let source = paper.fields["url"], !source.isEmpty { return "url:" + source }
        return [paper.type, paper.title, paper.contributors, paper.year]
            .joined(separator: "\n").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}

extension SurfDownloadTray.Item {
    var acceptsPDF: Bool {
        switch status {
        case .browser, .library, .retry, .queued: true
        default: false
        }
    }
    var isBrowserPDF: Bool { if case .browser = status { return true }; return false }
    var isReady: Bool { if case .ready = status { return true }; return false }
    var isPreprint: Bool { if case .ready(_, _, let preprint) = status { return preprint }; return false }
}
