import AppKit
import PDFKit
import SwiftUI

@MainActor
final class SearchPDFModel: ObservableObject {
    @Published private(set) var document: PDFDocument?
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var selectionAvailable = false
    @Published private(set) var saving = false
    @Published private(set) var canUndoHighlight = false
    @Published var editMessage: String?
    @Published var citationMessage: String?
    let protection = PDFEditProtection()
    let canvas = PDFCanvasReuse<PDFSelectionView>()
    @Published private(set) var hasPendingEdits = false
    private var stagedGraph: PDFCommentGraph?
    private var stagedHighlights: [[(PDFPage, PDFAnnotation)]] = []
    private let highlightStore = PDFHighlightStore()
    @Published private(set) var referenceFingerprint: String?
    private var digest: Data? {
        didSet { referenceFingerprint = digest?.map { String(format: "%02x", $0) }.joined() }
    }
    private var undoData: Data?
    private var restoredPage: Int?
    private weak var view: PDFView?
    private var selectionObserver: NSObjectProtocol?
    private var path: String?
    private var revision: UUID?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private struct Loaded: @unchecked Sendable { let document: PDFDocument; let digest: Data }
    deinit {
        task?.cancel()
        if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
    }
    func show(_ hit: LibraryHit?, revision: UUID? = nil) {
        if hasPendingEdits, (path != hit?.path || self.revision != revision), !confirmLeaving() { return }
        guard let hit else { close(); error = nil; return }
        if path == hit.path, self.revision == revision, loading || document != nil { return }
        task?.cancel(); generation = UUID(); error = nil; citationMessage = nil
        protection.finish(); stagedGraph = nil; stagedHighlights = []; hasPendingEdits = false
        document = nil; path = hit.path; self.revision = revision; loading = true
        restoredPage = nil; digest = nil; undoData = nil; canUndoHighlight = false; editMessage = nil; selectionAvailable = false
        let token = generation
        task = Task { [weak self] in
            defer { if self?.generation == token { self?.task = nil } }
            let worker = Task.detached(priority: .userInitiated) { () throws -> Loaded in
                try Task.checkCancellation()
                let data = try Data(contentsOf: URL(fileURLWithPath: hit.path), options: .mappedIfSafe)
                guard let document = PDFDocument(data: data), !document.isLocked else { throw CocoaError(.fileReadCorruptFile) }
                return Loaded(document: document, digest: Data(try SourceDigest.cancellableSHA256(data)))
            }
            do {
                let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled, let self, generation == token else { return }
                document = result.document; protection.configure(result.document); digest = result.digest; loading = false
            } catch {
                guard let self, generation == token else { return }
                loading = false; self.error = "Document unavailable. Update the Library index."
            }
        }
    }
    func containsKeyboardResponder(_ responder: NSView?) -> Bool {
        guard let responder, let view else { return false }
        return responder === view || responder.isDescendant(of: view)
    }
    func attach(_ view: PDFView) {
        if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
        self.view = view
        selectionObserver = NotificationCenter.default.addObserver(forName: .PDFViewSelectionChanged, object: view, queue: .main) { [weak self, weak view] _ in
            MainActor.assumeIsolated { self?.selectionAvailable = view?.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
        }
    }
    func detach(_ view: PDFView) {
        guard self.view === view else { return }
        if let document { rememberPage(in: document) }
        if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver); self.selectionObserver = nil }
        self.view = nil
    }
    private func editableURL() -> URL? {
        guard let path else { return nil }
        let url = URL(fileURLWithPath: path)
        guard !RemileWindows.shared.isPDFOpenInReader(url), NSDocumentController.shared.document(for: url) == nil else {
            editMessage = "Close this PDF in the reader before editing here."
            return nil
        }
        return url
    }
    func authoriseEditing(of requested: PDFDocument) {
        guard requested === document, protection.isLocked, !protection.restricted,
              !saving, let url = editableURL(), let digest else { return }
        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard PDFHighlightStore.digest(data) == digest else { throw PDFHighlightStore.Failure.changed }
            try protection.authorise(data: data)
            objectWillChange.send()
        } catch { editMessage = error.localizedDescription }
    }
    @discardableResult func saveChanges() -> Bool {
        guard hasPendingEdits, !saving, let document, let graph = stagedGraph, let digest, let url = editableURL() else { return !hasPendingEdits }
        do {
            saving = true; defer { saving = false }
            let data = try graph.serialize(document)
            try PDFHighlightStore.replace(url: url, expected: digest, data: data)
            rememberPage(in: document)
            self.document = PDFDocument(data: data); self.digest = PDFHighlightStore.digest(data)
            stagedGraph = nil; stagedHighlights = []; hasPendingEdits = false; canUndoHighlight = false
            protection.committed(); editMessage = nil; selectionAvailable = false
            return true
        } catch { editMessage = error.localizedDescription; return false }
    }
    func discardChanges() {
        guard let path else { return }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
            if let document { rememberPage(in: document) }
            document = PDFDocument(data: data); digest = PDFHighlightStore.digest(data)
            stagedGraph = nil; stagedHighlights = []; hasPendingEdits = false; canUndoHighlight = false
            protection.configure(document); editMessage = nil; selectionAvailable = false
        } catch { editMessage = error.localizedDescription }
    }
    @discardableResult func confirmLeaving(in window: NSWindow? = nil) -> Bool {
        guard hasPendingEdits else { return true }
        let document = path.map { URL(fileURLWithPath: $0).lastPathComponent }
        switch RemileSaveDecision.run(title: "Save PDF highlights?", document: document, in: window) {
        case .save: return saveChanges()
        case .discard: discardChanges(); return !hasPendingEdits
        case .cancel: return false
        }
    }
    func highlight(selection captured: PDFSelection? = nil, color chosenColor: HighlightColor? = nil) {
        guard !saving, let document, let selection = captured ?? view?.currentSelection, let digest, let url = editableURL() else { return }
        let regions = HighlightRegion.make(selection: selection, document: document), chosen = chosenColor ?? HighlightColor.preferred
        guard !regions.isEmpty else { editMessage = "Select text to highlight."; return }
        if protection.requiresConsent {
            if protection.isLocked { protection.refuse(); return }
            do {
                let source = try Data(contentsOf: url, options: .mappedIfSafe)
                guard PDFHighlightStore.digest(source) == digest, try protection.allowEdit(data: source) else { throw PDFHighlightStore.Failure.changed }
                try PDFEditing.validate(document, annotationsOnly: true)
                let graph = stagedGraph ?? PDFCommentGraph(document: document, sourceData: source, allowSignatureChanges: true)
                stagedGraph = graph
                let marks = try PDFEditing.highlights(for: selection, in: document, color: chosen)
                for (page, note) in marks { page.addAnnotation(note); graph.add(note, parent: nil) }
                stagedHighlights.append(marks); hasPendingEdits = true; canUndoHighlight = true
                view?.clearSelection(); view?.needsDisplay = true; editMessage = nil
            } catch { editMessage = error.localizedDescription }
            return
        }
        saving = true; editMessage = nil
        Task {
            do {
                let result = try await highlightStore.add(url: url, expected: digest, regions: regions, color: chosen)
                if path == url.path && self.document === document {
                    rememberPage(in: document)
                    self.document = result.document; self.digest = result.digest; undoData = result.previous; canUndoHighlight = true; selectionAvailable = false
                }
            } catch { if path == url.path { editMessage = error.localizedDescription } }
            saving = false
        }
    }
    func undoHighlight() {
        if let last = stagedHighlights.popLast() {
            for (page, note) in last { page.removeAnnotation(note); stagedGraph?.remove(note) }
            hasPendingEdits = !stagedHighlights.isEmpty; canUndoHighlight = hasPendingEdits
            if !hasPendingEdits { stagedGraph = nil; protection.committed() }
            view?.needsDisplay = true; return
        }
        guard !saving, let document, let data = undoData, let digest, let url = editableURL() else { return }
        saving = true; editMessage = nil
        Task {
            do {
                let restored = try await highlightStore.restore(url: url, expected: digest, data: data)
                if path == url.path && self.document === document {
                    rememberPage(in: document)
                    self.document = PDFDocument(data: data); self.digest = restored; undoData = nil; canUndoHighlight = false; selectionAvailable = false
                }
            } catch { if path == url.path { editMessage = error.localizedDescription } }
            saving = false
        }
    }
    private func rememberPage(in document: PDFDocument) {
        restoredPage = nil
        guard let page = view?.currentPage, page.document === document else { return }
        let index = document.index(for: page)
        if index != NSNotFound { restoredPage = index + 1 }
    }
    func takeRestoredPage() -> Int? { defer { restoredPage = nil }; return restoredPage }
    func close() {
        guard !hasPendingEdits else { return }
        protection.finish(); stagedGraph = nil; stagedHighlights = []
        task?.cancel(); task = nil; generation = UUID(); document = nil; path = nil; revision = nil; loading = false; restoredPage = nil; selectionAvailable = false; undoData = nil; digest = nil; canUndoHighlight = false; editMessage = nil
        citationMessage = nil
        if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }; selectionObserver = nil; view = nil
    }
}

