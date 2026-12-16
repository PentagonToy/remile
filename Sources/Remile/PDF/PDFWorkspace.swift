import SwiftUI
import PDFKit

struct PDFWorkspace: View {
    let data: Data
    var fileURL: URL? = nil
    var readingSession: ReadingSession? = nil
    let pdfTabVisible: Bool
    let canvasReuse: PDFCanvasReuse<PDFSelectionView>?
    @ObservedObject private var navigation = ReaderNavigation.shared
    let updateDocument: (Data) -> Void
    @StateObject private var session = PDFSession()
    @StateObject private var sidebarPresentation = PDFSidebarPresentation()
    @StateObject private var assistant = DocumentAssistant()
    @StateObject private var presentation = Presentation()
    @RemileMotionDisabled private var reduceMotion
    @AppStorage("assistant.provider") private var assistantProvider = "Apple Intelligence"
    @MainActor private final class Presentation: ObservableObject {
        let pdfCanvas = PDFCanvasReuse<PDFSelectionView>()
        let assistantContext = PDFAssistantContext(index: .shared)
        @Published var ask = false
        @Published var selectedPassages: [AssistantPassage] = []
        @Published var translation: SelectionTranslation?
        @Published var ocr = false
        let untitledPath = "/remile-untitled-" + UUID().uuidString + "/Untitled.pdf"
    }
    @Environment(\.undoManager) private var undoManager
    @FocusState private var searchFocused: Bool
    @State private var documentFocused = false
    @StateObject private var zoom = ReaderZoom()
    @StateObject private var slides = PDFSlidePresentation()

    private var showsAnnotationPanel: Bool {
        pdfTabVisible && session.showsSidebar && (session.sidebar == .comments || session.sidebar == .highlights)
            && session.document?.isLocked == false
    }

    init(data: Data, fileURL: URL? = nil, session: PDFSession? = nil, showAsk: Bool = false, readingSession: ReadingSession? = nil,
         pdfTabVisible: Bool = true, canvasReuse: PDFCanvasReuse<PDFSelectionView>? = nil, updateDocument: @escaping (Data) -> Void) {
        self.data = data; self.fileURL = fileURL; self.readingSession = readingSession; self.updateDocument = updateDocument
        self.pdfTabVisible = pdfTabVisible; self.canvasReuse = canvasReuse
        _session = StateObject(wrappedValue: session ?? PDFSession())
        let state = Presentation(); state.ask = showAsk
        _presentation = StateObject(wrappedValue: state)
    }

