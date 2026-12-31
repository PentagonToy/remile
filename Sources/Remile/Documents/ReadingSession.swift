import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// A document lives inside the main window. Navigation never discards unsaved work.
@MainActor
final class ReadingSession: ObservableObject {
    private static let utf8BOM = Data([0xef, 0xbb, 0xbf])
    private(set) var identity = UUID()
    @Published var document = ReadingDocument() {
        didSet {
            cachedContentChange = nil
            if case .markdown(let before) = oldValue.content, case .markdown(let after) = document.content, before != after {
                provenance.transition(before: before, after: after); externalEdits = provenance.ranges
                scheduleTextAutosave()
            }
        }
    }
    @Published private(set) var externalEdits: [NSRange] = []
    @Published private(set) var pdfTabVisible = true
    private var provenance = EditorProvenance.Tracker()
    private let editMarkStore: EditorEditMarks.Store
    private let autosavesText: Bool
    private let validateWrite: () throws -> Void
    private var textSaveTask: Task<Void, Never>?
    let allowsWindowTabs: Bool
    private var hasSavedEditMarks = false
    init(editMarkStore: EditorEditMarks.Store = .local, allowsWindowTabs: Bool = true, autosavesText: Bool = false,
         validateWrite: @escaping () throws -> Void = {}) {
        self.editMarkStore = editMarkStore
        self.allowsWindowTabs = allowsWindowTabs
        self.autosavesText = autosavesText
        self.validateWrite = validateWrite
    }
    deinit { textSaveTask?.cancel() }
    weak var pdfSession: PDFSession?
    func setPDFTabVisible(_ visible: Bool) {
        if pdfTabVisible != visible { pdfTabVisible = visible }
    }
    var pdfInspection: ((Int?, String?, String?) throws -> [String: Any])?
    var commentsExport: (() throws -> PDFCommentExport.Archive)?
    var editSource: ((String, String) -> Bool)?
    var isComposingText: (() -> Bool)?
    func markExternalEdit(before: String, after: String) { provenance.mark(before: before, after: after); externalEdits = provenance.ranges }
    @discardableResult func replaceMarkdown(before: String, after: String, undoManager: UndoManager?) -> Bool {
        guard case .markdown(let current) = document.content, current == before else { return false }
        guard before != after else { return true }
        let target = identity
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] session in
            MainActor.assumeIsolated {
                guard session.identity == target else { return }
                session.replaceMarkdown(before: after, after: before, undoManager: undoManager)
            }
        }
        undoManager?.setActionName("CLI edit")
        document.content = .markdown(after)
        return true
    }
    @Published private(set) var url: URL?
    @Published private(set) var isUntitled = false
    private var original = Data() { didSet { cachedContentChange = nil } }
    private var cachedContentChange: Bool?
    private var preparedPDFDocument: PDFDocument?
    private var observedPDFVersion: PDFFileAccess.Version?
    private var pdfRefreshTask: Task<Void, Never>?
    private var pdfRefreshGeneration = UUID()
    @Published private(set) var pdfChangedOutside = false
    @Published private(set) var pdfFileError: String?
    struct PDFSaveFailure {
        let message: String
        let offersCopy: Bool
    }
    @Published private(set) var pdfSaveFailure: PDFSaveFailure?
    @Published var confirmsPDFReload = false
    @Published private(set) var textSaveError: String?
    var bytes: Data {
        switch document.content {
        case .pdf(let data): return data
        case .markdown(let text):
            var data = original.starts(with: Self.utf8BOM) ? Self.utf8BOM : Data()
            data.append(contentsOf: text.utf8)
            return data
        }
    }
    var dirty: Bool {
        guard url != nil else { return false }
        if pdfSession?.hasPendingAnnotations == true || pdfSession?.hasPendingFormEdits == true { return true }
        if let cachedContentChange { return cachedContentChange }
        let changed = bytes != original
        cachedContentChange = changed
        return changed
    }
    func open(_ destination: URL, data suppliedData: Data? = nil, recordRecent: Bool = true,
              beforeReplacing: () -> Bool = { true }) throws {
        if destination.standardizedFileURL == url?.standardizedFileURL { return }
        let data = try suppliedData ?? Data(contentsOf: destination)
        let prepared = try PreparedReadingDocument(destination, bytes: data)
        let version = suppliedData == nil ? try? PDFFileAccess.Version(destination) : nil
        open(prepared, recordRecent: recordRecent, version: version, beforeReplacing: beforeReplacing)
    }

    func open(_ prepared: PreparedReadingDocument, recordRecent: Bool = true, version: PDFFileAccess.Version? = nil,
              beforeReplacing: () -> Bool = { true }) {
        let destination = prepared.url
        if destination.standardizedFileURL == url?.standardizedFileURL { return }
        guard confirmLeaving(), beforeReplacing() else { return }
        cancelPDFRefresh()
        preparedPDFDocument = prepared.pdf
        resetPDFNotices()
        observedPDFVersion = version
        pdfSession?.protection.finish()
        externalEdits = []; provenance = EditorProvenance.Tracker(); editSource = nil; commentsExport = nil; pdfInspection = nil; pdfSession = nil
        identity = UUID()
        original = prepared.bytes
        url = destination; isUntitled = false
        setInitialContent(prepared.content)
        hasSavedEditMarks = false
        if case .markdown(let source) = prepared.content, let snapshot = editMarkStore.read(for: destination) {
            hasSavedEditMarks = true
            externalEdits = snapshot.restore(in: source)
            provenance = EditorProvenance.Tracker(ranges: externalEdits)
        }
        if recordRecent { NSDocumentController.shared.noteNewRecentDocumentURL(destination) }
    }
    func takePreparedPDFDocument(for data: Data) -> PDFDocument? {
        defer { preparedPDFDocument = nil }
        return data == original ? preparedPDFDocument : nil
    }

    @discardableResult func newMarkdown() -> Bool {
        guard confirmLeaving() else { return false }
        cancelPDFRefresh()
        preparedPDFDocument = nil
        resetPDFNotices(); observedPDFVersion = nil
        pdfSession?.protection.finish()
        externalEdits = []; provenance = EditorProvenance.Tracker(); editSource = nil; commentsExport = nil; pdfInspection = nil; pdfSession = nil
        identity = UUID(); original = Data(); isUntitled = true; hasSavedEditMarks = false
        setInitialContent(.markdown(""))
        url = URL(fileURLWithPath: "/remile-untitled-" + UUID().uuidString + "/Untitled.md")
        return true
    }

    private func setInitialContent(_ content: ReadingDocument.Content) {
        document.content = content
        cancelTextAutosave()
        textSaveError = nil
    }

    private var canAutosaveText: Bool {
        guard autosavesText, url != nil, !isUntitled else { return false }
        if case .markdown = document.content { return true }
        return false
    }

    private func scheduleTextAutosave() {
        guard canAutosaveText, textSaveTask == nil else { return }
        textSaveTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(1)); try Task.checkCancellation() } catch { return }
            guard let self else { return }
            self.textSaveTask = nil
            if !self.dirty { self.textSaveError = nil }
            else if self.isComposingText?() == true { self.scheduleTextAutosave() }
            else { self.autosaveTextIfPossible() }
        }
    }

    private func cancelTextAutosave() {
        textSaveTask?.cancel()
        textSaveTask = nil
    }

    func flushTextAutosave(retryFailedSave: Bool = false) {
        guard isComposingText?() != true else { return }
        cancelTextAutosave()
        if retryFailedSave { textSaveError = nil }
        autosaveTextIfPossible()
    }

    func reloadCleanMarkdown(at file: URL, data: Data) throws {
        guard url == file, !dirty, isComposingText?() != true, bytes != data,
              case .markdown = document.content else { return }
        guard let source = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        original = data
        externalEdits = []
        provenance = EditorProvenance.Tracker()
        setInitialContent(.markdown(source))
    }

    private func autosaveTextIfPossible() {
        guard canAutosaveText, dirty, textSaveError == nil, isComposingText?() != true, let url else { return }
        do {
            try writeCurrentDocument(to: url)
            finishSave(at: url)
        } catch StorageFileAccess.SaveFailure.changed {
            textSaveError = "This file changed in another app. Your edits are still open."
        } catch { textSaveError = "Save failed. " + error.localizedDescription }
    }
    func signatureSaveNeedsWarning(_ data: Data) -> Bool {
        guard case .pdf = document.content, data != original else { return false }
        let status = pdfSession?.signatureSaveStatus(for: data)
        if status == .atRisk { return true }
        if status == .preserved { return false }
        guard let source = PDFDocument(data: original), PDFFormPreservation.hasDigitalSignature(source) else { return false }
        return status != .preserved
    }
    func discardPDFChanges() {
        guard case .pdf = document.content else { return }
        pdfSession?.discardChanges(to: original)
        document.content = .pdf(original); objectWillChange.send()
    }
    private enum SignatureSaveChoice { case save, discarded, cancel }
    private func confirmSignatureSave(_ data: Data) -> SignatureSaveChoice {
        guard signatureSaveNeedsWarning(data), pdfSession?.protection.authorised != true else { return .save }
        switch RemileSaveDecision.run(title: "Saving may invalidate the PDF’s signatures",
                                      document: url?.lastPathComponent, save: "Save Anyway",
                                      cancel: "Keep Editing", defaultToSave: false) {
        case .save: return .save
        case .discard:
            discardPDFChanges(); return .discarded
        case .cancel: return .cancel
        }
    }
    private func preparePDFSave() throws {
        guard case .pdf = document.content, let pdfSession else { return }
        guard pdfSession.draftContext == nil else {
            throw CocoaError(.userCancelled, userInfo: [NSLocalizedDescriptionKey: "Finish or cancel your note before saving this PDF."])
        }
        document.content = .pdf(try pdfSession.prepareSave())
    }

    private func reportSaveFailure(_ error: Error, offersCopy: Bool) {
        if case .pdf = document.content {
            pdfSaveFailure = .init(message: error.localizedDescription, offersCopy: offersCopy)
        } else {
            RemileNotice.run("Could not save document", message: error.localizedDescription)
        }
    }

    private func chooseCopyDestination() -> URL? {
        let panel = NSSavePanel(); panel.nameFieldStringValue = url?.lastPathComponent ?? "Untitled.md"
        switch document.content {
        case .pdf: panel.allowedContentTypes = [.pdf]
        case .markdown: panel.allowedContentTypes = [.remileMarkdown, .plainText]
        }
        panel.allowsOtherFileTypes = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    @discardableResult func saveCopy(to requestedDestination: URL? = nil) -> Bool {
        do { try preparePDFSave() } catch { reportSaveFailure(error, offersCopy: false); return false }
        let target = identity, data = bytes
        guard confirmSignatureSave(data) == .save, let destination = requestedDestination ?? chooseCopyDestination(),
              target == identity, data == bytes else { return false }
        do {
            try StorageFileAccess.requireWritable(destination)
            if let url, destination.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() {
                do { try writeCurrentDocument(to: destination) }
                catch StorageFileAccess.SaveFailure.changed {
                    throw NSError(domain: "Remile", code: 1, userInfo: [NSLocalizedDescriptionKey: "Choose a different name to keep both versions of this file."])
                }
                finishSave(at: url)
            } else {
                try data.write(to: destination, options: .atomic)
            }
            pdfSaveFailure = nil
            return true
        } catch { reportSaveFailure(error, offersCopy: true); return false }
    }
    @discardableResult func save() -> Bool {
        guard let url else { return true }
        do { try StorageFileAccess.requireWritable(url) } catch { reportSaveFailure(error, offersCopy: true); return false }
        do { try preparePDFSave() } catch { reportSaveFailure(error, offersCopy: false); return false }
        switch confirmSignatureSave(bytes) {
        case .cancel: return false
        case .discarded: return true
        case .save: break
        }
        if isUntitled {
            let panel = NSSavePanel(); panel.nameFieldStringValue = "Untitled.md"; panel.allowedContentTypes = [.remileMarkdown]
            guard panel.runModal() == .OK, let destination = panel.url else { return false }
            do { let data = bytes; try data.write(to: destination, options: .atomic); original = data; self.url = destination; isUntitled = false; saveEditMarks(at: destination); NSDocumentController.shared.noteNewRecentDocumentURL(destination); return true }
            catch { RemileNotice.run("Could not save document", message: error.localizedDescription); return false }
        }
        do {
            try writeCurrentDocument(to: url)
            finishSave(at: url)
            return true
        } catch StorageFileAccess.SaveFailure.changed {
            if case .pdf = document.content {
                pdfChangedOutside = true; pdfSaveFailure = nil
            } else {
                RemileNotice.run("File changed in another app",
                                 message: "Keep this window open and save a copy before replacing this file.")
            }
            return false
        } catch { reportSaveFailure(error, offersCopy: true); return false }
    }

    private func writeCurrentDocument(to url: URL) throws {
        try validateWrite()
        let data = bytes
        if case .pdf = document.content {
            try PDFFileAccess.replace(url, with: data) { $0 == original }
        } else {
            try StorageFileAccess.replace(url, with: data) {
                guard try Data(contentsOf: $0) == original else { throw StorageFileAccess.SaveFailure.changed }
            }
        }
    }

    private func finishSave(at url: URL) {
        original = bytes
        observedPDFVersion = try? PDFFileAccess.Version(url)
        resetPDFNotices()
        textSaveError = nil
        saveEditMarks(at: url)
        pdfSession?.protection.committed()
        objectWillChange.send()
    }
    private func saveEditMarks(at url: URL) {
        guard case .markdown(let source) = document.content, hasSavedEditMarks || !externalEdits.isEmpty else { return }
        editMarkStore.save(for: url, text: source, ranges: externalEdits)
        hasSavedEditMarks = !externalEdits.isEmpty
    }
    @discardableResult func confirmLeaving(in window: NSWindow? = nil) -> Bool {
        do { try pdfSession?.finishFormEditing() } catch { reportSaveFailure(error, offersCopy: false); return false }
        pdfSession?.persistReadingPosition()
        cancelTextAutosave()
        autosaveTextIfPossible()
        if pdfSession?.draftContext != nil {
            return RemileSaveDecision.run(title: "Note still in progress", document: url?.lastPathComponent,
                                          message: "Finish your note to save this PDF.", save: nil,
                                          discard: dirty ? "Discard Changes" : "Discard Draft",
                                          cancel: "Keep Editing", in: window) == .discard
        }
        guard dirty else { return true }
        switch RemileSaveDecision.run(document: url?.lastPathComponent, in: window) {
        case .save: return save()
        case .discard: return true
        case .cancel: return false
        }
    }
    @discardableResult func close(beforeClosing: () -> Bool = { true }) -> Bool {
        guard confirmLeaving(), beforeClosing() else { return false }
        cancelPDFRefresh()
        preparedPDFDocument = nil
        resetPDFNotices(); observedPDFVersion = nil
        pdfSession?.protection.finish()
        externalEdits = []; provenance = EditorProvenance.Tracker(); editSource = nil; commentsExport = nil; pdfInspection = nil; pdfSession = nil
        url = nil; original = Data(); setInitialContent(ReadingDocument().content); isUntitled = false; return true
    }

    func cancelPDFRefresh() {
        pdfRefreshTask?.cancel(); pdfRefreshTask = nil; pdfRefreshGeneration = UUID()
    }

    func checkPDFFile() {
        guard pdfTabVisible, case .pdf = document.content, url != nil, pdfRefreshTask == nil else { return }
        cancelPDFRefresh()
        let token = pdfRefreshGeneration
        pdfRefreshTask = Task { [weak self] in
            defer { if self?.pdfRefreshGeneration == token { self?.pdfRefreshTask = nil } }
            do { try await self?.refreshPDFFile() }
            catch is CancellationError { }
            catch {
                guard self?.pdfRefreshGeneration == token else { return }
                self?.pdfFileError = "This PDF could not be refreshed. " + error.localizedDescription
            }
        }
    }

    var hasPDFLocalEdits: Bool { dirty || pdfSession?.draftContext != nil || pdfSession?.hasActiveFormEditor == true }

    /// Recheck state after the background read so typing or a tab switch cannot lose edits.
    func refreshPDFFile(discardingLocalChanges: Bool = false) async throws {
        guard case .pdf = document.content, let url else { return }
        let identity = identity, baseline = original, token = pdfRefreshGeneration
        let localBytes = bytes, annotationRevision = pdfSession?.pendingAnnotationRevision
        let noteDraft = pdfSession?.draft, noteAuthor = pdfSession?.author, noteContext = pdfSession?.draftContext
        let previous = pdfChangedOutside ? nil : observedPDFVersion
        let worker = Task.detached(priority: .utility) { try PDFFileAccess.read(url, since: previous) }
        let snapshot = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        guard self.identity == identity, self.url == url, self.original == baseline,
              pdfRefreshGeneration == token, let snapshot else { return }
        if discardingLocalChanges, bytes != localBytes || pdfSession?.pendingAnnotationRevision != annotationRevision ||
            pdfSession?.draft != noteDraft || pdfSession?.author != noteAuthor || pdfSession?.draftContext != noteContext ||
            pdfSession?.hasActiveFormEditor == true {
            pdfChangedOutside = true
            return
        }
        if snapshot.data != original || (discardingLocalChanges && hasPDFLocalEdits) {
            guard discardingLocalChanges || !hasPDFLocalEdits else {
                observedPDFVersion = snapshot.version; pdfChangedOutside = true; return
            }
            guard let pdf = PDFDocument(data: snapshot.data), pdf.pageCount > 0 else { throw CocoaError(.fileReadCorruptFile) }
            if let pdfSession {
                pdfSession.persistReadingPosition()
                pdfSession.discardChanges(to: snapshot.data, validatedDocument: pdf)
            } else {
                preparedPDFDocument = pdf
            }
            document.content = .pdf(snapshot.data)
            original = snapshot.data
            pdfSaveFailure = nil
        }
        observedPDFVersion = snapshot.version
        pdfChangedOutside = false; pdfFileError = nil
    }

    func reloadPDFFile(confirmedFor target: UUID? = nil) {
        guard case .pdf = document.content, url != nil, target == nil || target == identity else { return }
        if hasPDFLocalEdits, target == nil {
            confirmsPDFReload = true
            return
        }
        confirmsPDFReload = false
        do { try pdfSession?.finishFormEditing() } catch { pdfFileError = error.localizedDescription; return }
        cancelPDFRefresh()
        observedPDFVersion = nil
        let token = pdfRefreshGeneration
        pdfRefreshTask = Task { [weak self] in
            defer { if self?.pdfRefreshGeneration == token { self?.pdfRefreshTask = nil } }
            do { try await self?.refreshPDFFile(discardingLocalChanges: true) }
            catch is CancellationError { }
            catch {
                guard self?.pdfRefreshGeneration == token else { return }
                self?.pdfFileError = error.localizedDescription
            }
        }
    }

    private func resetPDFNotices() {
        pdfChangedOutside = false; pdfFileError = nil; pdfSaveFailure = nil; confirmsPDFReload = false
    }
    func dismissPDFFileError() { pdfFileError = nil }
    func dismissPDFSaveFailure() { pdfSaveFailure = nil }

    func openPDF(in application: URL) {
        guard let url, case .pdf = document.content else { return }
        guard pdfSession?.draftContext == nil else {
            pdfFileError = "Finish or cancel your note before opening this PDF in another app."
            return
        }
        do { try pdfSession?.finishFormEditing() } catch { pdfFileError = error.localizedDescription; return }
        if dirty && !save() { return }
        let identity = identity
        let configuration = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([url], withApplicationAt: application, configuration: configuration) { [weak self] _, error in
            if let error {
                Task { @MainActor in
                    guard self?.identity == identity, self?.url == url else { return }
                    self?.pdfFileError = error.localizedDescription
                }
            }
        }
    }
}