struct SearchPDFPreview: View {
    private struct DocumentRequest: Equatable {
        let hitID: String?
        let revision: UUID
    }
    let hit: LibraryHit?
    let query: String
    let revision: UUID
    let open: (URL) -> Void
    var revealID: UUID? = nil
    var citation: AssistantCitation? = nil
    var askSelection: ((PDFSelectionContext) -> Void)? = nil
    let resultNavigation: SearchResultNavigation?
    let citationDestination: ReferenceSaveButton.CitationDestination?
    private let ownsModel: Bool
    @StateObject private var presentation = Presentation()
    private final class Presentation: ObservableObject { @Published var translation: SelectionTranslation? }
    @StateObject private var model = SearchPDFModel()
    @State private var documentFocused = false
    @Environment(\.workspaceForeground) private var workspaceForeground
    @AppStorage(HighlightColor.preference) private var highlightColor: HighlightColor = .yellow
    @StateObject private var zoom = ReaderZoom()
    init(hit: LibraryHit?, query: String, revision: UUID, open: @escaping (URL) -> Void, revealID: UUID? = nil, citation: AssistantCitation? = nil,
         askSelection: ((PDFSelectionContext) -> Void)? = nil, editing: SearchPDFModel? = nil,
         resultNavigation: SearchResultNavigation? = nil,
         citationDestination: ReferenceSaveButton.CitationDestination? = nil) {
        self.hit = hit; self.query = query; self.revision = revision; self.open = open; self.revealID = revealID; self.citation = citation; self.askSelection = askSelection
        self.resultNavigation = resultNavigation
        self.citationDestination = citationDestination
        ownsModel = editing == nil
        _model = StateObject(wrappedValue: editing ?? SearchPDFModel())
    }
    var body: some View {
        VStack(spacing: 0) {
            if let hit {
                VStack(spacing: 4) {
                    SearchPreviewToolbar(location: hit.location, navigation: resultNavigation, zoom: zoom) {
                        Text(hit.name).font(RemileType.heading).lineLimit(2).multilineTextAlignment(.leading).remileHelp(hit.name)
                            .contentShape(Rectangle())
                            .contextMenu { SearchOpenPDFButton(hit: hit, query: query, open: open) }
                    } action: {
                        ReferenceSaveButton(source: URL(fileURLWithPath: hit.path), fingerprint: model.referenceFingerprint, passage: citation,
                                            citationDestination: citationDestination).id(hit.path + revision.uuidString)
                    } evidence: {
                        if hit.assessment != nil {
                            WorkspaceRule()
                            EvidenceExcerpt(hit: hit)
                            WorkspaceRule()
                        }
                    } tools: {
                        markupTools
                    }
                    if model.hasPendingEdits || model.saving {
                        HStack(spacing: 8) {
                            Spacer()
                            if model.saving { RemileProgress().controlSize(.small) }
                            if model.hasPendingEdits {
                                Button("Discard") { model.discardChanges() }.disabled(model.saving)
                                Button("Save") { _ = model.saveChanges() }
                                    .buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(model.saving)
                            }
                        }
                    }
                }.padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity)
                    .background { WorkspaceFocusBar(focused: workspaceForeground && documentFocused && model.document != nil) }
                if let message = model.editMessage { Text(message).font(RemileType.caption).foregroundStyle(.secondary).padding([.horizontal, .bottom], 12) }
                if let message = model.citationMessage { Text(message).font(RemileType.caption).foregroundStyle(.secondary).padding([.horizontal, .bottom], 12) }
                WorkspaceRule()
                if model.loading { RemileProgress("Loading PDF…", layout: .stacked).frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if let error = model.error { RemileEmptyState(error, systemImage: "exclamationmark.triangle") }
                else if let document = model.document {
                    if hit.page > 0 && hit.page <= document.pageCount {
                        PDFContentNoticeOverlay { notice in
                            SearchPDFCanvas(document: document, page: hit.page, query: query, editing: model,
                                            revealID: revealID, citation: citation, zoom: zoom, selectionActions: selectionActions(hit, notice: notice))
                        }
                    } else { RemileEmptyState("Page changed. Update the Library index.", systemImage: "arrow.clockwise") }
                }
            } else { RemileEmptyState(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Search your library" : "Select a result", systemImage: "doc.text.magnifyingglass").frame(maxWidth: .infinity, maxHeight: .infinity) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(WindowResponderObserver { responder in
                let focused = model.containsKeyboardResponder(responder)
                if documentFocused != focused { documentFocused = focused }
            })
            .focusedSceneValue(\.searchPDFZoom, hit != nil && model.document != nil && !model.loading
                ? { zoom.step($0, fine: true) } : nil)
            .task(id: DocumentRequest(hitID: hit?.id, revision: revision)) { model.show(hit, revision: revision) }
            .onDisappear { if ownsModel { model.close() } }
            .modifier(SelectionTranslationModifier(request: $presentation.translation))
    }
    private var markupTools: some View {
        HStack(spacing: 4) {
            if model.protection.requiresConsent {
                PDFProtectionButton(protection: model.protection, document: model.document, unlock: model.authoriseEditing)
            }
            Button { model.highlight() } label: {
                SymbolIcon(systemName: "highlighter", opticalOffset: RemileSymbol.highlighterOffset)
            }
            .remileHelp("Highlight selected text and save to PDF").accessibilityLabel("Highlight selected text")
            .disabled(!model.selectionAvailable || model.saving)
            RemileCommandMenu(title: "Default highlight colour", iconOnly: true, commands: highlightCommands) {
                SymbolIcon(systemName: "circle.fill").foregroundStyle(Color(nsColor: highlightColor.color))
            }
            .remileHelp("Default highlight colour · \(highlightColor.name)").accessibilityValue(highlightColor.name)
            Button { model.undoHighlight() } label: { SymbolIcon(systemName: "arrow.uturn.backward") }
                .disabled(!model.canUndoHighlight || model.saving)
                .accessibilityLabel("Undo last highlight").remileHelp("Undo last highlight")
        }.buttonStyle(RemileToolStyle()).fixedSize()
    }

    private var highlightCommands: [RemileMenuCommand] {
        HighlightColor.markupColors.map { color in
            .init(title: color.name, checked: highlightColor == color, swatch: Color(nsColor: color.color)) {
                highlightColor = color
            }
        }
    }

    private func selectionActions(_ hit: LibraryHit, notice: @escaping (PDFContentMenu.Notice?) -> Void) -> PDFSelectionActions {
        PDFSelectionActions(highlight: { context, color in
            guard context.document === model.document else { return }; model.highlight(selection: context.selection, color: color)
        }, addNote: { context in
            if model.protection.isLocked { model.protection.refuse(); return }
            guard context.document === model.document, let passage = context.passages(path: hit.path).first else { return }
            let destination = LibraryHit(path: hit.path, folderID: hit.folderID, page: passage.location.unit, excerpt: passage.text, score: 0)
            ReaderNavigation.shared.reveal(destination, query: "", noteExcerpt: passage.text); open(URL(fileURLWithPath: hit.path))
        }, ask: { context in
            guard context.document === model.document else { return }; askSelection?(context)
        }, translate: { context in
            guard context.document === model.document else { return }; presentation.translation = SelectionTranslation(text: context.text)
        }, canAnnotate: { _ in !model.saving }, contentNotice: notice)
    }
}

struct SearchOpenPDFButton: View {
    let hit: LibraryHit
    let query: String
    let open: (URL) -> Void

