import AppKit
import Darwin
import SwiftUI

struct HomeDashboard: View {
    @Environment(\.workspaceVisualTheme) private var theme
    @ObservedObject var model: HomeModel
    @ObservedObject private var overleaf: OverleafLibrary
    let open: (URL) -> Void
    let copyLocalID: (URL, LocalDocumentIDs.Kind) -> Void
    let clearHistory: () -> Void
    let startTour: () -> Void
    @State private var recentQuery = ""
    @State private var filtersRecent = false
    @FocusState private var recentFilterFocused: Bool
    @State private var recentToOpen: URL?
    @State private var recentIssue: RecentOpenIssue?
    @State private var recentToLocate: URL?
    @AppStorage("editor.sidebarArtwork") private var showArtwork = true
    @AppStorage(WelcomeTour.completedPreference) private var tourCompleted = false
    private static let sectionHeaderHeight: CGFloat = 38
    private func sectionHeading(_ title: String) -> some View {
        Text(title)
            .font(theme == .retro ? .system(size: 13, weight: .semibold, design: .monospaced) : theme.panelHeadingFont)
            .textCase(theme == .retro ? .uppercase : nil)
            .tracking(theme == .retro ? 1 : 0)
            .accessibilityAddTraits(.isHeader)
    }

    init(model: HomeModel, open: @escaping (URL) -> Void, copyLocalID: @escaping (URL, LocalDocumentIDs.Kind) -> Void,
         clearHistory: @escaping () -> Void, startTour: @escaping () -> Void) {
        self.model = model
        _overleaf = ObservedObject(wrappedValue: model.overleaf)
        self.open = open
        self.copyLocalID = copyLocalID
        self.clearHistory = clearHistory
        self.startTour = startTour
    }