struct ReadingShell: View {
    @Environment(\.workspaceVisualTheme) private var theme
    @AppStorage(OverleafLiveSyncPreference.key) private var overleafLiveSync = false
    @ObservedObject var home: HomeModel
    @ObservedObject var reader: ReadingSession
    @ObservedObject private var overleaf: OverleafLibrary
    @ObservedObject private var network = NetworkAccessState.shared
    @ObservedObject private var libraryReader: ReadingSession
    @RemileMotionDisabled private var reduceMotion
    @State private var showsConnectionNotice = false
    @State private var displayedWorkspace = false
    @State private var texWindowTitle: (id: UUID, title: String)?

    init(home: HomeModel, reader: ReadingSession) {
        self.home = home
        self.reader = reader
        overleaf = home.overleaf
        libraryReader = home.libraryReader
    }

    private var waitingForNetwork: Bool {
        !network.offline && !overleaf.hasNetwork && (overleaf.browsing || home.showsEditor && home.overleafProject?.overleafEditingLocked == true)
    }

    private func offerConnectionNotice() {
        guard !network.offline, overleaf.browsing || home.showsEditor && home.overleafProject?.overleafEditingLocked == true else { return }
        showsConnectionNotice = true
    }

    private var workspaceContent: some View {
        VStack(spacing: 0) {
            if !home.showsEditor || home.texProject == nil { WorkspaceNavigation(model: home) }
            ZStack {
                if let project = home.texProject {
                    texEditor(project)
                        .id(project.identity).modifier(RemileNavigationContent())
                        .modifier(WorkspaceVisibility(visible: home.showsEditor))
                } else if let writer = home.writer {
                    WriterWorkspace(model: writer, goHome: { home.showWorkspace(.home) })
                        .id(writer.identity).modifier(RemileNavigationContent())
                        .modifier(WorkspaceVisibility(visible: home.showsEditor))
                } else if let url = reader.url {
                    DocumentWorkspace(document: $reader.document, fileURL: url, session: reader,
                                      pdfTabVisible: reader.pdfTabVisible && home.showsEditor, canvasReuse: home.pdfCanvas)
                        .id(reader.identity).modifier(RemileNavigationContent())
                        .modifier(WorkspaceVisibility(visible: home.showsEditor))
                }
                if let url = libraryReader.url {
                    DocumentWorkspace(document: $libraryReader.document, fileURL: url, session: libraryReader,
                                      pdfTabVisible: home.showsLibraryDocument, canvasReuse: home.libraryCanvas)
                        .id(libraryReader.identity).modifier(RemileNavigationContent())
                        .modifier(WorkspaceVisibility(visible: home.showsLibraryDocument))
                }
                if !home.showsEditor && !home.showsLibraryDocument, displayedWorkspace || !home.opening {
                    HomeWorkspace(model: home, loadOnAppear: false, showsNavigation: false)
                        .modifier(RemileNavigationContent()).transition(.opacity)
                        .onAppear { displayedWorkspace = true }
                }
            }
        }
        .navigationTitle(windowTitle)
        .toolbar {
            if home.showsLibraryDocument {
                RemileToolbarItem(placement: .navigation) {
                    WorkspaceBackButton(title: home.libraryDocumentOrigin == .search ? "Back to Search" : "Back to Reference") {
                        home.showWorkspace(home.libraryDocumentOrigin)
                    }
                }
            } else if home.showsEditor, let url = reader.url {
                RemileToolbarItem(placement: .navigation) {
                    WorkspaceBackButton(title: "Back to workspace", action: home.returnFromEditor)
                }
                if case .pdf = reader.document.content {
                    RemileToolbarItem(placement: .primaryAction) {
                        RemileCommandMenu(title: "Document tools", iconOnly: true, commands: [
                            .init(title: "Convert to PDF…") { home.presentConversion() },
                            .init(title: "Compress PDF…") { home.presentCompression(reader.dirty ? nil : url) },
                            .init(title: "Combine PDFs…") { home.create(.combine, open: home.open) }
                        ]) { SymbolIcon(systemName: "plus") }.remileHelp("Document tools")
                    }
                }
            }
        }
    }

