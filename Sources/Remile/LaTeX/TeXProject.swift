import SwiftUI
import PDFKit
import UniformTypeIdentifiers

@MainActor final class TeXProject: ObservableObject {
    let identity = UUID()
    lazy var liveWorkspace = OverleafOnlineWorkspace()
    lazy var sourceEditor = MarkdownEditorController()
    let collaborators = OverleafPresence()
    var keepsOverleafDrafts = false
    var lastPreviewLocation: TeXSync.PDFLocation?
    var currentPreviewLocation: (() -> TeXSync.PDFLocation?)?
    @Published var overleafReview: OverleafReviewSnapshot?
    let overleafReply = OverleafReplyDraft()
    @Published var showsAssistant = false
    @Published var canReviewChanges = false
    @Published var overleafEditingLocked = false
    var decideReviewChange: ((OverleafReviewSnapshot.Change, Bool) async throws -> Void)?
    lazy var citations = ReferenceCitationSession(context: root.path)
    lazy var review = ManuscriptReviewStore.shared(for: root)
    @Published private(set) var isDraft = false
    private var draftDirectory: URL?
    private var draftBaseline: [String: String] = [:]
    var savedDraft: ((URL) -> Void)?
    @Published private(set) var root: URL
    @Published private var connectedName: String?
    @Published private(set) var renamingProject = false
    var renameConnectedProject: ((String) async throws -> Void)?
    var displayName: String { connectedName ?? (isDraft ? "Untitled" : root.lastPathComponent) }
    var connected: Bool { !historyEnabled }
    @Published private(set) var files: [String]
    @Published private(set) var treeFiles: [String]
    @Published var treeFolders: [String] = []
    @Published private(set) var fileRevision = 0
    private var completionIndex: TeXLocalCompletion?
    var localCompletion: TeXLocalCompletion {
        if let completionIndex { return completionIndex }
        let index = TeXLocalCompletion(root: root)
        completionIndex = index
        return index
    }
    @Published private(set) var editRevision = 0
    var sharedGroups: TeXSharedGroups? {
        if let sharedEditMarks {
            return TeXSharedGroups(root: root, overleafID: sharedEditMarks.project,
                                   storage: sharedEditMarks.root, machine: sharedEditMarks.machine)
        }
        return TeXSharedGroups(root: root, overleafID: nil)
    }
    struct ReadingPosition: Codable, Equatable, Sendable {
        struct Preview: Codable, Equatable, Sendable {
            let page: Int
            let x: Double
            let y: Double
        }
        let file: String
        let tabs: [String]
        let offset: Int?
        let digest: String?
        let preview: Preview?
    }
    private var readingSnapshot: TeXSharedStore<ReadingPosition>.Snapshot?
    private var didRestorePosition = false

    func restorePosition() {
        guard let sharedGroups, !buffers.isEmpty else { return }
        let store: TeXSharedStore<ReadingPosition> = sharedGroups.topic("position")
        didRestorePosition = true
        guard let saved = try? store.refresh(local: nil), saved != readingSnapshot else { return }
        readingSnapshot = saved
        let position = saved.value
        guard pendingOpenedSource == nil, buffers[position.file] != nil else { return }
        var seen = Set<String>()
        openFiles = position.tabs.filter { buffers[$0] != nil && seen.insert($0).inserted }
        selected = position.file
        if let offset = position.offset, let digest = position.digest {
            sourceEditor.resumeCaret = (position.file, offset, digest)
        }
        if let preview = position.preview, preview.page > 0, preview.x.isFinite, preview.y.isFinite {
            lastPreviewLocation = .init(page: preview.page, x: preview.x, y: preview.y)
        }
    }

    func savePosition() {
        guard let sharedGroups, let text = buffers[selected], !overleafEditingLocked else { return }
        let store: TeXSharedStore<ReadingPosition> = sharedGroups.topic("position")
        let offset = sourceEditor.caretOffset(for: selected, source: text)
        let location = currentPreviewLocation?() ?? lastPreviewLocation
        let preview = location.map { ReadingPosition.Preview(page: $0.page, x: $0.x, y: $0.y) }
        let position = ReadingPosition(file: selected, tabs: openFiles, offset: offset,
                                       digest: offset == nil ? nil : SourceDigest.sha256(text), preview: preview)
        guard readingSnapshot?.value != position else { return }
        do { readingSnapshot = try store.save(position, expected: readingSnapshot) }
        catch { message = "Could not save reading position: " + error.localizedDescription }
    }

    var mainSnapshot: TeXSharedStore<String>.Snapshot?
    var citationSnapshot: TeXSharedStore<ReferenceCitationPreferences.Choice>.Snapshot?
    var groupSnapshot: TeXSharedGroups.Snapshot?
    @Published var collections: [TeXCollections.Group] = []
    enum NewItemKind { case file(String, collection: UUID?), folder(String), collection(UUID?), rename(String), renameCollection(UUID, String) }
    struct NewItemDraft: Identifiable {
        let id = UUID()
        let kind: NewItemKind
        var isRename: Bool { switch kind { case .rename, .renameCollection: return true; default: return false } }
        var placeholder: String { switch kind { case .file: return "File name"; case .folder: return "Folder name"; case .collection: return "Collection name"; case .rename, .renameCollection: return "New name" } }
        var symbol: String { switch kind { case .file: return "doc.text"; case .folder: return "folder"; case .collection, .renameCollection: return "square.stack.3d.up"; case .rename: return "doc.text" } }
        var initialName: String { switch kind { case .rename(let path): return (path as NSString).lastPathComponent; case .renameCollection(_, let name): return name; default: return "" } }
    }
    @Published var newItemDraft: NewItemDraft?
    @Published var newItemError: String?

    @Published var selected: String {
        didSet {
            if !openFiles.contains(selected) { openFiles.append(selected) }
            guard oldValue != selected else { return }
            if !outline.isEmpty { outline = [] }
            scheduleOutline(delay: .zero)
            restoreEditMarks(for: selected)
            refreshSharedEditMarks(for: selected)
            captureHistory(file: oldValue)
            if !navigating { rememberSource(oldValue) }
        }
    }
    private var pendingOpenedSource: String?
    func sourceRelativePath(_ url: URL) -> String? {
        let prefix = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let path = url.path
        guard path.hasPrefix(prefix) else { return nil }
        let file = String(path.dropFirst(prefix.count))
        return buffers[file] != nil || overleafEditingLocked ? file : nil
    }

    func selectOpenedSource(_ file: String) {
        sourceEditor.resumeCaret = nil
        if buffers[file] != nil { selected = file }
        else if overleafEditingLocked { pendingOpenedSource = file }
    }

    @Published private(set) var openFiles: [String] = []
    @Published var main: String {
        didSet {
            if oldValue != main {
                outputCurrent = false
                if selected == oldValue || selected == main {
                    if !outline.isEmpty { outline = [] }
                    scheduleOutline(delay: .zero)
                }
                if pdf != nil { message = "Edited · recompile" }
            }
            var choices = UserDefaults.standard.dictionary(forKey: "latex.mainDocuments") as? [String: String] ?? [:]
            choices[root.path] = main; UserDefaults.standard.set(choices, forKey: "latex.mainDocuments")
        }
    }
    @Published private(set) var buffers: [String: String]
    var isComposingSource: (() -> Bool)?

    func updateBuffer(_ file: String, to source: String?) {
        let before = buffers[file]
        guard !SourceDigest.same(before, source) else { return }
        buffers[file] = source
        buffersChanged([file]) { _ in before }
        if keepsOverleafDrafts, !importingSource, let source, let base = original[file] {
            do { try OverleafDraft.write(path: file, base: base, text: source, root: root) }
            catch { message = "Save failed: " + error.localizedDescription }
        }
    }

    private func replaceBuffers(with next: [String: String]) {
        let previous = buffers
        let changed = next.keys.filter { !SourceDigest.same(next[$0], previous[$0]) } + previous.keys.filter { next[$0] == nil }
        guard !changed.isEmpty else { return }
        buffers = next
        buffersChanged(changed) { previous[$0] }
    }

