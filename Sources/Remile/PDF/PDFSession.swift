import PDFKit
import Combine

final class PDFSession: NSObject, ObservableObject {
    struct Match: Identifiable {
        let id = UUID()
        let selection: PDFSelection
        let page: Int
        let text: String
    }
    static let searchMatchLimit = 500
    struct Comment: Identifiable {
        let id: ObjectIdentifier
        let annotation: PDFAnnotation
        let page: PDFPage
        let pageNumber: Int
        let author: String
        let text: String
        let parent: ObjectIdentifier?
    }
    enum Sidebar: String, CaseIterable { case pages = "Pages", outline = "Outline", search = "Search", comments = "Notes", highlights = "Highlights" }
    /// Link Contents are accessibility descriptions, not a review conversation.
    static func isReviewComment(_ annotation: PDFAnnotation) -> Bool {
        PDFCommentExport.isReviewComment(annotation)
    }

    struct Thread: Identifiable {
        let root: Comment
        var replies: [Comment]
        var id: ObjectIdentifier { root.id }
    }
    private var commentPresentation: (threads: [Thread], indices: [ObjectIdentifier: Int])?

    @Published var noteQuery = "" { didSet { filteredCommentThreads = nil } }
    private var filteredCommentThreads: [Thread]?

    var visibleThreads: [Thread] {
        if let filteredCommentThreads { return filteredCommentThreads }
        let query = noteQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = query.isEmpty ? threads : threads.filter { thread in
            ([thread.root] + thread.replies).contains {
                $0.text.localizedStandardContains(query) || $0.author.localizedStandardContains(query)
            }
        }
        filteredCommentThreads = result
        return result
    }

    var threads: [Thread] {
        if let commentPresentation { return commentPresentation.threads }
        let indices = Dictionary(comments.enumerated().map { ($0.element.id, $0.offset) },
                                 uniquingKeysWith: { first, _ in first })
        var groups: [ObjectIdentifier: [Comment]] = [:]
        for comment in comments {
            var root = comment
            if root.parent != nil {
                var visited: Set<ObjectIdentifier> = [root.id]
                while let parent = root.parent, let index = indices[parent], visited.insert(parent).inserted {
                    root = comments[index]
                }
            }
            groups[root.id, default: []].append(comment)
        }
        let threads = comments.compactMap { root -> Thread? in
            guard let members = groups[root.id] else { return nil }
            return Thread(root: root, replies: members.filter { $0.id != root.id })
        }
        commentPresentation = (threads, indices)
        return threads
    }

    func parentComment(of comment: Comment) -> Comment? {
        guard let parent = comment.parent else { return nil }
        _ = threads
        return commentPresentation?.indices[parent].map { comments[$0] }
    }

    @Published var query = ""
    @Published var caseSensitive = false
    @Published var sidebar: Sidebar = .pages
    @Published var showsSidebar = false
    @Published var twoPage = false
    @Published var firstPageAlone = false
    @Published var isEditing = false
    let protection = PDFEditProtection()
    @Published var drawingTool: PDFDrawingTool?
    @Published var drawingColor: HighlightColor = .vermilion
    @Published var showsOverview = false
    @Published var selectedOverviewPages: Set<ObjectIdentifier> = []
    @Published private(set) var pageRevision = UUID()
    @Published private(set) var document: PDFDocument?
    @Published private(set) var matches: [Match] = []
    @Published private(set) var searching = false
    @Published private(set) var resultLimitReached = false
    @Published private(set) var currentPage = 0
    @Published private(set) var comments: [Comment] = [] { didSet { commentPresentation = nil; filteredCommentThreads = nil } }
    @Published private(set) var highlights: [Comment] = []
    @Published private(set) var loadingComments = false
    @Published var selectedComment: ObjectIdentifier?
    @Published var password = ""
    private(set) var assistantPassword = ""
    @Published private(set) var passwordError: String?
    @Published var draft = ""
    @Published var author = ""
    @Published private(set) var draftContext: String?
    @Published private(set) var editingError: String?
    @Published private(set) var activeCitation: AssistantCitation?
    @Published private(set) var citationStatus: String?
    @Published private(set) var pendingAnnotationRevision = UUID()
    @Published private(set) var hasPendingAnnotations = false
    @Published private(set) var committedData: Data?
    weak var undoManager: UndoManager?
    private var draftPage: PDFPage?
    private var draftParent: PDFAnnotation?
    private var editedNote: PDFAnnotation?
    var isEditingNote: Bool { editedNote != nil }
    var noteDraftTarget: ObjectIdentifier? { (editedNote ?? draftParent).map(ObjectIdentifier.init) }
    private var commentGraph: PDFCommentGraph?
    private let formEdits = PDFFormEdits()
    var hasPendingFormEdits: Bool { formEdits.hasChanges }
    var hasActiveFormEditor: Bool {
        guard formEdits.hasFields, let editor = view?.window?.firstResponder as? NSTextView else { return false }
        return isFormEditor(editor)
    }
    private func isFormEditor(_ editor: NSTextView) -> Bool {
        guard formEdits.hasFields, editor.isEditable, let view else { return false }
        return editor.isDescendant(of: view) || (editor.delegate as? NSView)?.isDescendant(of: view) == true
    }
    private func observeFormEdits() {
        formEdits.attach(document) { [weak self, weak document = document] in
            Task { @MainActor in
                guard let self, let document, self.document === document, self.formEdits.hasChanges else { return }
                self.acceptFormEdit()
            }
        }
    }
    private func acceptFormEdit() {
        hasPendingAnnotations = true; pendingAnnotationRevision = UUID(); editingError = nil
    }
    func finishFormEditing() throws {
        if hasActiveFormEditor, let view, view.window?.makeFirstResponder(view) != true { throw CocoaError(.userCancelled) }
        if formEdits.hasChanges { acceptFormEdit() }
    }
    var isReplyDraft: Bool { draftParent != nil }
    private var draftBounds = CGRect.zero
    private weak var view: PDFView?
    var readingURL: URL?
    private var restoredReadingPosition = false
    private var restoringReadingPosition = false
    private var pendingReadingPosition: PDFReadingPosition.Marker?
    private var readingPositionSave: Task<Void, Never>?

    private func visiblePage(in view: PDFView) -> PDFPage? {
        let clip = view.documentView?.enclosingScrollView?.contentView
        let visible = clip.map { view.convert($0.bounds, from: $0) } ?? view.bounds
        return view.page(for: CGPoint(x: visible.midX, y: visible.midY), nearest: true) ?? view.currentPage
    }
    private func currentReadingPosition() -> PDFReadingPosition.Marker? {
        guard let view, let document, view.document === document,
              let destination = view.currentDestination, let anchor = destination.page,
              let page = visiblePage(in: view) else { return nil }
        let index = document.index(for: page)
        guard index != NSNotFound else { return nil }
        let point = view.convert(view.convert(destination.point, from: anchor), to: page)
        return .init(page: index, x: point.x, y: point.y, updated: Date())
    }
    func persistReadingPosition() {
        readingPositionSave?.cancel()
        readingPositionSave = nil
        guard restoredReadingPosition, !restoringReadingPosition, pendingReadingPosition == nil,
              let url = readingURL, let position = currentReadingPosition() else { return }
        PDFReadingPosition.save(position, for: url)
    }

