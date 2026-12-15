import SwiftUI
import AppKit

struct LibrarySearchView: View {
    @AppStorage("assistant.provider") private var assistantProvider = "Apple Intelligence"
    @AppStorage(SearchBoostPolicy.preference) private var boostingEnabled = true
    @ObservedObject private var network = NetworkAccessState.shared
    @AppStorage(SearchQuestion.spellingPreference) private var offerCorrections = true
    @ObservedObject var model: HomeModel
    let open: (URL) -> Void
    var goHome: (() -> Void)? = nil
    private var assistant: DocumentAssistant { model.assistant }
    @StateObject private var citationState = CitationState()
    private final class CitationState: ObservableObject { @Published var paneReset = UUID(); @Published var references = false; @Published var focus: AssistantCitation?; @Published var selectedPassages: [AssistantPassage] = []; @Published var settingsPresented = false }
    @AppStorage(SearchScope.bibliographyPreference) private var includeBibliography = false
    @RemileMotionDisabled private var reduceMotion
    @FocusState private var queryFocused: Bool
    @State private var filtersPresented = false
    @State private var filterDraft = LibrarySearchFilter()

    private var selection: Binding<String?> {
        Binding(get: { model.selectedHit?.id }, set: { id in selectResult(model.results.first { $0.id == id }) })
    }
    var body: some View {
        searchContent.focusedSceneValue(\.workspaceActions, WorkspaceActions(ask: toggleAssistant, references: { citationState.references = true },
            restorePanes: { citationState.paneReset = UUID() }, find: find, findAllowsReplace: false, findAllowsSelection: false))
        .sheet(isPresented: $model.libraryPresented) { LibraryManager(model: model, open: open) }
            .sheet(isPresented: $citationState.references) { ReferencePicker(format: .markdown) }
            .sheet(isPresented: $citationState.settingsPresented) { searchSettings }
            .onChange(of: boostingEnabled) { model.invalidateSearch() }
            .onChange(of: network.offline) { model.invalidateSearch() }
            .onChange(of: assistantProvider) { model.invalidateSearch() }
            .onChange(of: offerCorrections) { model.invalidateSearch() }
            .onChange(of: includeBibliography) { model.invalidateSearch() }
            .onChange(of: model.resultOrder) { model.retainVisibleSearchSelection() }
            .onAppear { model.resumeSearch() }
            .onDisappear {
                model.cancelExploration()
                if model.askPresented { assistant.cancel() }
            }
            .onChange(of: model.exploring) { if model.exploring { assistant.cancel() } }
            .onChange(of: model.query) { assistant.cancel(); citationState.focus = nil; citationState.selectedPassages = []; model.showsCompactSearchPreview = false }
            .onChange(of: model.libraryRevision) { assistant.cancel(); citationState.focus = nil; citationState.selectedPassages = [] }
            .onChange(of: model.searchFilter) { assistant.cancel(); citationState.focus = nil; citationState.selectedPassages = [] }
            .onChange(of: model.resultIDs) { assistant.cancel(); citationState.focus = nil }
            .onChange(of: model.selectedHit?.path) { citationState.selectedPassages = [] }
            .onChange(of: model.selectedHit?.id) { _, id in selectedHitChanged(id) }
            .font(RemileType.control).background(RemileStyle.background).tint(RemileStyle.accent).frame(minWidth: 560, minHeight: 450)
    }
    private var searchContent: some View {
        VStack(spacing: 0) {
            header.background(RemileStyle.editorBar)
            GeometryReader { geometry in
                if model.searching || model.exploring {
                    SearchWaitingView(startedAt: model.searchStartedAt) {
                        model.cancelExploration()
                        queryFocused = true
                    }.frame(width: geometry.size.width, height: geometry.size.height)
                } else if model.summary.folders.isEmpty {
                    previewAndAsk
                } else if geometry.size.width < 780 {
                    let canPreview = model.selectedHit != nil || model.askPresented
                    VStack(spacing: 0) {
                        if canPreview {
                            RemileSegmentedControl(title: "Search pane", selection: $model.showsCompactSearchPreview, options: [false, true], label: { $0 ? "Preview" : "Results" }).padding(10)
                        }
                        ZStack {
                            if canPreview && model.showsCompactSearchPreview {
                                previewAndAsk.modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
                            } else {
                                sidebar.modifier(RemileNavigationContent()).transition(RemileMotion.arrival)
                            }
                        }.animation(reduceMotion ? nil : RemileMotion.navigation, value: model.showsCompactSearchPreview)
                    }
                } else {
                    ReaderSplit(sizing: .results, minimum: 260, maximum: 520, minimumContent: model.askPresented ? 600 : 420,
                                label: "search results", revealToken: citationState.paneReset.uuidString,
                                paneSurface: RemileStyle.sidebar, overlaysBoundary: true,
                                pane: { sidebar }, content: { previewAndAsk })
                }
            }
        }
    }
    private func selectedHitChanged(_ id: String?) {
        let focusedID: String? = citationState.focus?.location.id
        if focusedID != id { citationState.focus = nil }
    }

