import SwiftUI

/// Read the catalogue only while requested. No polling or duplicate attachment loading.
struct ReferencePicker: View {
    let format: ReferenceCitation.Format
    var insert: ((ReferenceRecord, String) throws -> Void)? = nil
    var bibliographies: [String] = []
    var context = "shared"
    var changed: () -> Void = {}
    var saveChoice: ((ReferenceCitationPreferences.Choice) throws -> Void)?
    var closeDialog: (() -> Void)?
    var embeddedClose: (() -> Void)?
    var openEvidence: ((ReferenceRecord, (() throws -> Void)?) -> Void)?
    @RemileDismiss private var dismiss
    @Environment(\.workspaceVisualTheme) private var theme
    @FocusState private var queryFocused: Bool
    @StateObject private var state = Presentation()
    private final class Presentation: ObservableObject {
        var lastChoice: ReferenceCitationPreferences.Choice?
        @Published var evidence: ReferenceRecord?
        @Published var matches: [ReferenceRecord] = []
        var filteredQuery = ""
        var entries: [ReferenceCitationIndex.Entry] = []
        @Published var libraries: [ReferenceLibrary] = []
        @Published var selected = Set<UUID>()
        @Published var query = ""
        @Published var message: String?
        @Published var loading = true
        @Published var loadingZotero = false
        @Published var bibliography = ""
    }
    var availableSize: CGSize?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if embeddedClose == nil {
                HStack {
                    RemileDialogTitle("Reference")
                    if !state.loading && !state.libraries.isEmpty {
                        PreferenceHelp("Citation help", text: format == .latex
                                       ? "In LaTeX, type inside \\cite{} to find and insert a reference."
                                       : "Bibliography rendering depends on your export tool.")
                    }
                    Spacer()
                    Button("Done", action: close).buttonStyle(RemileActionStyle()).keyboardShortcut(.cancelAction)
                }
                WorkspaceRule(subdued: true)
            }
            if state.loading { PreferenceProgress("Loading references…").frame(maxHeight: .infinity) }
            else if state.libraries.isEmpty { Text("Add a library in Reference to begin.").foregroundStyle(.secondary) }
            else {
                HStack {
                    if embeddedClose == nil { Text("Use for citations").font(RemileType.callout) }
                    libraryMenu
                    Spacer()
                }
                if insert != nil, format == .latex, bibliographies.count > 1 {
                    bibliographyPicker
                }
                WorkspaceQueryField(hasQuery: !state.query.isEmpty, isFocused: queryFocused, clear: {
                    state.query = ""
                    queryFocused = true
                }) {
                    TextField("Find a reference", text: $state.query).focused($queryFocused)
                        .onAppear { queryFocused = true }
                        .onSubmit {
                            guard let insert, let match = returnMatch else { return }
                            insertRecord(match, using: insert)
                        }
                }
                if state.matches.isEmpty {
                    RemileEmptyState(state.query.isEmpty ? "No references in the selected libraries" : "No matching references")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    results
                }
            }
            if state.loadingZotero { PreferenceProgress("Reading Zotero…") }
            if let message = state.message { Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(embeddedClose == nil ? 20 : 14)
        .frame(width: embeddedClose == nil ? RemileDialogSize.management.width(in: availableSize?.width ?? 632) : nil,
               height: embeddedClose == nil ? RemileDialogSize.management.height(520, in: availableSize?.height ?? 552) : nil)
        .frame(maxWidth: embeddedClose == nil ? nil : .infinity, maxHeight: embeddedClose == nil ? nil : .infinity, alignment: .topLeading)
        .background(embeddedClose == nil ? theme.canvas : theme.pane).tint(RemileStyle.accent)
        .remileSheet(item: $state.evidence) { ReferenceEvidenceView(record: $0, format: format) }
        .onExitCommand { close() }
        .task {
            await loadReferences()
            await watchReferences()
        }
        .onChange(of: state.selected) { if !state.loading { filter(); remember() } }
        .onChange(of: state.query) { filter() }
        .onChange(of: state.bibliography) { if !state.loading { remember() } }
    }