    private func texEditor(_ project: TeXProject) -> some View {
        let connection = overleaf.connection(for: project.root)
        return TeXWorkspace(
            project: project, close: home.returnFromEditor,
            backTitle: home.editorBackOpensOverleafLibrary ? "Back to Overleaf library" : "Back to workspace",
            title: overleaf.title(for: project.root), projectTags: connection.flatMap { overleaf.tags[$0.id] } ?? [],
            freeOverleaf: connection.map { overleaf.isFreeLimited($0) } ?? false,
            overleafConnection: connection, overleafLibrary: overleaf, previewCanvas: home.latexCanvas,
            connectionFailed: offerConnectionNotice,
            windowTitleChanged: { texWindowTitle = (project.identity, $0) },
            switcher: WorkspaceSwitcher(model: home),
            reviewArchiveChanged: { archive in
                if let connection, archive.projectID == connection.projectID { overleaf.comments[connection.id] = archive }
            }
        )
    }

    private var windowTitle: String {
        if home.showsEditor {
            if let writer = home.writer { return writer.title }
            if let project = home.texProject {
                if let texWindowTitle, texWindowTitle.id == project.identity { return texWindowTitle.title }
                return project.displayName
            }
        }
        if home.showsEditor || home.showsLibraryDocument {
            let session = home.foregroundReader
            if let url = session.url {
                return (home.references.title(for: url) ?? url.deletingPathExtension().lastPathComponent) + (session.dirty ? " •" : "")
            }
        }
        return overleaf.browsing ? "Overleaf library" : ""
    }

