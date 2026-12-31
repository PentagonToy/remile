import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SurfWorkspace: View {
    private struct LocalPDFImport: Identifiable {
        let id = UUID()
        let url: URL
        let paper: ReferenceRecord
    }

    private struct SearchRequest: Equatable {
        let id = UUID()
        let query: String
    }

    var incomingTraySelection: Binding<Set<UUID>?> = .constant(nil)
    var returnToReference: (() -> Void)?

    @Environment(\.workspaceVisualTheme) private var theme
    @ObservedObject private var tray = SurfDownloadTray.shared
    @State private var showingTray = false
    @State private var openedFromReference = false
    @State private var traySelection = Set<UUID>()
    @State private var pdfLookupFailure: (any Error)?
    @State private var selectionPinned = false
    @State private var compactDetail = false
    @State private var lookupRevision = UUID()

    @ObservedObject private var network = NetworkAccessState.shared
    @AppStorage("surf.library") private var library = SurfLibrary.none
    @AppStorage("surf.resolver") private var customResolver = ""
    @AppStorage("surf.institutionName") private var institutionName = ""
    @AppStorage("surf.folder") private var folderBookmark = Data()
    @AppStorage("surf.browserDownloadFolder") private var browserDownloadBookmark = Data()
    @State private var folder: URL?
    @State private var query = ""
    @State private var request: SearchRequest?
    @State private var displayedQuery: String?
    @State private var papers: [ReferencePaperLookup.Paper] = []
    @State private var accessByDOI: [String: ReferencePaperLookup.IndexedAccess] = [:]
    @State private var openPaperIDs = Set<UUID>()
    @State private var localPaperLabels: [UUID: String] = [:]
    @State private var checkedPaper: UUID?
    @State private var selected: ReferencePaperLookup.Paper?
    @State private var bibliography: ReferenceRecord?
    @State private var importError: String?
    @State private var localPDFImport: LocalPDFImport?
    @State private var preview: ReferencePDFResolver.Found?
    @State private var reader = ReferencePDFReader()
    @State private var searching = false
    @State private var saving = false
    @State private var searchError: String?
    @State private var searchCanRetry = false
    @State private var searchIncomplete = false
    @State private var saveError: String?
    @State private var saved: URL?
    @State private var showingSettings = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if showingTray {
                trayToolbar
                WorkspaceRule()
                SurfDownloadTrayView(tray: tray, selection: $traySelection, library: library,
                                     resolver: customResolver, folder: folder, offline: network.offline,
                                     chooseFolder: chooseFolder,
                                     importPDF: importTrayPDF, importPDFs: importTrayPDFs,
                                     collectPDFs: collectBrowserPDFs)
            } else if request == nil && papers.isEmpty {
                searchWelcome
            } else {
                toolbar
                WorkspaceRule()
                searchContent
            }
        }
        .background(theme.canvas)
        .onAppear {
            restoreFolder()
            if let selection = incomingTraySelection.wrappedValue {
                incomingTraySelection.wrappedValue = nil
                openedFromReference = true
                openTray(selecting: selection)
            }
        }
        .onChange(of: folderBookmark) { restoreFolder() }
        .task(id: request) { if let request { await search(request) } }
        .onChange(of: network.offline) {
            if !network.offline {
                if showingTray { tray.checkQueued() }
                if preview == nil { lookupRevision = UUID() }
            }
        }
        .task(id: showingTray || localPDFImport != nil || selected == nil ? nil : lookupRevision) {
            if let selected, !showingTray, preview == nil, localPDFImport == nil, checkedPaper != selected.id {
                await findPDF(selected)
            }
        }
        .task(id: localPDFImport?.id) {
            if let localPDFImport { await importPDF(localPDFImport) }
        }
        .remileSheet(item: $bibliography) { paper in
            SurfReferencesView(parent: paper) { records in
                openTray(selecting: tray.add(records))
            }
        }
        .readerSettings(isPresented: $showingSettings, initialPage: .surf)
    }

    private var searchContent: some View {
        GeometryReader { geometry in
            if papers.isEmpty {
                results
            } else if geometry.size.width >= 600 {
                HSplitView {
                    results.frame(minWidth: 225, idealWidth: 360)
                    fullText.frame(minWidth: 290)
                }
            } else if compactDetail, selected != nil {
                VStack(spacing: 0) {
                    WorkspaceCommandBar(emphasized: false) {
                        WorkspaceBackButton(title: "Back to results") { compactDetail = false }
                        Text("Results").font(theme.controlFont.weight(.semibold))
                        Spacer()
                    }
                    fullText
                }
            } else {
                results
            }
        }
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: RemileControl.spacing) {
                searchControls().frame(minWidth: 270)
                librarySettings.fixedSize()
                trayButton.fixedSize()
            }
            HStack(spacing: RemileControl.spacing) {
                searchControls().frame(minWidth: 195)
                Button(action: { showingSettings = true }) { SymbolIcon(systemName: "gearshape") }
                    .buttonStyle(RemileToolStyle()).accessibilityLabel("Library access")
                    .accessibilityValue(libraryAccessStatus).remileHelp(libraryAccessHelp)
                trayButton.fixedSize()
            }
            VStack(alignment: .leading, spacing: RemileControl.spacing) {
                searchControls()
                HStack { librarySettings; Spacer(); trayButton }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(theme.toolbar)
    }

    private var trayToolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: RemileControl.spacing) {
                trayBack.frame(width: 180, alignment: .leading)
                Spacer(minLength: 0)
                trayTitle.fixedSize()
                Spacer(minLength: 0)
                librarySettings.fixedSize().frame(width: 180, alignment: .trailing)
            }
            VStack(spacing: RemileControl.spacing) {
                HStack {
                    trayBack
                    Spacer(minLength: RemileControl.spacing)
                    librarySettings.fixedSize()
                }
                trayTitle.frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(theme.toolbar)
    }

    @ViewBuilder private var trayBack: some View {
        if openedFromReference, let returnToReference {
            WorkspaceBackButton(title: "Back to Reference", action: returnToReference)
        } else {
            WorkspaceBackButton(title: "Back to search") { showingTray = false }
        }
    }

    private var trayTitle: some View {
        Text("Tray").font(theme.dialogHeadingFont).accessibilityAddTraits(.isHeader)
    }

    private var librarySettings: some View {
        Button("Library access…", action: { showingSettings = true }).buttonStyle(RemileActionStyle())
            .accessibilityValue(libraryAccessStatus).remileHelp(libraryAccessHelp)
    }

    private var libraryAccessStatus: String {
        if library == .none { return "No library address" }
        return institutionName.isEmpty ? "Library address saved" : institutionName
    }

    private var libraryAccessHelp: String {
        institutionName.isEmpty || library == .none ? "Library access" : "Library access · \(institutionName)"
    }

    private var trayButton: some View {
        Button {
            openTray(selecting: Set(tray.items.map(\.id)))
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: RemileControl.spacing) {
                Text("Tray")
                if !tray.items.isEmpty {
                    Text(tray.items.count, format: .number).font(RemileType.caption.monospacedDigit())
                }
            }
        }
        .buttonStyle(RemileActionStyle()).accessibilityLabel("Tray")
        .accessibilityValue(tray.items.count == 1 ? "1 paper" : "\(tray.items.count) papers")
        .accessibilityHint("Review saved papers.")
    }

    private func searchControls(prominent: Bool = false) -> some View {
        let height = prominent ? RemileControl.workspaceBarHeight : 34
        return HStack(spacing: prominent ? RemileControl.rowSpacing : RemileControl.spacing) {
            WorkspaceQueryField(hasQuery: !query.isEmpty, isFocused: searchFocused, minimumHeight: height, clear: {
                query = ""
                searchFocused = true
            }) {
                TextField("Search by title, DOI, ISBN or link", text: $query,
                          prompt: Text("Title, DOI, ISBN or link").foregroundColor(theme.secondaryInk))
                    .accessibilityLabel("Search by title, DOI, ISBN or link")
                    .focused($searchFocused)
                    .onSubmit(submit)
            }
            Button(action: submit) {
                Text("Search").padding(.horizontal, prominent ? RemileControl.spacing : 0)
                    .frame(minHeight: height)
            }
            .buttonStyle(RemileActionStyle(emphasis: .primary, disabledOpacity: 0.65))
            .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving || network.offline)
            .fixedSize()
        }
    }

    private var searchWelcome: some View {
        let source = Text("source").italic().foregroundColor(theme == .pop ? RemilePop.headline : theme.accent)
        return VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
            Text("Find a \(source)\(RemileBrand.period(in: theme))")
                .font(.system(size: 36, weight: .semibold, design: .serif))
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, RemileControl.spacing)
            searchControls(prominent: true)
                .defaultFocus($searchFocused, true)
            if network.offline { SettingsHint("Reconnect to search. Your tray is still available.") }
            HStack(spacing: RemileControl.spacing) {
                librarySettings
                Spacer(minLength: 0)
                trayButton
            }
        }
        .foregroundStyle(theme.ink)
        .frame(maxWidth: 620)
        .padding(RemileControl.rowSpacing * 2)
        .padding(.bottom, RemileControl.workspaceBarHeight)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: RemileControl.spacing) {
                HStack(alignment: .firstTextBaseline, spacing: RemileControl.spacing) {
                    Text("Results").font(theme.dialogHeadingFont)
                    if request != nil, searchError == nil, (!searching || !papers.isEmpty) {
                        Text(papers.count, format: .number)
                            .font(RemileType.caption.monospacedDigit()).foregroundStyle(theme.secondaryInk)
                            .accessibilityLabel("\(papers.count) results")
                    }
                }.fixedSize()
                if searching && !papers.isEmpty {
                    RemileProgress().controlSize(.small).accessibilityLabel("Searching more sources")
                }
                if let request, query.trimmingCharacters(in: .whitespacesAndNewlines) != request.query {
                    Text(request.query).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                        .lineLimit(1).truncationMode(.middle).remileHelp(request.query)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, RemileControl.rowSpacing)
            WorkspaceRule()
            if searchIncomplete && !papers.isEmpty && !searching {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        incompleteMessage
                        Spacer(minLength: RemileControl.spacing)
                        retrySearch
                    }.fixedSize(horizontal: true, vertical: false).frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: RemileControl.spacing) {
                        incompleteMessage
                        retrySearch
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, RemileControl.rowSpacing)
                WorkspaceRule()
            }
            if papers.isEmpty {
                if searching {
                    RemileProgress("Searching…", layout: .stacked)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if searchIncomplete {
                    VStack(spacing: RemileControl.spacing) {
                        Text("Some sources didn’t respond. No results yet.")
                            .multilineTextAlignment(.center).foregroundStyle(theme.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                        retrySearch
                    }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let searchError, searchCanRetry {
                    VStack(spacing: RemileControl.spacing) {
                        Text(searchError).foregroundStyle(theme.secondaryInk)
                        Button("Try again", action: retryPreviousSearch).buttonStyle(RemileActionStyle())
                            .disabled(network.offline)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if request != nil {
                    placeholder(searchError ?? "No matches. Try a title, DOI or source link.")
                } else {
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(papers) { paper in
                            result(paper)
                            WorkspaceRule()
                        }
                    }
                }
            }
        }
        .foregroundStyle(theme.ink)
    }

    private var incompleteMessage: some View {
        Text("Some sources didn’t respond.")
            .foregroundStyle(theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
    }

    private var retrySearch: some View {
        Button("Try again", action: retryPreviousSearch).buttonStyle(RemileActionStyle()).disabled(network.offline)
    }

    private func result(_ paper: ReferencePaperLookup.Paper) -> some View {
        let active = selected?.id == paper.id
        let route = accessRoute(for: paper)
        return resultSelection(paper, active: active, route: route)
            .background(active ? theme.accent.opacity(0.13) : Color.clear)
    }

    private func resultSelection(_ paper: ReferencePaperLookup.Paper, active: Bool,
                                 route: ReferencePaperLookup.IndexedAccess?) -> some View {
        let local = localPaperLabels[paper.id]
        let badge = local ?? route.map {
            $0 == .open ? (openPaperIDs.contains(paper.id) ? "Open PDF" : "Open access reported") : "Check library"
        }
        return Button {
            selectionPinned = true
            select(paper)
            compactDetail = true
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(paper.record.displayTitle).font(RemileType.entryTitle.weight(active ? .semibold : .medium)).lineLimit(3)
                let publication = ReferenceColumn.publication.value(paper.record)
                let year = paper.record.year
                let kind = SurfSearch.kindLabel(paper.record)
                let preprint = SurfSearch.isPreprint(paper.record)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if preprint { preprintMark }
                    if !year.isEmpty || !preprint { Text(year.isEmpty ? kind : year).fixedSize() }
                    if let version = paper.record.fields["version"], !version.isEmpty {
                        Text("·").accessibilityHidden(true)
                        Text("Version \(version)").lineLimit(1)
                    }
                    if !publication.isEmpty {
                        Text("·").accessibilityHidden(true)
                        Text(publication).lineLimit(2)
                    }
                }
                .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                let contributors = [paper.record.shortContributors, year.isEmpty || preprint || kind == "Other" ? "" : kind]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
                if !contributors.isEmpty || badge != nil {
                    HStack(spacing: RemileControl.spacing) {
                        if !contributors.isEmpty {
                            Text(contributors).font(RemileType.caption)
                                .foregroundStyle(theme.secondaryInk).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if let badge {
                            Text(badge)
                                .font(RemileType.caption.weight(.medium))
                                .foregroundStyle(local != nil || route == .open ? RemileStyle.success : theme.accent)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
        .accessibilityAddTraits(active ? .isSelected : [])
        .disabled(saving)
    }

    private var fullText: some View {
        VStack(spacing: 0) {
            if let selected {
                detailHeader(selected.record)
                if let preview {
                    WorkspaceRule()
                    ReferencePDFPreview(data: preview.data, reader: reader, positionID: selected.id).id(selected.id)
                    WorkspaceRule()
                    footer
                } else {
                    Spacer(minLength: 0)
                    WorkspaceRule()
                    detailLinks(for: selected.record)
                }
            } else {
                placeholder("Select a result to see its details.")
            }
        }
        .foregroundStyle(theme.ink)
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.count == 1, let url = urls.first, let selected else { return false }
            return stageLocalPDF(url, for: selected.record)
        }
    }

    private func detailHeader(_ paper: ReferenceRecord) -> some View {
        let added = tray.item(for: paper) != nil
        let doi = ReferenceDuplicates.normaliseDOI(paper.fields["doi"] ?? "")
        return VStack(alignment: .leading, spacing: RemileControl.spacing) {
            Text(paper.displayTitle).font(RemileType.documentTitle)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            if SurfSearch.isPreprint(paper) { preprintMark }
            if let version = paper.fields["version"], !version.isEmpty {
                Text("Version \(version)").font(RemileType.caption).foregroundStyle(theme.secondaryInk)
            }
            Text([paper.shortContributors, ReferenceColumn.publication.value(paper), paper.year]
                .filter { !$0.isEmpty }.joined(separator: " · "))
                .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
            if !doi.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: RemileControl.spacing) { identifierLinks(doi, paper: paper) }
                    VStack(alignment: .leading, spacing: 4) { identifierLinks(doi, paper: paper) }
                }
            }
            if let isbn = ReferenceBookLookup.isbn(paper.fields["isbn"] ?? "") {
                Text("ISBN " + isbn).font(RemileType.caption).foregroundStyle(theme.secondaryInk).textSelection(.enabled)
            }
            ViewThatFits(in: .horizontal) {
                HStack {
                    detailStatus(paper).frame(minWidth: 156, maxWidth: .infinity, alignment: .leading)
                    if !SurfSearch.opensAtSource(paper) { addToTray(paper, added: added).fixedSize() }
                }
                VStack(alignment: .leading, spacing: RemileControl.spacing) {
                    detailStatus(paper)
                    if !SurfSearch.opensAtSource(paper) { addToTray(paper, added: added) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(18)
    }

    @ViewBuilder private func identifierLinks(_ doi: String, paper: ReferenceRecord) -> some View {
        Text("DOI " + doi).font(RemileType.caption).foregroundStyle(theme.secondaryInk).textSelection(.enabled)
        if ReferenceCitationLookup.validDOI(doi) != nil {
            Button("Find references…") { bibliography = paper }
                .buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(network.offline)
        }
    }

    private var preprintMark: some View {
        Text("Preprint").font(RemileType.caption.weight(.semibold)).foregroundStyle(theme.ink)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(theme.field, in: RoundedRectangle(cornerRadius: theme.controlRadius))
            .fixedSize()
    }

    private func addToTray(_ paper: ReferenceRecord, added: Bool) -> some View {
        Button(added ? "Remove from tray" : "Add to tray") { toggleTray(paper) }
        .buttonStyle(RemileActionStyle(emphasis: added ? .standard : .primary))
        .disabled(tray.saving)
        .remileHelp(added ? "Remove from tray" : "Add to tray")
    }

    @ViewBuilder private func detailStatus(_ paper: ReferenceRecord) -> some View {
        if let preview {
            VStack(alignment: .leading, spacing: 3) {
                Text(previewStatus(preview))
                    .font(.body.weight(.semibold)).foregroundStyle(RemileStyle.success)
                Text(preview.version.isEmpty ? (preview.source.host() ?? "") : preview.version)
                    .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
            }
            if preview.isPreprint,
               let route = library.publishedVersionURL(for: paper, customResolver: customResolver) {
                SurfBrowserLink("Check published version", url: route, emphasis: .quiet, offline: network.offline)
            }
        } else if localPDFImport != nil {
            RemileProgress("Checking PDF…")
        } else if let importError {
            Text(importError).font(RemileType.caption).foregroundStyle(RemileStyle.warning)
        } else if SurfSearch.opensAtSource(paper) {
            Text("Available at source").font(.body.weight(.semibold))
        } else if network.offline {
            Text("Surf is offline.").foregroundStyle(theme.secondaryInk)
        } else if checkedPaper != paper.id {
            RemileProgress("Looking for a PDF…")
        } else if let browser = pdfLookupFailure as? ReferencePDFResolver.BrowserPDF {
            let route = library.browserRoute(for: paper, browser: browser, customResolver: customResolver)
            SurfBrowserLink(route.title, url: route.url, emphasis: .standard, offline: network.offline)
        } else if let article = ReferencePublisherSource.openArticle(paper) {
            SurfBrowserLink("Open article", url: article, emphasis: .standard, offline: network.offline)
        } else if pdfLookupFailure.map(ReferencePDFResolver.isTransient) == true {
            Button("Retry PDF check") { checkedPaper = nil; lookupRevision = UUID() }
                .buttonStyle(RemileActionStyle())
        } else if let route = library.articleRoute(for: paper, customResolver: customResolver) {
            SurfBrowserLink(route.title, url: route.url, emphasis: .standard, offline: network.offline)
        } else {
            Text("Public PDF unavailable").font(RemileType.caption).foregroundStyle(theme.secondaryInk)
        }
    }

    private func previewStatus(_ preview: ReferencePDFResolver.Found) -> String {
        switch preview.origin {
        case .reference: "Already in Reference"
        case .search: "Indexed in Search"
        case .download:
            preview.source.isFileURL ? "PDF matched to this article" : "Public PDF available"
        }
    }

    @ViewBuilder private func detailLinks(for paper: ReferenceRecord) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { articleLinks(paper); Spacer(minLength: 0) }
            VStack(alignment: .leading, spacing: 4) { articleLinks(paper) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, RemileControl.rowSpacing).padding(.vertical, RemileControl.spacing)
        .background(theme.toolbar)
    }

    @ViewBuilder private func articleLinks(_ paper: ReferenceRecord) -> some View {
        if SurfSearch.opensAtSource(paper), let source = publisherURL(paper) {
            SurfBrowserLink("Open source", url: source, emphasis: .quiet, offline: network.offline)
        } else if let browser = pdfLookupFailure as? ReferencePDFResolver.BrowserPDF, browser.directPDF != nil {
            SurfBrowserLink("Open article", url: browser.article, emphasis: .quiet, offline: network.offline)
        } else if checkedPaper != paper.id || preview != nil || pdfLookupFailure.map(ReferencePDFResolver.isTransient) == true {
            if let route = library.articleRoute(for: paper, customResolver: customResolver) {
                SurfBrowserLink(route.title, url: route.url, emphasis: .quiet, offline: network.offline)
            }
        }
        if !SurfSearch.opensAtSource(paper) {
            Button("Import PDF…") { chooseLocalPDF(for: paper) }
                .buttonStyle(RemileActionStyle(emphasis: .quiet))
        }
    }

    private func openTray(selecting selection: Set<UUID>) {
        traySelection = selection
        showingTray = true
        searchFocused = false
        tray.checkQueued()
    }

    private func toggleTray(_ paper: ReferenceRecord) {
        if let item = tray.item(for: paper) {
            tray.remove(item.id)
            traySelection.remove(item.id)
        } else {
            let id = tray.add(paper)
            traySelection.insert(id)
            if selected?.id == paper.id {
                if let preview { tray.acceptPreview(preview, for: id) }
                else if let pdfLookupFailure, checkedPaper == paper.id { tray.recordMissingPDF(id, error: pdfLookupFailure) }
            }
        }
    }

    private func importTrayPDF(_ item: SurfDownloadTray.Item) {
        if let url = downloadedPDF() { tray.importPDF(url, for: item) }
    }

    private func importTrayPDFs(_ ids: Set<UUID>) {
        tray.importPDFs(downloadedPDFs(multiple: true), matching: ids)
    }

    private func collectBrowserPDFs(_ ids: Set<UUID>, chooseNewFolder: Bool) {
        if !chooseNewFolder, let location = SurfFolder.resolve(browserDownloadBookmark) {
            Task { await tray.startCollectingBrowserPDFs(in: location, matching: ids) }
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Choose Browser Downloads Folder"
        panel.message = "Surf will match new PDFs in this folder to the selected papers."
        panel.prompt = "Start Auto-import"
        let autoImport = NSButton(checkboxWithTitle: "Auto-import when I open papers in my browser", target: nil, action: nil)
        autoImport.state = browserDownloadBookmark.isEmpty || UserDefaults.standard.bool(forKey: "surf.autoImportOnOpen") ? .on : .off
        autoImport.sizeToFit()
        panel.accessoryView = autoImport
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.directoryURL = SurfFolder.resolve(browserDownloadBookmark)
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let location = panel.url else { return }
        browserDownloadBookmark = (try? SurfFolder.bookmark(location)) ?? Data()
        UserDefaults.standard.set(autoImport.state == .on && !browserDownloadBookmark.isEmpty, forKey: "surf.autoImportOnOpen")
        Task { await tray.startCollectingBrowserPDFs(in: location, matching: ids) }
    }

    private func downloadedPDF() -> URL? { downloadedPDFs(multiple: false).first }

    private func downloadedPDFs(multiple: Bool) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = multiple
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        return panel.runModal() == .OK ? panel.urls : []
    }

    private func chooseLocalPDF(for paper: ReferenceRecord) {
        if let url = downloadedPDF() { _ = stageLocalPDF(url, for: paper) }
    }

    private func stageLocalPDF(_ url: URL, for paper: ReferenceRecord) -> Bool {
        guard url.isFileURL, selected?.id == paper.id, !SurfSearch.opensAtSource(paper),
              preview == nil, localPDFImport == nil, !saving else { return false }
        importError = nil
        localPDFImport = LocalPDFImport(url: url, paper: paper)
        return true
    }

    private func importPDF(_ request: LocalPDFImport) async {
        defer { if localPDFImport?.id == request.id { localPDFImport = nil } }
        do {
            let found = try await DocumentWorkerPool.shared.run {
                try SurfFolder.preview(localPDF: request.url, for: request.paper)
            }
            try Task.checkCancellation()
            guard localPDFImport?.id == request.id, selected?.id == request.paper.id else { return }
            checkedPaper = request.paper.id
            preview = found
        } catch {
            if !Task.isCancelled, localPDFImport?.id == request.id { importError = error.localizedDescription }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: RemileControl.spacing) {
            if let saveError {
                Text(saveError).font(RemileType.caption).foregroundStyle(RemileStyle.warning)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: RemileControl.spacing) {
                    saveDestination.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: RemileControl.spacing)
                    saveActions.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: RemileControl.spacing) {
                    saveDestination
                    HStack { Spacer(minLength: 0); saveActions }
                }
            }
        }
        .padding(.horizontal, RemileDialogSize.margin).padding(.vertical, RemileControl.spacing)
        .background(theme.toolbar)
    }

    @ViewBuilder private var saveDestination: some View {
        if let saved {
            Text("Saved \(saved.lastPathComponent)")
                .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                .lineLimit(1).truncationMode(.middle)
        } else {
            SurfFolderButton(folder: folder, chooseFolder: chooseFolder).disabled(saving)
        }
    }

    private var saveActions: some View {
        HStack(spacing: RemileControl.spacing) {
            if let saved {
                Button(action: { NSWorkspace.shared.activateFileViewerSelecting([saved]) }) {
                    SymbolIcon(systemName: "arrow.up.forward")
                }.buttonStyle(RemileToolStyle()).accessibilityLabel("Show in Finder").remileHelp("Show in Finder")
            }
            Button(saving ? "Saving…" : preview?.isPreprint == true ? "Save preprint" : "Save PDF", action: save)
                .buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(preview == nil || saving || saved != nil)
        }
    }

    private func placeholder(_ message: String) -> some View {
        Text(message).foregroundStyle(theme.secondaryInk).multilineTextAlignment(.center)
            .padding(18).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func submit() {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !network.offline, !saving else { return }
        guard !searching || request?.query != value else { return }
        request = SearchRequest(query: value)
        compactDetail = false
        searchFocused = false
    }

    private func retryPreviousSearch() {
        guard let value = request?.query, !network.offline, !searching, !saving else { return }
        request = SearchRequest(query: value)
        compactDetail = false
        searchFocused = false
    }

    private func search(_ request: SearchRequest) async {
        guard !Task.isCancelled, self.request == request else { return }
        let earlier = displayedQuery == request.query ? papers : []
        if displayedQuery != request.query || papers.isEmpty {
            selectionPinned = false
            select(nil)
            papers = []
            accessByDOI = [:]
            openPaperIDs = []
            localPaperLabels = [:]
        }
        displayedQuery = request.query
        searching = true
        searchError = nil
        searchCanRetry = false
        searchIncomplete = false
        defer { if self.request == request { searching = false } }
        var failedSources: [String] = []
        do {
            let value = request.query
            let doi = ReferenceDuplicates.normaliseDOI(value)
            if !doi.hasPrefix("10."), SurfSearch.archiveIdentifier(value) == nil,
               let url = URL(string: value), url.scheme != nil, !value.lowercased().hasPrefix("doi:") {
                guard value.utf8.count <= 16_384, ReferencePaperLookup.publicURL(url) else {
                    throw ReferenceFailure("Enter a public HTTPS link.")
                }
                if let identified = try? await ReferencePaperLookup.publisherPaper(at: url) {
                    try Task.checkCancellation()
                    guard self.request == request else { return }
                    await publishSearchResults([identified], for: request)
                } else {
                    let (record, found) = try await ReferencePDFResolver.fromLink(url, target: nil)
                    try Task.checkCancellation()
                    guard self.request == request else { return }
                    let paper = ReferencePaperLookup.Paper(record: record)
                    papers = [paper]
                    select(paper)
                    preview = found
                    if found != nil { openPaperIDs.insert(paper.id) }
                }
            } else {
                var received: [ReferencePaperLookup.Paper] = []
                let found = try await ReferencePaperLookup.surfSearch(value, deadline: Date().addingTimeInterval(20), onFinished: { failures in
                    failedSources = failures
                }) { records in
                    guard !Task.isCancelled, self.request == request, !records.isEmpty else { return }
                    received = records.map { ReferencePaperLookup.Paper(record: $0) }
                    if earlier.isEmpty { updateSearchResults(received) }
                }
                try Task.checkCancellation()
                guard self.request == request else { return }
                searchIncomplete = !failedSources.isEmpty
                let latest = found.isEmpty ? received : found
                let settled = SurfSearch.settledResults(latest.map(\.record), earlier: earlier.map(\.record),
                                                       incomplete: searchIncomplete).map { ReferencePaperLookup.Paper(record: $0) }
                if !searchIncomplete && settled.isEmpty { selectionPinned = false }
                await publishSearchResults(settled, for: request)
            }
        } catch {
            guard !Task.isCancelled, self.request == request else { return }
            searchIncomplete = !failedSources.isEmpty || !earlier.isEmpty
            searchCanRetry = ReferencePDFResolver.isTransient(error)
            searchError = searchCanRetry ? "Search interrupted" : error.localizedDescription
        }
    }

    private func publishSearchResults(_ found: [ReferencePaperLookup.Paper], for request: SearchRequest) async {
        updateSearchResults(found)
        searching = false
        let routes = try? await ReferencePaperLookup.indexedAccess(for: papers, deadline: Date().addingTimeInterval(6))
        guard !Task.isCancelled, self.request == request else { return }
        accessByDOI = routes ?? [:]
    }

    private func updateSearchResults(_ found: [ReferencePaperLookup.Paper]) {
        guard let selected else {
            papers = found
            select(found.first)
            return
        }
        let doi = ReferenceDuplicates.normaliseDOI(selected.record.fields["doi"] ?? "")
        var updated = found
        let match = updated.firstIndex {
            $0.id == selected.id || (!doi.isEmpty && ReferenceDuplicates.normaliseDOI($0.record.fields["doi"] ?? "") == doi)
        }
        if let match, selectionPinned || match == 0 {
            var record = updated[match].record
            record.id = selected.id
            updated[match] = .init(record: record)
            self.selected = updated[match]
        } else if selectionPinned {
            updated = Array(updated.prefix(19)) + [selected]
        } else {
            select(updated.first)
        }
        papers = updated
    }

    private func accessRoute(for paper: ReferencePaperLookup.Paper) -> ReferencePaperLookup.IndexedAccess? {
        if openPaperIDs.contains(paper.id) || ReferencePublisherSource.openArticle(paper.record) != nil { return .open }
        guard !SurfSearch.opensAtSource(paper.record) else { return nil }
        if SurfSearch.isPreprint(paper.record), ReferencePDFResolver.archiveID(paper.record) != nil { return .open }
        let doi = ReferenceDuplicates.normaliseDOI(paper.record.fields["doi"] ?? "")
        return accessByDOI[doi]
    }

    private func select(_ paper: ReferencePaperLookup.Paper?) {
        guard selected?.id != paper?.id else { return }
        selected = paper
        localPDFImport = nil
        checkedPaper = nil
        pdfLookupFailure = nil
        lookupRevision = UUID()
        importError = nil
        preview = nil
        saveError = nil
        saved = nil
    }

    private func findPDF(_ paper: ReferencePaperLookup.Paper) async {
        guard !SurfSearch.opensAtSource(paper.record) else { return }
        let revision = lookupRevision
        do {
            let found = try await SurfDownloadTray.resolve(paper.record)
            guard !Task.isCancelled, lookupRevision == revision, selected?.id == paper.id,
                  localPDFImport == nil, preview == nil else { return }
            checkedPaper = paper.id
            pdfLookupFailure = nil
            preview = found
            if found.origin == .download { openPaperIDs.insert(paper.id) }
            else { localPaperLabels[paper.id] = previewStatus(found) }
            if let item = tray.item(for: paper.record) { tray.acceptPreview(found, for: item.id) }
        } catch {
            guard !Task.isCancelled, !network.offline, lookupRevision == revision, selected?.id == paper.id else { return }
            pdfLookupFailure = error
            checkedPaper = paper.id
            if let item = tray.item(for: paper.record) { tray.recordMissingPDF(item.id, error: error) }
        }
    }

    private func publisherURL(_ paper: ReferenceRecord) -> URL? {
        ReferencePDFResolver.seeds(paper).first?.url
    }

    private func restoreFolder() {
        guard !folderBookmark.isEmpty else { return }
        folder = SurfFolder.resolve(folderBookmark)
    }

    private func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Save PDFs to Folder"
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        folder = url
        folderBookmark = (try? SurfFolder.bookmark(url)) ?? Data()
        saveError = nil
        saved = nil
        return url
    }

    private func save() {
        guard !saving, let preview, let paper = selected?.record,
              let destination = folder ?? chooseFolder() else { return }
        saving = true
        saveError = nil
        Task {
            defer { saving = false }
            do {
                saved = try await Task.detached(priority: .userInitiated) {
                    try SurfFolder.save(preview.data, title: paper.displayTitle, in: destination)
                }.value
            } catch {
                saveError = error.localizedDescription
            }
        }
    }
}

struct SurfFolderButton: View {
    let folder: URL?
    let chooseFolder: () -> URL?

    var body: some View {
        Button(action: { _ = chooseFolder() }) {
            SymbolLabel(folder?.lastPathComponent ?? "Choose folder…", systemImage: "folder")
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 190, alignment: .leading)
        }
        .buttonStyle(RemileActionStyle(emphasis: .quiet, compactIcon: true))
        .accessibilityLabel("Save to folder")
        .accessibilityValue(folder?.lastPathComponent ?? "No folder")
        .remileHelp(folder?.path ?? "Choose folder")
    }
}

struct SurfBrowserLink: View {
    @Environment(\.openURL) private var openURL
    let title: String
    let url: URL
    let emphasis: RemileActionStyle.Emphasis
    let offline: Bool

    init(_ title: String, url: URL, emphasis: RemileActionStyle.Emphasis, offline: Bool) {
        self.title = title
        self.url = url
        self.emphasis = emphasis
        self.offline = offline
    }

    var body: some View {
        Button {
            guard !offline, ReferencePaperLookup.publicURL(url) else { return }
            openURL(url)
        } label: {
            SymbolLabel(title + " in browser", systemImage: "arrow.up.forward")
        }
        .buttonStyle(RemileActionStyle(emphasis: emphasis))
        .disabled(offline)
    }
}
