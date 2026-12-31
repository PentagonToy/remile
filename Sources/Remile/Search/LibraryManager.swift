import AppKit
import SwiftUI

struct LibraryManager: View {
    @ObservedObject var model: HomeModel
    let open: (URL) -> Void
    let availableSize: CGSize
    @Environment(\.workspaceVisualTheme) private var theme
    @State private var statusScope: StatusScope?
    @State private var ocrScope: OCRScope?
    @FocusState private var doneFocused: Bool

    private struct StatusScope {
        var folder: LibraryFolder?
    }

    private enum OCRScope {
        case library
        case folder(LibraryFolder)

        var folder: LibraryFolder? {
            if case .folder(let folder) = self { return folder }
            return nil
        }
    }

    private var folders: [LibraryFolder] { model.summary.folders }
    private var hasCoverageIssues: Bool { model.summary.needsOCR > 0 || model.summary.failed > 0 }
    private var documentCount: String {
        let count = model.summary.documents
        return count == 1 ? "1 document" : "\(count.formatted()) documents"
    }

    var body: some View {
        let width = RemileDialogSize.management.width(in: availableSize.width)
        let height = RemileDialogSize.management.height(480, in: availableSize.height)
        Group {
            if let scope = statusScope {
                LibraryIndexStatus(model: model, folder: scope.folder, close: { statusScope = nil }) { url in
                    statusScope = nil
                    model.libraryPresented = false
                    open(url)
                }.frame(width: width, height: height)
            } else {
                libraryDialog(width: width, height: height)
                .task { doneFocused = true }
            }
        }
        .background(theme.canvas)
        .foregroundStyle(theme.ink).tint(theme.accent)
        .font(theme.controlFont).buttonStyle(RemileActionStyle())
        .remileNotice("Unable to update Library", message: $model.error, when: statusScope == nil)
    }

    private func libraryDialog(width: CGFloat, height: CGFloat) -> some View {
        let compact = width < 380
        let scrollsBody = height < 430
        return VStack(spacing: 0) {
            header(compact: compact)
            if scrollsBody {
                ScrollView { foldersContent(scrollsFolders: false) }
                    .scrollBounceBehavior(.basedOnSize)
            } else {
                foldersContent(scrollsFolders: true)
            }
            if model.indexing {
                if scrollsBody { WorkspaceRule() }
                indexProgress
                    .padding(.horizontal, 22)
                    .padding(.top, scrollsBody ? 6 : 0)
                    .padding(.bottom, scrollsBody ? 12 : 22)
            }
        }
        .frame(width: width)
        .frame(maxHeight: scrollsBody ? height : nil, alignment: .top)
    }

    private func foldersContent(scrollsFolders: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if folders.isEmpty {
                VStack(spacing: RemileControl.rowSpacing) {
                    RemileEmptyState("No folders yet")
                    addFolder
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            } else {
                folderList(scrolls: scrollsFolders)
                if !model.indexing, let ocrScope {
                    ocrConfirmation(ocrScope)
                } else if !model.indexing {
                    if let result = model.libraryOCRResult {
                        Text(result).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                    }
                    if hasCoverageIssues {
                        Button { statusScope = StatusScope() } label: {
                            SymbolLabel("Index Status", systemImage: "exclamationmark.circle")
                        }
                        .buttonStyle(RemileActionStyle(emphasis: .quiet))
                        .remileHelp("See files that could not be indexed and pages that may need OCR")
                    }
                }
            }
        }
        .padding(22)
    }

    private func header(compact: Bool) -> some View {
        WorkspaceCommandBar {
            VStack(alignment: .leading, spacing: 4) {
                RemileDialogTitle("Library")
                if !folders.isEmpty {
                    Text(documentCount).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                }
            }
            Spacer()
            if !folders.isEmpty {
                if compact {
                    Button(action: model.addFolder) { SymbolIcon(systemName: "folder.badge.plus") }
                        .buttonStyle(RemileActionStyle(emphasis: .primary, compactIcon: true))
                        .disabled(model.updatingLibrary).accessibilityLabel("Add Folder…").remileHelp("Add Folder…")
                } else {
                    addFolder
                }
                actionMenu("Library actions", commands: [
                    .init(title: "Update Index", enabled: !model.updatingLibrary) { model.refresh() },
                    .init(title: "Update Index with OCR…", enabled: !model.updatingLibrary) { ocrScope = .library },
                    .init(title: "Index Status") { statusScope = StatusScope() }
                ])
            }
            Button("Done") { model.libraryPresented = false }
                .buttonStyle(RemileActionStyle(emphasis: .quiet))
                .keyboardShortcut(.cancelAction).focused($doneFocused)
        }
    }

