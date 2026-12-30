import SwiftUI
import UniformTypeIdentifiers

/// Browse the account catalogue alongside downloaded projects.
struct OverleafLibraryWorkspace: View {
    @ObservedObject var library: OverleafLibrary
    let open: (URL) -> Void
    let prepareRemoval: (URL) -> Bool
    let isOpen: (URL) -> Bool
    let didRemove: (URL) -> Void
    var showsWorkspaceBack = true
    @Environment(\.workspaceVisualTheme) private var theme
    @StateObject private var state = Presentation()
    @State private var compactTagsPresented = false
    @FocusState private var queryFocused: Bool
    @FocusState private var promptNameFocused: Bool
    @State private var tagDropTarget: String?
    @State private var draggedProject: ProjectDrag?
    @FocusState private var projectFocus: String?
    private static let destinationFocus = "project-destination"
    private static let projectBrowserInset: CGFloat = 20
    private static let clipboardType = UTType(exportedAs: "local.remile.overleaf-clipboard", conformingTo: .data)
    private static let projectDragType = UTType(exportedAs: "local.remile.overleaf-project-drag", conformingTo: .data)
    private final class Presentation: ObservableObject {
        @Published var query = ""
        var catalogueVisible = false
        @Published var selectedTag = "all"
        @Published var accountTags: [UUID: [OverleafWebClient.Tag]] = [:]
        @Published var managingAccounts = false
        @Published var tokenProject: Card?
        @Published var managingSpace = false
        var initialSpaceSelection: UUID?
        @Published var selection = ProjectSelection()
        @Published var downloading: String?
        @Published var refresh = 0
        @Published var loading = false
        @Published var connection: OverleafLibrary.Account?
        @Published var failedAccount: UUID?
        @Published var connectedAccount: UUID?
        @Published var catalogueIssue: String?
        @Published var prompt: CataloguePrompt?
        @Published var editingTags: Card?
        @Published var tagPalette: TagPalette?
        @Published var nameDraft = ""
        @Published var savingTagName = false
        @Published var clipboard: ProjectClipboard?
        @Published var projectOperation: String?
        @Published var spaceNotice: String?
        @Published var lastTrashed: [Card] = []
    }
    @ObservedObject private var network = NetworkAccessState.shared
    @RemileMotionDisabled private var reduceMotion
    @AppStorage(OverleafLiveSyncPreference.key) private var experimentalLiveSync = false
    @AppStorage("overleaf.library.lastAccount") private var lastAccount = ""
    @AppStorage("overleaf.library.sort") private var sort = "Manual"
    @AppStorage("overleaf.library.list") private var listLayout = true

    private enum CataloguePrompt {
        case renameProject(Card)
        case renameTag(TagFolder)
        case duplicate(Card)
        case trash([Card])
    }

    private struct Card: Identifiable {
        let profile: UUID
        let projectID: String
        let name: String
        let account: String
        let tags: [OverleafWebClient.Tag]?
        let local: OverleafConnection?
        var id: String { profile.uuidString + "/" + projectID }
    }

    struct ProjectSelection {
        private(set) var ids: Set<String> = []
        private(set) var anchor: String?

        mutating func select(_ id: String, among visible: [String], extending: Bool = false, range: Bool = false) {
            if range, let anchor, let start = visible.firstIndex(of: anchor), let end = visible.firstIndex(of: id) {
                let span = visible[min(start, end)...max(start, end)]
                if extending { ids.formUnion(span) }
                else { ids = Set(span) }
            } else {
                if extending {
                    if !ids.insert(id).inserted { ids.remove(id) }
                } else { ids = [id] }
                anchor = ids.contains(id) ? id : visible.first(where: ids.contains)
            }
        }

        mutating func keepVisible(_ visible: [String]) {
            ids.formIntersection(visible)
            if let anchor, !ids.contains(anchor) { self.anchor = visible.first(where: ids.contains) }
        }

        mutating func selectAll(_ visible: [String]) {
            ids = Set(visible)
            anchor = visible.first
        }

        func dragIDs(startingAt id: String, among visible: [String]) -> [String] {
            ids.contains(id) ? visible.filter(ids.contains) : [id]
        }
    }

    struct ProjectDrag: Codable {
        let profile: UUID
        let projectIDs: [String]
        let sourceTag: String?

        func eligibleIDs(into destination: String, on account: UUID, projectTags: [String: Set<String>]) -> [String] {
            guard profile == account, sourceTag != destination else { return [] }
            var seen = Set<String>()
            return projectIDs.filter { id in
                guard let tags = projectTags[id], seen.insert(id).inserted else { return false }
                if let sourceTag { return tags.contains(sourceTag) }
                return !tags.contains(destination)
            }
        }
    }

    private struct ProjectClipboard {
        let data = Data(UUID().uuidString.utf8)
        let profile: UUID
        let projectID: String
        let source: String?
        let cut: Bool
    }

    private struct TagPalette: Identifiable {
        let id = UUID()
        let profile: UUID
        var tag: OverleafWebClient.Tag?
    }

    private struct TagFolder: Identifiable {
        let tag: OverleafWebClient.Tag
        var count: Int
        let profile: UUID
        var id: String { tag.id }
    }

    static func preferredAccount(_ stored: String, in accounts: [OverleafLibrary.Account]) -> OverleafLibrary.Account? {
        let storedID = UUID(uuidString: stored)
        return accounts.first { $0.id == storedID } ?? accounts.first
    }

    private var account: OverleafLibrary.Account? { Self.preferredAccount(lastAccount, in: library.accounts) }

    private func accountProjects(_ account: OverleafLibrary.Account?) -> [Card] {
        guard let account else { return [] }
        let catalogue = library.projectsForLibrary(account.id)
        let trashed = Set(catalogue.lazy.filter { $0.trashed == true }.map(\.id))
        var cards = library.projects.compactMap { project -> Card? in
            guard project.profileID == account.id, !trashed.contains(project.projectID) else { return nil }
            return Card(profile: project.profileID, projectID: project.projectID, name: project.name,
                        account: project.account, tags: library.tags[project.id], local: project)
        }
        var seen = Set(cards.map(\.projectID))
        for item in catalogue where item.trashed != true && seen.insert(item.id).inserted {
            cards.append(Card(profile: account.id, projectID: item.id, name: item.localName ?? item.name, account: account.name,
                              tags: item.tagsLoaded || !item.tags.isEmpty ? item.tags : nil, local: nil))
        }
        return cards
    }

    private func untagged(_ card: Card) -> Bool { card.tags?.isEmpty == true }

    private func tags(for projects: [Card], account: OverleafLibrary.Account?) -> [TagFolder] {
        guard let account else { return [] }
        var entries: [String: TagFolder] = [:]
        for card in projects {
            var seen = Set<String>()
            for tag in card.tags ?? [] where seen.insert(tag.id).inserted {
                entries[tag.id, default: TagFolder(tag: tag, count: 0, profile: account.id)].count += 1
            }
        }
        for tag in state.accountTags[account.id] ?? [] where entries[tag.id] == nil {
            entries[tag.id] = TagFolder(tag: tag, count: 0, profile: account.id)
        }
        return entries.values.sorted {
            let order = $0.tag.name.localizedStandardCompare($1.tag.name)
            return order == .orderedSame ? $0.tag.id < $1.tag.id : order == .orderedAscending
        }
    }

