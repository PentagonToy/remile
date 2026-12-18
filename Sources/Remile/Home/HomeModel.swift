import AppKit
import Combine
import PDFKit
import UniformTypeIdentifiers

@MainActor
final class HomeModel: ObservableObject {
    let reader = ReadingSession(autosavesText: true)
    let libraryReader = ReadingSession(allowsWindowTabs: false)
    let libraryCanvas = PDFCanvasReuse<PDFSelectionView>()
    enum Focus { case workspace, editor, libraryDocument }
    @Published private(set) var focus: Focus = .workspace
    @Published private(set) var openingLibraryDocument = false
    private(set) var libraryDocumentOrigin = Page.reference
    // Keep only the address of a document displaced from the shared reader.
    private var libraryDocuments: [Page: URL] = [:]
    private var libraryOpenTask: Task<Void, Never>?
    var closesWithDocument = false
    var windowOpeningDocument: URL?
    private(set) var openingDocument: URL?

    var hasEditor: Bool { texProject != nil || reader.url != nil || writer != nil }
    var canOpenExternalInPlace: Bool {
        page == .home && !hasEditor && libraryReader.url == nil && !opening && !openingLibraryDocument
            && !overleaf.browsing && !overleaf.presented && !pdfSearchEditing.hasPendingEdits && error == nil
            && !processing && !guidePresented && !settingsPresented && !askPresented
            && !convertPresented && !compressPresented && !combinePresented
    }
    var showsEditor: Bool { !overleaf.browsing && focus == .editor && hasEditor }
    var overleafProject: TeXProject? {
        guard let project = texProject, overleaf.connection(for: project.root) != nil else { return nil }
        return project
    }
    var showsLibraryDocument: Bool { !overleaf.browsing && focus == .libraryDocument && libraryReader.url != nil }
    var foregroundReader: ReadingSession { showsLibraryDocument ? libraryReader : reader }

    func activateWorkspace(_ destination: Page) {
        guard !(showsLibraryDocument && libraryDocumentOrigin == destination),
              let url = libraryDocuments[destination] else {
            showWorkspace(destination)
            return
        }
        openLibraryDocument(url, from: destination, returning: true)
    }

    func showWorkspace(_ destination: Page) {
        guard pdfSearchEditing.confirmLeaving() else { return }
        cancelLibraryOpen()
        if showsLibraryDocument && libraryDocumentOrigin == destination {
            libraryDocuments[destination] = nil
        }
        leaveDocumentFocus()
        page = destination
        focus = .workspace
        overleaf.browsing = false
    }

    func showOverleaf() {
        cancelLibraryOpen()
        guard !overleaf.browsing else { return }
        if overleafProject != nil {
            if !showsEditor { resumeEditor() }
        } else { showOverleafLibrary() }
    }

    private func showOverleafLibrary() {
        guard !overleaf.browsing, pdfSearchEditing.confirmLeaving() else { return }
        cancelLibraryOpen()
        leaveDocumentFocus()
        overleaf.openLibrary()
    }

