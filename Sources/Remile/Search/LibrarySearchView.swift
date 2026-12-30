import SwiftUI
import AppKit

struct LibrarySearchView: View {
    @Environment(\.workspaceVisualTheme) private var theme
    @AppStorage("assistant.provider") private var assistantProvider = "Apple Intelligence"
    @AppStorage(CopilotExtension.activationPreference) private var extensionEnabled = false
    @AppStorage(CopilotFeatures.key) private var features = CopilotFeatures.both.rawValue
    private var copilotActive: Bool { extensionEnabled && CopilotFeatures(rawValue: features).contains(.evidence) }
    @AppStorage(CopilotExtension.evidencePreference) private var copilotEvidence = false
    @AppStorage(AIConfiguration.evidencePreference) private var evidenceEnabled = false
    private var useCopilot: Bool { copilotActive && copilotEvidence }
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
    @State private var evidenceHelpPresented = false
    @State private var filtersPresented = false
    @State private var filterDraft = LibrarySearchFilter()

    private var selection: Binding<String?> {
        Binding(get: { model.selectedHit?.id }, set: { id in selectResult(model.results.first { $0.id == id }) })
    }
    var body: some View {
        searchWithLifecycle
            .onChange(of: model.exploring) { if model.exploring { assistant.cancel() } }
            .onChange(of: model.query) {
                clearSearchContext()
                model.showsCompactSearchPreview = false
            }
            .onChange(of: model.libraryRevision) { clearSearchContext() }
            .onChange(of: model.searchFilter) { clearSearchContext() }
            .onChange(of: model.resultIDs) {
                assistant.cancel()
                citationState.focus = nil
            }
            .onChange(of: model.selectedHit?.path) { citationState.selectedPassages = [] }
            .onChange(of: model.selectedHit?.id) { _, id in selectedHitChanged(id) }
            .font(RemileType.control)
            .background(theme.canvas)
            .tint(RemileStyle.accent)
            .frame(minWidth: 560, minHeight: 450)
    }

    private var searchWithLifecycle: some View {
        searchWithSheets
            .onChange(of: boostingEnabled) { model.invalidateSearch() }
            .onChange(of: network.offline) { model.searchConnectivityChanged() }
            .onChange(of: useCopilot) { model.invalidateSearch() }
            .onChange(of: evidenceEnabled) { model.cancelExploration() }
            .onChange(of: assistantProvider) { model.invalidateSearch() }
            .onChange(of: offerCorrections) { model.invalidateSearch() }
            .onChange(of: includeBibliography) { model.invalidateSearch() }
            .onChange(of: model.resultOrder) { model.retainVisibleSearchSelection() }
            .onAppear { model.resumeSearch() }
            .onDisappear {
                model.cancelExploration()
                model.pdfSearchEditing.close()
                if model.askPresented { assistant.cancel() }
            }
    }

    private var searchWithSheets: some View {
        let actions = WorkspaceActions(
            ask: toggleAssistant,
            references: { citationState.references = true },
            restorePanes: { citationState.paneReset = UUID() },
            find: find,
            findAllowsReplace: false,
            findAllowsSelection: false
        )
        return searchContent
            .focusedSceneValue(\.workspaceActions, actions)
            .remileModal(presented: model.libraryPresented) { available in
                LibraryManager(model: model, open: open, availableSize: available)
            }
            .remileModal(presented: citationState.references) { size in
                ReferencePicker(format: .markdown, closeDialog: { citationState.references = false }, availableSize: size)
            }
            .readerSettings(isPresented: $citationState.settingsPresented, initialPage: .search)
    }

    private func clearSearchContext() {
        assistant.cancel()
        citationState.focus = nil
        citationState.selectedPassages = []
    }