    private func buffersChanged(_ files: [String], previous: (String) -> String?) {
        editRevision += 1
        if outputCurrent { outputCurrent = false }
        if !compiling, (!log.isEmpty || pdf != nil), message != "Edited · recompile" { message = "Edited · recompile" }
        if submissionCheck, message != "Source changed · recheck" { message = "Source changed · recheck" }
        for file in files {
            bufferHashes.removeValue(forKey: file)
            pendingHistory.insert(file)
            if let after = buffers[file], let before = previous(file) {
                collaborators.edited(file, before: before, after: after)
                if var tracker = provenance[file] {
                    tracker.transition(before: before, after: after, preserveUnchanged: importingSource)
                    provenance[file] = tracker
                }
                if var tracker = sharedEditRanges[file] {
                    tracker.transition(before: before, after: after, preserveUnchanged: importingSource)
                    sharedEditRanges[file] = tracker
                }
                updateEditRanges(for: file)
            } else if buffers[file] == nil {
                provenance[file] = nil
                sharedEditRanges[file] = nil
                externalEdits[file] = nil
                inspectedEditMarks.remove(file)
            }
        }
        scheduleHistory()
        scheduleSourceAutosave()
        outlineIndex.invalidate(files)
        scheduleOutline()
    }
    @Published private(set) var externalEdits: [String: [NSRange]] = [:]
    private var provenance: [String: EditorProvenance.Tracker] = [:]
    private let editMarkStore: EditorEditMarks.Store
    private let sharedEditMarks: EditorEditMarks.Shared?
    private var sharedEditRanges: [String: EditorProvenance.Tracker] = [:]
    private var inspectedEditMarks = Set<String>()
    private var importingSource = false
    private var pendingHistory = Set<String>()
    @Published var outline: [TeXOutlineItem] = []
    @Published var setupNeeded = false
    @Published var compileFailed = false
    @Published var setupIssue: TeXSetupIssue?
    @Published private(set) var alternateTeX: TeXInstallation?
    var editSource: ((String, String, String, String, Bool) -> Bool)?
    private var outlineTask: Task<Void, Never>?
    private var outlineIndex = TeXOutlineItem.Index()
    @Published var revisions: [TeXHistory.Revision] = []
    @Published var showsHistory = false
    struct SourceVisit {
        let file: String
        let position: MarkdownEditorController.DocumentPosition?
    }
    @Published private(set) var backFiles: [SourceVisit] = []
    @Published private(set) var forwardFiles: [SourceVisit] = []
    var renamedRoot: ((URL, URL) -> Void)?
    private var navigating = false
    private var historyTask: Task<Void, Never>?
    private var sourceSaveTask: Task<Void, Never>?
    let submission = TeXSubmissionCheck()
    @Published var showsSubmission = false
    @Published var compiling = false
    @Published private(set) var submissionCheck = false
    @Published private(set) var outputCurrent = false
    @Published var log = ""
    @Published var message: String?
    @Published private(set) var sourceSaveError: String?
    @Published var pdf: PDFDocument?
    private var hasCompletedPreview = false
    @Published var showsLog = false
    @Published private(set) var diagnosticPanel = TeXDiagnostics.Panel(ordered: [])
    var diagnostics: [TeXDiagnostic] {
        get { diagnosticPanel.entries }
        set { diagnosticPanel = .init(ordered: TeXDiagnostics.prioritised(newValue)) }
    }
    @Published var pdfJump: PDFJump?
    @Published var sourceJump: SourceJump?
    private var diagnosticSource: URL?
    private var diagnosticRevision: (Int, Int, String)?
    var diagnosticsAreStale: Bool {
        diagnosticRevision.map { $0 != (editRevision, fileRevision, main) } ?? false
    }
    @Published var syncing = false
    struct PDFJump { let id = UUID(); let location: TeXSync.PDFLocation; var restoring = false }
    struct SourceJump {
        enum Highlight { case comment, change }
        let id = UUID()
        let location: TeXSync.SourceLocation
        var marksLine = true
        var highlight: Highlight? = nil
        var synchronizing = false
        var restore: MarkdownEditorController.DocumentPosition? = nil
    }
    private(set) var build: TeXBuild?
    private(set) var compileID = UUID()
    private var syncTask: Task<Void, Never>?
    private var original: [String: String]
    private var bufferHashes: [String: String] = [:]
    var cachedSourceHashCount: Int { bufferHashes.count }
    /// Shared by review and CLI readers. Edits invalidate only the files that changed.
    var sourceHashes: [String: String] {
        for (file, source) in buffers where bufferHashes[file] == nil { bufferHashes[file] = SourceDigest.sha256(source) }
        return bufferHashes
    }
    private var cachedBuild: URL?
    private var previewCache: TeXCompileJob.Preview?
    private var job: TeXCompileJob?
    private var task: Task<Void, Never>?
    private let historyEnabled: Bool
    private let autosavesSource: Bool
    init(_ root: URL, historyEnabled: Bool = true, displayName: String? = nil, draft: Bool = false,
         editMarkStore: EditorEditMarks.Store = .local, sharedEditMarks: EditorEditMarks.Shared? = nil,
         waitForOverleaf: Bool = false, autosavesSource: Bool = false,
         fileCommandSnapshot: SourceSnapshot? = nil, loadFileCommandMetadata: Bool = false) throws {
        self.editMarkStore = editMarkStore
        self.sharedEditMarks = sharedEditMarks
        self.historyEnabled = historyEnabled; connectedName = displayName; isDraft = draft; draftDirectory = draft ? root : nil
        self.autosavesSource = autosavesSource
        let root = root.standardizedFileURL
        self.root = root
        if waitForOverleaf {
            overleafEditingLocked = true
            files = []; treeFiles = []; buffers = [:]; original = [:]; main = ""; selected = ""
            return
        }
        let snapshot = try fileCommandSnapshot ?? Self.readSourceSnapshot(root)
        let initial = snapshot.main
        draftBaseline = draft ? snapshot.buffers : [:]
        treeFiles = snapshot.treeFiles; files = snapshot.files
        if fileCommandSnapshot != nil {
            let machine = UserDefaults.standard.string(forKey: StorageLocation.machinePreference) ?? "file-command"
            let shared = loadFileCommandMetadata ? TeXSharedGroups(root: root, overleafID: nil, machine: machine) : nil
            let mainStore: TeXSharedStore<String>? = shared?.topic("main")
            let mainState = try mainStore?.refresh(local: nil)
            let mainFile = mainState?.value
            let groups = try shared?.refresh(local: [])
            buffers = snapshot.buffers; original = snapshot.buffers
            let chosenMain = mainFile.flatMap { snapshot.buffers[$0] == nil ? nil : $0 } ?? initial
            main = chosenMain; selected = chosenMain
            treeFolders = snapshot.treeFolders
            mainSnapshot = mainState; groupSnapshot = groups
            collections = groups?.value ?? snapshot.collections
            if loadFileCommandMetadata { revisions = TeXHistory.read(root) }
            return
        }
        buffers = snapshot.buffers; original = snapshot.buffers; main = initial; selected = initial
        refreshProjectChoices()
        selected = main
        openFiles = [main]
        treeFolders = snapshot.treeFolders
        collections = snapshot.collections
        revisions = historyEnabled ? TeXHistory.read(root) : []; outline = outlineIndex.outline(snapshot.buffers, main: main); captureHistory(file: main)
        restoreEditMarks(for: main)
        refreshSharedEditMarks(for: main)
        restorePosition()
    }

    struct SourceSnapshot: Sendable {
        let root: URL
        let treeFiles: [String]
        let treeFolders: [String]
        let files: [String]
        let buffers: [String: String]
        let main: String
        let collections: [TeXCollections.Group]
    }