    private func scheduleReadingPositionSave() {
        guard let url = readingURL, restoredReadingPosition, !restoringReadingPosition,
              pendingReadingPosition == nil else { return }
        readingPositionSave?.cancel()
        readingPositionSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)); try Task.checkCancellation() } catch { return }
            guard let self else { return }
            self.readingPositionSave = nil
            if self.readingURL == url { self.persistReadingPosition() }
        }
    }

    func restoreReadingPosition() {
        guard !restoredReadingPosition, libraryDestination == nil,
              let url = readingURL, let document, !document.isLocked,
              let view, view.document === document else { return }
        restoredReadingPosition = true
        guard let marker = pendingReadingPosition ?? PDFReadingPosition.read(url), document.pageCount > 0,
              let page = document.page(at: min(marker.page, document.pageCount - 1)) else { return }
        restoringReadingPosition = true
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self else { return }
            defer { self.restoringReadingPosition = false }
            guard let view, view.document === document, self.libraryDestination == nil else { return }
            let bounds = page.bounds(for: view.displayBox)
            let point = CGPoint(x: min(max(marker.x, bounds.minX), bounds.maxX), y: min(max(marker.y, bounds.minY), bounds.maxY))
            view.layoutDocumentView()
            view.go(to: PDFDestination(page: page, at: point))
            self.pendingReadingPosition = nil
            self.currentPage = document.index(for: page) + 1
        }
    }
    private var libraryDestination: (page: Int, terms: [String], excerpt: String?, note: Bool)?
    private var inputData: Data?
    private var openedWithSignature = false
    func allowDrawingGesture() -> Bool { isEditing && allowProtectedEdit() }
    func authoriseEditing(of requested: PDFDocument) {
        guard requested === document, protection.isLocked, !protection.restricted, let inputData else { return }
        do {
            try protection.authorise(data: inputData)
            objectWillChange.send()
        } catch { editingError = error.localizedDescription }
    }
    @discardableResult private func allowProtectedEdit() -> Bool {
        guard let inputData else { return false }
        do { return try protection.allowEdit(data: inputData) }
        catch { editingError = error.localizedDescription; return false }
    }
    func signatureSaveStatus(for bytes: Data) -> PDFSignatureSaveStatus {
        guard openedWithSignature else { return .unsigned }
        return commentGraph?.signaturePreservedData == bytes ? .preserved : .atRisk
    }
    private var observers: [NSObjectProtocol] = []
    private var searchWork: DispatchWorkItem?
    private var pendingMatchSteps = 0
    @Published private(set) var searchMatchID: UUID?
    private var searchExcerpts: [String: AttributedString] = [:]
    private var excerptQuery = ""
    private var excerptCaseSensitive = false
    private var commentTask: Task<Void, Never>?
    private var generation = UUID()
    private var commentGeneration = UUID()
    private var commentsLoaded = false
    private var searchDelegate: SearchDelegate?

    func load(_ data: Data, validatedDocument: PDFDocument? = nil) {
        guard inputData != data else { return }
        stop()
        undoManager?.removeAllActions(withTarget: self)
        inputData = data
        restoredReadingPosition = false
        pendingReadingPosition = nil
        libraryDestination = nil
        document = validatedDocument ?? PDFDocument(data: data)
        installNoteRenderer(in: document)
        observeFormEdits()
        protection.configure(document)
        openedWithSignature = protection.requiresConsent
        pageRevision = UUID(); showsOverview = false
        selectedOverviewPages = Set(document?.page(at: 0).map { [ObjectIdentifier($0)] } ?? [])
        currentPage = (document?.pageCount ?? 0) > 0 ? 1 : 0
        matches = []
        citationStatus = nil; activeCitation = nil
        comments = []; highlights = []
        commentsLoaded = false
        selectedComment = nil
        password = ""
        assistantPassword = ""
        passwordError = nil
        cancelComment()
        committedData = nil; hasPendingAnnotations = false
        commentGraph = nil
        isEditing = false; drawingTool = nil
    }

    private func installNoteRenderer(in document: PDFDocument?) {
        let delegate = SearchDelegate(); searchDelegate = delegate; document?.delegate = delegate
    }

    private var selectionHighlightAvailable = false
    func attach(_ view: PDFView) {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        self.view = view
        selectionHighlightAvailable = canHighlight
        applyLibraryDestination()
        restoreReadingPosition()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self, weak view] _ in
            Task { @MainActor [weak self, weak view] in
                guard let self, let view, self.view === view, let page = self.visiblePage(in: view), let document = self.document,
                      view.document === document, page.document === document else { return }
                let index = document.index(for: page)
                guard index != NSNotFound else { return }
                if self.currentPage != index + 1 { self.currentPage = index + 1 }
                self.scheduleReadingPositionSave()
            }
        })
        observers.append(center.addObserver(forName: .PDFViewSelectionChanged, object: view, queue: .main) { [weak self, weak view] _ in
            guard let self, let view, self.view === view else { return }
            let available = self.canHighlight
            guard available != self.selectionHighlightAvailable else { return }
            self.selectionHighlightAvailable = available
            self.objectWillChange.send()
        })
        observers.append(center.addObserver(forName: NSText.didChangeNotification, object: nil, queue: .main) { [weak self] notification in
            guard let editor = notification.object as? NSTextView else { return }
            Task { @MainActor [weak self, weak editor] in
                guard let self, let editor, self.hasActiveFormEditor, self.isFormEditor(editor) else { return }
                self.acceptFormEdit()
            }
        })
        observers.append(center.addObserver(forName: .PDFViewAnnotationHit, object: view, queue: .main) { [weak self] notification in
            guard let self, let annotation = notification.userInfo?["PDFAnnotationHit"] as? PDFAnnotation,
                  Self.isReviewComment(annotation) else { return }
            self.noteQuery = ""
            self.selectedComment = ObjectIdentifier(annotation)
            self.sidebar = .comments
            self.showsSidebar = true
            self.loadComments()
        })
    }

    func detach(_ view: PDFView) {
        guard self.view === view else { return }
        if readingPositionSave != nil { persistReadingPosition() }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        self.view = nil
    }

    func revealLibraryPage(_ number: Int, terms: [String], excerpt: String? = nil, addNote: Bool = false) {
        guard number > 0 else { return }
        restoredReadingPosition = true
        libraryDestination = (number, terms, excerpt, addNote)
        applyLibraryDestination()
    }

    func applyLibraryDestination() {
        guard let target = libraryDestination, let view, let document, view.document === document,
              let page = document.page(at: target.page - 1) else { return }
        libraryDestination = nil
        view.go(to: page)
        currentPage = target.page
        citationStatus = nil
        activeCitation = target.excerpt.map { AssistantCitation(location: AssistantLocation(path: "", unit: target.page, label: "Page \(target.page)"), text: $0) }
        var highlights: [PDFSelection] = []
        if let excerpt = target.excerpt {
            highlights = PDFCitation.selections(on: page, excerpt: excerpt)
            if highlights.isEmpty { citationStatus = "Passage not found on this page." }
        }
        let text = (page.string ?? "") as NSString
        for term in target.terms where target.excerpt == nil && !term.isEmpty {
            var range = NSRange(location: 0, length: text.length)
            while range.length > 0, highlights.count < 200 {
                let found = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: range)
                guard found.location != NSNotFound else { break }
                if let selection = page.selection(for: found) { selection.color = NSColor.systemYellow.withAlphaComponent(0.4); highlights.append(selection) }
                range = NSRange(location: NSMaxRange(found), length: text.length - NSMaxRange(found))
            }
        }
        view.highlightedSelections = highlights
        if let first = highlights.first { view.go(to: first) }
        if target.note { if let first = highlights.first { view.setCurrentSelection(first, animate: false) }; beginComment() }
    }
    func dismissCitationStatus() { citationStatus = nil }

    func search() { startSearch(immediately: false) }

    func searchIfChanged() {
        if query.trimmingCharacters(in: .whitespacesAndNewlines) != excerptQuery || caseSensitive != excerptCaseSensitive { search() }
    }
    func useSelectionForSearch() {
        guard let text = view?.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        query = text
        searchIfChanged()
    }

    func moveSearchMatch(_ direction: Int) {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if searchWork != nil || text != excerptQuery || caseSensitive != excerptCaseSensitive {
            startSearch(immediately: true, reveal: direction)
        } else {
            pendingMatchSteps += direction
            revealPendingMatch()
        }
    }

    private func startSearch(immediately: Bool, reveal direction: Int = 0) {
        generation = UUID()
        searchWork?.cancel()
        searchWork = nil
        pendingMatchSteps = direction
        searchMatchID = nil
        searchDelegate?.match = nil; searchDelegate?.finished = nil
        document?.cancelFindString()
        matches = []
        resultLimitReached = false
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let caseSensitive = caseSensitive
        searchExcerpts.removeAll()
        excerptQuery = text
        excerptCaseSensitive = caseSensitive
        searching = !text.isEmpty && document != nil && document?.isLocked == false
        guard searching else { return }
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, let document = self.document else { return }
            self.searchWork = nil
            let delegate = SearchDelegate()
            var pending: [Match] = []
            func publish(_ session: PDFSession) {
                guard !pending.isEmpty else { return }
                session.matches.append(contentsOf: pending)
                pending.removeAll(keepingCapacity: true)
                session.revealPendingMatch()
            }
            delegate.match = { [weak self, weak document, weak delegate] selection in
                guard let self, let document, self.generation == token, let page = selection.pages.first else { return }
                guard self.matches.count + pending.count < Self.searchMatchLimit else {
                    delegate?.match = nil; delegate?.finished = nil
                    publish(self)
                    self.resultLimitReached = true
                    document.cancelFindString()
                    self.searching = false
                    self.revealPendingMatch()
                    return
                }
                let context = selection.copy() as? PDFSelection
                context?.extendForLineBoundaries()
                pending.append(Match(selection: selection, page: document.index(for: page) + 1,
                                     text: context?.string ?? selection.string ?? text))
                if self.matches.isEmpty || pending.count == 16 { publish(self) }
            }
            delegate.finished = { [weak self, weak delegate] in
                guard let self, self.generation == token else { return }
                delegate?.match = nil; delegate?.finished = nil
                publish(self)
                self.searching = false
                self.revealPendingMatch()
            }
            self.searchDelegate = delegate
            document.delegate = delegate
            document.beginFindString(text, withOptions: caseSensitive ? [] : .caseInsensitive)
        }
        if immediately { work.perform() }
        else {
            searchWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }
    }

    private func revealPendingMatch() {
        guard pendingMatchSteps != 0 else { return }
        guard !matches.isEmpty else {
            if !searching { pendingMatchSteps = 0 }
            return
        }
        let current = searchMatchID.flatMap { id in matches.firstIndex { $0.id == id } }
        let anchor = current ?? (pendingMatchSteps > 0 ? -1 : 0)
        let index = anchor + pendingMatchSteps
        if searching, !matches.indices.contains(index) { return }
        let wrapped = (index % matches.count + matches.count) % matches.count
        reveal(matches[wrapped])
    }

    func excerpt(for match: Match) -> AttributedString {
        if let excerpt = searchExcerpts[match.text] { return excerpt }
        let excerpt = SearchExcerpt.highlight(match.text, query: excerptQuery, caseSensitive: excerptCaseSensitive)
        if searchExcerpts.count < 32, match.text.utf8.count <= 4096 {
            searchExcerpts[match.text] = excerpt
        }
        return excerpt
    }

    func reveal(_ match: Match) {
        pendingMatchSteps = 0
        searchMatchID = match.id
        view?.setCurrentSelection(match.selection, animate: AnimationPolicy.enabled())
        view?.go(to: match.selection)
    }
    func reveal(_ comment: Comment) {
        selectedComment = comment.id
        view?.go(to: comment.annotation.bounds.insetBy(dx: -24, dy: -24), on: comment.page)
    }

    func exportComments(name: String) throws -> PDFCommentExport.Archive {
        guard let document else { throw CocoaError(.fileReadUnknown) }
        return try PDFCommentExport.capture(document, name: name, graph: commentGraph)
    }
    func loadComments() {
        guard !commentsLoaded, commentTask == nil, let document, !document.isLocked else { return }
        let token = commentGeneration
        loadingComments = true
        comments = []; highlights = []
        commentTask = Task { @MainActor [weak self, weak document] in
            guard let self, let document else { return }
            defer {
                if self.commentGeneration == token {
                    self.loadingComments = false
                    self.commentTask = nil
                }
            }
            var notes: [Comment] = []
            var marks: [Comment] = []
            let batchPageCount = 16
            for index in 0..<document.pageCount {
                guard !Task.isCancelled, self.commentGeneration == token else { return }
                if let page = document.page(at: index) {
                    for annotation in page.annotations {
                        if ["Highlight", "Underline", "Squiggly", "StrikeOut"].contains(annotation.type ?? "") {
                            let excerpt = PDFSelectionText.quote(for: annotation, on: page) ?? annotation.contents ?? "Highlighted text"
                            marks.append(Comment(id: ObjectIdentifier(annotation), annotation: annotation, page: page, pageNumber: index + 1, author: annotation.userName ?? "", text: excerpt, parent: nil))
                        }
                        guard Self.isReviewComment(annotation) else { continue }
                        guard let text = annotation.contents, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                        // Build reply identities only if the reader has a note to display.
                        if self.commentGraph == nil {
                            guard let graph = try? await PDFCommentGraph.importing(document: document, sourceData: self.inputData),
                                  !Task.isCancelled, self.commentGeneration == token, self.document === document else { return }
                            if self.commentGraph == nil { self.commentGraph = graph }
                        }
                        notes.append(Comment(id: ObjectIdentifier(annotation), annotation: annotation, page: page,
                                             pageNumber: index + 1, author: annotation.userName ?? "Unknown author", text: text,
                                             parent: self.commentGraph?.parent(of: annotation)))
                    }
                }
                if index == 0 || (index + 1).isMultiple(of: batchPageCount) || index + 1 == document.pageCount {
                    if !notes.isEmpty { self.comments.append(contentsOf: notes); notes.removeAll(keepingCapacity: true) }
                    if !marks.isEmpty { self.highlights.append(contentsOf: marks); marks.removeAll(keepingCapacity: true) }
                }
                await Task.yield()
            }
            guard !Task.isCancelled, self.commentGeneration == token else { return }
            self.commentsLoaded = true
        }
    }

    func suspendCommentScan() {
        guard commentTask != nil else { return }
        cancelCommentScan()
        comments = []; highlights = []
    }

    private func cancelCommentScan() {
        commentGeneration = UUID()
        commentTask?.cancel()
        commentTask = nil
        if loadingComments { loadingComments = false }
    }

    func beginComment() {
        let selection = view?.currentSelection
        guard let page = selection?.pages.first ?? view?.currentPage else { return }
        let crop = page.bounds(for: .cropBox)
        let anchor = selection?.bounds(for: page) ?? CGRect(x: crop.midX, y: crop.midY, width: 24, height: 24)
        beginComment(on: page, origin: CGPoint(x: anchor.maxX, y: anchor.maxY - 24), quote: selection?.string)
    }

    func beginComment(on page: PDFPage, at point: CGPoint) {
        let crop = page.bounds(for: .cropBox)
        guard crop.contains(point) else { return }
        let origin = CGPoint(x: point.x - min(crop.width, 24) / 2, y: point.y - min(crop.height, 24) / 2)
        beginComment(on: page, origin: origin, quote: nil)
    }

    private func beginComment(on page: PDFPage, origin: CGPoint, quote: String?) {
        guard let document, view?.document === document, page.document === document,
              allowProtectedEdit() else { return }
        guard draftPage == nil else {
            editingError = "Finish or cancel the current draft first."
            sidebar = .comments
            showsSidebar = true
            return
        }
        do { try PDFEditing.validate(document, annotationsOnly: true) } catch { editingError = error.localizedDescription; return }
        let crop = page.bounds(for: .cropBox)
        let width = min(crop.width, 24), height = min(crop.height, 24)
        guard width > 0, height > 0, origin.x.isFinite, origin.y.isFinite else { return }
        draftBounds = CGRect(x: max(crop.minX, min(origin.x, crop.maxX - width)),
                             y: max(crop.minY, min(origin.y, crop.maxY - height)), width: width, height: height)
        draftPage = page
        draftContext = quote?.isEmpty == false ? quote : "Page \(document.index(for: page) + 1)"
        editingError = nil
        sidebar = .comments
        showsSidebar = true
    }

    func cancelComment() {
        draft = ""
        draftContext = nil
        draftPage = nil
        draftParent = nil
        editedNote = nil
        editingError = nil
    }

    func saveComment() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let page = draftPage else { return }
        if let editedNote {
            if updateNote(editedNote, text: text, author: author, date: Date()) { noteQuery = ""; cancelComment() }
            return
        }
        let note = PDFNotes.make(text: text, author: author, bounds: draftBounds)
        if applyNote(note, page: page, adding: true, parent: draftParent) {
            noteQuery = ""
            selectedComment = ObjectIdentifier(note)
            cancelComment()
        }
    }

    func beginEditingNote(_ note: PDFAnnotation) {
        selectedComment = ObjectIdentifier(note); sidebar = .comments; showsSidebar = true
        loadComments()
        guard allowProtectedEdit(), let document, let page = note.page, page.document === document,
              Self.isReviewComment(note) else { return }
        do { try PDFEditing.validate(document, annotationsOnly: true) } catch { editingError = error.localizedDescription; return }
        guard draftPage == nil else {
            if editedNote !== note { editingError = "Finish or cancel the current draft first." }
            return
        }
        editedNote = note; draftPage = page; draftBounds = note.bounds
        draft = note.contents ?? ""; author = note.userName ?? ""
        draftContext = "Page \(document.index(for: page) + 1)"; editingError = nil
    }

    @discardableResult
    private func updateNote(_ note: PDFAnnotation, text: String, author: String, date: Date?) -> Bool {
        guard allowProtectedEdit(), let document, let page = note.page, page.document === document,
              page.annotations.contains(where: { $0 === note }) else { return false }
        do {
            try PDFEditing.validate(document, annotationsOnly: true)
            // Capture reply identities before changing the annotation's contents.
            if commentGraph == nil { commentGraph = PDFCommentGraph(document: document, sourceData: inputData, allowSignatureChanges: true) }
            let previous = (note.contents ?? "", note.userName ?? "", note.modificationDate)
            note.contents = text; note.userName = author; note.modificationDate = date
            acceptPendingAnnotation()
            undoManager?.registerUndo(withTarget: self) { target in
                target.updateNote(note, text: previous.0, author: previous.1, date: previous.2)
            }
            undoManager?.setActionName("Edit Note")
            selectedComment = ObjectIdentifier(note)
            view?.annotationsChanged(on: page); view?.needsDisplay = true
            return true
        } catch { editingError = error.localizedDescription; return false }
    }

    func beginReply(_ comment: Comment) {
        guard allowProtectedEdit() else { return }
        guard let document, comment.page.document === document, comment.annotation.page === comment.page else { return }
        do { try PDFEditing.validate(document, annotationsOnly: true) } catch { editingError = error.localizedDescription; return }
        guard draftPage == nil else {
            editingError = "Finish or cancel the current draft before starting another reply."
            sidebar = .comments
            showsSidebar = true
            return
        }
        draftPage = comment.page
        draftBounds = comment.annotation.bounds
        draftParent = comment.annotation
        draftContext = "\(comment.author): \(comment.text)"
        editingError = nil
        sidebar = .comments
        showsSidebar = true
        reveal(comment)
    }

    @discardableResult
    private func applyNote(_ note: PDFAnnotation, page: PDFPage, adding: Bool, parent: PDFAnnotation? = nil) -> Bool {
        guard allowProtectedEdit(), let document, page.document === document else { return false }
        do {
            try PDFEditing.validate(document, annotationsOnly: true)
            let graph = commentGraph ?? PDFCommentGraph(document: document, sourceData: inputData, allowSignatureChanges: true)
            commentGraph = graph
            try PDFNotes.change([(note, page, parent)], in: document, adding: adding, graph: graph)
            acceptPendingAnnotation()
            undoManager?.registerUndo(withTarget: self) { target in
                target.applyNote(note, page: page, adding: !adding, parent: parent)
            }
            undoManager?.setActionName(parent == nil ? "Add Comment" : "Reply to Comment")
            view?.needsDisplay = true
            return true
        } catch {
            editingError = error.localizedDescription
            return false
        }
    }

    var canEdit: Bool {
        guard let document else { return false }
        return !document.isLocked && !document.isEncrypted && (document.allowsCommenting || document.allowsDocumentAssembly)
    }
    var canHighlight: Bool {
        guard let document, document.allowsCopying, document.allowsCommenting, !document.isLocked, !document.isEncrypted,
              view?.document === document, let selection = view?.currentSelection else { return false }
        return !selection.pages.isEmpty && selection.pages.allSatisfy { $0.document === document } && selection.string?.isEmpty == false
    }
    func toggleEditing() {
        if isEditing { isEditing = false; drawingTool = nil; return }
        guard let document else { return }
        guard allowProtectedEdit() else { return }
        do {
            try PDFEditing.validate(document, assembly: !document.allowsCommenting, annotationsOnly: document.allowsCommenting, allowSignatureChanges: true)
            let graph = commentGraph ?? PDFCommentGraph(document: document, sourceData: inputData, allowSignatureChanges: true); commentGraph = graph
            try graph.validateAnnotationSave()
            editingError = nil; isEditing = true
        } catch { editingError = error.localizedDescription }
    }
    func dismissEditingError() { editingError = nil }

    func rotateVisiblePages(clockwise: Bool) {
        if showsOverview { rotateOverviewPages(clockwise: clockwise) }
        else { rotateCurrentPage(clockwise: clockwise) }
    }
    func rotateCurrentPage(clockwise: Bool) {
        guard let document, view?.document === document, let page = view?.currentPage else { return }
        applyRotations([(page, page.rotation + (clockwise ? 90 : -90))])
    }
    func rotateOverviewPages(clockwise: Bool) {
        guard let document else { return }
        let pages = PDFPageAssembly.pages(document).filter { selectedOverviewPages.contains(ObjectIdentifier($0)) }
        applyRotations(pages.map { ($0, $0.rotation + (clockwise ? 90 : -90)) })
    }
    private func applyRotations(_ rotations: [(PDFPage, Int)]) {
        guard allowProtectedEdit() else { return }
        guard let document, !rotations.isEmpty else { return }
        do {
            guard draftPage == nil else { throw PDFPageAssembly.Failure.draft }
            try PDFEditing.validate(document, assembly: true, allowSignatureChanges: true)
            let graph = commentGraph ?? PDFCommentGraph(document: document, sourceData: inputData, allowSignatureChanges: true); commentGraph = graph
            let previous = rotations.map { ($0.0, $0.0.rotation) }
            let bytes = try PDFPageAssembly.rotated(rotations, in: document, graph: graph, sourceData: hasPendingAnnotations ? nil : inputData)
            for (page, rotation) in rotations { page.rotation = (rotation % 360 + 360) % 360 }
            pageRevision = UUID(); acceptEdit(bytes)
            undoManager?.registerUndo(withTarget: self) { target in target.applyRotations(previous) }
            undoManager?.setActionName(rotations.count == 1 ? "Rotate Page" : "Rotate Pages")
            view?.layoutDocumentView(); view?.needsDisplay = true
        } catch { editingError = error.localizedDescription }
    }

    @discardableResult func select(_ selection: PDFSelection) -> Bool {
        guard let document, view?.document === document, !selection.pages.isEmpty,
              selection.pages.allSatisfy({ $0.document === document }) else { return false }
        view?.setCurrentSelection(selection, animate: false); return true
    }
    func highlightSelection(color: HighlightColor? = nil) {
        guard allowProtectedEdit() else { return }
        guard let document, view?.document === document, let selection = view?.currentSelection else { return }
        do { applyHighlights(try PDFEditing.highlights(for: selection, in: document, color: color ?? HighlightColor.preferred), adding: true) }
        catch { editingError = error.localizedDescription }
    }
    func deleteAnnotation(_ comment: Comment) {
        guard allowProtectedEdit() else { return }
        guard let document, comment.page.document === document, comment.annotation.page === comment.page,
              comment.page.annotations.contains(where: { $0 === comment.annotation }),
              Self.isReviewComment(comment.annotation) || ["Highlight", "Underline", "Squiggly", "StrikeOut", "Ink", "Square", "Circle"].contains(comment.annotation.type ?? "") else { return }
        let graph = commentGraph ?? PDFCommentGraph(document: document, sourceData: inputData, allowSignatureChanges: true); commentGraph = graph
        let annotations = comment.page.annotations
        var ordered = [comment.annotation], index = 0, seen: Set<ObjectIdentifier> = [ObjectIdentifier(comment.annotation)]
        while index < ordered.count {
            let parent = ObjectIdentifier(ordered[index]); index += 1
            for child in annotations where graph.parent(of: child) == parent && seen.insert(ObjectIdentifier(child)).inserted { ordered.append(child) }
        }
        let changes = ordered.map { note in (note: note, page: comment.page, parent: graph.parent(of: note).flatMap { id in annotations.first { ObjectIdentifier($0) == id } }) }
        applyAnnotationChanges(changes, adding: false, name: ["Ink", "Square", "Circle"].contains(comment.annotation.type ?? "") ? "Delete Drawing" : ["Highlight", "Underline", "Squiggly", "StrikeOut"].contains(comment.annotation.type ?? "") ? "Delete Highlight" : ordered.count > 1 ? "Delete Comment Thread" : "Delete Comment")
    }
    func deleteHighlight(_ annotation: PDFAnnotation) {
        guard let document, let page = annotation.page, page.document === document,
              ["Highlight", "Underline", "Squiggly", "StrikeOut", "Ink", "Square", "Circle"].contains(annotation.type ?? "") else { return }
        deleteAnnotation(Comment(id: ObjectIdentifier(annotation), annotation: annotation, page: page, pageNumber: document.index(for: page) + 1, author: annotation.userName ?? "", text: annotation.contents ?? "", parent: nil))
    }
    func deleteNote(_ annotation: PDFAnnotation) {
        guard let document, let page = annotation.page, page.document === document, Self.isReviewComment(annotation) else { return }
        deleteAnnotation(Comment(id: ObjectIdentifier(annotation), annotation: annotation, page: page, pageNumber: document.index(for: page) + 1, author: annotation.userName ?? "", text: annotation.contents ?? "", parent: commentGraph?.parent(of: annotation)))
    }
    private func applyAnnotationChanges(_ changes: [(note: PDFAnnotation, page: PDFPage, parent: PDFAnnotation?)], adding: Bool, name: String) {
        guard allowProtectedEdit() else { return }
        guard let document else { return }
        do {
            try PDFEditing.validate(document, annotationsOnly: true)
            let graph = commentGraph ?? PDFCommentGraph(document: document, sourceData: inputData, allowSignatureChanges: true); commentGraph = graph
            try PDFNotes.change(changes, in: document, adding: adding, graph: graph)
            acceptPendingAnnotation()
            undoManager?.registerUndo(withTarget: self) { target in target.applyAnnotationChanges(changes, adding: !adding, name: name) }
            undoManager?.setActionName(name)
            if changes.contains(where: { $0.note === draftParent || $0.note === editedNote }) { cancelComment() }
            view?.needsDisplay = true
        } catch { editingError = error.localizedDescription }
    }
    func addDrawing(_ annotation: PDFAnnotation, on page: PDFPage) {
        guard allowProtectedEdit() else { return }
        guard isEditing, let document, page.document === document, ["Ink", "Square", "Circle"].contains(annotation.type ?? "") else { return }
        applyHighlights([(page, annotation)], adding: true, name: "Draw on PDF")
    }
    private func applyHighlights(_ highlights: [(PDFPage, PDFAnnotation)], adding: Bool, name: String = "Highlight Text") {
        guard allowProtectedEdit() else { return }
        guard let document else { return }
        do {
            let graph = commentGraph ?? PDFCommentGraph(document: document, sourceData: inputData, allowSignatureChanges: true); commentGraph = graph
            try PDFEditing.validate(document, annotationsOnly: true)
            try PDFNotes.change(highlights.map { ($0.1, $0.0, nil) }, in: document, adding: adding, graph: graph)
            acceptPendingAnnotation()
            undoManager?.registerUndo(withTarget: self) { target in target.applyHighlights(highlights, adding: !adding, name: name) }
            undoManager?.setActionName(name)
            view?.clearSelection(); view?.needsDisplay = true
        } catch { editingError = error.localizedDescription }
    }

    var canArrangePages: Bool {
        guard let document else { return false }
        return !document.isLocked && !document.isEncrypted && document.allowsDocumentAssembly
    }
    func pageDragToken(_ page: PDFPage) -> String { "\(pageRevision.uuidString)|\(ObjectIdentifier(page))" }
    func deleteOverviewPages() {
        guard let document, canArrangePages else { return }
        let pages = PDFPageAssembly.pages(document)
        let remaining = pages.filter { !selectedOverviewPages.contains(ObjectIdentifier($0)) }
        guard remaining.count < pages.count else { return }
        guard !remaining.isEmpty else { editingError = "Keep at least one page in the PDF."; return }
        let next = remaining[min(max(0, currentPage - 1), remaining.count - 1)]
        applyPageOrder(remaining, selected: next, sources: [], action: pages.count - remaining.count == 1 ? "Delete Page" : "Delete Pages")
    }
    func selectOverviewPage(_ page: PDFPage) {
        guard let document, page.document === document else { return }
        currentPage = document.index(for: page) + 1
    }
    func openOverviewPage(_ page: PDFPage) {
        selectOverviewPage(page)
        showsOverview = false
        revealLibraryPage(currentPage, terms: [])
    }
    func arrangePage(token: String, before target: PDFPage?) { arrangePages(tokens: [token], before: target) }
    func arrangePages(tokens: [String], before target: PDFPage?) {
        guard let document else { return }
        let requested = Set(tokens)
        guard !requested.isEmpty, requested.count == tokens.count, requested.count <= document.pageCount else {
            editingError = PDFPageAssembly.Failure.stale.localizedDescription; return
        }
        var selected: [PDFPage] = [], order: [PDFPage] = []
        var insertion: Int?
        order.reserveCapacity(document.pageCount)
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else {
                editingError = PDFPageAssembly.Failure.stale.localizedDescription; return
            }
            if page === target { insertion = order.count }
            if requested.contains(pageDragToken(page)) { selected.append(page) }
            else { order.append(page) }
        }
        guard selected.count == requested.count, target == nil || insertion != nil else {
            editingError = PDFPageAssembly.Failure.stale.localizedDescription; return
        }
        let positions = Set(selected.map(ObjectIdentifier.init))
        order.insert(contentsOf: selected, at: insertion ?? order.count)
        applyPageOrder(order, selected: selected.first, sources: [], action: selected.count == 1 ? "Move Page" : "Move Pages", selection: positions)
    }
    func insertPDFs(_ urls: [URL], before target: PDFPage? = nil) {
        guard allowProtectedEdit() else { return }
        guard let document else { return }
        do {
            guard draftPage == nil else { throw PDFPageAssembly.Failure.draft }
            try PDFEditing.validate(document, assembly: true, allowSignatureChanges: true)
            var pages = PDFPageAssembly.pages(document)
            guard target == nil || pages.contains(where: { $0 === target }) else { throw PDFPageAssembly.Failure.stale }
            let (imported, graphs, sources) = try PDFPageAssembly.imported(urls, allowSignatureChanges: true)
            if sources.contains(where: PDFEditing.hasDigitalSignature), !protection.requiresConsent {
                protection.requireConsent(); objectWillChange.send()
                guard allowProtectedEdit() else { return }
            }
            guard pages.count + imported.count <= 10000 else { throw PDFPageAssembly.Failure.size }
            let graph = commentGraph ?? PDFCommentGraph(document: document, sourceData: inputData, allowSignatureChanges: true); commentGraph = graph
            for other in graphs { try graph.merge(other) }
            let position = target.flatMap { target in pages.firstIndex(where: { $0 === target }) } ?? pages.count
            pages.insert(contentsOf: imported, at: position)
            applyPageOrder(pages, selected: imported.first, sources: sources, action: "Insert PDF Pages", selection: Set(imported.map(ObjectIdentifier.init)))
        } catch { editingError = error.localizedDescription }
    }
    func choosePDFs(before target: PDFPage? = nil) {
        guard allowProtectedEdit() else { return }
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.pdf]; panel.allowsMultipleSelection = true
        panel.message = target == nil ? "Append PDF pages to this document." : "Insert PDF pages before this page."
        let revision = pageRevision
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let self else { return }
            guard revision == self.pageRevision else { self.editingError = PDFPageAssembly.Failure.stale.localizedDescription; return }
            self.insertPDFs(panel.urls, before: target)
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: completion) }
        else { panel.begin(completionHandler: completion) }
    }
    private func applyPageOrder(_ pages: [PDFPage], selected: PDFPage?, sources: [PDFDocument], action: String, selection: Set<ObjectIdentifier>? = nil) {
        guard allowProtectedEdit() else { return }
        guard let document else { return }
        do {
            guard draftPage == nil else { throw PDFPageAssembly.Failure.draft }
            let before = PDFPageAssembly.pages(document)
            if before.elementsEqual(pages, by: { $0 === $1 }) { return }
            let previousSelection = document.page(at: max(0, currentPage - 1))
            let previousGroup = selectedOverviewPages
            let graph = commentGraph ?? PDFCommentGraph(document: document, sourceData: inputData, allowSignatureChanges: true); commentGraph = graph
            stop(); installNoteRenderer(in: document)
            let bytes = try PDFPageAssembly.apply(pages, in: document, graph: graph, sourceData: hasPendingAnnotations ? nil : inputData)
            pageRevision = UUID()
            matches = []; cancelComment(); activeCitation = nil; citationStatus = nil
            if sources.contains(where: PDFEditing.hasDigitalSignature) { openedWithSignature = true }
            acceptEdit(bytes)
            currentPage = selected.map { document.index(for: $0) + 1 } ?? 1
            selectedOverviewPages = selection ?? Set(selected.map { [ObjectIdentifier($0)] } ?? [])
            undoManager?.registerUndo(withTarget: self) { target in
                target.applyPageOrder(before, selected: previousSelection, sources: sources, action: action, selection: previousGroup)
            }
            undoManager?.setActionName(action)
            view?.layoutDocumentView(); view?.needsDisplay = true
            if let selected { view?.go(to: selected) }
            if !query.isEmpty { search() }
        } catch { editingError = error.localizedDescription }
    }

    private struct PageState {
        let document: PDFDocument
        let graph: PDFCommentGraph
        let bytes: Data
        let page: Int
        let selection: Set<ObjectIdentifier>
        var position: CGPoint?
    }
    var canReplaceText: Bool {
        guard isEditing, let document, !openedWithSignature else { return false }
        return !document.isLocked && !document.isEncrypted && document.allowsDocumentChanges && document.allowsCopying
    }

    var canRecogniseText: Bool {
        guard let document, !openedWithSignature else { return false }
        return !document.isLocked && !document.isEncrypted && document.allowsDocumentChanges && document.allowsCopying
    }

    @MainActor func recogniseText(in source: PDFDocument, page: Int?,
                                  progress: @escaping @Sendable (PDFPageOCR.Progress) async -> Void) async throws -> PDFPageOCR.Output {
        guard canRecogniseText, document === source, let inputData else { throw PDFPageOCR.Failure.protected }
        guard draftPage == nil else { throw PDFPageAssembly.Failure.draft }
        guard !hasPendingFormEdits, !hasActiveFormEditor else { throw PDFEditing.Failure.unsupported }
        let revision = pendingAnnotationRevision
        let sourceData = try hasPendingAnnotations
            ? (commentGraph ?? PDFCommentGraph(document: source, sourceData: inputData)).serialize(source)
            : inputData
        let result = try await PDFPageOCR.searchable(data: sourceData, page: page, progress: progress)
        try Task.checkCancellation()
        guard canRecogniseText, document === source, self.inputData == inputData,
              pendingAnnotationRevision == revision, draftPage == nil, !hasPendingFormEdits, !hasActiveFormEditor else {
            throw PDFPageOCR.Failure.changed
        }
        guard let revised = result.data else { return result }
        guard let edited = PDFDocument(data: revised) else { throw PDFEditing.Failure.invalid }
        let position = currentReadingPosition()
        let graph = PDFCommentGraph(document: edited, sourceData: revised)
        try restorePageState(PageState(document: edited, graph: graph, bytes: revised,
                                       page: position.map { $0.page + 1 } ?? currentPage, selection: [],
                                       position: position.map { CGPoint(x: $0.x, y: $0.y) }),
                             action: "Recognise Text", priorBytes: sourceData)
        return result
    }

    struct PreparedTextEdit {
        fileprivate let source: PDFDocument
        fileprivate let sourceBytes: Data
        fileprivate let annotationRevision: UUID
        fileprivate let target: PDFTextReplacement.Prepared
    }

    @MainActor func prepareTextEdit(selection selectedText: PDFSelection, in source: PDFDocument) async throws -> PreparedTextEdit {
        guard canReplaceText, let document, source === document, let inputData else { throw PDFTextReplacement.Failure.format }
        guard draftPage == nil else { throw PDFPageAssembly.Failure.draft }
        guard !hasPendingFormEdits else { throw PDFEditing.Failure.unsupported }
        let selection = try PDFTextReplacement.selection(from: selectedText, in: document)
        let revision = pendingAnnotationRevision
        let bytes: Data
        if hasPendingAnnotations {
            let graph = commentGraph ?? PDFCommentGraph(document: document, sourceData: inputData)
            bytes = try graph.serialize(document)
        } else {
            bytes = inputData
        }
        let worker = Task.detached(priority: .userInitiated) {
            try PDFTextReplacement.prepare(in: bytes, selection: selection)
        }
        let target = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        let prepared = PreparedTextEdit(source: document, sourceBytes: inputData, annotationRevision: revision, target: target)
        guard isCurrent(prepared) else { throw PDFTextReplacement.Failure.changed }
        return prepared
    }

    @MainActor func replaceText(_ replacement: String, with prepared: PreparedTextEdit) async throws {
        guard isCurrent(prepared) else { throw PDFTextReplacement.Failure.changed }
        let target = prepared.target
        let worker = Task.detached(priority: .userInitiated) {
            try target.replace(with: replacement)
        }
        let revised = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        guard isCurrent(prepared) else { throw PDFTextReplacement.Failure.changed }
        guard revised != target.sourceData else { return }
        guard let edited = PDFDocument(data: revised) else { throw PDFEditing.Failure.invalid }
        let graph = PDFCommentGraph(document: edited, sourceData: revised)
        let marker = currentReadingPosition()
        let position = marker.map { CGPoint(x: $0.x, y: $0.y) }
        try restorePageState(PageState(document: edited, graph: graph, bytes: revised,
                                       page: marker.map { $0.page + 1 } ?? currentPage, selection: [], position: position),
                             action: "Replace Text", priorBytes: target.sourceData)
    }

    private func isCurrent(_ prepared: PreparedTextEdit) -> Bool {
        canReplaceText && document === prepared.source && inputData == prepared.sourceBytes &&
            pendingAnnotationRevision == prepared.annotationRevision && draftPage == nil && !hasPendingFormEdits
    }

    func fitPages(to paper: CGSize) {
        guard allowProtectedEdit() else { return }
        guard let document else { return }
        do {
            guard draftPage == nil else { throw PDFPageAssembly.Failure.draft }
            let graph = commentGraph ?? PDFCommentGraph(document: document, sourceData: inputData, allowSignatureChanges: true); commentGraph = graph
            let bytes = try PDFPageSizing.apply(document, graph: graph, sourceData: inputData, paper: paper)
            guard let fitted = PDFDocument(data: bytes) else { throw PDFEditing.Failure.invalid }
            installNoteRenderer(in: fitted)
            let indexes = PDFPageAssembly.pages(document).enumerated().filter { selectedOverviewPages.contains(ObjectIdentifier($0.element)) }.map(\.offset)
            let selection = Set(indexes.compactMap { fitted.page(at: $0).map(ObjectIdentifier.init) })
            try restorePageState(PageState(document: fitted, graph: PDFCommentGraph(document: fitted, sourceData: bytes, allowSignatureChanges: true), bytes: bytes, page: currentPage, selection: selection))
        } catch { editingError = error.localizedDescription }
    }
    private func restorePageState(_ state: PageState, action: String = "Fit Page Sizes", priorBytes: Data? = nil) throws {
        guard let document else { return }
        let graph = commentGraph ?? PDFCommentGraph(document: document, sourceData: inputData, allowSignatureChanges: true)
        let marker = state.position == nil ? nil : currentReadingPosition()
        let previousBytes = try priorBytes ?? (hasPendingAnnotations ? graph.serialize(document) : (inputData ?? graph.serialize(document)))
        let previous = PageState(document: document, graph: graph, bytes: previousBytes,
                                 page: marker.map { $0.page + 1 } ?? currentPage, selection: selectedOverviewPages,
                                 position: marker.map { CGPoint(x: $0.x, y: $0.y) })
        stop(); self.document = state.document; installNoteRenderer(in: state.document); observeFormEdits(); commentGraph = state.graph
        currentPage = state.page; selectedOverviewPages = state.selection
        pageRevision = UUID(); matches = []; activeCitation = nil; citationStatus = nil
        cancelComment(); acceptEdit(state.bytes)
        view?.document = state.document
        if let view, let page = state.document.page(at: max(0, state.page - 1)) {
            if let position = state.position {
                view.layoutDocumentView()
                view.go(to: PDFDestination(page: page, at: position))
            } else {
                view.go(to: page)
            }
        }
        undoManager?.registerUndo(withTarget: self) { target in
            do { try target.restorePageState(previous, action: action) } catch { target.editingError = error.localizedDescription }
        }
        undoManager?.setActionName(action)
        if !query.isEmpty { search() }
    }

    /// No full PDF byte buffers or temporary files are produced for individual reader strokes.
    private func acceptPendingAnnotation() {
        hasPendingAnnotations = true; pendingAnnotationRevision = UUID(); editingError = nil
        cancelCommentScan()
        commentsLoaded = false
        if showsSidebar && (sidebar == .comments || sidebar == .highlights) { loadComments() }
    }
    func prepareSave() throws -> Data {
        guard let document else { throw PDFEditing.Failure.invalid }
        try finishFormEditing()
        guard hasPendingAnnotations else { return inputData ?? Data() }
        let graph = commentGraph ?? PDFCommentGraph(document: document, sourceData: inputData, allowSignatureChanges: true)
        commentGraph = graph
        let bytes = try graph.serialize(document, changedWidgets: formEdits.changedWidgets)
        acceptEdit(bytes)
        return bytes
    }
    func discardChanges(to data: Data, validatedDocument: PDFDocument? = nil) {
        let position = currentReadingPosition()
        inputData = nil
        load(data, validatedDocument: validatedDocument)
        pendingReadingPosition = position
    }

    private func acceptEdit(_ bytes: Data) {
        formEdits.committed()
        hasPendingAnnotations = false
        inputData = bytes; committedData = bytes; editingError = nil
        cancelCommentScan()
        commentsLoaded = false
        if showsSidebar && (sidebar == .comments || sidebar == .highlights) { loadComments() }
    }

    func makePrintOperation() throws -> NSPrintOperation {
        guard let document, !document.isLocked, document.allowsPrinting,
              let info = NSPrintInfo.shared.copy() as? NSPrintInfo,
              let operation = document.printOperation(for: info, scalingMode: .pageScaleToFit, autoRotate: true) else { throw PDFEditing.Failure.printing }
        operation.showsPrintPanel = true; operation.showsProgressPanel = true
        return operation
    }
    func printDocument() {
        do {
            let operation = try makePrintOperation()
            if let window = view?.window { operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil) }
            else { operation.run() }
        } catch { editingError = error.localizedDescription }
    }

    var assistantSelection: (page: Int, text: String)? {
        guard let document, document.allowsCopying, !document.isLocked, view?.document === document,
              let selection = view?.currentSelection, let page = selection.pages.first,
              page.document === document, let text = selection.string, !text.isEmpty else { return nil }
        let index = document.index(for: page)
        guard index != NSNotFound else { return nil }
        // A multi-page selection must not be attributed wholly to its first page.
        let selected = selection.pages.count == 1 ? text : selection.selectionsByLine()
            .filter { $0.pages.first === page }.compactMap { PDFSelectionText.string(for: $0, on: page) }.joined(separator: " ")
        return (index + 1, String(selected.prefix(3000)))
    }

    func containsKeyboardResponder(_ responder: NSView?) -> Bool {
        guard let responder, let view else { return false }
        return responder === view || responder.isDescendant(of: view)
    }

    private func focusReader() { if let view { view.window?.makeFirstResponder(view) } }
    func previousPage() { view?.goToPreviousPage(nil); focusReader() }
    func nextPage() { view?.goToNextPage(nil); focusReader() }
    func goToPage(_ number: Int) { if number > 0, let page = document?.page(at: number - 1) { if showsOverview { openOverviewPage(page) } else { view?.go(to: page) }; focusReader() } }
    func goToOutline(_ destination: PDFDestination) {
        guard let document, let page = destination.page, page.document === document else { return }
        currentPage = document.index(for: page) + 1
        showsOverview = false
        libraryDestination = (currentPage, [], nil, false)
        view?.go(to: destination)
    }
    func unlock() {
        guard let document else { return }
        let candidate = password
        password = ""
        if document.unlock(withPassword: candidate) {
            observeFormEdits()
            assistantPassword = candidate
            passwordError = nil
            currentPage = document.pageCount > 0 ? 1 : 0
            objectWillChange.send()
        } else {
            passwordError = "That password did not unlock this PDF."
        }
    }
    func stop() {
        readingPositionSave?.cancel()
        readingPositionSave = nil
        generation = UUID()
        searchWork?.cancel()
        searchWork = nil
        pendingMatchSteps = 0
        searchMatchID = nil
        searchExcerpts.removeAll()
        document?.delegate = nil
        document?.cancelFindString()
        suspendCommentScan()
        searching = false
    }
    deinit {
        readingPositionSave?.cancel()
        searchWork?.cancel()
        commentTask?.cancel()
        document?.cancelFindString()
        observers.forEach(NotificationCenter.default.removeObserver)
    }
}

private final class SearchDelegate: NSObject, PDFDocumentDelegate {
    var match: ((PDFSelection) -> Void)?
    var finished: (() -> Void)?
    func `class`(forAnnotationType annotationType: String) -> AnyClass {
        annotationType == "Text" ? RemileNoteAnnotation.self : PDFAnnotation.self
    }
    func didMatchString(_ instance: PDFSelection) { match?(instance) }
    func documentDidEndDocumentFind(_ notification: Notification) { finished?() }
}
