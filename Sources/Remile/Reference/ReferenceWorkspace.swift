import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ReferenceWorkspace: View {
    @Environment(\.workspaceVisualTheme) private var theme
    @RemileMotionDisabled private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @ObservedObject var model: ReferenceModel
    let goHome: (() -> Void)?
    var openPDF: (URL, Int) -> Void = { _, _ in }
    var findPDFsInSurf: (([ReferenceRecord]) -> Void)?
    @StateObject private var state = Presentation()
    @StateObject private var remarkable = RemarkableExtensionModel()
    @StateObject private var zotero = ZoteroExtensionModel()
    @State private var showRemarkable = false
    @State private var enablingEdits = false
    @AppStorage(RemarkableExtensionAccess.enabledKey) private var remarkableEnabled = false
    private final class Presentation: ObservableObject {
        @Published var paneReset = UUID()
        @Published var editor: Entry?
        @Published var cleanup = false
        @Published var importReview: RemileDialogSize?
        @Published var metadata: MetadataSelection?
        @Published var paperSearch = false
        @Published var paperTarget: ReferenceRecord?
        @Published var storageID = UUID()
        @Published var windowTarget = false
        @Published var attachments: ReferenceRecord?
        @Published var evidence: ReferenceRecord?
        @Published var dropTarget = false
        @Published var hoveredRecord: UUID?
        @Published var harbourTarget = false
        @Published var previewTarget = false
        // Tracking the visible row must not invalidate the entire workspace on every scroll.
        var listPosition: UUID?
        @Published var widths = ReferenceColumnWidths.decode(UserDefaults.standard.string(forKey: ReferenceColumnWidths.preference) ?? "{}")
        var widthStarts: [String: Double] = [:]
        @Published var settings = false
        @Published var regenerate = false
        @Published var addingLibrary = false
        @Published var renamingLibrary: ReferenceLibrary?
        @Published var libraryName = ""
        var nameDraftID = UUID()
        var savingName = false
        @Published var deletion: Deletion?
        @Published var duplicateReview: DuplicateGroup?
        @Published var parentLibrary: UUID?
        @Published var connectingLibrary: ReferenceLibrary?
    }
    @FocusState private var namingLibrary: Bool
    @FocusState private var referenceListFocused: Bool
    @FocusState private var referenceSearchFocused: Bool
    private struct ScrollRequest: Identifiable { let id = UUID(); let target: UUID }
    @State private var referenceScrollRequest: ScrollRequest?
    @AppStorage(ReferenceColumnWidths.preference) private var savedWidths = "{}"
    @AppStorage(ReferenceColumn.preference) private var columnSource = ReferenceColumn.defaults
    @AppStorage("reference.libraryExpanded") private var libraryExpanded = true
    @AppStorage("reference.libraryExpanded.defaultOpen") private var libraryDefaultApplied = false
    @AppStorage("reference.zoteroExpanded") private var zoteroExpanded = true
    @AppStorage("reference.harbourExpanded") private var harbourExpanded = true
    private struct Entry: Identifiable { let id = UUID(); var record: ReferenceRecord?; var citation = "" }
    private struct MetadataSelection: Identifiable { let id = UUID(); let records: [ReferenceRecord] }
    private struct DuplicateGroup: Identifiable { let id = UUID(); let records: [ReferenceRecord] }
    private enum Deletion {
        case library(ReferenceLibrary)
        case records([ReferenceRecord])
        case trash
    }

    private enum AddReferenceAction: String, CaseIterable {
        case importFiles = "Import files…"
        case findPaper = "Find a paper…"
        case addManually = "Add manually…"
        case pasteBibTeX = "Paste BibTeX…"
        case remarkableFolders = "Choose reMarkable folders…"
    }
    @State private var librariesPresented = false
    @State private var compactDetail = false
    @AppStorage("reference.inspectorVisible") private var inspectorVisible = true

    private var scopeTitle: String {
        if model.showingTrash { return "Trash" }
        return model.libraries.first { $0.id == model.selectedLibrary }?.name ?? "All references"
    }

    private func toolbar(compact: Bool) -> some View {
        WorkspaceCommandBar(emphasized: false) {
            if let goHome { WorkspaceBackButton(title: "Back to Home", action: goHome) }
            if compact {
                Button { librariesPresented.toggle() } label: {
                    SymbolIcon(systemName: "sidebar.left")
                }
                .accessibilityLabel("Libraries").accessibilityValue(scopeTitle).remileHelp("Show libraries")
                .remilePopover(isPresented: $librariesPresented, dismissOnTriggerClick: true) {
                    sidebar.frame(width: 290, height: 480)
                }
            }
            WorkspaceQueryField(hasQuery: !model.query.isEmpty, isFocused: referenceSearchFocused, clear: {
                model.query = ""
                focusReferenceSearch()
            }) {
                TextField("Filter references", text: $model.query)
                    .focused($referenceSearchFocused)
                    .onSubmit {
                        if let first = model.items.first {
                            model.select(first.id, extending: false, range: false)
                            revealReference(first.id)
                            referenceListFocused = true
                        }
                    }
            }
            WorkspaceRule(vertical: true).frame(height: 17)
            if model.repository.isReadOnly {
                Button(enablingEdits ? "Checking Library…" : "Enable Editing") {
                    enablingEdits = true
                    Task {
                        defer { enablingEdits = false }
                        await model.allowEditsOnThisMac()
                    }
                }
                .buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(enablingEdits || model.busy)
                .remileHelp("Edit on one Mac at a time after the library syncs")
            } else {
                addReferenceMenu
            }
            referenceActions
        }
    }

    private var addReferenceMenu: some View {
        let isRemarkable = model.libraries.first { $0.id == model.selectedLibrary }?.source == "remarkable"
        let actions = AddReferenceAction.allCases.filter { $0 != .remarkableFolders || isRemarkable }
        return RemileCommandMenu(title: "Add reference", minimumHeight: RemileControl.toolHit,
                                 commands: actions.map { action in
            .init(title: action.rawValue, enabled: action != .remarkableFolders || remarkableEnabled,
                  startsGroup: action == .addManually) { addReference(action) }
        }) { addReferenceLabel }
            .fixedSize(horizontal: true, vertical: false)
            .disabled(model.busy).remileHelp("Import or create a reference")
    }

    private var addReferenceLabel: some View {
        SymbolLabel("Add reference", systemImage: "doc.badge.plus")
            .labelStyle(SymbolLabelStyle())
    }

    private func addReference(_ action: AddReferenceAction) {
        switch action {
        case .importFiles: model.chooseFiles()
        case .findPaper: model.error = nil; state.paperTarget = nil; state.paperSearch = true
        case .addManually: model.error = nil; state.editor = Entry()
        case .pasteBibTeX:
            model.error = nil
            state.editor = Entry(citation: NSPasteboard.general.string(forType: .string) ?? "")
        case .remarkableFolders: showRemarkable = true
        }
    }

    private var referenceActions: some View {
        let canEdit = !model.repository.isReadOnly
        let hasRecords = model.hasActiveLibraryRecords
        return RemileCommandMenu(title: "Reference actions", iconOnly: true, commands: [
            .init(title: "Undo Reference Change", enabled: canEdit && model.canUndo) { model.undo() },
            .init(title: "Redo Reference Change", enabled: canEdit && model.canRedo) { model.undo(redo: true) },
            .init(title: "Review metadata…", enabled: canEdit && hasRecords && !model.showingTrash, startsGroup: true) {
                model.error = nil
                state.cleanup = true
            },
            .init(title: "Regenerate citation keys…", enabled: canEdit && hasRecords) { state.regenerate = true }
        ]) { SymbolIcon(systemName: "ellipsis") }
            .disabled(model.busy).remileHelp("Reference actions")
    }

    private var workspace: some View {
        GeometryReader { window in
            let compact = window.size.width < 840
            let side = WorkspaceLayout.referenceSide(window.size.width)
            VStack(spacing: 0) {
                toolbar(compact: compact)
                if compact {
                    referenceContent
                } else {
                    ReaderSplit(initial: side, minimum: 180, maximum: 340, minimumContent: 480, label: "reference libraries",
                                revealToken: state.paneReset.uuidString, paneSurface: theme.pane, overlaysBoundary: true,
                                pane: { sidebar },
                                content: { referenceContent })
                }
            }
        }
        .onChange(of: model.query) { compactDetail = false; state.importReview = nil }
        .onChange(of: model.selectedLibrary) { resetScopePresentation() }
        .onChange(of: model.showingTrash) { resetScopePresentation() }
    }

    private func resetScopePresentation() {
        compactDetail = false
        state.importReview = nil
        librariesPresented = false
        state.listPosition = model.selected
        if let selected = model.selected { revealReference(selected) }
    }

    private var referenceContent: some View {
        let queueCount = model.importReviewItems.count
        return GeometryReader { geometry in
            let compact = geometry.size.width < 750
            let showingDetail = compact && compactDetail && model.selection != nil
            ZStack {
                VStack(spacing: 0) {
                    listHeading(compact: compact, queueCount: queueCount)
                    if compact {
                        list(compact: true)
                    } else {
                        ReaderSplit(side: .trailing, isPresented: inspectorVisible && !model.items.isEmpty,
                                    initial: 300, minimum: 250, maximum: 440, minimumContent: 460,
                                    label: "reference preview", revealToken: state.paneReset.uuidString,
                                    paneSurface: theme.pane, overlaysBoundary: true, onCollapse: { inspectorVisible = false },
                                    pane: {
                            if inspectorVisible && !model.items.isEmpty { inspector(compact: false) }
                        }, content: { list(compact: false) })
                    }
                }.opacity(showingDetail ? 0 : 1)
                    .allowsHitTesting(!showingDetail).accessibilityHidden(showingDetail)
                if showingDetail { inspector(compact: true) }
            }
            .onChange(of: compact) { compactDetail = false }
        }
    }

    private func listHeading(compact: Bool, queueCount: Int) -> some View {
        let detailsShown = !compact && inspectorVisible && !model.items.isEmpty
        let missing = findPDFsInSurf.map { _ in
            papersMissingPDFs(model.items.filter { model.selectedIDs.contains($0.id) })
        } ?? []
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(scopeTitle).font(theme.panelHeadingFont).lineLimit(1).accessibilityAddTraits(.isHeader)
                Text("\(model.items.count)").font(RemileType.caption).monospacedDigit()
                    .foregroundStyle(RemileStyle.secondaryInk).fixedSize()
                    .accessibilityLabel("\(model.items.count) references")
                Spacer(minLength: 4)
                if queueCount > 0 && !model.repository.isReadOnly {
                    Button {
                        referenceListFocused = false
                        referenceSearchFocused = false
                        state.importReview = queueCount == 1 ? .management : .splitBrowser
                    } label: {
                        Text("Import review · \(queueCount)").monospacedDigit()
                    }.buttonStyle(RemileActionStyle())
                }
                if let findPDFsInSurf, !missing.isEmpty, !model.showingTrash {
                    Button(missing.count == 1 ? "Find PDF" : "Find \(missing.count) PDFs") { findPDFsInSurf(missing) }
                    .buttonStyle(RemileActionStyle())
                    .disabled(model.busy)
                    .accessibilityLabel("Find PDFs in Surf")
                    .accessibilityValue(missing.count == 1 ? "1 reference" : "\(missing.count) references")
                    .remileHelp("Find PDFs for the selected references in Surf")
                }
                if compact && !model.items.isEmpty { compactSort }
                Button {
                    if compact {
                        referenceSearchFocused = false
                        referenceListFocused = false
                        compactDetail = true
                    } else {
                        inspectorVisible.toggle()
                    }
                } label: {
                    Text(detailsShown ? "Hide details" : "Details")
                }.buttonStyle(RemileToolStyle())
                    .disabled(compact ? model.selection == nil : model.items.isEmpty)
                    .accessibilityLabel(detailsShown ? "Hide reference details" : "Show reference details")
                    .accessibilityValue(detailsShown ? "Shown" : "Hidden")
                    .remileHelp(detailsShown ? "Hide reference details" : "Show reference details")
            }.padding(.horizontal, 16).padding(.vertical, 4)
            WorkspaceRule()
        }
        .background(theme.canvas)
    }

    private var compactSort: some View {
        RemileCommandMenu(title: "Sort references", commands: ReferenceColumn.visible(columnSource).map { column in
            .init(title: column.label, checked: model.sorting.column == column) {
                if model.sorting.column != column { model.sort(by: column) }
            }
        } + [
            .init(title: model.sorting.ascending ? "Sort descending" : "Sort ascending", startsGroup: true) {
                model.sort(by: model.sorting.column)
            }
        ]) { SymbolLabel("Sort", systemImage: "arrow.up.arrow.down") }
            .fixedSize().accessibilityValue(model.sorting.column.label + (model.sorting.ascending ? ", ascending" : ", descending"))
    }

    private func inspector(compact: Bool) -> some View {
        VStack(spacing: 0) {
            if compact {
                HStack {
                    Button {
                        compactDetail = false
                        referenceListFocused = true
                    } label: { SymbolLabel("Back to references", systemImage: "chevron.left") }
                    .buttonStyle(RemileToolStyle())
                    .accessibilityLabel("Back to references")
                    Spacer()
                }.padding(.horizontal, 12).padding(.vertical, 4)
                WorkspaceRule()
            }
            preview
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.pane)
    }

    var body: some View {
        VStack(spacing: 0) {
            workspace
            if let progress = model.importProgress {
                WorkspaceRule()
                HStack(spacing: 8) {
                    if progress.total > 1 {
                        RemileProgress(value: Double(progress.completed), total: Double(progress.total))
                            .frame(width: 60).accessibilityLabel("Import progress")
                        Text(progress.completed == progress.total
                             ? "Saving library…" : "Adding files · \(progress.completed) of \(progress.total)")
                            .monospacedDigit()
                    } else {
                        RemileProgress().controlSize(.small)
                        Text(progress.completed == progress.total ? "Saving library…" : "Adding file…")
                    }
                }.font(RemileType.caption).frame(maxWidth: .infinity, alignment: .leading).padding(8).background(theme.toolbar)
            } else if model.recognising {
                HStack(spacing: 8) {
                    if let progress = model.metadataProgress {
                        RemileProgress(value: Double(progress.completed), total: Double(progress.total))
                            .frame(width: 60).accessibilityLabel("Metadata progress")
                        Text("Checking metadata · \(progress.completed) of \(progress.total)")
                            .monospacedDigit()
                    } else {
                        RemileProgress().controlSize(.small)
                        Text("Checking metadata…")
                    }
                    Spacer()
                    Button("Stop") { model.cancelRecognition() }
                }.font(RemileType.caption).padding(8).background(theme.toolbar)
            }
            if remarkable.busy || zotero.busy {
                HStack(spacing: RemileControl.spacing) {
                    RemileProgress().controlSize(.small)
                    Text(remarkable.busy ? remarkable.phase : zotero.phase).font(RemileType.caption)
                    Spacer()
                    Button("Cancel") { remarkable.cancel(); zotero.cancel() }
                        .buttonStyle(RemileActionStyle())
                }.padding(8).background(theme.toolbar)
            }
            if let notice = model.notice {
                HStack {
                    Text(notice).font(RemileType.caption)
                    Spacer()
                    Button("Dismiss") { model.notice = nil }.buttonStyle(RemileActionStyle(emphasis: .quiet))
                }.padding(10)
            }
            if let error = model.error {
                HStack {
                    Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning).textSelection(.enabled)
                    Spacer()
                    Button { model.error = nil } label: { SymbolIcon(systemName: "xmark") }
                        .buttonStyle(RemileCompactToolStyle())
                        .accessibilityLabel("Dismiss message").remileHelp("Dismiss message")
                }.padding(10).background(theme.toolbar)
            }
        }.focusedSceneValue(\.workspaceActions, WorkspaceActions(restorePanes: { state.paneReset = UUID() },
            find: find, findAllowsReplace: false, findAllowsSelection: false))
        .font(RemileType.control).background(theme.canvas).tint(RemileStyle.accent)
            .overlay(Color.black.opacity(draggingFiles ? 0.10 : 0).allowsHitTesting(false))
            .overlay(alignment: .bottomTrailing) {
                if model.openingAttachment || (model.busy && model.importProgress == nil && !model.recognising) {
                    DeferredProgress {
                        RemileProgress(model.openingAttachment ? "Opening PDF…" : "Updating Reference…")
                            .controlSize(.small).padding(10)
                            .background(theme.field, in: RoundedRectangle(cornerRadius: theme.controlRadius))
                            .padding(12)
                    }.allowsHitTesting(false)
                }
            }
            .animation(reduceMotion ? nil : RemileMotion.feedback, value: draggingFiles)
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $state.windowTarget) { receive($0) }
            .onChange(of: remarkable.error) { _, error in
                if !showRemarkable, let error {
                    model.error = error
                    if !remarkable.connected { showRemarkable = true }
                }
            }
            .onChange(of: zotero.error) { _, error in if let error { model.error = error } }
            .onDisappear { remarkable.leave(); zotero.leave() }
            .onChange(of: savedWidths) { state.widths = ReferenceColumnWidths.decode(savedWidths) }
            .onAppear { ReferenceColumn.applyDefaults(); if !libraryDefaultApplied { libraryExpanded = true; libraryDefaultApplied = true } }
            .task(id: state.storageID) { await model.watch() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await model.reloadIfChanged() }
            }
            .onReceive(NotificationCenter.default.publisher(for: StoragePaths.changed)) { _ in state.storageID = UUID(); model.load() }
            .remileDecision("Regenerate library citation keys?", isPresented: $state.regenerate,
                            action: "Regenerate All", message: "Update any changed keys in your documents.",
                            destructive: true) { model.regenerate() }
            .remileModal(presented: state.deletion != nil) { size in
                if let deletion = state.deletion { deletionPrompt(deletion, width: size.width) }
            }
            .readerSettings(isPresented: $state.settings, initialPage: .reference)
            .remileModal(presented: showRemarkable) { size in
                RemarkableConnection(model: remarkable, references: model, availableSize: size,
                                     showReference: {}, close: { showRemarkable = false })
            }
            .remileModal(presented: state.importReview != nil) { viewport in
                if let size = state.importReview {
                    ReferenceImportReviewPane(model: model, items: model.importReviewItems, size: size, viewport: viewport,
                                              close: { state.importReview = nil },
                                              edit: { state.editor = Entry(record: $0) },
                                              reviewDuplicates: { state.duplicateReview = DuplicateGroup(records: $0) })
                }
            }
            .remileSheet(item: $state.connectingLibrary) { library in ReferenceLinkReview(model: model, library: library) }
            .remileSheet(item: $state.attachments) { record in ReferenceAttachments(model: model, recordID: record.id) }
            .remileSheet(item: $state.evidence) { record in ReferenceEvidenceView(record: record) }
            .remileSheet(isPresented: $state.paperSearch) { ReferencePaperSearch(model: model, target: state.paperTarget) }
            .remileSheet(item: $state.metadata) { selection in ReferenceCleanupReview(model: model, targets: selection.records) }
            .remileSheet(isPresented: $state.cleanup) { ReferenceCleanupReview(model: model) }
            .remileSheet(item: $state.editor) { entry in ReferenceEditor(model: model, record: entry.record, citation: entry.citation) }
            .remileSheet(item: $state.duplicateReview) { group in ReferenceDuplicateReview(model: model, records: group.records) }
    }

    private func deletionPrompt(_ deletion: Deletion, width: CGFloat) -> some View {
        let title: String
        let action: String
        let detail: String
        switch deletion {
        case .library(let library):
            title = "Move to Reference Trash?"
            action = "Move to Trash"
            detail = "You can restore ‘\(library.name)’ and its references."
        case .records(let records):
            title = "Delete permanently?"
            action = "Delete Permanently"
            detail = records.count == 1 ? "Permanently deletes this reference and its unshared PDFs."
                : "Permanently deletes these \(records.count) references and their unshared PDFs."
        case .trash:
            title = "Empty Trash?"
            action = "Empty Trash"
            detail = "Permanently deletes trashed items and unreferenced PDFs."
        }
        return RemilePrompt(title: title, actionTitle: action, availableWidth: width, destructive: true,
                            canConfirm: !model.busy && !model.repository.isReadOnly,
                            cancel: { state.deletion = nil }, confirm: { confirmDeletion(deletion) }) {
            Text(detail).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func confirmDeletion(_ deletion: Deletion) {
        guard !model.busy, !model.repository.isReadOnly else { return }
        state.deletion = nil
        switch deletion {
        case .library(let library): model.deleteLibrary(library)
        case .records(let records): model.deleteTrashedRecords(records)
        case .trash: model.emptyTrash()
        }
    }

    private func importFeedback(_ notice: ReferenceModel.ImportNotice) -> some View {
        let indicator: (symbol: String, color: Color) = switch notice.kind {
        case .success: ("checkmark.circle", RemileStyle.success)
        case .information: ("info.circle", RemileStyle.secondaryInk)
        case .destinationRequired: ("info.circle", RemileStyle.warning)
        }
        return HStack(spacing: RemileControl.spacing) {
            SymbolIcon(systemName: indicator.symbol).foregroundStyle(indicator.color).accessibilityHidden(true)
            Text(notice.message).font(RemileType.callout)
                .fixedSize(horizontal: false, vertical: true)
            Button { model.importNotice = nil } label: { SymbolIcon(systemName: "xmark") }
                .buttonStyle(RemileCompactToolStyle())
                .accessibilityLabel("Dismiss import message").remileHelp("Dismiss import message")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .foregroundStyle(RemileStyle.ink)
        .background(theme.field, in: RoundedRectangle(cornerRadius: theme.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: theme.controlRadius)
                .strokeBorder(RemileStyle.divider(contrast))
                .allowsHitTesting(false)
        }
        .frame(maxWidth: 420)
        .padding(.horizontal, 16)
        .padding(.bottom, 18)
        .task(id: notice.id) {
            AccessibilityNotification.Announcement(notice.message).post()
        }
    }
    private func addLibrary(parent: UUID? = nil) {
        state.nameDraftID = UUID(); state.savingName = false; state.renamingLibrary = nil
        state.libraryName = ""; state.parentLibrary = parent; state.addingLibrary = true; libraryExpanded = true
    }
    private func renameLibrary(_ library: ReferenceLibrary) {
        state.nameDraftID = UUID(); state.savingName = false; state.addingLibrary = false
        state.libraryName = library.name; state.parentLibrary = library.parentID; state.renamingLibrary = library; libraryExpanded = true
    }
    private func cancelLibraryName() {
        state.nameDraftID = UUID(); state.addingLibrary = false; state.renamingLibrary = nil
        state.libraryName = ""; state.parentLibrary = nil; state.savingName = false; namingLibrary = false
    }
    private func saveLibraryName() {
        guard state.addingLibrary || state.renamingLibrary != nil, !state.savingName else { return }
        guard !InlineNamePolicy.isEmpty(state.libraryName) else { cancelLibraryName(); return }
        guard !model.busy else { return }
        let name = state.libraryName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name == state.renamingLibrary?.name { cancelLibraryName(); return }
        let id = state.nameDraftID
        state.savingName = true
        let finished = { if state.nameDraftID == id { cancelLibraryName() } }
        let failed = { if state.nameDraftID == id { state.savingName = false; namingLibrary = true } }
        if let library = state.renamingLibrary { model.renameLibrary(library, to: name, failure: failed, completion: finished) }
        else { model.addLibrary(name, parentID: state.parentLibrary, failure: failed, completion: finished) }
    }
    private var draggingFiles: Bool { !model.repository.isReadOnly && !model.showingTrash && (state.windowTarget || state.dropTarget || state.hoveredRecord != nil || state.harbourTarget || state.previewTarget) }
    private func rowTarget(_ id: UUID) -> Binding<Bool> {
        Binding(get: { state.hoveredRecord == id }, set: { active in
            if active { state.hoveredRecord = id }
            else if state.hoveredRecord == id { state.hoveredRecord = nil }
        })
    }
    private func receive(_ providers: [NSItemProvider], target: ReferenceRecord? = nil, pdfOnly: Bool = false) -> Bool {
        guard !model.repository.isReadOnly, !model.busy, !model.showingTrash, target?.trashed == nil else { return false }
        state.windowTarget = false; state.dropTarget = false; state.hoveredRecord = nil; state.harbourTarget = false; state.previewTarget = false
        guard let library = model.importDestination(target: target) else { return true }
        HomeFileDrop.receive(providers) { urls in
            guard !pdfOnly || (!urls.isEmpty && urls.allSatisfy({ $0.pathExtension.lowercased() == "pdf" })) else { model.error = "Drop PDFs here. Use Add to import BibTeX."; return }
            model.importFiles(urls, target: target, libraryID: library, matchingExisting: true)
        }
        return true
    }
    private var sidebar: some View {
        let allSelected = model.selectedLibrary == ReferenceLibrary.allID && !model.showingTrash
        let libraries = Dictionary(grouping: model.activeLibraries, by: \.parentID)
        let roots = libraries[nil] ?? []
        let zoteroLibraries = roots.filter { $0.source?.hasPrefix("zotero-import:") == true }
        let localLibraries = roots.filter { $0.source != "remarkable" && $0.source?.hasPrefix("zotero-import:") != true }
        return VStack(spacing: 0) {
            GeometryReader { available in
                let harbourWidth = min(288, max(0, available.size.width - 40))
                let harbourHeaderHeight = ReferenceHarbour.headerHeight
                let harbourBottomInset: CGFloat = 20
                let minimumLibraryHeight: CGFloat = 100
                let harbourSpace = available.size.height - harbourHeaderHeight - harbourBottomInset - minimumLibraryHeight
                let harbourHeight = min(harbourWidth, available.size.height * 0.46, max(0, harbourSpace))
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            VStack(alignment: .leading, spacing: 8) {
                                ReferenceSidebarDisclosure(title: "Libraries", expanded: $libraryExpanded)
                                if libraryExpanded {
                                    Button { model.selectLibrary(ReferenceLibrary.allID) } label: {
                                        HStack {
                                            SymbolLabel("All references", systemImage: "books.vertical")
                                            Spacer()
                                            Text(String(model.allRecords.count)).font(RemileType.caption)
                                                .foregroundStyle(allSelected ? RemileStyle.ink : RemileStyle.secondaryInk)
                                        }.padding(ReferenceSidebarDisclosure.inset).background(allSelected ? RemileStyle.sidebarSelection : .clear,
                                                                 in: RoundedRectangle(cornerRadius: theme.controlRadius)).contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityAddTraits(allSelected ? .isSelected : [])
                                    ForEach(localLibraries) { library in
                                        librarySection(library, collections: libraries[library.id] ?? [])
                                    }
                                    if state.addingLibrary && state.parentLibrary == nil { libraryNameField }
                                    ForEach(roots.filter { $0.source == "remarkable" }) { library in
                                        librarySection(library, collections: libraries[library.id] ?? [])
                                    }
                                    if !zoteroLibraries.isEmpty {
                                        DisclosureGroup("Zotero", isExpanded: $zoteroExpanded) {
                                            ForEach(zoteroLibraries) { library in
                                                librarySection(library, collections: libraries[library.id] ?? [])
                                            }
                                        }.padding(.leading, 10)
                                    }
                                    Button { model.showingTrash = true; model.selected = model.items.first?.id; model.selectedIDs = Set([model.selected].compactMap { $0 }) } label: {
                                        HStack {
                                            SymbolLabel("Trash", systemImage: "trash")
                                            Spacer()
                                            Text(String(model.trashRecords.count)).font(RemileType.caption)
                                                .foregroundStyle(model.showingTrash ? RemileStyle.ink : RemileStyle.secondaryInk)
                                        }.padding(ReferenceSidebarDisclosure.inset).background(model.showingTrash ? RemileStyle.sidebarSelection : .clear,
                                                                 in: RoundedRectangle(cornerRadius: theme.controlRadius)).contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityAddTraits(model.showingTrash ? .isSelected : []).contextMenu {
                                        Button(role: .destructive) { state.deletion = .trash } label: { SymbolLabel("Empty Trash…", systemImage: "trash") }
                                            .disabled(model.busy || !model.canEmptyTrash)
                                    }
                                    if model.showingTrash {
                                        ForEach(model.deletedLibraries) { library in
                                            SymbolLabel(library.name, systemImage: "folder").padding(ReferenceSidebarDisclosure.inset)
                                                .frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.secondary)
                                                .contentShape(Rectangle())
                                                .accessibilityAction(named: "Restore") { model.restoreLibrary(library.id) }
                                                .contextMenu {
                                                    Button { model.restoreLibrary(library.id) } label: { SymbolLabel("Restore", systemImage: "arrow.uturn.backward") }
                                                }
                                        }
                                    }
                                }
                            }.font(RemileType.callout).padding(ReferenceSidebarDisclosure.inset)
                        }.scrollContentGutter().frame(maxWidth: .infinity, alignment: .leading)
                            .contextMenu { Button { addLibrary() } label: { SymbolLabel("Add library…", systemImage: "folder.badge.plus") } }
                    }.frame(maxHeight: .infinity)
                        .contextMenu { Button { addLibrary() } label: { SymbolLabel("Add library…", systemImage: "folder.badge.plus") } }
                    ReferenceHarbour(
                        size: CGSize(width: harbourWidth, height: model.showingTrash ? 0 : harbourHeight),
                        bottomInset: harbourBottomInset,
                        canDrop: !model.repository.isReadOnly && !model.busy,
                        isDragging: draggingFiles,
                        expanded: $harbourExpanded,
                        dropTarget: $state.harbourTarget,
                        receive: { receive($0) }
                    )
                }
                .animation(reduceMotion ? nil : RemileMotion.disclosure, value: libraryExpanded)
                .animation(reduceMotion ? nil : RemileMotion.disclosure, value: zoteroExpanded)
                .animation(reduceMotion ? nil : RemileMotion.disclosure, value: harbourExpanded)
                .animation(reduceMotion ? nil : RemileMotion.disclosure, value: state.addingLibrary)
                .animation(reduceMotion ? nil : RemileMotion.disclosure, value: model.showingTrash)
            }
            EditorSidebarFooter(title: "Settings", showsArtwork: false) { state.settings.toggle() }
                .accessibilityLabel("Reference settings").remileHelp("Reference settings")
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(theme.pane)
    }
    private var libraryNameField: some View {
        let id = state.nameDraftID
        let save = { if state.nameDraftID == id { saveLibraryName() } }
        let cancel = { if state.nameDraftID == id { cancelLibraryName() } }
        return TextField(state.parentLibrary == nil ? "Library name" : "Collection name", text: $state.libraryName)
            .modifier(PreferenceFieldStyle(focused: namingLibrary)).focused($namingLibrary).padding(6)
            .onAppear { DispatchQueue.main.async { if state.nameDraftID == id { namingLibrary = true } } }
            .disabled(model.busy)
            .background(InlineEditBoundary(cancel: cancel, outside: save))
            .onSubmit { save() }
            .onExitCommand(perform: cancel)
            .onDisappear(perform: save)
            .remileHelp("Return or click elsewhere to save · Esc cancels")
            .id(id)
    }
    @ViewBuilder private func librarySection(_ library: ReferenceLibrary, collections: [ReferenceLibrary]) -> some View {
        libraryRow(library)
        ForEach(collections) { collection in libraryRow(collection).padding(.leading, 18) }
        if state.addingLibrary && state.parentLibrary == library.id { libraryNameField.padding(.leading, 18) }
    }

    private func libraryRow(_ library: ReferenceLibrary) -> some View {
        let count = model.libraryCounts[library.id, default: 0]
        let selected = model.selectedLibrary == library.id && !model.showingTrash
        return Group {
        if state.renamingLibrary?.id == library.id { libraryNameField }
        else { Button { model.selectLibrary(library.id) } label: {
            HStack { SymbolLabel(library.name, systemImage: library.source == "remarkable" ? "scribble.variable" : (library.parentID == nil ? "tray.full" : "folder"), artwork: library.source == "remarkable" ? .remarkableScribble : nil).lineLimit(1); Spacer(minLength: 2); Text(String(count)).font(RemileType.caption).foregroundStyle(selected ? RemileStyle.ink : RemileStyle.secondaryInk) }
                .padding(ReferenceSidebarDisclosure.inset).background(selected ? RemileStyle.sidebarSelection : .clear,
                                        in: RoundedRectangle(cornerRadius: theme.controlRadius)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : []).accessibilityAction(named: "Rename") { renameLibrary(library) }
        }
        }.contextMenu {
            Button { renameLibrary(library) } label: { SymbolLabel("Rename…", systemImage: "square.and.pencil") }
            if library.parentID == nil { Button { addLibrary(parent: library.id) } label: { SymbolLabel("Add collection…", systemImage: "folder.badge.plus") } }
            if library.source == "remarkable" {
                Divider()
                Button("Update library") { remarkable.updateLibrary(library, python: RemarkableRuntime.python, to: model) }.disabled((count == 0 && library.remarkableFolders?.isEmpty != false) || library.remarkableFolders?.isEmpty == true || remarkable.busy || zotero.busy || !remarkableEnabled)
                Button("Choose folders…") { showRemarkable = true }.disabled(!remarkableEnabled || remarkable.busy)
                if library.remarkableFolders?.isEmpty == false {
                    Button("Disconnect folders") { model.connectRemarkableFolders([]) }
                }
                Button("Connect to Libraries…") { state.connectingLibrary = library }.disabled(count == 0)
            } else if library.importedZoteroScope != nil {
                Divider()
                Button("Update library") { zotero.updateLibrary(library, to: model) }.disabled(zotero.busy || remarkable.busy)
            }
            Divider()
            Button {
                model.copy(model.contents(library.id).filter { $0.trashed == nil })
            } label: { SymbolLabel("Copy as BibTeX", systemImage: "doc.on.clipboard") }.disabled(count == 0)
            Button {
                model.export(model.contents(library.id).filter { $0.trashed == nil })
            } label: { SymbolLabel("Export as BibTeX…", systemImage: "square.and.arrow.up") }.disabled(count == 0)
            Button(library.parentID == nil ? "Copy library ID" : "Copy collection ID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(library.id.uuidString, forType: .string)
            }
            Divider()
            Button(role: .destructive) { state.deletion = .library(library) } label: {
                SymbolLabel(library.parentID == nil ? "Delete library…" : "Delete collection…", systemImage: "trash")
            }
        }.disabled(model.busy)
    }
    private var emptyReferenceTitle: String {
        guard model.showingTrash else { return "No references yet" }
        if !model.deletedLibraries.isEmpty { return "No deleted references" }
        return model.hasPendingTrashCleanup ? "PDFs awaiting cleanup" : "Trash is empty"
    }

    private var emptyReferenceList: some View {
        let searching = !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: 12) {
            Text(searching ? "No matching references" : emptyReferenceTitle).font(theme.panelHeadingFont)
            if !model.showingTrash && !searching {
                if model.repository.isReadOnly {
                    Text("Enable editing to add references.").font(RemileType.callout).foregroundStyle(.secondary)
                } else {
                    Button { model.chooseFiles() } label: { SymbolLabel("Import files…", systemImage: "folder") }
                        .buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(model.busy)
                }
            }
        }
        .multilineTextAlignment(.center).padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func list(compact: Bool) -> some View {
        VStack(spacing: 0) {
            if model.items.isEmpty {
                emptyReferenceList
            } else if compact {
                referenceRows(widths: nil)
            } else {
                GeometryReader { geometry in
                    let visible = ReferenceColumn.visible(columnSource)
                    let fitted = ReferenceColumnWidths.fitted(available: geometry.size.width, columns: visible, saved: state.widths)
                    let others = visible.filter { $0 != .title }.reduce(0.0) { $0 + (fitted[$1.rawValue] ?? $1.width) }
                    let overhead = Double(80 + visible.count * 10)
                    let titleWidth = fitted["title"] ?? 180
                    ScrollView(.horizontal) {
                        VStack(alignment: .leading, spacing: 0) {
                            columns(widths: fitted).font(theme.controlFont).foregroundStyle(RemileStyle.secondaryInk)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
                                .padding(.trailing, ScrollContentSpacing.gutter)
                            WorkspaceRule()
                            referenceRows(widths: fitted)
                        }.frame(width: max(geometry.size.width, titleWidth + others + overhead), height: geometry.size.height)
                            .background(ReferenceHorizontalScrollPolicy().frame(width: 0, height: 0))
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                }.coordinateSpace(name: "reference.columns")
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            .overlay(Rectangle().strokeBorder(RemileStyle.accent.opacity(state.dropTarget ? 0.6 : 0), lineWidth: 2).allowsHitTesting(false))
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $state.dropTarget) { providers in
                receive(providers)
            }
            .overlay(alignment: .bottom) {
                if let notice = model.importNotice {
                    importFeedback(notice)
                        .id(notice.id)
                        .transition(.offset(y: 6).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : RemileMotion.disclosure, value: model.importNotice?.id)
    }
    private func referenceRows(widths: [String: Double]?) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(model.items) { record in
                        VStack(spacing: 2) {
                            row(record, widths: widths)
                            if widths == nil { WorkspaceRule() }
                        }.id(record.id)
                    }
                }.scrollTargetLayout().padding(10).scrollContentGutter()
            }
            .scrollPosition(id: Binding(get: { state.listPosition }, set: { state.listPosition = $0 }))
            .onAppear {
                if let id = state.listPosition ?? model.selected {
                    state.listPosition = id
                    scroll.scrollTo(id)
                }
            }
            .onChange(of: referenceScrollRequest?.id) { _, _ in
                if let target = referenceScrollRequest?.target { scroll.scrollTo(target) }
            }
            .focusable()
            .focused($referenceListFocused)
            .focusEffectDisabled()
            .accessibilityLabel("Reference list")
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                let modified = press.modifiers.intersection([.command, .control, .option, .shift])
                guard modified.isEmpty, let id = model.moveSelection(down: press.key == .downArrow) else { return .ignored }
                scroll.scrollTo(id)
                return .handled
            }
            .onKeyPress(keys: [.return], phases: .down) { press in
                guard press.modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return .ignored }
                return openSelectedPDF() ? .handled : .ignored
            }
        }
    }
    private func focusReferenceSearch() {
        compactDetail = false
        librariesPresented = false
        referenceSearchFocused = true
    }

    private func revealReference(_ id: UUID) {
        state.listPosition = id
        referenceScrollRequest = ScrollRequest(target: id)
    }

    private func find(_ action: NSTextFinder.Action) {
        switch action {
        case .showFindInterface: focusReferenceSearch()
        case .nextMatch, .previousMatch:
            if let id = model.moveSelection(down: action == .nextMatch) {
                revealReference(id)
                if !compactDetail { referenceListFocused = true }
            } else { focusReferenceSearch() }
        default: break
        }
    }
    private func openSelectedPDF() -> Bool {
        guard !model.showingTrash, !model.busy, let record = model.selection else { return false }
        let preview = model.previewAttachments[record.id]
        guard let attachment = record.attachments.first(where: { $0.id == preview }) ?? record.attachments.first else { return false }
        model.openAttachment(attachment, from: record, page: model.previewPages[attachment.id] ?? 0, openPDF: openPDF)
        return true
    }
    private func row(_ record: ReferenceRecord, widths: [String: Double]?) -> some View {
        Button {
            let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
            model.select(record.id, extending: flags.contains(.command), range: flags.contains(.shift))
            referenceListFocused = true
        } label: {
            HStack(spacing: Self.columnSpacing) {
                ReferenceKindIcon(kind: .classify(record), hasAttachment: !record.attachments.isEmpty).frame(width: 22)
                if let widths {
                    columnCells(record, widths: widths).lineLimit(1)
                } else {
                    CompactReferenceTitle(record: record, library: model.selectedLibrary == ReferenceLibrary.allID
                                          ? model.libraries.first { $0.id == record.library }?.name
                                          : nil)
                }
            }.font(RemileType.callout).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 9)
                .background(model.selectedIDs.contains(record.id) ? RemileStyle.accent.opacity(0.18) : model.duplicates[record.id] != nil ? RemileStyle.accent.opacity(0.07) : .clear,
                            in: RoundedRectangle(cornerRadius: theme.controlRadius))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .opacity(draggingFiles && state.hoveredRecord != record.id ? 0.6 : 1)
            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius)
                .strokeBorder(RemileStyle.accent.opacity(state.hoveredRecord == record.id ? 1 : 0), lineWidth: 2).allowsHitTesting(false))
            .animation(reduceMotion ? nil : RemileMotion.feedback, value: draggingFiles)
            .animation(reduceMotion ? nil : RemileMotion.feedback, value: state.hoveredRecord)
            .overlay { ReferenceContextMenu { referenceMenu(for: record) }.accessibilityHidden(true) }
            .disabled(model.busy)
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: rowTarget(record.id)) { receive($0, target: record, pdfOnly: true) }
    }
    func referenceMenu(for record: ReferenceRecord) -> NSMenu? {
        guard !model.busy else { return nil }
        let menu = NSMenu()
        let chosen = model.contextRecords(record)
        if model.showingTrash || record.trashed != nil {
            if chosen.count == 1 {
                ReferenceContextMenu.add("Restore", to: menu, symbol: "arrow.uturn.backward") {
                    if let library = model.libraries.first(where: { ($0.id == record.library || $0.id == record.collectionID) && $0.trashed != nil }) {
                        model.restoreLibrary(library.id)
                    } else {
                        model.trash(record, restore: true)
                    }
                }
                menu.addItem(.separator())
            }
            addBibTeXActions(chosen, to: menu)
            if !model.repository.isReadOnly {
                menu.addItem(.separator())
                ReferenceContextMenu.add("Delete Permanently…", to: menu, symbol: "trash") {
                    if !chosen.isEmpty { state.deletion = .records(chosen) }
                }
            }
            return menu
        }
        if chosen.count == 1 {
            addReadActions(record, to: menu)
            menu.addItem(.separator())
        }
        if let findPDFsInSurf {
            let missing = papersMissingPDFs(chosen)
            if !missing.isEmpty {
                ReferenceContextMenu.add("Find PDFs in Surf", to: menu, symbol: "doc.text.magnifyingglass") {
                    findPDFsInSurf(missing)
                }
            }
        }
        addBibTeXActions(chosen, to: menu)
        menu.addItem(.separator())
        if chosen.count == 1 {
            ReferenceContextMenu.add("Edit…", to: menu, symbol: "square.and.pencil") { model.error = nil; state.editor = Entry(record: record) }
        }
        ReferenceContextMenu.add("Update metadata…", to: menu, symbol: "arrow.clockwise") {
            model.error = nil
            state.metadata = MetadataSelection(records: chosen)
        }
        if chosen.count == 1 {
            addReferenceManagement(record, to: menu)
        } else {
            if let records = model.selectedDuplicates(record) {
                ReferenceContextMenu.add("Merge selected…", to: menu, symbol: "square.stack") { state.duplicateReview = DuplicateGroup(records: records) }
            }
            addCitationKeyLocks(chosen, to: menu)
        }
        return menu
    }

    private func papersMissingPDFs(_ records: [ReferenceRecord]) -> [ReferenceRecord] {
        records.filter { $0.attachments.isEmpty && !SurfSearch.opensAtSource($0) }
    }

    private func addBibTeXActions(_ records: [ReferenceRecord], to menu: NSMenu) {
        ReferenceContextMenu.add("Copy BibTeX", to: menu, symbol: "doc.on.clipboard") { model.copy(records) }
        ReferenceContextMenu.add("Export BibTeX…", to: menu, symbol: "square.and.arrow.up") { model.export(records) }
    }

    private func addReadActions(_ record: ReferenceRecord, to menu: NSMenu) {
        func open(_ attachment: ReferenceAttachment) {
            model.openAttachment(attachment, from: record, page: model.previewPages[attachment.id] ?? 0, openPDF: openPDF)
        }
        if record.attachments.count == 1, let attachment = record.attachments.first {
            ReferenceContextMenu.add("Open PDF", to: menu, symbol: "doc.richtext") { open(attachment) }
        } else if !record.attachments.isEmpty {
            ReferenceContextMenu.submenu("Open PDF", in: menu, symbol: "doc.richtext") { pdf in
                for attachment in record.attachments {
                    ReferenceContextMenu.add(attachment.name, to: pdf) { open(attachment) }
                }
            }
        }
        ReferenceContextMenu.add("View source", to: menu, symbol: "doc.text.magnifyingglass") { state.evidence = record }
        if record.attachments.count == 1, let attachment = record.attachments.first {
            ReferenceContextMenu.add("Reveal in Finder", to: menu, symbol: "folder") { model.revealAttachment(attachment) }
        } else if !record.attachments.isEmpty {
            ReferenceContextMenu.submenu("Reveal in Finder", in: menu, symbol: "folder") { finder in
                for attachment in record.attachments {
                    ReferenceContextMenu.add(attachment.name, to: finder) { model.revealAttachment(attachment) }
                }
            }
        }
    }

    private func addReferenceManagement(_ record: ReferenceRecord, to menu: NSMenu) {
        ReferenceContextMenu.submenu("PDF", in: menu) { pdf in
            ReferenceContextMenu.add("Find a paper…", to: pdf, symbol: "doc.text.magnifyingglass") { model.error = nil; state.paperTarget = record; state.paperSearch = true }
            ReferenceContextMenu.add("Attach PDF…", to: pdf, symbol: "paperclip") { model.chooseFiles(target: record) }
            if !record.attachments.isEmpty {
                pdf.addItem(.separator())
                ReferenceContextMenu.add(record.attachments.count == 1 ? "Remove attachment" : "Remove attachments…", to: pdf, symbol: "minus.circle") { removeAttachments(record) }
            }
        }
        if let ids = model.duplicates[record.id] {
            ReferenceContextMenu.add("Review duplicates…", to: menu, symbol: "square.stack") {
                state.duplicateReview = DuplicateGroup(records: model.records.filter { ids.contains($0.id) })
            }
        }
        menu.addItem(.separator())
        ReferenceContextMenu.add("Duplicate", to: menu, symbol: "plus.square.on.square") { model.duplicate(record) }
        let libraries = model.activeLibraries
        let destinations = libraries.filter { $0.parentID == nil && $0.id != record.library }
        if !destinations.isEmpty {
            ReferenceContextMenu.submenu("Copy to library", in: menu) { destination in
                for library in destinations {
                    ReferenceContextMenu.add(library.name, to: destination) { model.duplicate(record, to: library.id) }
                }
            }
        }
        let collections = libraries.filter { $0.parentID == record.library && $0.id != record.collectionID }
        if record.collectionID != nil || !collections.isEmpty {
            ReferenceContextMenu.submenu("Move to collection", in: menu) { destination in
                if record.collectionID != nil { ReferenceContextMenu.add("Library", to: destination) { model.move(record, to: nil) } }
                for collection in collections {
                    ReferenceContextMenu.add(collection.name, to: destination) { model.move(record, to: collection.id) }
                }
            }
        }
        menu.addItem(.separator())
        ReferenceContextMenu.add("Regenerate citation key", to: menu, symbol: "key") { model.regenerate(record) }
        addCitationKeyLocks([record], to: menu)
        menu.addItem(.separator())
        ReferenceContextMenu.add("Move to Trash", to: menu, symbol: "trash") { model.trash(record) }
    }
    private func addCitationKeyLocks(_ records: [ReferenceRecord], to menu: NSMenu) {
        if records.contains(where: { $0.citationKeyLocked != true }) {
            ReferenceContextMenu.add("Lock citation key", to: menu) { model.setKeyLock(records, locked: true) }
        }
        if records.contains(where: { $0.citationKeyLocked == true }) {
            ReferenceContextMenu.add("Unlock citation key", to: menu) { model.setKeyLock(records, locked: false) }
        }
    }
    private static let columnSpacing: CGFloat = 10
    private static let resizeHitWidth: CGFloat = 16

    private func columns(widths: [String: Double]) -> some View {
        HStack(spacing: Self.columnSpacing) {
            Color.clear.frame(width: 22, height: 1)
            columnCells(nil, widths: widths)
        }.frame(height: DocumentTabMetrics.height)
    }
    @ViewBuilder private func columnCells(_ record: ReferenceRecord?, widths: [String: Double]) -> some View {
        let columns = ReferenceColumn.visible(columnSource)
        let selected = record.map { model.selectedIDs.contains($0.id) } ?? false
        let detailInk = selected ? RemileStyle.ink : RemileStyle.secondaryInk
        ForEach(columns) { column in
            let fitted = widths[column.rawValue] ?? column.width
            let centeredValue = column == .year || column == .type
            Group {
                if let record {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(column.displayedValue(record)).foregroundStyle(column == .title ? RemileStyle.ink : detailInk)
                        if column == .title, model.selectedLibrary == ReferenceLibrary.allID {
                            Text(model.libraries.first(where: { $0.id == record.library })?.name ?? "")
                                .font(RemileType.caption).foregroundStyle(detailInk)
                        }
                    }
                }
                else {
                    Button { model.sort(by: column) } label: {
                        let sorted = model.sorting.column == column
                        let chevron = sorted ? (model.sorting.ascending ? "chevron.up" : "chevron.down") : nil
                        let short = column == .author ? "Author" : column == .publication ? "Publication" : column.label
                        ViewThatFits(in: .horizontal) {
                            columnHeading(column.label, chevron: chevron).fixedSize()
                            if short != column.label { columnHeading(short, chevron: chevron).fixedSize() }
                            columnHeading(short, chevron: chevron)
                        }
                        .fontWeight(sorted ? .semibold : .regular)
                        .foregroundStyle(sorted ? RemileStyle.accent : RemileStyle.secondaryInk)
                        .frame(maxWidth: .infinity, minHeight: DocumentTabMetrics.height, alignment: column == .title ? .leading : .center)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel(column.label)
                        .accessibilityValue(model.sorting.column == column ? (model.sorting.ascending ? "Ascending" : "Descending") : "Not sorted")
                        .remileHelp("Sort by " + column.label)
                }
            }.frame(width: fitted, alignment: centeredValue || record.map { column.value($0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } == true ? .center : .leading)
                .overlay(alignment: .trailing) {
                    if record == nil {
                        resize(column, current: fitted).offset(x: (Self.columnSpacing + Self.resizeHitWidth) / 2)
                    }
                }
        }
    }

    private func columnHeading(_ title: String, chevron: String?) -> some View {
        HStack(spacing: 3) {
            Text(title).lineLimit(1)
            if let chevron {
                SymbolIcon(systemName: chevron, slot: 11, pointSize: 9).accessibilityHidden(true)
            }
        }
    }

    private func resize(_ column: ReferenceColumn, current: Double) -> some View {
        Color.clear.frame(width: Self.resizeHitWidth, height: 28).contentShape(Rectangle())
            .overlay(Rectangle().fill(RemileStyle.divider(contrast)).frame(width: 1, height: 12))
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("reference.columns")).onChanged { event in
                if state.widthStarts[column.rawValue] == nil { state.widthStarts[column.rawValue] = current }
                state.widths[column.rawValue] = ReferenceColumnWidths.clamp((state.widthStarts[column.rawValue] ?? current) + event.translation.width, column: column)
            }.onEnded { _ in
                state.widthStarts[column.rawValue] = nil; savedWidths = ReferenceColumnWidths.encode(state.widths)
            })
            .onTapGesture(count: 2) { state.widths[column.rawValue] = nil; savedWidths = ReferenceColumnWidths.encode(state.widths) }
            .accessibilityElement().accessibilityLabel("Resize " + column.label).accessibilityValue("\(Int(current)) points")
            .accessibilityAdjustableAction { direction in
                state.widths[column.rawValue] = ReferenceColumnWidths.clamp(current + (direction == .increment ? 20 : -20), column: column)
                savedWidths = ReferenceColumnWidths.encode(state.widths)
            }.remileHelp("Resize " + column.label)
            .columnResizePointer()
    }
    private func removeAttachments(_ record: ReferenceRecord) {
        model.error = nil
        if record.attachments.count == 1 { model.removeAttachments(Set(record.attachments.map(\.id)), from: record) }
        else { state.attachments = record }
    }
    @ViewBuilder private var preview: some View {
        if let record = model.selection {
            ReferencePreview(record: record, model: model, openPDF: openPDF,
                             addFiles: { model.chooseFiles(target: record) },
                             removeFiles: { removeAttachments(record) },
                             editDetails: { model.error = nil; state.editor = Entry(record: record) }).id(record.id)
                .overlay(Rectangle().strokeBorder(RemileStyle.accent.opacity(state.previewTarget ? 0.8 : 0), lineWidth: 2).allowsHitTesting(false))
                .onDrop(of: [UTType.fileURL.identifier], isTargeted: $state.previewTarget) { receive($0, target: record, pdfOnly: true) }
        } else {
            Text("Select a reference").font(RemileType.callout).foregroundStyle(RemileStyle.secondaryInk)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(theme.pane)
        }
    }
}