    private func leaveDocumentFocus() {
        if (showsEditor || showsLibraryDocument), RemileWindows.shared.active === self {
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }

    func resumeEditor() {
        guard hasEditor, pdfSearchEditing.confirmLeaving() else { return }
        cancelLibraryOpen()
        if showsLibraryDocument { leaveDocumentFocus() }
        overleaf.browsing = false
        focus = .editor
    }

    func resumeLibraryDocument() {
        guard libraryReader.url != nil, pdfSearchEditing.confirmLeaving() else { return }
        cancelLibraryOpen()
        showLibraryDocument(from: libraryDocumentOrigin)
    }

    private func showLibraryDocument(from origin: Page) {
        if showsEditor { leaveDocumentFocus() }
        libraryDocumentOrigin = origin
        libraryDocuments[origin] = libraryReader.url
        page = origin
        focus = .libraryDocument
        overleaf.browsing = false
    }

    func openReferencePDF(_ url: URL, page: Int) {
        openLibraryDocument(url, from: .reference, hit: LibraryHit(path: url.path, folderID: "reference", page: page + 1, excerpt: "", score: 0))
    }

    func openLibraryDocument(_ url: URL, from origin: Page, hit: LibraryHit? = nil) {
        openLibraryDocument(url, from: origin, hit: hit, returning: false)
    }

    private func openLibraryDocument(_ url: URL, from origin: Page, hit: LibraryHit? = nil, returning: Bool) {
        guard pdfSearchEditing.confirmLeaving() else { return }
        cancelLibraryOpen()
        if returning, libraryReader.url?.standardizedFileURL == url.standardizedFileURL {
            showLibraryDocument(from: origin)
            return
        }
        if reader.url?.standardizedFileURL == url.standardizedFileURL {
            resumeEditor()
            if let hit { ReaderNavigation.shared.reveal(hit, query: "") }
            return
        }
        openingLibraryDocument = true
        error = nil
        libraryOpenTask = Task {
            defer { if !Task.isCancelled { openingLibraryDocument = false; libraryOpenTask = nil } }
            do {
                if url.standardizedFileURL != libraryReader.url?.standardizedFileURL {
                    let data = try await Task.detached(priority: .userInitiated) { try StoragePaths.readDocument(url) }.value
                    try Task.checkCancellation()
                    try libraryReader.open(url, data: data, recordRecent: false)
                }
                guard libraryReader.url?.standardizedFileURL == url.standardizedFileURL else { return }
                libraryDocuments[origin] = url
                libraryDocumentOrigin = origin
                if returning || (!overleaf.browsing && page == origin && focus == .workspace) {
                    showLibraryDocument(from: origin)
                }
                if let hit { ReaderNavigation.shared.reveal(hit, query: "") }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                if returning {
                    libraryDocuments[origin] = nil
                    showWorkspace(origin)
                }
                self.error = error.localizedDescription
            }
        }
    }

    private func cancelLibraryOpen() {
        guard let libraryOpenTask else { return }
        libraryOpenTask.cancel()
        self.libraryOpenTask = nil
        openingLibraryDocument = false
    }

    func closeLibraryDocument() {
        let wasVisible = showsLibraryDocument
        let url = libraryReader.url
        guard libraryReader.close() else { return }
        cancelLibraryOpen()
        libraryDocuments = libraryDocuments.filter { $0.value != url }
        if wasVisible { showWorkspace(libraryDocumentOrigin) }
    }
    let pdfCanvas = PDFCanvasReuse<PDFSelectionView>()
    let latexCanvas = PDFCanvasReuse<TeXPreviewPDFView>()
    let overleaf: OverleafLibrary
    @Published var texProject: TeXProject?
    private(set) lazy var assistant = DocumentAssistant(historyKey: "search")
    enum Page { case home, search, reference, extensions }
    @Published var writer: WriterModel?
    let references = ReferenceModel()
    @Published var opening = false
    let pdfSearchEditing = SearchPDFModel()
    @Published var page: Page = .home
    @Published var resultOrder = SearchResultOrder.relevance
    @Published var summary = LibrarySummary()
    @Published var query = ""
    @Published var showsCompactSearchPreview = false
    @Published var results: [LibraryHit] = [] {
        didSet { cachedResultIDs = nil; invalidateResultPresentation() }
    }
    @Published var selectedHit: LibraryHit?
    @Published private(set) var resultRevealID = UUID()
    @Published private(set) var searchFilter = LibrarySearchFilter()
    @Published var expandedDocuments = Set<String>()
    private var groupedResults: [SearchResultGroup]?
    private var rankedResults: [RankedSearchHit]?
    private var visibleResults: (order: SearchResultOrder, hits: [LibraryHit])?
    private var cachedResultIDs: [String]?
    private func invalidateResultPresentation() {
        groupedResults = nil
        rankedResults = nil
        visibleResults = nil
    }
    var resultIDs: [String] {
        if let cachedResultIDs { return cachedResultIDs }
        let ids = results.map(\.id)
        cachedResultIDs = ids
        return ids
    }
    var resultGroups: [SearchResultGroup] {
        if let groupedResults { return groupedResults }
        let value = SearchResultGroup.make(ranked: rankedHits)
        groupedResults = value
        return value
    }
    var rankedHits: [RankedSearchHit] {
        if let rankedResults { return rankedResults }
        let value = RankedSearchHit.make(results, offset: searchOffset); rankedResults = value; return value
    }
    var visibleHits: [LibraryHit] {
        if let visibleResults, visibleResults.order == resultOrder { return visibleResults.hits }
        let hits = resultOrder == .rank ? rankedHits.map(\.hit) : resultGroups.flatMap(\.hits)
        visibleResults = (resultOrder, hits)
        return hits
    }
    @Published var libraryPresented = false
    @Published var guidePresented = false
    @Published var settingsPresented = false
    @Published var askPresented = false
    @Published private(set) var searchOffset = 0
    @Published private(set) var searchHasMore = false
    @Published var boosting = false
    @Published var boostApplied = false
    private let searchBoost = SearchBoost()
    @Published var exploring = false
    @Published var exploredQueries: [String] = []
    @Published var spellingSuggestions: [String] = []
    @Published var libraryRevision = UUID()
    @Published var searching = false
    @Published private(set) var searchStartedAt = Date()
    @Published private(set) var searchDuration: TimeInterval?
    @Published var queryError: String?
    @Published var indexing = false
    @Published var processing = false
    @Published var progress: LibraryProgress?
    @Published var message: String?
    @Published var error: String?
    @Published var recent: [URL] = []
    @Published var conversion = ConversionModel()
    @Published var compression = CompressionModel()
    @Published var convertPresented = false
    @Published var compressPresented = false
    @Published var combinePresented = false
    @Published var combination = CombinationModel()
    let index: LibraryIndex
    private var indexTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var searchGeneration = UUID()
    private struct SearchStamp: Equatable {
        let query: String
        let revision: UUID
        let provider: String
        let boosting: Bool
        let offline: Bool
        let bibliography: Bool
        let corrections: Bool
        let filter: LibrarySearchFilter
    }
    private var previousSearch: SearchStamp?
    private var currentSearch: SearchStamp {
        SearchStamp(query: query.trimmingCharacters(in: .whitespacesAndNewlines), revision: libraryRevision,
                    provider: UserDefaults.standard.string(forKey: "assistant.provider") ?? "Apple Intelligence",
                    boosting: SearchBoostPolicy.enabled(), offline: NetworkAccess.offline,
                    bibliography: SearchScope.includesBibliography, corrections: UserDefaults.standard.object(forKey: SearchQuestion.spellingPreference) as? Bool ?? true,
                    filter: searchFilter)
    }

    var hasSubmittedSearch: Bool { previousSearch == currentSearch && searchDuration != nil }

    @discardableResult
    func applySearchFilter(_ filter: LibrarySearchFilter) -> Bool {
        var filter = filter
        filter.fileName = filter.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if filter == searchFilter { return true }
        guard pdfSearchEditing.confirmLeaving() else { return false }
        let shouldSearch = previousSearch?.query == currentSearch.query
        searchFilter = filter
        if shouldSearch { search() }
        else { invalidateSearch() }
        return true
    }

    /// A draft never starts retrieval. Return is the explicit submission boundary.
    func editSearch() {
        if previousSearch?.query != query.trimmingCharacters(in: .whitespacesAndNewlines) { invalidateSearch() }
    }
    func invalidateSearch() {
        guard !pdfSearchEditing.hasPendingEdits else { return }
        cancelExploration(); previousSearch = nil
        results = []; selectedHit = nil; showsCompactSearchPreview = false; searchDuration = nil; queryError = nil
        spellingSuggestions = []; exploredQueries = []; boostApplied = false; searchOffset = 0; searchHasMore = false
    }
    /// Returning from a document reuses completed results, selection, order and timing.
    func resumeSearch() {
        if previousSearch != currentSearch { invalidateSearch() }
    }
    private var access: [String: (folder: LibraryFolder, url: URL)] = [:]
    private var indexGeneration: Int64?

    init(index: LibraryIndex = LibraryIndex(), overleaf: OverleafLibrary? = nil) { self.index = index; self.overleaf = overleaf ?? OverleafLibrary() }

    func load() async {
        refreshRecent()
        do {
            let (updated, generation) = try await index.snapshot()
            try Task.checkCancellation()
            var grants: [String: (folder: LibraryFolder, url: URL)] = [:]
            for folder in updated.folders {
                if let grant = access.removeValue(forKey: folder.id) {
                    if grant.folder == folder {
                        grants[folder.id] = grant
                        continue
                    }
                    grant.url.stopAccessingSecurityScopedResource()
                }
                if let url = try? folder.url(), url.startAccessingSecurityScopedResource() {
                    grants[folder.id] = (folder, url)
                }
            }
            for grant in access.values { grant.url.stopAccessingSecurityScopedResource() }
            access = grants
            if summary != updated { summary = updated }
            if let folderID = searchFilter.folderID, !updated.folders.contains(where: { $0.id == folderID }) {
                searchFilter.folderID = nil
                invalidateSearch()
            }
            if let indexGeneration, indexGeneration != generation {
                libraryRevision = UUID()
                invalidateSearch()
            }
            indexGeneration = generation
        } catch is CancellationError { }
        catch { self.error = error.localizedDescription }
    }

    deinit {
        for grant in access.values { grant.url.stopAccessingSecurityScopedResource() }
    }

    func addFolder() {
        guard !indexing else { return }
        let panel = NSOpenPanel()
        panel.title = "Add to Library"
        panel.prompt = "Add to Library"; panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        libraryPresented = true
        Task {
            do { let id = try await index.add(url); await load(); refresh(folderID: id) }
            catch { self.error = error.localizedDescription }
        }
    }

    func removeFolder(_ folder: LibraryFolder) {
        guard !indexing else { return }
        Task {
            do {
                let root = try folder.url()
                try await index.remove(folder)
                await load()
                try ManuscriptReviewStore.removeLibraryFolder(root)
            }
            catch { self.error = error.localizedDescription }
        }
    }

    func reindex(_ folder: LibraryFolder) { refresh(folderID: folder.id, force: true) }

    func refresh(folderID: String? = nil, force: Bool = false, retryFailures: Bool = false) {
        guard !indexing, !summary.folders.isEmpty else { return }
        indexing = true; progress = nil; message = nil
        indexTask = Task {
            do {
                try await index.refresh(folderID: folderID, force: force, retryFailures: retryFailures) { [weak self] value in await self?.showProgress(value) }
                message = retryFailures ? "Finished retrying files." : "Index up to date."
            } catch is CancellationError { message = "Indexing stopped." }
            catch { self.error = error.localizedDescription }
            await load()
            indexing = false; progress = nil; indexTask = nil
        }
    }
    private func showProgress(_ value: LibraryProgress) { progress = value }
    func cancelIndexing() { indexTask?.cancel() }

    func search(offset: Int = 0) {
        guard offset >= 0, offset <= Int.max - 201 else { return }
        let submission = currentSearch
        if (searching || boosting), previousSearch == submission, searchOffset == offset { return }
        guard pdfSearchEditing.confirmLeaving() else { return }
        previousSearch = submission; searchOffset = offset; searchHasMore = false
        searchTask?.cancel()
        let generation = UUID(); searchGeneration = generation
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let started = ProcessInfo.processInfo.systemUptime
        searchStartedAt = Date(); searchDuration = nil
        results = []; selectedHit = nil; expandedDocuments = []; queryError = nil; searching = !text.isEmpty
        exploring = false; exploredQueries = []; spellingSuggestions = []; boostApplied = false
        boosting = !text.isEmpty && SearchBoostPolicy.canUse(query: text)
        guard !text.isEmpty else { return }
        let offerCorrections = UserDefaults.standard.object(forKey: SearchQuestion.spellingPreference) as? Bool ?? true
        searchTask = Task { [self] in
            do {
                let includeBibliography = SearchScope.includesBibliography
                let response = try await librarySearch(text, offset: offset, includeBibliography: includeBibliography, filter: submission.filter) { [weak self] base in
                    guard let self, generation == self.searchGeneration else { return }
                    self.results = base.hits; self.searchHasMore = base.hasMore; self.searching = false
                    self.searchDuration = ProcessInfo.processInfo.systemUptime - started
                    self.selectResult(self.visibleHits.first)
                }
                let hits = response.hits
                let suggestions = offerCorrections && offset == 0 && hits.isEmpty
                    ? try await index.spellingSuggestions(text, includeBibliography: includeBibliography, filter: submission.filter)
                    : []
                try Task.checkCancellation()
                guard generation == searchGeneration else { return }
                searchDuration = ProcessInfo.processInfo.systemUptime - started
                if !response.phrases.isEmpty { results = hits }
                searchHasMore = response.hasMore; spellingSuggestions = suggestions; searching = false; boosting = false; boostApplied = !response.phrases.isEmpty
                if let selected = selectedHit, let retained = hits.first(where: { $0.id == selected.id }) { selectedHit = retained }
                else { selectResult(visibleHits.first) }
            } catch is CancellationError { }
            catch {
                guard generation == searchGeneration else { return }
                searchDuration = ProcessInfo.processInfo.systemUptime - started
                searching = false; boosting = false; queryError = error.localizedDescription
            }
        }
    }

    /// The CLI and UI share one engine and policy; a failed or paused boost returns B0.
    func librarySearch(_ text: String, boost: Bool = true, offset: Int = 0, includeBibliography: Bool = SearchScope.includesBibliography, filter: LibrarySearchFilter = .init(), onBase: ((LibrarySearchPage) -> Void)? = nil) async throws -> (hits: [LibraryHit], phrases: [String], hasMore: Bool) {
        let canBoost = boost && SearchBoostPolicy.canUse(query: text)
        let original = try await index.rankedPage(text, offset: offset, includeBibliography: includeBibliography,
                                                  filter: filter, retainingBase: canBoost)
        try Task.checkCancellation(); onBase?(original)
        guard boost, SearchBoostPolicy.canUse(query: text) else { return (original.hits, [], original.hasMore) }
        do {
            let phrases = try await searchBoost.phrases(for: text)
            try Task.checkCancellation()
            guard !phrases.isEmpty, SearchBoostPolicy.canUse(query: text) else { return (original.hits, [], original.hasMore) }
            let page = try await index.rankedPage(text, expansions: phrases, offset: offset, includeBibliography: includeBibliography,
                                                  filter: filter, reuse: original.base)
            try Task.checkCancellation()
            guard SearchBoostPolicy.canUse(query: text) else { return (original.hits, [], original.hasMore) }
            return (page.hits, phrases, page.hasMore)
        } catch {
            try Task.checkCancellation()
            return (original.hits, [], original.hasMore)
        }
    }
    func changeSearchPage(_ forward: Bool) {
        guard !searching, !exploring, hasSubmittedSearch, forward ? searchHasMore : searchOffset > 0 else { return }
        search(offset: max(0, searchOffset + (forward ? 200 : -200)))
    }

    func explore() {
        guard !searchFilter.requireAllWords else { search(); return }
        guard pdfSearchEditing.confirmLeaving() else { return }
        guard !NetworkAccess.offline else { search(); return }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !exploring else { return }
        let engine = AssistantEngine.selected, state = engine.status()
        guard state.ready else { queryError = state.message; return }
        previousSearch = currentSearch; searchOffset = 0; searchHasMore = false
        let filter = searchFilter
        searchTask?.cancel(); let generation = UUID(); searchGeneration = generation
        let started = ProcessInfo.processInfo.systemUptime
        searchStartedAt = Date(); searchDuration = nil
        exploring = true; searching = false; boosting = false; boostApplied = false; queryError = nil; spellingSuggestions = []
        searchTask = Task {
            do {
                let original = try await index.search(text, filter: filter)
                let vocabulary: [String]
                if filter.isActive {
                    var seen = Set<String>()
                    let words = original.prefix(20).flatMap { SearchLexicon.words($0.excerpt) }
                    vocabulary = Array(words.filter { $0.count > 2 && seen.insert($0).inserted }.prefix(160))
                } else {
                    vocabulary = try await index.explorationVocabulary()
                }
                let queries = try await SearchExpansion.plan(query: text, vocabulary: vocabulary, engine: engine)
                var lists = [(text, original)], used: [String] = []
                for planned in queries where planned.caseInsensitiveCompare(text) != .orderedSame {
                    try Task.checkCancellation()
                    var matched = planned, hits = try await index.search(planned, filter: filter)
                    if hits.isEmpty, let grounded = SearchExpansion.groundedQuery(planned, vocabulary: vocabulary), grounded != planned {
                        matched = grounded; hits = try await index.search(grounded, filter: filter)
                    }
                    if !hits.isEmpty && !used.contains(matched) { lists.append((matched, hits)); used.append(matched) }
                }
                if used.isEmpty, let grounded = SearchExpansion.groundedQuery(text, vocabulary: vocabulary), grounded.caseInsensitiveCompare(text) != .orderedSame {
                    let hits = try await index.search(grounded, filter: filter)
                    if !hits.isEmpty { lists.append((grounded, hits)); used.append(grounded) }
                }
                try Task.checkCancellation(); guard generation == searchGeneration else { return }
                results = SearchExpansion.merge(lists); exploredQueries = used; expandedDocuments = []
                searchDuration = ProcessInfo.processInfo.systemUptime - started
                exploring = false
                if used.isEmpty { queryError = "No related matches." }
                selectResult(visibleHits.first)
            } catch {
                guard generation == searchGeneration else { return }
                searchDuration = error is CancellationError ? nil : ProcessInfo.processInfo.systemUptime - started
                exploring = false
                queryError = error is CancellationError ? nil : "Unable to explore. Keyword search is still available."
            }
        }
    }
    func cancelExploration() {
        searchTask?.cancel()
        searchTask = nil
        searchGeneration = UUID()
        exploring = false; searching = false; boosting = false
    }

    func selectResult(_ hit: LibraryHit?) {
        if selectedHit?.path != hit?.path, !pdfSearchEditing.confirmLeaving() { return }
        selectedHit = hit
        resultRevealID = UUID()
        if let hit { expandedDocuments.insert(hit.path) }
    }
    func retainVisibleSearchSelection() {
        if resultPosition == nil { selectResult(visibleHits.first) }
    }
    func moveResult(_ delta: Int) {
        let hits = visibleHits
        guard let index = resultPosition, hits.indices.contains(index + delta) else { return }
        selectResult(hits[index + delta])
    }
    var resultPosition: Int? {
        guard let selectedHit else { return nil }
        return visibleHits.firstIndex { $0.page == selectedHit.page && $0.path == selectedHit.path }
    }

    private var queuedPDFs: [URL] = []
    func open(_ url: URL) { open(url, inNewPDFTab: true) }
    func open(_ url: URL, inNewPDFTab: Bool, recordRecent: Bool = true) {
        error = nil
        if libraryReader.url?.standardizedFileURL == url.standardizedFileURL {
            resumeLibraryDocument()
            return
        }
        if url.pathExtension.lowercased() == "pdf" {
            if opening { queuedPDFs.append(url); return }
            if inNewPDFTab, RemileWindows.shared.openPDFTab(url, from: self) { return }
        }
        if url.pathExtension.lowercased() == "docx" { openWriter(url, recordRecent: recordRecent); return }
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { openTeX(url); return }
        if url.pathExtension.lowercased() == "tex" {
            openTeX(url.deletingLastPathComponent(), selecting: url.lastPathComponent)
            return
        }
        guard !opening else { return }
        let previousEditor = automationTarget
        opening = true; openingDocument = url
        Task {
            defer {
                opening = false; openingDocument = nil
                if !queuedPDFs.isEmpty { open(queuedPDFs.removeFirst()) }
            }
            do {
                let data = try await Task.detached(priority: .userInitiated) { try StoragePaths.readDocument(url) }.value
                guard automationTarget == previousEditor else { return }
                try openPreparedDocument(url, data: data, recordRecent: recordRecent)
            } catch { self.error = error.localizedDescription }
        }
    }

    func openPreparedDocument(_ url: URL, data: Data, recordRecent: Bool = true) throws {
        try reader.open(url, data: data, recordRecent: recordRecent, beforeReplacing: { closeTeX() })
        if reader.url == url { resumeEditor(); if recordRecent { self.recordRecent(url) } }
    }

    private static let recentPreference = "reader.recentDocuments"
    private static let hiddenRecentPreference = "reader.hiddenRecentDocuments"
    func removeRecent(_ url: URL) {
        let path = url.standardizedFileURL.path
        recent.removeAll { $0.standardizedFileURL.path == path }
        var hidden = Set(UserDefaults.standard.stringArray(forKey: Self.hiddenRecentPreference) ?? [])
        let system = Set(NSDocumentController.shared.recentDocumentURLs.map { $0.standardizedFileURL.path })
        hidden = hidden.intersection(system); hidden.insert(path)
        UserDefaults.standard.set(Array(hidden), forKey: Self.hiddenRecentPreference)
        UserDefaults.standard.set(recent.map(\.path), forKey: Self.recentPreference)
        var dates = UserDefaults.standard.dictionary(forKey: "reader.lastOpened") ?? [:]
        dates.removeValue(forKey: path); UserDefaults.standard.set(dates, forKey: "reader.lastOpened")
    }
    func clearRecent() {
        recent = []; UserDefaults.standard.removeObject(forKey: Self.recentPreference); UserDefaults.standard.removeObject(forKey: "reader.lastOpened")
        UserDefaults.standard.removeObject(forKey: Self.hiddenRecentPreference)
        NSDocumentController.shared.clearRecentDocuments(nil)
    }
    func refreshRecent() {
        let saved = (UserDefaults.standard.stringArray(forKey: Self.recentPreference) ?? []).map { URL(fileURLWithPath: $0) }
        let hidden = Set(UserDefaults.standard.stringArray(forKey: Self.hiddenRecentPreference) ?? [])
        let updated = Self.unique(saved + NSDocumentController.shared.recentDocumentURLs).filter { !hidden.contains($0.standardizedFileURL.path) }
        if recent != updated { recent = updated }
    }
    func lastOpened(_ url: URL) -> Date? {
        (UserDefaults.standard.dictionary(forKey: "reader.lastOpened")?[url.standardizedFileURL.path] as? Double).map(Date.init(timeIntervalSince1970:))
    }
    func recordRecent(_ url: URL) {
        var hidden = UserDefaults.standard.stringArray(forKey: Self.hiddenRecentPreference) ?? []
        hidden.removeAll { $0 == url.standardizedFileURL.path }
        UserDefaults.standard.set(hidden, forKey: Self.hiddenRecentPreference)
        var dates = UserDefaults.standard.dictionary(forKey: "reader.lastOpened") ?? [:]
        dates[url.standardizedFileURL.path] = Date().timeIntervalSince1970
        let saved = (UserDefaults.standard.stringArray(forKey: Self.recentPreference) ?? []).map { URL(fileURLWithPath: $0) }
        recent = Self.unique([url] + recent + saved + NSDocumentController.shared.recentDocumentURLs).filter { !hidden.contains($0.standardizedFileURL.path) }
        let retained = Set(recent.map { $0.standardizedFileURL.path })
        UserDefaults.standard.set(dates.filter { retained.contains($0.key) }, forKey: "reader.lastOpened")
        UserDefaults.standard.set(recent.map(\.path), forKey: Self.recentPreference)
    }
    private static func unique(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return Array(urls.filter { $0.isFileURL && seen.insert($0.standardizedFileURL.path).inserted }.prefix(20))
    }

    private var returnsToOverleafLibrary = false
    var editorBackOpensOverleafLibrary: Bool { returnsToOverleafLibrary || overleafProject != nil }

    func returnFromEditor() {
        if editorBackOpensOverleafLibrary { showOverleafLibrary() }
        else { showWorkspace(page) }
    }

    func closeEditor() {
        if texProject != nil { closeTeXEditor() }
        else if writer != nil { closeWriter() }
        else { reader.close() }
    }

    func closeTeXEditor() {
        let wasVisible = showsEditor
        let returnToLibrary = returnsToOverleafLibrary
        guard closeTeX(), wasVisible else { return }
        if returnToLibrary { overleaf.browsing = true }
        focus = .workspace
    }

    @discardableResult func closeTeX(retainConnection: Bool = true) -> Bool {
        guard pdfSearchEditing.confirmLeaving() else { return false }
        guard texProject?.confirmLeaving() != false else { return false }
        guard closeWriter() else { return false }
        if let project = texProject {
            if !retainConnection || !overleaf.retainWarmProject(project) {
                Task {
                    await project.liveWorkspace.finishPendingEdits()
                    await project.liveWorkspace.stop()
                }
                project.releaseWorkspaceResources()
            }
        }
        if !retainConnection { Task { await overleaf.discardWarmProject() } }
        returnsToOverleafLibrary = false
        texProject = nil; return true
    }
    func newTeX() {
        guard !opening, reader.close(), closeTeX() else { return }
        do {
            let root = try TeXDraft.create()
            do {
                let project = try TeXProject(root, displayName: nil, draft: true, autosavesSource: true)
                project.savedDraft = { [weak self] in self?.recordRecent($0) }
                texProject = project; page = .home; resumeEditor()
                project.compile()
            } catch { try? FileManager.default.removeItem(at: root); throw error }
        } catch { self.error = "Could not create LaTeX draft: " + error.localizedDescription }
    }
    func chooseTeX() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = true; panel.title = "Open LaTeX Project"
        if panel.runModal() == .OK, let url = panel.url {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true && url.pathExtension.lowercased() == "zip" { importTeXArchive(url) }
            else { RemileWindows.shared.openExternalDocument(url) }
        }
    }
    func openTeX(_ root: URL) { openTeX(root, selecting: nil) }