    private var searchSettings: some View {
        VStack(spacing: 0) {
            HStack { Text("Search settings").font(RemileType.heading); Spacer(); Button("Done") { citationState.settingsPresented = false }.keyboardShortcut(.cancelAction) }.padding(22)
            Divider()
            LibrarySearchSettings()
        }.frame(width: 540, height: 600).background(RemileStyle.background).tint(RemileStyle.accent)
    }

    private var librarySetup: some View {
        VStack(spacing: 8) {
            RemileEmptyState("Search your library", systemImage: "doc.text.magnifyingglass",
                             detail: "Add a folder to search its documents.")
            Button("Add to Library…", action: model.addFolder).buttonStyle(RemileActionStyle(emphasis: .primary))
            Button("Search settings") { citationState.settingsPresented = true }
                .buttonStyle(RemileActionStyle(emphasis: .quiet))
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var previewAndAsk: some View {
        let needsFolders = model.summary.folders.isEmpty
        return SearchPreviewSplit(askPresented: model.askPresented, revealToken: citationState.paneReset.uuidString,
                                  preferAskWhenNarrow: needsFolders, assistant: { searchAssistant }, preview: {
            if needsFolders { librarySetup }
            else { preview }
        })
    }
    private var searchAssistant: some View {
        AssistantPanel(assistant: assistant, passages: [], topic: model.query, select: { source in
            if let hit = model.results.first(where: { $0.id == source.location.id }) { model.selectResult(hit) }
            else if let folder = model.summary.folders.first(where: { source.location.path.hasPrefix($0.path + "/") }) {
                model.selectResult(LibraryHit(path: source.location.path, folderID: folder.id, page: source.location.unit, excerpt: source.text, score: 0, sectionTitle: source.location.label))
            } else { model.error = "This source is no longer in the library."; return }
            citationState.focus = AssistantCitation(location: source.location, text: source.text)
        }, close: { toggleAssistant() }, retrieve: { question in
            let hits = assistantHits
            let context = assistantProvider == "ChatGPT" && AIUsage.shared.reason == nil ? try await model.index.answerContext(hits) : hits
            let ranked = AssistantRetrieval.rank(context.map(\.assistantPassage), question: question)
            return citationState.selectedPassages + ranked.filter { passage in !citationState.selectedPassages.contains { $0.id == passage.id } }
        }, selection: citationState.selectedPassages.isEmpty ? nil : citationState.selectedPassages.map(\.text).joined(separator: "\n"), clearSelection: { citationState.selectedPassages = [] })
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: RemileControl.spacing) { homeButton; Text("Search").font(RemileType.heading); queryField; searchFilters; aiActions; libraryButton }
            VStack(spacing: 10) {
                HStack { homeButton; Text("Search").font(RemileType.heading); Spacer(); libraryButton }
                HStack(spacing: RemileControl.spacing) { queryField; searchFilters; aiActions.labelStyle(.iconOnly) }
            }
        }.font(RemileType.control).buttonStyle(RemileToolStyle()).labelStyle(.iconOnly).padding(.horizontal, 16).padding(.vertical, 6)
    }
    @ViewBuilder private var homeButton: some View {
            if let goHome {
                WorkspaceBackButton(title: "Back to Home", action: goHome)
            }
    }
    private var queryField: some View {
            HStack(spacing: RemileControl.spacing) {
                SymbolIcon(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search your library", text: $model.query).textFieldStyle(.plain)
                    .focused($queryFocused).onChange(of: model.query) { model.editSearch() }.onSubmit { model.search() }
                if model.searching || model.exploring { ProgressView().controlSize(.small) }
                if !model.query.isEmpty {
                    Button { model.query = "" } label: { SymbolIcon(systemName: "xmark.circle.fill") }
                        .buttonStyle(RemileToolStyle()).accessibilityLabel("Clear search").remileHelp("Clear search")
                }
            }.font(RemileType.control).padding(.horizontal, 10).frame(minWidth: 180, minHeight: 32).background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: 9))
    }

    private var filterDescription: String {
        let scope = model.searchFilter
        let folder = model.summary.folders.first { $0.id == scope.folderID }?.name ?? "All folders"
        var terms = [folder]
        if scope.kind != .all { terms.append(scope.kind.rawValue) }
        if !scope.fileName.isEmpty { terms.append(scope.fileName) }
        if scope.requireAllWords { terms.append("All words") }
        return terms.joined(separator: " · ")
    }

    private var searchFilters: some View {
        Button {
            filterDraft = model.searchFilter
            filtersPresented = true
        } label: {
            HStack(spacing: 5) {
                SymbolIcon(systemName: model.searchFilter.isActive ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease")
                if model.searchFilter.isActive {
                    Text(filterDescription).lineLimit(1).truncationMode(.tail).frame(maxWidth: 105)
                }
            }.foregroundStyle(model.searchFilter.isActive ? RemileStyle.accent : RemileStyle.ink)
        }.accessibilityLabel("Search filters").accessibilityValue(filterDescription)
            .remileHelp("Search filters · " + filterDescription)
            .disabled(model.summary.folders.isEmpty)
            .popover(isPresented: $filtersPresented, arrowEdge: .bottom) {
                SearchFilterEditor(draft: $filterDraft, folders: model.summary.folders,
                                   hasActiveFilters: model.searchFilter.isActive, apply: applyFilters)
            }
    }

    private func applyFilters() {
        if model.applySearchFilter(filterDraft) { filtersPresented = false }
    }
    private func find(_ action: NSTextFinder.Action) {
        switch action {
        case .showFindInterface: queryFocused = true
        case .nextMatch: model.moveResult(1)
        case .previousMatch: model.moveResult(-1)
        default: break
        }
    }
    private var aiActions: some View {
            HStack(spacing: RemileControl.spacing) {
            AIToolGroup {
            if model.exploring { Button("Stop", action: model.cancelExploration) }
            else { Button { model.explore() } label: { SymbolLabel("Explore", systemImage: "sparkle.magnifyingglass") }.disabled(model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.summary.folders.isEmpty || model.searchFilter.requireAllWords || assistantProvider == "Off" || network.offline).remileHelp(model.searchFilter.requireAllWords ? "Clear Require all words to explore related concepts" : "Find related concepts · " + assistantProvider) }
            AIProviderButton()
            }
            WorkspaceAskButton(isPresented: model.askPresented, action: toggleAssistant)
            }
    }
    private var libraryButton: some View {
        Button { model.libraryPresented = true } label: { SymbolLabel("Library", systemImage: "folder") }.remileHelp("Manage indexed folders")
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if model.searchFilter.isActive {
                    Text(filterDescription).lineLimit(2).remileHelp(filterDescription)
                    Spacer(minLength: 0)
                } else {
                    Text("\(model.summary.folders.count) \(model.summary.folders.count == 1 ? "folder" : "folders")")
                    Spacer()
                    Text("\(max(0, model.summary.documents - model.summary.failed)) indexed")
                }
            }.font(RemileType.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.top, 14)
            if model.indexing {
                if let progress = model.progress, !progress.preparingSearch, progress.total > 0 {
                    ProgressView(value: Double(progress.completed), total: Double(max(1, progress.total))).padding(.horizontal, 14)
                    Text("\(progress.completed) of \(progress.total) · \(progress.name)").font(RemileType.caption).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal, 14)
                } else { ProgressView(model.progress?.name ?? "Checking for changes…").controlSize(.small).padding(.horizontal, 14) }
            }
            if model.summary.needsOCR > 0 || model.summary.failed > 0 || model.searchDuration != nil {
                Button { model.libraryPresented = true } label: {
                    SymbolLabel(coverageTitle, systemImage: "info.circle").font(RemileType.caption).lineLimit(1)
                }.buttonStyle(.plain).foregroundStyle(model.summary.failed > 0 ? RemileStyle.warning : RemileStyle.ink.opacity(0.7)).padding(.horizontal, 14)
                    .remileHelp("\(model.summary.needsOCR) pages have no indexed text. Some may be blank or need OCR. \(model.summary.failed) documents were not indexed. Open Library for details. Time is the latest submitted search.")
            }
            if model.exploring { ProgressView("Exploring concepts…").controlSize(.small).padding(.horizontal, 14) }
            if !model.exploredQueries.isEmpty {
                HStack {
                    SymbolLabel("Related results", systemImage: "sparkles").remileHelp(model.exploredQueries.joined(separator: " · "))
                    Spacer(); Button("Search again") { model.search() }.buttonStyle(.plain)
                }.font(RemileType.caption).foregroundStyle(.secondary).padding(.horizontal, 14)
            }
            if model.boostApplied {
                SymbolLabel("Boosted with Apple Intelligence", systemImage: "sparkles")
                    .font(RemileType.caption).foregroundStyle(.secondary).padding(.horizontal, 14)
                    .remileHelp("Apple Intelligence suggested related retrieval phrases on this Mac. Your original question remains part of the ranking.")
            }
            if !model.spellingSuggestions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Did you mean?").font(RemileType.caption).foregroundStyle(.secondary)
                    ForEach(model.spellingSuggestions, id: \.self) { suggestion in Button(suggestion) { model.query = suggestion; model.search() }.buttonStyle(.bordered) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14)
            }
            if let error = model.queryError { Text(error).font(RemileType.caption).foregroundStyle(.secondary).padding(.horizontal, 14) }
            if model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                RemileEmptyState("Enter a search", systemImage: "text.magnifyingglass").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.searching {
                ProgressView("Searching…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.hasSubmittedSearch {
                RemileEmptyState("Press Return to search", systemImage: "return").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.results.isEmpty {
                ContentUnavailableView {
                    Label {
                        Text(model.indexing ? "Indexing…" : model.searchFilter.isActive ? "No matches in this scope" : "No matches")
                    } icon: {
                        SymbolIcon(systemName: "magnifyingglass", slot: RemileSymbol.emptySlot, pointSize: RemileSymbol.emptySize)
                    }
                } actions: {
                    if model.searchFilter.isActive { Button("Clear filters") { model.applySearchFilter(.init()) } }
                    else { Button("Check Library") { model.libraryPresented = true } }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("\(model.resultGroups.count) \(model.resultGroups.count == 1 ? "document" : "documents") · \(model.visibleHits.count) \(model.visibleHits.count == 1 ? "match" : "matches")")
                    .font(RemileType.caption).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal, 14)
                HStack {
                    Picker("Sort matches", selection: $model.resultOrder) {
                        ForEach(SearchResultOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().fixedSize().remileHelp("Sort matches")
                    Spacer(minLength: 4)
                    if model.boosting { ProgressView().controlSize(.mini).accessibilityLabel("Refining search") }
                    if model.searchOffset > 0 || model.searchHasMore {
                        Button { model.changeSearchPage(false) } label: { SymbolIcon(systemName: "chevron.left") }.disabled(model.searchOffset == 0).accessibilityLabel("Previous results")
                        Text("Page \(model.searchOffset / 200 + 1)").monospacedDigit().lineLimit(1)
                        Button { model.changeSearchPage(true) } label: { SymbolIcon(systemName: "chevron.right") }.disabled(!model.searchHasMore).accessibilityLabel("Next results")
                    }
                }.font(RemileType.caption).foregroundStyle(.secondary).padding(.horizontal, 14)
                if model.resultGroups.isEmpty {
                    RemileEmptyState("No matching documents", systemImage: "line.3.horizontal.decrease.circle")
                } else {
                    ScrollViewReader { proxy in
                        List(selection: selection) {
                            if model.resultOrder == .rank {
                                ForEach(model.rankedHits) { entry in
                                    HStack(alignment: .top, spacing: 10) {
                                        Text("#\(entry.rank)").monospacedDigit().foregroundStyle(RemileStyle.accent).frame(minWidth: 30, alignment: .trailing)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(entry.hit.name).font(RemileType.callout).lineLimit(2)
                                            Text(entry.hit.location).font(RemileType.caption).foregroundStyle(.secondary).lineLimit(1)
                                            resultExcerpt(entry.hit)
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading).padding(8).scrollContentGutter()
                                        .background(model.selectedHit?.id == entry.id ? RemileStyle.accent.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                                        .contentShape(Rectangle()).onTapGesture { selectResult(entry.hit) }.tag(entry.id)
                                        .remileHelp(entry.hit.excerpt).accessibilityElement(children: .ignore)
                                        .accessibilityLabel("Rank \(entry.rank), \(entry.hit.name), \(entry.hit.location), \(entry.hit.excerpt)")
                                        .contextMenu { resultMenu(entry.hit) }
                                }
                            } else {
                            ForEach(model.resultGroups) { group in
                                DisclosureGroup(isExpanded: Binding(get: { model.expandedDocuments.contains(group.path) }, set: { expanded in
                                    if expanded { model.expandedDocuments.insert(group.path) } else { model.expandedDocuments.remove(group.path) }
                                })) {
                                    ForEach(group.hits) { hit in
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack {
                                                Text(hit.location).font(.callout.weight(model.selectedHit?.id == hit.id ? .semibold : .regular))
                                                Spacer()
                                                if let rank = group.rank(for: hit) { rankBadge(rank) }
                                                if model.selectedHit?.id == hit.id { SymbolIcon(systemName: "arrow.right").foregroundStyle(RemileStyle.accent) }
                                            }
                                            resultExcerpt(hit)
                                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 7)
                                            .background(model.selectedHit?.id == hit.id ? RemileStyle.accent.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                                            .contentShape(Rectangle()).onTapGesture { selectResult(hit) }.tag(hit.id)
                                            .remileHelp(hit.excerpt).accessibilityElement(children: .ignore).accessibilityLabel("\(hit.name), \(hit.location), rank \(group.rank(for: hit) ?? 0), \(hit.excerpt)")
                                            .contextMenu { resultMenu(hit) }
                                    }
                                } label: {
                                    Button { selectResult(group.hits.first) } label: {
                                        HStack(spacing: RemileControl.spacing) {
                                            if let hit = group.hits.first { SearchCover(hit: hit, revision: model.libraryRevision) }
                                            VStack(alignment: .leading, spacing: 4) {
                                                HStack(alignment: .top, spacing: 6) {
                                                    Text(group.name).font(RemileType.heading).lineLimit(2)
                                                    Spacer(minLength: 0)
                                                    rankBadge(group.bestRank, best: true)
                                                }
                                                Text("\(group.hits.count) \(group.hits.count == 1 ? "match" : "matches") · \(group.hits.first?.isMarkdown == true ? "Markdown" : "PDF")").font(RemileType.caption).foregroundStyle(.secondary)
                                                if !model.expandedDocuments.contains(group.path), let first = group.hits.first {
                                                    resultExcerpt(first)
                                                }
                                            }
                                            Spacer(minLength: 0)
                                        }.padding(.vertical, 8).scrollContentGutter().contentShape(Rectangle())
                                    }.buttonStyle(.plain).remileHelp(group.path).accessibilityLabel("\(group.name), best relevance position \(group.bestRank), \(group.hits.count) matches")
                                        .contextMenu {
                                            if let hit = group.hits.first { resultMenu(hit) }
                                        }
                                }
                            }
                            }
                        }.listStyle(.plain).scrollContentBackground(.hidden)
                            .animation(reduceMotion ? nil : RemileMotion.disclosure, value: model.expandedDocuments)
                            .onChange(of: model.selectedHit?.id, initial: true) { _, id in
                                if let id { DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) } }
                            }
                    }
                }
            }
            Divider()
            Button { citationState.settingsPresented = true } label: {
                SymbolLabel("Settings", systemImage: "gearshape").font(RemileType.callout).frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(RemileToolStyle()).padding(12).accessibilityLabel("Search settings").remileHelp("Search settings")
        }.frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    private var coverageTitle: String {
        guard let duration = model.searchDuration else { return "Index coverage" }
        return "Index coverage · " + String(format: "%.2f s", duration)
    }
    @ViewBuilder private func resultExcerpt(_ hit: LibraryHit) -> some View {
        if !hit.excerpt.isEmpty {
            Text(hit.excerpt).font(RemileType.caption).foregroundStyle(RemileStyle.ink.opacity(0.75)).lineLimit(2)
        }
    }
    private func selectResult(_ hit: LibraryHit?) { model.selectResult(hit); if hit != nil { model.showsCompactSearchPreview = true } }
    private var preview: some View {
        let navigation = model.resultPosition.map {
            SearchResultNavigation(position: $0, count: model.visibleHits.count, move: model.moveResult)
        }
        return Group {
            if let hit = model.selectedHit, hit.isMarkdown {
                SearchMarkdownPreview(hit: hit, query: hit.matchQuery ?? model.query, revision: model.libraryRevision,
                                      open: open, citation: activeCitation, resultNavigation: navigation)
            } else { SearchPDFPreview(hit: model.selectedHit, query: model.selectedHit?.matchQuery ?? model.query, revision: model.libraryRevision, open: open, revealID: model.resultRevealID, citation: activeCitation, askSelection: { context in
                guard let hit = model.selectedHit else { return }
                assistant.cancel(); citationState.selectedPassages = context.passages(path: hit.path)
                if assistant.question.isEmpty { assistant.question = "Explain the selected passage." }
                model.askPresented = true
            }, editing: model.pdfSearchEditing, resultNavigation: navigation) }
        }.frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func resultMenu(_ hit: LibraryHit) -> some View {
        if !hit.isMarkdown {
            SearchOpenPDFButton(hit: hit, query: hit.matchQuery ?? model.query, open: open)
        }
        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: hit.path)]) }
    }
    private func rankBadge(_ rank: Int, best: Bool = false) -> some View {
        Text(best ? "Best #\(rank)" : "#\(rank)")
            .font(.caption2.weight(.medium)).monospacedDigit().fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 3)
            .foregroundStyle(rank <= 3 ? RemileStyle.accent : RemileStyle.ink.opacity(0.7))
            .background(RemileStyle.accent.opacity(rank <= 3 ? 0.16 : 0.07), in: RoundedRectangle(cornerRadius: 4))
            .remileHelp("Relevance position \(rank)").accessibilityHidden(true)
    }

    private var activeCitation: AssistantCitation? {
        guard citationState.focus?.location.id == model.selectedHit?.id else { return nil }
        return citationState.focus
    }

    private var assistantHits: [LibraryHit] {
        guard let selected = model.selectedHit else { return model.visibleHits }
        return [selected] + model.visibleHits.filter { $0.id != selected.id }
    }

    private func toggleAssistant() {
        if model.askPresented { assistant.cancel() }
        else { model.showsCompactSearchPreview = true }
        model.askPresented.toggle()
    }

}

