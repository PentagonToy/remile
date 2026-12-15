import AppKit
import SwiftUI

struct LibraryManager: View {
    @ObservedObject var model: HomeModel
    let open: (URL) -> Void
    @State private var statusScope: StatusScope?

    private struct StatusScope: Identifiable {
        var folder: LibraryFolder?
        var id: String { folder?.id ?? "" }
    }

    private var folders: [LibraryFolder] { model.summary.folders }
    private var hasCoverageIssues: Bool { model.summary.needsOCR > 0 || model.summary.failed > 0 }
    private var documentCount: String {
        let count = model.summary.documents
        return count == 1 ? "1 document" : "\(count.formatted()) documents"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if folders.isEmpty {
                VStack(spacing: RemileControl.rowSpacing) {
                    RemileEmptyState("No folders yet", systemImage: "folder")
                    addFolder
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            } else {
                folderList
                if model.indexing {
                    indexProgress
                } else if hasCoverageIssues {
                    Button { statusScope = StatusScope() } label: {
                        SymbolLabel("Review search coverage…", systemImage: "exclamationmark.circle")
                    }
                    .buttonStyle(RemileActionStyle(emphasis: .quiet))
                    .remileHelp("See files that could not be indexed and pages without searchable text")
                }
            }
        }
        .alert("Unable to update Library", isPresented: Binding(get: { statusScope == nil && model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .sheet(item: $statusScope) { scope in
            LibraryIndexStatus(model: model, folder: scope.folder) { url in
                statusScope = nil
                model.libraryPresented = false
                open(url)
            }
        }
        .font(RemileType.control).buttonStyle(RemileActionStyle())
        .padding(24).frame(width: 500).background(RemileStyle.background)
        .foregroundStyle(RemileStyle.ink).tint(RemileStyle.accent)
    }

    private var header: some View {
        HStack(spacing: RemileControl.spacing) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Library").font(RemileType.heading).accessibilityAddTraits(.isHeader)
                if !folders.isEmpty {
                    Text(documentCount).font(RemileType.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !folders.isEmpty {
                addFolder
                actionMenu("Library actions") {
                    Button("Update Index") { model.refresh() }.disabled(model.indexing)
                    Button("Index Status") { statusScope = StatusScope() }
                }
            }
            Button("Done") { model.libraryPresented = false }
                .buttonStyle(RemileActionStyle(emphasis: .quiet))
                .keyboardShortcut(.cancelAction)
        }
    }

    private var addFolder: some View {
        Button("Add Folder…", action: model.addFolder)
            .buttonStyle(RemileActionStyle(emphasis: .primary))
            .disabled(model.indexing)
    }

    private var folderList: some View {
        let duplicateNames = Set(Dictionary(grouping: folders, by: \.name).filter { $0.value.count > 1 }.keys)
        let rows = VStack(spacing: 0) {
            ForEach(folders) { folder in
                folderRow(folder, showLocation: duplicateNames.contains(folder.name))
                if folder.id != folders.last?.id { Divider() }
            }
        }
        return Group {
            if folders.count <= 4 {
                rows
            } else {
                ScrollView {
                    rows.padding(.trailing, 18)
                }.frame(maxHeight: 252)
            }
        }
        .padding(.horizontal, RemileControl.rowSpacing)
        .background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: RemileRadius.control))
    }

    private func folderRow(_ folder: LibraryFolder, showLocation: Bool) -> some View {
        let actions = folderActions(folder)
        return HStack(spacing: RemileControl.rowSpacing) {
            SymbolIcon(systemName: "folder").foregroundStyle(RemileStyle.accent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(folder.name).font(RemileType.section).lineLimit(1).truncationMode(.middle)
                if showLocation {
                    Text(URL(fileURLWithPath: folder.path).deletingLastPathComponent().path)
                        .font(RemileType.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .remileHelp(folder.path)
            Spacer()
            LibraryFolderMenu(label: "Actions for " + folder.name, actions: actions)
                .frame(width: RemileControl.toolHit, height: RemileControl.toolHit)
        }
        .padding(.vertical, RemileControl.spacing)
        .contentShape(Rectangle())
        .contextMenu {
            ForEach(actions.indices, id: \.self) { index in
                let action = actions[index]
                if let title = action.title {
                    Button(title, role: action.role, action: action.perform).disabled(!action.enabled)
                } else {
                    Divider()
                }
            }
        }
    }

    private func actionMenu<Actions: View>(_ name: String, @ViewBuilder actions: () -> Actions) -> some View {
        Menu(content: actions) {
            SymbolIcon(systemName: "ellipsis")
                .frame(width: RemileControl.toolHit, height: RemileControl.toolHit)
                .accessibilityHidden(true)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .tint(RemileStyle.ink).accessibilityLabel(name).remileHelp(name)
    }

    private func folderActions(_ folder: LibraryFolder) -> [LibraryFolderAction] {
        [
            .init("Search This Folder") {
                var filter = model.searchFilter
                filter.folderID = folder.id
                if model.applySearchFilter(filter) { model.libraryPresented = false }
            },
            .init("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder.path)]) },
            .separator,
            .init("Update Index", enabled: !model.indexing) { model.refresh(folderID: folder.id) },
            .init("Rebuild Index", enabled: !model.indexing) { model.reindex(folder) },
            .init("Index Status") { statusScope = StatusScope(folder: folder) },
            .separator,
            .init("Remove from Library", enabled: !model.indexing, role: .destructive) { model.removeFolder(folder) }
        ]
    }

    private var indexProgress: some View {
        VStack(alignment: .leading, spacing: RemileControl.spacing) {
            HStack(spacing: RemileControl.spacing) {
                if let progress = model.progress, !progress.preparingSearch, progress.total > 0 {
                    Text("Updating index · \(progress.completed.formatted()) of \(progress.total.formatted())")
                        .remileHelp(progress.name)
                } else {
                    ProgressView().controlSize(.small)
                    Text(model.progress?.name ?? "Checking for changes…").lineLimit(1)
                }
                Spacer()
                Button("Stop", action: model.cancelIndexing).buttonStyle(RemileActionStyle(emphasis: .quiet))
            }
            if let progress = model.progress, !progress.preparingSearch, progress.total > 0 {
                ProgressView(value: Double(progress.completed), total: Double(progress.total))
                    .accessibilityLabel("Index progress")
            }
        }
        .font(RemileType.caption).foregroundStyle(.secondary)
    }
}

private struct LibraryFolderAction {
    var title: String?
    var enabled: Bool
    var role: ButtonRole?
    var perform: () -> Void

    init(_ title: String?, enabled: Bool = true, role: ButtonRole? = nil, perform: @escaping () -> Void) {
        self.title = title
        self.enabled = enabled
        self.role = role
        self.perform = perform
    }

    static var separator: Self { .init(nil) {} }
}

/// AppKit positions this menu on the display. SwiftUI Menu can constrain its contents to the height of the sheet.
private struct LibraryFolderMenu: NSViewRepresentable {
    let label: String
    let actions: [LibraryFolderAction]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(image: SymbolIcon.nativeImage(systemName: "ellipsis", description: nil) ?? NSImage(),
                              target: context.coordinator, action: #selector(Coordinator.showMenu(_:)))
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.setAccessibilityRole(.popUpButton)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.actions = actions
        button.contentTintColor = NSColor(RemileStyle.ink)
        button.setAccessibilityLabel(label)
        button.toolTip = label
    }

    @MainActor
    final class Coordinator: NSObject {
        var actions: [LibraryFolderAction] = []

        @objc func showMenu(_ sender: NSButton) {
            let menu = NSMenu()
            menu.autoenablesItems = false
            for action in actions {
                guard let title = action.title else {
                    menu.addItem(.separator())
                    continue
                }
                let item = NSMenuItem(title: title, action: #selector(runAction(_:)), keyEquivalent: "")
                item.target = self
                item.isEnabled = action.enabled
                item.representedObject = action
                if action.role == .destructive {
                    item.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: NSColor(RemileStyle.warning)])
                }
                menu.addItem(item)
            }
            let y = sender.isFlipped ? sender.bounds.maxY : sender.bounds.minY
            menu.popUp(positioning: nil, at: NSPoint(x: sender.bounds.minX, y: y), in: sender)
        }

        @objc private func runAction(_ item: NSMenuItem) {
            (item.representedObject as? LibraryFolderAction)?.perform()
        }
    }
}

struct LibraryIndexStatus: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: HomeModel
    let folder: LibraryFolder?
    let open: (URL) -> Void
    @State private var coverage = LibraryCoverage.attention
    @State private var fileName = ""
    @State private var offset = 0
    @State private var documents: [LibraryIndexedDocument] = []
    @State private var hasMore = false
    @State private var hasFailures = false
    @State private var loadError: String?
    @State private var loadedRequest: Request?

    private static let pageSize = 100
    private struct Request: Equatable {
        let revision: UUID
        let coverage: LibraryCoverage
        let fileName: String
        let offset: Int
    }
    private var request: Request {
        Request(revision: model.libraryRevision, coverage: coverage,
                fileName: fileName.trimmingCharacters(in: .whitespacesAndNewlines), offset: offset)
    }

    private var coverageSummary: String {
        var parts: [String] = []
        let pages = model.summary.needsOCR, failed = model.summary.failed
        if pages > 0 { parts.append("\(pages.formatted()) \(pages == 1 ? "page" : "pages") without text") }
        if failed > 0 { parts.append("\(failed.formatted()) \(failed == 1 ? "file" : "files") not indexed") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let request = request
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Index Status").font(RemileType.heading)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(folder?.name ?? "All folders").font(RemileType.section).lineLimit(1)
                if folder == nil, !coverageSummary.isEmpty {
                    Text(coverageSummary).font(RemileType.caption).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 12) {
                Picker("Show", selection: $coverage) {
                    ForEach(LibraryCoverage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                TextField("Filter by file name", text: $fileName).textFieldStyle(.roundedBorder)
            }
            .onChange(of: coverage) { offset = 0 }
            .onChange(of: fileName) { offset = 0 }

            if loadedRequest != request {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadError {
                Text(loadError).foregroundStyle(RemileStyle.warning).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if documents.isEmpty {
                RemileEmptyState(request.fileName.isEmpty && coverage == .attention ? "No coverage issues" : "No matching files",
                                 systemImage: "magnifyingglass").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(documents, rowContent: documentRow).listStyle(.plain).scrollContentBackground(.hidden)
            }
            if let error = model.error {
                HStack {
                    Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning)
                    Spacer()
                    Button("Dismiss") { model.error = nil }
                }
            }
            footer
        }.padding(24).frame(width: 640, height: 480).background(RemileStyle.background)
            .foregroundStyle(RemileStyle.ink).tint(RemileStyle.accent).buttonStyle(RemileActionStyle()).font(RemileType.control)
            .task(id: request) { await load(request) }
    }

    private func documentRow(_ document: LibraryIndexedDocument) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(document.name).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(document.status).font(RemileType.caption)
                    .foregroundStyle(document.failed || document.emptyPages > 0 ? RemileStyle.warning : RemileStyle.ink.opacity(0.65))
                if document.emptyPages > 0 && !document.failed {
                    Button("Open for OCR") { open(URL(fileURLWithPath: document.path)) }
                        .accessibilityLabel("Open \(document.name) for Scan & OCR")
                }
            }
            if let error = document.error { Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.ink.opacity(0.75)).lineLimit(2) }
        }.padding(.vertical, 5).remileHelp(document.path)
            .contextMenu {
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: document.path)]) }
            }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if model.indexing {
                Button("Stop", action: model.cancelIndexing)
                if let progress = model.progress {
                    Text(progress.total > 0 && !progress.preparingSearch ? "\(progress.completed) of \(progress.total)" : progress.name)
                        .font(RemileType.caption).foregroundStyle(.secondary)
                }
            } else if hasFailures {
                Button("Retry failed files") { model.refresh(folderID: folder?.id, retryFailures: true) }
            }
            Spacer()
            if offset > 0 || hasMore {
                Button("Previous") { offset = max(0, offset - Self.pageSize) }.disabled(offset == 0)
                Text("Page \(offset / Self.pageSize + 1)").font(RemileType.caption).monospacedDigit()
                Button("Next") { offset += Self.pageSize }.disabled(!hasMore)
            }
        }
    }

    private func load(_ request: Request) async {
        do {
            let scope = LibrarySearchFilter(folderID: folder?.id, fileName: request.fileName)
            let rows = try await model.index.indexedDocuments(coverage: request.coverage, filter: scope, offset: request.offset, limit: Self.pageSize + 1)
            let failures = try await model.index.indexedDocuments(coverage: .failed, filter: .init(folderID: folder?.id), limit: 1)
            try Task.checkCancellation()
            if rows.isEmpty, request.offset > 0 { offset = max(0, request.offset - Self.pageSize); return }
            documents = Array(rows.prefix(Self.pageSize))
            hasMore = rows.count > Self.pageSize
            hasFailures = !failures.isEmpty
            loadError = nil
            loadedRequest = request
        } catch is CancellationError {
        } catch {
            loadError = "Could not read document status. Update the index and try again."
            loadedRequest = request
        }
    }
}