    var body: some View {
        let recentDocuments = model.recent.filter { overleaf.showsInRecent($0) }
        GeometryReader { geometry in
            let wide = geometry.size.width >= 730
            let shallow = wide && geometry.size.height < 670
            let gutter: CGFloat = wide ? 36 : 20
            let contentWidth = max(0, min(1120, geometry.size.width - 2 * gutter))
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        HomePanorama(showsArtwork: showArtwork, width: contentWidth, shallow: shallow) {
                            homeActions(compact: !wide, recent: recentDocuments.first)
                        }.id("home-top")
                        if model.processing {
                            RemileProgress(model.message ?? "Working…", tint: theme == .pop ? RemilePop.onCobalt : theme.accent)
                                .controlSize(.small)
                                .foregroundStyle(theme == .pop ? RemilePop.onCobalt : theme.ink)
                        }
                        if wide {
                            HStack(alignment: .top, spacing: 20) {
                                recent(recentDocuments, compact: shallow && contentWidth >= 810)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                VStack(alignment: .leading, spacing: 16) {
                                    actions(columns: false)
                                    tourButton(scroll)
                                }.frame(width: 210)
                            }.fixedSize(horizontal: false, vertical: true)
                        } else if recentDocuments.isEmpty {
                            actions(columns: geometry.size.width >= 460)
                            recent(recentDocuments)
                        } else {
                            recent(recentDocuments)
                            actions(columns: geometry.size.width >= 460)
                        }
                        if !wide { tourButton(scroll) }
                    }
                    .frame(width: contentWidth, alignment: .leading)
                    .padding(.horizontal, gutter)
                    .padding(.vertical, wide ? 22 : 16)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .scrollBounceBehavior(.basedOnSize).smoothScrolling()
                .onReceive(NotificationCenter.default.publisher(for: .remileReplayTour)) { _ in
                    scroll.scrollTo("home-top", anchor: .top)
                }
            }
        }
        .background(theme == .pop ? RemilePop.homeCanvas : theme.canvas)
        .foregroundStyle(theme.ink)
        .task(id: recentToOpen) {
            guard let url = recentToOpen else { return }
            let issue = await Task.detached(priority: .userInitiated) { RecentOpenIssue.check(url) }.value
            guard !Task.isCancelled else { return }
            recentToOpen = nil
            if let issue { recentIssue = issue }
            else { open(url) }
        }
        .remileSheet(isPresented: Binding(
            get: { recentIssue != nil }, set: { if !$0 { recentIssue = nil } }
        ), onDismiss: locateRecentDocument) {
            if let issue = recentIssue {
                switch issue {
                case .missing(let url):
                    RemileNotice(title: issue.title, message: issue.message) {
                        recentIssue = nil
                        model.removeRecent(url)
                    }
                case .accessDenied(let url):
                    RemilePrompt(title: issue.title, actionTitle: "Choose File…",
                                 cancel: { recentIssue = nil }, confirm: {
                        recentToLocate = url
                        recentIssue = nil
                    }) {
                        Text(issue.message).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func locateRecentDocument() {
        guard let url = recentToLocate else { return }
        recentToLocate = nil
        if let file = model.chooseDocument(near: url) { open(file) }
    }

    @ViewBuilder private func tourButton(_ scroll: ScrollViewProxy) -> some View {
        if !tourCompleted {
            Button("Take the tour") {
                scroll.scrollTo("home-top", anchor: .top)
                startTour()
            }
            .buttonStyle(RemileActionStyle(emphasis: theme == .pop ? .standard : .quiet))
        }
    }

    private func homeActions(compact: Bool, recent: URL?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let recent {
                continueButton(recent)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: compact ? 8 : 14) {
                    openButton(primary: recent == nil)
                    searchLibraryButton
                }
                VStack(alignment: .leading, spacing: 6) {
                    openButton(primary: recent == nil)
                    searchLibraryButton
                }
            }
        }
    }

    private func continueButton(_ recent: URL) -> some View {
        let connection = overleaf.connection(for: recent)
        let name = connection?.name ?? recent.lastPathComponent
        let kind = HomeDocumentKind(url: recent, overleaf: connection != nil)
        let currentProject = model.texProject.flatMap { $0.root.standardizedFileURL == recent.standardizedFileURL ? $0 : nil }
        return Button {
            if currentProject != nil { model.resumeEditor() }
            else { openRecent(recent) }
        } label: {
            ViewThatFits(in: .horizontal) {
                continueLabel(name: name, kind: kind).fixedSize(horizontal: true, vertical: false)
                continueLabel(name: name, kind: kind)
            }
        }
        .buttonStyle(RemileActionStyle(emphasis: .primary))
        .accessibilityLabel("Continue " + name).accessibilityValue(kind.rawValue)
        .remileHelp(currentProject?.selected ?? name)
    }

    private func continueLabel(name: String, kind: HomeDocumentKind) -> some View {
        HStack(spacing: RemileControl.spacing) {
            HomeDocumentIcon(kind: kind)
            Text("Continue").fixedSize()
            Text(name).font(theme.controlFont.weight(.semibold))
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 170, alignment: .leading)
        }
    }

    private var searchLibraryButton: some View {
        Button { model.showWorkspace(.search) } label: {
            entryActionLabel("Search library", symbol: "magnifyingglass")
        }.buttonStyle(RemileActionStyle(emphasis: .quiet))
    }

    private func openButton(primary: Bool) -> some View {
        Button {
            if let url = model.chooseDocument() { open(url) }
        } label: {
            entryActionLabel("Open document…", symbol: "folder")
        }
        .buttonStyle(RemileActionStyle(emphasis: primary ? .primary : .standard))
        .accessibilityLabel("Open a document")
        .remileHelp("Open a document or drop one here")
        .modifier(ToolFileDrop(model: model, target: .open))
        .tourTarget("open")
    }

    private func entryActionLabel(_ title: String, symbol: String) -> some View {
        SymbolLabel(title, systemImage: symbol)
            .labelStyle(SymbolLabelStyle()).fixedSize()
            .frame(minWidth: RemileControl.iconSlot + RemileControl.spacing + RemileControl.labelWidth(title))
    }

    private func recent(_ documents: [URL], compact: Bool = false) -> some View {
        let query = recentQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let urls = documents.filter {
            query.isEmpty || $0.path.localizedStandardContains(query)
                || overleaf.connection(for: $0)?.name.localizedStandardContains(query) == true
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                sectionHeading("Recent documents")
                Spacer(minLength: 8)
                if !documents.isEmpty {
                    Button {
                        filtersRecent.toggle()
                        if !filtersRecent { recentQuery = "" }
                    } label: { SymbolIcon(systemName: "magnifyingglass") }
                    .buttonStyle(RemileToolStyle()).accessibilityLabel("Filter recent documents")
                    .accessibilityAddTraits(filtersRecent ? .isSelected : [])
                    .remileHelp("Filter recent documents")
                }
                RemileCommandMenu(title: "Recent documents options", iconOnly: true, commands: [
                    .init(title: "Clear recent items", enabled: !model.recent.isEmpty) { model.clearRecent() },
                    .init(title: "Delete local editing history…", startsGroup: true, role: .destructive, action: clearHistory)
                ]) { SymbolIcon(systemName: "ellipsis") }
            }
            .padding(.horizontal, RemileControl.rowSpacing)
            .frame(height: Self.sectionHeaderHeight)
            WorkspaceRule(subdued: true)
                .frame(height: WorkspaceRule.emphasizedExtent)
            if filtersRecent {
                WorkspaceQueryField(hasQuery: !recentQuery.isEmpty, isFocused: recentFilterFocused, clear: {
                    recentQuery = ""
                    recentFilterFocused = true
                }) {
                    TextField("Filter recent documents", text: $recentQuery)
                        .focused($recentFilterFocused)
                        .onSubmit { if let first = urls.first, !query.isEmpty { openRecent(first) } }
                        .onExitCommand { recentQuery = ""; filtersRecent = false }
                }.onAppear { recentFilterFocused = true }
                    .padding(.horizontal, RemileControl.rowSpacing)
                    .padding(.vertical, RemileControl.spacing)
            }
            if urls.isEmpty {
                Text(query.isEmpty ? "Documents you open will appear here." : "No matching documents.")
                    .foregroundStyle(RemileStyle.secondaryInk).padding(14).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(urls, id: \.self) { url in
                        if url != urls.first {
                            WorkspaceRule(subdued: true)
                                .padding(.leading, RecentReadingRow.textInset)
                                .padding(.trailing, RemileControl.rowSpacing)
                        }
                        recentButton(url, compact: compact)
                    }
                }
            }
        }
        .padding(.bottom, 4)
        .modifier(HomePanel())
    }

    private func recentButton(_ url: URL, compact: Bool) -> some View {
        let project = overleaf.connection(for: url)
        return Button { openRecent(url) } label: {
            RecentReadingRow(url: url, openedAt: model.lastOpened(url), displayName: project?.name,
                             overleaf: project != nil, source: project?.account, compact: compact)
                .onDrag { NSItemProvider(object: url as NSURL) }
        }
        .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
        .contextMenu { recentActions(url) }
    }

    @ViewBuilder private func recentActions(_ url: URL) -> some View {
        if let project = overleaf.connection(for: url) { OverleafProjectIDButton(project: project) }
        else if let kind = LocalDocumentIDs.Kind.forRecent(url) {
            Button(kind.copyTitle) { copyLocalID(url, kind) }
        }
        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        Button("Remove from Recent") { model.removeRecent(url) }
    }

    private func openRecent(_ url: URL) {
        if overleaf.connection(for: url) != nil { open(url) }
        else if !overleaf.isManagedProjectRoot(url) { recentToOpen = url }
    }

    private func actions(columns: Bool) -> some View {
        let layout = columns
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 0))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
        return layout {
            toolGroup("New document", popColor: RemilePalette.popCyan) {
                row("Writer document", action: model.newWriter) { HomeDocumentIcon(kind: .word) }
                row("Markdown note", action: model.newMarkdown) { HomeDocumentIcon(kind: .markdown) }
                row("LaTeX project", action: model.newTeX) { HomeDocumentIcon(kind: .latexProject) }
                    .modifier(ToolFileDrop(model: model, target: .latex))
                    .remileHelp("Create a LaTeX project or drop a project here")
            }
            WorkspaceRule(vertical: columns, emphasized: theme == .pop)
            toolGroup("PDF tools", popColor: RemilePalette.popRose) {
                row("Convert to PDF", action: { model.presentConversion() }) { SymbolIcon(systemName: "doc.badge.arrow.up", artwork: .pdfConvert) }
                    .modifier(ToolFileDrop(model: model, target: .convert))
                row("Compress PDF", action: { model.presentCompression() }) { SymbolIcon(systemName: "arrow.down.right.and.arrow.up.left", artwork: .pdfCompress) }
                    .modifier(ToolFileDrop(model: model, target: .compress))
                row("Combine files", action: { model.create(.combine, open: open) }) { SymbolIcon(systemName: "square.stack", artwork: .filesCombine) }
                    .modifier(ToolFileDrop(model: model, target: .combine))
            }.disabled(model.processing)
        }.fixedSize(horizontal: false, vertical: true)
            .modifier(HomePanel())
    }

    private func toolGroup<Content: View>(_ title: String, popColor: RemilePalette.Pair,
                                          @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeading(title)
                .foregroundStyle(theme == .pop ? theme.primaryInk : theme.ink)
                .padding(.horizontal, RemileControl.rowSpacing)
                .frame(maxWidth: .infinity, minHeight: Self.sectionHeaderHeight, alignment: .leading)
                .background(theme == .pop ? RemileStyle.adaptive(popColor) : theme.canvas)
            WorkspaceRule(subdued: true)
                .frame(height: WorkspaceRule.emphasizedExtent)
            VStack(spacing: 0, content: content).padding(.vertical, 4)
        }
    }

    private func row<Icon: View>(_ title: String, action: @escaping () -> Void, @ViewBuilder icon: () -> Icon) -> some View {
        Button(action: action) {
            Label { Text(title) } icon: { icon().scaleEffect(RemileSymbol.homeScale) }
                .labelStyle(RemileNavigationLabelStyle())
                .font(theme.controlFont)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                .padding(.horizontal, RemileControl.rowSpacing)
                .contentShape(Rectangle())
        }
        .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
    }
}