/// Keep deliberate horizontal scrolling, but avoid sideways elastic movement.
private struct ReferenceHorizontalScrollPolicy: NSViewRepresentable {
    final class Marker: NSView {
        private weak var configured: NSScrollView?
        private var previousElasticity: NSScrollView.Elasticity?
        private var previousPredominantAxis: Bool?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configure()
        }
        override func viewWillMove(toSuperview newSuperview: NSView?) {
            if newSuperview == nil { restore() }
            super.viewWillMove(toSuperview: newSuperview)
        }
        func configure() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, let scroll = self.enclosingScrollView else { return }
                if self.configured !== scroll {
                    self.restore()
                    self.configured = scroll
                    self.previousElasticity = scroll.horizontalScrollElasticity
                    self.previousPredominantAxis = scroll.usesPredominantAxisScrolling
                }
                scroll.horizontalScrollElasticity = .none
                scroll.usesPredominantAxisScrolling = true
            }
        }
        func restore() {
            if let configured {
                if let previousElasticity { configured.horizontalScrollElasticity = previousElasticity }
                if let previousPredominantAxis { configured.usesPredominantAxisScrolling = previousPredominantAxis }
            }
            configured = nil
            previousElasticity = nil
            previousPredominantAxis = nil
        }
    }
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) { view.configure() }
    static func dismantleNSView(_ view: Marker, coordinator: ()) { view.restore() }
}
