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
    @State private var documentFocused = false
    @State private var previewRefresh: UUID?
    @State private var completedPreviewRefresh: UUID?
    @AppStorage("editor.showExternalEdits") private var showExternalEdits = false
    @AppStorage("editor.focusMode") private var focusMode = false
    @AppStorage("markdown.livePreview") private var livePreview = true
    @AppStorage("markdown.fontSize") private var fontSize = 18.0
    @AppStorage("reader.markdownSerif") private var serif = false
    @Environment(\.workspaceForeground) private var workspaceForeground
    @RemileMotionDisabled private var reduceMotion
    @Environment(\.undoManager) private var undoManager
    init(source: Binding<String>, mode: Mode = .read, fileURL: URL? = nil, session: ReadingSession? = nil) {
        _source = source; _presentation = StateObject(wrappedValue: Presentation(mode: mode)); self.fileURL = fileURL; self.session = session
    }
    final class Presentation: ObservableObject {
        @Published var mode: Mode
        @Published var references = false
        @Published var outline = false
        @Published var expanded = true
        @Published var settings = false
        @Published var printing = false
        @Published var ask = false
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
    private var editorView: some View { MarkdownEditor(source: $source, controller: editor, size: min(32, max(11, fontSize)), serif: serif, documentID: fileURL?.path, completionFile: fileURL, externalRanges: session?.externalEdits ?? [], showExternalEdits: showExternalEdits, writingReview: writing) }
    private var previewView: some View { MarkdownPreview(source: source, scale: zoom.scale, wide: zoom.wide, fileURL: fileURL, serif: serif, model: preview) }
    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) { editorToolbar(compact: false); editorToolbar(compact: true) }
                .frame(maxWidth: .infinity)
                .background { WorkspaceFocusBar(focused: workspaceForeground && documentFocused) }
            ReaderSplit(sizing: .outline, isPresented: presentation.outline, animatesResizing: false, minimum: 180, maximum: 300, minimumContent: 580, label: "outline", revealToken: presentation.paneReset.uuidString, paneSurface: RemileStyle.sidebar,
                        contentSurface: presentation.mode == .read ? RemileStyle.background : lineNumbers ? RemileStyle.editorBar : RemileStyle.surface,
                        pane: {
                outlinePanel.opacity(presentation.outline ? 1 : 0)
                    .animation(reduceMotion ? nil : RemileMotion.panel, value: presentation.outline)
            }, content: { documentContent })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 14) {
                Text(presentation.mode == .read ? "Reading" : "Markdown source")
                Spacer()
                if let error = session?.textSaveError {
                    Text(error).lineLimit(1).foregroundStyle(RemileStyle.warning).remileHelp(error)
                }
                if presentation.printing { ProgressView().controlSize(.small); Text("Preparing print…") }
                Text("\(preview.wordCount) words")
                if presentation.mode != .read { CopilotCompletionButton() }
                ReaderThemeButton()
            }.font(RemileType.caption).foregroundStyle(.secondary).padding(.horizontal, 12).frame(height: 32).background(RemileStyle.editorBar)
        }
        .background(WindowResponderObserver { responder in
            let inEditor = presentation.mode != .read && responder.map { view in
                editor.textView.map { source in
                    view === source || source.enclosingScrollView.map { view.isDescendant(of: $0) } == true
                } == true
            } == true
            let inPreview = presentation.mode != .edit && preview.html != nil
                && responder.map { $0 === preview.web || $0.isDescendant(of: preview.web) } == true
            let focused = inEditor || inPreview
            if documentFocused != focused { documentFocused = focused }
        })
        .focusedSceneValue(\.workspaceActions, workspaceForeground ? WorkspaceActions(ask: { presentation.ask.toggle() }, references: { presentation.references = true }, restorePanes: { presentation.paneReset = UUID() }, find: find, complete: presentation.mode == .read ? nil : { editor.complete() }) : nil)
        .sheet(isPresented: $presentation.references) {
            ReferencePicker(format: .markdown, insert: presentation.mode == .read ? nil : { record, _ in
                guard let view = editor.textView, !view.hasMarkedText(), view.string == source else { throw ReferenceFailure("Open the Markdown editor before inserting a citation.") }
                let text = try ReferenceCitation.text(record, format: .markdown), range = view.selectedRange()
                editor.apply(.init(range: range, text: text, selection: NSRange(location: range.location + (text as NSString).length, length: 0)), name: "Insert citation")
            }, context: fileURL?.path ?? "markdown-draft")
        }
        .sheet(isPresented: $presentation.settings) { VStack(alignment: .trailing, spacing: 0) { MarkdownSettings(); Button("Close") { presentation.settings = false }.buttonStyle(RemileActionStyle()).keyboardShortcut(.cancelAction).padding([.horizontal, .bottom], 20) }.background(RemileStyle.background) }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("remile.exportMarkdownPDF"))) { event in if event.object as? ReadingSession === session { exportPDF() } }
        .font(RemileType.control).tint(DocumentTone.accent(pdf: false))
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
        .alert("Unable to export or print", isPresented: Binding(get: { presentation.error != nil }, set: { if !$0 { presentation.error = nil } })) {
            Button("OK") { presentation.error = nil }
        } message: { Text(presentation.error ?? "") }
    }
    private func find(_ action: NSTextFinder.Action) {
        if presentation.mode == .read { presentation.mode = .edit }
        editor.find(action)
    }
    private var formatMenu: some View {
        Menu {
                    Button("Bold") { editor.wrap("**", "**", name: "Bold") }.keyboardShortcut("b")
                    Button("Italic") { editor.wrap("*", "*", name: "Italic") }.keyboardShortcut("i")
                    Button("Inline code") { editor.wrap("`", "`", name: "Code") }
                    Button("Link") { editor.wrap("[", "](https://)", name: "Link") }.keyboardShortcut("k")
                    Divider()
                    Button("Heading") { editor.prefix("## ", name: "Heading") }
                    Button("Bullet list") { editor.prefix("- ", name: "List") }
                    Button("Task list") { editor.prefix("- [ ] ", name: "Task List") }
                    Button("Quote") { editor.prefix("> ", name: "Quote") }
                    Button("Paste as Markdown") { editor.pasteMarkdown() }.keyboardShortcut("v", modifiers: [.command, .shift])
                    Button("Math block") { editor.wrap("$$\n", "\n$$", name: "Math") }
                    Button("Code block") { editor.wrap("```\n", "\n```", name: "Code Block") }
                } label: { SymbolLabel("Format", systemImage: "textformat").labelStyle(.iconOnly) }.menuStyle(.borderlessButton).tint(RemileStyle.ink).menuIndicator(.hidden).buttonStyle(.plain).disabled(presentation.mode == .read)
    }
    private func editorToolbar(compact: Bool) -> some View {
        HStack(spacing: RemileControl.spacing) {
                Text("Markdown").font(RemileType.heading)
                Button { presentation.outline.toggle() } label: { SymbolIcon(systemName: "list.bullet.indent") }.remileHelp("Show document outline").accessibilityLabel("Document outline")
                if !compact { ReaderZoomControls(zoom: zoom, text: true) }
                Spacer()
                if !compact {
                formatMenu
                Button {
                    find(.showFindInterface)
                } label: { SymbolIcon(systemName: "magnifyingglass") }.remileHelp("Find in document · ⌘F")
                }
                if compact {
                    Menu {
                        ForEach(Mode.allCases) { mode in Button(mode.rawValue) { presentation.mode = mode } }
                    } label: { Text(presentation.mode.rawValue) }.menuStyle(.borderlessButton).tint(RemileStyle.ink).fixedSize().accessibilityLabel("Document mode")
                } else {
                    RemileSegmentedControl(title: "Document mode", selection: $presentation.mode, options: Mode.allCases, label: { $0.rawValue }).frame(width: 210)
                }
                if presentation.mode == .split && !compact {
                    Button { preview.revealSource() } label: { SymbolIcon(systemName: "arrow.left") }.remileHelp("Show preview selection in source")
                    Button { preview.reveal(line: editor.selectedLine) } label: { SymbolIcon(systemName: "arrow.right") }.remileHelp("Show source in preview")
                }
                AIToolGroup {
                AIProviderButton()
                EditorWritingReviewButton(review: writing, editor: editor, reveal: { if presentation.mode == .read { presentation.mode = .edit } })
                }

                WorkspaceAskButton(isPresented: presentation.ask) { presentation.ask.toggle() }.labelStyle(.iconOnly)
                WorkspaceReferenceButton { presentation.references = true }
                if !compact { Button { NotificationCenter.default.post(name: Notification.Name("remile.exportMarkdownPDF"), object: session) } label: { DocumentActionIcon(action: .export) }.accessibilityLabel("Export PDF").remileHelp("Export PDF…") }
                if !compact { Button { showExternalEdits.toggle() } label: { SymbolIcon(systemName: showExternalEdits ? "eye" : "eye.slash") }.remileHelp(RemileHints.edits(showExternalEdits)).accessibilityLabel("Show edits applied through the remile CLI").accessibilityValue(showExternalEdits ? "On" : "Off") }
                Menu {
                    if compact {
                        formatMenu
                        Button("Find in document") {
                            find(.showFindInterface)
                        }.keyboardShortcut("f")
                        Menu("Zoom") { ReaderZoomMenuItems(zoom: zoom, text: true) }
                        Button("Export PDF…") { NotificationCenter.default.post(name: Notification.Name("remile.exportMarkdownPDF"), object: session) }
                    }
                    Toggle("Focus paragraph", isOn: $focusMode)
                    Toggle("Show edits applied through the remile CLI", isOn: $showExternalEdits)
                    if compact && presentation.mode == .split {
                        Button("Show preview selection in source") { preview.revealSource() }
                        Button("Show source in preview") { preview.reveal(line: editor.selectedLine) }
                    }
                    Divider()
                    Button("Settings…") { presentation.settings = true }
                } label: { SymbolIcon(systemName: "ellipsis") }.menuStyle(.borderlessButton).tint(RemileStyle.ink).fixedSize().remileHelp("Focus mode and Markdown settings").accessibilityLabel("Markdown options")
                Button { render() } label: { SymbolIcon(systemName: "arrow.clockwise") }.accessibilityLabel("Refresh preview").remileHelp("Refresh preview").keyboardShortcut(.return, modifiers: [.command])
            }.font(RemileType.control).buttonStyle(RemileToolStyle()).padding(.horizontal, 16).padding(.vertical, 6)
    }
    private var outlinePanel: some View {
        VStack(spacing: 0) {
            DisclosureGroup("Outline", isExpanded: $presentation.expanded) { EmptyView() }.font(RemileType.callout.weight(.semibold)).padding(12)
            if presentation.expanded {
                if preview.sections.isEmpty { Text("No headings in this file").font(RemileType.small).foregroundStyle(.secondary).padding(12) }
                else { ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(preview.sections, id: \.number) { section in
                            Button { editor.reveal(line: section.line); preview.reveal(section: section.number) } label: {
                                Text(section.title).font(RemileType.callout).lineLimit(2).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                            }.buttonStyle(.plain)
                        }
                    }.padding(4)
                } }
            }
            if !presentation.expanded || preview.sections.isEmpty { Spacer(minLength: 0) }
            EditorSidebarFooter(title: "Settings") { presentation.settings = true }.accessibilityLabel("Markdown settings").remileHelp("Markdown settings")
        }.frame(maxHeight: .infinity, alignment: .top).background(RemileStyle.sidebar)
            .animation(reduceMotion ? nil : RemileMotion.disclosure, value: presentation.expanded)
    }
    private var documentContent: some View {
        ReaderSplit(side: .trailing, isPresented: presentation.ask, animatesResizing: false, initial: 330, minimum: 240, maximum: 420, minimumContent: 280, preferPaneWhenNarrow: true, label: "Markdown Ask", revealToken: presentation.paneReset.uuidString, paneSurface: RemileStyle.surface, pane: {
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
                ReaderSplit(sizing: .equal, minimum: 280, maximum: .greatestFiniteMagnitude, minimumContent: 280, preferPaneWhenNarrow: true, label: "Markdown editor", revealToken: presentation.paneReset.uuidString, paneSurface: RemileStyle.surface, contentSurface: RemileStyle.background, pane: { editorView }, content: { previewView })
                    .modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
            }
        }.animation(reduceMotion ? nil : RemileMotion.navigation, value: presentation.mode)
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
