import AppKit
import SwiftUI
import WebKit

enum SurfTrayGroup: String, CaseIterable {
    case checking = "Checking for PDFs"
    case ready = "Ready to download"
    case open = "Open or import"
    case retry = "Needs a retry"

    init(status: SurfDownloadTray.Status) {
        switch status {
        case .queued, .checking: self = .checking
        case .ready: self = .ready
        case .browser, .library: self = .open
        case .retry: self = .retry
        }
    }
}

struct SurfTraySectionRow: Identifiable {
    struct ID: Hashable { let group: SurfTrayGroup; let item: UUID }
    let group: SurfTrayGroup
    let item: SurfDownloadTray.Item
    var id: ID { ID(group: group, item: item.id) }
}

struct SurfDownloadTrayView: View {
    private struct BrowserRequest: Identifiable {
        let item: SurfDownloadTray.Item
        let source: ReferencePublisherSource
        var id: UUID { item.id }
    }

    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.openURL) private var openURL
    @RemileMotionDisabled private var reduceMotion
    @State private var opening = false
    @State private var browserQueue: [BrowserRequest] = []
    @State private var stagedBrowserID: UUID?
    @State private var webStore: WKWebsiteDataStore?
    @State private var chromeRequest: SurfDownloadTray.Item?
    @State private var chromeTask: Task<Void, Never>?
    @State private var chromeRun: UUID?
    @State private var chromeError: String?
    @State private var chromeReady = false
    @State private var chromeDirect = false
    @State private var chromeBatch: [UUID] = []
    @State private var chromeBatchProcessed: Set<UUID> = []
    @State private var chromeBatchFinished = 0
    @State private var chromeBatchTotal = 0
    @AppStorage("surf.chromeSessionAcknowledged") private var chromeAcknowledged = false
    private var browserRequest: BrowserRequest? { browserQueue.first }
    @ObservedObject var tray: SurfDownloadTray
    @Binding var selection: Set<UUID>
    let library: SurfLibrary
    let resolver: String
    let folder: URL?
    let offline: Bool
    let chooseFolder: () -> URL?
    let importPDF: (SurfDownloadTray.Item) -> Void
    let importPDFs: (Set<UUID>) -> Void
    let collectPDFs: (Set<UUID>, Bool) -> Void

    private var selectable: Set<UUID> { Set(tray.items.map(\.id)) }
    private var selected: Set<UUID> { selection.intersection(selectable) }
    private var ready: Int { tray.items.filter { selection.contains($0.id) && $0.isReady }.count }
    private var needsPDF: [SurfDownloadTray.Item] {
        tray.items.filter(\.isBrowserPDF) + tray.items.filter { $0.status == .library }
    }
    private var retryCount: Int { tray.items.filter { selection.contains($0.id) && $0.status == .retry }.count }

    var body: some View {
        GeometryReader { area in
            if tray.items.isEmpty {
                Text(tray.downloadSummary ?? "Add papers from Surf search or find PDFs from Reference.")
                    .foregroundStyle(theme.secondaryInk).multilineTextAlignment(.center)
                    .padding(18).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    list(compact: area.size.width < 660).frame(maxHeight: .infinity)
                    footer
                }
            }
        }
        .foregroundStyle(theme.ink)
        .remileModal(presented: browserRequest != nil) { _ in
            if let request = browserRequest {
                ReferencePublisherAccess(source: request.source, record: request.item.paper, dataStore: webStore, temporarySession: true,
                                         autoDetectPDF: true, chromeFallback: library == .aalto && SurfChromeSession.aaltoURL(for: request.item.paper) != nil ? {
                    browserQueue.removeAll()
                    webStore = nil
                    beginChrome(request.item, direct: true)
                } : nil,
                                         backTitle: "Back to tray", close: {
                    stagedBrowserID = nil
                    browserQueue.removeAll()
                    webStore = nil
                }) { found in
                    try await tray.receiveBrowserPDF(found, for: request.id)
                    guard browserRequest?.id == request.id else { return }
                    stagedBrowserID = request.id
                    if let window = NSApplication.shared.keyWindow {
                        NSAccessibility.post(element: window, notification: .announcementRequested,
                                             userInfo: [.announcement: "PDF added to tray", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
                    }
                }
                .id(request.id)
                .remileDialogSize(.publisher, height: 900)
                .overlay(alignment: .bottom) {
                    if stagedBrowserID == request.id {
                        browserSuccess
                            .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 5)))
                    }
                }
                .animation(reduceMotion ? nil : RemileMotion.feedback, value: stagedBrowserID)
            }
        }
        .remileModal(presented: chromeRequest != nil) { size in
            RemilePrompt(title: "Library access", actionTitle: chromeReady ? "Continue with Chrome" : "Get Chrome",
                         availableWidth: size.width, canConfirm: chromeTask == nil,
                         cancel: cancelChrome, confirm: {
                if chromeReady { chromeAcknowledged = true; startChrome(allowSignIn: true) }
                else { openURL(SurfChromeSetup.downloadURL) }
            }) {
                VStack(alignment: .leading, spacing: RemileControl.spacing) {
                    Text(chromeReady
                         ? (!chromeBatch.isEmpty ? "Sign in once to find the selected PDFs."
                            : chromeDirect ? "Surf uses its own Chrome session to find this PDF."
                            : "Sign in with Chrome. Surf uses this library session to open the paper here.")
                         : "Open the paper in your browser or install Chrome for Surf’s separate session.")
                    if chromeTask != nil {
                        HStack(spacing: RemileControl.spacing) {
                            RemileProgress().controlSize(.small)
                            Text(chromeBatch.isEmpty ? "Finding PDF…" : "Finding PDFs… \(chromeBatchFinished) of \(chromeBatchTotal)")
                        }
                    }
                    if let chromeError { Text(chromeError).foregroundStyle(RemileStyle.warning) }
                    if chromeBatch.isEmpty, let item = chromeRequest, chromeTask == nil,
                       let route = library.articleRoute(for: item.paper, customResolver: resolver),
                       let source = ReferencePublisherSource(surfURL: route.url) {
                        Button("Open in remile") {
                            tray.useLibraryWhileChecking(item.id)
                            cancelChrome()
                            browse([BrowserRequest(item: item, source: source)])
                        }.buttonStyle(RemileActionStyle(emphasis: .quiet))
                        Button("Open in default browser") {
                            tray.useLibraryWhileChecking(item.id)
                            cancelChrome()
                            open([(id: item.id, url: route.url)])
                        }.buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(offline)
                    }
                }
            }
            .onAppear { chromeReady = SurfChromeSetup.chromeExecutable() != nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if chromeRequest != nil { chromeReady = SurfChromeSetup.chromeExecutable() != nil }
        }
        .onDisappear { cancelChrome() }
        .animation(reduceMotion ? nil : RemileMotion.feedback, value: browserQueue.isEmpty)
        .task(id: stagedBrowserID) {
            guard let stagedBrowserID else { return }
            do { try await Task.sleep(for: .milliseconds(850)) }
            catch { return }
            guard browserRequest?.id == stagedBrowserID else { return }
            self.stagedBrowserID = nil
            browserQueue.removeFirst()
            if browserQueue.isEmpty { webStore = nil }
        }
    }

    private var browserSuccess: some View {
        let shape = RoundedRectangle(cornerRadius: theme.controlRadius)
        return HStack(spacing: RemileControl.spacing) {
            Text("PDF added to tray").font(theme.controlFont.weight(.semibold))
        }
        .foregroundStyle(theme.ink)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(theme.surface, in: shape)
        .overlay { shape.strokeBorder(theme.ink.opacity(0.35)) }
        .padding(16)
        .allowsHitTesting(false)
    }

    private func list(compact: Bool) -> some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    selectAll
                    Spacer(minLength: RemileControl.spacing)
                    browserActions
                }
                VStack(alignment: .leading, spacing: RemileControl.spacing) {
                    selectAll
                    RemileActionRow { browserActions }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
            collectionStatus
            if let message = tray.downloadSummary ?? tray.importSummary {
                Text(message).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                    .padding(.horizontal, 14).padding(.bottom, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            WorkspaceRule()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(SurfTrayGroup.allCases, id: \.self) { section in
                        group(section, items: tray.items.filter { SurfTrayGroup(status: $0.status) == section }, compact: compact)
                    }
                }
            }
        }
    }

    private var selectAll: some View {
        let allSelected = !selectable.isEmpty && selected == selectable
        return Button {
            if allSelected { selection.subtract(selectable) }
            else { selection.formUnion(selectable) }
        } label: {
            SymbolLabel(allSelected ? "Deselect all" : "Select all", systemImage: selected.isEmpty ? "square" :
                allSelected ? "checkmark.square" : "minus.square")
        }
        .buttonStyle(RemileActionStyle(emphasis: .quiet, compactIcon: true))
        .disabled(selectable.isEmpty || tray.saving)
        .accessibilityValue(selected.isEmpty ? "None selected" : allSelected ? "All selected" : "Partially selected")
    }

    @ViewBuilder private var browserActions: some View {
        let selectedItems = tray.items.filter { selection.contains($0.id) }
        let aaltoItems = selectedItems.filter { item in
            guard library == .aalto, SurfChromeSession.aaltoURL(for: item.paper) != nil else { return false }
            return item.acceptsPDF || (item.status == .checking && tray.isCheckingPublicPDF(item.id))
        }
        let requests = needsPDF.compactMap { item in
            selection.contains(item.id) ? browserRequest(for: item) : nil
        }
        if aaltoItems.count > 1 {
            Button("Get PDFs via Aalto…") { beginAaltoBatch(aaltoItems) }
                .buttonStyle(RemileActionStyle())
                .disabled(offline || opening || tray.saving || tray.importing || tray.preparingCollection || tray.collectingFolder != nil)
        }
        if selectedItems.count > 1, !requests.isEmpty,
           (aaltoItems.count < 2 || requests.contains(where: { SurfChromeSession.aaltoURL(for: $0.item.paper) == nil })) {
            Button(requests.count == 1 ? "Read 1 paper" : "Read \(requests.count) papers") { browse(requests) }
                .buttonStyle(RemileActionStyle())
                .disabled(offline || opening || tray.preparingCollection)
                .remileHelp("Open the selected papers in remile")
        }
        let importable = Set(selectedItems.filter { $0.acceptsPDF && $0.status != .queued }.map(\.id))
        if !importable.isEmpty || tray.importing {
            let canCollect = tray.collectingFolder == nil && !tray.preparingCollection
            RemileCommandMenu(title: "Import PDFs", commands: [
                .init(title: "Choose PDFs…") { importPDFs(importable) },
                .init(title: "Start auto-import", enabled: canCollect, startsGroup: true) { collectPDFs(importable, false) },
                .init(title: "Choose folder and start…", enabled: canCollect) { collectPDFs(importable, true) }
            ]) {
                if tray.importing {
                    RemileProgress("Import PDFs").controlSize(.small)
                } else {
                    Text("Import PDFs")
                }
            }
            .fixedSize()
            .disabled(tray.importing || tray.saving)
            .accessibilityValue(tray.importing ? "Matching PDFs" : "")
        }
    }

    @ViewBuilder private var collectionStatus: some View {
        if tray.preparingCollection || tray.collectingFolder != nil {
            HStack(spacing: RemileControl.spacing) {
                Group {
                    if let folder = tray.collectingFolder {
                        Text("Collecting from \(folder.lastPathComponent)")
                    } else {
                        RemileProgress("Preparing auto-import…").controlSize(.small)
                    }
                }
                .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                .lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Stop auto-import", action: tray.stopCollectingBrowserPDFs)
                    .buttonStyle(RemileActionStyle(emphasis: .quiet))
            }
            .padding(.horizontal, 14).padding(.bottom, 7)
        }
    }

    private func browserRoute(for item: SurfDownloadTray.Item) -> (title: String, url: URL)? {
        switch item.status {
        case .browser(let browser):
            return library.browserRoute(for: item.paper, browser: browser, customResolver: resolver)
        case .library:
            return library.articleRoute(for: item.paper, customResolver: resolver)
        default:
            return nil
        }
    }

    private func cancelChrome() {
        chromeTask?.cancel()
        tray.stopAaltoBatch(Set(chromeBatch).subtracting(chromeBatchProcessed))
        chromeTask = nil
        chromeRun = nil
        chromeRequest = nil
        chromeError = nil
        chromeDirect = false
        chromeBatch = []
        chromeBatchProcessed = []
        chromeBatchFinished = 0
        chromeBatchTotal = 0
    }

    private func startChrome(allowSignIn: Bool) {
        if !chromeBatch.isEmpty { startAaltoBatch(allowSignIn: allowSignIn); return }
        guard let item = chromeRequest, let url = SurfChromeSession.aaltoURL(for: item.paper), chromeTask == nil else { return }
        tray.useLibraryWhileChecking(item.id)
        if tray.items.first(where: { $0.id == item.id })?.isReady == true { cancelChrome(); return }
        chromeError = nil
        let run = UUID()
        chromeRun = run
        chromeTask = Task { @MainActor in
            do {
                if chromeDirect {
                    let found = try await SurfChromeSession.shared.acquire(url, paper: item.paper, allowSignIn: allowSignIn)
                    try Task.checkCancellation()
                    guard chromeRun == run else { return }
                    try await tray.receiveBrowserPDF(found, for: item.id)
                    guard chromeRun == run else { return }
                    chromeTask = nil
                    chromeRun = nil
                    chromeRequest = nil
                    chromeDirect = false
                    return
                }
                let session = try await SurfChromeSession.shared.webSession(url, allowSignIn: allowSignIn)
                try Task.checkCancellation()
                guard chromeRun == run else { return }
                guard let source = ReferencePublisherSource(surfURL: session.page) else {
                    throw ReferenceFailure("The library page couldn’t be opened in remile.")
                }
                let store = WKWebsiteDataStore.nonPersistent()
                var accepted = 0
                for item in session.cookies {
                    guard let cookie = item.httpCookie() else { continue }
                    await store.httpCookieStore.setCookie(cookie)
                    accepted += 1
                }
                guard accepted > 0 else { throw ReferenceFailure("The library session couldn’t be transferred.") }
                guard chromeRun == run else { return }
                webStore = store
                chromeTask = nil
                chromeRun = nil
                chromeRequest = nil
                browserQueue = [BrowserRequest(item: item, source: source)]
            } catch is SurfChromeSession.SignInRequired {
                guard chromeRun == run else { return }
                chromeTask = nil
                chromeRun = nil
                chromeError = "Sign in to your library to continue."
            } catch is CancellationError {
                if chromeRun == run { chromeTask = nil; chromeRun = nil }
            } catch {
                guard chromeRun == run else { return }
                chromeTask = nil
                chromeRun = nil
                chromeError = error.localizedDescription
            }
        }
    }

    private func beginAaltoBatch(_ items: [SurfDownloadTray.Item]) {
        guard let first = items.first, chromeTask == nil else { return }
        chromeError = nil
        chromeBatch = items.map(\.id)
        chromeBatchProcessed = []
        chromeRequest = first
        chromeReady = SurfChromeSetup.chromeExecutable() != nil
        if chromeReady && chromeAcknowledged { startChrome(allowSignIn: false) }
    }

    private func startAaltoBatch(allowSignIn: Bool) {
        guard chromeTask == nil else { return }
        let candidates = tray.prepareAaltoBatch(Set(chromeBatch).subtracting(chromeBatchProcessed))
        guard !candidates.isEmpty else { cancelChrome(); return }
        let pending = Set(candidates.map(\.id))
        chromeBatch.removeAll { !chromeBatchProcessed.contains($0) && !pending.contains($0) }
        chromeBatchFinished = chromeBatchProcessed.count
        chromeBatchTotal = chromeBatch.count
        chromeError = nil
        let run = UUID()
        chromeRun = run
        let requests = candidates.map { (id: $0.id, paper: $0.paper) }
        chromeTask = Task { @MainActor in
            do {
                try await SurfChromeSession.shared.acquireBatch(requests, allowSignIn: allowSignIn) { id, result in
                    await receiveAaltoBatchResult(id, result: result, run: run)
                }
                try Task.checkCancellation()
                guard chromeRun == run else { return }
                cancelChrome()
            } catch is SurfChromeSession.SignInRequired {
                guard chromeRun == run else { return }
                chromeTask = nil
                chromeRun = nil
                chromeError = "Sign in to your library to continue."
            } catch is CancellationError {
                if chromeRun == run { chromeTask = nil; chromeRun = nil }
            } catch {
                guard chromeRun == run else { return }
                chromeTask = nil
                chromeRun = nil
                chromeError = error.localizedDescription
            }
        }
    }

    @MainActor private func receiveAaltoBatchResult(_ id: UUID, result: Result<ReferencePDFResolver.Found, Error>, run: UUID) async {
        guard chromeRun == run, !Task.isCancelled else { return }
        switch result {
        case .success(let found):
            do {
                try await tray.receiveBrowserPDF(found, for: id)
                guard chromeRun == run, !Task.isCancelled else { return }
            } catch is CancellationError {
                return
            } catch {
                tray.recordAaltoFailure(id, error: error)
            }
        case .failure(let error):
            tray.recordAaltoFailure(id, error: error)
        }
        if chromeRun == run, chromeBatchProcessed.insert(id).inserted { chromeBatchFinished += 1 }
    }

    private func chromeAction(_ item: SurfDownloadTray.Item) -> some View {
        Button("Get PDF via Aalto…") { beginChrome(item, direct: false) }
            .buttonStyle(RemileActionStyle())
            .disabled(offline || opening || tray.preparingCollection)
    }

    private func beginChrome(_ item: SurfDownloadTray.Item, direct: Bool) {
        chromeError = nil
        chromeDirect = direct
        chromeRequest = item
        chromeReady = SurfChromeSetup.chromeExecutable() != nil
        if chromeReady && chromeAcknowledged { startChrome(allowSignIn: false) }
    }

    private func browserRequest(for item: SurfDownloadTray.Item) -> BrowserRequest? {
        guard let route = browserRoute(for: item), let source = ReferencePublisherSource(surfURL: route.url) else { return nil }
        return BrowserRequest(item: item, source: source)
    }

    private func browse(_ requests: [BrowserRequest]) {
        guard !offline, browserQueue.isEmpty, !requests.isEmpty else { return }
        if webStore == nil { webStore = .nonPersistent() }
        browserQueue = requests
    }

    private func open(_ links: [(id: UUID, url: URL)]) {
        guard !offline, !opening, !tray.preparingCollection else { return }
        opening = true
        Task { @MainActor in
            defer { opening = false }
            await tray.openBrowserLinks(links) { url in
                await withCheckedContinuation { continuation in
                    openURL(url) { continuation.resume(returning: $0) }
                }
            }
        }
    }

    @ViewBuilder private func group(_ section: SurfTrayGroup, items: [SurfDownloadTray.Item], compact: Bool) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items.map { SurfTraySectionRow(group: section, item: $0) }) { entry in
                    row(entry.item, compact: compact)
                    WorkspaceRule()
                }
            } header: {
                HStack(spacing: 4) {
                    Text(section.rawValue).lineLimit(1).truncationMode(.tail)
                    Text("(\(items.count))").monospacedDigit().fixedSize()
                    Spacer(minLength: 0)
                }
                .font(RemileType.caption.weight(.semibold))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(section.rawValue), \(items.count) \(items.count == 1 ? "paper" : "papers")")
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(theme.secondaryInk).padding(.horizontal, 14).padding(.vertical, 7)
                .background(theme.toolbar)
                WorkspaceRule()
            }
            .id(section)
        }
    }

    private func row(_ item: SurfDownloadTray.Item, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: RemileControl.spacing) {
            HStack(spacing: RemileControl.spacing) {
                rowSelection(item).frame(maxWidth: .infinity, alignment: .leading)
                if !compact {
                    rowActions(item, alignment: .trailing).fixedSize(horizontal: true, vertical: false)
                }
                Button { remove(item.id) } label: { SymbolIcon(systemName: "xmark") }
                    .buttonStyle(RemileToolStyle()).disabled(tray.saving)
                    .accessibilityLabel("Remove \(item.paper.displayTitle) from tray")
                    .remileHelp("Remove from tray")
            }
            if compact {
                rowActions(item, alignment: .leading).padding(.leading, RemileControl.iconSlot + RemileControl.spacing)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background {
            (selection.contains(item.id) ? theme.accent.opacity(0.10) : Color.clear)
                .allowsHitTesting(false)
        }
        .background {
            Button { toggle(item.id) } label: { Color.clear.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .disabled(tray.saving)
                .accessibilityHidden(true)
                .focusable(false)
        }
        .contextMenu {
            if let route = browserRoute(for: item) {
                if let request = browserRequest(for: item) {
                    Button("Open in remile") { browse([request]) }
                        .disabled(offline || opening || tray.preparingCollection)
                }
                Button("Open in default browser") { open([(id: item.id, url: route.url)]) }
                    .disabled(offline || opening || tray.preparingCollection)
            }
            if case .browser(let browser) = item.status,
               browserRoute(for: item)?.url != browser.actionURL {
                browserMenuLink(browser.actionTitle, url: browser.actionURL)
            }
            if case .browser(let browser) = item.status, browser.directPDF != nil {
                browserMenuLink("Open article", url: browser.article)
            }
            if item.status == .library || item.status == .retry {
                let route = library.articleRoute(for: item.paper, customResolver: resolver)
                if let route { browserMenuLink(route.title, url: route.url) }
                if library != .none, let source = SurfLibrary.none.articleRoute(for: item.paper, customResolver: ""),
                   route?.url != source.url {
                    browserMenuLink(source.title, url: source.url)
                }
            }
            if item.acceptsPDF || tray.isCheckingPublicPDF(item.id) {
                Button("Import PDF…") { importPDF(item) }.disabled(tray.importing || tray.saving)
            }
            if item.status == .retry {
                Button("Retry PDF check") { tray.retry([item.id]) }.disabled(offline)
            }
            Button("Remove from tray") { remove(item.id) }.disabled(tray.saving)
        }
    }

    private func remove(_ id: UUID) {
        tray.remove(id)
        selection.remove(id)
    }

    private func toggle(_ id: UUID) {
        if selection.contains(id) { selection.remove(id) }
        else { selection.insert(id) }
    }

    private func rowSelection(_ item: SurfDownloadTray.Item) -> some View {
        Button { toggle(item.id) } label: {
            HStack(alignment: .firstTextBaseline, spacing: RemileControl.spacing) {
                SymbolIcon(systemName: selection.contains(item.id) ? "checkmark.square" : "square")
                    .alignmentGuide(.firstTextBaseline) { dimensions in
                        dimensions[VerticalAlignment.center] + NSFont.preferredFont(forTextStyle: .body, options: [:]).capHeight / 2
                    }
                rowTitle(item)
            }
            .frame(maxWidth: .infinity, minHeight: RemileControl.toolHit, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback()).disabled(tray.saving)
        .accessibilityAddTraits(selection.contains(item.id) ? .isSelected : [])
    }

    private func rowTitle(_ item: SurfDownloadTray.Item) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.paper.displayTitle).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            let detail = item.issue ?? rowDetail(item)
            if !detail.isEmpty {
                Group {
                    if item.status == .checking {
                        RemileProgress(detail).controlSize(.small)
                    } else if item.isReady {
                        HStack(spacing: RemileControl.spacing) {
                            SymbolIcon(systemName: "checkmark", slot: RemileSymbol.size, pointSize: RemileSymbol.detailSize)
                                .foregroundStyle(theme.accent).accessibilityHidden(true)
                            Text(detail).accessibilityLabel("Ready to download. \(detail)")
                        }
                    } else {
                        Text(detail)
                    }
                }
                .font(RemileType.caption)
                .foregroundStyle(item.issue == nil || item.issue == SurfDownloadTray.aaltoCheckingMessage
                                 ? theme.secondaryInk : RemileStyle.warning)
                .frame(minHeight: RemileControl.iconSlot, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func rowDetail(_ item: SurfDownloadTray.Item) -> String {
        guard tray.openedInBrowser.contains(item.id), item.acceptsPDF else { return description(item.status) }
        return tray.isCollecting(item.id) ? "Save the PDF in your browser. Surf will import it."
            : "Save the PDF in your browser, then import it here."
    }

    private func browserHandoff(_ item: SurfDownloadTray.Item, title: String, url: URL, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: RemileControl.spacing) {
            Button(title) { open([(id: item.id, url: url)]) }
                .buttonStyle(RemileActionStyle())
                .disabled(offline || opening || tray.preparingCollection)
                .remileHelp("Open in your default browser")
            if tray.openedInBrowser.contains(item.id) {
                Button("Import PDF…") { importPDF(item) }
                    .buttonStyle(RemileActionStyle()).disabled(tray.importing || tray.saving)
            }
        }
    }

    @ViewBuilder private func rowActions(_ item: SurfDownloadTray.Item, alignment: HorizontalAlignment) -> some View {
        if item.acceptsPDF, tray.openedInBrowser.contains(item.id), library == .aalto,
           let route = library.articleRoute(for: item.paper, customResolver: resolver) {
            browserHandoff(item, title: route.title, url: route.url, alignment: alignment)
        } else {
            standardActions(item, alignment: alignment)
        }
    }

    @ViewBuilder private func standardActions(_ item: SurfDownloadTray.Item, alignment: HorizontalAlignment) -> some View {
        switch item.status {
        case .browser, .library:
            if library == .aalto, SurfChromeSession.aaltoURL(for: item.paper) != nil {
                chromeAction(item)
            } else if let route = browserRoute(for: item) {
                browserHandoff(item, title: route.title, url: route.url, alignment: alignment)
            } else {
                Button("Import PDF…") { importPDF(item) }
                    .buttonStyle(RemileActionStyle()).disabled(tray.importing || tray.saving)
            }
        case .retry:
            if library == .aalto, SurfChromeSession.aaltoURL(for: item.paper) != nil {
                chromeAction(item)
            } else if library != .none, let url = library.accessURL(for: item.paper, customResolver: resolver) {
                VStack(alignment: alignment, spacing: RemileControl.spacing) {
                    browserHandoff(item, title: "Open in library", url: url, alignment: alignment)
                    Button("Try again") { tray.retry([item.id]) }
                        .buttonStyle(RemileActionStyle()).disabled(offline)
                }
            } else {
                Button("Try again") { tray.retry([item.id]) }
                    .buttonStyle(RemileActionStyle()).disabled(offline)
            }
        case .ready(_, _, let isPreprint):
            if isPreprint, let url = library.publishedVersionURL(for: item.paper, customResolver: resolver) {
                SurfBrowserLink("Check published version", url: url, emphasis: .quiet, offline: offline)
            }
        case .checking:
            if tray.isCheckingPublicPDF(item.id) {
                VStack(alignment: alignment, spacing: RemileControl.spacing) {
                    if library == .aalto, SurfChromeSession.aaltoURL(for: item.paper) != nil {
                        chromeAction(item)
                    } else if let route = library.articleRoute(for: item.paper, customResolver: resolver) {
                        Button(route.title) {
                            tray.useLibraryWhileChecking(item.id)
                            open([(id: item.id, url: route.url)])
                        }
                        .buttonStyle(RemileActionStyle())
                        .disabled(offline || opening || tray.preparingCollection)
                    }
                    Button("Import PDF…") { importPDF(item) }
                        .buttonStyle(RemileActionStyle()).disabled(tray.importing || tray.saving)
                }
            }
        default:
            EmptyView()
        }
    }

    private func browserMenuLink(_ title: String, url: URL) -> some View {
        Button(title) {
            guard !offline, ReferencePaperLookup.publicURL(url) else { return }
            NSWorkspace.shared.open(url)
        }.disabled(offline)
    }

    private var footer: some View {
        RemileActionBar {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: RemileControl.rowSpacing) {
                    selectionSummary
                    destination
                }
                VStack(alignment: .leading, spacing: RemileControl.spacing) {
                    selectionSummary
                    destination
                }
            }
        } actions: {
            if retryCount > 1 {
                Button("Retry selected") { tray.retry(selected) }
                    .buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(offline || tray.saving)
            }
            Button {
                if let location = folder ?? chooseFolder() { tray.download(selected, to: location) }
            } label: { Text(downloadTitle) }
            .buttonStyle(RemileActionStyle(emphasis: ready > 0 || tray.saving ? .primary : .standard, disabledOpacity: 0.7))
            .disabled(ready == 0 || tray.saving)
        }
    }

    private var selectionSummary: some View {
        Text(selected.isEmpty ? "Select papers to download." : "\(selected.count) selected · \(ready) ready")
            .font(RemileType.caption).foregroundStyle(theme.secondaryInk).monospacedDigit()
    }

    private var destination: some View {
        SurfFolderButton(folder: folder, chooseFolder: chooseFolder).disabled(tray.saving)
    }

    private var downloadTitle: String {
        if tray.saving { return "Saving PDFs…" }
        if ready == 0 { return "Download PDFs" }
        if ready == 1, tray.items.contains(where: { selection.contains($0.id) && $0.isPreprint }) {
            return "Save preprint"
        }
        return ready == 1 ? "Download 1 PDF" : "Download \(ready) PDFs"
    }

    private func description(_ status: SurfDownloadTray.Status) -> String {
        switch status {
        case .queued: offline ? "Check when online." : "Waiting to check public sources."
        case .checking: "Checking for a PDF."
        case .ready(_, let version, _):
            if let separator = version.range(of: " · ") { String(version[..<separator.lowerBound]) }
            else if version.contains("."), !version.contains(" ") { "Verified PDF" }
            else { version }
        case .browser, .library: ""
        case .retry: "PDF check interrupted."
        }
    }
}
