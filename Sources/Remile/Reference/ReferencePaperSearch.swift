import SwiftUI
import UniformTypeIdentifiers

struct ReferencePaperSearch: View {
    @Environment(\.workspaceVisualTheme) private var visualTheme
    @ObservedObject var model: ReferenceModel
    @ObservedObject private var network = NetworkAccessState.shared
    var target: ReferenceRecord? = nil
    @RemileDismiss private var dismiss
    @Environment(\.openURL) private var openURL
    @StateObject private var state = Presentation()
    @FocusState private var queryFocused: Bool
    private final class Presentation: ObservableObject {
        @Published var query = ""
        @Published var papers: [ReferencePaperLookup.Paper] = []
        @Published var selected: UUID?
        @Published var pdfs: [URL] = []
        @Published var fetched: ReferencePDFResolver.Found?
        @Published var loading = false
        @Published var findingPDF = false
        @Published var adding = false
        @Published var searched = false
        @Published var error: String?
        @Published var pdfMessage: String?
        @Published var submittedLink: URL?
        @Published var publisher: ReferencePublisherSource?
        var submittedQuery: String?
        var searchID = UUID()
        var searchTask: Task<Void, Never>?
        var pdfTask: Task<Void, Never>?
        var addTask: Task<Void, Never>?
    }
    private var chosen: ReferencePaperLookup.Paper? { state.papers.first { $0.id == state.selected } }
    private var browserSource: URL? {
        state.submittedLink ?? chosen.flatMap { ReferencePDFResolver.seeds($0.record).first?.url }
    }
    private var publisherSource: ReferencePublisherSource? {
        chosen == nil ? nil : ReferencePublisherSource(browserSource)
    }
    private var canChoosePDF: Bool {
        !state.loading && !state.findingPDF && state.pdfs.isEmpty && (chosen != nil || state.submittedLink != nil)
    }
    private var canAddCitationOnly: Bool {
        target == nil && chosen != nil && !state.loading
    }
    private var primaryActionTitle: String {
        if state.adding { return "Adding…" }
        if !state.pdfs.isEmpty { return target == nil ? "Add PDF to Library" : "Attach PDF" }
        if canAddCitationOnly { return chosen?.record.type == "online" ? "Add Web Page" : "Add without PDF" }
        if canChoosePDF { return publisherSource != nil && !network.offline ? "Get PDF" : "Choose PDF…" }
        return "Attach PDF"
    }
    private var moreActions: [RemileMenuCommand] {
        let choosePDF = canChoosePDF
        let citationOnly = canAddCitationOnly
        let publisher = publisherSource
        var commands: [RemileMenuCommand] = []
        if choosePDF, citationOnly, let publisher, !network.offline {
            commands.append(.init(title: "Get PDF") { state.publisher = publisher })
        }
        if choosePDF, citationOnly || (publisher != nil && !network.offline) {
            commands.append(.init(title: "Choose PDF…", action: chooseLocalPDF))
        }
        if choosePDF, let link = browserSource {
            commands.append(.init(title: "Open in browser", enabled: !network.offline, symbol: "arrow.up.forward") { openURL(link) })
        }
        if citationOnly, !state.pdfs.isEmpty {
            commands.append(.init(title: "Add without PDF") { add(includePDF: false) })
        }
        return commands
    }