    private func visibleProjects(in projects: [Card]) -> [Card] {
        let selectedTag = state.selectedTag
        let query = state.query
        let result = projects.filter { card in
            switch selectedTag {
            case "all", "folders": break
            case "untagged": guard untagged(card) else { return false }
            case "unknown": guard card.tags == nil else { return false }
            default: guard card.tags?.contains(where: { $0.id == selectedTag }) == true else { return false }
            }
            return query.isEmpty || card.name.localizedCaseInsensitiveContains(query)
                || card.account.localizedCaseInsensitiveContains(query)
                || card.tags?.contains(where: { $0.name.localizedCaseInsensitiveContains(query) }) == true
        }
        if sort != "Manual" { return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
        return result
    }
    private var canConnect: Bool { library.hasNetwork && !library.offlineMode && !network.offline }

    private func canEditMetadata(_ profile: UUID) -> Bool {
        canConnect && !library.offlineMode && account?.id == profile
            && state.connectedAccount == profile && !library.busy
    }

    private func editMetadata<T>(_ profile: UUID, send: () async throws -> T) async throws -> T {
        try NetworkAccess.requireOnline()
        guard !library.offlineMode else { throw NetworkAccessGate.Offline() }
        guard canEditMetadata(profile) else { throw OverleafWebClient.Failure.signIn }
        do { return try await send() }
        catch {
            if (error as? OverleafWebClient.Failure)?.needsConnection == true
                || (error as? OverleafProjectRename.Failure) == .signIn {
                if state.connectedAccount == profile { state.connectedAccount = nil }
                if account?.id == profile { state.failedAccount = profile }
            }
            throw error
        }
    }
    private struct CatalogueRequest: Equatable {
        let accountID: UUID?
        let online: Bool
        let refresh: Int
        let projectNameRevision: Int
    }
    private var catalogueRequest: CatalogueRequest {
        .init(accountID: account?.id, online: canConnect, refresh: state.refresh, projectNameRevision: library.projectNameRevision)
    }

    private func refreshCatalogue(_ request: CatalogueRequest) async {
        guard !Task.isCancelled, request == catalogueRequest else { return }
        state.loading = request.online && request.accountID != nil
        state.catalogueIssue = nil
        state.failedAccount = nil
        if !request.online || state.connectedAccount != request.accountID { state.connectedAccount = nil }
        guard state.loading, let accountID = request.accountID else { return }
        defer { if request == catalogueRequest, !Task.isCancelled { state.loading = false } }
        do {
            var labels: [OverleafWebClient.Tag]?
            let listed = try await OverleafWebClient.projects(accountID, onTags: { labels = $0 })
            guard !Task.isCancelled, request == catalogueRequest else { return }
            state.connectedAccount = accountID
            try library.rememberCatalogue(listed, profile: accountID)
            await library.syncSharedCatalogue()
            if let labels, state.accountTags[accountID] != labels { state.accountTags[accountID] = labels }
        } catch {
            guard !Task.isCancelled, request == catalogueRequest else { return }
            if (error as? OverleafWebClient.Failure)?.needsConnection == true {
                state.connectedAccount = nil
                state.failedAccount = accountID
            } else { state.catalogueIssue = error.localizedDescription }
        }
    }

    var body: some View {
        let account = account
        let projects = accountProjects(account)
        let tags = tags(for: projects, account: account)
        let untaggedCount = projects.lazy.filter(untagged).count
        let browsingTags = state.selectedTag == "folders" && !tags.isEmpty
        let showFolders = browsingTags && state.query.isEmpty
        let visible = showFolders ? [] : visibleProjects(in: projects)
        let request = catalogueRequest
        let folder = tags.first { $0.id == state.selectedTag }
        let title = folder?.tag.name ?? (state.selectedTag == "untagged" ? "Untagged" : nil)
        let filterTitle = title ?? tagOverviewTitle(showingTags: browsingTags)
        let projectBrowser = projectList(visible, folders: tags, destination: folder, untaggedCount: untaggedCount,
                                         hasProjects: !projects.isEmpty, showFolders: showFolders, account: account)
        let navigation = tagList(tags, projects: projects, untaggedCount: untaggedCount, account: account)
        return GeometryReader { geometry in
            let compact = geometry.size.width < 680
            VStack(spacing: 0) {
                header(folderTitle: title, showingTags: browsingTags, compact: compact)
                    .padding(.horizontal, 16).padding(.vertical, 6).background(RemileStyle.editorBar)
                WorkspaceRule(subdued: theme == .retro)
                if compact {
                    compactTagSelector(filterTitle, account: account, navigation: navigation)
                    projectBrowser
                } else {
                    ReaderSplit(sizing: .sidebar, minimum: ReaderSidebar.minimum, maximum: ReaderSidebar.maximum,
                                minimumContent: 320, label: "Overleaf tags", paneSurface: RemileStyle.sidebar,
                                overlaysBoundary: true,
                                pane: { navigation }, content: { projectBrowser })
                }
            }
            .onChange(of: compact) { _, _ in compactTagsPresented = false }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).font(RemileType.control).background(RemileStyle.background)
            .remileSheet(isPresented: $state.managingAccounts) {
                OverleafAccountManager(library: library, selected: account?.id, prepareRemoval: prepareRemoval) {
                    state.managingAccounts = false
                }
            }
            .remileSheet(item: $state.tokenProject) { item in
                OverleafProjectTokenPrompt(account: item.account) { token in
                    state.tokenProject = nil
                    openFromCloud(item, token: token)
                }
            }
            .onChange(of: account?.id, initial: true) { previous, id in
                let savedID = id?.uuidString ?? ""
                if lastAccount != savedID { lastAccount = savedID }
                if previous == id, let position = library.browserPosition, position.profile == id {
                    state.selectedTag = position.tag
                    state.query = position.query
                    if let id = position.selection { state.selection.select(id, among: [id]) }
                } else {
                    selectFolder("all")
                }
            }
            .onChange(of: visible.map(\.id)) { _, ids in state.selection.keepVisible(ids) }
            .onChange(of: tags.map { $0.tag.id }) { _, ids in
                if !["folders", "all", "untagged", "unknown"].contains(state.selectedTag), !ids.contains(state.selectedTag) {
                    state.selectedTag = "all"
                }
            }
            .onAppear {
                state.catalogueVisible = true
                library.watchReachability()
            }
            .task { await library.syncSharedCatalogue() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await library.syncSharedCatalogue() }
            }
            .onDisappear {
                state.catalogueVisible = false
                rememberPosition()
            }
            .task(id: request) { await refreshCatalogue(request) }
            .remileSheet(item: $state.connection) { account in
                OverleafSignIn(profile: account.id, catalogue: true, onConnected: { state.refresh += 1 }) { state.connection = nil }
            }
            .remileModal(presented: state.managingSpace) { _ in
                OverleafLocalCopies(library: library, initialSelection: state.initialSpaceSelection,
                                    isOpen: isOpen, didRemove: didRemove, close: { state.managingSpace = false })
                    .remileDialogSize(.management, height: 400)
            }
            .remileModal(presented: state.prompt != nil) { size in cataloguePrompt(width: size.width) }
            .remileSheet(item: $state.tagPalette) { target in
                TagPaletteSheet(target: target) { name, color in
                    try await editMetadata(target.profile) {
                        if let tag = target.tag {
                            try await OverleafReviewWrite.recolorTag(tag.id, profile: target.profile, color: color)
                        } else {
                            try await OverleafReviewWrite.createTag(profile: target.profile, name: name, color: color)
                            if self.account?.id == target.profile { selectFolder("folders") }
                        }
                    }
                    if self.account?.id == target.profile { state.refresh += 1 }
                }
            }
            .remileSheet(item: $state.editingTags) { item in
                ProjectTagsSheet(item: item) { tagID, included in
                    try await editMetadata(item.profile) {
                        try await OverleafReviewWrite.updateTag(tagID, profile: item.profile,
                            change: .membership(projectID: item.projectID, included: included))
                    }
                    state.refresh += 1
                }
            }
    }
    private func manageSpace(_ project: OverleafConnection? = nil) {
        state.spaceNotice = nil
        guard let project else {
            state.initialSpaceSelection = nil
            state.managingSpace = true
            return
        }
        guard !library.busy, state.projectOperation == nil else { return }
        state.projectOperation = "Freeing up space"
        library.error = nil
        Task {
            defer { state.projectOperation = nil }
            let failures = await library.freeSpace([project], isOpen: isOpen, didRemove: didRemove) { _ in }
            guard let failure = failures[project.id] else {
                state.spaceNotice = "\(project.name) is online-only. Its local copy is in Trash."
                return
            }
            if failure == OverleafLibrary.unverifiedCopyMessage {
                state.initialSpaceSelection = project.id
                state.managingSpace = true
            } else {
                library.error = failure
            }
        }
    }

