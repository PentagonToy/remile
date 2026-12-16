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
    @State private var collapsedHeadings: Set<TeXOutlineItem.Row.ID> = []
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale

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
            ZStack {
                files
                    .opacity(state.pane == .outline ? 0 : 1)
                    .allowsHitTesting(state.pane != .outline)
                    .accessibilityHidden(state.pane == .outline)
                if state.pane == .outline { outline }
            }
            EditorSidebarFooter(title: "Settings") { state.settings.toggle() }
                .accessibilityLabel("LaTeX settings").remileHelp("LaTeX settings")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(RemileStyle.sidebar)
        .sheet(isPresented: $state.settings) {
            TeXProjectSettings(project: project).frame(width: 560, height: 560)
        }
        .onChange(of: project.identity) { collapsedHeadings.removeAll() }
        .onChange(of: project.newItemDraft?.id, initial: true) {
            guard let draft = project.newItemDraft else { return }
            switch draft.kind {
            case .collection, .renameCollection, .file(_, .some):
                state.pane = .collections
            default:
                if state.pane == .outline { state.pane = .files }
            }
        }
    }

    private var files: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 5) {
                VStack(spacing: 0) {
                    fileFilter.frame(height: RemileControl.toolHit).padding(.vertical, 7)
                    TeXFileTree(project: project, showCollections: state.pane == .collections, filter: filter)
                        .overlay(alignment: .topLeading) {
                            if !hasFilterResults {
                                Text("No matching files").font(RemileType.small)
                                    .foregroundStyle(RemileStyle.secondaryInk).padding(12)
                            }
                        }
                }
                addToProject.frame(height: RemileControl.toolHit).padding(.top, 7)
            }
            .padding(.leading, 14)
            .padding(.trailing, 9)
            TeXFileTrashTarget(project: project).frame(height: 32)
        }
    }

    private var hasFilterResults: Bool {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return true }
        return project.treeFiles.contains { $0.localizedStandardContains(query) }
            || project.treeFolders.contains { $0.localizedStandardContains(query) }
            || (state.pane == .collections && project.collections.contains { $0.name.localizedStandardContains(query) })
    }

    private var fileFilter: some View {
        HStack(spacing: 4) {
            SymbolIcon(systemName: "magnifyingglass").foregroundStyle(RemileStyle.secondaryInk).accessibilityHidden(true)
            TextField("Filter files", text: $filter).textFieldStyle(.plain)
                .onExitCommand { filter = "" }
            if !filter.isEmpty {
                Button { filter = "" } label: { SymbolIcon(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("Clear file filter")
            }
        }
        .padding(.horizontal, 5).frame(maxWidth: .infinity).frame(height: RemileControl.height)
        .background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: RemileRadius.control))
    }

    private var addToProject: some View {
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

    private var outline: some View {
        let showsProject = project.selected == project.main
        return VStack(alignment: .leading, spacing: 0) {
            Text(showsProject ? "Project outline" : (project.selected as NSString).lastPathComponent)
                .font(RemileType.small.weight(.medium)).foregroundStyle(RemileStyle.secondaryInk)
                .lineLimit(1).padding(.horizontal, 12).padding(.vertical, 7)
                .accessibilityAddTraits(.isHeader)
            if project.outline.isEmpty {
                Text(showsProject ? "No project headings" : "No headings in this file")
                    .font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk).padding(12)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(TeXOutlineItem.rows(project.outline, collapsed: collapsedHeadings)) { row in
                            outlineRow(row)
                        }
                    }.padding(.horizontal, 9)
                }.scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RemileStyle.sidebar)
    }

    private func outlineRow(_ row: TeXOutlineItem.Row) -> some View {
        let item = row.heading
        let collapsed = collapsedHeadings.contains(row.id)
        let indent: CGFloat = 18
        return HStack(spacing: 0) {
            ForEach(0..<row.depth, id: \.self) { _ in
                Rectangle().fill(RemileStyle.secondaryInk.opacity(contrast == .increased ? 0.8 : 0.45))
                    .frame(width: 1 / max(1, displayScale)).frame(width: indent).accessibilityHidden(true)
            }
            if row.hasChildren {
                Button {
                    if !collapsedHeadings.insert(row.id).inserted { collapsedHeadings.remove(row.id) }
                } label: {
                    SymbolIcon(systemName: collapsed ? "chevron.right" : "chevron.down",
                               slot: indent, pointSize: RemileSymbol.detailSize)
                        .foregroundStyle(RemileStyle.secondaryInk)
                        .frame(minHeight: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(collapsed ? "Expand " + item.title : "Collapse " + item.title)
            } else {
                Color.clear.frame(width: indent).accessibilityHidden(true)
            }
            Button { project.visit(file: item.file, line: item.line) } label: {
                Text(item.title).font(RemileType.caption.weight(row.depth == 0 ? .semibold : .regular))
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 3).padding(.vertical, 6).contentShape(Rectangle())
            }
            .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
            .remileHelp(item.file + ":" + String(item.line + 1))
        }
        .fixedSize(horizontal: false, vertical: true)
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
            TeXSettings(project: project)
        }.font(RemileType.control).buttonStyle(RemileActionStyle()).background(RemileStyle.background).defaultFocus($closeFocused, true)
    }
}