    private var offlineAwareContent: some View {
        workspaceContent
        .animation(reduceMotion ? nil : RemileMotion.navigation, value: home.focus)
        .frame(minWidth: 560, minHeight: 450)
        .background(theme.canvas)
        .overlay {
            if home.opening || home.openingLibraryDocument {
                DeferredProgress {
                    RemileProgress("Opening document…", layout: .stacked)
                        .padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: theme.cardRadius))
                }.allowsHitTesting(false)
            }
        }
        .task(id: waitingForNetwork) {
            guard waitingForNetwork else { return }
            for _ in 0..<3 {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                guard waitingForNetwork else { return }
            }
            offerConnectionNotice()
        }
        .remileDecision("Can’t reach Overleaf", isPresented: $showsConnectionNotice, action: "Go to Home",
                        cancel: "Keep Waiting", message: "Your project stays open while remile reconnects.") {
            home.showWorkspace(.home)
        }
    }

    var body: some View {
        offlineAwareContent
        .focusedSceneValue(\.workspaceHome, home)
        .remileNotice("Unable to open document", message: $home.error, when: home.showsEditor || home.showsLibraryDocument)
        .toolbarBackground(theme.canvas, for: .windowToolbar)
        .toolbarBackground(.visible, for: .windowToolbar)
        .tint(RemileStyle.accent)
        .background(WindowCloseGuard(reader: reader, home: home, showsTitle: !windowTitle.isEmpty))
        .task { await home.load() }
        .task { await overleaf.syncSharedCatalogue() }
        .onChange(of: overleafLiveSync) { _, enabled in home.texProject?.liveWorkspace.setLiveSync(enabled) }
        .onReceive(NotificationCenter.default.publisher(for: StoragePaths.changed)) { _ in
            Task { await overleaf.syncSharedCatalogue() }
        }
        .modifier(WelcomeTour(enabled: !home.showsEditor && !home.showsLibraryDocument && home.page == .home
                             && !home.opening && !home.settingsPresented && !home.guidePresented && !overleaf.presented && !overleaf.browsing,
                             progress: home.tour))
        .readerSettings(isPresented: $home.settingsPresented, initialPage: home.settingsPage ?? .general,
                        reconnectCopilotCompletion: home.reconnectCopilotCompletion)
        .onOpenURL { RemileWindows.shared.openExternalDocument($0) }
        .remileSheet(isPresented: $home.guidePresented) { UserGuide(takeTour: home.takeTour) }
        .remileSheet(isPresented: $home.convertPresented) { ConvertWorkspace(model: home.conversion) }
        .remileSheet(isPresented: $home.compressPresented) { CompressWorkspace(model: home.compression) }
        .remileSheet(isPresented: $home.combinePresented) { CombineWorkspace(model: home.combination, open: home.open) }
        .remileSheet(isPresented: $overleaf.connectionNoticePresented, onDismiss: overleaf.finishConnectionNotice) {
            OverleafConnectionNotice(agree: { overleaf.respondToConnectionNotice(agree: true) }, disagree: { overleaf.respondToConnectionNotice(agree: false) })
        }
        .remileSheet(isPresented: $overleaf.presented) { OverleafProjects(library: overleaf, open: home.openTeX, prepareRemoval: { root in
            if home.texProject?.root == root, !home.closeTeX(retainConnection: false) { return false }
            home.removeRecent(root); return true
        }) }
        .remileSheet(isPresented: Binding(get: { overleaf.review != nil }, set: { if !$0 && !overleaf.busy { overleaf.dismissReview() } })) {
            if let review = overleaf.review { OverleafComparison(library: overleaf, review: review, reload: home.refreshReviewedTeX) }
        }

        .remileNotice("Overleaf", message: $overleaf.error, when: !overleaf.presented && overleaf.review == nil)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: nil) { providers in
            HomeFileDrop.receive(providers) { home.handleDrop($0, target: .open) }; return true
        }
    }
}

