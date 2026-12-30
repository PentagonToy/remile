import SwiftUI
import UniformTypeIdentifiers

struct MarkdownWorkspace: View {
    enum Mode: String, CaseIterable, Identifiable {
        case read = "Read", edit = "Edit", split = "Split"
        var id: Self { self }
    }
    @Binding var source: String
    var session: ReadingSession?
    var fileURL: URL?
    var title: String?
    var notesToggle: ShelterNotesToggle?
    var focusOnOpen: (() -> Void)?
    var liveFormatting: Bool
    private let showWorkspaceSettings: (() -> Void)?
    @StateObject private var presentation: Presentation
    @StateObject private var zoom = ReaderZoom(text: true)
    @StateObject private var editor = MarkdownEditorController()
    @StateObject private var assistant = DocumentAssistant()
    @StateObject private var writing = EditorWritingReview()
    @AppStorage("markdown.lineNumbers") private var lineNumbers = true
    @AppStorage("markdown.spellcheck") private var spellcheck = true
    @AppStorage("editor.language") private var language = "Automatic"
    @AppStorage(EditorDictionary.preference) private var dictionary = ""
    @StateObject private var preview = MarkdownPreviewModel()
    @State private var focusedPane: DocumentPane?
    @State private var copyError: String?
    private enum DocumentPane { case source, preview }
    @State private var previewRefresh: UUID?
    @State private var completedPreviewRefresh: UUID?
    @AppStorage("editor.showExternalEdits") private var showExternalEdits = false
    @AppStorage("editor.focusMode") private var focusMode = false
    @AppStorage("markdown.livePreview") private var livePreview = true
    @AppStorage("markdown.fontSize") private var fontSize = EditorSourceEditing.defaultMarkdownFontSize
    @AppStorage("reader.markdownSerif") private var serif = false
    @Environment(\.workspaceForeground) private var workspaceForeground
    @Environment(\.workspaceVisualTheme) private var theme
    @RemileMotionDisabled private var reduceMotion
    @Environment(\.undoManager) private var undoManager
    init(source: Binding<String>, mode: Mode = .read, fileURL: URL? = nil, session: ReadingSession? = nil,
         title: String? = nil, notesToggle: ShelterNotesToggle? = nil, focusOnOpen: (() -> Void)? = nil,
         liveFormatting: Bool = false, showWorkspaceSettings: (() -> Void)? = nil) {
        _source = source; _presentation = StateObject(wrappedValue: Presentation(mode: mode)); self.fileURL = fileURL; self.session = session
        self.title = title; self.notesToggle = notesToggle; self.focusOnOpen = focusOnOpen
        self.liveFormatting = liveFormatting
        self.showWorkspaceSettings = showWorkspaceSettings
    }
    final class Presentation: ObservableObject {
        @Published var mode: Mode
        @Published var references = false
        @Published var outline = false
        @Published var settings = false
        @Published var printing = false
        @Published var ask = false
        @Published var compactSplitSource = true
        @Published var paneReset = UUID()
        @Published var error: String?
        init(mode: Mode) { self.mode = mode }
    }
    private struct PreviewRequest: Equatable {
        let source: String
        let url: URL
        let visible: Bool
        let live: Bool
        let outline: Bool
        let refresh: UUID?
    }
    private var previewRequest: PreviewRequest? {
        guard workspaceForeground else { return nil }
        return PreviewRequest(source: source, url: previewURL, visible: presentation.mode != .edit,
                              live: livePreview, outline: presentation.outline, refresh: previewRefresh)
    }
    private var editorView: some View {
        MarkdownEditor(source: $source, controller: editor, size: min(32, max(11, fontSize)), serif: serif,
                       documentID: fileURL?.path, completionFile: fileURL, externalRanges: session?.externalEdits ?? [],
                       showExternalEdits: showExternalEdits, writingReview: writing, liveFormatting: liveFormatting)
    }
    private var previewView: some View { MarkdownPreview(source: source, scale: zoom.scale, wide: zoom.wide, fileURL: fileURL, serif: serif, model: preview) }
    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) { editorToolbar(compact: false); editorToolbar(compact: true) }
                .frame(maxWidth: .infinity)
                .background { WorkspaceFocusBar(focused: workspaceForeground && presentation.mode != .split && focusedPane != nil) }
            WorkspaceRule()
            ReaderSplit(sizing: .outline, isPresented: presentation.outline, animatesResizing: false, minimum: 180, maximum: 300, minimumContent: 580, label: "outline", revealToken: presentation.paneReset.uuidString, paneSurface: RemileStyle.sidebar,
                        contentSurface: presentation.mode == .read ? RemileStyle.background : lineNumbers ? RemileStyle.editorBar : RemileStyle.surface,
                        dividerToolbars: presentation.mode == .split ? (DocumentTabMetrics.height, DocumentTabMetrics.height) : (0, 0),
                        overlaysBoundary: true,
                        pane: {
                outlinePanel.opacity(presentation.outline ? 1 : 0)
                    .animation(reduceMotion ? nil : RemileMotion.panel, value: presentation.outline)
            }, content: { documentContent })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            WorkspaceRule()
            HStack(spacing: 14) {
                Spacer()
                if let error = session?.textSaveError {
                    Text(error).lineLimit(1).foregroundStyle(RemileStyle.warning).remileHelp(error)
                }
                if presentation.printing { RemileProgress().controlSize(.small); Text("Preparing print…") }
                if let count = preview.wordCount {
                    Text("\(count) \(count == 1 ? "word" : "words")").monospacedDigit()
                }
                if presentation.mode != .read { CopilotCompletionButton() }
                ReaderThemeButton()
            }.font(theme.controlFont).foregroundStyle(RemileStyle.secondaryInk).padding(.horizontal, 12)
                .frame(height: RemileControl.toolHit).background(theme.toolbar)
        }
        .background(WindowResponderObserver { responder in
            let inEditor = presentation.mode != .read && responder.map { view in
                editor.textView.map { source in
                    view === source || source.enclosingScrollView.map { view.isDescendant(of: $0) } == true
                } == true
            } == true
            let inPreview = presentation.mode != .edit && preview.html != nil
                && responder.map { $0 === preview.web || $0.isDescendant(of: preview.web) } == true
            let pane: DocumentPane? = inEditor ? .source : inPreview ? .preview : nil
            if focusedPane != pane { focusedPane = pane }
        })
        .focusedSceneValue(\.workspaceActions, workspaceForeground ? WorkspaceActions(ask: { presentation.ask.toggle() }, references: { presentation.references = true }, restorePanes: { presentation.paneReset = UUID() }, find: find, complete: presentation.mode == .read ? nil : { editor.complete() },
                         editorShortcuts: workspaceShortcuts) : nil)
        .remileModal(presented: presentation.references) { size in
            ReferencePicker(format: .markdown, insert: presentation.mode == .read ? nil : { record, _ in
                guard let view = editor.textView, !view.hasMarkedText(), view.string == source else { throw ReferenceFailure("Open the Markdown editor before inserting a citation.") }
                let text = try ReferenceCitation.text(record, format: .markdown), range = view.selectedRange()
                editor.apply(.init(range: range, text: text, selection: NSRange(location: range.location + (text as NSString).length, length: 0)), name: "Insert citation")
            }, context: fileURL?.path ?? "markdown-draft", closeDialog: { presentation.references = false }, availableSize: size)
        }
        .readerSettings(isPresented: $presentation.settings, initialPage: .markdown)
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("remile.exportMarkdownPDF"))) { event in if event.object as? ReadingSession === session { exportPDF() } }
        .font(RemileType.control).tint(DocumentTone.accent(pdf: false))
        .task {
            guard let focusOnOpen else { return }
            await Task.yield()
            guard !Task.isCancelled, let textView = editor.textView, let window = textView.window else { return }
            if window.makeFirstResponder(textView) { focusOnOpen() }
        }
        .task(id: workspaceForeground ? EditorWritingReview.Request(source: source, enabled: spellcheck, language: language, dictionary: dictionary) : nil) {
            guard workspaceForeground else { writing.pauseChecking(); return }
            await writing.check(source, enabled: spellcheck, language: language, editor: editor)
        }
        .task(id: previewRequest) { [request = previewRequest] in
            guard let request else { return }
            let manualRefresh = request.refresh != completedPreviewRefresh
            let includeHTML = manualRefresh || (request.visible && (request.live || preview.html == nil))
            await preview.render(request.source, url: request.url, includeHTML: includeHTML, includeOutline: request.outline)
            if manualRefresh, !Task.isCancelled, previewRefresh == request.refresh {
                completedPreviewRefresh = request.refresh
            }
        }
        .onChange(of: livePreview) { if livePreview, presentation.mode != .edit { preview.retryRemoteImages() } }
        .onDisappear { editor.suspend(); session?.editSource = nil; session?.isComposingText = nil; editor.writingReview = nil }
        .onAppear {
            session?.isComposingText = { [weak editor = editor] in editor?.textView?.hasMarkedText() == true }
            assistant.useHistory(fileURL?.path)
            session?.editSource = { [weak editor = editor, weak state = presentation, weak session = session, weak undoManager = undoManager] before, after in
                guard let session, let state, !Task.isCancelled, case .markdown(let current) = session.document.content, current == before else { return false }
                if state.mode == .read {
                    return session.replaceMarkdown(before: before, after: after, undoManager: undoManager)
                }
                guard let editor, let view = editor.textView, view.window != nil, view.string == before else { return false }
                let selection = EditorProvenance.anchoredSelection(view.selectedRange(), before: before, after: after)
                editor.apply(.init(range: NSRange(location: 0, length: (before as NSString).length), text: after, selection: selection), name: "CLI edit", focus: false)
                return view.string == after
            }
            preview.sourceSelection = { [weak editor = editor, weak state = presentation] line, text in
                guard state?.mode == .split else { return }
                editor?.reveal(line: line, text: text)
            }
            editor.syncToPreview = { [weak preview = preview, weak state = presentation] line in
                guard state?.mode == .split else { return }
                preview?.reveal(line: line)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("remile.print"))) { event in if event.object as? ReadingSession === session { printDocument() } }
        .remileNotice("Unable to export or print", message: $presentation.error)
        .remileNotice("Unable to copy document ID", message: $copyError)
    }
    private func find(_ action: NSTextFinder.Action) {
        if presentation.mode == .read { presentation.mode = .edit }
        if presentation.mode == .split && (action == .showFindInterface || action == .showReplaceInterface) {
            presentation.compactSplitSource = true
        }
        editor.find(action)
    }
    private var workspaceShortcuts: [RemileMenuCommand] {
        var commands = presentation.mode == .read ? [] : formatCommands.filter { $0.shortcut != nil }
        if presentation.mode != .edit { commands.append(refreshCommand) }
        return commands
    }

    private var formatMenu: some View {
        RemileCommandMenu(title: "Format", iconOnly: true, commands: formatCommands) {
            SymbolIcon(systemName: "textformat")
        }.remileHelp("Format").disabled(presentation.mode == .read)
    }

    private var formatCommands: [RemileMenuCommand] {
        [
            .init(title: "Bold", shortcut: .init("b")) { editor.wrap("**", "**", name: "Bold") },
            .init(title: "Italic", shortcut: .init("i")) { editor.wrap("*", "*", name: "Italic") },
            .init(title: "Inline code") { editor.wrap("`", "`", name: "Code") },
            .init(title: "Link", shortcut: .init("k")) { editor.wrap("[", "](https://)", name: "Link") },
            .init(title: "Heading", startsGroup: true) { editor.prefix("## ", name: "Heading") },
            .init(title: "Bullet list") { editor.prefix("- ", name: "List") },
            .init(title: "Task list") { editor.prefix("- [ ] ", name: "Task List") },
            .init(title: "Quote") { editor.insert(.quote) },
            .init(title: "Paste as Markdown", shortcut: .init("v", modifiers: [.command, .shift])) { editor.pasteMarkdown() },
            .init(title: "Math block") { editor.insert(.math) },
            .init(title: "Code block") { editor.insert(.code) }
        ] + (liveFormatting ? [.init(title: "Table") { editor.insert(.table) }] : [])
    }

    private func editorCommands(compact: Bool) -> [RemileMenuCommand] {
        var commands: [RemileMenuCommand] = [
            .init(title: "Find in document", shortcut: .init("f")) { find(.showFindInterface) }
        ]
        if compact && presentation.mode == .edit { commands += formatCommands }
        if compact && presentation.mode == .read { commands += zoom.menuCommands(text: true) }
        if compact || presentation.mode == .edit {
            commands.append(.init(title: "Export PDF…", startsGroup: true, action: exportPDF))
            if let copyDocumentID = copyDocumentID() { commands.append(copyDocumentID) }
        }
        if presentation.mode != .read {
            commands.append(.init(title: "Focus paragraph", checked: focusMode) { focusMode.toggle() })
        }
        commands.append(.init(title: RemileHints.showCLIEdits, checked: showExternalEdits) { showExternalEdits.toggle() })
        if presentation.mode != .edit { commands.append(refreshCommand) }
        commands.append(.init(title: "Settings", startsGroup: true) {
            if let showWorkspaceSettings { showWorkspaceSettings() }
            else { presentation.settings = true }
        })
        return commands
    }

    private func copyDocumentID(startsGroup: Bool = false) -> RemileMenuCommand? {
        guard let fileURL, fileURL.isFileURL, session?.isUntitled != true else { return nil }
        return .init(title: LocalDocumentIDs.Kind.markdown.copyTitle, startsGroup: startsGroup) {
            LocalDocumentIDs.copy(fileURL, kind: .markdown) { copyError = $0 }
        }
    }

    @ViewBuilder private var exportButton: some View {
        if let copyDocumentID = copyDocumentID(startsGroup: true) {
            RemileCommandMenu(title: "Export", iconOnly: true, commands: [
                .init(title: "PDF…", action: exportPDF), copyDocumentID
            ]) { DocumentActionIcon(action: .export) }
                .remileHelp("Export")
        } else {
            Button(action: exportPDF) { DocumentActionIcon(action: .export) }
                .accessibilityLabel("Export PDF").remileHelp("Export PDF…")
        }
    }

    private var refreshCommand: RemileMenuCommand {
        .init(title: "Refresh preview", shortcut: .init(.return, modifiers: [.command]), action: render)
    }

    private func editorToolbar(compact: Bool) -> some View {
        HStack(spacing: RemileControl.spacing) {
                if let notesToggle { notesToggle }
                if let title {
                    Text(title).font(RemileType.documentTitle).lineLimit(1).truncationMode(.middle).remileHelp(title)
                } else {
                    Text("Markdown").font(RemileType.documentTitle).lineLimit(1)
                }
                Button { presentation.outline.toggle() } label: {
                    SymbolIcon(systemName: "list.bullet.indent")
                        .foregroundStyle(presentation.outline ? theme.accent : theme.ink)
                }
                .remileHelp(presentation.outline ? "Hide outline" : "Show outline").accessibilityLabel("Document outline")
                .accessibilityAddTraits(presentation.outline ? .isSelected : [])
                if !liveFormatting && compact {
                    RemileMenuPicker(title: "Document mode", value: presentation.mode.rawValue, selection: $presentation.mode,
                                     options: Mode.allCases, label: \.rawValue).fixedSize()
                } else if !liveFormatting {
                    WorkspaceTabs(title: "Document mode", selection: $presentation.mode, options: Mode.allCases, label: \.rawValue)
                }
                Spacer(minLength: 4)
                if !compact {
                    if presentation.mode == .read { ReaderZoomControls(zoom: zoom, text: true) }
                    if presentation.mode == .edit { formatMenu; findButton }
                }
                EditorWritingReviewButton(review: writing, editor: editor, reveal: {
                    if presentation.mode == .read { presentation.mode = .edit }
                })
                WorkspaceAskButton(isPresented: presentation.ask) { presentation.ask.toggle() }.labelStyle(.iconOnly)
                WorkspaceReferenceButton { presentation.references = true }
                if !compact, presentation.mode != .edit { exportButton }
                RemileCommandMenu(title: "Markdown options", iconOnly: true, commands: editorCommands(compact: compact)) {
                    SymbolIcon(systemName: "ellipsis")
                }.remileHelp("Markdown options")
            }.font(theme.controlFont).buttonStyle(RemileToolStyle())
            .padding(.horizontal, DocumentTabMetrics.inset).frame(height: DocumentTabMetrics.height)
    }

    private var findButton: some View {
        Button { find(.showFindInterface) } label: { SymbolIcon(systemName: "magnifyingglass") }
            .accessibilityLabel("Find in document").remileHelp("Find in document · ⌘F")
    }
    private var outlinePanel: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Outline").font(RemileType.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { presentation.outline = false } label: { SymbolIcon(systemName: "xmark") }
                    .buttonStyle(RemileToolStyle()).accessibilityLabel("Close outline").remileHelp("Close outline")
            }.padding(.horizontal, 12).frame(height: DocumentTabMetrics.height).background(theme.toolbar)
            WorkspaceRule()
            if preview.sections.isEmpty {
                Text("No headings in this file").font(RemileType.small).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(preview.sections, id: \.number) { section in
                            Button { editor.reveal(line: section.line); preview.reveal(section: section.number) } label: {
                                Text(section.title).font(RemileType.callout.weight(section.level == 1 ? .semibold : .regular))
                                    .lineLimit(2).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.leading, CGFloat(section.level - 1) * 10 + 10).padding(.trailing, 10).padding(.vertical, 7)
                                    .contentShape(Rectangle())
                            }.buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
                        }
                    }.padding(4)
                }.scrollBounceBehavior(.basedOnSize)
            }
        }.frame(maxHeight: .infinity, alignment: .top).background(RemileStyle.sidebar)
    }
    private var documentContent: some View {
        ReaderSplit(side: .trailing, isPresented: presentation.ask, animatesResizing: false, initial: 330, minimum: 240, maximum: 420, minimumContent: 280, preferPaneWhenNarrow: true, label: "Markdown Ask", revealToken: presentation.paneReset.uuidString, paneSurface: theme.pane, overlaysBoundary: true, pane: {
            ZStack {
                if presentation.ask {
                    AssistantPanel(assistant: assistant, passages: [], topic: fileURL?.deletingPathExtension().lastPathComponent ?? "this document", select: { item in editor.reveal(line: item.location.unit); presentation.ask = false }, close: { presentation.ask = false }, retrieve: { question in
                        let lines = source.components(separatedBy: "\n")
                        let passages = stride(from: 0, to: lines.count, by: 16).map { index in AssistantPassage(location: .init(path: fileURL?.path ?? "Untitled.md", unit: index + 1, label: "Line \(index + 1)"), text: lines[index..<min(lines.count, index + 16)].joined(separator: "\n")) }
                        return AssistantRetrieval.rank(passages, question: question)
                    }).modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
                }
            }.animation(reduceMotion ? nil : RemileMotion.panel, value: presentation.ask)
        }, content: { documentMode })
    }
    private var documentMode: some View {
        ZStack {
            switch presentation.mode {
            case .read:
                previewView.modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
            case .edit:
                editorView.modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
            case .split:
                GeometryReader { geometry in
                    let compact = geometry.size.width < 280 + 280 + ReaderSplit<EmptyView, EmptyView>.handleWidth
                    ReaderSplit(sizing: .equal, minimum: 280, maximum: .greatestFiniteMagnitude, minimumContent: 280,
                                preferPaneWhenNarrow: true, narrowPanePresented: $presentation.compactSplitSource,
                                label: "Markdown editor", revealToken: presentation.paneReset.uuidString,
                                paneSurface: RemileStyle.surface, contentSurface: RemileStyle.background,
                                dividerToolbars: (DocumentTabMetrics.height, DocumentTabMetrics.height),
                                dividerToolbarFocus: (workspaceForeground && focusedPane == .source, workspaceForeground && focusedPane == .preview),
                                overlaysBoundary: true,
                                pane: { splitPane(.source, compact: compact) { editorView } },
                                content: { splitPane(.preview, compact: compact) { previewView } })
                }.modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
            }
        }.animation(reduceMotion ? nil : RemileMotion.navigation, value: presentation.mode)
    }

    private func splitPane<Content: View>(_ pane: DocumentPane, compact: Bool, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                Text(pane == .source ? "Source" : "Preview").font(theme.controlFont.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if compact {
                    Button(pane == .source ? "Preview" : "Source") {
                        presentation.compactSplitSource = pane != .source
                    }.accessibilityLabel(pane == .source ? "Show preview" : "Show source")
                }
                if pane == .source {
                    formatMenu
                    findButton
                    Button { preview.reveal(line: editor.selectedLine) } label: { SymbolIcon(systemName: "arrow.right") }
                        .disabled(!preview.showsWebPreview).accessibilityLabel("Show source in preview").remileHelp("Show source in preview")
                } else {
                    Button { preview.revealSource() } label: { SymbolIcon(systemName: "arrow.left") }
                        .disabled(!preview.showsWebPreview).accessibilityLabel("Show preview selection in source").remileHelp("Show preview selection in source")
                    ReaderZoomControls(zoom: zoom, text: true, compact: compact)
                    if !livePreview {
                        Button(action: render) { SymbolIcon(systemName: "arrow.clockwise") }
                            .accessibilityLabel("Refresh preview").remileHelp("Refresh preview")
                    }
                }
            }.buttonStyle(RemileToolStyle()).padding(.horizontal, DocumentTabMetrics.inset)
                .frame(height: DocumentTabMetrics.height)
                .background { WorkspaceFocusBar(focused: workspaceForeground && focusedPane == pane) }
            WorkspaceRule()
            content()
        }
    }
    private var previewURL: URL { fileURL ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Untitled.md") }
    private func render() {
        preview.retryRemoteImages()
        previewRefresh = UUID()
    }
    private func exportPDF() {
        guard !presentation.printing else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.pdf]; panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled") + ".pdf"
        guard panel.runModal() == .OK, let output = panel.url else { return }
        presentation.printing = true
        let snapshot = source, url = previewURL
        Task { @MainActor in
            defer { presentation.printing = false }
            do {
                let html = try await Task.detached { var renderer = MarkdownHTML(baseURL: url); return try renderer.document(snapshot) }.value
                try await MarkdownPDF.write(html, to: output)
            } catch { presentation.error = error.localizedDescription }
        }
    }
    private func printDocument() {
        guard !presentation.printing else { return }; presentation.printing = true
        let source = source, url = fileURL
        Task { @MainActor in
            defer { presentation.printing = false }
            do { try await MarkdownPrinting.run(source: source, fileURL: url) }
            catch { presentation.error = error.localizedDescription }
        }
    }
}
