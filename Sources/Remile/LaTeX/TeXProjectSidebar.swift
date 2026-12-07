import SwiftUI

final class TeXSidebarState: ObservableObject {
    enum Pane: String, CaseIterable {
        case files = "Files", collections = "Groups", outline = "Outline"
    }

    @Published var pane: Pane = .files
    @Published var settings = false
}

struct TeXProjectSidebar: View {
    @ObservedObject var project: TeXProject
    @StateObject private var state: TeXSidebarState
    @State private var filter = ""

    init(project: TeXProject, state: TeXSidebarState = TeXSidebarState()) {
        self.project = project
        _state = StateObject(wrappedValue: state)
    }

    var body: some View {
        VStack(spacing: 0) {
            RemileSegmentedControl(title: "Project navigator", selection: $state.pane,
                                   options: TeXSidebarState.Pane.allCases, label: \.rawValue, hint: {
                    switch $0 {
                    case .files: "Browse the project’s folders"
                    case .collections: "Organise files in collections"
                    case .outline: "Jump to a heading"
                    }
                })
                .padding(9)
            Divider()
            ZStack {
                files
                    .opacity(state.pane == .outline ? 0 : 1)
                    .allowsHitTesting(state.pane != .outline)
                    .accessibilityHidden(state.pane == .outline)
                if state.pane == .outline { outline }
            }
            Divider()
            EditorSidebarFooter(title: "Settings") { state.settings.toggle() }
                .accessibilityLabel("LaTeX settings").remileHelp("LaTeX settings")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(RemileStyle.sidebar)
        .sheet(isPresented: $state.settings) {
            TeXProjectSettings(project: project).frame(width: 560, height: 560)
        }
        .onChange(of: project.newItemDraft?.id, initial: true) {
            guard let draft = project.newItemDraft else { return }
            switch draft.kind {
            case .collection, .renameCollection:
                state.pane = .collections
            default:
                if state.pane == .outline { state.pane = .files }
            }
        }
    }

    private var files: some View {
        VStack(spacing: 0) {
            filesHeader
            if let draft = project.newItemDraft, !draft.isRename {
                TeXSidebarCreation(project: project, draft: draft).id(draft.id)
            }
            TeXFileTree(project: project, showCollections: state.pane == .collections, filter: filter)
                .overlay(alignment: .topLeading) {
                    if !hasFilterResults {
                        Text("No matching files").font(RemileType.small)
                            .foregroundStyle(RemileStyle.secondaryInk).padding(12)
                    }
                }
            if state.pane != .collections { TeXFileTrashTarget(project: project).frame(height: 32) }
        }
    }

    private var hasFilterResults: Bool {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return true }
        return project.treeFiles.contains { $0.localizedStandardContains(query) }
            || project.treeFolders.contains { $0.localizedStandardContains(query) }
            || (state.pane == .collections && project.collections.contains { $0.name.localizedStandardContains(query) })
    }

    private var filesHeader: some View {
        HStack(spacing: 5) {
            HStack(spacing: 4) {
                SymbolIcon(systemName: "magnifyingglass").foregroundStyle(RemileStyle.secondaryInk).accessibilityHidden(true)
                TextField("Filter files", text: $filter).textFieldStyle(.plain)
                    .onExitCommand { filter = "" }
                if !filter.isEmpty {
                    Button { filter = "" } label: { SymbolIcon(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear file filter")
                }
            }
            .padding(.horizontal, 5).frame(height: RemileControl.height)
            .background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: RemileRadius.control))
            Menu {
                Button("New file…") { project.newFile() }
                Button("New folder…") { project.newFolder() }
                Button("New collection…") { project.addCollection() }
                Divider()
                Button("Import files…") { project.chooseFiles() }
                Button("Open main document") { project.visit(file: project.main) }
                    .disabled(project.main.isEmpty || project.selected == project.main)
            } label: { SymbolIcon(systemName: "plus").frame(width: RemileControl.toolHit, height: RemileControl.toolHit) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(RemileStyle.ink).fixedSize()
                .accessibilityLabel("Add to project").remileHelp("New file, folder or collection")
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
    }

    private var outline: some View {
        Group {
            if project.outline.isEmpty {
                Text("No project headings").font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(12)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(project.outline) { item in
                            Button { project.visit(file: item.file, line: item.line) } label: {
                                Text(item.title).font(RemileType.caption).lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.leading, CGFloat(item.level) * 12)
                                    .padding(.vertical, 7).contentShape(Rectangle())
                            }
                            .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
                            .remileHelp(item.file + ":" + String(item.line + 1))
                        }
                    }.padding(9)
                }.scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RemileStyle.sidebar)
    }
}

private struct TeXProjectSettings: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var closeFocused: Bool
    @ObservedObject var project: TeXProject
    var body: some View {
        VStack(spacing: 0) {
            HStack { Text("LaTeX settings").font(RemileType.heading); Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).focused($closeFocused) }.padding(20)
            HStack {
                Text("Main document")
                Picker("Main document", selection: $project.main) { ForEach(project.files.filter { $0.hasSuffix(".tex") }, id: \.self) { Text($0).tag($0) } }.labelsHidden()
            }.padding(.horizontal, 16).padding(.bottom, 12)
            Divider()
            TeXSettings(project: project)
        }.font(RemileType.control).buttonStyle(RemileActionStyle()).background(RemileStyle.background).defaultFocus($closeFocused, true)
    }
}

private struct TeXSidebarCreation: View {
    @ObservedObject var project: TeXProject
    let draft: TeXProject.NewItemDraft
    @StateObject private var state = EntryState()
    private final class EntryState: ObservableObject { @Published var name = ""; var finished = false }
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                SymbolIcon(systemName: draft.symbol).foregroundStyle(RemileStyle.accent).frame(width: 17)
                TextField(draft.placeholder, text: $state.name).textFieldStyle(.plain).focused($focused)
                    .accessibilityLabel(draft.placeholder).onSubmit { commit() }.onExitCommand { cancel() }
            }.padding(5).background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: 5))
            if let error = project.newItemError { Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning).fixedSize(horizontal: false, vertical: true) }
        }.background(InlineEditBoundary(cancel: { cancel() }) { cancel() }).padding(.horizontal, 12).padding(.vertical, 6)
            .onAppear { state.name = draft.initialName; state.finished = false; focused = true }
            .onDisappear { cancel() }
            .remileHelp("Return confirms. Click elsewhere or press Esc to cancel.")
    }
    private func cancel() { state.finished = true; if project.newItemDraft?.id == draft.id { project.cancelNewItem() } }
    private func commit() {
        guard !state.finished, project.newItemDraft?.id == draft.id else { return }
        guard !InlineNamePolicy.isEmpty(state.name) else { cancel(); return }
        state.finished = true
        if !project.finishNewItem(state.name) { state.finished = false; focused = true }
    }
}