private struct HomePanel: ViewModifier {
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let outline = RoundedRectangle(cornerRadius: theme.cardRadius)
        content.background(theme == .retro ? theme.canvas : theme.surface).clipShape(outline)
            .overlay(alignment: .top) {
                if theme == .retro {
                    theme.ink.opacity(contrast == .increased ? 1 : 0.72)
                        .frame(height: 1.5).allowsHitTesting(false)
                }
            }
            .popFrame(theme == .pop, radius: theme.cardRadius, depth: 4)
    }
}

enum RecentOpenIssue: Equatable {
    case missing(URL)
    case accessDenied(URL)

    var title: String {
        switch self {
        case .missing: "File no longer available"
        case .accessDenied: "Access needed"
        }
    }

    var message: String {
        switch self {
        case .missing(let url):
            "“\(url.lastPathComponent)” could not be found. Select OK to remove it from Recent."
        case .accessDenied(let url):
            "macOS denied access to “\(url.lastPathComponent)”. Choose the file again to try opening it."
        }
    }

    static func check(_ url: URL) -> Self? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let iCloud = home.appendingPathComponent("Library/Mobile Documents").path + "/"
        guard url.isFileURL, !url.path.hasPrefix(iCloud), !StoragePaths.isCloudFile(url) else { return nil }
        let failure = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return EINVAL }
            let descriptor = Darwin.open(path, O_RDONLY | O_NONBLOCK)
            guard descriptor >= 0 else { return errno }
            Darwin.close(descriptor)
            return 0
        }
        if failure == EACCES || failure == EPERM { return .accessDenied(url) }
        guard failure == ENOENT || failure == ENOTDIR else { return nil }
        let components = url.standardizedFileURL.pathComponents
        if components.count >= 3, components[1] == "Volumes" {
            let volume = "/Volumes/" + components[2]
            let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
            guard mounted.contains(where: { $0.standardizedFileURL.path == volume }) else { return nil }
        }
        return .missing(url)
    }
}
