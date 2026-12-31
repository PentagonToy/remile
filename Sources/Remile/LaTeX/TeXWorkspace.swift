import SwiftUI
import PDFKit

struct TeXWorkspace: View {
    @Environment(\.workspaceVisualTheme) private var interfaceTheme
    @ObservedObject var project: TeXProject
    let close: () -> Void
    let switcher: WorkspaceSwitcher?
    let backTitle: String
    var title = "LaTeX"
    var projectTags: [OverleafWebClient.Tag] = []
    var freeOverleaf = false
    var overleafConnection: OverleafConnection?
    let overleafLibrary: OverleafLibrary?
    let connectionFailed: () -> Void
    let windowTitleChanged: (String) -> Void
    var reviewArchiveChanged: (OverleafThreadArchive) -> Void = { _ in }
    @MainActor init(project: TeXProject, close: @escaping () -> Void, backTitle: String = "Back to workspace", title: String = "LaTeX", projectTags: [OverleafWebClient.Tag] = [], freeOverleaf: Bool = false, overleafConnection: OverleafConnection? = nil, overleafLibrary: OverleafLibrary? = nil, previewCanvas: PDFCanvasReuse<TeXPreviewPDFView>? = nil, connectionFailed: @escaping () -> Void = {}, windowTitleChanged: @escaping (String) -> Void = { _ in }, switcher: WorkspaceSwitcher? = nil, reviewArchiveChanged: @escaping (OverleafThreadArchive) -> Void = { _ in }) {
        self.project = project; self.close = close; self.backTitle = backTitle; self.title = title; self.projectTags = projectTags
        self.freeOverleaf = freeOverleaf; self.overleafConnection = overleafConnection; self.reviewArchiveChanged = reviewArchiveChanged
        self.overleafLibrary = overleafLibrary; self.connectionFailed = connectionFailed; self.windowTitleChanged = windowTitleChanged
        self.switcher = switcher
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
    @State private var contentWidth: CGFloat?
    private final class Presentation: ObservableObject {
        @Published var paneReset = UUID()
        @Published var evidence: ReferenceRecord? {
            didSet { if evidence == nil { insertEvidence = nil } }
        }
        var insertEvidence: (() throws -> Void)?
        @Published var references = false
        @Published var review = false
        @Published var writingTool: EditorToolsPanel.Tool?
        @Published var notice = false
        @Published var renameProject = false
        @Published var overleafFileReview: [String] = []
        @Published var files = true
        @Published var filePopover = false
        @Published var settings = false
        @Published var showsPDF = true
        @Published var pane = "Source"
        let fileNavigator = TeXSidebarState()
    }
    @Environment(\.workspaceForeground) private var workspaceForeground
    @RemileMotionDisabled private var reduceMotion
    @AppStorage("latex.fontSize") private var fontSize = EditorSourceEditing.defaultTeXFontSize
    @AppStorage("latex.lineNumbers") private var lineNumbers = true
    @AppStorage(TeXMathPreviewState.preference) private var equationPreview = true
    @AppStorage("editor.language") private var language = "Automatic"
    @AppStorage(EditorDictionary.preference) private var dictionary = ""
    @AppStorage("editor.spellcheck") private var spellcheck = true
    @AppStorage("editor.showExternalEdits") private var showExternalEdits = false
    @AppStorage("latex.theme") private var theme = TeXEditorTheme.remile.rawValue
    var body: some View {
        VStack(spacing: 0) {
            toolbar.background(interfaceTheme.toolbar).disabled(presentation.overleafFileReview.count > 1)
            WorkspaceRule()
            if project.overleafEditingLocked {
                Group {
                    if let issue = project.liveWorkspace.issue {
                        RemileEmptyState("Couldn’t open local copy", detail: issue)
                    } else {
                        RemileProgress("Opening local copy…", layout: .stacked)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let reviewingFiles = presentation.overleafFileReview.count > 1
                lifecycleContent
                    .environment(\.workspaceForeground, workspaceForeground && !reviewingFiles)
                    .opacity(reviewingFiles ? 0 : 1)
                    .accessibilityHidden(reviewingFiles)
                    .allowsHitTesting(!reviewingFiles)
                    .overlay {
                        if reviewingFiles {
                            GeometryReader { geometry in
                                OverleafAttachmentReview(live: project.liveWorkspace, paths: presentation.overleafFileReview,
                                                         availableSize: geometry.size, workspace: true, close: closeFileReview)
                                    .background(interfaceTheme.canvas)
                            }
                        }
                    }
            }
        }.focusedSceneValue(\.workspaceActions, workspaceForeground && presentation.overleafFileReview.isEmpty ? WorkspaceActions(ask: { project.showsAssistant.toggle() }, references: toggleReferences, restorePanes: { presentation.paneReset = UUID() }, logs: toggleLogs, find: { presentation.pane = "Source"; editor.find($0) }, complete: { presentation.pane = "Source"; editor.complete() }, editorShortcuts: navigationCommands + (project.compiling ? [] : [recompileCommand])) : nil)
        .font(RemileType.control).background(interfaceTheme.canvas)
        .readerSettings(isPresented: $presentation.settings, initialPage: .latex, project: project)
        .remileModal(presented: project.showsSubmission) { _ in
            TeXSubmissionReview(project: project, check: project.submission)
        }
        .remileModal(presented: presentation.writingTool != nil) { size in
            if let tool = presentation.writingTool {
                EditorToolsPanel(project: project, tool: tool, availableSize: size, sourceUndoManager: { editor.textView?.undoManager }) {
                    presentation.writingTool = nil
                    if let view = editor.textView { view.window?.makeFirstResponder(view) }
                }
                .id(tool)
            }
        }
        .remileModal(presented: presentation.overleafFileReview.count == 1) { size in
            OverleafAttachmentReview(live: project.liveWorkspace, paths: presentation.overleafFileReview,
                                     availableSize: size, close: closeFileReview)
        }
        .onChange(of: project.displayName + (project.dirty ? " •" : ""), initial: true) { _, title in windowTitleChanged(title) }
    }
    private func closeFileReview() {
        presentation.overleafFileReview = []
        if let source = editor.textView { source.window?.makeFirstResponder(source) }
    }

    private var workspaceContent: some View {
        ReaderSplit(side: .trailing, isPresented: project.showsAssistant, animatesResizing: false, initial: 330, minimum: 240, maximum: 420, minimumContent: 400, preferPaneWhenNarrow: true, label: "LaTeX Ask", revealToken: presentation.paneReset.uuidString, paneSurface: interfaceTheme.pane, overlaysBoundary: true, pane: {
            TeXAskPanel(project: project, assistant: assistant, connection: overleafConnection, archiveRead: reviewArchiveChanged, close: { project.showsAssistant = false })
                .opacity(project.showsAssistant ? 1 : 0)
                .animation(reduceMotion ? nil : RemileMotion.panel, value: project.showsAssistant)
        }, content: { editorContent })
    }
    private var editorContent: some View {
        GeometryReader { geometry in
            let layout = layout(for: geometry.size.width)
            let compactInspector = !layout.showsSplit && presentation.pane == "Preview"
            ReaderSplit(sizing: .files, isPresented: layout.showsFileColumn, minimum: 170, maximum: 280,
                        minimumContent: 720, label: "project files", revealToken: presentation.paneReset.uuidString,
                        paneSurface: interfaceTheme.pane, contentSurface: interfaceTheme.canvas,
                        dividerToolbars: (DocumentTabMetrics.height, DocumentTabMetrics.height),
                        overlaysBoundary: true, pane: {
                TeXProjectSidebar(project: project, state: presentation.fileNavigator, showSettings: showProjectSettings)
            }, content: {
                ReaderSplit(side: .trailing, isPresented: layout.showsSplit && inspectorVisible,
                            initial: layout.inspectorWidth, minimum: 280, maximum: 620, minimumContent: 420,
                            label: "LaTeX source", revealToken: navigationToken, paneSurface: interfaceTheme.pane,
                            contentSurface: interfaceTheme.canvas, dividerToolbars: (DocumentTabMetrics.height, DocumentTabMetrics.height),
                            overlaysBoundary: true, pane: {
                    if layout.showsSplit, inspectorVisible {
                        supportingPane
                    }
                }, content: {
                    sourcePane(availableHeight: geometry.size.height)
                        .environment(\.workspaceForeground, workspaceForeground && !compactInspector)
                })
            })
            .opacity(compactInspector ? 0 : 1)
            .allowsHitTesting(!compactInspector)
            .accessibilityHidden(compactInspector)
            .overlay {
                if compactInspector { supportingPane }
            }
            .onChange(of: geometry.size.width, initial: true) { _, width in
                contentWidth = width
                if layout.canDockFiles, presentation.filePopover { revealFiles() }
            }
        }
    }

    private func layout(for width: CGFloat) -> TeXWorkspaceLayout {
        TeXWorkspaceLayout(width: width, filesRequested: presentation.files)
    }

    private func revealFiles() {
        presentation.filePopover = false
        presentation.files = true
        presentation.paneReset = UUID()
    }

    private var inspectorVisible: Bool {
        presentation.showsPDF || presentation.review || presentation.references || presentation.evidence != nil || project.showsLog || project.showsHistory
    }

    private var supportingPane: some View {
        let compact = contentWidth.map { !layout(for: $0).showsSplit } ?? false
        return VStack(spacing: 0) {
            HStack(spacing: RemileControl.spacing) {
                if compact {
                    Button(action: returnToSource) { SymbolLabel("Source", systemImage: "chevron.left") }
                        .buttonStyle(RemileToolStyle()).accessibilityLabel("Back to source").remileHelp("Back to source")
                }
                if presentation.evidence != nil {
                    Text("Citation evidence").font(interfaceTheme.panelHeadingFont).accessibilityAddTraits(.isHeader)
                } else if presentation.references {
                    Text("References").font(interfaceTheme.panelHeadingFont).accessibilityAddTraits(.isHeader)
                } else if overleafConnection != nil {
                    WorkspaceTabs(title: "Project preview", selection: $presentation.review,
                                  options: [false, true], help: { $0 ? nil : pdfFreshnessHelp },
                                  label: { $0 ? "Review" : "PDF" })
                } else {
                    Text("PDF").font(interfaceTheme.panelHeadingFont).accessibilityAddTraits(.isHeader)
                        .remileHelp(pdfFreshnessHelp ?? "")
                }
                Spacer(minLength: 0)
                if presentation.evidence != nil, presentation.references {
                    Button { presentation.evidence = nil } label: { SymbolIcon(systemName: "chevron.left") }
                        .buttonStyle(RemileToolStyle()).accessibilityLabel("Back to references").remileHelp("Back to references")
                }
                if !compact {
                    Button(action: closeInspector) { SymbolIcon(systemName: "xmark") }
                        .buttonStyle(RemileToolStyle()).accessibilityLabel("Close supporting pane").remileHelp("Close supporting pane")
                }
            }
            .padding(.horizontal, DocumentTabMetrics.inset)
            .frame(height: DocumentTabMetrics.height)
            .background { WorkspaceFocusBar(focused: isPaneFocused(.preview)) }
            WorkspaceRule()
            ZStack {
                previewPane
                    .opacity(presentation.review || presentation.references || presentation.evidence != nil ? 0 : 1)
                    .allowsHitTesting(!presentation.review && !presentation.references && presentation.evidence == nil)
                    .accessibilityHidden(presentation.review || presentation.references || presentation.evidence != nil)
                if presentation.references {
                    citationPicker.opacity(presentation.evidence == nil ? 1 : 0)
                        .allowsHitTesting(presentation.evidence == nil)
                        .accessibilityHidden(presentation.evidence != nil)
                }
                if let record = presentation.evidence {
                    ReferenceEvidenceView(record: record, embedded: true, insertCitation: presentation.insertEvidence).id(record.id)
                } else if presentation.review, !presentation.references, let overleafConnection {
                    OverleafReviewPanel(project: project, connection: overleafConnection, archiveRead: reviewArchiveChanged)
                }
            }
        }
        .background(interfaceTheme.pane)
    }

    private func closeInspector() {
        presentation.evidence = nil
        presentation.review = false
        presentation.references = false
        presentation.showsPDF = false
        project.showsLog = false
        project.showsHistory = false
        returnToSource()
    }

    private func returnToSource() {
        presentation.pane = "Source"
        if let view = editor.textView {
            view.window?.makeFirstResponder(view)
        }
    }

    private func finishPickingReference() {
        presentation.evidence = nil
        presentation.references = false
        presentation.pane = "Source"
        if let view = editor.textView {
            view.window?.makeFirstResponder(view)
        }
    }

    private func showPDF(compact: Bool = true) {
        presentation.evidence = nil
        presentation.review = false
        presentation.references = false
        presentation.showsPDF = true
        if compact { presentation.pane = "Preview" }
    }
    private var citationPicker: some View {
        ReferencePicker(format: .latex, insert: { record, bibliography in
            guard let view = editor.textView, !view.hasMarkedText(),
                  project.selected.lowercased().hasSuffix(".tex"),
                  view.string == project.source.wrappedValue else {
                throw ReferenceFailure("Open a TeX source file before inserting a citation.")
            }
            let source = view.string
            let caret = NSRange(location: NSMaxRange(view.selectedRange()), length: 0)
            let prefix = ReferenceCitationCompletion.prefix(source, selection: caret)
            let target: ReferenceCitationCompletion.Prefix?
            if let prefix, !prefix.query.isEmpty,
               let append = ReferenceCitationCompletion.prefix(source, selection: caret, appending: true) {
                target = append
            } else {
                target = prefix
            }
            let range = target?.range ?? caret
            let text: String
            if let target {
                guard !target.usedKeys.contains(record.citationKey) else {
                    throw ReferenceFailure("This group already includes the citation.")
                }
                text = target.separator + record.citationKey + target.closing
            } else {
                text = try ReferenceCitation.text(record, format: .latex)
            }
            try project.addReference(record, bibliography: bibliography)
            let selection = NSRange(location: range.location + text.utf16.count, length: 0)
            editor.apply(.init(range: range, text: text, selection: selection), name: "Insert citation")
        }, bibliographies: project.buffers.keys.filter { $0.lowercased().hasSuffix(".bib") }.sorted(),
            context: project.root.path, saveChoice: project.chooseCitations,
            embeddedClose: finishPickingReference, openEvidence: { record, insert in
                presentation.insertEvidence = insert
                presentation.evidence = record
            })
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
            project.currentPreviewLocation = { [weak preview] in preview?.currentLocation() }
            editor.inspectCitation = { [weak project = project, weak state = presentation] key in
                guard let project else { return }
                let buffers = project.buffers, library = ReferenceCitationPreferences.read(project.root.path).library
                Task { @MainActor [weak state, weak project] in
                    do {
                        let record = try await Task.detached(priority: .userInitiated) { try ReferenceEvidence.resolve(key: key, sources: buffers, library: library) }.value
                        guard let project, project.buffers == buffers else { return }
                        state?.insertEvidence = nil
                        state?.evidence = record
                        state?.pane = "Preview"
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
        .onChange(of: project.compileFailed) { if project.compileFailed { showPDF() } }
        .onChange(of: project.selected) { presentation.evidence = nil; presentation.pane = "Source" }
        .onChange(of: overleafConnection?.name, initial: true) {
            if let name = overleafConnection?.name { project.refreshConnectedName(name) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            if workspaceForeground { project.savePosition() }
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
            if let location = preview.currentLocation() { project.lastPreviewLocation = location }
            project.currentPreviewLocation = nil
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
            guard let jump, project.selected == jump.location.file else { return }
            presentation.pane = "Source"
            editor.update(project.buffers[jump.location.file] ?? "", size: CGFloat(fontSize), serif: false, document: jump.location.file)
            if let position = jump.restore {
                editor.restorePosition(position)
                if let view = editor.textView { view.window?.makeFirstResponder(view) }
                return
            }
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
        } else if let responder, let pdf = preview.view, showsPDFToolbar,
                  responder === pdf || responder.isDescendant(of: pdf) {
            pane = .preview
        } else {
            pane = nil
        }
        if keyboardPane != pane { keyboardPane = pane }
    }

    private func isPaneFocused(_ pane: KeyboardPane) -> Bool {
        workspaceForeground && keyboardPane == pane && (pane == .source ? !showingAsset : showsPDFToolbar)
    }

    private var showingAsset: Bool { project.buffers[project.selected] == nil }
    private var showsPDFToolbar: Bool {
        project.pdf != nil && !project.showsLog && !project.showsHistory
            && !presentation.review && !presentation.references && presentation.evidence == nil
    }

    private var pdfFreshnessHelp: String? {
        guard showsPDFToolbar, !project.compiling, !project.outputCurrent else { return nil }
        return "Changes since last compile"
    }

    private func sourcePane(availableHeight: CGFloat) -> some View {
        let isSource = project.buffers[project.selected] != nil
        return VStack(spacing: 0) {
            Text((project.selected as NSString).lastPathComponent)
                .font(interfaceTheme.panelHeadingFont).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, DocumentTabMetrics.inset)
                .frame(height: DocumentTabMetrics.height)
                .background { WorkspaceFocusBar(focused: isPaneFocused(.source)) }
                .accessibilityAddTraits(.isHeader).remileHelp(project.selected)
            WorkspaceRule()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: RemileControl.spacing) {
                    if isSource {
                        if freeOverleaf {
                            SymbolIcon(systemName: "info.circle")
                                .remileHelp("Overleaf Free · Git sync unavailable")
                                .accessibilityLabel("Overleaf Free · Git sync unavailable")
                        }
                        sourceControls
                    }
                    CopilotCompletionButton()
                    ReaderThemeButton()
                }.padding(.horizontal, DocumentTabMetrics.inset)
            }
            .frame(height: RemileControl.toolHit).background(interfaceTheme.toolbar)
            WorkspaceRule()
            if isSource {
                MarkdownEditor(source: project.source, controller: editor, size: CGFloat(fontSize), serif: false, texTheme: TeXEditorTheme(rawValue: theme) ?? .remile, documentID: project.selected, completionFile: project.root.appendingPathComponent(project.selected), externalRanges: project.externalEdits[project.selected] ?? [], showExternalEdits: showExternalEdits, writingReview: writing)
                    .overlay(alignment: .bottom) {
                        if equationPreview {
                            TeXMathPreviewStrip(state: editor.mathPreview, document: project.selected,
                                               paper: theme == TeXEditorTheme.paper.rawValue, lineNumbers: lineNumbers,
                                               availableHeight: availableHeight, revealCaret: editor.revealCaretAboveEquationPreview)
                        }
                    }
            } else {
                TeXAssetPreview(project: project)
            }
        }
    }

    private var sourceControls: some View {
        HStack(spacing: RemileControl.spacing) {
            Button { editor.textView?.undoManager?.undo() } label: { SymbolIcon(systemName: "arrow.uturn.backward") }
                .remileHelp("Undo the last source edit (⌘Z)").disabled(editor.textView?.undoManager?.canUndo != true)
            Button { editor.textView?.undoManager?.redo() } label: { SymbolIcon(systemName: "arrow.uturn.forward") }
                .remileHelp("Restore the last undone edit (⇧⌘Z)").disabled(editor.textView?.undoManager?.canRedo != true)
            Button { theme = theme == TeXEditorTheme.paper.rawValue ? TeXEditorTheme.remile.rawValue : TeXEditorTheme.paper.rawValue } label: { SymbolIcon(systemName: "circle.lefthalf.filled") }
                .accessibilityLabel("Source background").accessibilityValue((TeXEditorTheme(rawValue: theme) ?? .remile).title)
                .remileHelp(theme == TeXEditorTheme.paper.rawValue ? "Switch to the default source background" : "Switch to a paper source background")
            RemileMenuPicker(title: "Text size", value: "\(fontSize)", selection: $fontSize,
                             options: [12, 14, 16, 17, 18, 20, 24, 28], label: { "\($0) pt" })
                .fixedSize().remileHelp("Text size")
            Button { showPDF(); project.syncToPDF(line: editor.selectedLine, hint: editor.sourceSyncHint) } label: { SymbolIcon(systemName: "arrow.right") }
                .disabled(!project.canSync).remileHelp("Show in PDF")
        }.buttonStyle(RemileToolStyle())
    }
    private var previewPane: some View {
        ZStack {
            VStack(spacing: 0) {
                if let pdf = project.pdf {
                    HStack(spacing: RemileControl.spacing) {
                        Button {
                            if let location = preview.currentLocation() { project.syncToSource(location) }
                            presentation.pane = "Source"
                        } label: { SymbolIcon(systemName: "arrow.left") }
                            .disabled(!project.canSync).remileHelp("Show in source")
                        Spacer(minLength: 0)
                        ReaderPageControl(current: preview.page, total: preview.pages, go: preview.go)
                        ReaderZoomControls(zoom: zoom)
                    }.buttonStyle(RemileToolStyle()).padding(.horizontal, RemileControl.spacing).frame(maxWidth: .infinity)
                        .frame(height: RemileControl.toolHit).background(interfaceTheme.toolbar)
                    WorkspaceRule()
                    TeXPDFPreview(document: pdf, zoom: zoom, controller: preview, jump: project.pdfJump)
                } else {
                    Text("Compile to preview").font(interfaceTheme.panelHeadingFont)
                        .foregroundStyle(interfaceTheme.secondaryInk)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.opacity(project.showsLog || project.showsHistory ? 0 : 1).allowsHitTesting(!project.showsLog && !project.showsHistory).accessibilityHidden(project.showsLog || project.showsHistory)
            if project.showsHistory { TeXHistoryPanel(project: project).transition(RemileMotion.arrival) }
            else if project.showsLog { TeXLogPanel(project: project).transition(RemileMotion.arrival) }
        }.animation(reduceMotion ? nil : RemileMotion.panel, value: project.showsHistory)
            .animation(reduceMotion ? nil : RemileMotion.panel, value: project.showsLog)
    }
    private func toggleLogs() {
        let wasShowing = (project.showsLog || project.showsHistory) && !compactSupportingPaneHidden
        showPDF()
        project.showsLog = !wasShowing
        project.showsHistory = false
    }

    private var navigationToken: String {
        presentation.paneReset.uuidString + String(presentation.review) + (presentation.evidence?.id.uuidString ?? "")
            + (project.pdfJump?.id.uuidString ?? "") + String(project.showsLog) + String(project.showsHistory)
    }
    private var toolbar: some View {
        GeometryReader { geometry in
            let layout = layout(for: contentWidth ?? geometry.size.width)
            let compact = geometry.size.width < 850
            HStack(spacing: RemileControl.spacing) {
                if let switcher {
                    switcher
                    WorkspaceRule(vertical: true).frame(height: 22)
                }
                Button(action: close) { SymbolIcon(systemName: "chevron.left") }
                    .remileHelp(backTitle).accessibilityLabel(backTitle)
                Button {
                    if layout.canDockFiles {
                        if presentation.files { presentation.files = false } else { revealFiles() }
                    } else { presentation.filePopover.toggle() }
                } label: {
                    if compact { SymbolIcon(systemName: "sidebar.left") }
                    else { SymbolLabel("Files", systemImage: "sidebar.left") }
                }
                .accessibilityLabel("Files and outline").remileHelp("Files and outline")
                .remilePopover(isPresented: $presentation.filePopover, dismissOnTriggerClick: true) {
                    TeXProjectSidebar(project: project, state: presentation.fileNavigator, showSettings: showProjectSettings)
                        .frame(width: 320, height: 480)
                }
                if !compact { WorkspaceRule(vertical: true).frame(height: 17) }
                HStack(spacing: RemileControl.spacing) {
                    projectName(width: min(440, geometry.size.width * 0.42))
                    if overleafConnection == nil {
                        if let problem = project.sourceSaveError {
                            documentStatus("Couldn’t save", icon: "exclamationmark.circle", showText: !compact,
                                           attention: true, detail: problem)
                        } else if project.dirty {
                            documentStatus("Unsaved edits", icon: "pencil.circle", showText: !compact)
                        } else if !compact {
                            documentStatus("Saved", icon: "checkmark.circle", showText: true, detail: "Saved on this Mac")
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    if layout.showsSplit {
                        if inspectorVisible { closeInspector() }
                        else { showPDF(); presentation.paneReset = UUID() }
                    } else if presentation.pane == "Preview" {
                        returnToSource()
                    } else if inspectorVisible {
                        presentation.pane = "Preview"
                    } else {
                        showPDF()
                        presentation.paneReset = UUID()
                    }
                } label: {
                    SymbolIcon(systemName: "sidebar.right")
                        .foregroundStyle((layout.showsSplit ? inspectorVisible : presentation.pane == "Preview") ? RemileStyle.accent : RemileStyle.ink)
                }
                .accessibilityLabel("Supporting pane").remileHelp("Show or hide the supporting pane")
                if overleafConnection != nil, !compact {
                    Button(action: toggleReview) {
                        SymbolIcon(systemName: "bubble.left.and.bubble.right")
                            .foregroundStyle(presentation.review ? RemileStyle.accent : RemileStyle.ink)
                    }
                    .accessibilityLabel("Review").accessibilityAddTraits(presentation.review ? .isSelected : [])
                    .remileHelp(presentation.review ? "Show PDF" : "Review Overleaf comments and changes")
                }
                if geometry.size.width >= (overleafConnection == nil ? 650 : 740) {
                    Button(action: toggleReferences) {
                        SymbolIcon(systemName: "books.vertical")
                            .foregroundStyle(presentation.references ? RemileStyle.accent : RemileStyle.ink)
                    }
                    .accessibilityLabel("References").accessibilityAddTraits(presentation.references ? .isSelected : [])
                    .remileHelp(presentation.references ? "Show PDF (⇧⌘R)" : "Find a reference to cite (⇧⌘R)")
                }
                TeXExportButton(project: project, overleafConnection: overleafConnection)
                    .frame(height: RemileControl.toolHit).remileHelp("Export")
                editorOptions
                if !compact { WorkspaceRule(vertical: true).frame(height: 17) }
                buildStatus
                if let overleafConnection, let overleafLibrary {
                    OverleafPeopleButton(project: project, presence: project.collaborators, compact: compact)
                    OverleafSyncControl(library: overleafLibrary, project: project, connection: overleafConnection,
                                        compact: geometry.size.width < 1020, connectionFailed: connectionFailed) {
                        if presentation.overleafFileReview.isEmpty {
                            presentation.overleafFileReview = project.liveWorkspace.reviewableAttachmentPaths
                        }
                    }
                }
                TeXCompileControl(project: project, compact: geometry.size.width < (overleafConnection == nil ? 480 : 550),
                                  recompile: recompileCommand, compile: { startCompile() })
            }.frame(maxHeight: .infinity)
        }
        .frame(height: RemileControl.workspaceBarHeight)
        .font(RemileType.control).buttonStyle(RemileToolStyle()).padding(.horizontal, 12)
    }

    private var editorOptions: some View {
        RemileCommandMenu(title: "Editor options", iconOnly: true, commands: editorCommands) {
            SymbolIcon(systemName: "ellipsis")
        }.remileHelp("Editor options")
        .remilePopover(isPresented: $presentation.notice) {
            Text(project.sourceSaveError ?? project.message ?? "").padding(16).frame(width: 300).background(interfaceTheme.canvas)
        }
    }

    private var navigationCommands: [RemileMenuCommand] {
        [
            .init(title: "Previous Source Location", enabled: !project.backFiles.isEmpty, shortcut: .init("[")) { project.goBack() },
            .init(title: "Next Source Location", enabled: !project.forwardFiles.isEmpty, shortcut: .init("]")) { project.goForward() }
        ]
    }

    private var editorCommands: [RemileMenuCommand] {
        var commands = navigationCommands + [
            .init(title: "Show PDF", startsGroup: true) {
                returnToPDF()
                presentation.paneReset = UUID()
            },
            .init(title: "References", checked: presentation.references, shortcut: .init("r", modifiers: [.command, .shift]), action: toggleReferences)
        ]
        if overleafConnection != nil {
            commands.append(.init(title: "Review", checked: presentation.review, action: toggleReview))
        }
        commands += [
            .init(title: "Ask", checked: project.showsAssistant) { project.showsAssistant.toggle() },
            .init(title: "Writing Tools…") { presentation.writingTool = .focus },
            .init(title: RemileHints.showCLIEdits, checked: showExternalEdits) { showExternalEdits.toggle() },
            .init(title: "Build Logs", startsGroup: true, action: toggleLogs),
            .init(title: "History") {
                let shouldShow = !project.showsHistory || compactSupportingPaneHidden
                showPDF()
                if shouldShow { project.captureHistory(file: project.selected) }
                project.showsHistory = shouldShow
                project.showsLog = false
            }
        ]
        if let message = project.sourceSaveError ?? project.message, message != "Edited · recompile" {
            commands.append(.init(title: "Project Notice") { presentation.notice = true })
        }
        if project.setupIssue != nil || project.setupNeeded {
            commands.append(.init(title: "TeX Setup…") { project.setupNeeded = true })
        }
        return commands
    }

    private var buildSeverity: TeXDiagnostic.Severity? {
        guard !project.compiling else { return nil }
        if project.compileFailed || project.setupNeeded || project.setupIssue != nil { return .error }
        return project.diagnosticPanel.severity
    }

    @ViewBuilder private var buildStatus: some View {
        if let severity = buildSeverity {
            let label = severity == .error ? "Build errors" : "Build warnings"
            Button(action: toggleLogs) {
                SymbolIcon(systemName: severity == .error ? "exclamationmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(severity == .error ? RemileStyle.deletion : RemileStyle.warning)
            }
            .accessibilityLabel(label)
            .remileHelp(severity == .error ? (project.diagnosticPanel.primaryError?.message ?? "Show build errors") : "Show build warnings")
            .remilePopover(isPresented: $project.setupNeeded, arrowEdge: .bottom) {
                TeXCompileGuidance(project: project, showDiagnostics: {
                    project.setupNeeded = false
                    showPDF()
                    project.showsHistory = false
                    project.showsLog = true
                }, openSettings: {
                    project.setupNeeded = false
                    showProjectSettings()
                })
            }
        }
    }

    private func documentStatus(_ title: String, icon: String, showText: Bool, attention: Bool = false, detail: String? = nil) -> some View {
        HStack(spacing: 4) {
            SymbolIcon(systemName: icon, pointSize: RemileSymbol.detailSize)
                .accessibilityHidden(true)
            if showText { Text(title).font(RemileType.small).lineLimit(1) }
        }
        .foregroundStyle(attention ? RemileStyle.warning : RemileStyle.secondaryInk)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .remileHelp(detail ?? title)
    }

    private func showProjectSettings() {
        presentation.filePopover = false
        presentation.settings = true
    }

    private func showReferences() {
        presentation.evidence = nil
        presentation.review = false
        presentation.references = true
        presentation.pane = "Preview"
        presentation.paneReset = UUID()
    }

    private var compactSupportingPaneHidden: Bool {
        guard let contentWidth else { return false }
        return !layout(for: contentWidth).showsSplit && presentation.pane != "Preview"
    }

    private func toggleReferences() {
        if presentation.references && compactSupportingPaneHidden { presentation.pane = "Preview" }
        else if presentation.references { returnToPDF() }
        else { showReferences() }
    }

    private func toggleReview() {
        if presentation.review && compactSupportingPaneHidden { presentation.pane = "Preview"; return }
        if presentation.review { returnToPDF(); return }
        presentation.evidence = nil
        presentation.review = true
        presentation.references = false
        presentation.pane = "Preview"
        presentation.paneReset = UUID()
    }

    private func returnToPDF() {
        project.showsLog = false
        project.showsHistory = false
        showPDF()
    }

    private var recompileCommand: RemileMenuCommand {
        .init(title: "Recompile from scratch", shortcut: .init(.return, modifiers: [.command, .shift])) {
            startCompile(scratch: true)
        }
    }

    private func startCompile(scratch: Bool = false) {
        if overleafConnection != nil { project.liveWorkspace.compilingSource() }
        project.compile(scratch: scratch)
        presentation.showsPDF = true
        presentation.paneReset = UUID()
    }
    private func projectName(width: CGFloat) -> some View {
        HStack(spacing: RemileControl.spacing) {
            OverleafTagMark(tags: projectTags)
            InlineName(value: project.displayName, editing: $presentation.renameProject, rename: { project.renameProject(to: $0) }, truncation: .tail)
        }.font(RemileType.documentTitle).multilineTextAlignment(.leading)
            .frame(maxWidth: presentation.renameProject ? width : nil, alignment: .leading).frame(height: 30)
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

struct TeXCompileControl: View {
    private static let labelledActionWidth: CGFloat = 134
    private static let labelWidth = RemileControl.labelWidth("Compiling")
    @ObservedObject var project: TeXProject
    let compact: Bool
    let recompile: RemileMenuCommand
    let compile: () -> Void
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.displayScale) private var displayScale
    @State private var showsOptions = false

    private var showsPanel: Bool { showsOptions || project.showsSubmission }

    var body: some View {
        let frame = RoundedRectangle(cornerRadius: theme.controlRadius)
        HStack(spacing: 0) {
            primaryAction
            Rectangle().fill(theme.primaryInk.opacity(0.38))
                .frame(width: 1 / max(1, displayScale)).padding(.vertical, 1)
                .accessibilityHidden(true).allowsHitTesting(false)
            options
        }
        .frame(height: RemileControl.toolHit)
        .fixedSize()
        .background(theme.primaryFill, in: frame)
        .clipShape(frame)
        .overlay {
            if theme != .pop { frame.strokeBorder(theme.ink.opacity(0.62)).allowsHitTesting(false) }
        }
        .popFrame(theme == .pop, radius: theme.controlRadius, depth: 3)
        .onChange(of: project.compiling) { _, compiling in if compiling { showsOptions = false } }
        .accessibilityElement(children: .contain)
    }

    private var primaryAction: some View {
        let title = project.compiling ? "Compiling PDF" : "Compile PDF"
        return Button(action: compile) {
            HStack(spacing: RemileControl.spacing) {
                if project.compiling {
                    RemileProgress(tint: theme.primaryInk).controlSize(.small)
                        .frame(width: RemileControl.iconSlot, height: RemileControl.iconSlot)
                        .accessibilityHidden(true)
                } else {
                    SymbolIcon(systemName: "play.fill")
                }
                if !compact {
                    Text(project.compiling ? "Compiling" : "Compile")
                        .lineLimit(1)
                        .frame(width: Self.labelWidth)
                }
            }
            .font(theme.controlFont.weight(theme == .pop ? .semibold : .regular))
            .frame(width: compact ? RemileControl.iconSlot + 2 * RemileControl.spacing : Self.labelledActionWidth,
                   height: RemileControl.toolHit)
            .foregroundStyle(theme.primaryInk)
            .contentShape(Rectangle())
        }
        .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
        .disabled(project.compiling)
        .accessibilityLabel(title).accessibilityIdentifier("latex.compile")
        .keyboardShortcut(.return, modifiers: [.command])
        .remileHelp(showsPanel ? nil : project.compiling ? title : title + " · ⌘Return")
    }

    private var options: some View {
        ZStack {
            if project.compiling {
                Button { project.stop() } label: {
                    SymbolIcon(systemName: "stop.fill")
                        .frame(width: RemileControl.toolHit, height: RemileControl.toolHit)
                        .foregroundStyle(theme.primaryInk).contentShape(Rectangle())
                }
                .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
                .accessibilityLabel("Stop compilation").accessibilityIdentifier("latex.compile.stop")
                .remileHelp(showsPanel ? nil : "Stop compilation")
            } else {
                RemileCommandMenu(title: "Compile options", iconOnly: true, presentation: $showsOptions, commands: [
                    recompile,
                    .init(title: "Submission check", startsGroup: true) { project.compareSubmission() },
                    .init(title: "Anonymous review check") { project.compareSubmission(mode: .project, anonymousReview: true) }
                ]) { SymbolIcon(systemName: "ellipsis").foregroundStyle(theme.primaryInk) }
                    .accessibilityIdentifier("latex.compile.options")
                    .remileHelp(showsPanel ? nil : "Compile options")
            }
        }
        .frame(width: RemileControl.toolHit, height: RemileControl.toolHit)
    }
}

struct TeXSettings: View {
    var project: TeXProject? = nil
    var centralSettings = false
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
    @AppStorage("latex.fontSize") private var fontSize = EditorSourceEditing.defaultTeXFontSize
    @AppStorage("latex.historyMinutes") private var historyMinutes = 3
    @AppStorage("latex.lineNumbers") private var lineNumbers = true
    @AppStorage(TeXMathPreviewState.preference) private var equationPreview = true
    @AppStorage("editor.toolSounds") private var toolSounds = true
    @AppStorage("editor.sidebarArtwork") private var sidebarArtwork = true
    @AppStorage("latex.engine") private var engine = TeXConfiguration.Engine.automatic.rawValue
    @FocusState private var directoryFocused: Bool
    var body: some View {
        PreferencePage {
            if centralSettings, let project {
                PreferenceSection("Current project") { TeXMainDocumentSetting(project: project) }
            }
            PreferenceSection("Editor") {
                RemileSettingsStepper(title: "Source text", value: $fontSize, range: 10...32, formatted: "\(fontSize) pt")
                Toggle("Line numbers", isOn: $lineNumbers)
                Toggle("Live equation preview", isOn: $equationPreview)
                if !centralSettings {
                    EditorLanguageSettings()
                    EditorDictionaryRow()
                }
                RemileSettingsStepper(title: "History comparison", value: $historyMinutes, range: 1...30, formatted: "Every \(historyMinutes) min")
                Toggle("Tool completion sounds", isOn: $toolSounds)
                Text("Source background").font(RemileType.section)
                RemileSegmentedControl(title: "Source background", selection: $theme,
                                       options: TeXEditorTheme.allCases.map(\.rawValue), label: { TeXEditorTheme(rawValue: $0)?.title ?? $0 })
                if !centralSettings { Toggle("Workspace artwork", isOn: $sidebarArtwork) }
            }
            if !centralSettings { PreferenceSection("AI") { AISettingsRow() } }
            PreferenceSection("Typesetting") {
                LabeledContent {
                    RemileMenuPicker(title: "Engine", value: engine, selection: $engine,
                                     options: TeXConfiguration.Engine.allCases.map(\.rawValue), label: { $0 })
                } label: {
                    HStack(spacing: RemileControl.spacing / 2) {
                        Text("Engine")
                        PreferenceHelp("Automatic LaTeX engine", text: "Automatic selects XeLaTeX when the project uses fontspec or \\setmainfont. Other projects use pdfLaTeX.")
                    }
                }
                TextField("TeX binaries", text: $directory)
                    .focused($directoryFocused)
                    .modifier(PreferenceFieldStyle(focused: directoryFocused))
                HStack {
                    Text(TeXConfiguration.current.available ? "latexmk detected" : "latexmk not found").foregroundStyle(.secondary)
                    Spacer()
                    Button("Choose…") { let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; if panel.runModal() == .OK, let url = panel.url { directory = url.path } }
                }
                HStack(spacing: RemileControl.spacing) {
                    Button("Check LaTeX Environment") { environment.check(.current, project: project) }
                        .disabled(environment.running)
                        .remilePopover(isPresented: $environment.presented) {
                            TeXEnvironmentResult(report: environment.report, directory: directory)
                        }
                    if environment.running { RemileProgress().controlSize(.small) }
                }
            }
            PreferenceSection("Compilation") {
                LabeledContent("Time limit") {
                    RemileMenuPicker(title: "Time limit", value: "\(compileTimeLimit) seconds", selection: $compileTimeLimit,
                                     options: TeXConfiguration.timeLimitOptions, label: { "\($0) seconds" })
                }
                Toggle("Build bibliography", isOn: $bibliography)
            }
        }
            .onDisappear { environment.cancel() }
            .onChange(of: directory) { environment.cancel(); environment.report = nil; environment.presented = false }
            .onChange(of: engine) { environment.cancel(); environment.report = nil; environment.presented = false }
            .onChange(of: project?.identity) { environment.cancel(); environment.report = nil; environment.presented = false }
    }
}

private struct TeXMainDocumentSetting: View {
    @ObservedObject var project: TeXProject

    var body: some View {
        LabeledContent("Main document") {
            RemileMenuPicker(title: "Main document", value: project.main, selection: Binding(get: { project.main }, set: project.chooseMain),
                             options: project.files.filter { $0.hasSuffix(".tex") }, label: { $0 })
        }
    }
}