    private func summary(_ record: ReferenceRecord) -> String {
        let contributors = record.shortContributors
        let source = ReferenceColumn.publication.value(record)
        return [contributors, record.year, source == contributors ? "" : source]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
    var body: some View {
        Group {
            if let source = state.publisher, let paper = chosen {
                ReferencePublisherAccess(source: source, record: paper.record, close: { state.publisher = nil }) { found in
                    guard state.selected == paper.id else { return }
                    state.fetched = found
                    state.pdfs = [found.source]
                    state.pdfMessage = nil
                    state.publisher = nil
                }
            } else {
                lookup
            }
        }
        .remileDialogSize(.browser, height: 550)
        .background(RemileStyle.background).tint(RemileStyle.accent)
        .onAppear {
            if let target { state.query = target.fields["doi"].flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? target.title; state.papers = [.init(record: target)]; state.selected = target.id; findPDF(.init(record: target)) }
            else { queryFocused = true }
        }
        .onDisappear { state.searchTask?.cancel(); state.pdfTask?.cancel(); state.addTask?.cancel(); state.fetched = nil; state.pdfs = [] }
    }

    private var lookup: some View {
        let query = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let waitingForQuery = state.loading && state.submittedQuery == query
        return VStack(alignment: .leading, spacing: 16) {
            Text("Find a paper").font(.title2.weight(.semibold))
            if let target { Text("Attach to: " + target.displayTitle).font(RemileType.caption).foregroundStyle(.secondary).lineLimit(2) }
            HStack {
                TextField("DOI, title or link", text: $state.query).modifier(PreferenceFieldStyle())
                    .focused($queryFocused).onSubmit { search() }
                Button(waitingForQuery ? "Searching…" : "Search", action: search).disabled(waitingForQuery || state.adding || query.isEmpty)
            }
            if state.loading { RemileProgress().accessibilityLabel("Searching papers").frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if state.searched && state.papers.isEmpty, let error = state.error {
                VStack(spacing: RemileControl.spacing) {
                    Text("Search could not be completed").font(visualTheme.panelHeadingFont)
                    Text(error).font(RemileType.caption).foregroundStyle(visualTheme.secondaryInk)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    Button("Try again", action: search).buttonStyle(RemileActionStyle())
                        .disabled(network.offline || state.adding || query.isEmpty)
                }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            else if state.searched && state.papers.isEmpty {
                Text("No matching papers").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { ScrollView {
                VStack(spacing: 8) {
                    ForEach(state.papers) { paper in
                        Button {
                            guard state.selected != paper.id else { return }
                            state.selected = paper.id
                            findPDF(paper)
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                Text(paper.record.displayTitle).font(RemileType.callout.weight(.medium)).lineLimit(2)
                                Text(summary(paper.record)).font(RemileType.caption).foregroundStyle(.secondary).lineLimit(2)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                                .background(state.selected == paper.id ? RemileStyle.accent.opacity(0.14) : RemileStyle.surface, in: RoundedRectangle(cornerRadius: visualTheme.controlRadius)).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(state.adding)
                            .accessibilityAddTraits(state.selected == paper.id ? .isSelected : [])
                    }
                }.padding(.vertical, 3).scrollContentGutter()
            }.frame(maxHeight: .infinity) }
            if chosen != nil {
                if state.findingPDF { HStack { RemileProgress().controlSize(.small).accessibilityHidden(true); Text("Looking for a PDF…").foregroundStyle(.secondary) }.font(RemileType.caption) }
                else if let url = state.pdfs.first {
                    SymbolLabel(url.isFileURL ? url.lastPathComponent : "PDF ready", systemImage: "paperclip")
                        .font(RemileType.caption).foregroundStyle(.secondary).lineLimit(1)
                        .remileHelp([url.host ?? "", state.fetched?.version ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                } else if let message = state.pdfMessage {
                    Text(message).font(RemileType.caption).foregroundStyle(.secondary)
                }
            }
            if let error = state.error ?? model.error, !(state.searched && state.papers.isEmpty && state.error != nil) {
                Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning).fixedSize(horizontal: false, vertical: true)
            }
            RemileActionRow {
                let commands = moreActions
                if !commands.isEmpty {
                    RemileCommandMenu(title: "More actions", iconOnly: true, commands: commands) {
                        SymbolIcon(systemName: "ellipsis")
                    }.remileHelp("More actions").disabled(state.adding || model.busy)
                }
                Button("Cancel", role: .cancel) {
                    state.searchTask?.cancel()
                    state.pdfTask?.cancel()
                    state.addTask?.cancel()
                    dismiss()
                }
                .buttonStyle(RemileActionStyle(emphasis: .quiet)).keyboardShortcut(.cancelAction).disabled(model.busy)
                if canAddCitationOnly || canChoosePDF || !state.pdfs.isEmpty {
                    Button(primaryActionTitle) {
                        if !state.pdfs.isEmpty {
                            add(includePDF: true)
                        } else if canAddCitationOnly {
                            add(includePDF: false)
                        } else if let publisher = publisherSource, !network.offline {
                            state.publisher = publisher
                        } else {
                            chooseLocalPDF()
                        }
                    }
                    .buttonStyle(RemileActionStyle(emphasis: .primary)).keyboardShortcut(.defaultAction)
                    .disabled(state.adding || model.busy)
                }
            }
        }.padding(24)
    }
    private func search() {
        let query = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !state.adding, !query.isEmpty, !state.loading || state.submittedQuery != query else { return }
        state.searchTask?.cancel()
        let searchID = UUID()
        state.searchID = searchID; state.submittedQuery = query
        queryFocused = false
        state.pdfTask?.cancel(); state.pdfs = []; state.fetched = nil; state.selected = nil; state.error = nil; state.loading = true; state.searched = true; state.papers = []
        state.submittedLink = nil; state.findingPDF = false; state.pdfMessage = nil
        state.searchTask = Task { @MainActor in
            defer { if state.searchID == searchID { state.loading = false } }
            do {
                if let scheme = URLComponents(string: query)?.scheme?.lowercased(), ["https", "http", "file"].contains(scheme),
                   !ReferenceDuplicates.normaliseDOI(query).hasPrefix("10.") {
                    guard query.utf8.count <= 16_384, let url = URL(string: query), ReferencePaperLookup.publicURL(url) else {
                        throw ReferenceFailure("Enter a public HTTPS link.")
                    }
                    state.submittedLink = url
                    let publisherPaper: ReferencePaperLookup.Paper?
                    if let target, ReferencePublisherSource(url) != nil {
                        publisherPaper = .init(record: target)
                    } else {
                        publisherPaper = target == nil ? try? await ReferencePaperLookup.publisherPaper(at: url) : nil
                    }
                    try Task.checkCancellation()
                    if let paper = publisherPaper {
                        state.papers = [paper]; state.selected = paper.id
                        findPDF(paper, startingAt: url)
                    } else {
                        let (record, found) = try await ReferencePDFResolver.fromLink(url, target: target)
                        try Task.checkCancellation()
                        state.papers = [.init(record: record)]; state.selected = record.id
                        state.fetched = found; state.pdfs = found.map { [$0.source] } ?? []
                    }
                    return
                }
                let papers = try await ReferencePaperLookup.search(query); try Task.checkCancellation()
                state.papers = papers
                if let first = papers.first { state.selected = first.id; findPDF(first) }
            } catch is CancellationError { }
            catch { if !Task.isCancelled { state.error = state.submittedLink == nil ? error.localizedDescription : (error as? ReferenceFailure)?.localizedDescription ?? "The link could not be opened. Try it in your browser." } }
        }
    }
    private func findPDF(_ paper: ReferencePaperLookup.Paper, startingAt url: URL? = nil) {
        state.pdfTask?.cancel(); state.pdfs = []; state.fetched = nil; state.pdfMessage = nil; state.findingPDF = true
        let open = RemileWindows.shared.models.compactMap { $0.reader.url } + RemileWindows.shared.models.compactMap { $0.selectedHit.map { URL(fileURLWithPath: $0.path) } }
        let records = model.records, repository = model.repository
        state.pdfTask = Task { @MainActor in
            do {
                let local = try await DocumentWorkerPool.shared.run {
                    var candidates = Array(open.prefix(20))
                    for record in records {
                        if candidates.count == 20 { break }
                        try Task.checkCancellation()
                        guard record.trashed == nil, !record.attachments.isEmpty,
                              ReferencePaperLookup.matches(paper.record, fields: record.fields) else { continue }
                        candidates += record.attachments.prefix(20 - candidates.count).map(repository.attachmentURL)
                    }
                    return try ReferencePaperLookup.localPDFs(for: paper.record, candidates: candidates)
                }
                try Task.checkCancellation()
                guard state.selected == paper.id else { return }
                if !local.isEmpty {
                    state.pdfs = local; state.findingPDF = false; return
                }
                if !NetworkAccess.offline, let publisher = ReferencePublisherSource(url) {
                    state.findingPDF = false; state.publisher = publisher; return
                }
                let found = try await ReferencePDFResolver.resolve(paper.record, startingAt: url); try Task.checkCancellation()
                guard state.selected == paper.id else { return }; state.fetched = found; state.pdfs = [found.source]; state.findingPDF = false
            } catch {
                guard !Task.isCancelled, state.selected == paper.id else { return }
                state.findingPDF = false
                state.pdfMessage = state.submittedLink == nil ? error.localizedDescription : (error as? ReferenceFailure)?.localizedDescription ?? "No accessible PDF found. Try it in your browser."
            }
        }
    }
    private func chooseLocalPDF() {
        guard model.importDestination(target: target) != nil else {
            state.error = ReferenceModel.importDestinationMessage
            return
        }
        guard let paper = chosen else { model.chooseFiles(target: target); dismiss(); return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        state.pdfTask?.cancel()
        state.pdfMessage = nil; state.findingPDF = true
        state.pdfTask = Task { @MainActor in
            do {
                let bytes = try await DocumentWorkerPool.shared.run { try ReferencePDFResolver.readLocal(url, for: paper.record) }
                try Task.checkCancellation()
                guard state.selected == paper.id else { return }
                state.fetched = .init(data: bytes, source: url, version: "")
                state.pdfs = [url]; state.findingPDF = false
            } catch {
                guard !Task.isCancelled, state.selected == paper.id else { return }
                state.pdfMessage = error.localizedDescription; state.findingPDF = false
            }
        }
    }

    private func add(includePDF: Bool) {
        guard let paper = chosen, !state.adding, !includePDF || !state.pdfs.isEmpty else { return }
        guard let library = model.importDestination(target: target) else {
            state.error = ReferenceModel.importDestinationMessage
            return
        }
        state.adding = true; state.error = nil
        if !includePDF { state.pdfTask?.cancel(); state.findingPDF = false }
        let urls = includePDF ? state.pdfs : []
        let fetched = includePDF ? state.fetched : nil
        state.addTask = Task { @MainActor in
            do {
                let pdf: Data?
                if let fetched { pdf = fetched.data }
                else if let local = urls.first, local.isFileURL {
                    pdf = try await DocumentWorkerPool.shared.run { try ReferencePDFResolver.readLocal(local, for: paper.record) }
                } else { pdf = nil }
                try Task.checkCancellation()
                if let target {
                    guard let pdf else { throw ReferenceFailure("Choose a PDF before attaching it.") }
                    model.attachFetched(pdf, to: target, completion: { dismiss() }, failure: { state.adding = false })
                } else { model.addFetched(paper.record, pdf: pdf, libraryID: library, completion: { dismiss() }, failure: { state.adding = false }) }
            } catch {
                if !Task.isCancelled { state.error = error.localizedDescription; state.adding = false }
            }
        }
    }
}