    private var returnMatch: ReferenceRecord? {
        guard !state.loadingZotero, state.filteredQuery == state.query, state.matches.count == 1,
              !state.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return state.matches.first
    }

    private var results: some View {
        List(state.matches) { record in
            VStack(alignment: .leading, spacing: 6) {
                Text(record.displayTitle).font(.headline)
                if let origin = ZoteroCitationSources.origin(record) {
                    Text(origin + (state.libraries.first(where: { $0.id == record.library })?.source?.hasPrefix("zotero:") == true ? " · Connected" : " · Reference copy")).font(RemileType.caption).foregroundStyle(.secondary)
                }
                Text([record.displayContributors, record.year].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                HStack {
                    if embeddedClose == nil { Text(record.citationKey).font(.caption.monospaced()).textSelection(.enabled) }
                    Spacer()
                    Button {
                        if let openEvidence {
                            let insertion = insert.map { insert in { try insertChoice(record, using: insert) } }
                            openEvidence(record, insertion)
                        } else {
                            state.evidence = record
                        }
                    } label: { SymbolIcon(systemName: "doc.text.magnifyingglass") }.buttonStyle(RemileToolStyle()).accessibilityLabel("View source").remileHelp("View source")
                    Button { perform { let text = try ReferenceCitation.text(record, format: format); NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string); state.message = "Citation copied." } } label: { SymbolIcon(systemName: "doc.on.doc") }.buttonStyle(RemileToolStyle()).accessibilityLabel("Copy citation").remileHelp("Copy citation")
                    if let insert, format == .markdown || embeddedClose != nil {
                        Button(returnMatch == nil || !queryFocused ? "Insert citation" : "Insert citation  ↩") { insertRecord(record, using: insert) }
                            .buttonStyle(RemileActionStyle(emphasis: .primary))
                            .accessibilityLabel("Insert citation")
                    }
                }
            }.padding(.vertical, 6)
        }.listStyle(.plain).scrollContentBackground(.hidden).background(theme.pane)
    }

    private func loadReferences() async {
        let remembered = ReferenceCitationPreferences.read(context)
        state.selected = remembered.libraries != nil || remembered.library != nil ? remembered.selectedLibraries : [ReferenceLibrary.primaryID]
        state.bibliography = ReferenceCitationPreferences.destination(bibliographies, preferred: remembered.bibliography) ?? ""
        do {
            let worker = Task.detached(priority: .userInitiated) {
                let snapshot = try ReferenceRepository().snapshot()
                let hidden = Set(snapshot.libraries.filter { $0.trashed != nil }.map(\.id))
                let libraries = snapshot.libraries.filter { !hidden.contains($0.id) && $0.parentID.map(hidden.contains) != true }
                let records = snapshot.records.filter { $0.trashed == nil && !hidden.contains($0.library) && $0.collectionID.map(hidden.contains) != true }
                try Task.checkCancellation()
                return (libraries + ZoteroCitationSources.libraries, ReferenceCitationIndex(records, byTitle: true))
            }
            let (libraries, index) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            state.libraries = libraries; state.entries = index.entries
            state.selected.formIntersection(Set(libraries.map(\.id)))
            if state.selected.isEmpty, remembered.libraries == nil, let first = libraries.first { state.selected = [first.id] }
        } catch { if !Task.isCancelled { state.message = error.localizedDescription } }
        guard !Task.isCancelled else { return }
        filter()
        state.loading = false
        if state.message == nil {
            if saveChoice != nil { state.lastChoice = currentChoice }
            else { remember() }
        }
        if !ZoteroCitationSources.libraries.isEmpty {
            state.loadingZotero = true
            defer { state.loadingZotero = false }
            do {
                let external = try await ZoteroCitationSources.shared.records()
                try Task.checkCancellation()
                state.entries += ReferenceCitationIndex(external, byTitle: true).entries
                filter()
            } catch { if !Task.isCancelled { state.message = error.localizedDescription } }
        }
    }