    private var searchContent: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 780
            VStack(spacing: 0) {
                header(compact: compact)
                scopeStatus
                if model.searching {
                    waiting(startedAt: model.searchStartedAt)
                } else {
                    ZStack {
                        searchResults(compact: compact)
                            .opacity(model.exploring ? 0 : 1)
                            .allowsHitTesting(!model.exploring)
                            .accessibilityHidden(model.exploring)
                        if model.exploring { waiting(startedAt: model.evidenceStartedAt) }
                    }
                }
                libraryStatus(compact: compact)
            }
        }
    }

    private func waiting(startedAt: Date) -> some View {
        SearchWaitingView(startedAt: startedAt, message: model.evidenceProgress,
                          evidenceStage: model.exploring ? model.evidenceStage : nil, evidenceProvider: model.evidenceProvider) {
            let checkingEvidence = model.exploring
            model.cancelExploration()
            if !checkingEvidence || !model.hasSubmittedSearch { queryFocused = true }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func searchResults(compact: Bool) -> some View {
        if model.summary.folders.isEmpty {
            previewAndAsk
        } else if !model.hasSubmittedSearch && !model.askPresented && model.queryError == nil {
            RemileEmptyState("Search your library",
                             detail: "Find words and passages in your documents.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if compact || (model.results.isEmpty && !model.askPresented) {
            compactSearch
        } else {
            ReaderSplit(sizing: .results, minimum: 260, maximum: 520, minimumContent: 420,
                        label: "search results", revealToken: citationState.paneReset.uuidString,
                        paneSurface: theme.pane, overlaysBoundary: true,
                        pane: { sidebar },
                        content: { previewAndAsk })
        }
    }

    private var compactSearch: some View {
        VStack(spacing: 0) {
            if model.showsCompactSearchPreview && (model.selectedHit != nil || model.askPresented) {
                HStack {
                    Button {
                        model.showsCompactSearchPreview = false
                    } label: { SymbolLabel("Results", systemImage: "chevron.left") }
                    .buttonStyle(RemileToolStyle())
                    Spacer()
                }
                .padding(.horizontal, 12).background(theme.toolbar)
                WorkspaceRule()
                previewAndAsk
            } else {
                sidebar
            }
        }
    }

    private func selectedHitChanged(_ id: String?) {
        let focusedID: String? = citationState.focus?.location.id
        if focusedID != id { citationState.focus = nil }
        if model.selectedHit?.isMarkdown != false { model.pdfSearchEditing.close() }
    }

    private var librarySetup: some View {
        VStack(spacing: 8) {
            RemileEmptyState("Search your library",
                             detail: "Add a folder to search its documents.")
            Button("Add to Library…", action: model.addFolder).buttonStyle(RemileActionStyle(emphasis: .primary))
            Button("Search settings") { citationState.settingsPresented = true }
                .buttonStyle(RemileActionStyle(emphasis: .quiet))
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var previewAndAsk: some View {
        let needsFolders = model.summary.folders.isEmpty
        return SearchPreviewSplit(askPresented: model.askPresented, revealToken: citationState.paneReset.uuidString,
                                  preferAskWhenNarrow: true, assistant: { searchAssistant }, preview: {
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

    private func header(compact: Bool) -> some View {
        WorkspaceCommandBar(emphasized: false) {
            if let goHome { WorkspaceBackButton(title: "Back to Home", action: goHome) }
            WorkspaceQueryField(hasQuery: !model.query.isEmpty, isFocused: queryFocused, clear: {
                model.query = ""
                queryFocused = true
            }) {
                TextField("Search your library", text: $model.query)
                    .focused($queryFocused)
                    .onChange(of: model.query) { model.editSearch() }
                    .onSubmit { model.search() }
                    .accessibilityHint("Press Return for keyword matches")
            }
            searchFilters(compact: compact)
            WorkspaceRule(vertical: true).frame(height: 17)
            if model.exploring {
                Button("Stop", action: model.cancelExploration).buttonStyle(RemileActionStyle())
            } else {
                evidenceButton
            }
            EvidenceProviderButton(copilotActive: copilotActive, copilotEvidence: $copilotEvidence, evidenceEnabled: $evidenceEnabled)
            WorkspaceAskButton(isPresented: model.askPresented, action: toggleAssistant)
        }
    }

    private func libraryStatus(compact: Bool) -> some View {
        VStack(spacing: 0) {
            WorkspaceRule()
            HStack(spacing: 10) {
                Button { model.libraryPresented = true } label: {
                    Text(model.summary.folders.isEmpty ? "Indexed folders" : "Indexed folders (\(model.summary.folders.count))")
                        .monospacedDigit().fixedSize()
                }
                .buttonStyle(RemileToolStyle()).remileHelp("Manage indexed folders")
                if let folder = model.removingFolder {
                    HStack(spacing: RemileControl.spacing) {
                        RemileProgress().controlSize(.small).accessibilityHidden(true)
                        Text("Removing folder…").lineLimit(1)
                    }.accessibilityLabel("Removing " + folder.name + " from Library")
                } else if model.indexing {
                    if let progress = model.progress, !progress.preparingSearch, progress.total > 0 {
                        RemileProgress(value: Double(progress.completed), total: Double(progress.total))
                            .controlSize(.small).frame(width: 75).accessibilityLabel("Index progress")
                        Text("\(progress.completed) of \(progress.total) · \(progress.name)").lineLimit(1)
                    } else {
                        let stage = model.progress?.name ?? "Checking for changes…"
                        RemileProgress(layout: .rail).controlSize(.small).frame(width: 75).accessibilityLabel(stage)
                        Text(stage).lineLimit(1)
                    }
                } else if !model.summary.folders.isEmpty {
                    let count = max(0, model.summary.documents - model.summary.failed)
                    Text("\(count) \(count == 1 ? "document" : "documents")")
                        .monospacedDigit().lineLimit(1)
                }
                Spacer(minLength: 0)
                if model.summary.needsOCR > 0 || model.summary.failed > 0 || model.searchDuration != nil {
                    Button { model.libraryPresented = true } label: {
                        if compact { SymbolIcon(systemName: "info.circle") }
                        else { SymbolLabel(coverageTitle, systemImage: "info.circle").lineLimit(1) }
                    }
                    .buttonStyle(RemileToolStyle()).accessibilityLabel(coverageTitle)
                    .foregroundStyle(model.summary.failed > 0 ? RemileStyle.warning : RemileStyle.secondaryInk)
                    .remileHelp("\(coverageTitle) · \(model.summary.needsOCR) pages without indexed text · \(model.summary.failed) documents failed")
                }
                Button { citationState.settingsPresented = true } label: {
                    SymbolIcon(systemName: "gearshape")
                }
                .buttonStyle(RemileToolStyle())
                .accessibilityLabel("Search settings").remileHelp("Search settings")
            }
            .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
            .padding(.horizontal, 14)
        }
        .background(theme.toolbar)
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

    private func searchFilters(compact: Bool) -> some View {
        Button {
            if !filtersPresented { filterDraft = model.searchFilter }
            filtersPresented.toggle()
        } label: {
            HStack(spacing: 5) {
                if compact || model.searchFilter.isActive {
                    SymbolIcon(systemName: model.searchFilter.isActive ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease")
                }
                if !compact { Text("Filters").fixedSize() }
            }.foregroundStyle(model.searchFilter.isActive ? RemileStyle.accent : RemileStyle.ink)
        }.accessibilityLabel("Search filters").accessibilityValue(filterDescription)
            .remileHelp("Search filters · " + filterDescription)
            .disabled(model.summary.folders.isEmpty)
            .remilePopover(isPresented: $filtersPresented, dismissOnTriggerClick: true) {
                SearchFilterEditor(draft: $filterDraft, folders: model.summary.folders, apply: applyFilters)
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
    private var evidenceUnavailable: String? {
        if model.summary.folders.isEmpty { return "Add an indexed folder to find evidence." }
        if model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a sentence to find evidence." }
        if network.offline { return "Go online to find citation evidence." }
        if !evidenceEnabled { return "Choose a provider for Find evidence in AI settings." }
        if model.searchFilter.requireAllWords { return "Turn off Require all words to find evidence." }
        return nil
    }

    private var evidenceButton: some View {
        let provider = useCopilot ? "GitHub Copilot" : "ChatGPT"
        let unavailable = evidenceUnavailable
        let reason = unavailable ?? model.evidenceFailure
        return Button {
            if reason == nil { model.findEvidence() }
            else { evidenceHelpPresented = true }
        } label: {
            Text("Find evidence")
                .foregroundStyle(model.evidenceFailure != nil ? RemileStyle.warning : unavailable == nil ? RemileStyle.ink : RemileStyle.secondaryInk)
        }
        .buttonStyle(RemileActionStyle(emphasis: reason == nil ? .standard : .quiet))
        .remileHelp(reason ?? "Send this sentence and matching excerpts to " + provider)
        .remilePopover(isPresented: $evidenceHelpPresented, arrowEdge: .bottom) {
            if let reason {
                VStack(alignment: .leading, spacing: 10) {
                    Text(reason).font(RemileType.caption).fixedSize(horizontal: false, vertical: true)
                    if unavailable == nil {
                        Button("Try again") { evidenceHelpPresented = false; model.findEvidence() }
                    }
                }.padding(14).frame(maxWidth: 268, alignment: .leading)
            }
        }
        .onChange(of: unavailable) { evidenceHelpPresented = false }
        .onChange(of: model.evidenceFailure, initial: true) { _, problem in evidenceHelpPresented = problem != nil }
    }

    private var scopeStatus: some View {
        Group {
            if model.searchFilter.isActive {
                VStack(spacing: 0) {
                    HStack {
                        SymbolLabel(filterDescription, systemImage: "line.3.horizontal.decrease.circle")
                            .lineLimit(1).remileHelp(filterDescription)
                        Spacer(minLength: 4)
                        if !needsSearchRecovery {
                            Button("Clear filters", action: clearFilters)
                                .buttonStyle(RemileActionStyle(emphasis: .quiet)).fixedSize()
                        }
                    }.padding(.horizontal, 14)
                    WorkspaceRule()
                }
            }
        }.font(RemileType.caption).background(theme.toolbar)
    }

    private var needsSearchRecovery: Bool {
        model.hasSubmittedSearch && !model.searching && !model.exploring
            && !model.showingEvidence && !model.indexing && model.results.isEmpty
    }

    private var canSearchKeywords: Bool { (try? LibraryIndex.queryTerms(model.query)) != nil }

    private func clearFilters() { _ = model.applySearchFilter(.init()) }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 9) {
            searchResultsHeading
            if model.showingEvidence {
                HStack {
                    Text(model.resultEvidenceProvider).remileHelp("Check each passage in context before citing.")
                    Spacer()
                    if !model.results.isEmpty && canSearchKeywords {
                        Button("Keyword search") { model.search() }
                            .buttonStyle(RemileActionStyle(emphasis: .quiet))
                    }
                }.font(RemileType.caption).foregroundStyle(.secondary).padding(.horizontal, 14)
            }
            if model.showingEvidence, let progress = model.evidenceProgress {
                Text(progress).font(RemileType.caption).monospacedDigit().foregroundStyle(.secondary).padding(.horizontal, 14)
            }
            if model.boostApplied {
                Text("Boosted with Apple Intelligence")
                    .font(RemileType.caption).foregroundStyle(.secondary).padding(.horizontal, 14)
                    .remileHelp("Apple Intelligence suggested related retrieval phrases on this Mac. Your original question remains part of the ranking.")
            }
            if !model.spellingSuggestions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Did you mean?").font(RemileType.caption).foregroundStyle(.secondary)
                    ForEach(model.spellingSuggestions, id: \.self) { suggestion in Button(suggestion) { model.query = suggestion; model.search() }.buttonStyle(RemileActionStyle()) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14)
            }
            if let error = model.queryError { Text(error).font(RemileType.caption).foregroundStyle(.secondary).padding(.horizontal, 14) }
            if model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                RemileEmptyState("Enter a search").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.searching {
                RemileProgress("Searching…", layout: .stacked).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.hasSubmittedSearch {
                RemileEmptyState("Press Return to search").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.results.isEmpty && model.showingEvidence {
                VStack(spacing: 0) {
                    RemileEmptyState("No verifiable passages found")
                    if canSearchKeywords {
                        Button("Keyword search") { model.search() }
                            .buttonStyle(RemileActionStyle(emphasis: .primary))
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.results.isEmpty {
                if model.indexing {
                    RemileProgress("Indexing…", layout: .stacked).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 0) {
                        RemileEmptyState(model.searchFilter.isActive ? "No matches in this scope" : "No matches")
                        if model.searchFilter.isActive {
                            Button("Clear filters", action: clearFilters)
                                .buttonStyle(RemileActionStyle(emphasis: .primary))
                        } else {
                            Button("Edit search") { queryFocused = true }
                                .buttonStyle(RemileActionStyle(emphasis: .primary))
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                HStack {
                    RemileMenuPicker(title: "Sort matches", value: model.resultOrder.rawValue,
                                     selection: $model.resultOrder, options: SearchResultOrder.allCases, label: \.rawValue)
                        .fixedSize()
                    Spacer(minLength: 4)
                    if model.boosting { RemileProgress().controlSize(.mini).accessibilityLabel("Refining search") }
                    if model.searchOffset > 0 || model.searchHasMore {
                        Button { model.changeSearchPage(false) } label: { SymbolIcon(systemName: "chevron.left") }.disabled(model.searchOffset == 0).accessibilityLabel("Previous results")
                        Text("Page \(model.searchOffset / 200 + 1)").monospacedDigit().lineLimit(1)
                        Button { model.changeSearchPage(true) } label: { SymbolIcon(systemName: "chevron.right") }.disabled(!model.searchHasMore).accessibilityLabel("Next results")
                    }
                }.font(RemileType.caption).foregroundStyle(.secondary).padding(.horizontal, 14)
                if model.resultGroups.isEmpty {
                    VStack(spacing: 0) {
                        RemileEmptyState("No matching documents")
                        if model.searchFilter.isActive {
                            Button("Clear filters", action: clearFilters)
                                .buttonStyle(RemileActionStyle(emphasis: .primary))
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        List(selection: selection) {
                            if model.resultOrder == .rank {
                                ForEach(model.rankedHits) { entry in
                                    HStack(alignment: .top, spacing: 10) {
                                        Text("#\(entry.rank)").monospacedDigit().foregroundStyle(RemileStyle.accent).frame(minWidth: 30, alignment: .trailing)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(entry.hit.name).font(RemileType.callout).lineLimit(2)
                                            if entry.hit.evidence == nil { Text(entry.hit.location).font(RemileType.caption).foregroundStyle(.secondary).lineLimit(1) }
                                            resultExcerpt(entry.hit)
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading).padding(8).scrollContentGutter()
                                        .background(model.showingEvidence && model.selectedHit?.id == entry.id ? RemileStyle.accent.opacity(0.13) : Color.clear,
                                                    in: RoundedRectangle(cornerRadius: theme.controlRadius))
                                        .background(model.showingEvidence && model.selectedHit?.id == entry.id ? RemileStyle.sidebar : Color.clear,
                                                    in: RoundedRectangle(cornerRadius: theme.controlRadius))
                                        .contentShape(Rectangle()).onTapGesture { selectResult(entry.hit) }.tag(entry.id)
                                        .remileHelp(entry.hit.excerpt).accessibilityElement(children: .ignore)
                                        .accessibilityLabel("Rank \(entry.rank), \(entry.hit.name), \(entry.hit.location), \(entry.hit.evidenceLabel), \(entry.hit.assessment?.reason ?? ""), \(entry.hit.excerpt)")
                                        .contextMenu { resultMenu(entry.hit) }
                                        .listRowSeparator(model.showingEvidence ? .hidden : .automatic)
                                }
                            } else {
                            ForEach(model.resultGroups) { group in
                                DisclosureGroup(isExpanded: Binding(get: { model.expandedDocuments.contains(group.path) }, set: { expanded in
                                    if expanded { model.expandedDocuments.insert(group.path) } else { model.expandedDocuments.remove(group.path) }
                                })) {
                                    ForEach(group.hits) { hit in
                                        VStack(alignment: .leading, spacing: 3) {
                                            if hit.evidence == nil {
                                                Text(hit.location).font(.callout.weight(model.selectedHit?.id == hit.id ? .semibold : .regular))
                                            }
                                            resultExcerpt(hit)
                                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 7)
                                            .background(model.showingEvidence && model.selectedHit?.id == hit.id ? RemileStyle.accent.opacity(0.13) : Color.clear,
                                                        in: RoundedRectangle(cornerRadius: theme.controlRadius))
                                            .background(model.showingEvidence && model.selectedHit?.id == hit.id ? RemileStyle.sidebar : Color.clear,
                                                        in: RoundedRectangle(cornerRadius: theme.controlRadius))
                                            .contentShape(Rectangle()).onTapGesture { selectResult(hit) }.tag(hit.id)
                                            .remileHelp(hit.excerpt).accessibilityElement(children: .ignore).accessibilityLabel("\(hit.name), \(hit.location), rank \(group.rank(for: hit) ?? 0), \(hit.evidenceLabel), \(hit.assessment?.reason ?? ""), \(hit.excerpt)")
                                            .contextMenu { resultMenu(hit) }
                                            .listRowSeparator(model.showingEvidence ? .hidden : .automatic)
                                    }
                                } label: {
                                    Button { selectResult(group.hits.first) } label: {
                                        HStack(spacing: RemileControl.spacing) {
                                            if let hit = group.hits.first { SearchCover(hit: hit, revision: model.libraryRevision) }
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(group.name).font(RemileType.section).lineLimit(2)
                                                if let publication = group.hits.first?.assessment?.publication {
                                                    Text(publication).font(RemileType.caption).foregroundStyle(.secondary).lineLimit(1)
                                                } else {
                                                    Text("\(group.hits.count) \(group.hits.count == 1 ? "match" : "matches") · \(group.hits.first?.isMarkdown == true ? "Markdown" : "PDF")").font(RemileType.caption).foregroundStyle(.secondary)
                                                }
                                                if !model.expandedDocuments.contains(group.path), let first = group.hits.first {
                                                    resultExcerpt(first)
                                                }
                                            }
                                            Spacer(minLength: 0)
                                        }.padding(.vertical, 8).scrollContentGutter().contentShape(Rectangle())
                                    }.buttonStyle(.plain).remileHelp(group.name)
                                        .accessibilityLabel("\(group.name), \(group.hits.count) matches")
                                        .contextMenu {
                                            if let hit = group.hits.first { resultMenu(hit) }
                                        }
                                }.listRowSeparator(model.showingEvidence ? .hidden : .automatic)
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
        }.frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(theme.pane)
    }

    private var searchResultsHeading: some View {
        let documents = model.resultGroups.count
        let passages = model.visibleHits.count
        let count = "\(documents) \(documents == 1 ? "document" : "documents") · \(passages) \(passages == 1 ? "passage" : "passages")"
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(model.showingEvidence ? "Citation evidence" : "Matches").font(theme.panelHeadingFont)
                Spacer(minLength: 2)
                if passages > 0 { Text(count).font(RemileType.caption).monospacedDigit().foregroundStyle(RemileStyle.secondaryInk) }
            }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.showingEvidence ? "Citation evidence" : "Matches").font(theme.panelHeadingFont)
                if passages > 0 { Text(count).font(RemileType.caption).monospacedDigit().foregroundStyle(RemileStyle.secondaryInk) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.top, 12)
    }

    private var coverageTitle: String {
        guard let duration = model.searchDuration else { return "Index coverage" }
        return "Index coverage · " + String(format: "%.2f s", duration)
    }
    @ViewBuilder private func resultExcerpt(_ hit: LibraryHit) -> some View {
        if let verdict = hit.evidence {
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        EvidenceVerdictLabel(verdict: verdict)
                        Spacer(minLength: 0)
                        Text(hit.location).font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk)
                    }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 3) {
                        EvidenceVerdictLabel(verdict: verdict)
                        Text(hit.location).font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if !hit.excerpt.isEmpty {
                    Text(hit.excerpt).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if !hit.excerpt.isEmpty {
            Text(hit.excerpt).font(RemileType.caption).foregroundStyle(RemileStyle.ink.opacity(0.75)).lineLimit(2)
        }
    }
    private func selectResult(_ hit: LibraryHit?) { model.selectResult(hit); if hit != nil { model.showsCompactSearchPreview = true } }
    private var preview: some View {
        let navigation = model.resultPosition.map {
            SearchResultNavigation(position: $0, count: model.visibleHits.count, move: model.moveResult)
        }
        return VStack(spacing: 0) {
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
    private var activeCitation: AssistantCitation? {
        guard let hit = model.selectedHit else { return nil }
        if citationState.focus?.location.id == hit.id { return citationState.focus }
        guard hit.evidence != nil else { return nil }
        return AssistantCitation(id: model.resultRevealID, location: hit.assistantPassage.location, text: hit.excerpt)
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