    private func openTeX(_ root: URL, selecting source: String?) {
        if overleaf.connection(for: root) != nil {
            let cached = FileManager.default.fileExists(atPath: root.path)
            overleaf.requestConnection(allowOffline: cached) { [weak self] in self?.openTeXProject(root, selecting: source) }
        } else { openTeXProject(root, selecting: source) }
    }
    private func openTeXProject(_ root: URL, selecting source: String?) {
        if let current = texProject, current.root.path == root.standardizedFileURL.path {
            if let source { current.selectOpenedSource(source) }
            resumeEditor()
            return
        }
        let connection = overleaf.connection(for: root)
        let fromLibrary = overleaf.browsing && connection != nil
        if connection != nil, RemileWindows.shared.focusOpenTeXProject(root, selecting: source) { return }
        if let warm = overleaf.takeWarmProject(root) {
            guard reader.close(), closeTeX() else { _ = overleaf.retainWarmProject(warm); return }
            warm.liveWorkspace.reopen()
            if let source { warm.selectOpenedSource(source) }
            returnsToOverleafLibrary = fromLibrary
            texProject = warm; resumeEditor(); recordRecent(warm.root)
            return
        }
        do {
            let marks = connection.map { EditorEditMarks.Shared(root: StorageLocation.root(), machine: StorageLocation.machineID(), project: $0.projectID) }
            let project = try TeXProject(root, historyEnabled: connection == nil, displayName: connection?.name,
                                         sharedEditMarks: marks, waitForOverleaf: connection != nil,
                                         autosavesSource: connection == nil)
            if let source { project.selectOpenedSource(source) }
            guard reader.close(), closeTeX() else { return }
            returnsToOverleafLibrary = fromLibrary
            texProject = project; resumeEditor()
            if let connection { project.renameConnectedProject = { [weak library = overleaf] name in
                guard let library else { throw OverleafProjectRename.Failure.unavailable }
                try await library.renameProject(connection.id, to: name)
            } }
            project.renamedRoot = { [weak self] old, new in self?.recent.removeAll { $0 == old }; self?.recordRecent(new) }
            recordRecent(project.root); if connection == nil { project.compile() } }
        catch { self.error = "Unable to open LaTeX project: " + error.localizedDescription }
    }
    func refreshReviewedTeX(_ root: URL) {
        guard let project = texProject, project.root == root.standardizedFileURL else { openTeX(root); return }
        do { try project.reloadReviewedFiles(); project.compile() }
        catch { self.error = error.localizedDescription }
    }
    @discardableResult func closeWriter() -> Bool {
        guard let writer else { return true }
        guard writer.confirmLeaving() else { return false }
        self.writer = nil; return true
    }
    private func makeWriter() -> WriterModel {
        let model = WriterModel()
        model.didVisit = { [weak self] in self?.recordRecent($0) }
        return model
    }
    func openWriter(_ url: URL, recordRecent: Bool = true) {
        guard !opening else { return }
        let previousEditor = automationTarget
        let model = makeWriter(); opening = true; openingDocument = url; error = nil
        Task {
            defer { opening = false; openingDocument = nil }
            let loaded = await model.openFile(url, recordRecent: false)
            guard automationTarget == previousEditor else { return }
            guard loaded else { error = model.error; return }
            guard reader.close(beforeClosing: { closeTeX() }) else { return }
            writer = model
            resumeEditor()
            if recordRecent { self.recordRecent(url) }
        }
    }
    func newWriter() {
        guard closeTeX(), reader.close(), !opening else { return }
        if writer == nil { writer = makeWriter() }
        resumeEditor()
    }
    func newMarkdown() { guard closeTeX(), !opening else { return }; if reader.newMarkdown() { page = .home; resumeEditor() } }

