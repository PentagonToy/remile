import Combine
import SwiftUI
import UniformTypeIdentifiers

struct ShelterWorkspace: View {
    @ObservedObject var vault: ShelterVault
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.workspaceForeground) private var workspaceForeground
    @RemileMotionDisabled private var reduceMotion
    @FocusState private var searching: Bool
    @FocusState private var editingName: Bool
    @State private var query = ""
    @State private var compactNotes = false
    @State private var showsSettings = false
    @SceneStorage("shelter.showsDockedNotes") private var showsDockedNotes = true
    @State private var selectedURL: URL?
    @State private var expandedFolders = Set<String>()
    @State private var nameEdit: NameEdit?
    @State private var name = ""
    @State private var nameError: String?
    @State private var selection: Set<String>?
    @State private var moveItems: [ShelterVault.Item]?
    @State private var trashItems: [ShelterVault.Item]?
    @State private var destination = ""
    @State private var destinationQuery = ""
    @FocusState private var destinationSearching: Bool
    @State private var fileActionError: String?
    @State private var draggedItems: (items: [ShelterVault.Item], root: URL, token: Data)?
    @State private var dropTarget: DropTarget?
    private static let dragType = UTType(exportedAs: "local.remile.shelter-item", conformingTo: .data)
    private enum DropTarget: Equatable { case folder(String), trash }

    private enum NameEdit: Equatable {
        case newNote(String), newFolder(String), renameNote(URL), renameFolder(String)

        var label: String {
            switch self {
            case .newFolder, .renameFolder: "Folder name"
            case .newNote, .renameNote: "Note name"
            }
        }

        var insertionParent: String? {
            switch self {
            case .newNote(let parent), .newFolder(let parent): parent
            default: nil
            }
        }
    }

    init(vault: ShelterVault) {
        self.vault = vault
        _selectedURL = State(initialValue: vault.reader.url)
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 760
            let showingNotes = !wide && (compactNotes || nameEdit != nil)
            let docked = wide && showsDockedNotes
            let notesToggle = ShelterNotesToggle(isPresented: docked) {
                if wide {
                    if docked { closeNotes() }
                    showsDockedNotes.toggle()
                } else {
                    compactNotes = true
                }
            }
            ZStack {
                HStack(spacing: 0) {
                    if docked {
                        noteList(compact: false, showsArtwork: geometry.size.height >= 560).frame(width: 250)
                        WorkspaceRule(vertical: true)
                    }
                    writingSurface(notesToggle: notesToggle)
                        .environment(\.workspaceForeground, workspaceForeground && !showingNotes)
                        .allowsHitTesting(!showingNotes)
                        .accessibilityHidden(showingNotes)
                        .disabled(showingNotes)
                }
                if showingNotes {
                    noteList(compact: true, showsArtwork: geometry.size.height >= 560)
                        .onAppear { if nameEdit == nil { searching = true } }
                }
            }
        }
        .background(theme.canvas)
        .remileModal(presented: moveItems != nil || trashItems != nil) { size in
            if let moveItems { moveDialog(moveItems, viewport: size) }
            else if let trashItems { trashDialog(trashItems, width: size.width) }
        }
        .readerSettings(isPresented: $showsSettings, initialPage: .markdown)
        .focusedSceneValue(\.newShelterNote, workspaceForeground && !vault.busy ? beginNewNote : nil)
        .task {
            if let selectedURL { revealFolder(of: selectedURL) }
            vault.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            vault.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            vault.reader.flushTextAutosave()
        }
        .onReceive(NotificationCenter.default.publisher(for: StoragePaths.changed)) { _ in
            cancelNameEdit()
            selection = nil
            draggedItems = nil
            vault.refresh()
        }
        .onChange(of: vault.newNoteFocus) { _, url in
            if url != nil { compactNotes = false; query = "" }
        }
        .onReceive(vault.reader.$url.removeDuplicates()) { selectedURL = $0 }
        .onChange(of: selectedURL) { _, url in
            if let url { revealFolder(of: url) }
        }
        .onDisappear { vault.reader.flushTextAutosave() }
    }

    private func noteList(compact: Bool, showsArtwork: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: RemileControl.spacing) {
                if compact {
                    Button(action: closeNotes) { SymbolIcon(systemName: "chevron.left") }
                        .accessibilityLabel("Back to note").remileHelp("Back to note")
                }
                Text("Notes").font(theme.panelHeadingFont)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                RemileCommandMenu(title: "Notes options", iconOnly: true, commands: [
                    .init(title: "New folder…", enabled: !vault.busy) { beginNameEdit(.newFolder(currentFolder), in: currentFolder) },
                    .init(title: "Refresh notes", enabled: !vault.busy, action: vault.refresh)
                ]) { SymbolIcon(systemName: "ellipsis") }.remileHelp("Notes options")
                Button(action: beginNewNote) { SymbolIcon(systemName: "plus") }
                    .disabled(vault.busy)
                    .accessibilityLabel("New note").remileHelp("New note · ⌘N")
                    .accessibilityIdentifier("shelter.newNote")
            }
            .buttonStyle(RemileToolStyle())
            .padding(.horizontal, DocumentTabMetrics.inset)
            .frame(height: DocumentTabMetrics.height)
            .background(theme.toolbar)
            WorkspaceRule()

            let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let rows = vault.tree.rows(query: filter, expanded: expandedFolders)
            WorkspaceQueryField(hasQuery: !query.isEmpty, isFocused: searching, minimumWidth: 0,
                                clear: { query = "" }) {
                TextField("Find a note", text: $query).focused($searching).accessibilityLabel("Find a note")
                    .disabled(nameEdit != nil)
                    .onSubmit {
                        guard !filter.isEmpty, !vault.busy else { return }
                        let matches = rows.compactMap { row -> ShelterNote? in
                            if case .note(let note) = row.item { return note }
                            return nil
                        }
                        if matches.count == 1, let note = matches.first { open(note) }
                    }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)

            let rootName = vault.linkedVaultName ?? "Shelter"
            dropArea(.folder(""), content: Text(rootName).font(theme.controlFont).lineLimit(1)
                .foregroundStyle(RemileStyle.secondaryInk)
                .frame(maxWidth: .infinity, minHeight: RemileControl.toolHit, alignment: .leading)
                .padding(.horizontal, 4)
                .accessibilityLabel(vault.linkedVaultName == nil ? "Shelter folder" : "Obsidian vault, \(rootName)"))
                .padding(.horizontal, 8).padding(.bottom, 4)
            if rows.isEmpty, !vault.busy, !filter.isEmpty {
                Text("No matching notes").font(theme.controlFont)
                    .foregroundStyle(RemileStyle.secondaryInk).padding(10)
            }
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if let nameEdit, nameEdit.insertionParent == "" {
                            nameRow(nameEdit, depth: 0).id(nameRowID)
                        }
                        ForEach(rows) { row in
                            switch row.item {
                            case .folder(let path, let expanded):
                                if nameEdit == .renameFolder(path) {
                                    nameRow(.renameFolder(path), depth: row.depth).id(nameRowID)
                                } else {
                                    folderRow(path, depth: row.depth, expanded: expanded, filtered: !filter.isEmpty)
                                }
                                if let nameEdit, nameEdit.insertionParent == path {
                                    nameRow(nameEdit, depth: row.depth + 1).id(nameRowID)
                                }
                            case .note(let note):
                                if nameEdit == .renameNote(note.url) {
                                    nameRow(.renameNote(note.url), depth: row.depth).id(nameRowID)
                                } else {
                                    noteRow(note, depth: row.depth)
                                }
                            }
                        }
                    }.padding(.horizontal, 8)
                }
                .task(id: nameEdit) {
                    guard let nameEdit else { return }
                    if let parent = nameEdit.insertionParent, !parent.isEmpty {
                        scroll.scrollTo("folder:" + parent, anchor: .center)
                        await Task.yield()
                    }
                    guard !Task.isCancelled else { return }
                    scroll.scrollTo(nameRowID, anchor: .center)
                }
            }
            if let error = vault.error, nameError == nil, moveItems == nil, trashItems == nil {
                Text(error).font(theme.controlFont).foregroundStyle(RemileStyle.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            let targeted = dropTarget == .trash
            dropArea(.trash, content: SymbolLabel(targeted ? "Move to Trash" : "Drop to Trash", systemImage: "trash")
                .font(theme.controlFont).foregroundStyle(targeted ? theme.accent : theme.secondaryInk)
                .frame(maxWidth: .infinity, minHeight: RemileControl.toolHit)
                .accessibilityLabel("Drop items to Trash"))
                .padding(.horizontal, 8)
            EditorSidebarFooter(title: "Settings", showsArtwork: showsArtwork) { showsSettings = true }
        }
        .background(theme.pane)
        .foregroundStyle(RemileStyle.ink)
        .accessibilityElement(children: .contain).accessibilityLabel("Notes")
    }

    private func revealFolder(of url: URL) {
        expandedFolders.formUnion(ShelterTree.parents(of: vault.relativeFolder(of: url)))
    }

    private let nameRowID = "shelter.name-editor"
    private var currentFolder: String {
        Self.creationFolder(selection: selection, items: vault.items(withIDs: selection ?? []),
                            fallback: selectedURL.map { vault.relativeFolder(of: $0) } ?? "")
    }

    static func creationFolder(selection: Set<String>?, items: [ShelterVault.Item], fallback: String) -> String {
        if let selection, selection.count == 1, let item = items.first, selection.contains(item.id) {
            switch item {
            case .folder(let path): return path
            case .note(let note): return note.folder
            }
        }
        return fallback
    }

    private func beginNewNote() { beginNameEdit(.newNote(currentFolder), in: currentFolder) }

    private func beginNameEdit(_ edit: NameEdit, in parent: String, initial: String = "") {
        guard !vault.busy else { return }
        if nameEdit == edit { editingName = true; return }
        searching = false
        query = ""
        expandedFolders.formUnion(ShelterTree.parents(of: parent))
        showsDockedNotes = true
        name = initial
        nameError = nil
        nameEdit = edit
        editingName = true
    }

    private func cancelNameEdit() {
        editingName = false
        nameEdit = nil
        nameError = nil
    }

    private func closeNotes() {
        cancelNameEdit()
        searching = false
        compactNotes = false
    }

    private func submitName(_ edit: NameEdit) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !vault.busy, !title.isEmpty else { return }
        nameError = nil
        let finish: (String?) -> Void = { error in
            guard nameEdit == edit else { return }
            if let error { nameError = error; editingName = true }
            else { cancelNameEdit() }
        }
        switch edit {
        case .newNote(let parent): vault.create(in: parent, named: title, completion: finish)
        case .newFolder(let parent): vault.createFolder(title, under: parent, completion: finish)
        case .renameNote(let url):
            guard let note = vault.notes.first(where: { $0.url == url }) else { nameError = "This note was moved or removed."; return }
            vault.rename(note, to: title, completion: finish)
        case .renameFolder(let path):
            vault.renameFolder(path, to: title) { error in
                if error == nil {
                    let parent = (path as NSString).deletingLastPathComponent
                    let renamed = parent.isEmpty ? title : parent + "/" + title
                    expandedFolders = Set(expandedFolders.map { folder in
                        folder == path || folder.hasPrefix(path + "/") ? renamed + folder.dropFirst(path.count) : folder
                    })
                }
                finish(error)
            }
        }
    }

    private func nameRow(_ edit: NameEdit, depth: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: RemileControl.spacing) {
                TextField(edit.label, text: $name)
                    .textFieldStyle(.plain).font(theme.controlFont)
                    .padding(.horizontal, 6).frame(minHeight: 25)
                    .background(theme.field, in: RoundedRectangle(cornerRadius: theme.controlRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: theme.controlRadius)
                            .strokeBorder(nameError != nil ? RemileStyle.warning : RemileStyle.accent)
                            .allowsHitTesting(false)
                    }
                    .focused($editingName)
                    .accessibilityIdentifier(nameRowID)
                    .background(InlineEditBoundary {
                        if workspaceForeground, nameEdit == edit, !vault.isOperating { cancelNameEdit() }
                    })
                    .onSubmit { submitName(edit) }
                    .onExitCommand { if !vault.isOperating { cancelNameEdit() } }
                    .disabled(vault.isOperating)
                    .task(id: vault.isOperating) {
                        if !vault.isOperating { editingName = true }
                    }
            }.frame(minHeight: RemileControl.toolHit)
            if let nameError {
                Text(nameError).font(RemileType.caption).foregroundStyle(RemileStyle.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 25 + CGFloat(min(depth, 8)) * 13)
        .padding(.trailing, 8)
    }

    private func folderRow(_ path: String, depth: Int, expanded: Bool, filtered: Bool) -> some View {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        let item = ShelterVault.Item.folder(path)
        let selected = selectedIDs.contains(item.id)
        let row = Button {
            cancelNameEdit()
            if extendSelection(item) { return }
            selection = [item.id]
            guard !filtered else { return }
            if expanded { expandedFolders.remove(path) }
            else { expandedFolders.insert(path) }
        } label: {
            HStack(spacing: 5) {
                SymbolIcon(systemName: expanded ? "chevron.down" : "chevron.right", slot: 14, pointSize: 10)
                    .accessibilityHidden(true)
                Text(name).font(theme.controlFont.weight(.medium)).lineLimit(1)
                    .foregroundStyle(RemileStyle.ink)
                Spacer(minLength: 0)
            }
            .foregroundStyle(RemileStyle.secondaryInk)
            .padding(.leading, 6 + CGFloat(min(depth, 8)) * 13)
            .padding(.trailing, 8)
            .frame(minHeight: RemileControl.toolHit)
            .background { if selected { selectedBackground } }
            .contentShape(Rectangle())
            .modifier(RemilePointerFeedback())
        }
        .buttonStyle(RemilePressStyle())
        .disabled(vault.busy)
        .accessibilityLabel(name)
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .remileHelp(path)
        .contextMenu {
            Button("New note") { beginNameEdit(.newNote(path), in: path) }.disabled(vault.busy)
            Button("New folder") { beginNameEdit(.newFolder(path), in: path) }.disabled(vault.busy)
            Button("Rename") {
                beginNameEdit(.renameFolder(path), in: (path as NSString).deletingLastPathComponent, initial: name)
            }.disabled(vault.busy)
            fileActions(item)
        }
        return dropArea(.folder(path), content: row.onDrag { drag(item) } preview: { dragPreview(item, symbol: "folder") })
    }

    private func noteRow(_ note: ShelterNote, depth: Int) -> some View {
        let item = ShelterVault.Item.note(note)
        let selected = selectedIDs.contains(item.id)
        return Button {
            if !extendSelection(item) { open(note) }
        } label: {
            HStack(spacing: RemileControl.spacing) {
                Text(note.title).font(RemileType.entryTitle.weight(selected ? .semibold : .regular))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.leading, 25 + CGFloat(min(depth, 8)) * 13)
            .padding(.trailing, 8)
            .frame(minHeight: RemileControl.toolHit)
            .background { if selected { selectedBackground } }
            .contentShape(Rectangle())
            .modifier(RemilePointerFeedback())
        }
        .buttonStyle(RemilePressStyle())
        .disabled(vault.busy)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .remileHelp(note.folder.isEmpty ? note.title : note.folder + "/" + note.title)
        .onDrag { drag(item) } preview: { dragPreview(item, symbol: "doc.text") }
        .contextMenu {
            Button("Rename") { beginNameEdit(.renameNote(note.url), in: note.folder, initial: note.title) }
                .disabled(vault.busy)
            fileActions(.note(note))
        }
    }

    private var selectedBackground: some View {
        let shape = RoundedRectangle(cornerRadius: theme.controlRadius)
        return shape.fill(theme.accent.opacity(theme == .retro ? 0.13 : 0.16))
            .overlay { if theme == .retro { shape.strokeBorder(theme.ink.opacity(0.36)) } }
    }

    private var selectedIDs: Set<String> {
        selection ?? Set(selectedURL.map { [$0.path] } ?? [])
    }

    private func extendSelection(_ item: ShelterVault.Item) -> Bool {
        guard (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.command) else { return false }
        cancelNameEdit()
        var ids = selectedIDs
        if !ids.insert(item.id).inserted { ids.remove(item.id) }
        selection = ids
        return true
    }

    private func selectedItems(startingAt item: ShelterVault.Item) -> [ShelterVault.Item] {
        let ids = selectedIDs
        return ids.contains(item.id) && ids.count > 1 ? vault.items(withIDs: ids) : [item]
    }

    private func dragPreview(_ item: ShelterVault.Item, symbol: String) -> some View {
        let count = selectedItems(startingAt: item).count
        let shape = RoundedRectangle(cornerRadius: theme.controlRadius)
        return SymbolLabel(count == 1 ? item.name : "\(count) items", systemImage: symbol)
            .font(theme.controlFont).foregroundStyle(theme.ink)
            .padding(.horizontal, 12).frame(height: RemileControl.toolHit)
            .background {
                if count > 1 {
                    shape.fill(theme.pane).strokeBorder(theme.accent.opacity(0.5))
                        .offset(x: 4, y: 4)
                }
                shape.fill(theme.field).strokeBorder(theme.accent)
            }
            .padding(.trailing, count > 1 ? 4 : 0).padding(.bottom, count > 1 ? 4 : 0)
    }

    private func drag(_ item: ShelterVault.Item) -> NSItemProvider {
        let provider = NSItemProvider()
        guard !vault.busy else { return provider }
        let token = Data(UUID().uuidString.utf8)
        draggedItems = (selectedItems(startingAt: item), vault.folder, token)
        dropTarget = nil
        provider.registerDataRepresentation(forTypeIdentifier: Self.dragType.identifier, visibility: .ownProcess) { complete in
            complete(token, nil)
            return nil
        }
        return provider
    }

    private func dropArea<Content: View>(_ target: DropTarget, content: Content) -> some View {
        let targeted = dropTarget == target
        let shape = RoundedRectangle(cornerRadius: theme.controlRadius)
        return content
            .background { if targeted { shape.fill(theme.accent.opacity(0.14)) } }
            .overlay { if targeted { shape.strokeBorder(theme.accent).allowsHitTesting(false) } }
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : RemileMotion.feedback, value: targeted)
            .onDrop(of: [Self.dragType], isTargeted: Binding(get: { targeted }, set: { entered in
                if entered, acceptsDrop(target) {
                    dropTarget = target
                } else if dropTarget == target {
                    dropTarget = nil
                }
            })) { providers in
                guard acceptsDrop(target), let drag = draggedItems,
                      providers.count == 1, let provider = providers.first else { return false }
                provider.loadDataRepresentation(forTypeIdentifier: Self.dragType.identifier) { token, _ in
                    Task { @MainActor in
                        guard token == drag.token, draggedItems?.token == token, acceptsDrop(target) else { return }
                        draggedItems = nil
                        dropTarget = nil
                        cancelNameEdit()
                        switch target {
                        case .folder(let path):
                            vault.move(drag.items, into: path) { error in
                                if error == nil {
                                    selection = nil
                                    expandedFolders.formUnion(ShelterTree.parents(of: path))
                                }
                            }
                        case .trash:
                            confirmTrash(drag.items)
                        }
                    }
                }
                return true
            }
    }

    private func acceptsDrop(_ target: DropTarget) -> Bool {
        guard !vault.busy, let drag = draggedItems, drag.root == vault.folder, !drag.items.isEmpty else { return false }
        if case .folder(let path) = target { return drag.items.allSatisfy { $0.accepts(path) } }
        return true
    }

    private func beginMove(_ item: ShelterVault.Item) {
        cancelNameEdit()
        let items = selectedItems(startingAt: item)
        let folders = moveDestinations(items)
        guard let first = folders.first else { return }
        destination = first
        destinationQuery = ""
        fileActionError = nil
        moveItems = items
    }

    private func moveDestinations(_ items: [ShelterVault.Item]) -> [String] {
        ([""] + vault.tree.folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
            .filter { folder in items.allSatisfy { $0.accepts(folder) } }
    }

    private func moveDialog(_ items: [ShelterVault.Item], viewport: CGSize) -> some View {
        let folders = moveDestinations(items)
        let query = destinationQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = folders.filter { query.isEmpty || ($0.isEmpty ? "Shelter" : $0).localizedCaseInsensitiveContains(query) }
        return VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle("Move \(itemSummary(items))")
                Spacer(minLength: RemileControl.spacing)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Destination").font(RemileType.callout.weight(.semibold))
                if folders.count > 6 {
                    WorkspaceQueryField(hasQuery: !destinationQuery.isEmpty, isFocused: destinationSearching, minimumWidth: 0,
                                        clear: { destinationQuery = "" }) {
                        TextField("Find a folder", text: $destinationQuery).focused($destinationSearching)
                    }
                }
                if filtered.isEmpty {
                    RemileEmptyState("No matching folders").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(filtered, id: \.self) { folder in
                                let selected = folder == destination
                                Button { destination = folder } label: {
                                    HStack(spacing: 10) {
                                        Circle().strokeBorder(selected ? theme.accent : theme.secondaryInk, lineWidth: 1.5)
                                            .background { if selected { Circle().fill(theme.accent).padding(4) } }
                                            .frame(width: 14, height: 14).accessibilityHidden(true)
                                        Text(folder.isEmpty ? "Shelter" : folder)
                                            .font(theme.controlFont.weight(selected ? .semibold : .regular))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }.padding(.horizontal, 10).padding(.vertical, 8).contentShape(Rectangle())
                                        .background(selected ? theme.accent.opacity(0.13) : Color.clear,
                                                    in: RoundedRectangle(cornerRadius: theme.controlRadius))
                                }.buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                    }.frame(maxHeight: .infinity)
                }
            }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            RemileActionBar {
                VStack(alignment: .leading, spacing: 4) {
                    Text("To: \(destination.isEmpty ? "Shelter" : destination)")
                        .foregroundStyle(theme.secondaryInk)
                    if let fileActionError { Text(fileActionError).foregroundStyle(RemileStyle.warning) }
                }.font(RemileType.caption).fixedSize(horizontal: false, vertical: true)
            } actions: {
                Button("Cancel") { moveItems = nil }.keyboardShortcut(.cancelAction)
                    .buttonStyle(RemileActionStyle(emphasis: .quiet))
                Button("Move") {
                    let target = destination
                    vault.move(items, into: target) { error in
                        fileActionError = error
                        if error == nil {
                            expandedFolders.formUnion(ShelterTree.parents(of: target))
                            selection = nil
                            moveItems = nil
                        }
                    }
                }.buttonStyle(RemileActionStyle(emphasis: .primary)).keyboardShortcut(.defaultAction)
                    .disabled(!folders.contains(destination))
            }
        }.frame(width: RemileDialogSize.decision.width(in: viewport.width),
                height: RemileDialogSize.decision.height(410, in: viewport.height))
            .background(theme.canvas).disabled(vault.busy)
    }

    private func itemSummary(_ items: [ShelterVault.Item]) -> String {
        items.count == 1 ? "“\(items[0].name)”" : "\(items.count) items"
    }

    private func confirmTrash(_ items: [ShelterVault.Item]) {
        cancelNameEdit()
        fileActionError = nil
        trashItems = items
    }

    private func trashDialog(_ items: [ShelterVault.Item], width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            RemileDialogTitle("Move \(itemSummary(items)) to Trash?")
            if items.contains(where: { if case .folder = $0 { return true }; return false }) {
                Text("Selected folders and their contents will move to the Trash.")
            }
            if let fileActionError { Text(fileActionError).font(RemileType.caption).foregroundStyle(RemileStyle.warning) }
            RemileActionRow {
                if fileActionError != nil {
                    Button("Show in Finder") { vault.showInFinder(items) }
                }
                Button("Cancel") { trashItems = nil }.keyboardShortcut(.cancelAction)
                Button("Move to Trash", role: .destructive) {
                    vault.trash(items) { error in
                        fileActionError = error
                        if error == nil { selection = nil; trashItems = nil }
                        else {
                            let remaining = vault.items(withIDs: Set(items.map(\.id)))
                            if remaining.isEmpty { selection = nil; trashItems = nil }
                            else { trashItems = remaining }
                        }
                    }
                }
            }
        }.buttonStyle(RemileActionStyle()).padding(18).frame(width: RemileDialogSize.decision.width(in: width))
            .background(theme.canvas).disabled(vault.busy)
    }

    @ViewBuilder private func fileActions(_ item: ShelterVault.Item) -> some View {
        let items = selectedItems(startingAt: item)
        Button("Move…") { beginMove(item) }.disabled(vault.busy || moveDestinations(items).isEmpty)
        Divider()
        Button("Move to Trash…", role: .destructive) { confirmTrash(items) }.disabled(vault.busy)
    }

    private func open(_ note: ShelterNote) {
        cancelNameEdit()
        searching = false
        compactNotes = false
        selection = nil
        if selectedURL != note.url { vault.open(note) }
    }

    private func writingSurface(notesToggle: ShelterNotesToggle) -> some View {
        VStack(spacing: 0) {
            if let url = selectedURL {
                noteEditor(url, notesToggle: notesToggle)
            } else {
                emptyEditor(notesToggle: notesToggle)
            }
            if !notesToggle.isPresented, moveItems == nil, trashItems == nil, let error = vault.error { problem(error) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func noteEditor(_ url: URL, notesToggle: ShelterNotesToggle) -> some View {
        let focusOnOpen: (() -> Void)? = vault.newNoteFocus == url ? { vault.clearNewNoteFocus() } : nil
        return ShelterNoteEditor(reader: vault.reader, url: url, notesToggle: notesToggle, focusOnOpen: focusOnOpen,
                                 showSettings: { showsSettings = true })
            .id(url)
    }

    private func emptyEditor(notesToggle: ShelterNotesToggle) -> some View {
        VStack(spacing: 0) {
            HStack {
                notesToggle
                Spacer()
            }
            .buttonStyle(RemileToolStyle()).padding(.horizontal, DocumentTabMetrics.inset)
            .frame(height: DocumentTabMetrics.height).background(theme.toolbar)
            WorkspaceRule()
            VStack(spacing: 16) {
                if vault.busy {
                    RemileProgress().controlSize(.small).accessibilityLabel("Opening notes")
                } else if vault.error == nil {
                    Text(vault.notes.isEmpty ? "No notes yet" : "Select a note")
                        .font(.system(size: 28, weight: .medium, design: .serif))
                    if vault.notes.isEmpty {
                        Button("New note", action: beginNewNote)
                            .buttonStyle(RemileActionStyle(emphasis: .primary))
                    } else if !notesToggle.isPresented {
                        Button("Show notes", action: notesToggle.action)
                            .buttonStyle(RemileActionStyle(emphasis: .primary))
                    }
                }
            }
            .foregroundStyle(RemileStyle.ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func problem(_ error: String) -> some View {
        VStack(spacing: 0) {
            WorkspaceRule()
            Text(error).font(theme.controlFont).foregroundStyle(RemileStyle.warning)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 6).background(theme.toolbar)
        }
    }
}

struct ShelterNotesToggle: View {
    let isPresented: Bool
    let action: () -> Void

    var body: some View {
        let title = isPresented ? "Hide notes" : "Show notes"
        Button(action: action) { SymbolIcon(systemName: "sidebar.left") }
            .accessibilityLabel(title).accessibilityValue(isPresented ? "Expanded" : "Collapsed")
            .remileHelp(title)
    }
}

private struct ShelterNoteEditor: View {
    @ObservedObject var reader: ReadingSession
    let url: URL
    let notesToggle: ShelterNotesToggle
    let focusOnOpen: (() -> Void)?
    let showSettings: () -> Void

    var body: some View {
        MarkdownWorkspace(source: source, mode: .edit, fileURL: url, session: reader,
                          title: url.deletingPathExtension().lastPathComponent,
                          notesToggle: notesToggle, focusOnOpen: focusOnOpen, liveFormatting: true,
                          showWorkspaceSettings: showSettings)
    }

    private var source: Binding<String> {
        Binding {
            guard case .markdown(let source) = reader.document.content else { return "" }
            return source
        } set: { source in
            reader.document.content = .markdown(source)
        }
    }
}