    private var workspaceContent: some View {
        VStack(spacing: 0) {
            readingHeader
            if let readingSession { PDFFileNotice(reader: readingSession) }
            readingColumns.frame(maxWidth: .infinity, maxHeight: .infinity).layoutPriority(1)
            if let message = session.citationStatus {
                HStack {
                    Text(message).font(RemileType.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Dismiss") { session.dismissCitationStatus() }
                }.padding(10).background(RemileStyle.editorBar)
            }
            PDFDocumentTabs(reader: readingSession?.allowsWindowTabs == true ? readingSession : nil)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusedSceneValue(\.pdfSlideAction, pdfTabVisible && session.document.map { !$0.isLocked && $0.pageCount > 0 } == true ? presentSlides : nil)
    }

    private var pdfActions: WorkspaceActions? {
        guard pdfTabVisible, session.document?.isLocked == false else { return nil }
        return WorkspaceActions(find: find, findAllowsReplace: false)
    }

    var body: some View {
        workspaceContent
        .background(WindowResponderObserver { responder in
            let focused = session.containsKeyboardResponder(responder)
            if documentFocused != focused { documentFocused = focused }
        })
        .focusedSceneValue(\.workspaceActions, pdfActions)
        .onAppear {
            readingSession?.pdfSession = session
            readingSession?.pdfInspection = { [weak session = session] page, find, render in
                guard let session, let document = session.document else { throw CocoaError(.fileReadUnknown) }
                return try PDFInspection.read(document, page: page ?? max(1, session.currentPage), find: find, render: render)
            }
            readingSession?.commentsExport = { [weak session = session] in
                guard let session else { throw CocoaError(.fileReadUnknown) }
                return try session.exportComments(name: fileURL?.lastPathComponent ?? "Untitled.pdf")
            }
            assistant.useHistory(fileURL.map { "pdf:" + $0.path })
            session.undoManager = undoManager
            session.readingURL = fileURL
            session.load(data, validatedDocument: readingSession?.takePreparedPDFDocument(for: data))
            if pdfTabVisible { readingSession?.checkPDFFile() }
            if showsAnnotationPanel { session.loadComments() }
            revealLibraryPage()
            if !session.query.isEmpty { session.search() }
        }
        .onChange(of: session.showsSidebar, initial: true) { _, shown in
            sidebarPresentation.setShown(shown, animated: !reduceMotion)
        }
        .onChange(of: showsAnnotationPanel) { _, shown in
            if shown { session.loadComments() }
            else { session.suspendCommentScan() }
        }
        .onChange(of: data) { _, data in
            slides.finish(); assistant.cancel(); presentation.selectedPassages = []
            session.load(data)
            if showsAnnotationPanel { session.loadComments() }
        }
        .onChange(of: fileURL) { assistant.useHistory(fileURL.map { "pdf:" + $0.path }) }
        .onChange(of: navigation.request?.id) { revealLibraryPage() }
        .onDisappear { slides.finish(); sidebarPresentation.cancel(); session.persistReadingPosition(); assistant.cancel(); session.stop(); session.protection.finish(); readingSession?.cancelPDFRefresh(); readingSession?.commentsExport = nil; readingSession?.pdfInspection = nil; readingSession?.pdfSession = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if pdfTabVisible { readingSession?.checkPDFFile() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            if pdfTabVisible { readingSession?.checkPDFFile() }
        }
        .onChange(of: pdfTabVisible) { _, visible in
            if visible { readingSession?.checkPDFFile(); revealLibraryPage() }
            else { readingSession?.cancelPDFRefresh() }
        }
        .onChange(of: session.query) { session.searchIfChanged() }
        .onChange(of: session.caseSensitive) { session.searchIfChanged() }
        .onChange(of: session.pendingAnnotationRevision) { readingSession?.objectWillChange.send() }
        .onChange(of: session.committedData) { _, bytes in if let bytes { assistant.cancel(); updateDocument(bytes) } }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("remile.print"))) { event in if event.object as? ReadingSession === readingSession { session.printDocument() } }
        .modifier(SelectionTranslationModifier(request: $presentation.translation))
        .sheet(isPresented: $presentation.ocr) { PDFDocumentOCRSheet(data: session.committedData ?? data, password: session.assistantPassword) }
    }

    private func presentSlides() {
        guard let document = session.document else { return }
        slides.start(document: document, page: session.currentPage) { [weak session] page in session?.goToPage(page) }
    }

    // Keep the PDFReader at a stable structural position when either pane opens.
    private var readingColumns: some View {
        ReaderSplit(sizing: .sidebar, isPresented: sidebarPresentation.mounted, animatesResizing: false, minimum: ReaderSidebar.minimum, maximum: ReaderSidebar.maximum, minimumContent: presentation.ask ? 720 : 380, label: "document sidebar", paneSurface: sidebarPresentation.visible ? RemileStyle.sidebar : nil, pane: {
            if sidebarPresentation.mounted {
                sidebar.opacity(sidebarPresentation.visible ? 1 : 0)
                    .offset(x: sidebarPresentation.visible ? 0 : -PDFSidebarPresentation.offset)
                    .animation(reduceMotion ? nil : PDFSidebarPresentation.animation, value: sidebarPresentation.visible)
                    .onAppear { sidebarPresentation.appeared() }
            }
        }, content: { readingAndAsk })
    }
    private var readingAndAsk: some View {
        ReaderSplit(side: .trailing, isPresented: presentation.ask, animatesResizing: false, initial: 360, minimum: 320, maximum: 440, minimumContent: 380, preferPaneWhenNarrow: true, label: "Ask panel", paneSurface: RemileStyle.surface, pane: {
            ZStack {
                if presentation.ask { assistantPanel.modifier(RemileNavigationContent()).transition(RemileMotion.arrival) }
            }.animation(reduceMotion ? nil : RemileMotion.panel, value: presentation.ask)
        }, content: { readingCanvas })
    }
    private var readingCanvas: some View {
        Group {
            if let document = session.document, !document.isLocked {
                if session.showsOverview {
                    PDFThumbnailOverview(session: session, keepsThumbnails: pdfTabVisible)
                } else {
                    PDFReader(session: session, zoom: zoom, selectionActions: selectionActions, openPDFs: { urls in
                        guard let readingSession else { return false }
                        return RemileWindows.shared.openDroppedPDFs(urls, for: readingSession)
                    }, canvasReuse: canvasReuse ?? presentation.pdfCanvas)
                }
            } else if session.document?.isLocked == true {
                VStack(spacing: 16) {
                    SymbolIcon(systemName: "lock.doc", slot: RemileSymbol.emptySlot, pointSize: RemileSymbol.emptySize).foregroundStyle(.secondary)
                    Text("Unlock this PDF").font(RemileType.heading)
                    SecureField("Password", text: $session.password)
                        .textFieldStyle(.roundedBorder).frame(width: 260).onSubmit { session.unlock() }
                    if let error = session.passwordError { Text(error).foregroundStyle(.red).font(RemileType.callout) }
                    Button("Unlock") { session.unlock() }.buttonStyle(.borderedProminent).disabled(session.password.isEmpty)
                }
            } else {
                RemileEmptyState("Unable to open PDF", systemImage: "exclamationmark.triangle", detail: "The document may be damaged or unsupported.")
            }
        }.frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
    }
    private var assistantPanel: some View {
        AssistantPanel(assistant: assistant, passages: [], topic: fileURL?.deletingPathExtension().lastPathComponent ?? "this PDF", select: { source in
            let location = source.location
            guard location.path == assistantPath else { return }
            session.revealLibraryPage(location.unit, terms: [], excerpt: source.text)
        }, close: { toggleAssistant() }, retrieve: { question in
            guard session.document?.allowsCopying == true, session.document?.isLocked == false else { throw PDFAssistantContext.Failure.restricted }
            let retrieved = try await presentation.assistantContext.passages(data: session.committedData ?? data, password: session.assistantPassword, path: assistantPath, question: question,
                currentPage: session.currentPage, selection: presentation.selectedPassages.first.map { (page: $0.location.unit, text: $0.text) } ?? session.assistantSelection, expanded: assistantProvider == "ChatGPT" && AIUsage.shared.reason == nil) { fraction in
                    await assistant.reportProgress(fraction)
                }
            return presentation.selectedPassages + retrieved.filter { passage in !presentation.selectedPassages.contains { $0.id == passage.id } }
        }, selection: presentation.selectedPassages.isEmpty ? nil : presentation.selectedPassages.map(\.text).joined(separator: "\n"), clearSelection: { presentation.selectedPassages = [] })
    }

    private var readingHeader: some View {
        VStack(spacing: 0) {
            readingControls
                .frame(maxWidth: .infinity)
                .background { WorkspaceFocusBar(focused: pdfTabVisible && documentFocused) }
            if session.isEditing || session.showsOverview || session.editingError != nil {
                VStack(alignment: .leading, spacing: 0) {
                    if session.isEditing || session.showsOverview { editingStrip.transition(.opacity) }
                    if let error = session.editingError {
                        HStack {
                            SymbolIcon(systemName: "exclamationmark.circle").foregroundStyle(.red)
                            Text(error).font(RemileType.callout)
                            Spacer()
                            Button { session.dismissEditingError() } label: { SymbolIcon(systemName: "xmark") }.buttonStyle(.plain).remileHelp("Dismiss message")
                        }.padding(.horizontal, 16).padding(.vertical, 6)
                    }
                }.background(RemileStyle.surface)
            }
        }
    }


    private var readingControls: some View {
        GeometryReader { geometry in
            readingControlRow(compact: geometry.size.width < 1000)
        }.frame(height: 32).padding(.horizontal, 16).padding(.vertical, 6)
    }
    private func readingControlRow(compact: Bool) -> some View {
        HStack(spacing: RemileControl.spacing) {
            Button { session.showsSidebar.toggle() } label: { SymbolIcon(systemName: "sidebar.left") }.remileHelp("Pages, outline, search and comments").accessibilityLabel("Document sidebar").accessibilityValue(session.showsSidebar ? "Shown" : "Hidden")
            HStack(spacing: 6) {
                if !compact { Button { session.previousPage() } label: { SymbolIcon(systemName: "chevron.up") }.remileHelp("Previous page").disabled(session.showsOverview || session.currentPage <= 1) }
                ReaderPageControl(current: session.currentPage, total: session.document?.pageCount ?? 0, go: session.goToPage)
                if !compact { Button { session.nextPage() } label: { SymbolIcon(systemName: "chevron.down") }.remileHelp("Next page").disabled(session.showsOverview || session.currentPage >= (session.document?.pageCount ?? 0)) }
            }
            Button {
                withAnimation(reduceMotion ? nil : RemileMotion.disclosure) {
                    if session.showsOverview, let page = session.document?.page(at: max(0, session.currentPage - 1)) { session.openOverviewPage(page) }
                    else {
                        session.selectedOverviewPages = Set(session.document?.page(at: max(0, session.currentPage - 1)).map { [ObjectIdentifier($0)] } ?? [])
                        session.showsOverview = true
                    }
                }
            } label: { SymbolIcon(systemName: session.showsOverview ? "doc.text" : "square.grid.2x2") }
                .remileHelp(session.showsOverview ? "Read document" : "Page overview").accessibilityLabel(session.showsOverview ? "Read document" : "Page overview").accessibilityValue(session.showsOverview ? "Overview" : "Reading")
                .disabled(session.document?.isLocked != false)
            Button { session.firstPageAlone = false; session.twoPage.toggle() } label: {
                SymbolIcon(systemName: session.twoPage ? "rectangle.split.2x1" : "rectangle")
                    .frame(width: 22)
            }.remileHelp(session.twoPage ? "Show one page" : "Show two pages")
                .accessibilityLabel("Page layout").accessibilityValue(session.twoPage ? "Two pages" : "Single page")
                .disabled(session.document == nil || session.showsOverview)

            Spacer(minLength: 12)
            PDFProtectionButton(protection: session.protection, unlock: session.requestEditingUnlock)
            Button { presentation.ocr = true } label: { SymbolIcon(systemName: "text.viewfinder") }.accessibilityLabel("Scan & OCR").remileHelp("Recognise text throughout this PDF with Apple Vision").disabled(session.document?.allowsCopying != true || session.document?.isLocked != false)
            Button { withAnimation(reduceMotion ? nil : RemileMotion.panel) { session.toggleEditing() } } label: {
                SymbolIcon(systemName: session.isEditing ? "checkmark" : "square.and.pencil")
            }.accessibilityLabel(session.isEditing ? "Finish editing PDF" : "Edit PDF")
                .remileHelp(session.isEditing ? "Finish editing PDF" : "Edit PDF text, annotations and pages").disabled(session.document == nil)
            AIToolGroup {
            AIProviderButton()
            WorkspaceAskButton(isPresented: presentation.ask, action: toggleAssistant)
                .disabled(session.document?.allowsCopying != true || session.document?.isLocked != false)

            }
            if !compact { ReaderZoomControls(zoom: zoom).disabled(session.showsOverview) }
            Button { find(.showFindInterface) } label: { SymbolIcon(systemName: "magnifyingglass") }
                .accessibilityLabel("Find in document").remileHelp("Find in document · ⌘F")
            if compact || readingSession != nil {
                PDFDocumentMenu(reader: readingSession, zoom: zoom, compact: compact, showsOverview: session.showsOverview)
            }
        }.buttonStyle(RemileToolStyle()).font(RemileType.control).labelStyle(.titleAndIcon)
    }

    private var selectionActions: PDFSelectionActions {
        PDFSelectionActions(highlight: { context, color in
            guard context.document === session.document, session.select(context.selection) else { return }; session.highlightSelection(color: color)
        }, addNote: { context in
            guard context.document === session.document, session.select(context.selection) else { return }; session.beginComment()
        }, ask: { context in
            guard context.document === session.document else { return }
            assistant.cancel(); presentation.selectedPassages = context.passages(path: assistantPath)
            if assistant.question.isEmpty { assistant.question = "Explain the selected passage." }
            presentation.ask = true
        }, translate: { context in
            guard context.document === session.document else { return }; presentation.translation = SelectionTranslation(text: context.text)
        }, removeHighlight: { document, annotation in
            guard document === session.document else { return }; session.deleteHighlight(annotation)
        }, removeNote: { document, annotation in
            guard document === session.document else { return }; session.deleteNote(annotation)
        })
    }

    private var editingStrip: some View {
        GeometryReader { geometry in
            editingControlRow(compact: geometry.size.width < 800)
        }.frame(height: 32).padding(.horizontal, 16).padding(.vertical, 6)
    }
    private func editingControlRow(compact: Bool) -> some View {
        HStack(spacing: RemileControl.spacing) {
            if !compact { Text(session.showsOverview ? "Pages" : "Edit PDF").font(RemileType.section) }
            Button { session.choosePDFs() } label: { SymbolIcon(systemName: "doc.badge.plus") }
                .disabled(!session.canArrangePages).remileHelp("Add PDFs").accessibilityLabel("Add PDFs")
            PDFPageSizeControl(session: session, compact: true).disabled(!session.canArrangePages)
            if !session.showsOverview {
            Button { session.beginComment() } label: { SymbolIcon(systemName: "text.bubble") }.accessibilityLabel("Add note")
                .disabled(session.document?.allowsCommenting != true).remileHelp("Add a note at the selection or current page")
            Button { session.highlightSelection() } label: {
                SymbolIcon(systemName: "highlighter", opticalOffset: RemileSymbol.highlighterOffset)
            }.accessibilityLabel("Highlight selected text")
                .disabled(!session.canHighlight).remileHelp("Highlight selected text")
            Menu {
                Button("Select Text") { session.drawingTool = nil }
                ForEach(PDFDrawingTool.allCases) { tool in
                    Button { session.drawingTool = tool } label: { SymbolLabel(tool.rawValue, systemImage: tool.symbol) }
                }
                Divider()
                ForEach(HighlightColor.allCases) { color in
                    Button { session.drawingColor = color } label: {
                        if session.drawingColor == color { SymbolLabel(color.name, systemImage: "checkmark") } else { Text(color.name) }
                    }
                }
            } label: {
                let tool = session.drawingTool ?? .ink
                HStack(spacing: 6) {
                    SymbolIcon(systemName: tool.symbol,
                               opticalOffset: tool == .ink ? RemileSymbol.drawingPencilOffset : 0)
                        .frame(height: RemileControl.height)
                    SymbolIcon(systemName: "chevron.down", slot: RemileControl.iconSlot - 4, pointSize: RemileSymbol.detailSize)
                }.foregroundStyle(session.drawingTool != nil ? RemileStyle.accent : RemileStyle.ink).contentShape(Rectangle())
                    .accessibilityElement(children: .ignore).accessibilityLabel("Draw or add shapes")
            }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().frame(minWidth: RemileControl.toolHit, minHeight: RemileControl.toolHit)
                .accessibilityLabel("Draw or add shapes").accessibilityValue(session.drawingTool?.rawValue ?? "Select Text")
                .remileHelp("Draw or add shapes. Escape returns to text selection.")
            }
            Spacer().frame(width: 8)
            Button { session.rotateVisiblePages(clockwise: false) } label: { SymbolIcon(systemName: "rotate.left").frame(width: RemileControl.toolHit, height: RemileControl.toolHit).contentShape(Rectangle()) }
                .buttonStyle(RemileCompactToolStyle())
                .disabled(!session.canArrangePages).remileHelp(session.showsOverview ? "Rotate selected pages left" : "Rotate current page left")
            Button { session.rotateVisiblePages(clockwise: true) } label: { SymbolIcon(systemName: "rotate.right").frame(width: RemileControl.toolHit, height: RemileControl.toolHit).contentShape(Rectangle()) }
                .buttonStyle(RemileCompactToolStyle())
                .disabled(!session.canArrangePages).remileHelp(session.showsOverview ? "Rotate selected pages right" : "Rotate current page right")
            Spacer(minLength: 12)
        }
        .buttonStyle(RemileCompactToolStyle())
    }

    private var assistantPath: String { fileURL?.path ?? presentation.untitledPath }
    private func toggleAssistant() {
        if presentation.ask { assistant.cancel() }
        presentation.ask.toggle()
    }

    private func revealLibraryPage() {
        guard pdfTabVisible, let request = navigation.request, let fileURL,
              fileURL.resolvingSymlinksInPath().path == URL(fileURLWithPath: request.path).resolvingSymlinksInPath().path else { return }
        session.revealLibraryPage(request.page, terms: request.terms, excerpt: request.noteExcerpt, addNote: request.noteExcerpt != nil)
        navigation.request = nil
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                ForEach(PDFSession.Sidebar.allCases, id: \.self) { tab in
                    Button { withAnimation(reduceMotion ? nil : RemileMotion.panel) { session.sidebar = tab } } label: {
                        SymbolIcon(systemName: sidebarSymbol(tab)).frame(width: 20, height: 20).frame(maxWidth: .infinity).frame(height: 32)
                            .foregroundStyle(session.sidebar == tab ? RemileStyle.accent : RemileStyle.ink.opacity(0.7))
                            .overlay(alignment: .topTrailing) {
                                if tab == .comments && !session.comments.isEmpty { Circle().fill(RemileStyle.accent).frame(width: 6, height: 6).padding(4).accessibilityLabel("\(session.comments.count) comments") }
                            }
                            .background(session.sidebar == tab ? RemileStyle.accent.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 4)).contentShape(Rectangle())
                    }.buttonStyle(.plain).remileHelp(tab.rawValue).accessibilityLabel("Show " + tab.rawValue).accessibilityValue(session.sidebar == tab ? "Selected" : "")
                }
            }.padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
            HStack {
                Text(session.sidebar.rawValue).font(RemileType.heading)
                Spacer(minLength: 0)
                if session.sidebar == .comments { PDFCommentExportMenu(session: session, name: fileURL?.lastPathComponent ?? "Untitled.pdf") }
            }.frame(height: 32).padding(.horizontal, 16).padding(.bottom, 8)
            switch session.sidebar {
            case .pages: if let document = session.document { PDFPagesPanel(document: document, currentPage: session.currentPage, select: session.goToPage, revision: "\(session.pageRevision):\(session.pendingAnnotationRevision)", rendersThumbnails: session.showsSidebar, keepsThumbnails: pdfTabVisible) }
            case .outline: if let document = session.document { PDFOutlinePanel(document: document, select: session.goToOutline) }
            case .search: searchPanel
            case .comments: commentsPanel
            case .highlights: highlightsPanel
            }
        }.frame(maxHeight: .infinity, alignment: .top).background(RemileStyle.sidebar)
    }
    private func sidebarSymbol(_ tab: PDFSession.Sidebar) -> String {
        switch tab {
        case .pages: return "doc.on.doc"
        case .outline: return "list.bullet.indent"
        case .search: return "magnifyingglass"
        case .comments: return "text.bubble"
        case .highlights: return "highlighter"
        }
    }

    private var searchPanel: some View {
        let matchesByPage = Dictionary(grouping: session.matches, by: \.page)
        return VStack(alignment: .leading, spacing: 10) {
            TextField("Find in this PDF", text: $session.query).textFieldStyle(.roundedBorder)
                .focused($searchFocused).onAppear { searchFocused = true }.onSubmit { session.moveSearchMatch(1) }
            Toggle("Match case", isOn: $session.caseSensitive).toggleStyle(.checkbox)
            if session.searching { ProgressView("Searching…").controlSize(.small) }
            Text(session.resultLimitReached ? "First \(PDFSession.searchMatchLimit) matches · refine your search" : "\(session.matches.count) matches").font(RemileType.caption).foregroundStyle(.secondary)
            if !session.query.isEmpty && !session.searching && session.matches.isEmpty {
                Text("No matching text. Scanned pages may need OCR.").font(RemileType.callout).foregroundStyle(.secondary)
            }
            ScrollViewReader { scroll in
                List {
                    ForEach(matchesByPage.keys.sorted(), id: \.self) { page in
                        let matches = matchesByPage[page, default: []]
                        Section("Page \(page) · \(matches.count)") {
                            ForEach(matches) { match in
                                Button { session.reveal(match) } label: {
                                    Text(session.excerpt(for: match)).lineLimit(4).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(5)
                                        .background(session.searchMatchID == match.id ? RemileStyle.accent.opacity(0.14) : Color.clear,
                                                    in: RoundedRectangle(cornerRadius: RemileRadius.control))
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityAddTraits(session.searchMatchID == match.id ? .isSelected : []).id(match.id)
                            }
                        }
                    }
                }.listStyle(.plain).scrollContentBackground(.hidden)
                .onChange(of: session.searchMatchID) { _, id in if let id { scroll.scrollTo(id) } }
            }
        }.padding(.horizontal, 16).padding(.top, 10)
    }

    private func find(_ action: NSTextFinder.Action) {
        switch action {
        case .showFindInterface:
            session.sidebar = .search
            session.showsSidebar = true
            searchFocused = true
        case .nextMatch, .previousMatch:
            if session.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { find(.showFindInterface) }
            else { session.moveSearchMatch(action == .nextMatch ? 1 : -1) }
        case .setSearchString:
            session.useSelectionForSearch()
            find(.showFindInterface)
        default: break
        }
    }

    private var highlightsPanel: some View {
        Group {
            if session.loadingComments && session.highlights.isEmpty {
                ProgressView("Loading highlights…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if session.highlights.isEmpty { RemileEmptyState("No highlights", systemImage: "highlighter").frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                List(session.highlights) { mark in
                    Button { session.reveal(mark) } label: {
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: mark.annotation.color).opacity(1)).frame(width: 5)
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Page \(mark.pageNumber)").font(RemileType.caption).foregroundStyle(.secondary)
                                Text(mark.text).lineLimit(4).multilineTextAlignment(.leading)
                            }
                        }.padding(.vertical, 5)
                    }.buttonStyle(.plain).listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .contextMenu { Button("Delete Highlight", role: .destructive) { session.deleteAnnotation(mark) } }
                }.listStyle(.plain).scrollContentBackground(.hidden)
            }
        }
    }

    private var commentsPanel: some View {
        VStack(spacing: 0) {
            if !session.comments.isEmpty || !session.noteQuery.isEmpty {
                HStack(spacing: RemileControl.spacing) {
                    SymbolIcon(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Find a note", text: $session.noteQuery).textFieldStyle(.plain)
                        .accessibilityLabel("Find a note")
                    if !session.noteQuery.isEmpty {
                        Button { session.noteQuery = "" } label: { SymbolIcon(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear note search")
                    }
                }.padding(12)
            }
            commentList
            if let context = session.draftContext {
                VStack(alignment: .leading, spacing: 10) {
                    Text(session.isEditingNote ? "Edit note" : session.isReplyDraft ? "Reply" : "New note").font(RemileType.heading)
                    Text(context).font(RemileType.caption).foregroundStyle(.secondary).lineLimit(3)
                    TextField("Author (optional)", text: $session.author).textFieldStyle(.roundedBorder)
                    TextEditor(text: $session.draft).frame(height: 90).border(.secondary.opacity(0.2))
                        .accessibilityLabel(session.isEditingNote ? "Edit note" : "New note")
                    HStack {
                        Button("Cancel") { session.cancelComment() }
                        Spacer()
                        Button(session.isEditingNote ? "Save note" : session.isReplyDraft ? "Add reply" : "Add note") { session.saveComment() }.buttonStyle(.borderedProminent)
                            .disabled(session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }.padding(12).background(RemileStyle.editorBar)
            }
        }
    }

    private var commentList: some View {
        Group {
            if session.loadingComments && session.comments.isEmpty {
                ProgressView("Loading notes…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if session.comments.isEmpty {
                RemileEmptyState("No notes", systemImage: "text.bubble").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if session.visibleThreads.isEmpty {
                Text("No matching notes").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(session.visibleThreads) { thread in
                                VStack(alignment: .leading, spacing: 0) {
                                    commentCard(thread.root, parent: session.parentComment(of: thread.root),
                                                hasReplies: !thread.replies.isEmpty)
                                    ForEach(Array(thread.replies.enumerated()), id: \.element.id) { index, reply in
                                        commentCard(reply, parent: session.parentComment(of: reply))
                                            .padding(.leading, 24).padding(.bottom, 10)
                                            .background(alignment: .leading) {
                                                NoteReplyBranch(last: index == thread.replies.count - 1)
                                                    .stroke(RemileStyle.accent.opacity(0.35), style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                                                    .frame(width: 24).accessibilityHidden(true)
                                            }.padding(.leading, 12)
                                    }
                                }.background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                            }
                        }.padding(12)
                    }
                    .onChange(of: session.selectedComment) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
                }
            }
        }
    }
    private func commentCard(_ comment: PDFSession.Comment, parent: PDFSession.Comment?, hasReplies: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(comment.author).font(RemileType.caption.bold())
                Spacer()
                Button("p. \(comment.pageNumber)") { session.reveal(comment) }
                    .buttonStyle(.plain).font(RemileType.caption).foregroundStyle(.secondary)
                    .remileHelp("Show comment on the page")
            }
            if let original = parent {
                SymbolLabel("Reply to \(original.author)", systemImage: "arrow.turn.up.left").font(RemileType.small).foregroundStyle(RemileStyle.accent)
                Text(original.text).font(RemileType.small).foregroundStyle(.secondary).lineLimit(1).help(original.text)
            }
            Text(comment.text).textSelection(.enabled).multilineTextAlignment(.leading)
            if let date = comment.annotation.modificationDate {
                Text(date, format: .dateTime.day().month(.abbreviated).year())
                    .font(RemileType.small).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Edit") { session.beginEditingNote(comment.annotation) }.buttonStyle(.borderless).font(RemileType.caption)
                    .disabled(session.document?.allowsCommenting != true || session.document?.isEncrypted == true)
                Button("Reply") { session.beginReply(comment) }.buttonStyle(.borderless).font(RemileType.caption)
                    .disabled(session.document?.allowsCommenting != true || session.document?.isEncrypted == true)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(session.selectedComment == comment.id ? RemileStyle.accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
        .contextMenu { Button(comment.parent == nil && hasReplies ? "Delete Thread" : "Delete Note", role: .destructive) { session.deleteAnnotation(comment) } }
        .id(comment.id)
    }

}

private struct NoteReplyBranch: Shape {
    let last: Bool
    func path(in rect: CGRect) -> Path {
        let joint = min(20, rect.height)
        var path = Path()
        path.move(to: CGPoint(x: 6, y: 0))
        path.addLine(to: CGPoint(x: 6, y: max(0, joint - 8)))
        path.addQuadCurve(to: CGPoint(x: 14, y: joint), control: CGPoint(x: 6, y: joint))
        path.addLine(to: CGPoint(x: rect.maxX, y: joint))
        if !last {
            path.move(to: CGPoint(x: 6, y: max(0, joint - 8)))
            path.addLine(to: CGPoint(x: 6, y: rect.maxY))
        }
        return path
    }
}