    private func header(folderTitle: String?, showingTags: Bool, compact: Bool) -> some View {
        let heading = compact ? "Overleaf library" : folderTitle ?? tagOverviewTitle(showingTags: showingTags)
        return HStack(spacing: RemileControl.spacing) {
            if showsWorkspaceBack || folderTitle != nil {
                WorkspaceBackButton(title: folderTitle == nil ? "Return to workspace" : "Back to tags") {
                    if folderTitle == nil { library.browsing = false }
                    else { selectFolder("folders") }
                }
            }
            Text(heading).font(theme.panelHeadingFont)
                .lineLimit(1).accessibilityAddTraits(.isHeader)
                .remileHelp(heading)
            Spacer(minLength: 8)
            if let label = state.projectOperation {
                RemileProgress().controlSize(.small).accessibilityLabel(label).remileHelp(label)
            } else {
                Color.clear.frame(width: RemileControl.iconSlot, height: RemileControl.iconSlot)
                    .overlay {
                        if state.loading || library.syncingSharedCatalogue {
                            DeferredProgress {
                                RemileProgress().controlSize(.small).accessibilityLabel("Refreshing Overleaf projects")
                            }
                        }
                    }
            }
            if compact {
                Button { state.refresh += 1 } label: { SymbolIcon(systemName: "arrow.clockwise") }
                    .disabled(!canConnect || state.loading || state.projectOperation != nil || library.accounts.isEmpty)
                    .accessibilityLabel("Refresh Overleaf projects").remileHelp("Refresh projects")
                Button { manageSpace() } label: { SymbolIcon(systemName: "externaldrive.badge.minus") }
                    .disabled(library.busy || library.projects.isEmpty)
                    .accessibilityLabel("Free Up Space").remileHelp("Free Up Space…")
                Button { library.openLibrary(add: true) } label: { SymbolIcon(systemName: "plus") }
                    .disabled(library.busy)
                    .accessibilityLabel("Add Overleaf projects").remileHelp("Add Overleaf projects")
            } else {
                Button("Refresh") { state.refresh += 1 }
                    .disabled(!canConnect || state.loading || state.projectOperation != nil || library.accounts.isEmpty)
                    .buttonStyle(RemileActionStyle())
                Button("Manage storage…") { manageSpace() }
                    .disabled(library.busy || library.projects.isEmpty)
                    .buttonStyle(RemileActionStyle())
                Button("Add project…") { library.openLibrary(add: true) }
                    .disabled(library.busy)
                    .buttonStyle(RemileActionStyle(emphasis: .primary))
            }
        }.buttonStyle(RemileToolStyle())
    }

    private func tagOverviewTitle(showingTags: Bool) -> String {
        if showingTags { return "Tags" }
        return state.selectedTag == "unknown" ? "Tags unavailable" : "All projects"
    }