/// Keep editor state and pending saves alive while another workspace is in front.
private struct WorkspaceVisibility: ViewModifier {
    let visible: Bool

    func body(content: Content) -> some View {
        content.opacity(visible ? 1 : 0).allowsHitTesting(visible)
            .disabled(!visible)
            .accessibilityElement(children: .contain)
            .accessibilityHidden(!visible).environment(\.workspaceForeground, visible)
    }
}

/// Preserve SwiftUI's window delegate while guarding native close actions.
struct WindowCloseGuard: NSViewRepresentable {
    let reader: ReadingSession
    let home: HomeModel
    var showsTitle = true
    func makeCoordinator() -> Coordinator { Coordinator(reader: reader, home: home) }
    final class AttachmentView: NSView {
        var attached: (@MainActor (NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { attached?(window) }
        }
    }
    func makeNSView(context: Context) -> AttachmentView {
        AttachmentView()
    }
    func updateNSView(_ view: AttachmentView, context: Context) {
        view.attached = { [coordinator = context.coordinator] window in
            coordinator.attach(window)
            // Keep the project in the Window menu. The toolbar already shows its editable name.
            let inlineTitle = home.showsEditor && home.texProject != nil
            let visibility: NSWindow.TitleVisibility = showsTitle && !inlineTitle ? .visible : .hidden
            if window.titleVisibility != visibility { window.titleVisibility = visibility }
        }
        DispatchQueue.main.async {
            if let window = view.window { view.attached?(window) }
        }
    }
    final class Coordinator: NSObject, NSWindowDelegate {
        let reader: ReadingSession
        let home: HomeModel
        weak var previous: NSWindowDelegate?
        var titlebarDrag: TitlebarDrag?
        init(reader: ReadingSession, home: HomeModel) { self.reader = reader; self.home = home }
        @MainActor func attach(_ window: NSWindow) {
            guard window.delegate !== self else { return }
            previous = window.delegate
            titlebarDrag = TitlebarDrag(window: window)
            window.delegate = self
            RemileWindows.shared.register(home, window: window)
        }
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            (previous?.windowShouldClose?(sender) ?? true) && home.libraryReader.confirmLeaving(in: sender) &&
                reader.confirmLeaving(in: sender) && home.shelter.reader.confirmLeaving(in: sender) &&
                home.closeTeX(retainConnection: false, in: sender)
        }
        func windowDidBecomeKey(_ notification: Notification) {
            if let window = notification.object as? NSWindow { RemileWindows.shared.register(home, window: window) }
            previous?.windowDidBecomeKey?(notification)
        }
        func windowWillClose(_ notification: Notification) {
            titlebarDrag = nil
            if let window = notification.object as? NSWindow { RemileWindows.shared.remove(window) }
            previous?.windowWillClose?(notification)
        }
        override func responds(to selector: Selector!) -> Bool { super.responds(to: selector) || previous?.responds(to: selector) == true }
        override func forwardingTarget(for selector: Selector!) -> Any? { previous?.responds(to: selector) == true ? previous : super.forwardingTarget(for: selector) }
    }
}

