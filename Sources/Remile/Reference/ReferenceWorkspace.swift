import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ReferenceWorkspace: View {
    @RemileMotionDisabled private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @ObservedObject var model: ReferenceModel
    let goHome: (() -> Void)?
    var openPDF: (URL, Int) -> Void = { _, _ in }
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
        @Published var widths = ReferenceColumnWidths.decode(UserDefaults.standard.string(forKey: ReferenceColumnWidths.preference) ?? "{}")
        var widthStarts: [String: Double] = [:]
        @Published var settings = false
        @Published var regenerate = false
        @Published var addingLibrary = false
        @Published var renamingLibrary: ReferenceLibrary?
        @Published var libraryName = ""
        var nameDraftID = UUID()
        var savingName = false
        @Published var deletingLibrary: ReferenceLibrary?
        @Published var duplicateReview: DuplicateGroup?
        @Published var parentLibrary: UUID?
        @Published var emptyTrash = false
        @Published var permanentlyDeleting: [ReferenceRecord] = []
        @Published var connectingLibrary: ReferenceLibrary?
    }
    @FocusState private var namingLibrary: Bool
    @FocusState private var referenceListFocused: Bool
    @FocusState private var referenceSearchFocused: Bool
    @AppStorage(ReferenceColumnWidths.preference) private var savedWidths = "{}"
    @AppStorage(ReferenceColumn.preference) private var columnSource = ReferenceColumn.defaults
    @AppStorage("reference.libraryExpanded") private var libraryExpanded = true
    @AppStorage("reference.libraryExpanded.defaultOpen") private var libraryDefaultApplied = false
    @AppStorage("reference.zoteroExpanded") private var zoteroExpanded = true
    @AppStorage("reference.harbourExpanded") private var harbourExpanded = true
    private struct Entry: Identifiable { let id = UUID(); var record: ReferenceRecord?; var citation = "" }
    private struct MetadataSelection: Identifiable { let id = UUID(); let records: [ReferenceRecord] }
    private struct DuplicateGroup: Identifiable { let id = UUID(); let records: [ReferenceRecord] }
    private var toolbar: some View {
        let hasRecords = model.hasActiveLibraryRecords
        let canEdit = !model.repository.isReadOnly
        return HStack(spacing: RemileControl.spacing) {
            if let goHome { WorkspaceBackButton(title: "Back to Home", action: goHome) }
            Text("Reference").font(RemileType.heading)
            if !canEdit {
                Button(enablingEdits ? "Checking Library…" : "Enable Editing") {
                    enablingEdits = true
                    Task {
                        defer { enablingEdits = false }
                        await model.allowEditsOnThisMac()
                    }
                }.buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(enablingEdits || model.busy)
                    .remileHelp("Edit on one Mac at a time after the library syncs")
            }
            Spacer()
            Menu {
                if model.libraries.first(where: { $0.id == model.selectedLibrary })?.source == "remarkable" {
                    Button("Choose reMarkable folders…") { showRemarkable = true }.disabled(!remarkableEnabled)
                }
                Button("Find a paper…") { model.error = nil; state.paperTarget = nil; state.paperSearch = true }
                Button("Import files…") { model.chooseFiles() }
                Button("Add manually…") { model.error = nil; state.editor = Entry() }
                Button("Paste BibTeX…") { model.error = nil; state.editor = Entry(citation: NSPasteboard.general.string(forType: .string) ?? "") }
            } label: { SymbolLabel("Add", systemImage: "plus") }.fixedSize().disabled(!canEdit)
            Button { model.undo() } label: { SymbolIcon(systemName: "arrow.uturn.backward") }.disabled(!canEdit || !model.canUndo).accessibilityLabel("Undo").remileHelp("Undo the last Reference change")
            Button { model.undo(redo: true) } label: { SymbolIcon(systemName: "arrow.uturn.forward") }.disabled(!canEdit || !model.canRedo).accessibilityLabel("Redo").remileHelp("Redo the last Reference change")
            Button { model.error = nil; state.cleanup = true } label: { SymbolLabel("Clean up", systemImage: "wand.and.stars") }.disabled(!canEdit || !hasRecords || model.showingTrash || model.busy)
            Button { state.regenerate = true } label: { SymbolLabel("Keys", systemImage: "key") }.disabled(!canEdit || !hasRecords).remileHelp("Regenerate library citation keys")
        }.font(RemileType.control).buttonStyle(RemileToolStyle()).padding(.horizontal, 16).padding(.vertical, 6).disabled(model.busy)
    }
    var body: some View {
        VStack(spacing: 0) {
            toolbar.labelStyle(.iconOnly).background(RemileStyle.editorBar)
            GeometryReader { window in
                let side = WorkspaceLayout.referenceSide(window.size.width)
                ReaderSplit(initial: side, minimum: 180, maximum: 380, minimumContent: 480, label: "reference libraries", revealToken: state.paneReset.uuidString, paneSurface: RemileStyle.sidebar, pane: { sidebar }, content: {
                    GeometryReader { geometry in
                        if geometry.size.width < 700 {
                            VStack(spacing: 0) {
                                list
                                if model.selection != nil {
                                    preview.frame(height: geometry.size.height * 0.48)
                                }
                            }
                        } else {
                            ReaderSplit(side: .trailing, isPresented: !model.items.isEmpty, initial: side, minimum: 180, maximum: 420, minimumContent: 380, label: "reference preview", revealToken: state.paneReset.uuidString, paneSurface: RemileStyle.sidebar, pane: {
                                if !model.items.isEmpty { preview }
                            }, content: { list })
                        }
                    }
                })
            }
            if model.recognising {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Looking up reference details…").font(RemileType.caption)
                    Spacer()
                    Button("Cancel") { model.cancelRecognition() }
                }.padding(8).background(RemileStyle.editorBar)
            }
            if remarkable.busy || zotero.busy {
                HStack(spacing: RemileControl.spacing) {
                    ProgressView().controlSize(.small)
                    Text(remarkable.busy ? remarkable.phase : zotero.phase).font(RemileType.caption)
                    Spacer()
                    Button("Cancel") { remarkable.cancel(); zotero.cancel() }
                }.padding(8).background(RemileStyle.editorBar)
            }
            if let notice = model.notice {
                HStack { Text(notice).font(RemileType.caption); Spacer(); Button("Dismiss") { model.notice = nil } }.padding(10)
            }
            if let error = model.error {
                HStack { Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning).textSelection(.enabled); Spacer(); Button { model.error = nil } label: { SymbolIcon(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Dismiss message") }.padding(10).background(RemileStyle.editorBar)
            }
        }.focusedSceneValue(\.workspaceActions, WorkspaceActions(restorePanes: { state.paneReset = UUID() },
            find: find, findAllowsReplace: false, findAllowsSelection: false))
        .font(RemileType.control).background(RemileStyle.background).tint(RemileStyle.accent)
            .overlay(Color.black.opacity(draggingFiles ? 0.10 : 0).allowsHitTesting(false))
            .overlay(alignment: .bottomTrailing) {
                if model.busy || model.openingAttachment {
                    DeferredProgress {
                        ProgressView(model.openingAttachment ? "Opening PDF…" : "Updating Reference…")
                            .controlSize(.small).padding(10)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: RemileRadius.control))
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
            .alert("Regenerate library citation keys?", isPresented: $state.regenerate) {
                Button("Cancel", role: .cancel) { }
                Button("Regenerate all") { model.regenerate() }
            } message: { Text("Update any changed keys in your documents.") }
            .alert("Move to Reference Trash?", isPresented: Binding(get: { state.deletingLibrary != nil }, set: { if !$0 { state.deletingLibrary = nil } })) {
                Button("Cancel", role: .cancel) { state.deletingLibrary = nil }
                Button("Move to Trash", role: .destructive) { if let library = state.deletingLibrary { model.deleteLibrary(library) }; state.deletingLibrary = nil }
            } message: { Text("You can restore ‘\(state.deletingLibrary?.name ?? "")’ and its references.") }
            .alert("Delete permanently?", isPresented: Binding(get: { !state.permanentlyDeleting.isEmpty },
                                                               set: { if !$0 { state.permanentlyDeleting = [] } })) {
                Button("Cancel", role: .cancel) { state.permanentlyDeleting = [] }
                Button("Delete Permanently", role: .destructive) {
                    model.deleteTrashedRecords(state.permanentlyDeleting)
                    state.permanentlyDeleting = []
                }
            } message: {
                let count = state.permanentlyDeleting.count
                Text(count == 1 ? "Permanently deletes this reference and its unshared PDFs."
                                : "Permanently deletes these \(count) references and their unshared PDFs.")
            }
            .alert("Empty Trash?", isPresented: $state.emptyTrash) {
                Button("Cancel", role: .cancel) { }
                Button("Empty Trash", role: .destructive) { model.emptyTrash() }
            } message: { Text("Permanently deletes trashed items and unreferenced PDFs.") }
            .sheet(isPresented: $showRemarkable) {
                RemarkableConnection(model: remarkable, references: model, showReference: { showRemarkable = false })
            }
            .sheet(item: $state.connectingLibrary) { library in ReferenceLinkReview(model: model, library: library) }
            .sheet(item: $state.attachments) { record in ReferenceAttachments(model: model, recordID: record.id) }
            .sheet(item: $state.evidence) { record in ReferenceEvidenceView(record: record) }
            .sheet(isPresented: $state.paperSearch) { ReferencePaperSearch(model: model, target: state.paperTarget) }
            .sheet(item: $state.metadata) { selection in ReferenceCleanupReview(model: model, targets: selection.records) }
            .sheet(isPresented: $state.cleanup) { ReferenceCleanupReview(model: model) }
            .sheet(item: $state.editor) { entry in ReferenceEditor(model: model, record: entry.record, citation: entry.citation) }
            .sheet(item: $state.duplicateReview) { group in ReferenceDuplicateReview(model: model, records: group.records) }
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
            Button { model.importNotice = nil } label: {
                SymbolIcon(systemName: "xmark")
                    .frame(width: RemileControl.toolHit, height: RemileControl.toolHit)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Dismiss import message")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .foregroundStyle(RemileStyle.ink)
        .background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: RemileRadius.control))
        .overlay {
            RoundedRectangle(cornerRadius: RemileRadius.control)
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
                                DisclosureGroup("Libraries", isExpanded: $libraryExpanded) {
                                    Button { model.selectLibrary(ReferenceLibrary.allID) } label: {
                                        HStack {
                                            SymbolLabel("All references", systemImage: "books.vertical")
                                            Spacer()
                                            Text(String(model.allRecords.count)).font(RemileType.caption)
                                                .foregroundStyle(allSelected ? RemileStyle.ink : RemileStyle.secondaryInk)
                                        }.padding(10).background(allSelected ? RemileStyle.sidebarSelection : .clear, in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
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
                                        }.padding(10).background(model.showingTrash ? RemileStyle.sidebarSelection : .clear, in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityAddTraits(model.showingTrash ? .isSelected : []).contextMenu {
                                        Button("Empty Trash…", systemImage: "trash", role: .destructive) { state.emptyTrash = true }
                                            .disabled(model.busy || !model.canEmptyTrash)
                                    }
                                    if model.showingTrash {
                                        ForEach(model.deletedLibraries) { library in
                                            SymbolLabel(library.name, systemImage: "folder").padding(8)
                                                .frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.secondary)
                                                .contentShape(Rectangle())
                                                .accessibilityAction(named: "Restore") { model.restoreLibrary(library.id) }
                                                .contextMenu {
                                                    Button("Restore", systemImage: "arrow.uturn.backward") { model.restoreLibrary(library.id) }
                                                }
                                        }
                                    }
                                }.contextMenu {
                                    Button("Add library…", systemImage: "folder.badge.plus") { addLibrary() }
                                }
                            }.font(RemileType.callout).padding(10)
                        }.scrollContentGutter().frame(maxWidth: .infinity, alignment: .leading)
                            .contextMenu { Button("Add library…", systemImage: "folder.badge.plus") { addLibrary() } }
                    }.frame(maxHeight: .infinity)
                        .contextMenu { Button("Add library…", systemImage: "folder.badge.plus") { addLibrary() } }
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
                .popover(isPresented: $state.settings, arrowEdge: .trailing) { ReferenceSettings() }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(RemileStyle.sidebar)
    }
    private var libraryNameField: some View {
        let id = state.nameDraftID
        let save = { if state.nameDraftID == id { saveLibraryName() } }
        let cancel = { if state.nameDraftID == id { cancelLibraryName() } }
        return TextField(state.parentLibrary == nil ? "Library name" : "Collection name", text: $state.libraryName)
            .textFieldStyle(.roundedBorder).focused($namingLibrary).padding(6)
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
            HStack { SymbolLabel(library.name, systemImage: library.source == "remarkable" ? "scribble.variable" : (library.parentID == nil ? "tray.full" : "folder")).lineLimit(1); Spacer(minLength: 2); Text(String(count)).font(RemileType.caption).foregroundStyle(selected ? RemileStyle.ink : RemileStyle.secondaryInk) }
                .padding(10).background(selected ? RemileStyle.sidebarSelection : .clear, in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : []).accessibilityAction(named: "Rename") { renameLibrary(library) }
        }
        }.contextMenu {
            Button("Rename…", systemImage: "square.and.pencil") { renameLibrary(library) }
            if library.parentID == nil { Button("Add collection…", systemImage: "folder.badge.plus") { addLibrary(parent: library.id) } }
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
            Button("Copy as BibTeX", systemImage: "doc.on.clipboard") {
                model.copy(model.contents(library.id).filter { $0.trashed == nil })
            }.disabled(count == 0)
            Button("Export as BibTeX…", systemImage: "square.and.arrow.up") {
                model.export(model.contents(library.id).filter { $0.trashed == nil })
            }.disabled(count == 0)
            Button(library.parentID == nil ? "Copy library ID" : "Copy collection ID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(library.id.uuidString, forType: .string)
            }
            Divider()
            Button(library.parentID == nil ? "Delete library…" : "Delete collection…", systemImage: "trash", role: .destructive) { state.deletingLibrary = library }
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
            SymbolIcon(systemName: searching ? "magnifyingglass" : model.showingTrash ? "trash" : "books.vertical",
                       slot: RemileSymbol.emptySlot, pointSize: RemileSymbol.emptySize)
                .foregroundStyle(RemileStyle.accent).accessibilityHidden(true)
            Text(searching ? "No matching references" : emptyReferenceTitle).font(RemileType.heading)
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

    private var list: some View {
        VStack(spacing: 0) {
            TextField("Find a reference", text: $model.query).textFieldStyle(.roundedBorder)
                .focused($referenceSearchFocused).onSubmit {
                    if let first = model.items.first {
                        model.select(first.id, extending: false, range: false)
                        referenceListFocused = true
                    }
                }.padding(14)
            if model.items.isEmpty {
                emptyReferenceList
            } else {
                GeometryReader { geometry in
                    let visible = ReferenceColumn.visible(columnSource)
                    let fitted = ReferenceColumnWidths.fitted(available: geometry.size.width, columns: visible, saved: state.widths)
                    let others = visible.filter { $0 != .title }.reduce(0.0) { $0 + (fitted[$1.rawValue] ?? $1.width) }
                    let overhead = Double(80 + visible.count * 10)
                    let titleWidth = fitted["title"] ?? 180
                    ScrollView(.horizontal) {
                        VStack(alignment: .leading, spacing: 0) {
                            columns(widths: fitted).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
                                .padding(.trailing, ScrollContentSpacing.gutter).padding(.bottom, 8)
                            Rectangle().fill(RemileStyle.divider(contrast)).frame(height: 1)
                            referenceRows(widths: fitted)
                        }.frame(width: max(geometry.size.width, titleWidth + others + overhead), height: geometry.size.height)
                    }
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
    private func referenceRows(widths: [String: Double]) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(model.items) { record in row(record, widths: widths).id(record.id) }
                }.padding(10).scrollContentGutter()
            }
            .onAppear { if let id = model.selected { scroll.scrollTo(id) } }
            .onChange(of: referenceListFocused) { _, focused in
                if focused, let id = model.selected { scroll.scrollTo(id) }
            }
            .onChange(of: model.selected) { _, id in
                if referenceListFocused, let id { scroll.scrollTo(id) }
            }
            .focusable()
            .focused($referenceListFocused)
            .focusEffectDisabled()
            .accessibilityLabel("Reference list")
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                let modified = press.modifiers.intersection([.command, .control, .option, .shift])
                guard modified.isEmpty, model.moveSelection(down: press.key == .downArrow) != nil else { return .ignored }
                return .handled
            }
            .onKeyPress(keys: [.return], phases: .down) { press in
                guard press.modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return .ignored }
                return openSelectedPDF() ? .handled : .ignored
            }
        }
    }
    private func find(_ action: NSTextFinder.Action) {
        switch action {
        case .showFindInterface: referenceSearchFocused = true
        case .nextMatch, .previousMatch:
            if model.moveSelection(down: action == .nextMatch) != nil { referenceListFocused = true }
            else { referenceSearchFocused = true }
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
    private func row(_ record: ReferenceRecord, widths: [String: Double]) -> some View {
        Button {
            let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
            model.select(record.id, extending: flags.contains(.command), range: flags.contains(.shift))
            referenceListFocused = true
        } label: {
            HStack(spacing: Self.columnSpacing) {
                ReferenceKindIcon(kind: .classify(record), hasAttachment: !record.attachments.isEmpty).frame(width: 22)
                columnCells(record, widths: widths)
            }.font(RemileType.callout).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 9)
                .background(model.selectedIDs.contains(record.id) ? RemileStyle.accent.opacity(0.18) : model.duplicates[record.id] != nil ? RemileStyle.accent.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .opacity(draggingFiles && state.hoveredRecord != record.id ? 0.6 : 1)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(RemileStyle.accent.opacity(state.hoveredRecord == record.id ? 1 : 0), lineWidth: 2).allowsHitTesting(false))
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
                    state.permanentlyDeleting = chosen
                }
            }
            return menu
        }
        if chosen.count == 1 {
            addReadActions(record, to: menu)
            menu.addItem(.separator())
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
    private static let resizeHitWidth: CGFloat = 12

    private func columns(widths: [String: Double]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.columnSpacing) { Color.clear.frame(width: 22, height: 1); columnCells(nil, widths: widths) }
    }
    @ViewBuilder private func columnCells(_ record: ReferenceRecord?, widths: [String: Double]) -> some View {
        let columns = ReferenceColumn.visible(columnSource)
        let selected = record.map { model.selectedIDs.contains($0.id) } ?? false
        let detailInk = selected ? RemileStyle.ink : RemileStyle.secondaryInk
        ForEach(columns) { column in
            let fitted = widths[column.rawValue] ?? column.width
            let centered = record == nil ? column != .title : column == .year || column == .type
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
                        let chevron = model.sorting.ascending ? "chevron.up" : "chevron.down"
                        let label = column == .author && fitted < 110 ? "Author"
                            : column == .publication && fitted < 145 ? "Publication" : column.label
                        if centered {
                            let chevronThreshold: Double = column == .author ? 136 : column == .publication ? 170 : 76
                            let showsChevron = sorted && fitted >= chevronThreshold
                            Text(label).lineLimit(1)
                                .foregroundStyle(sorted ? RemileStyle.accent : RemileStyle.secondaryInk)
                                .padding(.horizontal, showsChevron ? RemileSymbol.detailSize + 4 : 0)
                                .frame(maxWidth: .infinity)
                                .overlay(alignment: .trailing) {
                                    if showsChevron {
                                        SymbolIcon(systemName: chevron, pointSize: RemileSymbol.detailSize)
                                            .foregroundStyle(RemileStyle.accent)
                                            .accessibilityHidden(true)
                                    }
                                }.contentShape(Rectangle())
                        } else {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(label)
                                if sorted { SymbolIcon(systemName: chevron, pointSize: RemileSymbol.detailSize).foregroundStyle(RemileStyle.accent) }
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                    }.buttonStyle(.plain)
                        .accessibilityLabel(column.label)
                        .accessibilityValue(model.sorting.column == column ? (model.sorting.ascending ? "Ascending" : "Descending") : "Not sorted")
                        .remileHelp("Sort by " + column.label)
                }
            }.frame(width: fitted, alignment: centered || record.map { column.value($0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } == true ? .center : .leading)
                .overlay(alignment: .trailing) {
                    if record == nil {
                        resize(column, current: fitted).offset(x: (Self.columnSpacing + Self.resizeHitWidth) / 2)
                    }
                }
        }
    }

    private func resize(_ column: ReferenceColumn, current: Double) -> some View {
        Color.clear.frame(width: Self.resizeHitWidth, height: 28).contentShape(Rectangle())
            .overlay(Rectangle().fill(RemileStyle.divider(contrast)).frame(width: 1, height: 12))
            .background(ResizeCursorRegion())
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
    }
    private func removeAttachments(_ record: ReferenceRecord) {
        model.error = nil
        if record.attachments.count == 1 { model.removeAttachments(Set(record.attachments.map(\.id)), from: record) }
        else { state.attachments = record }
    }
    @ViewBuilder private var preview: some View {
        if let record = model.selection {
            ReferencePreview(record: record, model: model, openPDF: openPDF, addFiles: { model.chooseFiles(target: record) }, removeFiles: { removeAttachments(record) }).id(record.id)
                .overlay(Rectangle().strokeBorder(RemileStyle.accent.opacity(state.previewTarget ? 0.8 : 0), lineWidth: 2).allowsHitTesting(false))
                .onDrop(of: [UTType.fileURL.identifier], isTargeted: $state.previewTarget) { receive($0, target: record, pdfOnly: true) }
        } else {
            Text("Select a reference").font(RemileType.callout).foregroundStyle(RemileStyle.secondaryInk)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(RemileStyle.sidebar)
        }
    }
}
