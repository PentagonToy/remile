import AppKit
import Darwin
import SwiftUI

struct HomeDashboard: View {
    @ObservedObject var model: HomeModel
    let tour: WelcomeTourProgress
    let open: (URL) -> Void
    let copyLocalID: (URL, LocalDocumentIDs.Kind) -> Void
    let clearHistory: () -> Void
    @State private var recentQuery = ""
    @State private var recentToOpen: URL?
    @State private var recentIssue: RecentOpenIssue?
    @AppStorage(AnimationPolicy.preference) private var animations = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 730
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        header
                        if model.processing { ProgressView(model.message ?? "Working…").controlSize(.small) }
                        if wide {
                            HStack(alignment: .top, spacing: 26) {
                                recent.frame(maxWidth: .infinity, alignment: .leading)
                                VStack(alignment: .leading, spacing: 22) {
                                    actions(compact: false)
                                    RemileBrandCard(layout: .lighthouse)
                                }.frame(width: 232)
                            }
                        } else {
                            actions(compact: true)
                            recent
                        }
                    }
                    .frame(maxWidth: 1050, alignment: .leading)
                    .padding(wide ? 30 : 20)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .scrollBounceBehavior(.basedOnSize).smoothScrolling()
                .onReceive(tour.$step) { step in
                    guard WelcomeTour.steps.indices.contains(step) else { return }
                    withAnimation(reduceMotion || !animations ? nil : RemileMotion.panel) {
                        scroll.scrollTo(WelcomeTour.steps[step].target, anchor: .center)
                    }
                }
            }
        }
        .background(RemileStyle.background)
        .task(id: recentToOpen) {
            guard let url = recentToOpen else { return }
            let issue = await Task.detached(priority: .userInitiated) { RecentOpenIssue.check(url) }.value
            guard !Task.isCancelled else { return }
            recentToOpen = nil
            if let issue { recentIssue = issue }
            else { open(url) }
        }
        .alert(recentIssue?.title ?? "", isPresented: Binding(
            get: { recentIssue != nil }, set: { if !$0 { recentIssue = nil } }
        ), presenting: recentIssue) { issue in
            switch issue {
            case .missing(let url):
                Button("OK") { model.removeRecent(url) }
            case .accessDenied(let url):
                Button("Choose File…") {
                    if let file = model.chooseDocument(near: url) { open(file) }
                }
                Button("Cancel", role: .cancel) {}
            }
        } message: { issue in
            Text(issue.message)
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Group {
                if let image = RemileArtwork.image("wordmark", dark: scheme == .dark) {
                    Image(nsImage: image).resizable().scaledToFit().frame(width: 112).accessibilityLabel("remile.")
                } else {
                    Text("remile.").font(.system(size: 31, weight: .semibold, design: .serif))
                }
            }.accessibilityAddTraits(.isHeader)
            Spacer()
            Button {
                if let url = model.chooseDocument() { open(url) }
            } label: {
                SymbolLabel("Open…", systemImage: "folder").padding(.horizontal, 4)
            }
            .buttonStyle(RemileActionStyle(emphasis: .primary))
            .accessibilityLabel("Open a document")
            .remileHelp("Open a document or drop one here")
            .modifier(ToolFileDrop(model: model, target: .open))
            .tourTarget("open")
        }
    }

    private var recent: some View {
        let query = recentQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let urls = model.recent.filter {
            query.isEmpty || $0.path.localizedStandardContains(query)
                || model.overleaf.connection(for: $0)?.name.localizedStandardContains(query) == true
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Continue working").font(RemileType.heading).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Menu {
                    Button("Clear recent items") { model.clearRecent() }.disabled(model.recent.isEmpty)
                    Divider()
                    Button("Delete local editing history…", role: .destructive, action: clearHistory)
                } label: { SymbolIcon(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .tint(RemileStyle.ink).accessibilityLabel("Recent documents options")
            }
            .padding(.horizontal, 13).frame(height: 44)
            if !model.recent.isEmpty {
                HStack(spacing: 6) {
                    SymbolIcon(systemName: "magnifyingglass").foregroundStyle(RemileStyle.secondaryInk).accessibilityHidden(true)
                    TextField("Filter recent documents", text: $recentQuery).textFieldStyle(.plain)
                        .onSubmit { if let first = urls.first, !query.isEmpty { openRecent(first) } }
                        .onExitCommand { recentQuery = "" }
                    if !recentQuery.isEmpty {
                        Button { recentQuery = "" } label: { SymbolIcon(systemName: "xmark.circle.fill") }
                            .buttonStyle(RemileToolStyle()).accessibilityLabel("Clear recent documents filter")
                    }
                }
                .padding(.horizontal, 12).frame(height: 34)
                .background(RemileStyle.background, in: RoundedRectangle(cornerRadius: RemileRadius.control))
                .padding(.horizontal, 12).padding(.bottom, 8)
            }
            if urls.isEmpty {
                Text(query.isEmpty ? "Documents you open will appear here." : "No matching documents.")
                    .foregroundStyle(RemileStyle.secondaryInk).padding(14).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(urls, id: \.self) { url in
                        Divider().padding(.horizontal, 12)
                        recentButton(url)
                    }
                }
            }
        }
        .padding(.bottom, 4)
        .background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: RemileRadius.card))
    }

    private func recentButton(_ url: URL) -> some View {
        let project = model.overleaf.connection(for: url)
        return Button { openRecent(url) } label: {
            RecentReadingRow(url: url, openedAt: model.lastOpened(url), displayName: project?.name,
                             overleaf: project != nil, source: project?.account)
                .onDrag { NSItemProvider(object: url as NSURL) }
        }
        .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
        .contextMenu {
            if let project { OverleafProjectIDButton(project: project) }
            else if let kind = LocalDocumentIDs.Kind.forRecent(url) {
                Button(kind == .latex ? "Copy project ID" : "Copy document ID") { copyLocalID(url, kind) }
            }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Remove from Recent") { model.removeRecent(url) }
        }
    }

    private func openRecent(_ url: URL) {
        if model.overleaf.connection(for: url) != nil { open(url) }
        else { recentToOpen = url }
    }

    private func actions(compact: Bool) -> some View {
        let layout = compact
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
        return layout {
            VStack(alignment: .leading, spacing: 5) {
                Text("Create").font(RemileType.heading).accessibilityAddTraits(.isHeader).padding(.bottom, 4)
                row("Writer document", symbol: "text.alignleft", action: model.newWriter).tourTarget("writer")
                row("Markdown note", symbol: "square.and.pencil", action: model.newMarkdown).tourTarget("markdown")
                row("LaTeX project", symbol: "doc.text", action: model.newTeX)
                    .modifier(ToolFileDrop(model: model, target: .latex))
                    .remileHelp("Create a LaTeX project or drop a project here").tourTarget("latex")
            }.tourTarget("editors")
            VStack(alignment: .leading, spacing: 5) {
                Text("Document tools").font(RemileType.heading).accessibilityAddTraits(.isHeader).padding(.bottom, 4)
                row("Convert to PDF", symbol: "doc.badge.arrow.up") { model.presentConversion() }
                    .modifier(ToolFileDrop(model: model, target: .convert))
                row("Compress PDF", symbol: "arrow.down.right.and.arrow.up.left") { model.presentCompression() }
                    .modifier(ToolFileDrop(model: model, target: .compress))
                row("Combine files", symbol: "square.stack") { model.create(.combine, open: open) }
                    .modifier(ToolFileDrop(model: model, target: .combine))
            }.disabled(model.processing).tourTarget("tools")
        }
    }

    private func row(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SymbolLabel(title, systemImage: symbol).labelStyle(RemileNavigationLabelStyle())
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                .padding(.horizontal, 9)
        }
        .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
        .background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: RemileRadius.control))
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
