import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor final class ReferenceModel: ObservableObject {
    @Published private(set) var records: [ReferenceRecord] = [] { didSet { invalidateCataloguePresentation() } }
    @Published private(set) var libraries: [ReferenceLibrary] = [.primary] {
        didSet {
            hiddenLibraries = Set(libraries.lazy.filter { $0.trashed != nil }.map(\.id))
            invalidateCataloguePresentation()
        }
    }
    @Published var selectedLibrary = ReferenceLibrary.allID { didSet { invalidateSortedScope() } }
    @Published var selected: UUID?
    @Published var selectedIDs = Set<UUID>()
    @Published var query = "" { didSet { cachedItems = nil } }
    @Published var showingTrash = false { didSet { invalidateSortedScope() } }
    @Published private(set) var busy = false
    @Published private(set) var hasPendingTrashCleanup = false
    @Published var error: String?
    @Published var notice: String?
    struct ImportNotice: Identifiable {
        enum Kind { case success, information, destinationRequired }
        let id = UUID()
        let message: String
        let kind: Kind
    }
    @Published var importNotice: ImportNotice?
    @Published private(set) var importProgress: (completed: Int, total: Int)?
    @Published private(set) var metadataProgress: (completed: Int, total: Int)?
    @Published private(set) var recognising = false
    private var recognitionQueue: [(record: ReferenceRecord, automatic: Bool, pdf: ReferencePDFMetadata.Extraction?)] = []
    private var activeRecognitionIDs = Set<UUID>()
    private var importID = UUID()
    private var recognitionTask: Task<Void, Never>?
    private var recognitionGeneration = UUID()
    private var networkObserver: NSObjectProtocol?
    private let customRecognitionLookup: (@Sendable (ReferenceRecord) async throws -> ReferenceRecord)?
    var recognitionLookup: @Sendable (ReferenceRecord) async throws -> ReferenceRecord {
        let repository = repository
        return customRecognitionLookup ?? { try await ReferencePaperLookup.metadata(for: $0, repository: repository) }
    }
    private var reloadRequested = false
    private var pendingEdits: [() -> Void] = []
    private(set) var duplicates: [UUID: [UUID]] = [:]
    private var catalogueImportReviews: [ReferenceImportReview.Item] = []
    private(set) var libraryCounts: [UUID: Int] = [:]
    var readingAttachment: UUID?
    var previewPages: [UUID: Int] = [:]
    var previewAttachments: [UUID: UUID] = [:]
    let repository: ReferenceRepository
    @Published private(set) var sorting = ReferenceSort()
    private var cachedItems: [ReferenceRecord]?
    private var sortedScope: [ReferenceRecord]?
    private var cataloguePresentation: (active: [ReferenceRecord], trash: [ReferenceRecord])?
    private var hiddenLibraries: Set<UUID> = []
    private var loadedVersion: ReferenceRepository.Version?
    func sort(by column: ReferenceColumn) { invalidateSortedScope(); sorting.select(column) }
    private let history = ReferenceRepository.History()
    init(repository: ReferenceRepository = ReferenceRepository(), recognitionLookup: (@Sendable (ReferenceRecord) async throws -> ReferenceRecord)? = nil) {
        self.repository = repository.recordingHistory(history); self.customRecognitionLookup = recognitionLookup
        networkObserver = NotificationCenter.default.addObserver(forName: NetworkAccessGate.changed, object: NetworkAccess.gate, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if NetworkAccess.offline { self?.cancelRecognition() } }
        }
    }
    deinit { recognitionTask?.cancel(); if let networkObserver { NotificationCenter.default.removeObserver(networkObserver) } }
    var canUndo: Bool { !busy && history.canUndo }
    var canRedo: Bool { !busy && history.canRedo }
    var canEmptyTrash: Bool {
        hasPendingTrashCleanup || libraries.contains { $0.trashed != nil } || records.contains { $0.trashed != nil }
    }
    func undo(redo: Bool = false) { perform { try $0.undo(redo: redo); return nil } }
    var activeLibraries: [ReferenceLibrary] { libraries.filter { $0.trashed == nil } }
    var deletedLibraries: [ReferenceLibrary] { libraries.filter { child in child.trashed != nil && (child.parentID == nil || libraries.first(where: { $0.id == child.parentID })?.trashed == nil) } }
    private func invalidateCataloguePresentation() {
        invalidateSortedScope()
        cataloguePresentation = nil
    }
    private func invalidateSortedScope() {
        cachedItems = nil
        sortedScope = nil
    }
    private var catalogueRecords: (active: [ReferenceRecord], trash: [ReferenceRecord]) {
        if let cataloguePresentation { return cataloguePresentation }
        var active: [ReferenceRecord] = [], trash: [ReferenceRecord] = []
        for record in records {
            if record.trashed != nil || isInDeletedLibrary(record) { trash.append(record) }
            else { active.append(record) }
        }
        cataloguePresentation = (active, trash)
        return (active, trash)
    }
    private func isInDeletedLibrary(_ record: ReferenceRecord) -> Bool {
        hiddenLibraries.contains(record.library) || record.collectionID.map(hiddenLibraries.contains) == true
    }
    var trashRecords: [ReferenceRecord] { catalogueRecords.trash }
    var allRecords: [ReferenceRecord] { catalogueRecords.active }
    func contents(_ library: UUID) -> [ReferenceRecord] {
        records.filter { ($0.library == library || $0.collectionID == library) && !isInDeletedLibrary($0) }
    }
    var libraryRecords: [ReferenceRecord] { selectedLibrary == ReferenceLibrary.allID ? allRecords : contents(selectedLibrary) }
    var hasActiveLibraryRecords: Bool {
        if selectedLibrary == ReferenceLibrary.allID { return !allRecords.isEmpty }
        return libraryCounts[selectedLibrary, default: 0] > 0
    }
    var destinationLibrary: UUID { selectedLibrary == ReferenceLibrary.allID ? ReferenceLibrary.primaryID : selectedLibrary }
    static let importDestinationMessage = "Choose a library on the left to import your files."
    func importDestination(target: ReferenceRecord? = nil, libraryID: UUID? = nil) -> UUID? {
        let id = target.map { $0.collectionID ?? $0.library } ?? libraryID ?? destinationLibrary
        guard activeLibraries.contains(where: { $0.id == id }) else {
            showImportDestinationNotice()
            return nil
        }
        return id
    }

    private func showImportDestinationNotice() {
        error = nil
        importNotice = ImportNotice(message: Self.importDestinationMessage, kind: .destinationRequired)
    }
    func linkedRemarkable(_ record: ReferenceRecord) -> [ReferenceRecord] {
        allRecords.filter { $0.remarkable != nil && $0.linkedReferences?.contains(record.id) == true }
    }
    func connectRemarkable(_ source: ReferenceRecord, to target: ReferenceRecord, disconnect: Bool = false) {
        perform(selectResult: false) { try $0.linkRemarkable(source, to: target, disconnect: disconnect); return nil }
    }
    var items: [ReferenceRecord] {
        if let cachedItems { return cachedItems }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let sorted: [ReferenceRecord]
        if let sortedScope { sorted = sortedScope }
        else {
            let scoped = showingTrash ? trashRecords : selectedLibrary == ReferenceLibrary.allID ? allRecords : allRecords.filter {
                $0.library == selectedLibrary || $0.collectionID == selectedLibrary
            }
            sorted = sorting.sorted(scoped)
            sortedScope = sorted
        }
        let result = text.isEmpty ? sorted : sorted.filter { $0.matchesSearch(text) }
        cachedItems = result
        return result
    }
    var selection: ReferenceRecord? { items.first { $0.id == selected } }
    func moveSelection(down: Bool) -> UUID? {
        guard !busy else { return nil }
        let visible = items
        guard !visible.isEmpty else { return nil }
        let current = visible.firstIndex { $0.id == selected }
        let next = current.map { $0 + (down ? 1 : -1) } ?? (down ? 0 : visible.count - 1)
        let id = visible[min(max(next, 0), visible.count - 1)].id
        if selected != id { select(id, extending: false, range: false) }
        return id
    }
    func selectLibrary(_ id: UUID, trash: Bool = false) {
        selectedLibrary = id; showingTrash = trash; selected = items.first?.id; selectedIDs = Set([selected].compactMap { $0 })
        if importNotice?.kind == .destinationRequired, !trash, id != ReferenceLibrary.allID,
           activeLibraries.contains(where: { $0.id == id }) {
            importNotice = nil
        }
    }
    func select(_ id: UUID, extending: Bool, range: Bool) {
        if range, let anchor = selected, let start = items.firstIndex(where: { $0.id == anchor }), let end = items.firstIndex(where: { $0.id == id }) {
            selectedIDs.formUnion(items[min(start, end)...max(start, end)].map(\.id))
        } else if extending {
            if !selectedIDs.insert(id).inserted { selectedIDs.remove(id) }
        } else { selectedIDs = [id] }
        selected = selectedIDs.contains(id) ? id : items.first { selectedIDs.contains($0.id) }?.id
    }
    func watch() async {
        do {
            let repository = repository
            let changes = try await Task.detached(priority: .utility) {
                try repository.requireStorage()
                let root = repository.root
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                return try DirectoryChanges(root)
            }.value
            defer { changes.cancel() }
            for await _ in changes.events {
                guard !Task.isCancelled else { return }
                await reloadIfChanged()
            }
        } catch { self.error = error.localizedDescription }
    }
    func reloadIfChanged() async {
        guard !busy else { reloadRequested = true; return }
        let repository = repository
        let version = await Task.detached(priority: .utility) { repository.version() }.value
        guard !Task.isCancelled else { return }
        guard !busy else { reloadRequested = true; return }
        if readingAttachment != nil || loadedVersion != version { load() }
    }
    func allowEditsOnThisMac() async {
        let library = repository
        let root = library.root
        do {
            try await Task.detached(priority: .userInitiated) { _ = try library.snapshot() }.value
            guard !Task.isCancelled, root == repository.root, StoragePaths.isReadOnly(root) else { return }
            UserDefaults.standard.removeObject(forKey: StoragePaths.readOnlyPreference)
            NotificationCenter.default.post(name: StoragePaths.changed, object: nil)
        } catch { self.error = error.localizedDescription }
    }

    func title(for url: URL) -> String? { records.first { record in record.attachments.contains { repository.attachmentURL($0).standardizedFileURL == url.standardizedFileURL } }?.title }
    func contextRecords(_ record: ReferenceRecord) -> [ReferenceRecord] { selectedIDs.contains(record.id) ? items.filter { selectedIDs.contains($0.id) } : [record] }
    func selectedDuplicates(_ record: ReferenceRecord) -> [ReferenceRecord]? {
        let chosen = contextRecords(record)
        guard !showingTrash, chosen.count > 1, chosen.allSatisfy({ $0.remarkable == nil }), let first = chosen.first, let group = duplicates[first.id], chosen.allSatisfy({ group.contains($0.id) && $0.trashed == nil }) else { return nil }
        return chosen
    }
    func load() {
        guard !busy else { reloadRequested = true; return }
        let attachment = readingAttachment; readingAttachment = nil
        let initialiseSharing = loadedVersion == nil
        perform(preserveNotice: true, reuseUnchangedCatalogue: true) {
            if let attachment { try $0.refreshAttachment(attachment) }
            if initialiseSharing {
                if !StoragePaths.isCloudFile($0.root) { try? $0.sharePaperPDFs() }
                try? $0.consolidatePDFCopies()
            }
            return nil
        }
    }
    func addLibrary(_ name: String, parentID: UUID? = nil, failure: @escaping () -> Void = {}, completion: @escaping () -> Void = {}) { perform(completion: { if let last = self.activeLibraries.last { self.selectLibrary(last.id) }; completion() }, failure: failure) { _ = try $0.addLibrary(name, parentID: parentID); return nil } }
    func importRemarkable(
        _ item: RemarkableCloudItem, file: URL, fields: [String: String], ink: RemarkableInk? = nil, recogniseAfterImport: Bool = true, completion: @escaping (Bool) -> Void
    ) {
        do { try RemarkableExtensionAccess.requireEnabled() } catch {
            self.error = error.localizedDescription; completion(false); return
        }
        guard !busy else { error = "Reference is busy. Try again."; completion(false); return }
        perform(
            completion: { [weak self] in
                completion(true)
                guard recogniseAfterImport, let self, item.fileType == "pdf",
                    let library = self.libraries.first(where: { $0.source == "remarkable" && $0.trashed == nil }),
                    let record = self.records.first(where: {
                        $0.library == library.id && $0.remarkable?.id == item.id && $0.trashed == nil
                    }),
                    ReferenceRecognition.automaticEligible(record)
                else { return }
                self.recognise([record])
            }, failure: { completion(false) }, selectResult: false
        ) { repository in
            _ = try repository.importRemarkable(item, file: file, fields: fields, ink: ink)
            return nil
        }
    }
    func importZotero(_ scope: ZoteroScope, entries: [ZoteroImportEntry], updating library: UUID? = nil, completion: @escaping (Bool) -> Void) {
        guard !busy else { completion(false); return }
        perform(completion: {
            if library == nil, let imported = self.libraries.first(where: { $0.source == "zotero-import:" + scope.id && $0.trashed == nil }) { self.selectLibrary(imported.id) }
            completion(true)
        }, failure: { completion(false) }, selectResult: false) { repository in
            _ = try repository.importZotero(scope, entries: entries, updating: library)
            return nil
        }
    }
    func connectRemarkableFolders(_ scopes: [RemarkableFolderScope], completion: @escaping (Bool) -> Void = { _ in }) {
        guard !busy else { completion(false); return }
        perform(completion: { completion(true) }, failure: { completion(false) }, selectResult: false) { repository in
            _ = try repository.setRemarkableFolders(scopes)
            return nil
        }
    }
    func selectRemarkableLibrary() {
        if let library = libraries.first(where: { $0.source == "remarkable" && $0.trashed == nil }) {
            selectLibrary(library.id)
        }
    }
    func renameLibrary(_ library: ReferenceLibrary, to name: String, failure: @escaping () -> Void = {}, completion: @escaping () -> Void = {}) {
        perform(completion: completion, failure: failure, selectResult: false) { try $0.renameLibrary(library.id, to: name, expectedName: library.name); return nil }
    }
    func deleteLibrary(_ library: ReferenceLibrary) { perform { try $0.deleteLibrary(library.id); return nil } }
    func restoreLibrary(_ id: UUID) { perform { try $0.restoreLibrary(id); return nil } }
    func emptyTrash() { perform { try $0.emptyTrash(); return nil } }
    func deleteTrashedRecords(_ records: [ReferenceRecord]) {
        let selection = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.revision) })
        perform { try $0.deleteTrashedRecords(selection); return nil }
    }
    func reorderLibrary(_ id: UUID, before target: UUID) { perform { try $0.reorderLibrary(id, before: target); return nil } }
    func mergeAll(_ groups: [[ReferenceRecord]], completion: @escaping () -> Void) {
        perform(completion: completion, selectResult: false) { try $0.mergeAll(groups); return nil }
    }
    func merge(_ snapshots: [ReferenceRecord], preferred: UUID, alignMetadata: Bool, resolvedFields: [String: String]? = nil, completion: @escaping () -> Void) { perform(completion: completion) { try $0.merge(snapshots, preferred: preferred, alignMetadata: alignMetadata, resolvedFields: resolvedFields); return preferred } }
    func attachFetched(_ data: Data, to record: ReferenceRecord, completion: @escaping () -> Void, failure: @escaping () -> Void) {
        perform(completion: completion, failure: failure) { try $0.addFetched(record, pdf: data, libraryID: record.collectionID ?? record.library, attachingTo: record.id, expected: record.revision).id }
    }
    func addFetched(_ record: ReferenceRecord, pdf: Data?, libraryID: UUID, completion: @escaping () -> Void, failure: @escaping () -> Void) {
        guard let library = importDestination(libraryID: libraryID) else { failure(); return }
        perform(completion: completion, failure: failure) { try $0.addFetched(record, pdf: pdf, libraryID: library).id }
    }
    @Published private(set) var openingAttachment = false

    func openAttachment(_ attachment: ReferenceAttachment, from record: ReferenceRecord, page: Int, openPDF: @escaping (URL, Int) -> Void) {
        guard !openingAttachment, !busy else { return }
        openingAttachment = true
        if showingTrash || record.trashed != nil || repository.isReadOnly {
            let url = repository.attachmentURL(attachment)
            Task {
                defer { openingAttachment = false }
                do {
                    try await Task.detached { try StoragePaths.makeReadable(url) }.value
                    openPDF(url, page)
                } catch { self.error = error.localizedDescription }
            }
            return
        }
        perform(completion: {
            defer { self.openingAttachment = false }
            guard let saved = self.records.first(where: { $0.id == record.id })?.attachments.first(where: { $0.sha256 == attachment.sha256 }) else { return }
            self.readingAttachment = saved.id
            self.previewPages[saved.id] = page
            self.previewAttachments[record.id] = saved.id
            openPDF(self.repository.attachmentURL(saved), page)
        }, failure: { self.openingAttachment = false }, selectResult: false, reuseUnchangedCatalogue: true) { repository in
            try StoragePaths.makeReadable(repository.attachmentURL(attachment))
            _ = try repository.prepareAttachment(attachment, for: record)
            return nil
        }
    }
    func revealAttachment(_ attachment: ReferenceAttachment) {
        let url = repository.attachmentURL(attachment)
        guard FileManager.default.fileExists(atPath: url.path) else { error = "The attached PDF is missing."; return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    func removeAttachments(_ ids: Set<UUID>, from record: ReferenceRecord, completion: @escaping () -> Void = {}) {
        perform(completion: completion) { try $0.removeAttachments(ids, from: record.id, expected: record.revision).id }
    }
    func importFiles(_ urls: [URL], target: ReferenceRecord? = nil, libraryID: UUID? = nil, matchingExisting: Bool = false, onImported: @escaping (Bool) -> Void = { _ in }) {
        guard !busy else { onImported(false); return }
        guard let library = importDestination(target: target, libraryID: libraryID) else { onImported(false); return }
        importNotice = nil
        let id = UUID()
        importID = id
        importProgress = (0, urls.count)
        let receipt = ReferenceRecognition.Receipt()
        perform(completion: { [weak self] in
            self?.importProgress = nil
            guard let result = await receipt.imported else { return }
            let notice = ImportNotice(message: result.message, kind: result.added > 0 || result.attached > 0 ? .success : .information)
            self?.importNotice = notice
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(6))
                if self?.importNotice?.id == notice.id { self?.importNotice = nil }
            }
            let needsDetails = target == nil ? ReferenceRecognition.importedEligible : ReferenceRecognition.automaticEligible
            self?.recognise(result.records.filter(needsDetails), automatic: true, pdfMetadata: result.pdfMetadata)
            onImported(true)
        }, failure: { [weak self] in self?.importProgress = nil; onImported(false) }, reportImportDestination: true) { repository in
            let result = try repository.importWithResult(urls, attachingTo: target?.id, expected: target?.revision,
                                                         libraryID: library, matchingExisting: matchingExisting,
                                                         deferCitationKeys: !NetworkAccess.offline, reviewPDFImports: true) { completed in
                Task { @MainActor in
                    guard self.importID == id, let current = self.importProgress, current.completed < completed else { return }
                    self.importProgress = (completed, current.total)
                }
            }
            await receipt.store(result)
            return result.records.first?.id
        }
    }
    func recognise(_ chosen: [ReferenceRecord], automatic: Bool = false, pdfMetadata: [UUID: ReferencePDFMetadata.Extraction] = [:]) {
        guard !NetworkAccess.offline || chosen.contains(where: { $0.citationKeyPending == true }) else { return }
        if !automatic { error = nil }
        var queued = activeRecognitionIDs.union(recognitionQueue.map { $0.record.id })
        for record in chosen where ReferenceRecognition.eligible(record) && queued.insert(record.id).inserted {
            recognitionQueue.append((record, automatic, pdfMetadata[record.id]))
        }
        guard recognitionTask == nil, !recognitionQueue.isEmpty else { return }
        recognising = true; recognitionGeneration = UUID()
        let generation = recognitionGeneration, repository = repository, lookup = customRecognitionLookup
        recognitionTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let batch = self?.takeRecognition() ?? []
                guard !batch.isEmpty else { break }
                self?.metadataProgress = (0, batch.count)
                let receipt = ReferenceRecognition.Receipt()
                let pdfs = Dictionary(uniqueKeysWithValues: batch.compactMap { item in item.pdf.map { (item.record.id, $0) } })
                _ = await ReferenceRecognition.enrich(batch.map { $0.record }, repository: repository, pdfMetadata: pdfs, lookup: lookup, progress: { [weak self] completed, saved in
                    await self?.updateMetadataProgress(completed, total: batch.count, saved: saved, generation: generation)
                }, onFailure: { await receipt.fail($0) })
                guard !Task.isCancelled else { break }
                if batch.contains(where: { !$0.automatic }), let message = await receipt.failure() { self?.error = message }
            }
            guard self?.recognitionGeneration == generation else { return }
            self?.activeRecognitionIDs = []
            self?.recognising = false; self?.recognitionTask = nil; self?.metadataProgress = nil
        }
    }
    func cancelRecognition() {
        recognitionGeneration = UUID(); recognitionQueue = []; activeRecognitionIDs = []
        recognitionTask?.cancel(); recognitionTask = nil; recognising = false; metadataProgress = nil
    }
    private func updateMetadataProgress(_ completed: Int, total: Int, saved: Bool, generation: UUID) {
        guard recognitionGeneration == generation else { return }
        metadataProgress = (completed, total)
        guard saved else { return }
        if busy { reloadRequested = true }
        else { perform(preserveNotice: true, reuseUnchangedCatalogue: true) { _ in nil } }
    }
    private func takeRecognition() -> [(record: ReferenceRecord, automatic: Bool, pdf: ReferencePDFMetadata.Extraction?)] {
        let batch = recognitionQueue
        recognitionQueue = []
        activeRecognitionIDs = Set(batch.map { $0.record.id })
        return batch
    }
    func save(_ record: ReferenceRecord, existing: Bool, selectAfterSave: Bool = true, renameKey: Bool = false, onFailure: @escaping () -> Void = {}, onSaved: @escaping () -> Void = {}) {
        let library = destinationLibrary
        perform(completion: onSaved, failure: onFailure, queueIfBusy: !selectAfterSave, selectResult: selectAfterSave) { repository in
            if existing { return try repository.update(record, expected: record.revision, renameKey: renameKey).id }
            return try repository.add([record], libraryID: library).first?.id
        }
    }
    var importReviewItems: [ReferenceImportReview.Item] {
        guard !showingTrash else { return [] }
        let checking = activeRecognitionIDs.union(recognitionQueue.map { $0.record.id })
        return catalogueImportReviews.filter { item in
            !checking.contains(item.id) && (selectedLibrary == ReferenceLibrary.allID
                || item.record.library == selectedLibrary || item.record.collectionID == selectedLibrary)
        }
    }
    func applyCleanup(_ changes: [ReferenceCleanup.Change], completion: @escaping () -> Void = {}) { perform(completion: completion, selectResult: false) { try $0.applyCleanup(changes); return nil } }
    func regenerate(_ record: ReferenceRecord? = nil) {
        let rule = repository.citationKeyRule
        let library: UUID? = record?.library ?? (selectedLibrary == ReferenceLibrary.allID ? nil : selectedLibrary)
        perform { _ = try $0.regenerate(id: record?.id, expected: record?.revision, libraryID: library, rule: rule); return record?.id }
    }
    func setKeyLock(_ records: [ReferenceRecord], locked: Bool) {
        perform(selectResult: false) { try $0.setKeyLock(records, locked: locked); return nil }
    }
    func duplicate(_ record: ReferenceRecord, to library: UUID? = nil) { perform { try $0.duplicate(record.id, to: library).id } }
    func move(_ record: ReferenceRecord, to collection: UUID?) { perform { try $0.move(record.id, to: collection); return record.id } }
    func trash(_ record: ReferenceRecord, restore: Bool = false) { perform { try $0.trash(record.id, restore: restore); return nil } }
    func copy(_ record: ReferenceRecord) { copy([record]) }
    func copy(_ chosen: [ReferenceRecord]) {
        do {
            let source = try ReferenceExport.bibtex(chosen)
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(source, forType: .string)
        } catch { self.error = error.localizedDescription }
    }
    func chooseFiles(target: ReferenceRecord? = nil) {
        guard let library = importDestination(target: target) else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        panel.allowedContentTypes = target == nil ? [.pdf, UTType(filenameExtension: "bib") ?? .plainText, UTType(filenameExtension: "bibtex") ?? .plainText] : [.pdf]
        panel.message = target == nil ? "Add PDF or BibTeX files to Reference." : "Add PDFs to this reference."
        if panel.runModal() == .OK { importFiles(panel.urls, target: target, libraryID: library) }
    }
    func export(_ chosen: [ReferenceRecord]) {
        guard !chosen.isEmpty else { return }
        do {
            let source = try ReferenceExport.bibtex(chosen)
            let panel = NSSavePanel(); panel.nameFieldStringValue = "References.bib"; panel.allowedContentTypes = [UTType(filenameExtension: "bib") ?? .plainText]
            if panel.runModal() == .OK, let url = panel.url { try Data(source.utf8).write(to: url, options: .atomic) }
        } catch { self.error = error.localizedDescription }
    }
    private typealias CatalogueUpdate = (
        snapshot: (records: [ReferenceRecord], libraries: [ReferenceLibrary], hasPendingTrashCleanup: Bool),
        selection: UUID?, duplicates: [UUID: [UUID]], importReviews: [ReferenceImportReview.Item], counts: [UUID: Int], version: ReferenceRepository.Version?
    )

    private func perform(completion: @escaping () async -> Void = {}, failure: @escaping () -> Void = {}, queueIfBusy: Bool = false, selectResult: Bool = true, preserveNotice: Bool = false, reuseUnchangedCatalogue: Bool = false, reportImportDestination: Bool = false, _ operation: @escaping @Sendable (ReferenceRepository) async throws -> UUID?) {
        guard !busy else {
            if queueIfBusy {
                pendingEdits.append {
                    self.perform(completion: completion, failure: failure, queueIfBusy: true, selectResult: selectResult,
                                 preserveNotice: preserveNotice, reuseUnchangedCatalogue: reuseUnchangedCatalogue,
                                 reportImportDestination: reportImportDestination, operation)
                }
            }
            return
        }
        busy = true; error = nil
        if !preserveNotice { notice = nil }
        let repository = repository, previousVersion = loadedVersion
        let previousRecords = records, previousLibraries = libraries
        Task {
            defer { busy = false; if !pendingEdits.isEmpty { pendingEdits.removeFirst()() } else if reloadRequested { reloadRequested = false; Task { await self.reloadIfChanged() } } }
            do {
                let update = try await Task.detached(priority: .userInitiated) { () throws -> CatalogueUpdate? in
                    let selection = try await operation(repository)
                    let before = repository.version()
                    if reuseUnchangedCatalogue, selection == nil, previousVersion == before {
                        try repository.requireStorage()
                        return nil
                    }
                    let snapshot = try repository.snapshot()
                    let records = snapshot.records, libraries = snapshot.libraries
                    if before != previousVersion, !StoragePaths.isCloudFile(repository.root) {
                        let previous = ReferenceRepository.activePDFs(records: previousRecords, libraries: previousLibraries)
                        let current = ReferenceRepository.activePDFs(records: records, libraries: libraries)
                        let added = current.subtracting(previous)
                        if !added.isEmpty {
                            let sharedHashes = Set(Dictionary(grouping: current, by: \.sha256).lazy.filter { $0.value.count > 1 }.map(\.key))
                            let cloneCandidates = Set(added.lazy.filter { sharedHashes.contains($0.sha256) }.map(\.id))
                            if !cloneCandidates.isEmpty { _ = try? repository.optimisePDFs(attachmentIDs: cloneCandidates) }
                        }
                    }
                    let after = repository.version()
                    let hidden = Set(libraries.filter { $0.trashed != nil }.map(\.id))
                    let active = records.filter { !hidden.contains($0.library) && $0.collectionID.map(hidden.contains) != true }
                    var counts: [UUID: Int] = [:]
                    for record in active where record.trashed == nil {
                        counts[record.library, default: 0] += 1
                        if let collection = record.collectionID { counts[collection, default: 0] += 1 }
                    }
                    let duplicates = ReferenceDuplicates.withinLibraries(active)
                    let importReviews = ReferenceImportReview.items(active, duplicates: duplicates)
                    return (snapshot: snapshot, selection: selection, duplicates: duplicates, importReviews: importReviews,
                            counts: counts, version: before == after ? after : nil)
                }.value
                guard let result = update else { await completion(); return }
                let snapshot = result.snapshot
                if records != snapshot.records { records = snapshot.records }
                if libraries != snapshot.libraries { libraries = snapshot.libraries }
                if hasPendingTrashCleanup != snapshot.hasPendingTrashCleanup { hasPendingTrashCleanup = snapshot.hasPendingTrashCleanup }
                duplicates = result.duplicates; catalogueImportReviews = result.importReviews
                libraryCounts = result.counts; loadedVersion = result.version
                if selectedLibrary != ReferenceLibrary.allID, !activeLibraries.contains(where: { $0.id == selectedLibrary }), let first = activeLibraries.first { selectedLibrary = first.id }
                if selectResult, let id = result.selection, items.contains(where: { $0.id == id }) { selected = id; selectedIDs = [id] }
                if let selected {
                    if !items.contains(where: { $0.id == selected }) { self.selected = items.first?.id }
                } else if previousRecords.isEmpty {
                    selected = items.first?.id
                }
                let retained = selectedIDs.intersection(Set(items.map(\.id)))
                if selectedIDs != retained { selectedIDs = retained }
                if selectedIDs.isEmpty, let selected { selectedIDs.insert(selected) }
                await completion()
            } catch is ReferenceRepository.InactiveLibrary where reportImportDestination {
                showImportDestinationNotice()
                failure()
            } catch { self.error = error.localizedDescription; failure() }
        }
    }
}