    nonisolated static func readSourceSnapshot(_ root: URL) throws -> SourceSnapshot {
        var sources: [String: String] = [:]
        let (paths, folders) = try TeXFileSystem.snapshot(root) { url, relative, size in
            try Task.checkCancellation()
            guard OverleafSourceFiles.source(relative) else { return }
            guard (size ?? 0) <= 4_000_000 else { throw CocoaError(.fileReadTooLarge) }
            let data = try Data(contentsOf: url)
            guard data.count <= 4_000_000, sources.count < 2000, let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadTooLarge) }
            sources[relative] = text
        }
        let saved = (UserDefaults.standard.dictionary(forKey: "latex.mainDocuments") as? [String: String])?[root.path]
        guard let initial = TeXMainDocument.choose(sources: sources, saved: saved) else { throw TeXFileSystem.Failure(errorDescription: "Add a .tex file to open this project.") }
        return .init(root: root, treeFiles: paths, treeFolders: folders, files: sources.keys.sorted(),
                     buffers: sources, main: initial, collections: TeXCollections.read(root))
    }
    deinit { task?.cancel(); job?.stop(); outlineTask?.cancel(); historyTask?.cancel(); sourceSaveTask?.cancel(); syncTask?.cancel(); TeXCache.discard(cachedBuild); if let draftDirectory { try? FileManager.default.removeItem(at: draftDirectory) } }
    var draftChanged: Bool { isDraft && (!SourceDigest.same(buffers, draftBaseline) || Set(treeFiles) != Set(draftBaseline.keys) || connectedName != nil) }
    var dirty: Bool { !SourceDigest.same(buffers, original) || draftChanged }
    var savedBuffers: [String: String] { original }
    struct LiveFileInstall: Sendable {
        let root: URL
        let editRevision: Int
        let fileRevision: Int
        let expectedDisk: [String: Data]
        let result: [String: Data]
        let paths: Set<String>
        let moved: [String: String]
        let matchesRemote: Bool
        let recoveredDrafts: [OverleafDraft.Recovery]
    }

    /// Build a validated immutable plan off-main. The editor must still match its captured revisions at install.
    nonisolated static func prepareLiveInstall(root: URL, buffers: [String: String], editRevision: Int, fileRevision: Int,
                                               base: [String: Data], result: [String: Data], head: String,
                                               saved: [String: String]? = nil) throws -> LiveFileInstall {
        let disk = try OverleafSourceFiles.scan(root)
        var current = disk
        for (path, text) in buffers {
            guard disk[path] != nil else {
                if saved?[path] != nil, !SourceDigest.same(saved?[path], text) { throw OverleafSourceFiles.Failure.stale }
                continue
            }
            let bytes = Data(text.utf8)
            if let original = saved?[path] {
                let expected = Data(original.utf8)
                if disk[path] != expected {
                    if bytes == expected { continue }
                    guard let diskText = disk[path].flatMap({ String(data: $0, encoding: .utf8) }) else {
                        throw OverleafSourceFiles.Failure.stale
                    }
                    current[path] = Data(try OverleafSourceText.merge(base: original, local: text, remote: diskText).utf8)
                    continue
                }
            }
            current[path] = bytes
        }
        guard try OverleafGit.head(root) == head else { throw OverleafGitSync.ReviewRequired("Git history changed during sync. Review changes.") }
        var recoveredDrafts: [OverleafDraft.Recovery] = []
        let merged = try OverleafGitSync.reconcile(base: base, current: current, result: result) { path, text in
            recoveredDrafts.append(try OverleafDraft.keepRecoveryCopy(path: path, text: text, root: root))
        }
        let touched = Set(current.keys).union(merged.keys).filter { path in
            if current[path] != merged[path] { return true }
            guard let text = buffers[path], let bytes = merged[path] else { return false }
            return !text.utf8.elementsEqual(bytes)
        }
        return .init(root: root, editRevision: editRevision, fileRevision: fileRevision,
                     expectedDisk: disk.filter { touched.contains($0.key) }, result: merged, paths: Set(touched),
                     moved: OverleafGitSync.exactSourceRenames(base: current, changed: merged),
                     matchesRemote: merged == result, recoveredDrafts: recoveredDrafts)
    }
    /// Apply only a current plan and recheck the disk immediately before each write.
    func savedSource(_ path: String) -> String? { original[path] }

    func installLiveSource(_ file: String, expected: String, text: String, expectedDisk: String) throws {
        guard buffers[file]?.utf8.elementsEqual(expected.utf8) == true, treeFiles.contains(file) else {
            throw OverleafSource.Failure.staleDraft
        }
        try OverleafSource.validate(text)
        let url = try TeXFileSystem.url(file, root: root)
        guard url.resolvingSymlinksInPath() == url.standardizedFileURL, let disk = try liveDiskContents(at: url),
              disk == Data(expectedDisk.utf8) || disk == Data(expected.utf8) else { throw OverleafSource.Failure.staleDraft }
        if disk != Data(text.utf8) { try Data(text.utf8).write(to: url, options: .atomic) }
        if !expected.utf8.elementsEqual(text.utf8) {
            importingSource = true
            updateBuffer(file, to: text)
            importingSource = false
        }
        original[file] = text
        saveEditMarks(for: file, text: text)
        if file == selected { refreshSharedEditMarks(for: file) }
    }

    func installLiveFiles(_ plan: LiveFileInstall, addedFolders: Set<String> = [], removedFolders: Set<String> = []) throws {
        let expectedDisk = plan.expectedDisk, result = plan.result, paths = plan.paths
        let moved = plan.moved
        let textOnly = addedFolders.isEmpty && removedFolders.isEmpty && paths.allSatisfy { buffers[$0] != nil && result[$0] != nil && OverleafSourceFiles.source($0) }
        guard root.standardizedFileURL.path == plan.root.standardizedFileURL.path, editRevision == plan.editRevision, fileRevision == plan.fileRevision,
              !compiling || textOnly else { throw OverleafSourceFiles.Failure.stale }
        guard !paths.isEmpty || !addedFolders.isEmpty || !removedFolders.isEmpty else { return }
        guard isComposingSource?() != true else { throw OverleafSourceFiles.Failure.stale }
        let moveDestinations = Set(moved.values)
        for path in paths {
            guard OverleafSourceFiles.validPath(path) else { throw OverleafSourceFiles.Failure.invalid }
            if let bytes = result[path], OverleafSourceFiles.source(path) {
                let limit = moveDestinations.contains(path) ? OverleafDraft.textLimit : OverleafSource.textLimit
                guard bytes.count <= limit, String(data: bytes, encoding: .utf8) != nil else { throw OverleafSourceFiles.Failure.invalid }
            }
            let url = try TeXFileSystem.url(path, root: root)
            guard try liveDiskContents(at: url) == expectedDisk[path] else { throw OverleafSourceFiles.Failure.stale }
        }
        var installed: [String] = [], created: [URL] = [], removed: [URL] = []
        let snapshot: (paths: [String], folders: [String])
        do {
            for path in paths.sorted() {
                let url = try TeXFileSystem.url(path, root: root)
                guard try liveDiskContents(at: url) == expectedDisk[path] else { throw OverleafSourceFiles.Failure.stale }
                if let bytes = result[path] {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try bytes.write(to: url, options: .atomic)
                } else if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                installed.append(path)
            }
            for path in addedFolders.sorted() {
                let folder = try TeXFileSystem.url(path, root: root)
                if !FileManager.default.fileExists(atPath: folder.path) {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    created.append(folder)
                }
            }
            for path in removedFolders.sorted(by: >) {
                let folder = try TeXFileSystem.url(path, root: root)
                let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isDirectory == true, values?.isSymbolicLink != true,
                   try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty {
                    try FileManager.default.removeItem(at: folder)
                    removed.append(folder)
                }
            }
            snapshot = textOnly ? (treeFiles, treeFolders) : try TeXFileSystem.snapshot(root)
        } catch {
            for folder in removed.reversed() { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            for path in installed {
                guard let url = try? TeXFileSystem.url(path, root: root) else { continue }
                do { guard try liveDiskContents(at: url) == result[path] else { continue } }
                catch { continue }
                if let bytes = expectedDisk[path] { try? bytes.write(to: url, options: .atomic) }
                else { try? FileManager.default.removeItem(at: url) }
            }
            for folder in created.reversed() where (try? FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty) == true {
                try? FileManager.default.removeItem(at: folder)
            }
            throw error
        }
        for (source, destination) in moved where OverleafSourceFiles.source(source) {
            editMarkStore.move(from: root.appendingPathComponent(source), to: root.appendingPathComponent(destination))
            sharedEditMarks?.move(from: source, to: destination)
            sharedEditRanges[destination] = sharedEditRanges[source]
            if let tracker = provenance[source] {
                provenance[destination] = tracker
                inspectedEditMarks.insert(destination)
            }
            updateEditRanges(for: destination)
        }
        importingSource = true
        for path in paths {
            if OverleafSourceFiles.source(path), let bytes = result[path], let text = String(data: bytes, encoding: .utf8) {
                updateBuffer(path, to: text); original[path] = text
                saveEditMarks(for: path, text: text)
            } else {
                updateBuffer(path, to: nil); original[path] = nil; pendingHistory.remove(path)
                if OverleafSourceFiles.source(path), moved[path] == nil {
                    editMarkStore.remove(for: root.appendingPathComponent(path))
                    sharedEditMarks?.remove(path)
                }
            }
        }
        importingSource = false
        if keepsOverleafDrafts {
            for path in paths { try? OverleafDraft.remove(path, root: root) }
        }
        (treeFiles, treeFolders) = snapshot
        let visiblePaths = Set(treeFiles)
        for path in buffers.keys where !visiblePaths.contains(path) {
            updateBuffer(path, to: nil)
            original[path] = nil
        }
        for path in treeFiles where buffers[path] == nil && OverleafSourceFiles.source(path) {
            if let bytes = result[path], let text = String(data: bytes, encoding: .utf8), bytes.count <= OverleafSource.textLimit { updateBuffer(path, to: text); original[path] = text }
        }
        files = buffers.keys.sorted()
        openFiles = openFiles.map { moved[$0] ?? $0 }
        remapVisits { moved[$0] ?? $0 }
        if let destination = moved[main] { main = destination }
        if let destination = moved[selected] {
            navigating = true; selected = destination; navigating = false
        }
        if buffers[main] == nil, let replacement = TeXMainDocument.choose(sources: buffers, saved: nil) { main = replacement }
        if !treeFiles.contains(selected) { selected = main }
        refreshSharedEditMarks(for: selected)
        openFiles.removeAll { !treeFiles.contains($0) }
        build = nil; outputCurrent = false; fileRevision += 1
    }

    private func liveDiskContents(at url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard values.isSymbolicLink != true, values.isRegularFile == true,
              (values.fileSize ?? Int.max) <= OverleafSourceFiles.fileLimit else { throw OverleafSourceFiles.Failure.stale }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    func attachmentContentsChanged() {
        build = nil; outputCurrent = false; fileRevision += 1
    }

    var source: Binding<String> {
        Binding(get: { self.buffers[self.selected] ?? "" }, set: { source in
            let file = self.selected
            if !self.overleafEditingLocked, self.buffers[file] != nil { self.updateBuffer(file, to: source) }
        })
    }
    /// Reconcile files placed on disk outside the editor while retaining open buffers.
    func refreshFileTree() async throws {
        let root = root, revision = fileRevision, known = Set(buffers.keys)
        let worker = Task.detached(priority: .utility) {
            var candidates = Set<String>()
            var added: [String: String] = [:]
            let (paths, folders) = try TeXFileSystem.snapshot(root) { _, path, size in
                guard !known.contains(path), OverleafSourceFiles.source(path), known.count < 2000,
                      (size ?? Int.max) <= 4_000_000 else { return }
                candidates.insert(path)
            }
            for path in paths where candidates.contains(path) {
                try Task.checkCancellation()
                guard known.count + added.count < 2000 else { break }
                let url = try TeXFileSystem.url(path, root: root)
                if let bytes = try? Data(contentsOf: url), bytes.count <= 4_000_000,
                   let text = String(data: bytes, encoding: .utf8) { added[path] = text }
            }
            return (paths, folders, added)
        }
        let snapshot = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        guard self.root == root, fileRevision == revision else { return }
        let (paths, folders, added) = snapshot
        let onDisk = Set(paths)
        var next = buffers
        for path in files where path != main && !onDisk.contains(path) && SourceDigest.same(next[path], original[path]) {
            next[path] = nil; original[path] = nil
        }
        for (path, text) in added where next[path] == nil { next[path] = text; original[path] = text }
        let visible = onDisk.union(next.keys).sorted()
        guard visible != treeFiles || folders != treeFolders || !SourceDigest.same(next, buffers) else { return }
        if visible != treeFiles { treeFiles = visible }
        if folders != treeFolders { treeFolders = folders }
        if !SourceDigest.same(next, buffers) {
            let sources = next.keys.sorted()
            if files != sources { files = sources }
            replaceBuffers(with: next)
        }
        let available = Set(visible).union(folders)
        if !available.contains(selected) { selected = main }
        openFiles.removeAll { !available.contains($0) }
        backFiles.removeAll { !available.contains($0.file) }; forwardFiles.removeAll { !available.contains($0.file) }
        build = nil; outputCurrent = false; fileRevision += 1
    }
    /// Refresh reviewed disk contents without replacing the editor or its document identity.
    func reloadReviewedFiles(discardUnsaved: Bool = false, snapshot prepared: SourceSnapshot? = nil) throws {
        guard discardUnsaved || !dirty else { throw TeXFileSystem.Failure(errorDescription: "The source changed during review. Your unsaved edits were kept. Check changes again.") }
        let snapshot = try prepared ?? Self.readSourceSnapshot(root)
        guard snapshot.root == root else { throw CancellationError() }
        let selectedBefore = selected
        let trackedChanges = provenance.keys.filter { buffers[$0] != snapshot.buffers[$0] }
        treeFiles = snapshot.treeFiles; treeFolders = snapshot.treeFolders; files = snapshot.files
        importingSource = true
        replaceBuffers(with: snapshot.buffers); original = snapshot.buffers
        importingSource = false
        for file in trackedChanges {
            if let text = buffers[file] { saveEditMarks(for: file, text: text) }
            else { editMarkStore.remove(for: root.appendingPathComponent(file)) }
        }
        refreshSharedEditMarks(for: selected)
        if buffers[main] == nil { main = snapshot.main }
        refreshProjectChoices()
        if !treeFiles.contains(selectedBefore) { selected = main }
        if !didRestorePosition { restorePosition() }
        if let source = pendingOpenedSource {
            pendingOpenedSource = nil
            if buffers[source] != nil { selected = source }
        }
        openFiles.removeAll { !treeFiles.contains($0) }
        backFiles.removeAll { !treeFiles.contains($0.file) }; forwardFiles.removeAll { !treeFiles.contains($0.file) }
        if groupSnapshot == nil { collections = snapshot.collections }
        citations.invalidate()
        build = nil; outputCurrent = false; fileRevision += 1
    }
    @discardableResult func save() -> Bool {
        guard isDraft else { return saveWorkingCopy() }
        let panel = NSSavePanel(); panel.title = "Save LaTeX project"; panel.prompt = "Save"
        panel.nameFieldStringValue = displayName; panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return false }
        return saveDraft(to: destination)
    }
    @discardableResult func saveDraft(to destination: URL) -> Bool {
        guard isDraft, !compiling, !destination.standardizedFileURL.path.hasPrefix(root.path + "/"), saveWorkingCopy() else { return false }
        let old = root
        do {
            try FileManager.default.copyItem(at: old, to: destination)
            do { try review.relocate(to: destination) }
            catch { try? FileManager.default.removeItem(at: destination); throw error }
            citations.release(); citations = ReferenceCitationSession(context: destination.path)
            root = destination.standardizedFileURL
            groupSnapshot = nil; mainSnapshot = nil; citationSnapshot = nil; readingSnapshot = nil
            try? TeXCollections.write(collections, root: root)
            isDraft = false; draftDirectory = nil; draftBaseline = [:]; connectedName = nil
            for file in provenance.keys { if let text = original[file] { saveEditMarks(for: file, text: text) } }
            try? FileManager.default.removeItem(at: old)
            savedDraft?(root); message = nil; return true
        } catch { message = "Save failed: " + error.localizedDescription; return false }
    }
    @discardableResult private func saveWorkingCopy(automatic: Bool = false) -> Bool {
        do {
            let changed = files.filter { !SourceDigest.same(buffers[$0], original[$0]) }
            let staged = try changed.map { file -> (String, String) in
                guard let source = buffers[file] else { throw CocoaError(.fileNoSuchFile) }
                return (file, source)
            }
            for file in changed { captureHistory(file: file, automatic: automatic) }
            for file in changed { try validateSavedSource(file, at: root.appendingPathComponent(file)) }
            for (file, source) in staged {
                try StorageFileAccess.replace(root.appendingPathComponent(file), with: Data(source.utf8)) {
                    try validateSavedSource(file, at: $0)
                }
                original[file] = source
                if keepsOverleafDrafts { try? OverleafDraft.remove(file, root: root) }
                saveEditMarks(for: file, text: source)
            }
            sourceSaveError = nil
            if !automatic { message = nil }
            return true
        } catch {
            let detail = "Save failed. " + error.localizedDescription
            if autosavesSource && !isDraft { sourceSaveError = detail }
            if !automatic || !autosavesSource || isDraft { message = detail }
            return false
        }
    }

    private func validateSavedSource(_ file: String, at url: URL) throws {
        guard try SourceDigest.same(String(contentsOf: url, encoding: .utf8), original[file]) else {
            throw TeXFileSystem.Failure(errorDescription: "“\(file)” changed outside remile. Your edits are still open.")
        }
    }

    private func scheduleSourceAutosave() {
        guard autosavesSource, !isDraft, !keepsOverleafDrafts, !importingSource, sourceSaveTask == nil else { return }
        sourceSaveTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(1)); try Task.checkCancellation() } catch { return }
            guard let self else { return }
            self.sourceSaveTask = nil
            if !self.dirty { self.sourceSaveError = nil }
            else if self.isComposingSource?() == true { self.scheduleSourceAutosave() }
            else if self.sourceSaveError == nil { self.saveWorkingCopy(automatic: true) }
        }
    }

    func confirmLeaving(in window: NSWindow? = nil, prepareOnly: Bool = false) -> Bool {
        for file in pendingHistory { captureHistory(file: file) }; historyTask?.cancel(); historyTask = nil
        sourceSaveTask?.cancel(); sourceSaveTask = nil
        if autosavesSource, !isDraft, !keepsOverleafDrafts, dirty, sourceSaveError == nil, isComposingSource?() != true {
            saveWorkingCopy(automatic: true)
        }
        if dirty {
            if keepsOverleafDrafts {
                guard save() else { return false }
            } else {
                switch RemileSaveDecision.run(document: displayName, in: window) {
                case .save: guard save() else { return false }
                case .discard: break
                case .cancel: return false
                }
            }
        }
        if !prepareOnly { finishLeaving() }
        return true
    }

    func finishLeaving() {
        syncTask?.cancel(); stop()
        if !keepsOverleafDrafts { discardDraft() }
    }
    private func discardDraft() {
        guard let draftDirectory else { return }
        try? FileManager.default.removeItem(at: draftDirectory); self.draftDirectory = nil
    }
    func retryWithAlternateTeX() {
        guard let alternateTeX else { return }
        compile(alternate: alternateTeX)
    }
    func compile(output: URL? = nil, scratch: Bool = false, submissionCheck: Bool = false, alternate: TeXInstallation? = nil, usageReview: Bool = false) {
        guard !overleafEditingLocked, !compiling else { return }
        alternateTeX = nil
        var selectedConfiguration = TeXConfiguration.current
        if let alternate { selectedConfiguration.directory = alternate.directory.path }
        let configuration = selectedConfiguration
        self.submissionCheck = submissionCheck
        outputCurrent = false
        diagnosticRevision = (editRevision, fileRevision, main)
        if !configuration.missingTools(buffers: buffers, submissionCheck: submissionCheck).isEmpty {
            setupIssue = nil; setupNeeded = false; compileFailed = true; showsLog = submissionCheck || pdf == nil; showsHistory = false
            log = ""; message = "TeX tools are missing."
            diagnostics = [TeXDiagnostic(id: 0, severity: .error, message: message!, file: nil, line: nil)]
            return
        }
        setupIssue = nil; setupNeeded = false; compileFailed = false
        compileID = UUID(); let id = compileID
        let job = TeXCompileJob { [weak self] output in
            Task { @MainActor [weak self] in guard let self, self.compileID == id, self.compiling else { return }; self.log = output }
        }
        self.job = job; compiling = true; message = nil; log = ""; diagnostics = []
        let root = root, main = main
        let destination = output ?? TeXCache.allocate("LaTeX")
        let managed = output == nil
        diagnosticSource = destination.appendingPathComponent("Source", isDirectory: true)
        task = Task { @MainActor [weak self] in
            var retained = false
            defer { if managed && !retained { TeXCache.discard(destination) } }
            do {
                try await self?.refreshFileTree()
                guard let buffers = self?.buffers, let filesRevision = self?.fileRevision, self?.compileID == id else { return }
                if let self { self.diagnosticRevision = (self.editRevision, self.fileRevision, main) }
                let previous = self?.previewCache
                let (result, issue, alternative, panel) = try await Task.detached {
                    let result = try job.run(root: root, main: main, buffers: buffers, configuration: configuration, output: destination, scratch: scratch, submissionCheck: submissionCheck, usageReview: usageReview, incremental: managed, previous: previous)
                    let issue = result.pdf == nil ? TeXSetupIssue.detect(result.log) : nil
                    let alternative = !submissionCheck && alternate == nil && managed && !scratch ? issue.flatMap {
                        job.alternative(for: $0.files, configuration: configuration, buffers: buffers)
                    } : nil
                    let findings = TeXDiagnostics.parse(result.log) + result.labelFindings
                    let ordered = TeXDiagnostics.assessed(findings, main: main, source: buffers[main] ?? "")
                    return (result, issue, alternative, TeXDiagnostics.Panel(ordered: ordered))
                }.value
                guard let self, self.compileID == id else { return }
                self.log = result.log
                self.diagnosticPanel = panel
                let complete = result.success && panel.primaryError == nil
                var updatedPreview = false
                if complete || !self.hasCompletedPreview || self.pdf == nil,
                   let data = result.pdf, let document = PDFDocument(data: data), document.pageCount > 0 {
                    let sameFiles = self.fileRevision == filesRevision && self.root == root
                    self.outputCurrent = complete && sameFiles && SourceDigest.same(self.buffers, buffers) && self.main == main
                    self.hasCompletedPreview = complete
                    let folder = result.preview?.output ?? destination
                    let reused = folder == self.cachedBuild
                    if !reused || self.pdf == nil { self.pdf = document }
                    updatedPreview = true
                    if !reused {
                        TeXCache.discard(self.cachedBuild)
                        self.cachedBuild = managed ? destination : nil
                        retained = managed
                    }
                    self.previewCache = complete ? result.preview : nil
                    let source = folder.appendingPathComponent("Source")
                    self.diagnosticSource = source
                    self.build = sameFiles ? TeXBuild(pdf: result.output, source: source, executable: URL(fileURLWithPath: configuration.directory).appendingPathComponent("synctex"), buffers: buffers, main: main) : nil
                }
                if complete && updatedPreview {
                    self.message = self.outputCurrent ? nil : "Edited · recompile"
                    self.showsLog = submissionCheck; self.showsHistory = false
                    if submissionCheck { self.message = self.outputCurrent ? "Submission check passed" : "Source changed · recheck" }
                } else {
                    self.message = submissionCheck ? "Submission check failed" : "Compilation failed"; self.showsLog = submissionCheck || self.pdf == nil
                    self.setupIssue = issue; self.alternateTeX = alternative
                    self.setupNeeded = false; self.showsHistory = false; self.compileFailed = true
                }
            } catch {
                if let self, self.compileID == id {
                    self.message = error is CancellationError ? "Compilation stopped" : error.localizedDescription
                    let captured = (try? String(contentsOf: destination.appendingPathComponent("compiler.log"), encoding: .utf8)) ?? ""
                    self.log = String((captured + "\n" + (self.message ?? "Compilation failed")).suffix(150000))
                    self.diagnosticPanel = .init(ordered: TeXDiagnostics.assessed(TeXDiagnostics.parse(self.log), main: main, source: buffers[main] ?? ""))
                    if !(error is CancellationError) { self.showsLog = submissionCheck || self.pdf == nil; self.setupIssue = TeXSetupIssue.detect(self.log); self.setupNeeded = false; self.showsHistory = false; self.compileFailed = true }
                }
            }
            self?.compiling = false; self?.job = nil
        }
    }
    func compareSubmission(mode: TeXSubmissionComparison.Mode = .submission, anonymousReview: Bool = false) {
        guard !compiling else { return }
        if mode == .copy {
            guard submission.isCurrent(for: self), submission.rows[0].canEmbed else { return }
        }
        showsSubmission = true; compiling = true
        submission.start(project: self, mode: mode, anonymousReview: anonymousReview) { [weak self] in self?.compiling = false }
    }
    /// Closing a workspace must release previews even if a presentation temporarily retains its model.
    func releaseWorkspaceResources() {
        releaseEditorAssistance()
        compileID = UUID(); task?.cancel(); job?.stop(); submission.stop()
        outlineTask?.cancel(); historyTask?.cancel(); historyTask = nil; sourceSaveTask?.cancel(); sourceSaveTask = nil; syncTask?.cancel()
        pdf = nil; hasCompletedPreview = false; build = nil; diagnosticSource = nil
        TeXCache.discard(cachedBuild); cachedBuild = nil; previewCache = nil
        editSource = nil; compiling = false; syncing = false
    }
    func releaseEditorAssistance() {
        sourceEditor.suspend()
        completionIndex = nil
        citations.release()
    }
    func stop() { job?.stop(); submission.stop() }
    func visit(file: String, line: Int = 0) {
        visit(SourceJump(location: .init(file: file, line: line)))
    }

    func visit(_ jump: SourceJump) {
        guard buffers[jump.location.file] != nil, isComposingSource?() != true else { return }
        if selected == jump.location.file { rememberSource(selected) }
        else { selected = jump.location.file }
        sourceJump = jump
    }

    private func rememberSource(_ file: String) {
        let position = sourceEditor.position(in: file)
        if backFiles.count >= 100 { backFiles.removeFirst() }
        backFiles.append(SourceVisit(file: file, position: position))
        forwardFiles.removeAll()
    }

    private func remapVisits(_ path: (String) -> String) {
        func mapped(_ visit: SourceVisit) -> SourceVisit {
            SourceVisit(file: path(visit.file), position: visit.position)
        }
        backFiles = backFiles.map(mapped)
        forwardFiles = forwardFiles.map(mapped)
    }

    func goBack() {
        guard isComposingSource?() != true, let visit = backFiles.popLast() else { return }
        forwardFiles.append(SourceVisit(file: selected, position: sourceEditor.position(in: selected)))
        restoreVisit(visit)
    }
    func goForward() {
        guard isComposingSource?() != true, let visit = forwardFiles.popLast() else { return }
        backFiles.append(SourceVisit(file: selected, position: sourceEditor.position(in: selected)))
        restoreVisit(visit)
    }

    private func restoreVisit(_ visit: SourceVisit) {
        navigating = true
        selected = visit.file
        navigating = false
        if let position = visit.position, buffers[visit.file] != nil {
            sourceJump = SourceJump(location: .init(file: visit.file, line: 0), restore: position)
        }
    }
    private func scheduleOutline(delay: Duration = .milliseconds(350)) {
        outlineTask?.cancel()
        outlineTask = Task { @MainActor [weak self] in
            if delay > .zero {
                do { try await Task.sleep(for: delay) } catch { return }
            }
            guard !Task.isCancelled, let self else { return }
            let selected = self.selected, includes = self.selected == self.main
            let sources = self.buffers, revision = self.editRevision
            let index = self.outlineIndex
            let worker = Task.detached {
                var next = index
                let outline = next.outline(sources, main: selected, includes: includes)
                return (outline, next)
            }
            let (outline, next) = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, self.selected == selected, (self.main == selected) == includes,
                  self.editRevision == revision else { return }
            self.outlineIndex = next
            if self.outline != outline { self.outline = outline }
        }
    }
    private func scheduleHistory() {
        // The live workspace saves the working copy between Git operations.
        guard !keepsOverleafDrafts else { return }
        if !historyEnabled || isDraft {
            guard isDraft || !autosavesSource else { return }
            // Keep one pending save while typing, including during Git I/O.
            // A quiet-period debounce could leave a long session only in RAM.
            guard historyTask == nil else { return }
            historyTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(1000)); try Task.checkCancellation() } catch { return }
                guard let self else { return }; self.historyTask = nil
                guard self.dirty else { return }; _ = self.isDraft ? self.saveWorkingCopy() : self.save()
            }
            return
        }
        guard historyTask == nil else { return }
        historyTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(TeXHistory.intervalMinutes * 60)) } catch { return }
            guard let self else { return }; self.historyTask = nil
            let pending = self.pendingHistory
            for file in pending { self.captureHistory(file: file, automatic: true) }
        }
    }
    func captureHistory(file: String, marker: String? = nil, automatic: Bool = false) {
        guard historyEnabled, !isDraft else { pendingHistory.remove(file); return }
        guard let source = buffers[file] else { return }
        if automatic, let last = revisions.first(where: { $0.file == file }), !TeXHistory.substantial(last.source, source), Date().timeIntervalSince(last.date) < 900 { return }
        pendingHistory.remove(file)
        do { if let revision = try TeXHistory.record(root: root, file: file, source: source, marker: marker, previous: revisions) { revisions.insert(revision, at: 0); revisions = TeXHistory.retained(revisions) } }
        catch { message = "Unable to save local history." }
    }
    func markExternalEdit(file: String, before: String, after: String) {
        guard before != after else { return }
        var tracker = provenance[file] ?? EditorProvenance.Tracker()
        tracker.mark(before: before, after: after); provenance[file] = tracker
        updateEditRanges(for: file)
    }
    func editRanges(in file: String) -> [NSRange] {
        restoreEditMarks(for: file)
        refreshSharedEditMarks(for: file)
        return externalEdits[file] ?? []
    }
    private func restoreEditMarks(for file: String) {
        guard !isDraft, provenance[file] == nil, let text = buffers[file], inspectedEditMarks.insert(file).inserted else { return }
        let url = root.appendingPathComponent(file)
        guard let snapshot = editMarkStore.read(for: url) ?? sharedEditMarks?.ownSnapshot(for: file) else { return }
        let ranges = snapshot.restore(in: text)
        provenance[file] = EditorProvenance.Tracker(ranges: ranges)
        updateEditRanges(for: file)
    }
    func refreshSharedEditMarks(for file: String) {
        guard let sharedEditMarks, sharedEditMarks.available, let text = buffers[file], text == original[file] else { return }
        let local = editMarkStore.read(for: root.appendingPathComponent(file))
        if let local, local != sharedEditMarks.ownSnapshot(for: file) { sharedEditMarks.save(local, for: file) }
        let ranges = sharedEditMarks.ranges(fromOtherMacsFor: file, in: text)
        sharedEditRanges[file] = ranges.isEmpty ? nil : EditorProvenance.Tracker(ranges: ranges)
        updateEditRanges(for: file)
    }
    private func updateEditRanges(for file: String) {
        let local = provenance[file]?.ranges ?? []
        let shared = sharedEditRanges[file]?.ranges ?? []
        let ranges = shared.isEmpty ? local : EditorProvenance.merged(local + shared)
        if ranges != externalEdits[file] ?? [] { externalEdits[file] = ranges.isEmpty ? nil : ranges }
    }
    private func saveEditMarks(for file: String, text: String) {
        guard !isDraft, let tracker = provenance[file] else { return }
        let url = root.appendingPathComponent(file)
        if let sharedEditMarks {
            let snapshot = EditorEditMarks.Snapshot(source: text, ranges: tracker.ranges)
            editMarkStore.write(snapshot, for: url)
            sharedEditMarks.save(snapshot, for: file)
        } else { editMarkStore.save(for: url, text: text, ranges: tracker.ranges) }
    }
    func restore(_ revision: TeXHistory.Revision) {
        guard buffers[revision.file] != nil else { message = "The file no longer exists in this project."; return }
        captureHistory(file: revision.file); selected = revision.file; updateBuffer(revision.file, to: revision.source)
        sourceJump = SourceJump(location: .init(file: revision.file, line: 0)); showsHistory = false
    }
    @discardableResult func rename(_ path: String, to name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { message = "Choose a file name."; return false }
        if name == (path as NSString).lastPathComponent { return true }
        let parent = (path as NSString).deletingLastPathComponent
        let target = parent.isEmpty ? name : parent + "/" + name
        return move(path, to: target)
    }
    @discardableResult func move(_ path: String, to target: String) -> Bool {
        moveFiles([FileMove(source: path, destination: target)]).failures.isEmpty
    }

    struct FileBatchResult {
        var completed: [String] = []
        var failures: [String: String] = [:]
    }

    struct FileMove {
        let source: String
        let destination: String
    }

    func planMoves(_ paths: [String], into folder: String?, to destination: String? = nil) throws -> [FileMove] {
        let selected = try checkedFileSelection(paths)
        let parent: URL
        if let folder {
            parent = folder.isEmpty ? root : try TeXFileSystem.url(folder, root: root)
        } else if selected.count == 1, let destination {
            parent = try TeXFileSystem.url(destination, root: root).deletingLastPathComponent()
        } else { throw fileTreeFailure("Choose a destination folder.") }
        let values = try parent.resourceValues(forKeys: [.isDirectoryKey, .volumeSupportsCaseSensitiveNamesKey])
        guard values.isDirectory == true else { throw fileTreeFailure("Choose an existing folder.") }
        var names = Set<String>()
        var moves: [FileMove] = []
        for path in selected {
            let name = (path as NSString).lastPathComponent
            let next = folder.map { $0.isEmpty ? name : $0 + "/" + name } ?? destination ?? ""
            if next == path { continue }
            guard OverleafSourceFiles.validPath(next), !next.hasPrefix(path + "/") else {
                throw fileTreeFailure("Choose a project path outside the item being moved.")
            }
            let target = try TeXFileSystem.url(next, root: root)
            let key = values.volumeSupportsCaseSensitiveNames == true ? target.lastPathComponent : target.lastPathComponent.lowercased()
            try StorageFileAccess.requireWritable(target)
            guard names.insert(key).inserted, !FileManager.default.fileExists(atPath: target.path) else {
                throw fileTreeFailure("An item already uses this destination: \(next)")
            }
            moves.append(FileMove(source: path, destination: next))
        }
        return moves
    }

    func moveFiles(_ moves: [FileMove]) -> FileBatchResult {
        var result = FileBatchResult()
        guard !moves.isEmpty else { return result }
        do {
            try requireFileTreeReady()
            guard !keepsOverleafDrafts || !dirty || save() else {
                throw fileTreeFailure(message ?? "Save the current project before moving items.")
            }
        } catch {
            message = error.localizedDescription
            for item in moves { result.failures[item.source] = error.localizedDescription }
            return result
        }
        captureHistory(file: selected)
        var moved: [String: String] = [:]
        for item in moves {
            do {
                try TeXFileSystem.move(root: root, from: item.source, to: item.destination)
                moved[item.source] = item.destination
                result.completed.append(item.destination)
            } catch {
                message = error.localizedDescription
                result.failures[item.source] = error.localizedDescription
            }
        }
        if !moved.isEmpty { updateMovedPaths(moved) }
        if result.failures.isEmpty { message = "Check TeX references after moving or renaming a file." }
        return result
    }

    private func updateMovedPaths(_ moved: [String: String]) {
        func mapped(_ file: String) -> String {
            var path = file
            while !path.isEmpty {
                if let target = moved[path] { return target + file.dropFirst(path.count) }
                guard let separator = path.lastIndex(of: "/") else { break }
                path = String(path[..<separator])
            }
            return file
        }
        for file in files {
            let target = mapped(file)
            if target == file { continue }
            editMarkStore.move(from: root.appendingPathComponent(file), to: root.appendingPathComponent(target))
            sharedEditMarks?.move(from: file, to: target)
        }
        inspectedEditMarks = Set(inspectedEditMarks.map(mapped))
        sharedEditRanges = Dictionary(uniqueKeysWithValues: sharedEditRanges.map { (mapped($0.key), $0.value) })
        externalEdits = Dictionary(uniqueKeysWithValues: externalEdits.map { (mapped($0.key), $0.value) })
        provenance = Dictionary(uniqueKeysWithValues: provenance.map { (mapped($0.key), $0.value) })
        pendingHistory = Set(pendingHistory.map(mapped))
        replaceBuffers(with: Dictionary(uniqueKeysWithValues: buffers.map { (mapped($0.key), $0.value) }))
        original = Dictionary(uniqueKeysWithValues: original.map { (mapped($0.key), $0.value) })
        files = files.map(mapped).sorted()
        treeFiles = treeFiles.map(mapped).sorted()
        treeFolders = treeFolders.map(mapped).sorted()
        if mapped(main) != main { main = mapped(main); chooseMain(main) }
        openFiles = openFiles.map(mapped)
        navigating = true
        selected = mapped(selected)
        navigating = false
        updateCollections(collections.map { var group = $0; group.paths = group.paths.map(mapped); return group })
        remapVisits(mapped)
        build = nil
        outputCurrent = false
        fileRevision += 1
    }

    private func requireFileTreeReady() throws {
        guard !compiling else { throw fileTreeFailure("Wait for compilation to finish.") }
        guard !overleafEditingLocked, !liveWorkspace.syncingFiles else {
            throw fileTreeFailure("Wait for Overleaf sync or review to finish.")
        }
    }

    private func checkedFileSelection(_ paths: [String]) throws -> [String] {
        try requireFileTreeReady()
        guard (1...200).contains(paths.count) else { throw fileTreeFailure("Choose up to 200 project items.") }
        let known = Set(treeFiles).union(treeFolders)
        for path in paths {
            guard known.contains(path) else {
                throw fileTreeFailure("Choose a file or folder from files: \(path)")
            }
            let url = try TeXFileSystem.url(path, root: root)
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true, values.isDirectory == true || values.isRegularFile == true else {
                throw fileTreeFailure("This item is no longer in the project: \(path)")
            }
            try StorageFileAccess.requireWritable(url)
        }
        return TeXFileSystem.topLevel(paths)
    }

    private func fileTreeFailure(_ message: String) -> TeXFileSystem.Failure { .init(errorDescription: message) }

    func canReplaceAttachment(_ path: String) -> Bool {
        connected && treeFiles.contains(path) && !OverleafSourceFiles.source(path)
    }

    func replaceAttachment(_ path: String, with source: URL) throws {
        guard canReplaceAttachment(path), !compiling, !overleafEditingLocked, !liveWorkspace.syncingFiles else {
            throw fileTreeFailure("Wait for the project to finish its current operation.")
        }
        let target = try TeXFileSystem.url(path, root: root)
        guard source.pathExtension.lowercased() == target.pathExtension.lowercased(),
              let replacement = try liveDiskContents(at: source),
              let previous = try liveDiskContents(at: target) else {
            throw fileTreeFailure("Choose a regular file of the same type.")
        }
        guard previous != replacement else { return }
        _ = try OverleafDraft.keepRecoveryCopy(path: path, contents: previous, root: root)
        liveWorkspace.noteRecoveredFiles(at: try OverleafDraft.recoveredCopies(root))
        try withLiveAttachmentChange(path, previous: previous, replacement: replacement) {
            try StorageFileAccess.replace(target, with: replacement) { coordinated in
                guard try self.liveDiskContents(at: coordinated) == previous else {
                    throw OverleafSourceFiles.Failure.stale
                }
            }
        }
        attachmentContentsChanged()
    }

    private func withLiveAttachmentChange(_ path: String, previous: Data, replacement: Data?, apply: () throws -> Void) throws {
        guard liveWorkspace.usesLiveSync else { try apply(); return }
        let prior = try OverleafFileChanges.read(root)[path]
        let before = try prior?.before ?? OverleafLiveAttachmentScan.digest(previous)
        let after = try replacement.map(OverleafLiveAttachmentScan.digest)
        try OverleafFileChanges.set(.init(before: before, after: after), at: path, root: root)
        do { try apply() }
        catch {
            try OverleafFileChanges.set(prior, at: path, root: root)
            throw error
        }
    }

    func trash(_ path: String) { trash([path]) }
    func trash(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        do {
            let selected = try planTrash(paths)
            let title = selected.count == 1
                ? "Move “\((selected[0] as NSString).lastPathComponent)” to Trash?"
                : "Move \(selected.count) items to Trash?"
            let deletesRemotely = connected && (!liveWorkspace.usesLiveSync || selected.allSatisfy(canReplaceAttachment))
            let message = deletesRemotely ? "Also removed from Overleaf once synced." : ""
            guard RemilePrompt.confirm(title, action: "Move to Trash", message: message, destructive: true) else { return }
            _ = try trashFiles(selected)
        } catch { message = error.localizedDescription }
    }

    func planTrash(_ paths: [String]) throws -> [String] {
        let selected = try checkedFileSelection(paths)
        guard !selected.contains(where: { main == $0 || main.hasPrefix($0 + "/") }) else {
            throw fileTreeFailure("Choose another main document before removing this item.")
        }
        return selected
    }

    func trashFiles(_ paths: [String]) throws -> FileBatchResult {
        let paths = try planTrash(paths)
        guard !keepsOverleafDrafts || !dirty || save() else {
            throw fileTreeFailure(message ?? "Save the current project before moving items to Trash.")
        }
        var result = FileBatchResult()
        for path in paths {
            do {
                let removed = files.filter { $0 == path || $0.hasPrefix(path + "/") }
                for file in removed { captureHistory(file: file) }
                let target = try TeXFileSystem.url(path, root: root)
                if liveWorkspace.usesLiveSync, canReplaceAttachment(path), let previous = try liveDiskContents(at: target) {
                    _ = try OverleafDraft.keepRecoveryCopy(path: path, contents: previous, root: root)
                    liveWorkspace.noteRecoveredFiles(at: try OverleafDraft.recoveredCopies(root))
                    try withLiveAttachmentChange(path, previous: previous, replacement: nil) {
                        try FileManager.default.trashItem(at: target, resultingItemURL: nil)
                    }
                } else {
                    try FileManager.default.trashItem(at: target, resultingItemURL: nil)
                }
                for file in removed {
                    updateBuffer(file, to: nil); original.removeValue(forKey: file); pendingHistory.remove(file)
                    editMarkStore.remove(for: root.appendingPathComponent(file))
                    sharedEditMarks?.remove(file)
                }
                files.removeAll { removed.contains($0) }; treeFiles.removeAll { $0 == path || $0.hasPrefix(path + "/") }; treeFolders.removeAll { $0 == path || $0.hasPrefix(path + "/") }
                openFiles.removeAll { $0 == path || $0.hasPrefix(path + "/") }
                if removed.contains(selected) { selected = main }
                backFiles.removeAll { removed.contains($0.file) }
                forwardFiles.removeAll { removed.contains($0.file) }
                build = nil; outputCurrent = false; fileRevision += 1
                result.completed.append(path)
            } catch {
                message = error.localizedDescription
                result.failures[path] = error.localizedDescription
            }
        }
        return result
    }
    func newFile(in parent: String = "", collection: UUID? = nil) {
        guard !overleafEditingLocked, !compiling else { return }
        newItemError = nil; newItemDraft = NewItemDraft(kind: .file(parent, collection: collection))
    }
    func newFolder(in parent: String = "") {
        guard !compiling else { return }
        newItemError = nil; newItemDraft = NewItemDraft(kind: .folder(parent))
    }
    func cancelNewItem() { newItemDraft = nil; newItemError = nil }
    @discardableResult func finishNewItem(_ text: String) -> Bool {
        guard !overleafEditingLocked else { return false }
        guard let draft = newItemDraft else { return true }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { cancelNewItem(); return true }
        guard !compiling else { newItemError = "Wait for compilation to finish."; return false }
        do {
            switch draft.kind {
            case .rename(let path):
                guard rename(path, to: name) else { throw TeXFileSystem.Failure(errorDescription: message ?? "Could not rename this item.") }
            case .renameCollection(let id, _):
                guard let index = collections.firstIndex(where: { $0.id == id }) else { throw TeXFileSystem.Failure(errorDescription: "This collection no longer exists.") }
                var groups = collections; groups[index].name = name
                try saveCollections(groups)
            case .file(let parent, let collection):
                if let collection, !collections.contains(where: { $0.id == collection }) {
                    throw TeXFileSystem.Failure(errorDescription: "This collection no longer exists.")
                }
                guard !name.contains("/"), !name.hasPrefix("."), !name.contains("\n"), !name.contains("\r") else { throw TeXFileSystem.Failure(errorDescription: "Choose a file name without slashes, line breaks or a leading dot.") }
                let path = parent.isEmpty ? name : parent + "/" + name
                try createFile(at: path, source: "")
                if let collection { collect(path, in: collection) }
                visit(file: path)
            case .folder(let parent):
                guard !name.contains("/"), !name.hasPrefix(".") else { throw TeXFileSystem.Failure(errorDescription: "Choose a folder name without slashes or a leading dot.") }
                let path = parent.isEmpty ? name : parent + "/" + name
                try createFolder(at: path)
            case .collection(let parent):
                let groups = collections + [TeXCollections.Group(name: name, parent: parent)]
                try saveCollections(groups)
            }
            cancelNewItem(); return true
        } catch { newItemError = error.localizedDescription; return false }
    }

    func createFolder(at path: String) throws {
        try requireFileTreeReady()
        let url = try TeXFileSystem.url(path, root: root)
        try StorageFileAccess.requireWritable(url)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw fileTreeFailure("That name already exists.") }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        treeFolders = try TeXFileSystem.folders(root)
        fileRevision += 1
    }
    func createFile(at path: String, source: String) throws {
        guard !compiling else {
            throw EditorSourceMutation.Failure("compile_in_progress", "Wait for compilation to finish before creating a file.")
        }
        guard !overleafEditingLocked, !liveWorkspace.syncingFiles else {
            throw EditorSourceMutation.Failure("editor_busy", "Wait for Overleaf sync or review to finish.")
        }
        guard files.count < 2000, treeFiles.count < 10000 else { throw CocoaError(.fileWriteOutOfSpace) }
        let url: URL
        do { url = try TeXFileSystem.url(path, root: root) }
        catch { throw EditorSourceMutation.Failure("invalid_path", error.localizedDescription) }
        let manager = FileManager.default
        let parent = url.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: parent.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw EditorSourceMutation.Failure("folder_not_found", "Choose an existing project folder.")
        }
        guard parent.resolvingSymlinksInPath().path == parent.path else {
            throw EditorSourceMutation.Failure("invalid_path", "Choose a project folder that is not a symbolic link.")
        }
        guard buffers[path] == nil, !manager.fileExists(atPath: url.path) else {
            throw EditorSourceMutation.Failure("file_exists", "A file or folder already exists at this path.")
        }
        try StorageFileAccess.requireWritable(url)
        do { try Data(source.utf8).write(to: url, options: .withoutOverwriting) }
        catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw EditorSourceMutation.Failure("file_exists", "A file or folder already exists at this path.")
        }
        original[path] = source
        updateBuffer(path, to: source)
        files.append(path); files.sort()
        treeFiles.append(path); treeFiles.sort()
        fileRevision += 1
    }

    func duplicate(_ paths: [String]) {
        guard !overleafEditingLocked, !compiling, save() else { return }
        for path in TeXFileSystem.topLevel(paths) where treeFiles.contains(path) {
            do {
                let source = try TeXFileSystem.url(path, root: root), base = source.deletingPathExtension().lastPathComponent, ext = source.pathExtension
                var number = 1, target: URL
                repeat { target = source.deletingLastPathComponent().appendingPathComponent(base + " copy" + (number == 1 ? "" : " \(number)") + (ext.isEmpty ? "" : "." + ext)); number += 1 } while FileManager.default.fileExists(atPath: target.path)
                try FileManager.default.copyItem(at: source, to: target)
                let added = String(target.path.dropFirst(root.path.count + 1)); treeFiles.append(added); treeFiles.sort()
                if let text = buffers[path] { updateBuffer(added, to: text); original[added] = text; files.append(added); files.sort() }
                outputCurrent = false; fileRevision += 1
            } catch { message = error.localizedDescription }
        }
    }
    func chooseFiles() {
        guard !compiling else { return }
        let panel = NSOpenPanel(); panel.title = "Add files"; panel.prompt = "Add Files"
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        let folder = treeFolders.contains(selected) ? selected : (selected as NSString).deletingLastPathComponent
        let urls = panel.urls
        Task { await drop(urls, into: folder) }
    }
    @discardableResult func drop(_ urls: [URL], into folder: String,
                                 validateDestination: () throws -> Void = {}) async -> FileBatchResult {
        var result = FileBatchResult()
        guard urls.count <= 20 else {
            message = "Add up to 20 items at a time."
            for url in urls { result.failures[url.path] = message }
            return result
        }
        let destinationRoot = root
        for url in urls {
            do {
                try Task.checkCancellation()
                try validateDestination()
                try requireFileTreeReady()
                guard root == destinationRoot else { throw fileTreeFailure("The destination project changed.") }
                let prefix = root.standardizedFileURL.path + "/", local = url.standardizedFileURL.path
                let target = folder.isEmpty ? url.lastPathComponent : folder + "/" + url.lastPathComponent
                if local.hasPrefix(prefix) {
                    let path = String(local.dropFirst(prefix.count))
                    if path != target, !move(path, to: target) { throw fileTreeFailure(message ?? "Could not move this item.") }
                } else {
                    if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                        try await importFolder(url, into: folder, root: destinationRoot, validateDestination: validateDestination)
                    } else {
                        guard treeFiles.count < 10_000 else { throw fileTreeFailure("This project has reached its file limit.") }
                        guard !treeFiles.contains(target) else { throw fileTreeFailure("An item already uses this destination: \(target)") }
                        let path = try TeXFileSystem.importFile(url, root: root, folder: folder)
                        treeFiles.append(path); treeFiles.sort()
                        let added = root.appendingPathComponent(path)
                        if OverleafSourceFiles.source(path), files.count < 2000,
                           let size = try? added.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4_000_000,
                           let source = try? String(contentsOf: added, encoding: .utf8), source.utf8.count <= 4_000_000 {
                            updateBuffer(path, to: source); original[path] = source; files.append(path); files.sort()
                        }
                        build = nil; outputCurrent = false; fileRevision += 1
                    }
                }
                result.completed.append(target)
            } catch {
                message = error.localizedDescription
                result.failures[url.path] = error.localizedDescription
            }
        }
        return result
    }
    private func importFolder(_ source: URL, into folder: String, root destinationRoot: URL,
                              validateDestination: () throws -> Void) async throws {
        let path = folder.isEmpty ? source.lastPathComponent : folder + "/" + source.lastPathComponent
        guard OverleafSourceFiles.validPath(path) else { throw TeXFileSystem.Failure(errorDescription: "Choose a folder with a supported name.") }
        let target = try TeXFileSystem.url(path, root: destinationRoot)
        try StorageFileAccess.requireWritable(target)
        guard !treeFolders.contains(path), !treeFiles.contains(path), !FileManager.default.fileExists(atPath: target.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        let preparation = Task.detached(priority: .userInitiated) { try TeXFileSystem.stageFolder(source, root: destinationRoot) }
        let staged = try await withTaskCancellationHandler { try await preparation.value } onCancel: { preparation.cancel() }
        defer { try? FileManager.default.removeItem(at: staged.staging) }
        try Task.checkCancellation()
        try validateDestination()
        guard root == destinationRoot, !overleafEditingLocked, !compiling, target == (try TeXFileSystem.url(path, root: destinationRoot)) else {
            throw TeXFileSystem.Failure(errorDescription: "The destination changed. Drop the folder again.")
        }
        try requireFileTreeReady()
        try StorageFileAccess.requireWritable(target)
        guard treeFiles.count + staged.files.count <= 10000, treeFolders.count + staged.folders.count < 10000,
              files.count + staged.sources.count <= 2000 else { throw CocoaError(.fileReadTooLarge) }
        try FileManager.default.moveItem(at: staged.staging, to: target)
        let prefix = path + "/"
        treeFiles = (treeFiles + staged.files.map { prefix + $0 }).sorted()
        treeFolders = (treeFolders + [path] + staged.folders.map { prefix + $0 }).sorted()
        for (relative, text) in staged.sources {
            let name = prefix + relative
            updateBuffer(name, to: text); original[name] = text; files.append(name)
        }
        files.sort(); build = nil; outputCurrent = false; fileRevision += 1
    }
    @discardableResult func renameProject(to requestedName: String) -> Bool {
        guard !compiling, !renamingProject else { return false }
        let name = requestedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        if connected { return startOverleafRename(name) != nil }
        guard !name.contains("/"), name != ".", name != ".." else { return false }
        if isDraft { connectedName = name; return true }
        if name == root.lastPathComponent { return true }
        let old = root, target = root.deletingLastPathComponent().appendingPathComponent(name)
        do {
            guard !FileManager.default.fileExists(atPath: target.path) else { throw CocoaError(.fileWriteFileExists) }
            captureHistory(file: selected); try FileManager.default.moveItem(at: root, to: target)
            let history = TeXHistory.directory(old), destination = TeXHistory.directory(target)
            if FileManager.default.fileExists(atPath: history.path), !FileManager.default.fileExists(atPath: destination.path) { try? FileManager.default.copyItem(at: history, to: destination) }
            do { try review.relocate(to: target) } catch { try? FileManager.default.moveItem(at: target, to: old); throw error }
            for file in files { editMarkStore.move(from: old.appendingPathComponent(file), to: target.appendingPathComponent(file)) }
            root = target; groupSnapshot = nil; mainSnapshot = nil; citationSnapshot = nil; readingSnapshot = nil; try? TeXCollections.write(collections, root: target); main = String(main); renamedRoot?(old, target); return true
        } catch { message = error.localizedDescription; return false }
    }
    func renameProjectAndWait(to name: String) async -> Bool {
        if !connected { return renameProject(to: name) }
        guard let rename = startOverleafRename(name.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return await rename.value
    }

    private func startOverleafRename(_ name: String) -> Task<Bool, Never>? {
        guard !compiling, !renamingProject else { return nil }
        guard OverleafProjectRename.validName(name) else {
            message = OverleafProjectRename.Failure.invalidName.localizedDescription
            return nil
        }
        guard let renameConnectedProject else {
            message = OverleafProjectRename.Failure.unavailable.localizedDescription
            return nil
        }
        renamingProject = true
        message = "Renaming project…"
        return Task { @MainActor [weak self] in
            defer { self?.renamingProject = false }
            do {
                try await renameConnectedProject(name)
                self?.connectedName = name
                self?.message = nil
                return true
            } catch {
                self?.message = "Rename failed: " + error.localizedDescription
                return false
            }
        }
    }

    func refreshConnectedName(_ name: String) {
        if connected, !renamingProject, connectedName != name { connectedName = name }
    }
    @discardableResult func applyTool(file: String, before: String, after: String, name: String, feedback: Bool = true, reveal: Bool = true) -> Bool {
        guard !compiling, buffers[file] == before else { message = "The source changed. Prepare this action again."; return false }
        restoreEditMarks(for: file)
        captureHistory(file: file, marker: "Before · " + name)
        if let editSource {
            guard editSource(file, before, after, name, reveal) else { message = "Finish composing text before applying this action."; return false }
        } else { updateBuffer(file, to: after) }
        captureHistory(file: file, marker: "After · " + name)
        if feedback, UserDefaults.standard.object(forKey: "editor.toolSounds") as? Bool ?? true, let sound = NSSound(named: "Tink") { sound.volume = 0.16; sound.play() }
        return true
    }
    @discardableResult func applyCleanup(_ files: [String: String], expected: [String: String],
                                         name: String, undo: UndoManager) -> Bool {
        guard !overleafEditingLocked, isComposingSource?() != true, !files.isEmpty,
              files.keys.allSatisfy({ buffers[$0] != nil && buffers[$0] == expected[$0] }) else {
            message = "The source changed or the editor is busy."
            return false
        }
        let before = buffers.filter { files[$0.key] != nil }
        for file in files.keys {
            restoreEditMarks(for: file)
            captureHistory(file: file, marker: "Before · " + name)
        }
        replaceBuffers(with: buffers.merging(files) { _, replacement in replacement })
        if keepsOverleafDrafts {
            for (file, source) in files {
                guard let base = original[file] else { continue }
                do { try OverleafDraft.write(path: file, base: base, text: source, root: root) }
                catch { message = "Save failed: " + error.localizedDescription }
            }
        }
        for file in files.keys { captureHistory(file: file, marker: "After · " + name) }
        let opensGroup = undo.groupingLevel == 0
        if opensGroup { undo.beginUndoGrouping() }
        undo.registerUndo(withTarget: self) { [weak undo] project in
            guard let undo else { return }
            project.applyCleanup(before, expected: files, name: name, undo: undo)
        }
        undo.setActionName(name)
        if opensGroup { undo.endUndoGrouping() }
        return true
    }

    @discardableResult func editBackgroundBuffer(file: String, before: String, after: String, name: String, undo: UndoManager?) -> Bool {
        guard !overleafEditingLocked, !compiling, buffers[file] == before else { return false }
        guard before != after else { return true }
        updateBuffer(file, to: after)
        if let undo {
            let opensGroup = undo.groupingLevel == 0
            if opensGroup { undo.beginUndoGrouping() }
            undo.registerUndo(withTarget: self) { [weak undo] project in
                _ = project.editBackgroundBuffer(file: file, before: after, after: before, name: name, undo: undo)
            }
            undo.setActionName(name)
            if opensGroup { undo.endUndoGrouping() }
        }
        return true
    }
    /// Additive only. Existing keys and bibliography configuration remain untouched.
    func addReference(_ record: ReferenceRecord, bibliography path: String) throws {
        guard !overleafEditingLocked else { throw ReferenceFailure("Connect to Overleaf before editing.") }
        guard !compiling else { throw ReferenceFailure("Wait for compilation to finish.") }
        guard path.lowercased().hasSuffix(".bib"), buffers[path] != nil || (path == "remile-references.bib" && !treeFiles.contains(where: { $0.lowercased().hasSuffix(".bib") })) else { throw ReferenceFailure("Choose an existing bibliography.") }
        if let before = buffers[path] {
            let after = try ReferenceCitation.appending(record, to: before)
            guard after != before else { return }
            captureHistory(file: path, marker: "Before · Add reference")
            updateBuffer(path, to: after)
            captureHistory(file: path, marker: "After · Add reference")
        } else {
            guard files.count < 2000, treeFiles.count < 10000 else { throw ReferenceFailure("The project has too many files.") }
            let url = try TeXFileSystem.url(path, root: root)
            let source = try ReferenceCitation.appending(record, to: "")
            try Data(source.utf8).write(to: url, options: .withoutOverwriting)
            original[path] = source; updateBuffer(path, to: source)
            files.append(path); files.sort(); treeFiles.append(path); treeFiles.sort(); fileRevision += 1
        }
        message = "Reference added to " + path
    }
    func exportSource() {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.zip]; panel.nameFieldStringValue = displayName + ".zip"
        guard panel.runModal() == .OK, let output = panel.url, !FileManager.default.fileExists(atPath: output.path) else { return }
        let root = root, buffers = buffers
        Task { @MainActor [weak self] in
            do { try await Task.detached { try TeXSourceSnapshot.export(root: root, buffers: buffers, to: output) }.value; self?.message = "Source archive exported." }
            catch { self?.message = error.localizedDescription }
        }
    }
    func exportSubmissionCopy(report: @escaping (String) -> Void) {
        guard submission.isCurrent(for: self), let bundle = submission.bundle, !submission.running else {
            report("Run Submission check again before exporting."); return
        }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.zip]; panel.nameFieldStringValue = displayName + "-submission.zip"
        guard panel.runModal() == .OK, let output = panel.url else { return }
        guard !FileManager.default.fileExists(atPath: output.path) else { report("Choose a new file name for the submission copy."); return }
        guard submission.isCurrent(for: self), submission.bundle?.main == bundle.main else {
            report("Project files changed. Run the check again."); return
        }
        let root = root
        var sources = buffers
        sources[main] = bundle.main
        let files = sources
        Task { @MainActor in
            do {
                try await Task.detached {
                    try TeXSourceSnapshot.export(root: root, buffers: files, to: output, mode: .embeddedCheck, expectedFiles: bundle.files)
                }.value
                report("Submission copy exported.")
            } catch { report(error.localizedDescription) }
        }
    }
    var canSync: Bool { build != nil && !syncing && !compiling }
    private func currentBuild() -> TeXBuild? {
        guard let build else { message = "Compile to enable source/PDF navigation."; return nil }
        guard SourceDigest.same(build.buffers, buffers), build.main == main else { message = "Recompile to match source and PDF."; return nil }
        return build
    }
    func syncToPDF(line: Int, hint: TeXSync.TextHint? = nil) {
        guard let build = currentBuild(), !syncing else { return }
        let file = selected; syncing = true
        syncTask = Task { @MainActor [weak self] in
            defer { self?.syncing = false }
            do {
                var location = try await Task.detached { try TeXSync.forward(build, file: file, line: line) }.value
                location.hint = hint
                guard let self, !Task.isCancelled, !self.compiling, self.build?.pdf == build.pdf else { return }
                guard SourceDigest.same(self.buffers, build.buffers), self.main == build.main else { self.message = "Recompile to match source and PDF."; return }
                self.message = nil; self.showsLog = false; self.showsHistory = false; self.pdfJump = PDFJump(location: location)
            } catch { self?.message = error.localizedDescription }
        }
    }
    func syncToSource(_ location: TeXSync.PDFLocation) {
        guard let build, !syncing, !compiling else { return }
        syncing = true
        syncTask = Task { @MainActor [weak self] in
            defer { self?.syncing = false }
            do {
                let target = try await Task.detached { let near = try TeXSync.reverse(build, location: location); return TeXSync.refine(near, source: build.buffers[near.file] ?? "", hint: location.hint) }.value
                guard let self, !Task.isCancelled, !self.compiling, self.build?.pdf == build.pdf else { return }
                guard let current = self.buffers[target.file], let previous = build.buffers[target.file] else { return }
                let destination = TeXSync.relocate(target, from: previous, to: current)
                self.message = current == previous ? nil : "Approximate position · PDF is from the previous build."
                self.showsLog = false; self.showsHistory = false
                self.visit(SourceJump(location: destination, marksLine: destination.range == nil, synchronizing: true))
            } catch { self?.message = error.localizedDescription }
        }
    }
    func diagnosticLocation(_ diagnostic: TeXDiagnostic, snapshot: URL? = nil, allowFileOnly: Bool = false) -> TeXSync.SourceLocation? {
        guard let path = diagnostic.file, diagnostic.line.map({ $0 > 0 }) ?? allowFileOnly else { return nil }
        let roots = [snapshot, diagnosticSource, build?.source, root].compactMap { $0 }
        for source in roots {
            let base = URL(fileURLWithPath: source.path, isDirectory: true).standardizedFileURL
            let url = path.hasPrefix("/") ? URL(fileURLWithPath: path).standardizedFileURL : base.appendingPathComponent(path).standardizedFileURL
            let prefix = base.path + "/"
            guard url.path.hasPrefix(prefix) else { continue }
            let file = String(url.path.dropFirst(prefix.count))
            if buffers[file] != nil { return .init(file: file, line: (diagnostic.line ?? 1) - 1) }
        }
        return nil
    }
    func reveal(_ diagnostic: TeXDiagnostic) {
        guard let location = diagnosticLocation(diagnostic, allowFileOnly: true) else { return }
        showsHistory = false
        visit(SourceJump(location: location, marksLine: diagnostic.line != nil))
    }

    func exportRendered(_ format: TeXRenderedExport.Format) {
        guard outputCurrent, pdf != nil else { message = "Compile the current source before exporting."; return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .data]
        panel.nameFieldStringValue = displayName + "." + format.fileExtension
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard outputCurrent, let bytes = pdf?.dataRepresentation() else {
            message = "Compile the current source before exporting."; return
        }
        Task { @MainActor [weak self] in
            do {
                try await Task.detached(priority: .utility) {
                    guard let document = PDFDocument(data: bytes) else { throw TeXRenderedExport.Failure("Could not read the compiled PDF.") }
                    let pages = try TeXRenderedExport.extract(document, pages: nil)
                    try TeXRenderedExport.write(pages, format: format, to: url, replacing: true)
                }.value
                self?.message = "Exported " + url.lastPathComponent
            } catch { self?.message = error.localizedDescription }
        }
    }

    func export() {
        guard let bytes = pdf?.dataRepresentation() else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.pdf]; panel.nameFieldStringValue = displayName + ".pdf"
        if panel.runModal() == .OK, let url = panel.url { do { try bytes.write(to: url, options: .atomic) } catch { message = error.localizedDescription } }
    }
}
