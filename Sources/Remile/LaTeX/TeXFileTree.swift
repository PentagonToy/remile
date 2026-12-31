import SwiftUI
import AppKit

private extension TeXProject.NewItemDraft {
    var rowKey: String {
        switch kind {
        case .rename(let path): "file:" + path
        case .renameCollection(let id, _): id.uuidString
        default: "creation:" + id.uuidString
        }
    }

    var parentRowKey: String? {
        switch kind {
        case .file(_, let collection?): collection.uuidString
        case .file(let folder, nil), .folder(let folder): folder.isEmpty ? nil : "file:" + folder
        case .collection(let parent): parent?.uuidString
        default: nil
        }
    }
}

/// Native selection and drag sessions; internal drags never expose a file URL to the editor.
struct TeXFileTree: NSViewRepresentable {
    @Environment(\.workspaceForeground) private var workspaceForeground
    @Environment(\.workspaceCoveredByModal) private var covered
    private var foreground: Bool { workspaceForeground && !covered }
    @ObservedObject var project: TeXProject
    var showCollections = false
    var filter = ""
    func makeCoordinator() -> Coordinator { Coordinator(project, showCollections: showCollections, filter: filter) }
    func makeNSView(context: Context) -> NSScrollView {
        let outline = Outline(); outline.headerView = nil; outline.rowHeight = 29; outline.indentationPerLevel = 14
        outline.allowsMultipleSelection = true; outline.style = .plain; outline.selectionHighlightStyle = .none; outline.backgroundColor = .clear
        let column = NSTableColumn(identifier: .init("files"))
        column.resizingMask = .autoresizingMask
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.delegate = context.coordinator; outline.dataSource = context.coordinator
        outline.target = context.coordinator
        outline.action = #selector(Coordinator.openClickedFile(_:))
        outline.doubleAction = #selector(Coordinator.activateClickedRow(_:))
        outline.activateSelection = { [weak coordinator = context.coordinator] in coordinator?.activateSelection() }
        outline.contextMenuAtRow = { [weak coordinator = context.coordinator] in coordinator?.contextMenu(at: $0) }
        outline.registerForDraggedTypes([Coordinator.type, .fileURL]); outline.setDraggingSourceOperationMask(.move, forLocal: true)
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.drawsBackground = false; scroll.documentView = outline
        context.coordinator.outline = outline
        context.coordinator.setForeground(foreground)
        context.coordinator.reload()
        return scroll
    }
    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.project = project
        context.coordinator.showCollections = showCollections
        context.coordinator.filter = filter
        context.coordinator.setForeground(foreground)
        context.coordinator.reload()
    }
    static func dismantleNSView(_ view: NSScrollView, coordinator: Coordinator) { coordinator.setForeground(false) }
    private final class Outline: NSOutlineView {
        var activateSelection: (() -> Void)?
        var contextMenuAtRow: ((Int) -> NSMenu?)?

        override func menu(for event: NSEvent) -> NSMenu? {
            contextMenuAtRow?(row(at: convert(event.locationInWindow, from: nil)))
        }

        override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
            let frame = super.frameOfCell(atColumn: column, row: row)
            guard let node = item(atRow: row) as? Node, level(forRow: row) == 0,
                  !node.folder, node.group == nil else { return frame }
            // Top-level files can use the space reserved for a disclosure triangle.
            let leading = rect(ofRow: row).minX + 3
            return NSRect(x: leading, y: frame.minY, width: max(0, frame.maxX - leading), height: frame.height)
        }

        override func keyDown(with event: NSEvent) {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if (event.keyCode == 36 || event.keyCode == 76), modifiers.isEmpty, selectedRowIndexes.count == 1 {
                activateSelection?()
            } else {
                super.keyDown(with: event)
            }
        }
    }

    private final class Row: NSTableRowView {
        override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

        override var isSelected: Bool { didSet { needsDisplay = true } }

        override func drawBackground(in dirtyRect: NSRect) {
            super.drawBackground(in: dirtyRect)
            guard isSelected else { return }
            NSColor(RemileStyle.accent).withAlphaComponent(isEmphasized ? 0.22 : 0.13).setFill()
            var card = bounds.insetBy(dx: 0, dy: 2)
            card.size.width = min(card.width, enclosingScrollView?.contentSize.width ?? card.width)
            NSBezierPath(roundedRect: card, xRadius: 6, yRadius: 6).fill()
        }
    }

    @MainActor final class Node: NSObject {
        let key: String, title: String
        let group: UUID?
        let file: String?
        let folder: Bool
        let children: [Node]
        let creation: TeXProject.NewItemDraft?

        init(key: String, title: String, group: UUID? = nil, file: String? = nil,
             folder: Bool = false, children: [Node] = [], creation: TeXProject.NewItemDraft? = nil) {
            self.key = key; self.title = title; self.group = group; self.file = file
            self.folder = folder; self.children = children; self.creation = creation
        }
    }
    @MainActor final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate {
        static let type = NSPasteboard.PasteboardType("local.remile.tex-items")
        var showCollections: Bool
        var filter: String
        var project: TeXProject
        weak var outline: NSOutlineView?
        private var roots: [Node] = []
        private var unfilteredRoots: [Node] = []
        private var lastQuery = ""
        private struct TreeState: Equatable {
            let project: UUID
            let main: String
            let showCollections: Bool
            let files: [String]
            let folders: [String]
            let collections: [TeXCollections.Group]
            let creationID: UUID?
        }
        private var loadedTree: TreeState?
        private var reloading = false
        private var lastOpened = ""
        private var expanded = Set<String>()
        private var context: Node?
        private var nameField: (draft: TeXProject.NewItemDraft, field: NSTextField)?
        private var nameEditingScheduled = false
        private var finishingNameEdit = false
        private var foreground = true
        private let cellTooltips = NSMapTable<NSTableCellView, NSString>.weakToStrongObjects()
        init(_ project: TeXProject, showCollections: Bool, filter: String) {
            self.project = project
            self.showCollections = showCollections
            self.filter = filter
        }

        func setForeground(_ visible: Bool) {
            guard foreground != visible else { return }
            foreground = visible
            for case let cell as NSTableCellView in cellTooltips.keyEnumerator() {
                cell.toolTip = visible ? cellTooltips.object(forKey: cell).map { $0 as String } : nil
            }
            if !visible { nameField?.field.toolTip = nil }
        }

        func reload() {
            guard let outline else { return }
            if let nameField {
                if project.newItemDraft?.id == nameField.draft.id { return }
                closeNameEdit()
            }
            defer { scheduleNameEdit() }
            let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
            let creation = project.newItemDraft.flatMap { $0.isRename ? nil : $0 }
            let current = TreeState(project: project.identity, main: project.main, showCollections: showCollections,
                                    files: project.treeFiles, folders: project.treeFolders,
                                    collections: showCollections ? project.collections : [], creationID: creation?.id)
            let sourceChanged = lastOpened != project.selected
            let rebuild = current != loadedTree
            let filterChanged = query != lastQuery
            guard rebuild || filterChanged || sourceChanged else { return }

            reloading = true
            defer { reloading = false; lastOpened = project.selected }
            if !rebuild && !filterChanged {
                selectSource(in: outline)
                return
            }
            let modeChanged = current.showCollections != loadedTree?.showCollections
            lastQuery = query
            let selected = Set(outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? Node)?.key })
            if rebuild {
                loadedTree = current
                unfilteredRoots = Self.makeRoots(files: current.files, folders: current.folders, collections: current.collections,
                                                 filter: "", creation: creation)
            }
            roots = Self.filtered(unfilteredRoots, by: query)
            outline.reloadData()
            let collectionExpansion = Dictionary(current.collections.map { ($0.id, $0.expanded) }, uniquingKeysWith: { first, _ in first })
            restoreExpansion(in: outline, nodes: roots, groups: collectionExpansion, searching: !query.isEmpty)
            if sourceChanged || modeChanged || filterChanged {
                selectSource(in: outline)
            } else {
                let rows = IndexSet((0..<outline.numberOfRows).filter {
                    guard let node = outline.item(atRow: $0) as? Node else { return false }
                    return selected.contains(node.key)
                })
                outline.selectRowIndexes(rows, byExtendingSelection: false)
            }
        }

        static func makeRoots(files: [String], folders: [String], collections: [TeXCollections.Group],
                              filter: String, creation: TeXProject.NewItemDraft? = nil) -> [Node] {
            func insertingCreation(in parent: String?, children: [Node]) -> [Node] {
                guard let creation, creation.parentRowKey == parent else { return children }
                return [Node(key: creation.rowKey, title: "", creation: creation)] + children
            }

            func file(_ item: TeXFileNode) -> Node {
                let key = "file:" + item.path
                return Node(key: key, title: item.name, file: item.path, folder: item.children != nil,
                            children: insertingCreation(in: key, children: (item.children ?? []).map(file)))
            }
            let byParent = Dictionary(grouping: collections, by: \.parent)
            let available = collections.isEmpty ? Set<String>() : Set(files)
            func groups(_ parent: UUID?, ancestors: Set<UUID> = []) -> [Node] {
                (byParent[parent] ?? []).filter { !ancestors.contains($0.id) }.map { group in
                    let members = group.paths.filter(available.contains).map {
                        Node(key: "file:" + $0, title: ($0 as NSString).lastPathComponent, file: $0)
                    }
                    let key = group.id.uuidString
                    let children = groups(group.id, ancestors: ancestors.union([group.id])) + members
                    return Node(key: key, title: group.name, group: group.id,
                                children: insertingCreation(in: key, children: children))
                }
            }
            let grouped = Set(collections.flatMap(\.paths))
            let roots = insertingCreation(in: nil, children: groups(nil)
                + TeXFileNode.tree(grouped.isEmpty ? files : files.filter { !grouped.contains($0) }, folders: folders).map(file))
            return filtered(roots, by: filter)
        }

        private static func filtered(_ roots: [Node], by filter: String) -> [Node] {
            guard !filter.isEmpty else { return roots }

            func matching(_ node: Node) -> Node? {
                if node.creation != nil || node.title.localizedStandardContains(filter)
                    || node.file?.localizedStandardContains(filter) == true {
                    return node
                }
                let children = node.children.compactMap(matching)
                guard !children.isEmpty else { return nil }
                return Node(key: node.key, title: node.title, group: node.group, file: node.file,
                            folder: node.folder, children: children)
            }
            return roots.compactMap(matching)
        }

        private func restoreExpansion(in outline: NSOutlineView, nodes: [Node], groups: [UUID: Bool], searching: Bool) {
            for node in nodes where node.folder || node.group != nil {
                if searching || (node.group.flatMap { groups[$0] } ?? expanded.contains(node.key)) {
                    outline.expandItem(node)
                }
                restoreExpansion(in: outline, nodes: node.children, groups: groups, searching: searching)
            }
        }

        private func reveal(key: String, in nodes: [Node], outline: NSOutlineView) -> Node? {
            for node in nodes {
                if node.key == key { return node }
                if let target = reveal(key: key, in: node.children, outline: outline) {
                    outline.expandItem(node)
                    return target
                }
            }
            return nil
        }

        private func selectSource(in outline: NSOutlineView) {
            guard let node = reveal(key: "file:" + project.selected, in: roots, outline: outline) else { return }
            let row = outline.row(forItem: node)
            guard row >= 0 else { return }
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            outline.scrollRowToVisible(row)
        }
        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { (item as? Node)?.children.count ?? roots.count }
        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { ((item as? Node)?.children ?? roots)[index] }
        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { guard let item = item as? Node else { return false }; return item.group != nil || item.folder }
        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            Row()
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? Node else { return nil }
            let cell = NSTableCellView(), label = NSTextField(labelWithString: node.title), icon = NSImageView()
            let isMain = node.file == project.main && !node.folder
            label.textColor = isMain ? NSColor(RemileStyle.accent) : .labelColor
            label.setAccessibilityHelp(isMain ? "Main document used for compilation" : nil)
            label.font = .systemFont(ofSize: 13)
            label.usesSingleLineMode = true
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let ext = ((node.file ?? "") as NSString).pathExtension.lowercased()
            let symbol = node.creation?.symbol ?? Self.fileSymbol(for: ext)
            label.placeholderString = node.creation?.placeholder
            let artwork: SymbolIcon.Artwork? = if node.group != nil || node.folder || node.creation != nil { nil }
                else { switch ext { case "tex": .latex; case "pdf": .pdf; case "md", "markdown": .markdown; default: nil } }
            icon.image = artwork.flatMap { SymbolIcon.nativeImage(artwork: $0) }
                ?? SymbolIcon.nativeImage(systemName: node.group != nil ? "square.stack.3d.up" : node.folder ? "folder" : symbol, description: node.group != nil ? "Virtual collection" : "File")
            icon.contentTintColor = node.group != nil ? NSColor(RemileStyle.accent) : .secondaryLabelColor
            let stack = NSStackView(views: [icon, label]); stack.spacing = RemileControl.spacing; stack.translatesAutoresizingMaskIntoConstraints = false
            icon.widthAnchor.constraint(equalToConstant: RemileControl.iconSlot).isActive = true
            if isMain {
                let badge = NSTextField(labelWithString: "Main")
                badge.font = .systemFont(ofSize: 10, weight: .medium)
                badge.textColor = .secondaryLabelColor
                badge.setContentHuggingPriority(.required, for: .horizontal)
                badge.setAccessibilityElement(false)
                stack.addArrangedSubview(badge)
            }
            cell.addSubview(stack); cell.textField = label; cell.imageView = icon
            NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor), stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -5), stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            let tooltip = node.group != nil ? "Virtual collection · files stay in place" : isMain ? "Main document · " + project.main : node.file
            if let tooltip {
                cellTooltips.setObject(tooltip as NSString, forKey: cell)
                if foreground { cell.toolTip = tooltip }
            }
            return cell
        }
        static func fileSymbol(for fileExtension: String) -> String {
            switch fileExtension.lowercased() {
            case "pdf": return "doc.richtext"
            case "png", "jpg", "jpeg", "svg", "eps", "gif", "tif", "tiff": return "photo"
            case "bib": return "books.vertical"
            case "sty", "cls": return "curlybraces"
            default: return "doc.text"
            }
        }
        @objc func activateClickedRow(_ sender: NSOutlineView) {
            let modifiers = NSApp.currentEvent?.modifierFlags ?? []
            guard modifiers.intersection([.command, .control, .option, .shift]).isEmpty,
                  sender.selectedRowIndexes.count == 1 else { return }
            activate(row: sender.clickedRow)
        }

        @objc func openClickedFile(_ sender: NSOutlineView) {
            guard let event = NSApp.currentEvent,
                  event.type == .leftMouseDown || event.type == .leftMouseUp,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  sender.selectedRowIndexes.count == 1, sender.clickedRow >= 0, sender.selectedRow == sender.clickedRow,
                  let node = sender.item(atRow: sender.clickedRow) as? Node, !node.folder, node.group == nil else { return }
            activate(row: sender.clickedRow)
        }

        func activateSelection() {
            if let outline { activate(row: outline.selectedRow) }
        }

        private func activate(row: Int) {
            guard let outline, row >= 0, let node = outline.item(atRow: row) as? Node else { return }
            if node.folder || node.group != nil {
                if outline.isItemExpanded(node) { outline.collapseItem(node) }
                else { outline.expandItem(node) }
            } else if let path = node.file, project.selected != path {
                lastOpened = path
                project.selected = path
            }
        }

        func outlineViewItemDidExpand(_ notification: Notification) { expansion(notification, value: true) }
        func outlineViewItemDidCollapse(_ notification: Notification) { expansion(notification, value: false) }
        private func expansion(_ notification: Notification, value: Bool) {
            guard !reloading, loadedTree != nil, lastQuery.isEmpty, let node = notification.userInfo?["NSObject"] as? Node else { return }
            if value { expanded.insert(node.key) } else { expanded.remove(node.key) }
            if let id = node.group, let index = project.collections.firstIndex(where: { $0.id == id }), project.collections[index].expanded != value {
                var groups = project.collections; groups[index].expanded = value; project.setCollectionExpansion(groups)
            }
        }
        private typealias Payload = TeXFileDragPayload
        func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
            guard let node = item as? Node, node.creation == nil else { return nil }
            let selected = outlineView.selectedRowIndexes.compactMap { outlineView.item(atRow: $0) as? Node }
            let nodes = selected.contains(where: { $0.key == node.key }) ? selected : [node]
            let payload = Payload(project: project.identity, groups: nodes.compactMap(\.group), files: nodes.filter { $0.group == nil }.compactMap(\.file))
            guard let bytes = try? JSONEncoder().encode(payload) else { return nil }
            let result = NSPasteboardItem(); result.setData(bytes, forType: Self.type); return result
        }
        private func payload(_ info: NSDraggingInfo) -> Payload? {
            guard let bytes = info.draggingPasteboard.data(forType: Self.type), bytes.count < 256_000, let payload = try? JSONDecoder().decode(Payload.self, from: bytes), payload.project == project.identity else { return nil }; return payload
        }
        func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
            guard !project.compiling else { return [] }
            let node = item as? Node
            if let payload = payload(info) {
                guard node == nil || node?.group != nil || node?.folder == true else { return [] }
                if node?.folder == true || !showCollections {
                    guard payload.groups.isEmpty, !payload.files.contains(where: { node?.file == $0 || node?.file?.hasPrefix($0 + "/") == true }) else { return [] }
                } else if TeXCollections.moving(Set(payload.groups), under: node?.group, groups: project.collections) == nil { return [] }
                outlineView.setDropItem(item, dropChildIndex: NSOutlineViewDropOnItemIndex); return .move
            }
            guard info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]), node == nil || node?.folder == true else { return [] }
            return .copy
        }
        func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
            guard !project.compiling else { return false }
            let node = item as? Node
            if let payload = payload(info) {
                if node?.folder == true || !showCollections {
                    do {
                        let moves = try project.planMoves(payload.files, into: node?.file ?? "")
                        _ = project.moveFiles(moves)
                    } catch { project.message = error.localizedDescription; return false }
                } else {
                    guard let groups = TeXCollections.moving(Set(payload.groups), under: node?.group, groups: project.collections) else { return false }
                    let paths = TeXFileSystem.expandedFiles(payload.files, in: project.treeFiles)
                    project.updateCollections(TeXCollections.assigning(paths, to: node?.group, groups: groups, allowed: Set(project.treeFiles)))
                }
                reload(); return true
            }
            guard let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
            let folder = node?.file ?? ""
            Task { await project.drop(urls, into: folder) }
            return true
        }
        func contextMenu(at row: Int) -> NSMenu? {
            guard let outline else { return nil }
            let node = row >= 0 ? outline.item(atRow: row) as? Node : nil
            context = node
            let menu = NSMenu()
            func add(_ title: String, _ selector: Selector, toolTip: String? = nil) {
                let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
                item.target = self
                item.toolTip = toolTip
                menu.addItem(item)
            }
            guard let node else {
                add("New file", #selector(newFile)); add("New folder", #selector(newFolder)); add("New collection", #selector(newCollection)); return menu
            }
            if node.group != nil {
                add("New file", #selector(newFile))
                add("Add files…", #selector(addFiles)); add("New collection inside", #selector(newCollection))
                add("Rename", #selector(beginRename)); menu.addItem(.separator()); add("Remove collection", #selector(removeGroup))
            } else if let path = node.file {
                if node.folder {
                    add("New file", #selector(newFile)); add("New folder", #selector(newFolder))
                    menu.addItem(.separator())
                }
                add("Rename", #selector(beginRename))
                add("Copy path", #selector(copyPath), toolTip: "Omits .tex for \\input. Image and PDF extensions stay.")
                if !node.folder {
                    add("Download…", #selector(downloadFile))
                    if project.canReplaceAttachment(path) { add("Replace file…", #selector(replaceFile)) }
                    if mainDocumentCandidate != nil {
                        menu.addItem(.separator())
                        add("Set as main document", #selector(setMainDocument))
                    }
                    menu.addItem(.separator())
                    add("Duplicate", #selector(duplicateFiles))
                }
                if !project.collections.isEmpty {
                    let paths = Set(collectionPaths)
                    let submenu = NSMenu()
                    for group in project.collections where !paths.isSubset(of: Set(group.paths)) {
                        let item = NSMenuItem(title: group.name, action: #selector(moveFiles(_:)), keyEquivalent: "")
                        item.target = self; item.representedObject = group.id.uuidString; submenu.addItem(item)
                    }
                    if project.collections.contains(where: { !paths.isDisjoint(with: $0.paths) }) {
                        let ungroup = NSMenuItem(title: "Ungrouped files", action: #selector(moveFiles(_:)), keyEquivalent: "")
                        ungroup.target = self; submenu.addItem(ungroup)
                    }
                    if !submenu.items.isEmpty {
                        let item = NSMenuItem(title: "Move to collection", action: nil, keyEquivalent: "")
                        item.submenu = submenu; menu.addItem(item)
                    }
                }
                if path != project.main { menu.addItem(.separator()); add("Move to Trash", #selector(trashFile)) }
            }
            return menu
        }

        private var selectedNodes: [Node] {
            guard let outline else { return [] }; let selected = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? Node }
            return selected.contains(where: { $0.key == context?.key }) ? selected : context.map { [$0] } ?? []
        }
        private var selectedPaths: [String] { selectedNodes.compactMap(\.file) }
        private var collectionPaths: [String] {
            let nodes = selectedNodes
            let paths = nodes.compactMap(\.file)
            guard nodes.contains(where: \.folder) else { return paths }
            return TeXFileSystem.expandedFiles(paths, in: project.treeFiles)
        }
        private var mainDocumentCandidate: String? {
            guard !project.compiling, let path = context?.file, path != project.main,
                  (path as NSString).pathExtension.lowercased() == "tex",
                  project.buffers[path] != nil else { return nil }
            return path
        }

        @objc private func setMainDocument() {
            if let path = mainDocumentCandidate { project.chooseMain(path) }
        }

        @objc private func newFile() {
            let parent = context?.folder == true ? context?.file ?? "" : ((context?.file ?? "") as NSString).deletingLastPathComponent
            let collection = context?.group
            DispatchQueue.main.async { [weak self] in self?.project.newFile(in: parent, collection: collection) }
        }
        @objc private func newFolder() {
            let parent = context?.folder == true ? context?.file ?? "" : ((context?.file ?? "") as NSString).deletingLastPathComponent
            DispatchQueue.main.async { [weak self] in self?.project.newFolder(in: parent) }
        }
        @objc private func newCollection() {
            let parent = context?.group
            DispatchQueue.main.async { [weak self] in self?.project.addCollection(parent: parent) }
        }
        @objc private func copyPath() { let paths = selectedPaths.map(TeXFileSystem.reference); NSPasteboard.general.clearContents(); NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string) }
        @objc private func duplicateFiles() { project.duplicate(selectedPaths) }
        @objc private func addFiles() { if let id = context?.group { project.chooseCollectionFiles(id) } }
            @objc private func removeGroup() { if let id = context?.group { project.updateCollections(TeXCollections.removing(id, groups: project.collections)) } }
        @objc private func moveFiles(_ sender: NSMenuItem) {
            let destination = (sender.representedObject as? String).flatMap(UUID.init(uuidString:))
            project.updateCollections(TeXCollections.assigning(collectionPaths, to: destination, groups: project.collections, allowed: Set(project.treeFiles)))
        }
        @objc private func beginRename() {
            guard !project.compiling, let node = context else { return }
            project.newItemError = nil
            if let id = node.group { project.newItemDraft = .init(kind: .renameCollection(id, node.title)) }
            else if let path = node.file { project.newItemDraft = .init(kind: .rename(path)) }
            scheduleNameEdit()
        }
        private func scheduleNameEdit() {
            guard foreground, !nameEditingScheduled, project.newItemDraft != nil else { return }
            nameEditingScheduled = true
            // End menu tracking and complete the outline layout before taking focus.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.nameEditingScheduled = false
                self.focusNameEdit()
            }
        }
        private func focusNameEdit() {
            guard foreground, nameField == nil, let outline, outline.window != nil,
                  let draft = project.newItemDraft else { return }
            guard let node = reveal(key: draft.rowKey, in: roots, outline: outline) else { return }
            let row = outline.row(forItem: node)
            guard row >= 0 else { return }
            outline.scrollRowToVisible(row)
            guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView,
                  let field = cell.textField else { return }
            nameField = (draft, field)
            field.delegate = self
            field.setAccessibilityLabel(draft.isRename ? "New name" : draft.placeholder)
            field.isEditable = true
            field.isSelectable = true
            field.drawsBackground = true
            field.backgroundColor = .textBackgroundColor
            field.selectText(nil)
            if draft.isRename, node.group == nil, !node.folder, let editor = field.currentEditor() {
                let name = field.stringValue as NSString
                let stem = name.deletingPathExtension as NSString
                editor.selectedRange = NSRange(location: 0, length: stem.length)
            }
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard let nameField, control === nameField.field else { return false }
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                finishNameEdit(textView.string, returnFocus: true)
            case #selector(NSResponder.cancelOperation(_:)):
                project.cancelNewItem()
                closeNameEdit(returnFocus: true)
                reload()
            default: return false
            }
            return true
        }
        func controlTextDidEndEditing(_ notification: Notification) {
            guard !finishingNameEdit, let nameField, notification.object as? NSTextField === nameField.field else { return }
            if nameField.draft.isRename {
                finishNameEdit(nameField.field.stringValue, returnFocus: false)
            } else {
                project.cancelNewItem()
                closeNameEdit()
                reload()
            }
        }
        private func finishNameEdit(_ name: String, returnFocus: Bool) {
            guard !finishingNameEdit, let nameField, project.newItemDraft?.id == nameField.draft.id else { return }
            finishingNameEdit = true
            defer { finishingNameEdit = false }
            guard project.finishNewItem(name) else {
                nameField.field.toolTip = foreground ? project.newItemError : nil
                project.message = project.newItemError
                if !returnFocus {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, foreground else { return }
                        self.nameField?.field.selectText(nil)
                    }
                }
                return
            }
            if case .rename(let path) = nameField.draft.kind {
                let oldKey = "file:" + path
                let parent = (path as NSString).deletingLastPathComponent
                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let newKey = "file:" + (parent.isEmpty ? name : parent + "/" + name)
                if !name.isEmpty && oldKey != newKey {
                    expanded = Set(expanded.map { key in
                        key == oldKey || key.hasPrefix(oldKey + "/") ? newKey + key.dropFirst(oldKey.count) : key
                    })
                }
            }
            closeNameEdit(returnFocus: returnFocus)
            reload()
        }
        private func closeNameEdit(returnFocus: Bool = false) {
            guard let rename = nameField else { return }
            nameField = nil
            rename.field.delegate = nil
            if returnFocus, let outline { outline.window?.makeFirstResponder(outline) }
            else { rename.field.abortEditing() }
            rename.field.isEditable = false
            rename.field.isSelectable = false
            rename.field.drawsBackground = false
            rename.field.toolTip = nil
            rename.field.setAccessibilityLabel(nil)
            rename.field.stringValue = rename.draft.initialName
        }

        @objc private func replaceFile() {
            guard let path = context?.file else { return }
            let panel = NSOpenPanel()
            panel.canChooseDirectories = false
            panel.prompt = "Replace"
            guard panel.runModal() == .OK, let source = panel.url else { return }
            do { try project.replaceAttachment(path, with: source) }
            catch { project.message = error.localizedDescription }
        }

        @objc private func downloadFile() {
            guard let path = context?.file else { return }
            let panel = NSSavePanel(); panel.nameFieldStringValue = (path as NSString).lastPathComponent
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            do {
                let source = try TeXFileSystem.url(path, root: project.root)
                guard source.standardizedFileURL != destination.standardizedFileURL else { return }
                let data = try project.buffers[path].map { Data($0.utf8) } ?? Data(contentsOf: source)
                try data.write(to: destination, options: .atomic)
            } catch { project.message = "Download failed: " + error.localizedDescription }
        }
        @objc private func trashFile() { project.trash(selectedPaths) }
    }
}

private struct TeXFileDragPayload: Codable {
    let project: UUID
    let groups: [UUID]
    let files: [String]
}

struct TeXFileTrashTarget: NSViewRepresentable {
    @ObservedObject var project: TeXProject
    func makeNSView(context: Context) -> TeXTrashDropView { TeXTrashDropView(project: project) }
    func updateNSView(_ view: TeXTrashDropView, context: Context) { view.project = project; view.needsDisplay = true }
}

final class TeXTrashDropView: NSView {
    var project: TeXProject
    private var targeted = false { didSet { needsDisplay = true } }
    init(project: TeXProject) {
        self.project = project; super.init(frame: .zero)
        registerForDraggedTypes([TeXFileTree.Coordinator.type])
        toolTip = "Drop project files here to move them to Trash"
        setAccessibilityElement(true); setAccessibilityLabel("Drop files to Trash")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private func paths(_ info: NSDraggingInfo) -> [String]? {
        guard !project.overleafEditingLocked, !project.compiling,
              let data = info.draggingPasteboard.data(forType: TeXFileTree.Coordinator.type), data.count < 256_000,
              let payload = try? JSONDecoder().decode(TeXFileDragPayload.self, from: data), payload.project == project.identity,
              payload.groups.isEmpty, !payload.files.isEmpty,
              payload.files.allSatisfy({ project.treeFiles.contains($0) || project.treeFolders.contains($0) }),
              !payload.files.contains(where: { project.main == $0 || project.main.hasPrefix($0 + "/") }) else { return nil }
        return TeXFileSystem.topLevel(payload.files)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { targeted = paths(sender) != nil; return targeted ? .move : [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { targeted = false }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { paths(sender) != nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let paths = paths(sender) else { targeted = false; return false }
        targeted = false
        // Finish AppKit's drag session before opening the existing confirmation sheet.
        let targetProject = project
        DispatchQueue.main.async { targetProject.trash(paths) }
        return true
    }
    override func draw(_ dirtyRect: NSRect) {
        let colour = targeted ? NSColor(RemileStyle.accent) : NSColor.secondaryLabelColor
        if targeted { colour.withAlphaComponent(0.1).setFill(); NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 3), xRadius: 6, yRadius: 6).fill() }
        let text = "Drop to Trash" as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: colour]
        let size = text.size(withAttributes: attributes), width = size.width + 22
        let x = (bounds.width - width) / 2
        let baseIcon = SymbolIcon.nativeImage(systemName: "trash", description: nil, pointSize: RemileSymbol.detailSize)
        // A template drawn directly into a view has no control tint.
        if let baseIcon {
            let rect = NSRect(x: x, y: (bounds.height - 14) / 2, width: 14, height: 14)
            let context = NSGraphicsContext.current?.cgContext
            context?.beginTransparencyLayer(auxiliaryInfo: nil)
            baseIcon.draw(in: rect)
            colour.setFill()
            rect.fill(using: .sourceIn)
            context?.endTransparencyLayer()
        }
        text.draw(at: NSPoint(x: x + 22, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}
