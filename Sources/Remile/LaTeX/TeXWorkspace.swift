import SwiftUI
import PDFKit

struct TeXWorkspace: View {
    @ObservedObject var project: TeXProject
    let close: () -> Void
    let backTitle: String
    var title = "LaTeX"
    var projectTags: [OverleafWebClient.Tag] = []
    var freeOverleaf = false
    var overleafConnection: OverleafConnection?
    let overleafLibrary: OverleafLibrary?
    let connectionFailed: () -> Void
    let windowTitleChanged: (String) -> Void
    var reviewArchiveChanged: (OverleafThreadArchive) -> Void = { _ in }
    @MainActor init(project: TeXProject, close: @escaping () -> Void, backTitle: String = "Back to workspace", title: String = "LaTeX", projectTags: [OverleafWebClient.Tag] = [], freeOverleaf: Bool = false, overleafConnection: OverleafConnection? = nil, overleafLibrary: OverleafLibrary? = nil, previewCanvas: PDFCanvasReuse<TeXPreviewPDFView>? = nil, connectionFailed: @escaping () -> Void = {}, windowTitleChanged: @escaping (String) -> Void = { _ in }, reviewArchiveChanged: @escaping (OverleafThreadArchive) -> Void = { _ in }) {
        self.project = project; self.close = close; self.backTitle = backTitle; self.title = title; self.projectTags = projectTags
        self.freeOverleaf = freeOverleaf; self.overleafConnection = overleafConnection; self.reviewArchiveChanged = reviewArchiveChanged
        self.overleafLibrary = overleafLibrary; self.connectionFailed = connectionFailed; self.windowTitleChanged = windowTitleChanged
        self._editor = StateObject(wrappedValue: project.sourceEditor)
        self._preview = StateObject(wrappedValue: TeXPDFController(canvas: previewCanvas))
    }
    @StateObject private var assistant = DocumentAssistant()
    @StateObject private var editor: MarkdownEditorController
    @StateObject private var writing = EditorWritingReview()
    @StateObject private var zoom = ReaderZoom()
    @StateObject private var preview: TeXPDFController
    @StateObject private var presentation = Presentation()
    @State private var keyboardPane: KeyboardPane?
    private enum KeyboardPane { case source, preview }
    private final class Presentation: ObservableObject {
        @Published var paneReset = UUID(); @Published var evidence: ReferenceRecord?; @Published var references = false; @Published var review = false; @Published var writingTool: EditorToolsPanel.Tool?; @Published var notice = false; @Published var renameProject = false; @Published var renameSource = false; @Published var files = false; @Published var pane = "Source" }
    @Environment(\.workspaceForeground) private var workspaceForeground
    @RemileMotionDisabled private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage("latex.fontSize") private var fontSize = 17
    @AppStorage("latex.lineNumbers") private var lineNumbers = true
    @AppStorage(TeXMathPreviewState.preference) private var equationPreview = true
    @AppStorage("editor.language") private var language = "Automatic"
    @AppStorage(EditorDictionary.preference) private var dictionary = ""
    @AppStorage("editor.spellcheck") private var spellcheck = true
    @AppStorage("editor.showExternalEdits") private var showExternalEdits = false
    @AppStorage("latex.theme") private var theme = TeXEditorTheme.remile.rawValue
    var body: some View {
        VStack(spacing: 0) {
            toolbar.background(RemileStyle.editorBar)
                .overlay(alignment: .bottom) {
                    if contrast == .increased {
                        Rectangle().fill(RemileStyle.divider(contrast)).frame(height: 1)
                    }
                }
            if project.overleafEditingLocked {
                RemileEmptyState("Waiting for Overleaf", systemImage: "cloud", detail: "Connect and sync to open this project.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                lifecycleContent
                TeXFileTabs(project: project, notice: freeOverleaf ? "Overleaf Free · Git sync unavailable" : nil) {
                    presentation.review = false; presentation.files = true; presentation.paneReset = UUID()
                }
            }
        }.focusedSceneValue(\.workspaceActions, workspaceForeground ? WorkspaceActions(ask: { project.showsAssistant.toggle() }, references: { presentation.references = true }, restorePanes: { presentation.paneReset = UUID() }, logs: toggleLogs, find: { presentation.pane = "Source"; editor.find($0) }, complete: { presentation.pane = "Source"; editor.complete() }, nextTab: project.openFiles.count > 1 ? { project.cycleFileTab(forward: true) } : nil, previousTab: project.openFiles.count > 1 ? { project.cycleFileTab(forward: false) } : nil) : nil)
        .font(RemileType.control).background(RemileStyle.background)
        .onChange(of: project.displayName + (project.dirty ? " •" : ""), initial: true) { _, title in windowTitleChanged(title) }
    }
    private var workspaceContent: some View {
        ReaderSplit(side: .trailing, isPresented: project.showsAssistant, animatesResizing: false, initial: 330, minimum: 240, maximum: 420, minimumContent: 400, preferPaneWhenNarrow: true, label: "LaTeX Ask", revealToken: presentation.paneReset.uuidString, paneSurface: RemileStyle.surface, pane: {
            TeXAskPanel(project: project, assistant: assistant, connection: overleafConnection, archiveRead: reviewArchiveChanged, close: { project.showsAssistant = false })
                .opacity(project.showsAssistant ? 1 : 0)
                .animation(reduceMotion ? nil : RemileMotion.panel, value: project.showsAssistant)
        }, content: { editorContent })
    }
    private var editorContent: some View {
        GeometryReader { geometry in
            if geometry.size.width < 820 {
                VStack(spacing: 0) {
                    HStack {
                        Button { presentation.files.toggle() } label: { SymbolLabel("Files", systemImage: "sidebar.left") }.remileHelp("Files and outline")
                            .popover(isPresented: $presentation.files) { projectSidebar.frame(width: 300, height: 520) }
                        Spacer()
                        RemileSegmentedControl(title: "Editor pane", selection: $presentation.pane, options: ["Source", "Preview"], label: { $0 }).frame(width: 190)
                    }.padding(8)
                    ZStack {
                        if presentation.pane == "Source" {
                            sourcePane(availableHeight: geometry.size.height).modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
                        } else {
                            previewPane.modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
                        }
                    }.animation(reduceMotion ? nil : RemileMotion.navigation, value: presentation.pane)
                }
            } else {
                ReaderSplit(sizing: .files, minimum: 160, maximum: 300, minimumContent: 580,
                            label: "project files", revealToken: navigationToken, paneSurface: RemileStyle.sidebar,
                            contentSurface: sourceLeadingSurface, dividerToolbars: (0, RemileControl.toolHit),
                            dividerToolbarFocus: (false, isPaneFocused(.source)),
                            pane: { projectSidebar }, content: {
                    GeometryReader { editorGeometry in
                        ReaderSplit(sizing: .equal, minimum: 260, maximum: max(1400, geometry.size.width), minimumContent: 280,
                                    label: "LaTeX source", revealToken: navigationToken,
                                    paneSurface: usesPaper || previewSurface != nil || showingAsset ? sourceSurface : nil,
                                    contentSurface: previewSurface, dividerToolbars: (RemileControl.toolHit, previewToolbarHeight),
                                    dividerToolbarFocus: (isPaneFocused(.source), isPaneFocused(.preview)),
                                    overlaysBoundary: previewToolbarHeight > 0,
                                    pane: { sourcePane(availableHeight: editorGeometry.size.height) }, content: { previewPane })
                    }
                })
            }
        }
    }
    private var usesPaper: Bool { theme == TeXEditorTheme.paper.rawValue }
    private var showingAsset: Bool { project.buffers[project.selected] == nil }
    private var sourceSurface: Color {
        if showingAsset { return TeXPDFPreview.canvas }
        return usesPaper ? Color(nsColor: RemileStyle.paper) : RemileStyle.background
    }
    private var sourceLeadingSurface: Color {
        guard lineNumbers && !showingAsset else { return sourceSurface }
        return usesPaper ? Color(nsColor: RemileStyle.editorBar(dark: false)) : RemileStyle.editorBar
    }
    private var previewSurface: Color? {
        if project.showsLog || project.showsHistory { return RemileStyle.sidebar }
        return project.pdf == nil ? nil : TeXPDFPreview.canvas
    }
    private var previewToolbarHeight: CGFloat {
        project.pdf != nil && !project.showsLog && !project.showsHistory ? RemileControl.toolHit : 0
    }

    private var lifecycleContent: some View {
        workspaceContent
        .background(WindowResponderObserver(changed: updateKeyboardPane))
        .task(id: workspaceForeground ? EditorWritingReview.Request(file: project.selected, source: project.source.wrappedValue,
                                                                   enabled: spellcheck, language: language, dictionary: dictionary) : nil) {
            guard workspaceForeground else { writing.pauseChecking(); return }
            await writing.check(project.source.wrappedValue, enabled: spellcheck, language: language, editor: editor)
        }
        .onAppear {
            if TeXEditorTheme(rawValue: theme) == nil { theme = TeXEditorTheme.remile.rawValue }
            assistant.useHistory(project.root.path)
            if let location = project.lastPreviewLocation { project.pdfJump = .init(location: location, restoring: true) }
            editor.inspectCitation = { [weak project = project, weak state = presentation] key in
                guard let project else { return }
                let buffers = project.buffers, library = ReferenceCitationPreferences.read(project.root.path).library
                Task { @MainActor [weak state, weak project] in
                    do {
                        let record = try await Task.detached(priority: .userInitiated) { try ReferenceEvidence.resolve(key: key, sources: buffers, library: library) }.value
                        guard let project, project.buffers == buffers else { return }
                        state?.evidence = record
                    } catch { project?.message = error.localizedDescription }
                }
            }
            editor.citationCompletion = { [weak project = project, weak editor = editor] source, range, appending in
                guard let project, !Task.isCancelled else { return nil }
                if appending || ReferenceCitationCompletion.prefix(source, selection: range) != nil {
                    return await project.citations.completion(source: source, selection: range, buffers: project.buffers, appending: appending)
                }
                return await project.localCompletion.context(source, selection: range, file: project.selected, paths: project.treeFiles, buffers: project.buffers, main: project.main,
                                                             checkpoint: editor?.mathCheckpoints.ticket())
            }
            editor.prepareCitation = { [weak project = project] item in
                guard let project else { throw ReferenceFailure("The project is no longer open.") }
                try project.citations.prepare(item, project: project)
            }
            editor.citationFailure = { [weak project = project] in project?.message = $0 }
            editor.syncToPreview = { [weak project = project, weak editor = editor] in project?.syncToPDF(line: $0, hint: editor?.sourceSyncHint) }; preview.reverse = { [weak project = project] in project?.syncToSource($0) }
            project.isComposingSource = { [weak editor = editor] in editor?.textView?.hasMarkedText() == true }
            project.editSource = { [weak editor = editor, weak project = project, weak state = presentation, size = CGFloat(fontSize)] file, before, after, name, reveal in
                guard let project, !project.overleafEditingLocked else { return false }
                let view = editor?.textView
                if !reveal && (file != project.selected || view?.window == nil) {
                    return project.editBackgroundBuffer(file: file, before: before, after: after, name: name, undo: view?.undoManager)
                }
                guard let editor, let view, !view.hasMarkedText() else { return false }
                if reveal {
                    project.selected = file
                    state?.pane = "Source"
                }
                editor.update(before, size: size, serif: false, document: file)
                let selection = reveal ? NSRange(location: 0, length: 0)
                    : EditorProvenance.anchoredSelection(view.selectedRange(), before: before, after: after)
                editor.apply(.init(range: NSRange(location: 0, length: (before as NSString).length), text: after, selection: selection), name: name, focus: reveal)
                return true
            }
            if !TeXConfiguration.current.missingTools(buffers: project.buffers).isEmpty { project.message = "TeX tools are missing." }
        }
        .sheet(item: $presentation.evidence) { ReferenceEvidenceView(record: $0) }
        .sheet(isPresented: $presentation.references) {
            ReferencePicker(format: .latex, insert: { record, bibliography in
                guard let view = editor.textView, !view.hasMarkedText(), project.selected.lowercased().hasSuffix(".tex"), view.string == project.source.wrappedValue else { throw ReferenceFailure("Open a TeX source file before inserting a citation.") }
                let text = try ReferenceCitation.text(record, format: .latex)
                let range = view.selectedRange()
                try project.addReference(record, bibliography: bibliography)
                editor.apply(.init(range: range, text: text, selection: NSRange(location: range.location + (text as NSString).length, length: 0)), name: "Insert citation")
            }, bibliographies: project.buffers.keys.filter { $0.lowercased().hasSuffix(".bib") }.sorted(), context: project.root.path, changed: { project.citations.invalidate() })
        }
        .onChange(of: project.compiling) { if !project.compiling { presentation.pane = "Preview" } }
        .onChange(of: project.compileFailed) { if project.compileFailed { presentation.pane = "Preview" } }
        .onChange(of: project.selected) { presentation.renameProject = false; presentation.renameSource = false; presentation.pane = "Source" }
        .onChange(of: overleafConnection?.name, initial: true) {
            if let name = overleafConnection?.name { project.refreshConnectedName(name) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            project.refreshSharedEditMarks(for: project.selected)
        }
        .onReceive(project.liveWorkspace.recoveredDrafts) { drafts in
            guard overleafConnection != nil, workspaceForeground,
                  let draft = drafts.last(where: { $0.path == project.selected }) else { return }
            Task { @MainActor in editor.showRecoveredDraft(draft) }
        }
        .onDisappear {
            project.lastPreviewLocation = preview.currentLocation()
            assistant.cancel()
            project.releaseEditorAssistance()
            editor.inspectCitation = nil
            editor.citationCompletion = nil
            editor.prepareCitation = nil
            editor.citationFailure = nil
            project.editSource = nil
            project.isComposingSource = nil
            editor.syncToPreview = nil
            preview.reverse = { _ in }
            editor.writingReview = nil
            editor.dismissDraftNotice()
            writing.dismissSuggestion()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("remile.toggleComment"))) { event in if event.object as? TeXProject === project { editor.toggleComment() } }
        .onReceive(project.$sourceJump) { jump in
            guard let jump else { return }; presentation.pane = "Source"
            editor.update(project.buffers[jump.location.file] ?? "", size: CGFloat(fontSize), serif: false, document: jump.location.file)
            if jump.synchronizing {
                editor.revealSync(jump.location)
                return
            }
            let colour = jump.highlight == .change ? NSColor(RemileStyle.success) : RemileStyle.amber
            if let range = jump.location.range, editor.reveal(range: range, colour: colour, select: jump.highlight == nil, deletion: jump.highlight == .change && range.length == 0) { }
            else { editor.reveal(line: jump.location.line); if jump.marksLine { editor.flash(line: jump.location.line, colour: colour) } }
        }
    }
    private func updateKeyboardPane(_ responder: NSView?) {
        let pane: KeyboardPane?
        if let responder, let source = editor.textView,
           !showingAsset, responder === source || source.enclosingScrollView.map({ responder.isDescendant(of: $0) }) == true {
            pane = .source
        } else if let responder, let pdf = preview.view, previewToolbarHeight > 0,
                  responder === pdf || responder.isDescendant(of: pdf) {
            pane = .preview
        } else {
            pane = nil
        }
        if keyboardPane != pane { keyboardPane = pane }
    }

    private func isPaneFocused(_ pane: KeyboardPane) -> Bool {
        workspaceForeground && keyboardPane == pane && (pane == .source ? !showingAsset : previewToolbarHeight > 0)
    }

    @ViewBuilder private func sourcePane(availableHeight: CGFloat) -> some View {
        if project.buffers[project.selected] == nil { TeXAssetPreview(project: project) }
        else { VStack(spacing: 0) {
            HStack(spacing: 6) {
                Spacer(minLength: RemileControl.spacing)
                Button { editor.textView?.undoManager?.undo() } label: { SymbolIcon(systemName: "arrow.uturn.backward") }.remileHelp("Undo the last source edit (⌘Z)").disabled(editor.textView?.undoManager?.canUndo != true)
                Button { editor.textView?.undoManager?.redo() } label: { SymbolIcon(systemName: "arrow.uturn.forward") }.remileHelp("Restore the last undone edit (⇧⌘Z)").disabled(editor.textView?.undoManager?.canRedo != true)
                Button { theme = theme == TeXEditorTheme.paper.rawValue ? TeXEditorTheme.remile.rawValue : TeXEditorTheme.paper.rawValue } label: { SymbolIcon(systemName: "circle.lefthalf.filled") }
                    .accessibilityLabel("Source background").accessibilityValue((TeXEditorTheme(rawValue: theme) ?? .remile).title)
                    .remileHelp(theme == TeXEditorTheme.paper.rawValue ? "Switch to the default source background" : "Switch to a paper source background")
                Menu { ForEach([12, 14, 16, 17, 18, 20, 24, 28], id: \.self) { value in Button("\(value) pt") { fontSize = value } } } label: { Text("\(fontSize)").monospacedDigit().font(RemileType.small) }.remileHelp("Text size")
                Button { project.syncToPDF(line: editor.selectedLine, hint: editor.sourceSyncHint); presentation.pane = "Preview" } label: { SymbolIcon(systemName: "arrow.right") }.disabled(!project.canSync).remileHelp("Show in PDF")
            }.buttonStyle(RemileToolStyle()).padding(.horizontal, 10).frame(maxWidth: .infinity).frame(height: RemileControl.toolHit).background { WorkspaceFocusBar(focused: isPaneFocused(.source)) }
            MarkdownEditor(source: project.source, controller: editor, size: CGFloat(fontSize), serif: false, texTheme: TeXEditorTheme(rawValue: theme) ?? .remile, documentID: project.selected, completionFile: project.root.appendingPathComponent(project.selected), externalRanges: project.externalEdits[project.selected] ?? [], showExternalEdits: showExternalEdits, writingReview: writing)
                .overlay(alignment: .bottom) {
                    if equationPreview {
                        TeXMathPreviewStrip(state: editor.mathPreview, document: project.selected,
                                            paper: theme == TeXEditorTheme.paper.rawValue, lineNumbers: lineNumbers,
                                            availableHeight: availableHeight, revealCaret: editor.revealCaretAboveEquationPreview)
                    }
                }
        } }
    }
    private var previewPane: some View {
        ZStack {
            VStack(spacing: 0) {
                if let pdf = project.pdf {
                    HStack(spacing: 4) {
                        Button { if let location = preview.currentLocation() { project.syncToSource(location) }; presentation.pane = "Source" } label: { SymbolIcon(systemName: "arrow.left") }.disabled(!project.canSync).remileHelp("Show in source")
                        Spacer(minLength: 0)
                        ReaderPageControl(current: preview.page, total: preview.pages, go: preview.go)
                        ReaderZoomControls(zoom: zoom)
                    }.buttonStyle(RemileToolStyle()).padding(.horizontal, 8).frame(maxWidth: .infinity).frame(height: RemileControl.toolHit).background { WorkspaceFocusBar(focused: isPaneFocused(.preview)) }
                    TeXPDFPreview(document: pdf, zoom: zoom, controller: preview, jump: project.pdfJump)
                } else {
                    RemileEmptyState("Compile to preview", systemImage: "doc.richtext").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.opacity(project.showsLog || project.showsHistory ? 0 : 1).allowsHitTesting(!project.showsLog && !project.showsHistory).accessibilityHidden(project.showsLog || project.showsHistory)
            if project.showsHistory { TeXHistoryPanel(project: project).transition(RemileMotion.arrival) }
            else if project.showsLog { TeXLogPanel(project: project).transition(RemileMotion.arrival) }
        }.animation(reduceMotion ? nil : RemileMotion.panel, value: project.showsHistory)
            .animation(reduceMotion ? nil : RemileMotion.panel, value: project.showsLog)
    }
    private var projectSidebar: some View {
        VStack(spacing: 0) {
            if let overleafConnection {
                RemileSegmentedControl(title: "Project sidebar", selection: $presentation.review, options: [false, true], label: { $0 ? "Review" : "Files" }).padding(RemileControl.spacing)
                ZStack {
                    TeXProjectSidebar(project: project).opacity(presentation.review ? 0 : 1).allowsHitTesting(!presentation.review).accessibilityHidden(presentation.review)
                    if presentation.review {
                        OverleafReviewPanel(project: project, connection: overleafConnection, archiveRead: reviewArchiveChanged)
                            .transition(RemileMotion.arrival)
                    }
                }.animation(reduceMotion ? nil : RemileMotion.panel, value: presentation.review)
            } else {
                TeXProjectSidebar(project: project)
            }
        }.background(RemileStyle.sidebar)
    }
    private func toggleLogs() {
        project.showsLog = !(project.showsLog || project.showsHistory)
        project.showsHistory = false; presentation.pane = "Preview"
    }
    private var navigationToken: String { presentation.paneReset.uuidString + String(presentation.review) + project.selected + (project.sourceJump?.id.uuidString ?? "") + (project.pdfJump?.id.uuidString ?? "") + String(project.showsLog) + String(project.showsHistory) }
    private var toolbar: some View {
        VStack(spacing: 2) {
            GeometryReader { geometry in
            let compactNavigation = geometry.size.width < 720
            ZStack {
            HStack(alignment: .center, spacing: 8) {
                Button(action: close) { SymbolIcon(systemName: "chevron.left") }.remileHelp(backTitle).accessibilityLabel(backTitle)
                if !compactNavigation {
                    Text(title).font(RemileType.heading).fixedSize()
                    Button { project.goBack() } label: { SymbolIcon(systemName: "arrow.backward") }.disabled(project.backFiles.isEmpty).remileHelp("Return to the previous source location")
                    Button { project.goForward() } label: { SymbolIcon(systemName: "arrow.forward") }.disabled(project.forwardFiles.isEmpty).remileHelp("Go to the next source location")
                }
                if geometry.size.width >= 900 {
                Button { presentation.writingTool = .focus } label: {
                    SymbolIcon(systemName: "wand.and.stars")
                        .frame(width: RemileControl.toolHit, height: RemileControl.toolHit).contentShape(Rectangle())
                }.accessibilityLabel("Writing tools").remileHelp("Writing tools")
                Button { showExternalEdits.toggle() } label: { SymbolIcon(systemName: showExternalEdits ? "eye" : "eye.slash") }.remileHelp(RemileHints.edits(showExternalEdits)).accessibilityLabel("Show edits applied through the remile CLI")
                Button { project.captureHistory(file: project.selected); project.showsHistory.toggle(); project.showsLog = false; presentation.pane = "Preview" } label: { SymbolIcon(systemName: "clock.arrow.circlepath") }.remileHelp(RemileHints.history(project.showsHistory))
                } else {
                    Menu {
                        if compactNavigation {
                            Button("Previous source location") { project.goBack() }.disabled(project.backFiles.isEmpty)
                            Button("Next source location") { project.goForward() }.disabled(project.forwardFiles.isEmpty)
                            Divider()
                        }
                        Button("Writing tools…") { presentation.writingTool = .focus }
                        Button(showExternalEdits ? "Hide edits applied through the remile CLI" : "Show edits applied through the remile CLI") { showExternalEdits.toggle() }
                        Button("History") { project.captureHistory(file: project.selected); project.showsHistory.toggle(); project.showsLog = false; presentation.pane = "Preview" }
                    } label: { SymbolIcon(systemName: "ellipsis").frame(width: RemileControl.toolHit, height: RemileControl.toolHit) }
                    .menuStyle(.borderlessButton).tint(RemileStyle.ink).buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel("Editor options")
                }
                let logSeverity = project.compiling ? nil : TeXDiagnostics.logSeverity(project.diagnostics, failed: project.compileFailed || project.setupNeeded || project.setupIssue != nil)
                let logLabel = logSeverity == .error ? "Build logs · Errors" : logSeverity == .warning ? "Build logs · Warnings" : "Build logs"
                let showingPanel = project.showsLog || project.showsHistory
                Button {
                    toggleLogs()
                } label: {
                    HStack(spacing: 6) {
                        SymbolIcon(systemName: showingPanel ? "doc.richtext" : "terminal").overlay(alignment: .topTrailing) {
                            if let logSeverity, !showingPanel {
                                Circle().fill(logSeverity == .error ? Color.red : Color.yellow).frame(width: RemileSymbol.statusDotSize, height: RemileSymbol.statusDotSize)
                                    .overlay(Circle().stroke(RemileStyle.editorBar, lineWidth: RemileSymbol.statusDotBorder))
                                    .offset(x: RemileSymbol.statusDotInset, y: RemileSymbol.statusDotInset).accessibilityHidden(true)
                            }
                        }
                    }
                }.remileHelp(showingPanel ? "Show PDF preview" : logLabel)
                    .accessibilityLabel(showingPanel ? "Show PDF" : logLabel)
                projectName(width: min(560, geometry.size.width * 0.48)).frame(maxWidth: .infinity)
                if let message = project.sourceSaveError ?? project.message, message != "Compilation failed", message != "Edited · recompile" {
                    Button { presentation.notice.toggle() } label: { SymbolIcon(systemName: "info.circle") }.remileHelp(message)
                        .popover(isPresented: $presentation.notice) { Text(message).font(RemileType.control).padding(16).frame(width: 300).background(RemileStyle.background) }
                }
                WorkspaceAskButton(isPresented: project.showsAssistant) { project.showsAssistant.toggle() }.labelStyle(.iconOnly)
                WorkspaceReferenceButton { presentation.references = true }
                TeXExportButton(project: project).frame(height: 32).remileHelp("Export")
                if !project.compiling, project.compileFailed || project.setupNeeded || project.setupIssue != nil || project.diagnostics.contains(where: { $0.severity == .error }) {
                    Button { project.setupNeeded = false; project.showsHistory = false; project.showsLog = true; presentation.pane = "Preview" } label: { SymbolIcon(systemName: "exclamationmark.circle.fill", pointSize: RemileSymbol.detailSize).accessibilityLabel("Errors").foregroundStyle(RemileStyle.warning) }
                        .remileHelp("Show errors")
                        .popover(isPresented: $project.setupNeeded, arrowEdge: .bottom) {
                            TeXCompileGuidance(project: project) {
                                project.setupNeeded = false; project.showsLog = true; presentation.pane = "Preview"
                            }
                        }
                } else if !project.compiling, project.outputCurrent, project.pdf != nil {
                    SymbolIcon(systemName: "checkmark.circle.fill").foregroundStyle(RemileStyle.success).frame(width: RemileControl.toolHit, height: RemileControl.toolHit)
                        .remileHelp("PDF matches the current source.")
                        .accessibilityLabel("PDF matches the current source")
                } else if !project.compiling, project.pdf != nil, !project.outputCurrent {
                    SymbolIcon(systemName: "circle.dashed").foregroundStyle(RemileStyle.warning).frame(width: RemileControl.toolHit, height: RemileControl.toolHit)
                        .remileHelp("Source changed. Compile to update the PDF.").accessibilityLabel("PDF needs compiling")
                }
                if let overleafConnection, let overleafLibrary {
                    OverleafSyncControl(library: overleafLibrary, project: project, connection: overleafConnection,
                                        compact: geometry.size.width < 900, connectionFailed: connectionFailed)
                }
                compileButton(compact: geometry.size.width < 900)
                compileOptions
            }.frame(height: 32)

            }
            }.frame(height: 32)
        }.font(RemileType.control).buttonStyle(RemileToolStyle()).padding(.horizontal, 12).padding(.vertical, 5)
            .sheet(item: $presentation.writingTool) { tool in
                EditorToolsPanel(project: project, tool: tool, sourceUndoManager: { editor.textView?.undoManager })
            }
    }

    private func compileButton(compact: Bool) -> some View {
        Button {
            if overleafConnection != nil { project.liveWorkspace.compilingSource() }
            project.compile()
            presentation.pane = "Preview"
        } label: {
            ZStack(alignment: .center) {
                if !compact {
                    HStack(spacing: 5) {
                        SymbolIcon(systemName: "play.fill")
                        Text("Compiling…")
                    }.hidden().accessibilityHidden(true)
                }
                HStack(alignment: .center, spacing: 5) {
                    if project.compiling {
                        TeXCompileProgress()
                            .frame(width: RemileControl.iconSlot, height: RemileControl.iconSlot)
                            .accessibilityHidden(true)
                    } else { SymbolIcon(systemName: "play.fill").accessibilityHidden(true) }
                    if !compact { Text(project.compiling ? "Compiling…" : "Compile") }
                }
            }.fixedSize()
        }
        .buttonStyle(RemileActionStyle(emphasis: .primary, disabledOpacity: 1))
        .disabled(project.compiling)
        .accessibilityLabel(project.compiling ? "Compiling PDF" : "Compile PDF")
        .accessibilityIdentifier("latex.compile")
        .keyboardShortcut(.return, modifiers: [.command])
        .remileHelp(project.compiling ? "Compiling PDF" : "Compile PDF · ⌘Return")
    }

    private var compileOptions: some View {
        ZStack {
            Color.clear
                .popover(isPresented: $project.showsSubmission, arrowEdge: .top) {
                    TeXSubmissionPopover(project: project, check: project.submission)
                }
            if project.compiling {
                Button { project.stop() } label: { SymbolIcon(systemName: "stop.fill") }
                    .accessibilityLabel("Stop compilation").remileHelp("Stop compilation")
            } else {
                Menu {
                    Button("Recompile from scratch") {
                        if overleafConnection != nil { project.liveWorkspace.compilingSource() }
                        project.compile(scratch: true); presentation.pane = "Preview"
                    }
                        .keyboardShortcut(.return, modifiers: [.command, .shift])
                    Divider()
                    Button("Submission check") { project.compareSubmission(compareEmbedded: false) }
                } label: { SymbolIcon(systemName: "chevron.down") }
                    .menuStyle(.borderlessButton).tint(RemileStyle.ink).menuIndicator(.hidden)
                    .frame(width: RemileControl.toolHit, height: RemileControl.toolHit)
                    .remileHelp("Compile options").accessibilityLabel("Compile options")
            }
        }
        .frame(width: RemileControl.toolHit, height: RemileControl.toolHit)
    }
    private func projectName(width: CGFloat) -> some View {
        HStack(spacing: 6) {
            OverleafTagMark(tags: projectTags)
            InlineName(value: project.displayName, editing: $presentation.renameProject, rename: { project.renameProject(to: $0) }, truncation: .tail)
        }.font(RemileType.heading).multilineTextAlignment(.leading)
            .padding(.horizontal, 12).frame(maxWidth: width).frame(height: 30)
            .background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: RemileRadius.control))
            .contentShape(Rectangle())
            .contextMenu {
                Button("Rename…") { presentation.renameProject = true }
                    .disabled(project.compiling)
            }
            .disabled(project.renamingProject)
            .accessibilityElement(children: .contain).accessibilityIdentifier("latex.project-title")
            .accessibilityAction(named: "Rename project") { presentation.renameProject = true }
            .remileHelp(project.displayName + " · double-click to rename")
    }
}

private struct TeXCompileProgress: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> NSProgressIndicator {
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.isIndeterminate = true
        indicator.startAnimation(nil)
        return indicator
    }