struct SearchFilterEditor: View {
    @Binding var draft: LibrarySearchFilter
    let folders: [LibraryFolder]
    let hasActiveFilters: Bool
    let apply: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Search filters").font(RemileType.heading)
            Picker("Folder", selection: $draft.folderID) {
                Text("All folders").tag(nil as String?)
                ForEach(folders) { folder in
                    Text(folders.contains { $0.id != folder.id && $0.name == folder.name } ? folder.path : folder.name)
                        .tag(Optional(folder.id)).help(folder.path)
                }
            }
            LabeledContent("File name") {
                TextField("File name contains", text: $draft.fileName, prompt: Text("Contains any text"))
                    .labelsHidden().textFieldStyle(.roundedBorder).onSubmit(apply)
            }
            Picker("Format", selection: $draft.kind) {
                ForEach(LibrarySearchFilter.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Toggle("Require all words", isOn: $draft.requireAllWords)
            HStack {
                Button("Clear filters") { draft = .init(); apply() }.disabled(!draft.isActive && !hasActiveFilters)
                Spacer()
                Button("Apply", action: apply).buttonStyle(RemileActionStyle(emphasis: .primary)).keyboardShortcut(.defaultAction)
            }
        }.font(RemileType.control).labelStyle(.titleAndIcon).buttonStyle(RemileActionStyle())
            .padding(18).frame(width: 310).background(RemileStyle.background).tint(RemileStyle.accent)
    }
}