    private func watchReferences() async {
        let repository = ReferenceRepository()
        guard let changes = try? DirectoryChanges(repository.root) else { return }
        defer { changes.cancel() }
        for await _ in changes.events {
            guard !Task.isCancelled else { return }
            let local = await Task.detached(priority: .utility) {
                (try? ReferenceEvidence.active(repository)).map { ReferenceCitationIndex($0, byTitle: true).entries }
            }.value
            guard !Task.isCancelled else { return }
            if let local {
                let connected = Set(ZoteroCitationSources.libraries.map(\.id))
                state.entries = local + state.entries.filter { connected.contains($0.record.library) }
                filter()
            }
        }
    }

    private var bibliographyPicker: some View {
        RemileMenuPicker(title: "Bibliography", value: state.bibliography.isEmpty ? "Choose a .bib file" : state.bibliography,
                         selection: $state.bibliography, options: [""] + bibliographies,
                         label: { $0.isEmpty ? "Choose a .bib file" : $0 })
    }

    private func insertRecord(_ record: ReferenceRecord, using insert: (ReferenceRecord, String) throws -> Void) {
        perform { try insertChoice(record, using: insert) }
    }

    private func insertChoice(_ record: ReferenceRecord, using insert: (ReferenceRecord, String) throws -> Void) throws {
        try insert(record, state.bibliography)
        close()
    }

    private func close() {
        if let embeddedClose { embeddedClose() }
        else if let closeDialog { closeDialog() }
        else { dismiss() }
    }

    private func libraryName(_ library: ReferenceLibrary) -> String {
        let prefix = "Zotero · "
        return library.source?.hasPrefix("zotero:") == true && library.name.hasPrefix(prefix)
            ? String(library.name.dropFirst(prefix.count)) : library.name
    }

    private var libraryMenu: some View {
        let local = state.libraries.filter { $0.source?.hasPrefix("zotero:") != true }
        let zotero = state.libraries.filter { $0.source?.hasPrefix("zotero:") == true }
        return RemileCommandMenu(title: "Reference libraries", commands: (local + zotero).map { library in
            .init(title: libraryName(library), checked: state.selected.contains(library.id),
                  startsGroup: !local.isEmpty && library.id == zotero.first?.id) {
                if state.selected.remove(library.id) == nil { state.selected.insert(library.id) }
            }
        }) {
            SymbolLabel(selectionTitle, systemImage: "books.vertical").lineLimit(1)
        }
        .remileHelp("Choose one or more libraries for this document's citation suggestions.")
    }
    private func filter() {
        state.filteredQuery = state.query
        let words = ReferenceCitationIndex.fold(state.query).split(whereSeparator: \.isWhitespace).map(String.init)
        state.matches = state.entries.filter { entry in
            ReferenceCitationPreferences.includes(entry.record, libraries: state.selected) && words.allSatisfy { entry.search.contains($0) }
        }.map(\.record)
    }
    private var currentChoice: ReferenceCitationPreferences.Choice {
        let ids = state.selected.sorted { $0.uuidString < $1.uuidString }
        return .init(library: ids.first, bibliography: state.bibliography.isEmpty ? nil : state.bibliography, libraries: ids)
    }
    private func remember() {
        let choice = currentChoice
        if let saveChoice {
            guard state.lastChoice != choice else { return }
            do { try saveChoice(choice); state.lastChoice = choice }
            catch { state.message = error.localizedDescription }
            return
        }
        ReferenceCitationPreferences.write(choice, context: context)
        changed()
    }
    private var selectionTitle: String {
        let names = state.libraries.filter { state.selected.contains($0.id) }.map(\.name)
        let zotero = state.libraries.contains { state.selected.contains($0.id) && $0.source?.hasPrefix("zotero:") == true }
        return names.isEmpty ? "Choose libraries…" : names.count == 1 ? names[0] : "\(names.count) sources" + (zotero ? " · Zotero included" : "")
    }
    private func perform(_ action: () throws -> Void) { do { try action() } catch { state.message = error.localizedDescription } }
}
