import SwiftUI

final class TeXSidebarState: ObservableObject {
    enum Pane: String, CaseIterable {
        case files = "Files", collections = "Groups", outline = "Outline"
    }

    @Published var pane: Pane = .files
    @Published var filter = ""
}
struct TeXProjectSidebar: View {
    @ObservedObject var project: TeXProject
    @StateObject private var state: TeXSidebarState
    private let showSettings: () -> Void
    @State private var collapsedHeadings: Set<TeXOutlineItem.Row.ID> = []
    @State private var currentHeading: TeXOutlineItem?
    @FocusState private var filterFocused: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.workspaceVisualTheme) private var theme
    private let contentInset: CGFloat = 14

    init(project: TeXProject, state: TeXSidebarState = TeXSidebarState(), showSettings: @escaping () -> Void = {}) {
        self.project = project
        _state = StateObject(wrappedValue: state)
        self.showSettings = showSettings
    }

    var body: some View {
        VStack(spacing: 0) {
            navigator
            WorkspaceRule()
            ZStack {
                files
                    .opacity(state.pane == .outline ? 0 : 1)
                    .allowsHitTesting(state.pane != .outline)
                    .accessibilityHidden(state.pane == .outline)
                if state.pane == .outline { outline }
            }
            EditorSidebarFooter(title: "Settings", action: showSettings)
                .accessibilityLabel("LaTeX settings").remileHelp("LaTeX settings")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(RemileStyle.sidebar)
        .task(id: "\(project.identity)-\(project.root.path)-\(state.pane)-\(scenePhase)") {
            if scenePhase == .active {
                if !project.files.isEmpty { project.refreshProjectChoices() }
                await project.refreshGroups()
            }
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

    private var navigator: some View {
        let indicatorInset = theme == .retro ? WorkspaceTabSelection.borderInset : WorkspaceTabSelection.popUnderlineInset
        return ViewThatFits(in: .horizontal) {
            navigatorTabs().fixedSize(horizontal: true, vertical: false).padding(.trailing, 5)
            navigatorTabs(horizontalPadding: 1).fixedSize(horizontal: true, vertical: false)
            RemileMenuPicker(title: "Project navigator", value: state.pane.rawValue, selection: $state.pane,
                             options: TeXSidebarState.Pane.allCases, label: \.rawValue)
                .padding(.vertical, 4).padding(.trailing, contentInset)
        }
        .padding(.leading, contentInset - indicatorInset)
        .frame(maxWidth: .infinity, alignment: .leading).background(theme.toolbar)
    }

    private func navigatorTabs(horizontalPadding: CGFloat = 7) -> some View {
        WorkspaceTabs(title: "Project navigator", selection: $state.pane,
                      options: TeXSidebarState.Pane.allCases, horizontalPadding: horizontalPadding, label: \.rawValue)
    }

    private var files: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 5) {
                VStack(spacing: 0) {
                    fileFilter.frame(height: RemileControl.toolHit).padding(.vertical, 7)
                    TeXFileTree(project: project, showCollections: state.pane == .collections, filter: state.filter)
                        .overlay(alignment: .topLeading) {
                            if !hasFilterResults {
                                Text("No matching files").font(RemileType.small)
                                    .foregroundStyle(RemileStyle.secondaryInk).padding(12)
                            }
                        }
                }
                addToProject.frame(height: RemileControl.toolHit).padding(.top, 7)
            }
            .padding(.leading, contentInset)
            .padding(.trailing, 9)
            TeXFileTrashTarget(project: project).frame(height: 32)
        }
    }

    private var hasFilterResults: Bool {
        let query = state.filter.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return true }
        return project.treeFiles.contains { $0.localizedStandardContains(query) }
            || project.treeFolders.contains { $0.localizedStandardContains(query) }
            || (state.pane == .collections && project.collections.contains { $0.name.localizedStandardContains(query) })
    }

    private var fileFilter: some View {
        WorkspaceQueryField(hasQuery: !state.filter.isEmpty, isFocused: filterFocused, minimumWidth: 0, clear: {
            state.filter = ""
            filterFocused = true
        }) {
            TextField(state.pane == .collections ? "Filter files and groups" : "Filter files", text: $state.filter)
                .focused($filterFocused)
                .onExitCommand { state.filter = "" }
        }
    }

    private var addToProject: some View {
        RemileCommandMenu(title: "Add to project", iconOnly: true, commands: [
            .init(title: "New file…") { project.newFile() },
            .init(title: "New folder…") { project.newFolder() },
            .init(title: "New collection…") { project.addCollection() },
            .init(title: "Import files…", startsGroup: true) { project.chooseFiles() },
            .init(title: "Open main document", enabled: !project.main.isEmpty && project.selected != project.main) {
                project.visit(file: project.main)
            }
        ]) { SymbolIcon(systemName: "plus") }
            .remileHelp("New file, folder or collection")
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
                        ForEach(TeXOutlineItem.rows(project.outline, collapsed: collapsedHeadings, current: currentHeading)) { row in
                            outlineRow(row)
                        }
                    }.padding(.horizontal, 9)
                }.scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RemileStyle.sidebar)
        .onAppear(perform: updateCurrentHeading)
        .onChange(of: project.selected) { updateCurrentHeading() }
        .onChange(of: project.outline) { updateCurrentHeading() }
        .onReceive(project.sourceEditor.selectionChanges.receive(on: RunLoop.main)) { _ in updateCurrentHeading() }
    }

    private func updateCurrentHeading() {
        let file = project.selected
        guard let line = project.sourceEditor.caretLine(in: file) else {
            if let currentHeading, currentHeading.file != file { self.currentHeading = nil }
            return
        }
        let heading = TeXOutlineItem.current(in: project.outline, file: file, line: line)
        if heading != currentHeading { currentHeading = heading }
    }

    private func outlineRow(_ row: TeXOutlineItem.Row) -> some View {
        let item = row.heading
        let collapsed = collapsedHeadings.contains(row.id)
        let indent: CGFloat = 18
        return HStack(spacing: 0) {
            Color.clear.frame(width: CGFloat(row.depth) * indent).accessibilityHidden(true)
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
            .accessibilityAddTraits(row.isCurrent ? .isSelected : [])
            .remileHelp(item.file + ":" + String(item.line + 1))
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(row.isCurrent ? RemileStyle.accent.opacity(contrast == .increased ? 0.24 : 0.14) : Color.clear,
                    in: RoundedRectangle(cornerRadius: theme.controlRadius))
    }
}