/// Window-local documents with one active target for commands and the CLI.
@MainActor
final class RemileWindows: ObservableObject {
    static let shared = RemileWindows()
    @Published private(set) var active: HomeModel?
    var createWindow: (() -> Void)?
    private var createDocumentWindow: ((URL) -> Void)?
    private var entries: [ObjectIdentifier: (NSWindow, HomeModel)] = [:]
    private var pending: [(HomeModel) -> Void] = []
    private var pendingExternalDocuments: [URL] = []
    private var openingDocumentWindows = Set<URL>()
    private var opening = false
    private struct PDFTabRequest {
        let url: URL
        let path: String
        let parent: ObjectIdentifier
        let external: Bool
    }
    private var pdfTabs: [PDFTabRequest] = []
    private var preparingPDFTab: PDFTabRequest?
    private var preparedPDFTab: (request: PDFTabRequest, document: PreparedReadingDocument)?
    private var pdfTabParents: [ObjectIdentifier: PDFTabRequest] = [:]
    private var pdfGroups: [[ObjectIdentifier]] = []
    private let index: LibraryIndex
    init(index: LibraryIndex = .shared) { self.index = index }
    var models: [HomeModel] { entries.values.map { $0.1 } }
    func window(for model: HomeModel) -> NSWindow? { entries.values.first { $0.1 === model }?.0 }
    func isPDFOpenInReader(_ url: URL) -> Bool {
        let target = url.resolvingSymlinksInPath().standardizedFileURL
        return entries.values.contains { _, home in
            [home.reader, home.libraryReader].contains { reader in
                guard case .pdf = reader.document.content else { return false }
                return reader.url?.resolvingSymlinksInPath().standardizedFileURL == target
            }
        }
    }

    func focusOpenTeXProject(_ root: URL, selecting source: String? = nil) -> Bool {
        guard let (window, home) = entries.values.first(where: { $0.1.texProject?.root == root.standardizedFileURL }) else { return false }
        if let source { home.texProject?.selectOpenedSource(source) }
        home.resumeEditor()
        window.makeKeyAndOrderFront(nil)
        active = home
        return true
    }