    var body: some View {
        Button("Open PDF") {
            ReaderNavigation.shared.reveal(hit, query: query)
            open(URL(fileURLWithPath: hit.path))
        }
    }
}

struct SearchPDFCanvas: NSViewRepresentable {
    let document: PDFDocument
    let page: Int
    let query: String
    var editing: SearchPDFModel? = nil
    var revealID: UUID? = nil
    var citation: AssistantCitation? = nil
    var zoom: ReaderZoom? = nil
    var selectionActions = PDFSelectionActions()
    @MainActor final class Coordinator {
        var page = 0; var query = ""; var citationID: UUID?; var revealID: UUID?
        let highlights = SearchPDFHighlights()
        weak var editing: SearchPDFModel?
        weak var zoom: ReaderZoom?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> PDFView {
        let view = editing?.canvas.take { PDFSelectionView() } ?? PDFSelectionView()
        view.selectionActions = selectionActions; editing?.attach(view); view.autoScales = true; view.displayMode = .singlePageContinuous
        context.coordinator.editing = editing
        context.coordinator.zoom = zoom
        view.pageOverlayViewProvider = context.coordinator.highlights
        zoom?.attach(view)
        view.displayDirection = .vertical; view.backgroundColor = .windowBackgroundColor
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        update(view, coordinator: context.coordinator)
    }
    func update(_ view: PDFView, coordinator: Coordinator) {
        (view as? PDFSelectionView)?.selectionActions = selectionActions
        let changed = view.document !== document
        guard changed || coordinator.page != page || coordinator.query != query || coordinator.citationID != citation?.id || coordinator.revealID != revealID else { return }
        coordinator.page = page; coordinator.query = query; coordinator.citationID = citation?.id; coordinator.revealID = revealID
        let destination = changed ? editing?.takeRestoredPage() ?? page : page
        let target = document.page(at: destination - 1)
        var missingCitation = false
        coordinator.highlights.duringReveal(on: target) {
            coordinator.highlights.update(query: query, citation: citation)
            if changed { view.document = document }
            view.highlightedSelections = []
            guard let target else { return }
            let firstMatch = coordinator.highlights.selections(on: target).first
            missingCitation = citation != nil && firstMatch == nil
            view.go(to: target)
            zoom?.completePendingFit(in: view)
            if let firstMatch { view.go(to: firstMatch) }
        }
        guard target != nil else { return }
        // PDFKit finalises page layout after the representable update.
        DispatchQueue.main.async { [weak view, weak document, weak coordinator, weak editing, page, query, citationID = citation?.id, revealID, missingCitation] in
            guard let view, let document, let coordinator, view.document === document, coordinator.page == page,
                  coordinator.query == query, coordinator.citationID == citationID, coordinator.revealID == revealID else { return }
            editing?.citationMessage = missingCitation ? "Passage not found on this page." : nil
            view.highlightedSelections = []
            view.setCurrentSelection(nil, animate: false)
            view.needsDisplay = true
        }
    }
    static func selections(on page: PDFPage, query: String) -> [PDFSelection] {
        guard !query.isEmpty, let string = page.string else { return [] }
        var seen = Set<String>()
        return SearchText.matches(string, query: query).compactMap { match in
            guard seen.insert(NSStringFromRange(match.range)).inserted, let selection = page.selection(for: match.range) else { return nil }
            selection.color = HighlightColor.yellow.color.withAlphaComponent(0.45)
            return selection
        }
    }
    static func dismantleNSView(_ view: PDFView, coordinator: Coordinator) {
        (view as? PDFSelectionView)?.selectionActions = PDFSelectionActions()
        coordinator.editing?.detach(view)
        coordinator.zoom?.detach(view)
        view.clearSelection()
        view.highlightedSelections = []
        view.pageOverlayViewProvider = nil
        view.document = nil
        coordinator.editing?.canvas.store(view)
    }
}