    func updateNSView(_ indicator: NSProgressIndicator, context: Context) {
        indicator.appearance = NSAppearance(named: colorScheme == .dark ? .aqua : .darkAqua)
    }
}

struct TeXSettings: View {
    var project: TeXProject? = nil
    @StateObject private var environment = EnvironmentCheck()
    @MainActor private final class EnvironmentCheck: ObservableObject {
        @Published var running = false
        @Published var presented = false
        @Published var report: TeXEnvironmentReport?
        private var work: Task<TeXEnvironmentReport, Never>?
        private var generation = UUID()
        func check(_ configuration: TeXConfiguration, project: TeXProject?) {
            guard !running else { return }
            let buffers = project?.buffers, root = project?.root, files = project?.files ?? []
            running = true; presented = true; report = nil
            generation = UUID(); let token = generation
            let task = Task.detached(priority: .utility) { TeXEnvironment.check(configuration: configuration, buffers: buffers, root: root, projectFiles: files) }
            work = task
            Task { @MainActor [weak self] in
                let report = await task.value
                guard let self, self.generation == token else { return }
                self.report = report; self.running = false; self.work = nil
            }
        }
        func cancel() { work?.cancel(); work = nil; generation = UUID(); running = false }
    }

    @AppStorage("latex.binDirectory") private var directory = "/Library/TeX/texbin"
    @AppStorage("latex.bibliography") private var bibliography = true
    @AppStorage("latex.compileTimeLimit") private var compileTimeLimit = 180
    @AppStorage("latex.theme") private var theme = TeXEditorTheme.remile.rawValue
    @AppStorage("latex.fontSize") private var fontSize = 17
    @AppStorage("latex.historyMinutes") private var historyMinutes = 3
    @AppStorage("latex.lineNumbers") private var lineNumbers = true
    @AppStorage(TeXMathPreviewState.preference) private var equationPreview = true
    @AppStorage("editor.toolSounds") private var toolSounds = true
    @AppStorage("editor.sidebarArtwork") private var sidebarArtwork = true
    @AppStorage("latex.engine") private var engine = TeXConfiguration.Engine.automatic.rawValue
    var body: some View {
        Form {
            Section("Editor") {
                RemileSettingsStepper(title: "Source text", value: $fontSize, range: 10...32, formatted: "\(fontSize) pt")
                Toggle("Line numbers", isOn: $lineNumbers)
                Toggle("Live equation preview", isOn: $equationPreview)
                EditorLanguageSettings()
                EditorDictionaryRow()
                RemileSettingsStepper(title: "History comparison", value: $historyMinutes, range: 1...30, formatted: "Every \(historyMinutes) min")
                Toggle("Tool completion sounds", isOn: $toolSounds)
                Picker("Source background", selection: $theme) { ForEach(TeXEditorTheme.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) } }
                Toggle("Workspace artwork", isOn: $sidebarArtwork)
            }
            Section("AI") { AISettingsRow() }
            Section("Typesetting") {
                Picker("Engine", selection: $engine) { ForEach(TeXConfiguration.Engine.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) } }
                TextField("TeX binaries", text: $directory).textFieldStyle(.roundedBorder)
                HStack {
                    Text(TeXConfiguration.current.available ? "latexmk detected" : "latexmk not found").foregroundStyle(.secondary)
                    Spacer()
                    Button("Choose…") { let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; if panel.runModal() == .OK, let url = panel.url { directory = url.path } }
                }
            }
            Section {
                HStack {
                    Text("Check LaTeX Environment")
                    Spacer()
                    if environment.running { ProgressView().controlSize(.small) }
                    Button("Check") { environment.check(.current, project: project) }.disabled(environment.running)
                        .popover(isPresented: $environment.presented) {
                            TeXEnvironmentResult(report: environment.report, directory: directory)
                        }
                }
            }
            Section("Compilation") {
                Picker("Time limit", selection: $compileTimeLimit) { ForEach(TeXConfiguration.timeLimitOptions, id: \.self) { Text("\($0) seconds").tag($0) } }
                SettingsHint("Allow more time for large projects.")
                Toggle("Build bibliography", isOn: $bibliography); SettingsHint("Automatic uses XeLaTeX for fontspec.") }
        }.formStyle(.grouped).scrollContentBackground(.hidden).font(RemileType.control).toggleStyle(.switch)
            .onDisappear { environment.cancel() }
            .onChange(of: directory) { environment.cancel(); environment.report = nil; environment.presented = false }
            .onChange(of: engine) { environment.cancel(); environment.report = nil; environment.presented = false }
            .onChange(of: project?.identity) { environment.cancel(); environment.report = nil; environment.presented = false }
    }
}