    private func compactTagSelector<Navigation: View>(_ title: String, account: OverleafLibrary.Account?, navigation: Navigation) -> some View {
        HStack(spacing: RemileControl.spacing) {
            Button { compactTagsPresented.toggle() } label: {
                HStack(spacing: RemileControl.spacing) {
                    Text(title).lineLimit(2)
                    SymbolIcon(systemName: "chevron.down")
                }
            }
            .buttonStyle(RemileActionStyle()).layoutPriority(1)
            .accessibilityLabel("Overleaf project filter").accessibilityValue(title)
            .remilePopover(isPresented: $compactTagsPresented, dismissOnTriggerClick: true) {
                navigation.frame(width: 336, height: 330)
            }
            Spacer(minLength: RemileControl.spacing)
            if let account {
                Text(account.name).font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk).lineLimit(1)
                    .remileHelp(account.name)
            }
        }
        .scrollContentGutter().padding(.horizontal, Self.projectBrowserInset).padding(.top, 10)
    }

    private func tagList(_ tags: [TagFolder], projects: [Card], untaggedCount: Int, account: OverleafLibrary.Account?) -> some View {
        let memberships = draggedProject.map { projectTags(for: $0, in: projects) } ?? [:]
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                RemileCommandMenu(title: "Overleaf account", commands: library.accounts.map { entry in
                    .init(title: entry.name, checked: entry.id == account?.id) { lastAccount = entry.id.uuidString }
                } + [
                    .init(title: "Manage accounts…", startsGroup: !library.accounts.isEmpty) { state.managingAccounts = true }
                ]) { Text(account?.name ?? "Accounts").lineLimit(1).truncationMode(.middle) }
                    .padding(.horizontal, 10).padding(.bottom, 10)
                    .accessibilityValue(account?.name ?? "")
                tagButton("All projects", id: "all", count: projects.count, selected: tags.isEmpty && state.selectedTag == "folders")
                if !tags.isEmpty || account != nil {
                    HStack(spacing: 0) {
                        if !tags.isEmpty {
                            tagButton("Tags", id: "folders", count: tags.count)
                        } else {
                            Text("Tags").padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let account {
                            Button { state.tagPalette = TagPalette(profile: account.id) } label: {
                                SymbolIcon(systemName: "plus")
                            }
                            .buttonStyle(RemileToolStyle())
                            .disabled(!canEditMetadata(account.id))
                            .accessibilityLabel("New tag")
                            .remileHelp("New tag…")
                        }
                    }.padding(.top, 10)
                    ForEach(tags) { folder in
                        sidebarTag(folder, memberships: memberships)
                    }
                    if !tags.isEmpty && (untaggedCount > 0 || state.selectedTag == "untagged") {
                        tagButton("Untagged", id: "untagged", count: untaggedCount)
                    }
                }
                let unknown = projects.lazy.filter { $0.tags == nil }.count
                if unknown > 0 { tagButton("Tags unavailable", id: "unknown", count: unknown) }
            }.padding(12).scrollContentGutter()
        }
        .frame(maxHeight: .infinity)
        .background(RemileStyle.sidebar)
        .contentShape(Rectangle())
        .contextMenu { newTagAction(account) }
    }
    private func sidebarTag(_ folder: TagFolder, memberships: [String: Set<String>]) -> some View {
        let targeted = tagDropTarget == folder.id
        let eligible = draggedProject.map { $0.eligibleIDs(into: folder.id, on: folder.profile, projectTags: memberships) } ?? []
        let dropAction = draggedProject?.sourceTag == nil ? "Add" : "Move"
        return tagButton(folder.tag.name, id: folder.id, count: folder.count,
                         color: OverleafTagMark.tint(folder.tag.color),
                         dropAction: targeted && !eligible.isEmpty ? dropAction : nil, dropCount: eligible.count)
            .onDrop(of: [Self.projectDragType], isTargeted: Binding(get: { targeted }, set: { targeted in
                if targeted {
                    tagDropTarget = folder.id
                } else if tagDropTarget == folder.id {
                    tagDropTarget = nil
                }
            })) { providers in
                guard !eligible.isEmpty else { return false }
                return receiveProjectDrag(providers) { drag in
                    let eligible = drag.eligibleIDs(into: folder.id, on: folder.profile, projectTags: projectTags(for: drag, in: accountProjects(account)))
                    guard !eligible.isEmpty else { return }
                    transferProjects(eligible, into: folder, removing: drag.sourceTag)
                }
            }
            .contextMenu { tagActions(folder) }
    }

    private func projectTags(for drag: ProjectDrag, in projects: [Card]) -> [String: Set<String>] {
        guard canEditMetadata(drag.profile), state.projectOperation == nil else { return [:] }
        let selected = Set(drag.projectIDs)
        return projects.reduce(into: [:]) { tags, card in
            if card.profile == drag.profile, selected.contains(card.projectID), let labels = card.tags {
                tags[card.projectID] = Set(labels.map(\.id))
            }
        }
    }

    private func receiveProjectDrag(_ providers: [NSItemProvider], perform: @escaping @MainActor (ProjectDrag) -> Void) -> Bool {
        guard providers.count == 1, let provider = providers.first else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: Self.projectDragType.identifier) { data, _ in
            guard let data, data.count < 256_000, let drag = try? JSONDecoder().decode(ProjectDrag.self, from: data) else { return }
            Task { @MainActor in
                draggedProject = nil
                tagDropTarget = nil
                perform(drag)
            }
        }
        return true
    }

    private func tagButton(_ name: String, id: String, count: Int, color: Color? = nil, selected: Bool = false,
                           dropAction: String? = nil, dropCount: Int = 0) -> some View {
        let isSelected = selected || state.selectedTag == id
        let isTargeted = dropAction != nil
        let shape = RoundedRectangle(cornerRadius: theme.controlRadius)
        return Button { selectFolder(id) } label: {
            HStack(spacing: RemileControl.spacing) {
                if let color {
                    Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
                }
                Text(name).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Text(dropAction.map { dropCount > 1 ? "\($0) \(dropCount)" : $0 } ?? "\(count)").font(RemileType.small)
                    .foregroundStyle(isTargeted || isSelected ? RemileStyle.ink : RemileStyle.secondaryInk)
                    .lineLimit(1).fixedSize()
            }
            .padding(10)
            .background {
                shape.fill(isTargeted ? RemileStyle.accent.opacity(0.18) : isSelected ? RemileStyle.sidebarSelection : .clear)
                    .animation(selectionMotion, value: isSelected)
            }
            .overlay { shape.strokeBorder(RemileStyle.accent, lineWidth: 1).opacity(isTargeted ? 1 : 0).allowsHitTesting(false) }
            .contentShape(Rectangle())
        }.buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback()).remileHelp(name)
            .accessibilityValue(dropAction.map { dropCount > 1 ? "\($0) \(dropCount) projects here" : "\($0) project here" }
                                ?? (isSelected ? "Selected" : ""))
    }
    private func projectList(_ visible: [Card], folders: [TagFolder], destination: TagFolder?, untaggedCount: Int, hasProjects: Bool, showFolders: Bool, account: OverleafLibrary.Account?) -> some View {
        GeometryReader { geometry in
            let inset = Self.projectBrowserInset
            let width = max(0, geometry.size.width - 2 * inset - ScrollContentSpacing.gutter)
            let grid = listLayout ? [GridItem(.flexible())] :
                Self.cardColumns(width: width, minimum: 270, spacing: 14)
            let folderGrid = Self.cardColumns(width: width, minimum: 270, spacing: 18)
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .trailing, spacing: RemileControl.spacing) {
                    projectSearch
                    if !showFolders { projectControls(visible, destination: destination) }
                }.scrollContentGutter()
                let recentTrash = state.lastTrashed.filter { item in
                    item.profile == account?.id &&
                        library.projectsForLibrary(item.profile).contains { $0.id == item.projectID && $0.trashed == true }
                }
                if !recentTrash.isEmpty {
                    HStack(spacing: RemileControl.spacing) {
                        Text(recentTrash.count == 1 ? "Moved to Overleaf Trash" : "\(recentTrash.count) projects moved to Overleaf Trash")
                            .font(RemileType.caption)
                        Button("Undo") { changeTrash(recentTrash, trashed: false) }
                            .disabled(!recentTrash.allSatisfy(canChangeTrash))
                    }
                }
                if let message = library.error ?? state.catalogueIssue {
                    Text(message).font(RemileType.caption).foregroundStyle(RemileStyle.warning).textSelection(.enabled)
                }
                if let notice = state.spaceNotice {
                    HStack(spacing: RemileControl.spacing) {
                        Text(notice).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                        Button("Dismiss") { state.spaceNotice = nil }.buttonStyle(RemileActionStyle(emphasis: .quiet))
                    }
                }
                if let account, state.failedAccount == account.id, canConnect {
                    Button("Connect Overleaf…") { state.connection = account }
                }
                if showFolders {
                    ScrollView {
                        LazyVGrid(columns: folderGrid, alignment: .leading, spacing: 0) {
                            ForEach(folders) { folder in
                                tagOverviewButton(folder.tag.name, id: folder.id, count: folder.count, color: OverleafTagMark.tint(folder.tag.color))
                                    .contextMenu { tagActions(folder) }
                            }
                            if untaggedCount > 0 { tagOverviewButton("Untagged", id: "untagged", count: untaggedCount) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 12).scrollContentGutter()
                    }.smoothScrolling()
                } else {
                    projectCards(visible, grid: grid, destination: destination, hasProjects: hasProjects,
                                 account: account, compactList: width < 600)
                }
            }.frame(width: width + ScrollContentSpacing.gutter, alignment: .leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(inset)
                .contentShape(Rectangle())
                .contextMenu { newTagAction(account) }
        }
    }

    static func cardColumns(width: CGFloat, minimum: CGFloat, spacing: CGFloat) -> [GridItem] {
        let count = max(1, Int(max(0, width + spacing) / (minimum + spacing)))
        let tileWidth = max(0, (width - CGFloat(count - 1) * spacing) / CGFloat(count))
        return Array(repeating: GridItem(.fixed(tileWidth), spacing: spacing), count: count)
    }

    private func projectCards(_ visible: [Card], grid: [GridItem], destination: TagFolder?, hasProjects: Bool,
                              account: OverleafLibrary.Account?, compactList: Bool) -> some View {
        Group {
            if visible.isEmpty {
                emptyState(hasProjects: hasProjects)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 0) {
                            Color.clear.frame(height: 0).id(Self.destinationFocus)
                            LazyVGrid(columns: grid, alignment: .leading, spacing: listLayout ? 0 : 14) {
                                ForEach(visible) { item in card(item, visible: visible, compactList: compactList) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.padding(.bottom, 12).scrollContentGutter()
                    }.smoothScrolling()
                        .onChange(of: state.selectedTag) { scroll.scrollTo(Self.destinationFocus, anchor: .top) }
                }
            }
        }
        .focusable()
        .focused($projectFocus, equals: Self.destinationFocus)
        .focusEffectDisabled()
        .defaultFocus($projectFocus, Self.destinationFocus)
        .onKeyPress("a", phases: .down) { press in
            guard press.modifiers == .command, !visible.isEmpty else { return .ignored }
            state.selection.selectAll(visible.map(\.id))
            return .handled
        }
        .onPasteCommand(of: [Self.clipboardType]) { providers in
            guard let provider = providers.first else { return }
            provider.loadDataRepresentation(forTypeIdentifier: Self.clipboardType.identifier) { data, _ in
                Task { @MainActor in
                    guard let destination, let data, state.selectedTag == destination.id else { return }
                    paste(into: destination, data: data)
                }
            }
        }
        .contextMenu {
            if let destination, canPaste(into: destination) {
                Button("Paste Project") { paste(into: destination) }
                Divider()
            }
            newTagAction(account)
        }
    }

    private func selectFolder(_ id: String) {
        compactTagsPresented = false
        if id == "folders" { state.query = "" }
        draggedProject = nil
        tagDropTarget = nil
        state.selectedTag = id
        state.selection = ProjectSelection()
        projectFocus = Self.destinationFocus
    }

    private func tagOverviewButton(_ name: String, id: String, count: Int, color: Color? = nil) -> some View {
        Button { selectFolder(id) } label: {
            HStack(spacing: 8) {
                SymbolIcon(systemName: "tag", pointSize: 15)
                    .foregroundStyle(color ?? RemileStyle.secondaryInk).accessibilityHidden(true)
                Text(name).font(theme.controlFont.weight(.semibold)).lineLimit(2)
                Spacer(minLength: 4)
                Text("\(count)").font(RemileType.caption).monospacedDigit()
                    .foregroundStyle(RemileStyle.secondaryInk).accessibilityLabel(count == 1 ? "1 project" : "\(count) projects")
                SymbolIcon(systemName: "chevron.right", slot: 12, pointSize: 10)
                    .foregroundStyle(RemileStyle.secondaryInk).accessibilityHidden(true)
            }.padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 47, alignment: .leading)
                .overlay(alignment: .bottom) { WorkspaceRule() }
                .contentShape(Rectangle())
        }.buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
            .accessibilityElement(children: .combine).remileHelp(name)
    }

    @ViewBuilder private func tagActions(_ folder: TagFolder) -> some View {
        if canPaste(into: folder) {
            Button("Paste Project") { paste(into: folder) }
            Divider()
        }
        Button("Rename Tag…") {
            state.nameDraft = folder.tag.name
            state.prompt = .renameTag(folder)
        }.disabled(!canEditMetadata(folder.profile) || state.savingTagName)
        Button("Tag Color…") { state.tagPalette = TagPalette(profile: folder.profile, tag: folder.tag) }
            .disabled(!canEditMetadata(folder.profile) || state.savingTagName)
    }

    @ViewBuilder private func newTagAction(_ account: OverleafLibrary.Account?) -> some View {
        if let account {
            Button("New Tag…") { state.tagPalette = TagPalette(profile: account.id) }
                .disabled(!canEditMetadata(account.id))
        }
    }

    private struct TagPaletteSheet: View {
        @Environment(\.workspaceVisualTheme) private var theme
        let target: TagPalette
        let save: (String, OverleafTagMark.PaletteColor) async throws -> Void
        @RemileDismiss private var dismiss
        @FocusState private var nameFocused: Bool
        @State private var name = ""
        @State private var color: OverleafTagMark.PaletteColor?
        @State private var error: String?
        @State private var saving = false

        private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

        var body: some View {
            VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
                Text(target.tag == nil ? "New tag" : "Tag color").font(theme.dialogHeadingFont)
                if let tag = target.tag {
                    Text(tag.name).foregroundStyle(RemileStyle.secondaryInk).lineLimit(2)
                } else {
                    TextField("Tag name", text: $name).modifier(PreferenceFieldStyle(focused: nameFocused)).focused($nameFocused)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: RemileControl.height), spacing: RemileControl.spacing)],
                          alignment: .leading, spacing: RemileControl.spacing) {
                    ForEach(OverleafTagMark.PaletteColor.allCases) { swatch in
                        Button { color = swatch } label: {
                            Circle().fill(swatch.tint).frame(width: 20, height: 20)
                                .overlay {
                                    if color == swatch {
                                        Circle().strokeBorder(RemileStyle.ink, lineWidth: 2).padding(-3)
                                    }
                                }
                                .frame(width: RemileControl.height, height: RemileControl.height)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityLabel(swatch.title)
                            .accessibilityAddTraits(color == swatch ? .isSelected : [])
                            .remileHelp(swatch.title)
                    }
                }
                if let error {
                    Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning).textSelection(.enabled)
                }
                HStack {
                    if saving { RemileProgress().controlSize(.small).accessibilityLabel("Saving tag") }
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                    Button(target.tag == nil ? "Create" : "Save") { submit() }.keyboardShortcut(.defaultAction)
                        .buttonStyle(RemileActionStyle(emphasis: .primary))
                        .disabled(saving || color == nil || !OverleafReviewWrite.validTagName(cleanName))
                }
            }.padding(20).remileDialogSize(.form).font(theme.controlFont).buttonStyle(RemileActionStyle()).background(theme.surface)
                .interactiveDismissDisabled(saving)
                .onAppear {
                    name = target.tag?.name ?? ""
                    color = target.tag == nil ? .gold : OverleafTagMark.PaletteColor(overleaf: target.tag?.color)
                    nameFocused = target.tag == nil
                }
        }

        private func submit() {
            guard let color, !saving else { return }
            saving = true
            error = nil
            let name = cleanName
            Task {
                defer { saving = false }
                do {
                    try await save(name, color)
                    dismiss()
                } catch { self.error = error.localizedDescription }
            }
        }
    }

    private func renameTag(_ folder: TagFolder, to name: String) {
        guard !state.savingTagName else { return }
        guard name != folder.tag.name else { return }
        state.savingTagName = true
        library.error = nil
        Task {
            defer { state.savingTagName = false }
            do {
                try await editMetadata(folder.profile) {
                    try await OverleafReviewWrite.updateTag(folder.id, profile: folder.profile, change: .rename(name))
                }
                state.refresh += 1
            } catch { library.error = error.localizedDescription }
        }
    }

    @ViewBuilder private func cataloguePrompt(width: CGFloat) -> some View {
        let name = state.nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        switch state.prompt {
        case .renameProject(let item):
            namePrompt("Rename project", field: "Project name", action: "Rename", width: width,
                       enabled: canEditMetadata(item.profile) && name != item.name && OverleafProjectRename.validName(name)) {
                renameProject(item, to: name)
            }
        case .renameTag(let folder):
            namePrompt("Rename tag", field: "Tag name", action: "Rename", width: width,
                       enabled: canEditMetadata(folder.profile) && name != folder.tag.name && OverleafReviewWrite.validTagName(name)) {
                renameTag(folder, to: name)
            }
        case .duplicate(let item):
            namePrompt("Duplicate project", field: "Project name", action: "Duplicate", width: width,
                       enabled: canDuplicate(item) && OverleafProjectRename.validName(name)) {
                duplicate(item, as: name)
            }
        case .trash(let items):
            let subject = items.count == 1 ? "“\(items[0].name)”" : "\(items.count) projects"
            RemilePrompt(title: "Move to Overleaf Trash?", actionTitle: "Move to Trash", availableWidth: width,
                         destructive: true, canConfirm: !items.isEmpty && items.allSatisfy(canChangeTrash),
                         cancel: { state.prompt = nil }, confirm: {
                             state.prompt = nil
                             changeTrash(items, trashed: true)
                         }) {
                Text("Moves \(subject) to Trashed Projects on Overleaf.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        case nil:
            EmptyView()
        }
    }

    private func namePrompt(_ title: String, field: String, action: String, width: CGFloat,
                            enabled: Bool, perform: @escaping () -> Void) -> some View {
        RemilePrompt(title: title, actionTitle: action, availableWidth: width,
                     canConfirm: enabled, cancel: { state.prompt = nil }, confirm: {
                         guard state.prompt != nil else { return }
                         state.prompt = nil
                         perform()
                     }) {
            TextField(field, text: $state.nameDraft)
                .focused($promptNameFocused)
                .modifier(PreferenceFieldStyle(focused: promptNameFocused))
                .task { promptNameFocused = true }
        }
    }

    private func renameProject(_ item: Card, to name: String) {
        library.error = nil
        Task {
            do {
                try await editMetadata(item.profile) {
                    try await library.renameProject(item.projectID, profile: item.profile, to: name)
                }
            } catch { library.error = error.localizedDescription }
        }
    }

    private var selectedProjectID: String? {
        if let projectFocus, projectFocus != Self.destinationFocus,
           state.selection.ids.isEmpty || state.selection.ids.contains(projectFocus) { return projectFocus }
        return state.selection.anchor
    }

    private var selectionMotion: Animation? { !reduceMotion ? RemileMotion.feedback : nil }

    private var projectSearch: some View {
        WorkspaceQueryField(hasQuery: !state.query.isEmpty, isFocused: queryFocused, clear: {
            state.query = ""
            queryFocused = true
        }) {
            TextField("Find a project", text: $state.query).focused($queryFocused)
        }.font(theme.controlFont)
    }

    private func projectControls(_ visible: [Card], destination: TagFolder?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                projectCount(visible)
                Spacer(minLength: 8)
                projectControlActions(visible, destination: destination)
            }.frame(minWidth: 380)
            VStack(alignment: .leading, spacing: RemileControl.spacing) {
                projectCount(visible)
                HStack {
                    Spacer(minLength: 0)
                    projectControlActions(visible, destination: destination)
                }
            }
        }
    }

    @ViewBuilder private func projectCount(_ visible: [Card]) -> some View {
        if state.selection.ids.count > 1 {
            Text("\(state.selection.ids.count) selected").font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
        } else {
            Text(visible.count == 1 ? "1 project" : "\(visible.count) projects")
                .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
        }
    }

    private func projectControlActions(_ visible: [Card], destination: TagFolder?) -> some View {
        HStack(spacing: RemileControl.spacing) {
            let sortLabel = sort == "Manual" ? "Manual" : "Name"
            RemileMenuPicker(title: "Sort projects", value: sortLabel,
                             selection: Binding(get: { sort == "Manual" ? "Manual" : "Name" }, set: { sort = $0 }),
                             options: ["Manual", "Name"], label: { $0 })
                .frame(width: 96, alignment: .trailing)
            RemileSegmentedControl(title: "Project view", selection: $listLayout, options: [false, true],
                                   label: { $0 ? "List" : "Grid" }, hint: { $0 ? "List view" : "Grid view" },
                                   symbol: { $0 ? "list.bullet" : "square.grid.2x2" }).frame(width: 72)
            let selected = visible.first { $0.id == selectedProjectID }
            RemileCommandMenu(title: "Project actions", iconOnly: true, commands: projectCommands(selected, visible: visible, destination: destination)) {
                SymbolIcon(systemName: "ellipsis")
            }.remileHelp("Project actions")
        }
    }

    @ViewBuilder private func emptyState(hasProjects: Bool) -> some View {
        if state.loading || library.syncingSharedCatalogue {
            DeferredProgress { RemileProgress("Finding projects…", layout: .stacked) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if library.accounts.isEmpty {
            VStack(spacing: 12) {
                Text("No Overleaf accounts").font(theme.panelHeadingFont)
                Button("Add account…") { state.managingAccounts = true }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                RemileEmptyState(hasProjects ? "No matching projects" : "No projects available")
                if !state.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("Clear search") { state.query = ""; queryFocused = true }
                        .buttonStyle(RemileActionStyle(emphasis: .quiet))
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func sourceTag(_ item: Card) -> String? {
        item.tags?.first(where: { $0.id == state.selectedTag })?.id
    }

    private func makeClipboard(_ item: Card, cut: Bool) -> ProjectClipboard? {
        let source = sourceTag(item)
        guard !cut || source != nil else { return nil }
        let entry = ProjectClipboard(profile: item.profile, projectID: item.projectID, source: source, cut: cut)
        state.clipboard = entry
        return entry
    }

    private func copy(_ item: Card, cut: Bool) {
        guard let entry = makeClipboard(item, cut: cut) else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(entry.data, forType: NSPasteboard.PasteboardType(Self.clipboardType.identifier))
    }

    private func clipboardProviders(_ item: Card, cut: Bool) -> [NSItemProvider] {
        guard let data = makeClipboard(item, cut: cut)?.data else { return [] }
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: Self.clipboardType.identifier, visibility: .ownProcess) { complete in
            complete(data, nil)
            return nil
        }
        return [provider]
    }

    private var clipboardData: Data? {
        NSPasteboard.general.data(forType: NSPasteboard.PasteboardType(Self.clipboardType.identifier))
    }

    private func canPaste(into folder: TagFolder) -> Bool {
        guard let entry = state.clipboard, canEditMetadata(folder.profile), state.projectOperation == nil,
              folder.profile == entry.profile, entry.source != folder.id else { return false }
        return clipboardData == entry.data
    }

    private func paste(into folder: TagFolder, data: Data? = nil) {
        guard let entry = state.clipboard, canPaste(into: folder), data.map({ $0 == entry.data }) ?? true else { return }
        transferProjects([entry.projectID], into: folder, removing: entry.cut ? entry.source : nil, consuming: entry.cut ? entry.data : nil)
    }

    private func transferProjects(_ projectIDs: [String], into folder: TagFolder, removing source: String?, consuming cutData: Data? = nil) {
        guard !projectIDs.isEmpty, canEditMetadata(folder.profile), state.projectOperation == nil else { return }
        let total = projectIDs.count
        let operation = source == nil ? "Adding to tag" : "Moving to tag"
        state.projectOperation = total == 1 ? operation : "\(operation) · 0 of \(total)"
        library.error = nil
        Task {
            var completed = 0
            defer { state.projectOperation = nil; state.refresh += 1 }
            do {
                try await editMetadata(folder.profile) {
                    try await OverleafReviewWrite.transferTags(projectIDs: projectIDs, profile: folder.profile,
                                                               destination: folder.id, removing: source) { count in
                        completed = count
                        if total > 1 { state.projectOperation = "\(operation) · \(count) of \(total)" }
                    }
                }
                if let cutData, state.clipboard?.data == cutData { state.clipboard = nil }
            } catch {
                library.error = total == 1 ? error.localizedDescription
                    : "Completed \(completed) of \(total) projects. " + error.localizedDescription
            }
        }
    }

    private func canChangeTrash(_ item: Card) -> Bool {
        canEditMetadata(item.profile) && state.projectOperation == nil && !state.loading
    }

    private func changeTrash(_ items: [Card], trashed: Bool) {
        guard let profile = items.first?.profile,
              items.allSatisfy({ $0.profile == profile && canChangeTrash($0) }) else { return }
        let label = trashed ? "Moving to Overleaf Trash" : "Restoring projects"
        state.projectOperation = label
        library.error = nil
        Task {
            var completed: [Card] = []
            defer {
                state.projectOperation = nil
                if !completed.isEmpty {
                    if trashed { state.lastTrashed = completed }
                    else { state.lastTrashed.removeAll { item in completed.contains { $0.id == item.id } } }
                    Task { await library.syncSharedCatalogue() }
                }
            }
            do {
                try await editMetadata(profile) {
                    for item in items where !completed.contains(where: { $0.id == item.id }) {
                        try await library.setProjectTrashed(item.projectID, profile: profile, trashed: trashed)
                        completed.append(item)
                        if trashed, state.clipboard?.profile == profile, state.clipboard?.projectID == item.projectID {
                            state.clipboard = nil
                        }
                        if items.count > 1 { state.projectOperation = "\(label) · \(completed.count) of \(items.count)" }
                    }
                }
            } catch {
                library.error = completed.isEmpty ? error.localizedDescription
                    : "Completed \(completed.count) of \(items.count) projects. " + error.localizedDescription
            }
        }
    }

    private func canDuplicate(_ item: Card) -> Bool {
        canEditMetadata(item.profile) && state.projectOperation == nil
    }

    private func prepareDuplicate(_ item: Card) {
        guard canDuplicate(item) else { return }
        state.nameDraft = String(item.name.prefix(70)) + " (Copy)"
        state.prompt = .duplicate(item)
    }

    private func duplicate(_ item: Card, as name: String) {
        guard canDuplicate(item) else { return }
        let labels = (item.tags ?? []).map(\.id)
        let selectedTag = state.selectedTag
        state.projectOperation = "Duplicating project"
        library.error = nil
        Task {
            defer { state.projectOperation = nil; state.refresh += 1 }
            do {
                let id = try await editMetadata(item.profile) {
                    try await OverleafReviewWrite.duplicateProject(item.projectID, profile: item.profile, name: name, tags: labels)
                }
                if state.selectedTag == selectedTag {
                    projectFocus = Self.destinationFocus
                    let key = item.profile.uuidString + "/" + id
                    state.selection.select(key, among: [key])
                }
            } catch { library.error = error.localizedDescription }
        }
    }

    private func projectCommands(_ item: Card?, visible: [Card], destination: TagFolder? = nil) -> [RemileMenuCommand] {
        var commands = item.map { actions($0, visible: visible) } ?? []
        if let destination, canPaste(into: destination) {
            commands.append(.init(title: "Paste Project", startsGroup: !commands.isEmpty) { paste(into: destination) })
        }
        return commands
    }

    private func actions(_ item: Card, visible: [Card]) -> [RemileMenuCommand] {
        let drag = projectDrag(startingAt: item, visible: visible)
        var commands: [RemileMenuCommand] = []
        if drag.projectIDs.count > 1 {
            let projects = accountProjects(account)
            let memberships = projectTags(for: drag, in: projects)
            let destinations: [RemileMenuCommand] = tags(for: projects, account: account).compactMap { folder in
                let ids = drag.eligibleIDs(into: folder.id, on: folder.profile, projectTags: memberships)
                guard !ids.isEmpty else { return nil }
                return .init(title: folder.tag.name) { transferProjects(ids, into: folder, removing: drag.sourceTag) }
            }
            let title = drag.sourceTag == nil ? "Add Selected Projects to Tag" : "Move Selected Projects to Tag"
            commands.append(.init(title: title, children: destinations))
        }
        commands.append(.init(title: "Open", enabled: !library.busy && state.downloading == nil && (item.local != nil || canConnect),
                              startsGroup: !commands.isEmpty) { activate(item) })
        if canConnect, let url = projectURL(item) {
            commands.append(.init(title: "Open in Browser") { NSWorkspace.shared.open(url) })
        }
        if let project = item.local {
            commands.append(.init(title: "Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([library.root(project)]) })
        }
        let canEdit = canEditMetadata(item.profile)
        commands.append(.init(title: "Rename…", enabled: canEdit, startsGroup: true) {
            state.nameDraft = item.name
            state.prompt = .renameProject(item)
        })
        commands.append(.init(title: "Edit Tags…", enabled: canEdit) { state.editingTags = item })
        commands.append(.init(title: "Duplicate…", enabled: canDuplicate(item)) { prepareDuplicate(item) })
        if let project = item.local {
            let local = visible.compactMap(\.local)
            if let index = local.firstIndex(where: { $0.id == project.id }) {
                if index > 0 {
                    commands.append(.init(title: "Move earlier") {
                        sort = "Manual"
                        _ = library.moveProject(project.id, before: local[index - 1].id)
                    })
                }
                if index + 1 < local.count {
                    commands.append(.init(title: "Move later") {
                        sort = "Manual"
                        _ = library.moveProject(project.id, before: index + 2 < local.count ? local[index + 2].id : nil)
                    })
                }
            }
        }
        if sourceTag(item) != nil {
            commands.append(.init(title: "Cut from Tag", startsGroup: true) { copy(item, cut: true) })
        }
        commands.append(.init(title: "Copy Project", startsGroup: sourceTag(item) == nil) { copy(item, cut: false) })
        if let project = item.local {
            commands.append(.init(title: "Copy project ID") { OverleafProjectIDButton.copyID(project) })
            commands.append(.init(title: "Make Online Only", enabled: !library.busy && state.projectOperation == nil, startsGroup: true) { manageSpace(project) })
        }
        let targets = drag.projectIDs.count > 1 ? visible.filter { drag.projectIDs.contains($0.projectID) } : [item]
        let trashTitle = targets.count == 1 ? "Move to Overleaf Trash…" : "Move Selected Projects to Overleaf Trash…"
        commands.append(.init(title: trashTitle, enabled: targets.allSatisfy(canChangeTrash), role: .destructive) {
            state.prompt = .trash(targets)
        })
        return commands
    }

    private struct ProjectTagsSheet: View {
        @Environment(\.workspaceVisualTheme) private var theme
        let item: Card
        let save: (String, Bool) async throws -> Void
        @RemileDismiss private var dismiss
        @State private var options: [OverleafWebClient.TagOption]?
        @State private var error: String?
        @State private var saving = false
        @State private var loading = false

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text("Edit tags").font(theme.dialogHeadingFont)
                Text(item.name).foregroundStyle(RemileStyle.secondaryInk).lineLimit(2)
                if let options {
                    if options.isEmpty {
                        Text("This Overleaf account has no tags.").foregroundStyle(RemileStyle.secondaryInk)
                    } else {
                        Text("Saved automatically.")
                            .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(options) { option in
                                    Toggle(isOn: Binding(get: { option.included }, set: { set(option, included: $0) })) {
                                        Text(option.tag.name)
                                    }.toggleStyle(RemileCheckboxStyle())
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: .infinity).disabled(saving || loading)
                    }
                } else if loading || error == nil { RemileProgress("Loading tags…").controlSize(.small) }
                if let error {
                    Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning).textSelection(.enabled)
                    if options == nil && !loading {
                        Button("Try again") { Task { await loadTags() } }
                    }
                }
                Spacer(minLength: 0)
                HStack {
                    if saving { RemileProgress().controlSize(.small).accessibilityLabel("Saving tag") }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).disabled(saving)
                }
            }.padding(20).remileDialogSize(.form, height: 340)
                .font(theme.controlFont).buttonStyle(RemileActionStyle()).background(theme.surface)
                .interactiveDismissDisabled(saving)
                .task { await loadTags() }
        }

        private func loadTags() async {
            guard !loading else { return }
            loading = true
            error = nil
            defer { loading = false }
            do { options = try await OverleafWebClient.projectTagOptions(item.projectID, profile: item.profile) }
            catch is CancellationError {}
            catch { self.error = error.localizedDescription }
        }

        private func set(_ option: OverleafWebClient.TagOption, included: Bool) {
            guard !saving, option.included != included else { return }
            saving = true
            error = nil
            Task {
                defer { saving = false }
                do {
                    try await save(option.id, included)
                    if let index = options?.firstIndex(where: { $0.id == option.id }) {
                        options?[index].included = included
                    }
                } catch {
                    let message = error.localizedDescription
                    await loadTags()
                    self.error = message
                }
            }
        }
    }

    @ViewBuilder private func card(_ item: Card, visible: [Card], compactList: Bool) -> some View {
        let content = cardContent(item, visible: visible, compactList: compactList).contextMenu { RemileContextMenuItems(commands: actions(item, visible: visible)) }.onDrag {
            let drag = projectDrag(startingAt: item, visible: visible)
            guard let data = try? JSONEncoder().encode(drag) else { return NSItemProvider() }
            draggedProject = drag
            tagDropTarget = nil
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: Self.projectDragType.identifier, visibility: .ownProcess) { complete in
                complete(data, nil)
                return nil
            }
            return provider
        }
        if let project = item.local {
            content.onDrop(of: [Self.projectDragType], isTargeted: nil) { providers in
                guard let draggedProject, canReorder(draggedProject, before: item) else { return false }
                return receiveProjectDrag(providers) { drag in
                    guard canReorder(drag, before: item) else { return }
                    let selected = Set(drag.projectIDs)
                    let moved = Set(library.projects.filter { $0.profileID == drag.profile && selected.contains($0.projectID) }.map(\.id))
                    if library.moveProjects(moved, before: project.id) { sort = "Manual" }
                }
            }
        } else { content }
    }

    private func projectDrag(startingAt item: Card, visible: [Card]) -> ProjectDrag {
        let selected = Set(state.selection.dragIDs(startingAt: item.id, among: visible.map(\.id)))
        let projectIDs = visible.filter { selected.contains($0.id) }.map(\.projectID)
        return ProjectDrag(profile: item.profile, projectIDs: projectIDs, sourceTag: sourceTag(item))
    }

    private func canReorder(_ drag: ProjectDrag, before item: Card) -> Bool {
        guard drag.profile == item.profile, !drag.projectIDs.isEmpty, !drag.projectIDs.contains(item.projectID) else { return false }
        let cached = Set(library.projects.filter { $0.profileID == drag.profile }.map(\.projectID))
        return Set(drag.projectIDs).isSubset(of: cached)
    }

    private func cardContent(_ item: Card, visible: [Card], compactList: Bool) -> some View {
        let labels = item.tags ?? []
        let otherTags = labels.filter { $0.id != state.selectedTag }.map(\.name).joined(separator: " · ")
        let selected = state.selection.ids.contains(item.id)
        let outline = theme == .pop ? RemilePop.edge.opacity(0.55) : RemileStyle.ink.opacity(0.22)
        let cut = state.clipboard?.cut == true && state.clipboard?.profile == item.profile && state.clipboard?.projectID == item.projectID && state.clipboard?.data == clipboardData
        let status = state.downloading == item.id ? "Opening…" : item.local == nil ? "Cloud only" : "Cached on this Mac"
        return HStack(alignment: listLayout ? .center : .top, spacing: RemileControl.spacing) {
            VStack(alignment: .leading, spacing: 6) {
                Text(item.name).font(theme.controlFont.weight(.semibold)).lineLimit(listLayout ? 1 : 2, reservesSpace: !listLayout)
                if listLayout && compactList {
                    HStack(spacing: 4) {
                        if !otherTags.isEmpty {
                            Text(otherTags).font(RemileType.caption).lineLimit(1)
                            Text("·").font(RemileType.caption)
                        }
                        storageIcon(item, status: status).fixedSize()
                    }.foregroundStyle(RemileStyle.secondaryInk)
                } else if !otherTags.isEmpty {
                    Text(otherTags).font(RemileType.caption)
                        .foregroundStyle(RemileStyle.secondaryInk).lineLimit(1)
                }
                if !listLayout {
                    Spacer(minLength: 0)
                    HStack {
                        Spacer(minLength: 0)
                        storageIcon(item, status: status).fixedSize()
                    }
                }
            }
            if listLayout {
                Spacer(minLength: 0)
                if !compactList { storageIcon(item, status: status).fixedSize() }
                if state.selection.ids.count <= 1 {
                    RemileCommandMenu(title: "Actions for \(item.name)", iconOnly: true, commands: actions(item, visible: visible)) {
                        SymbolIcon(systemName: "ellipsis")
                    }.remileHelp("Project actions")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: listLayout ? 68 : 120, alignment: listLayout ? .center : .topLeading)
        .background(listLayout ? Color.clear : theme.pane, in: RoundedRectangle(cornerRadius: theme.cardRadius))
        .overlay {
            RoundedRectangle(cornerRadius: theme.cardRadius)
                .fill(selected ? RemileStyle.accent.opacity(0.12) : .clear)
                .overlay {
                    RoundedRectangle(cornerRadius: theme.cardRadius)
                        .strokeBorder(listLayout ? .clear : (selected ? RemileStyle.accent : outline), lineWidth: 1)
                }
                .allowsHitTesting(false)
                .animation(selectionMotion, value: selected)
        }
        .overlay(alignment: .bottom) {
            if listLayout { WorkspaceRule(subdued: true).allowsHitTesting(false) }
        }
        .modifier(RemilePointerFeedback())
        .opacity(cut ? 0.70 : 1)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            guard Self.clickModifiers.isEmpty else { return }
            selectProject(item); activate(item)
        }
        .simultaneousGesture(TapGesture().onEnded {
            selectProject(item, visible: visible, modifiers: Self.clickModifiers)
        })
        .focusable()
        .focused($projectFocus, equals: item.id)
        .onCopyCommand { clipboardProviders(item, cut: false) }
        .onCutCommand(perform: sourceTag(item) == nil ? nil : { clipboardProviders(item, cut: true) })
        .onKeyPress("d", phases: .down) { press in
            guard press.modifiers == .command, canDuplicate(item) else { return .ignored }
            prepareDuplicate(item)
            return .handled
        }
        .onKeyPress(.return) { selectProject(item); activate(item); return .handled }
        .onKeyPress(.space) { selectProject(item); return .handled }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(([item.name, item.account] + labels.map(\.name)).joined(separator: ", "))
        .accessibilityValue(status)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { selectProject(item) }
        .accessibilityAction(named: "Open Project") { selectProject(item); activate(item) }
        .remileHelp(item.name)
    }

    private static var clickModifiers: NSEvent.ModifierFlags {
        (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).intersection([.command, .shift, .control, .option])
    }

    private func selectProject(_ item: Card, visible: [Card] = [], modifiers: NSEvent.ModifierFlags = []) {
        state.selection.select(item.id, among: visible.map(\.id),
                               extending: modifiers.contains(.command), range: modifiers.contains(.shift))
        if projectFocus != item.id { projectFocus = item.id }
    }

    @ViewBuilder private func storageIcon(_ item: Card, status: String) -> some View {
        HStack(spacing: 4) {
            if state.downloading == item.id { RemileProgress().controlSize(.mini) }
            Text(status).font(RemileType.caption)
        }.foregroundStyle(RemileStyle.secondaryInk)
    }

    private func openFromLibrary(_ project: OverleafConnection) {
        rememberPosition()
        open(library.root(project))
    }

    private func rememberPosition() {
        guard let account else { return }
        library.browserPosition = .init(profile: account.id, tag: state.selectedTag,
                                        query: state.query, selection: state.selection.anchor)
    }

    private func activate(_ item: Card) {
        guard !library.busy, state.downloading == nil else { return }
        let cached = item.local.flatMap { library.hasLocalCopy($0) ? $0 : nil }
        switch OverleafLibrary.opening(hasDownload: cached != nil, online: canConnect, allowsGit: experimentalLiveSync || library.allowsGit(item.profile)) {
        case .local:
            if let cached { library.error = nil; openFromLibrary(cached) }
        case .download:
            openFromCloud(item)
        case .offline:
            library.error = "Connect to the internet to open this project."
        case .unavailable:
            library.error = OverleafLibrary.premiumHint
        }
    }

    private func projectURL(_ item: Card) -> URL? {
        guard let id = OverleafProjectID.parse(item.projectID) else { return nil }
        return URL(string: "https://www.overleaf.com/project/" + id)
    }

    private func openFromCloud(_ item: Card, token: String = "") {
        let useLiveSync = experimentalLiveSync
        guard canConnect, useLiveSync || library.allowsGit(item.profile), !library.busy, state.downloading == nil,
              let url = projectURL(item) else { return }
        if !useLiveSync, token.isEmpty, OverleafCredential.availability(item.profile) == .missing {
            state.tokenProject = item
            return
        }
        let selection = state.selection.anchor
        state.downloading = item.id
        Task {
            defer { state.downloading = nil }
            let opened: OverleafConnection?
            if useLiveSync { opened = await library.connectLive(projectID: item.projectID, profile: item.profile) }
            else { opened = await library.connect(url: url.absoluteString, name: item.name, profile: item.profile, token: token) }
            guard let project = opened else { return }
            library.rememberTags(library.projectsForLibrary(item.profile), profile: item.profile)
            guard library.browsing, state.catalogueVisible, account?.id == item.profile,
                  state.selection.anchor == selection else { return }
            openFromLibrary(project)
        }
    }
}