    private var addFolder: some View {
        Button("Add Folder…", action: model.addFolder)
            .buttonStyle(RemileActionStyle(emphasis: .primary))
            .disabled(model.updatingLibrary)
    }

    private func folderList(scrolls: Bool) -> some View {
        let duplicateNames = Set(Dictionary(grouping: folders, by: \.name).filter { $0.value.count > 1 }.keys)
        let rows = LazyVStack(spacing: 0) {
            ForEach(folders) { folder in
                folderRow(folder, showLocation: duplicateNames.contains(folder.name))
                if folder.id != folders.last?.id { WorkspaceRule() }
            }
        }
        return VStack(alignment: .leading, spacing: RemileControl.spacing) {
            Text("Indexed folders").font(RemileType.caption.weight(.medium))
                .foregroundStyle(theme.secondaryInk).accessibilityAddTraits(.isHeader)
            Group {
                if !scrolls || folders.count <= 4 {
                    rows
                } else {
                    ScrollView {
                        rows.padding(.trailing, 8)
                    }.frame(maxHeight: 252)
                }
            }
        }
    }

    private func folderRow(_ folder: LibraryFolder, showLocation: Bool) -> some View {
        let actions = folderActions(folder)
        return HStack(spacing: RemileControl.rowSpacing) {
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
            if model.removingFolder?.id == folder.id {
                HStack(spacing: RemileControl.spacing) {
                    RemileProgress().controlSize(.small).accessibilityHidden(true)
                    Text("Removing…").lineLimit(1)
                }
                .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                .accessibilityLabel("Removing " + folder.name + " from Library")
            } else {
                Button("Search") { searchFolder(folder) }
                    .buttonStyle(RemileActionStyle(emphasis: .quiet))
                    .accessibilityLabel("Search " + folder.name)
                actionMenu("Actions for " + folder.name, commands: actions)
            }
        }
        .padding(.vertical, RemileControl.spacing)
        .contentShape(Rectangle())
        .contextMenu { RemileContextMenuItems(commands: actions) }
    }

    private func actionMenu(_ name: String, commands: [RemileMenuCommand]) -> some View {
        RemileCommandMenu(title: name, iconOnly: true, commands: commands) {
            SymbolIcon(systemName: "ellipsis").accessibilityHidden(true)
        }.fixedSize().remileHelp(name)
    }

    private func folderActions(_ folder: LibraryFolder) -> [RemileMenuCommand] {
        guard model.removingFolder?.id != folder.id else { return [] }
        return [
            .init(title: "Search This Folder") { searchFolder(folder) },
            .init(title: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder.path)]) },
            .init(title: "Update Index", enabled: !model.updatingLibrary, startsGroup: true) { model.refresh(folderID: folder.id) },
            .init(title: "Update Index with OCR…", enabled: !model.updatingLibrary) { ocrScope = .folder(folder) },
            .init(title: "Rebuild Index", enabled: !model.updatingLibrary) { model.reindex(folder) },
            .init(title: "Index Status") { statusScope = StatusScope(folder: folder) },
            .init(title: "Remove from Library", enabled: !model.updatingLibrary, startsGroup: true, role: .destructive) { model.removeFolder(folder) }
        ]
    }

    private func searchFolder(_ folder: LibraryFolder) {
        var filter = model.searchFilter
        filter.folderID = folder.id
        if model.applySearchFilter(filter) { model.libraryPresented = false }
    }

    private func ocrConfirmation(_ scope: OCRScope) -> some View {
        VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
            Text("Save searchable text?").font(RemileType.section)
            Text(scope.folder.map { "Adds searchable text to image-only pages in “\($0.name)” and saves those PDFs. Pages with printed margins are indexed only." }
                 ?? "Adds searchable text to image-only pages in this library and saves those PDFs. Pages with printed margins are indexed only.")
                .font(RemileType.caption).foregroundStyle(theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { ocrScope = nil }
                Button("Run OCR") {
                    ocrScope = nil
                    model.refresh(folderID: scope.folder?.id, recogniseScans: true)
                }.buttonStyle(RemileActionStyle(emphasis: .primary))
            }
        }
    }

    private var indexProgress: some View {
        let progress = model.progress
        let determinate = progress.flatMap { $0.preparingSearch || $0.total == 0 ? nil : $0 }
        return VStack(alignment: .leading, spacing: RemileControl.spacing) {
            HStack(spacing: RemileControl.spacing) {
                if let progress = determinate {
                    let phase = progress.recognisingScans ? "Recognising PDFs" : "Updating index"
                    Text(phase).lineLimit(1).remileHelp(progress.name)
                    Spacer(minLength: 0)
                    Text("\(progress.completed.formatted()) of \(progress.total.formatted())")
                        .monospacedDigit().fixedSize()
                        .foregroundStyle(theme.secondaryInk)
                } else {
                    Text(progress?.name ?? "Checking for changes…").lineLimit(1)
                    Spacer(minLength: 0)
                }
                Button("Stop", action: model.cancelIndexing).buttonStyle(RemileActionStyle(emphasis: .quiet))
            }
            if let progress = determinate {
                RemileProgress(value: Double(progress.completed), total: Double(progress.total))
                    .accessibilityLabel(progress.recognisingScans ? "Text recognition progress" : "Index progress")
            } else {
                RemileProgress(layout: .rail)
                    .accessibilityLabel(progress?.name ?? "Checking for changes")
            }
        }
        .font(theme.controlFont).foregroundStyle(theme.ink)
    }
}