    func bindOpeningWindows(home: @escaping () -> Void, document: @escaping (URL) -> Void) {
        createWindow = home
        createDocumentWindow = document
        let requests = pendingExternalDocuments
        pendingExternalDocuments.removeAll()
        for request in requests { openExternalDocument(request) }
    }

    func makeHome(externalDocument: URL? = nil, recordRecent: Bool = true) -> HomeModel {
        let model = HomeModel(index: index)
        if let externalDocument {
            model.closesWithDocument = true
            model.windowOpeningDocument = externalDocument
            model.open(externalDocument, inNewPDFTab: false, recordRecent: recordRecent)
        } else if let prepared = preparedPDFTab {
            preparedPDFTab = nil
            model.openPreparedDocument(prepared.document, recordRecent: recordRecent)
            model.closesWithDocument = prepared.request.external || entries[prepared.request.parent]?.1.closesWithDocument == true
            pdfTabParents[ObjectIdentifier(model)] = prepared.request
        } else if active == nil, !pendingExternalDocuments.isEmpty {
            let url = pendingExternalDocuments.removeFirst()
            model.windowOpeningDocument = url
            model.open(url, inNewPDFTab: false, recordRecent: recordRecent)
        }
        return model
    }
    private func prepareNextPDFTab() {
        guard preparingPDFTab == nil, preparedPDFTab == nil, pdfTabParents.isEmpty,
              !pdfTabs.isEmpty, createWindow != nil else { return }
        let request = pdfTabs.removeFirst()
        preparingPDFTab = request
        Task { @MainActor in
            defer { preparingPDFTab = nil; prepareNextPDFTab() }
            do {
                let document = try await PreparedReadingDocument.load(request.url)
                guard entries[request.parent] != nil, let createWindow else { return }
                preparedPDFTab = (request, document)
                createWindow()
            } catch { entries[request.parent]?.1.error = error.localizedDescription }
        }
    }
    func register(_ model: HomeModel, window: NSWindow) {
        let isNew = entries[ObjectIdentifier(window)] == nil
        window.animationBehavior = .none
        if model.closesWithDocument { window.tabbingMode = .disallowed }
        entries[ObjectIdentifier(window)] = (window, model)
        if window.isKeyWindow || active == nil { active = model }
        opening = false
        let actions = pending; pending = []
        for action in actions { action(model) }
        if let url = model.windowOpeningDocument {
            openingDocumentWindows.remove(url)
            model.windowOpeningDocument = nil
            focusExternalWindow(window)
        }
        if isNew, let request = pdfTabParents.removeValue(forKey: ObjectIdentifier(model)) {
            defer { prepareNextPDFTab() }
            let parentID = request.parent
            guard let parent = entries[parentID]?.0 else { return }
            let windowID = ObjectIdentifier(window)
            if let group = pdfGroups.firstIndex(where: { $0.contains(parentID) }) { pdfGroups[group].append(windowID) }
            else { pdfGroups.append([parentID, windowID]) }
            parent.tabbingMode = .disallowed
            window.tabbingMode = .disallowed
            if window.frame != parent.frame { window.setFrame(parent.frame, display: false) }
            if request.external { NSApp.activate(ignoringOtherApps: true) }
            selectDocumentTab(windowID)
        }
    }
    struct PDFTab: Identifiable {
        let id: ObjectIdentifier
        let title: String
        let url: URL
        let selected: Bool
    }
    func documentTabs(for reader: ReadingSession) -> [PDFTab] {
        guard let window = entries.values.first(where: { $0.1.reader === reader })?.0 else { return [] }
        let ids = pdfGroups.first(where: { $0.contains(ObjectIdentifier(window)) }) ?? [ObjectIdentifier(window)]
        return ids.compactMap { id in
            guard let home = entries[id]?.1,
                  let url = home.reader.url, url.pathExtension.lowercased() == "pdf" else { return nil }
            return PDFTab(id: id, title: url.deletingPathExtension().lastPathComponent, url: url, selected: home.reader === reader)
        }
    }
    func selectDocumentTab(_ id: ObjectIdentifier) {
        guard let (window, selected) = entries[id] else { return }
        window.animationBehavior = .none
        let others = (pdfGroups.first(where: { $0.contains(id) }) ?? [])
            .filter { $0 != id }.compactMap { entries[$0] }
        for (other, home) in others where other.isVisible {
            home.reader.pdfSession?.persistReadingPosition()
            if window.frame != other.frame { window.setFrame(other.frame, display: false) }
        }
        // Swap the retained surfaces in one flush, without native window expansion.
        selected.reader.setPDFTabVisible(true)
        window.orderFront(nil); window.makeKey()
        for (other, home) in others {
            if other.isVisible {
                other.animationBehavior = .none
                other.orderOut(nil)
            }
            home.reader.setPDFTabVisible(false)
        }
        active = selected
    }
    func closeDocumentTab(_ id: ObjectIdentifier) { entries[id]?.0.performClose(nil) }
    func addDocumentTab(for reader: ReadingSession) {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.pdf]; panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        _ = openDroppedPDFs(panel.urls, for: reader)
    }
    @discardableResult func openDroppedPDFs(_ urls: [URL], for reader: ReadingSession) -> Bool {
        guard !urls.isEmpty, urls.count <= 32, urls.allSatisfy({ $0.isFileURL && $0.pathExtension.lowercased() == "pdf" }),
              let home = entries.values.first(where: { $0.1.reader === reader })?.1 else { return false }
        for url in urls { home.open(url) }
        return true
    }
    /// Tabs reuse independent document, annotation and CLI sessions without reloading PDF data.
    func openPDFTab(_ url: URL, from model: HomeModel, external: Bool = false) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        if let existing = entries.values.first(where: { $0.1.reader.url?.resolvingSymlinksInPath().standardizedFileURL.path == path }) {
            existing.1.resumeEditor()
            selectDocumentTab(ObjectIdentifier(existing.0))
            return true
        }
        guard case .pdf = model.reader.document.content, model.reader.url != nil,
              let parent = entries.values.first(where: { $0.1 === model })?.0,
              createWindow != nil else { return false }
        if preparingPDFTab?.path == path || preparedPDFTab?.request.path == path
            || pdfTabParents.values.contains(where: { $0.path == path }) || pdfTabs.contains(where: { $0.path == path }) {
            return true
        }
        pdfTabs.append(PDFTabRequest(url: url, path: path, parent: ObjectIdentifier(parent), external: external))
        prepareNextPDFTab()
        return true
    }
    func openExternalDocument(_ url: URL) {
        guard url.isFileURL else { return }
        let url = url.resolvingSymlinksInPath().standardizedFileURL
        let pdf = url.pathExtension.lowercased() == "pdf"
        let source = url.pathExtension.lowercased() == "tex"
        for (window, model) in entries.values {
            if let project = model.texProject,
               project.root.resolvingSymlinksInPath().standardizedFileURL == url || (source && project.sourceRelativePath(url) != nil) {
                if !model.pdfSearchEditing.hasPendingEdits {
                    if let file = project.sourceRelativePath(url) { project.selectOpenedSource(file) }
                    model.resumeEditor()
                }
                focusExternalWindow(window)
                return
            }
            let documents = [model.openingDocument, model.reader.url, model.writer?.url]
            if documents.contains(where: { $0?.resolvingSymlinksInPath().standardizedFileURL == url }) {
                if !model.pdfSearchEditing.hasPendingEdits { model.resumeEditor() }
                if pdf, model.reader.url != nil {
                    NSApp.activate(ignoringOtherApps: true)
                    selectDocumentTab(ObjectIdentifier(window))
                } else { focusExternalWindow(window) }
                return
            }
        }
        if pdf, let reader = NSApp.orderedWindows.lazy.compactMap({ self.entries[ObjectIdentifier($0)] })
            .first(where: { $0.0.attachedSheet == nil && $0.1.showsEditor &&
                $0.1.reader.url?.pathExtension.lowercased() == "pdf" })?.1,
           openPDFTab(url, from: reader, external: true) { return }
        if let active, active.canOpenExternalInPlace, NSApp.modalWindow == nil,
           let window = entries.values.first(where: { $0.1 === active })?.0, window.attachedSheet == nil {
            active.open(url, inNewPDFTab: false)
            focusExternalWindow(window)
        } else if let createDocumentWindow {
            guard openingDocumentWindows.insert(url).inserted else { return }
            createDocumentWindow(url)
        } else if !pendingExternalDocuments.contains(url) {
            pendingExternalDocuments.append(url)
        }
    }

    private func focusExternalWindow(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        active = entries[ObjectIdentifier(window)]?.1
    }
    func tabID(for token: String) -> ObjectIdentifier? {
        entries.keys.first { String(describing: $0) == token }
    }
    func moveDocumentTab(_ id: ObjectIdentifier, to target: ObjectIdentifier, after: Bool) {
        guard id != target, entries[id] != nil, entries[target] != nil else { return }
        objectWillChange.send()
        let sourceGroup = pdfGroups.first(where: { $0.contains(id) }) ?? [id]
        let destination = pdfGroups.first(where: { $0.contains(target) }) ?? [target]
        pdfGroups.removeAll { $0.contains(id) || $0.contains(target) }
        if !destination.contains(id) {
            let remainder = sourceGroup.filter { $0 != id }
            if !remainder.isEmpty { pdfGroups.append(remainder) }
        }
        var reordered = destination.filter { $0 != id }
        guard let index = reordered.firstIndex(of: target) else { return }
        reordered.insert(id, at: index + (after ? 1 : 0))
        pdfGroups.append(reordered)
        if !destination.contains(id), let next = sourceGroup.first(where: { $0 != id }) {
            selectDocumentTab(next)
        }
        selectDocumentTab(id)
    }
    func detachDocumentTab(_ id: ObjectIdentifier, at point: NSPoint) {
        guard let window = entries[id]?.0,
              let groupIndex = pdfGroups.firstIndex(where: { $0.contains(id) }),
              pdfGroups[groupIndex].count > 1 else { return }
        objectWillChange.send()
        pdfGroups[groupIndex].removeAll { $0 == id }
        if let next = pdfGroups[groupIndex].first { selectDocumentTab(next) }
        entries[id]?.1.reader.setPDFTabVisible(true)
        window.setFrameTopLeftPoint(NSPoint(x: point.x - min(120, window.frame.width / 2), y: point.y + 40))
        window.makeKeyAndOrderFront(nil)
        active = entries[id]?.1
    }
    func remove(_ window: NSWindow) {
        objectWillChange.send()
        let id = ObjectIdentifier(window)
        let removed = entries.removeValue(forKey: id)?.1
        pdfTabs.removeAll { $0.parent == id }
        if let index = pdfGroups.firstIndex(where: { $0.contains(id) }) {
            pdfGroups[index].removeAll { $0 == id }
            let remaining = pdfGroups[index]
            if remaining.isEmpty { pdfGroups.remove(at: index) }
            if active === removed, let next = remaining.first { selectDocumentTab(next) }
        }
        if active === removed { active = entries.values.first?.1 }
    }
    func perform(_ action: @escaping (HomeModel) -> Void) {
        if let active { action(active) }
        else { pending.append(action); _ = requestHome() }
    }
    func requestHome() -> HomeModel? {
        if active == nil, !opening, let createWindow { opening = true; createWindow() }
        return active
    }
}