    func chooseDocument(near recent: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ReadingDocument.readableContentTypes + [UTType(filenameExtension: "docx")!]
        panel.prompt = "Open"; panel.canChooseDirectories = false
        if let recent {
            panel.title = "Choose the Recent File"
            panel.directoryURL = recent.deletingLastPathComponent()
            if recent.pathExtension.isEmpty {
                panel.canChooseDirectories = true
                panel.allowedContentTypes = []
            }
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    func create(_ operation: DocumentOperation, inputs supplied: [URL]? = nil, open: @escaping (URL) -> Void) {
        if operation == .combine { combination = CombinationModel(inputs: supplied ?? []); combinePresented = true; return }
        guard !processing else { return }
        let inputs: [URL]
        if let supplied { inputs = supplied }
        else {
            let panel = NSOpenPanel()
            panel.title = operation == .images ? "Choose images in page order" : "Choose documents to combine"
            panel.allowedContentTypes = operation == .images ? [.image] : [.pdf]
            panel.allowsMultipleSelection = true
            guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
            inputs = panel.urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
        let confirmation = NSAlert()
        confirmation.messageText = operation == .images ? "Create a document from these images?" : "Combine these documents?"
        confirmation.informativeText = "Page order:\n" + inputs.map(\.lastPathComponent).joined(separator: "\n") + (operation == .combine ? "\n\nPage annotations are copied. Document bookmarks and internal links may change. Signed, encrypted, form and threaded-comment documents are not supported." : "")
        confirmation.addButton(withTitle: "Continue"); confirmation.addButton(withTitle: "Cancel")
        guard confirmation.runModal() == .alertFirstButtonReturn else { return }
        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]; save.nameFieldStringValue = operation == .images ? "Images.pdf" : "Combined.pdf"
        guard save.runModal() == .OK, let destination = save.url else { return }
        guard !inputs.contains(where: { $0.resolvingSymlinksInPath() == destination.resolvingSymlinksInPath() }) else {
            error = "Choose a new filename to keep the original documents."; return
        }
        processing = true; message = "Creating your document…"
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try DocumentTools.create(operation, inputs: inputs, destination: destination) }.value
                message = "Document created."; open(destination)
            } catch { self.error = error.localizedDescription; message = nil }
            processing = false
        }
    }
}

/// Pending requests also cover a document window that has not mounted its PDFView yet.
final class ReaderNavigation: ObservableObject {
    static let shared = ReaderNavigation()
    struct Request { let id = UUID(); let path: String; let page: Int; let terms: [String]; var noteExcerpt: String? = nil }
    @Published var request: Request?
    func reveal(_ hit: LibraryHit, query: String, noteExcerpt: String? = nil) {
        request = Request(path: hit.path, page: hit.page, terms: (hit.matchQuery ?? query).replacingOccurrences(of: "\"", with: "").split(whereSeparator: \.isWhitespace).map(String.init), noteExcerpt: noteExcerpt)
    }
}