private struct LibraryIndexStatus: View {
    @FocusState private var closeFocused: Bool
    @ObservedObject var model: HomeModel
    let folder: LibraryFolder?
    let close: () -> Void
    let open: (URL) -> Void
    @State private var coverage = LibraryCoverage.attention
    @State private var fileName = ""
    @FocusState private var queryFocused: Bool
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
        if pages > 0 { parts.append("\(pages.formatted()) \(pages == 1 ? "page" : "pages") may need OCR") }
        if failed > 0 { parts.append("\(failed.formatted()) \(failed == 1 ? "file" : "files") not indexed") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle("Index Status")
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction).focused($closeFocused)
            }
            statusContent
        }
        .task { closeFocused = true }
    }

    private var statusContent: some View {
        let request = request
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(folder?.name ?? "All folders").font(RemileType.section).lineLimit(1)
                if folder == nil, !coverageSummary.isEmpty {
                    Text(coverageSummary).font(RemileType.caption).foregroundStyle(.secondary)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    coveragePicker
                    statusQuery
                }
                VStack(alignment: .leading, spacing: RemileControl.spacing) {
                    coveragePicker
                    statusQuery
                }
            }
            .onChange(of: coverage) { offset = 0 }
            .onChange(of: fileName) { offset = 0 }

            if loadedRequest != request {
                RemileProgress("Loading files…", layout: .stacked).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadError {
                Text(loadError).foregroundStyle(RemileStyle.warning).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if documents.isEmpty {
                RemileEmptyState(request.fileName.isEmpty && coverage == .attention ? "No coverage issues" : "No matching files").frame(maxWidth: .infinity, maxHeight: .infinity)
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
        }.padding(22)
            .task(id: request) { await load(request) }
    }

    private var coveragePicker: some View {
        RemileMenuPicker(title: "Show", value: coverage.rawValue, selection: $coverage,
                         options: LibraryCoverage.allCases, label: \.rawValue).fixedSize()
    }

    private var statusQuery: some View {
        WorkspaceQueryField(hasQuery: !fileName.isEmpty, isFocused: queryFocused, clear: {
            fileName = ""
            queryFocused = true
        }) {
            TextField("Filter by file name", text: $fileName).focused($queryFocused)
        }
    }

    private func documentRow(_ document: LibraryIndexedDocument) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(document.name).lineLimit(1).truncationMode(.middle)
            HStack(spacing: RemileControl.spacing) {
                Text(document.status).font(RemileType.caption)
                    .foregroundStyle(document.failed || document.emptyPages > 0 ? RemileStyle.warning : RemileStyle.ink.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: RemileControl.spacing)
                if document.emptyPages > 0 && !document.failed {
                    Button("Open for OCR") { open(URL(fileURLWithPath: document.path)) }
                        .buttonStyle(RemileActionStyle(emphasis: .quiet))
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
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                indexAction
                Spacer(minLength: 12)
                pagination
            }.fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: RemileControl.spacing) {
                indexAction
                pagination
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var indexAction: some View {
        HStack(spacing: RemileControl.spacing) {
            if model.indexing {
                Button("Stop", action: model.cancelIndexing)
                if let progress = model.progress {
                    Text(progress.total > 0 && !progress.preparingSearch ? "\(progress.completed) of \(progress.total)" : progress.name)
                        .font(RemileType.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            } else if hasFailures {
                Button("Retry failed files") { model.refresh(folderID: folder?.id, retryFailures: true) }
                    .disabled(model.updatingLibrary)
            }
        }
    }

    @ViewBuilder private var pagination: some View {
        HStack(spacing: 12) {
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
