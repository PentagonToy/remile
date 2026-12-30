import ImageIO
import PDFKit
import SwiftUI

struct OverleafAttachmentReview: View {
    @ObservedObject var live: OverleafOnlineWorkspace
    let availableSize: CGSize
    let close: () -> Void
    private let workspace: Bool
    private typealias Choice = OverleafAttachmentReviewLayout.Choice
    private typealias Resolution = OverleafFileChanges.Resolution

    @State private var remaining: [String]
    @State private var selectedPath: String?
    @State private var staged: [String: Resolution] = [:]
    @State private var review: OverleafFileChanges.Review?
    @State private var revision: String?
    @State private var previews: OverleafAttachmentPreviews?
    @State private var message: String?
    @State private var applying = false
    @State private var reload = UUID()
    @State private var applyTask: Task<Void, Never>?

    init(live: OverleafOnlineWorkspace, paths: [String], availableSize: CGSize,
         workspace: Bool = false, close: @escaping () -> Void) {
        self.live = live
        self.availableSize = availableSize
        self.close = close
        self.workspace = workspace
        _remaining = State(initialValue: paths)
    }

    private var path: String { selectedPath ?? remaining.first ?? "" }
    private var choice: Binding<Choice?> {
        Binding(get: {
            guard let decision = staged[path] else { return nil }
            return decision.keep == .local ? .local : .remote
        }, set: { side in
            guard let revision, review?.path == path, let side else { return }
            staged[path] = .init(path: path, revision: revision, keep: side == .local ? .local : .overleaf)
        })
    }

    var body: some View {
        let choices = staged.mapValues { $0.keep == .local ? Choice.local : Choice.remote }
        OverleafAttachmentReviewLayout(paths: remaining, path: path, availableSize: availableSize, choice: choice,
                                       review: review, previews: previews, message: message, applying: applying,
                                       selectFile: select, close: close, apply: apply,
                                       keepsFileList: workspace, reservesPreviewSpace: nil,
                                       workspace: workspace, stagedChoices: choices,
                                       retry: { message = nil; reload = UUID() })
            .task(id: [path, reload.uuidString]) { await load(path) }
            .onExitCommand { if !applying { close() } }
            .onDisappear { applyTask?.cancel() }
    }

    private func select(_ file: String) {
        guard file != path else { return }
        review = nil; revision = nil; previews = nil; message = nil
        selectedPath = file
    }

    private func load(_ file: String) async {
        guard !file.isEmpty else { return }
        do {
            let snapshot = try await live.reviewAttachment(file)
            let current = try await snapshot.fingerprint().revision
            try Task.checkCancellation()
            guard path == file else { return }
            if let decision = staged[file], decision.revision != current {
                staged[file] = nil
                message = "This file changed. Choose a copy again."
            }
            previews = OverleafAttachmentPreviews(snapshot)
            revision = current
            review = snapshot
        } catch is CancellationError {} catch {
            if path == file { message = error.localizedDescription }
        }
    }

    private func apply() {
        let decisions = remaining.compactMap { staged[$0] }
        guard !decisions.isEmpty, decisions.count == remaining.count, !applying else { return }
        applying = true; message = nil
        applyTask = Task { @MainActor in
            defer { applying = false }
            let result = await live.resolveAttachments(decisions)
            guard !Task.isCancelled else { return }
            let applied = Set(result.applied)
            remaining.removeAll { applied.contains($0) }
            for file in applied { staged[file] = nil }
            if remaining.isEmpty {
                close()
            } else if let file = result.failedPath {
                staged[file] = nil
                if live.connected, !live.reviewableAttachmentPaths.contains(file) {
                    remaining.removeAll { $0 == file }
                    if remaining.isEmpty { close(); return }
                    selectedPath = remaining.first
                } else {
                    selectedPath = file
                }
                review = nil; revision = nil; previews = nil
                message = result.error
                reload = UUID()
            } else {
                message = result.error
            }
        }
    }
}

struct OverleafAttachmentPreviews {
    let local: NSImage?
    let remote: NSImage?
    let source: OverleafComparisonRows?

    static func textFile(_ path: String) -> Bool {
        ["tex", "bib", "sty", "cls", "txt", "md", "csv", "tsv", "json", "xml", "yaml", "yml"].contains(
            (path as NSString).pathExtension.lowercased()
        )
    }

    static func supportsPreview(_ path: String) -> Bool {
        textFile(path) || ["pdf", "png", "jpg", "jpeg", "tiff", "tif", "webp", "heic", "gif", "bmp", "avif"].contains(
            (path as NSString).pathExtension.lowercased()
        )
    }

    @MainActor init(_ review: OverleafFileChanges.Review) {
        if Self.textFile(review.path) {
            let ours = String(decoding: (review.local ?? Data()).prefix(48_000), as: UTF8.self)
            let theirs = String(decoding: review.overleaf.prefix(48_000), as: UTF8.self)
            source = OverleafComparisonRows(local: ours, remote: theirs)
            local = nil; remote = nil
        } else {
            source = nil
            let pdf = (review.path as NSString).pathExtension.lowercased() == "pdf"
            local = review.local.flatMap { Self.image($0, pdf: pdf) }
            remote = Self.image(review.overleaf, pdf: pdf)
        }
    }

    @MainActor private static func image(_ bytes: Data, pdf: Bool) -> NSImage? {
        if pdf {
            return PDFDocument(data: bytes)?.page(at: 0)?.thumbnail(of: CGSize(width: 960, height: 640), for: .cropBox)
        }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 960
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }
}

struct OverleafAttachmentReviewLayout: View {
    enum Choice: String, CaseIterable {
        case local = "This Mac"
        case remote = "Overleaf"

        func effect(localExists: Bool) -> String {
            switch self {
            case .local: return localExists ? "Send this Mac’s copy to Overleaf." : "Remove the file from Overleaf."
            case .remote: return "Replace this Mac’s copy with Overleaf’s."
            }
        }
    }

    let paths: [String]
    let path: String
    let availableSize: CGSize
    @Binding var choice: Choice?
    let review: OverleafFileChanges.Review?
    let previews: OverleafAttachmentPreviews?
    let message: String?
    let applying: Bool
    let selectFile: (String) -> Void
    let close: () -> Void
    let apply: () -> Void
    var keepsFileList: Bool? = nil
    var reservesPreviewSpace: Bool? = nil
    var workspace = false
    var stagedChoices: [String: Choice] = [:]
    var retry: (() -> Void)? = nil

    @Environment(\.workspaceVisualTheme) private var theme
    @FocusState private var closeFocused: Bool
    @State private var showingCompactFiles = false
    private var canApply: Bool { !applying && (workspace ? stagedChoices.count == paths.count : choice != nil && review?.path == path) }
    private var dialogSize: RemileDialogSize { showsPreview ? .review : .management }
    private var width: CGFloat { workspace ? availableSize.width : dialogSize.width(in: availableSize.width) }
    private var multipleFiles: Bool { keepsFileList ?? (paths.count > 1) }
    private var showsSidebar: Bool { multipleFiles && width >= RemileDialogSize.splitBrowser.rawValue }
    private var compact: Bool { width < 420 }
    private var showsPreview: Bool {
        reservesPreviewSpace ?? paths.contains(where: OverleafAttachmentPreviews.supportsPreview)
    }
    private var previewHeight: CGFloat {
        guard showsPreview else { return 70 }
        if compact { return min(130, max(70, (availableSize.height - 320) / 2)) }
        let chrome: CGFloat = multipleFiles && !showsSidebar ? 294 : 228
        if workspace { return max(120, availableSize.height - 230) }
        return min(compact ? 170 : 300, max(105, availableSize.height - chrome))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: RemileControl.spacing) {
                if workspace {
                    WorkspaceBackButton(title: "Back to editor", action: close)
                        .focused($closeFocused).disabled(applying)
                }
                RemileDialogTitle(workspace ? "Sync review" : multipleFiles ? "Review files" : path)
                    .lineLimit(1).truncationMode(.middle).remileHelp(path)
                Spacer(minLength: 0)
                if workspace {
                    Text("\(stagedChoices.count) of \(paths.count) choices made")
                        .monospacedDigit().foregroundStyle(theme.secondaryInk)
                } else {
                    if multipleFiles {
                        Text("\(paths.count) left").monospacedDigit().foregroundStyle(theme.secondaryInk)
                    }
                    Button(action: close) { SymbolIcon(systemName: "xmark") }
                        .buttonStyle(RemileToolStyle()).keyboardShortcut(.cancelAction)
                        .accessibilityLabel("Close review").remileHelp("Close review")
                        .focused($closeFocused).disabled(applying)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, RemileControl.spacing)
            .background(theme.toolbar)
            WorkspaceRule()

            HStack(spacing: 0) {
                if showsSidebar { files; Divider() }
                ScrollView {
                    VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
                        if multipleFiles && !showsSidebar && showingCompactFiles {
                            Text("Choose a file").font(RemileType.heading).accessibilityAddTraits(.isHeader)
                            ForEach(paths, id: \.self) { file in fileRow(file, compact: true) }
                        } else {
                            if multipleFiles && !showsSidebar {
                                Button("All files (\(paths.count))") { showingCompactFiles = true }
                                    .buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(applying)
                                Text(path).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                                    .lineLimit(2).truncationMode(.middle).remileHelp(path)
                            }
                            if workspace && showsSidebar {
                                Text(path).font(RemileType.heading).lineLimit(2).accessibilityAddTraits(.isHeader)
                            }
                            comparison
                            if let message {
                                Text(message).foregroundStyle(RemileStyle.warning).fixedSize(horizontal: false, vertical: true)
                                if review == nil, let retry {
                                    Button("Try again", action: retry).buttonStyle(RemileActionStyle())
                                }
                            }
                        }
                    }
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                }.scrollBounceBehavior(.basedOnSize)
            }
            .frame(height: workspace ? nil : max(1, dialogSize.height(showsPreview ? 536 : 264, in: availableSize.height) - 108))
            .frame(maxHeight: workspace ? .infinity : nil)

            RemileActionBar {
                if applying {
                    RemileProgress("Applying your choice").controlSize(.small)
                } else if let choice, let review {
                    Text(choice.effect(localExists: review.local != nil))
                        .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                } else if review != nil {
                    Text(workspace ? "Choose a copy for each file." : "Choose which copy to keep.")
                        .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                }
            } actions: {
                Button(workspace ? "Sync \(paths.count) changes" : "Apply", action: apply)
                    .buttonStyle(RemileActionStyle(emphasis: canApply || applying ? .primary : .standard, disabledOpacity: 0.7))
                    .disabled(!canApply)
            }
        }
        .frame(width: width)
        .font(theme.controlFont).foregroundStyle(theme.ink).tint(theme.accent)
        .background(theme.canvas)
        .onAppear { closeFocused = true }
    }

    private var files: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(paths, id: \.self) { file in
                    fileRow(file)
                }
            }.padding(8)
        }.frame(width: workspace ? 224 : 190).background(theme.pane).disabled(applying)
    }

    private func fileRow(_ file: String, compact: Bool = false) -> some View {
        Button {
            selectFile(file)
            if compact { showingCompactFiles = false }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(file).lineLimit(1).truncationMode(.middle)
                if workspace {
                    Text(stagedChoices[file].map { "Keep " + $0.rawValue } ?? "Choose a copy")
                        .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                .background(file == path ? theme.accent.opacity(0.13) : Color.clear,
                            in: RoundedRectangle(cornerRadius: theme.controlRadius))
                .contentShape(Rectangle())
        }.buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback()).remileHelp(file)
            .accessibilityAddTraits(file == path ? .isSelected : [])
    }

    @ViewBuilder private var comparison: some View {
        if let review, review.path == path {
            if compact {
                VStack(spacing: 12) { versions(review) }
            } else {
                HStack(alignment: .top, spacing: 14) { versions(review) }
            }
        } else if message == nil {
            RemileProgress().accessibilityLabel("Loading both copies")
                .frame(maxWidth: .infinity, minHeight: 140)
        }
    }

    @ViewBuilder private func versions(_ review: OverleafFileChanges.Review) -> some View {
        ForEach(Choice.allCases, id: \.self) { side in
            let bytes = side == .local ? review.local : review.overleaf
            let selected = choice == side
            Button { choice = side } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: RemileControl.spacing) {
                        SymbolIcon(systemName: selected ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(selected ? theme.accent : theme.secondaryInk).accessibilityHidden(true)
                        Text(side.rawValue).fontWeight(.semibold).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0.count), countStyle: .file) } ?? "Deleted")
                            .font(RemileType.caption).foregroundStyle(theme.secondaryInk).lineLimit(1)
                    }
                    copyPreview(side, exists: bytes != nil)
                        .accessibilityHidden(true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    theme.field.overlay(selected ? theme.accent.opacity(0.12) : Color.clear)
                }
                .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: theme.cardRadius)
                        .strokeBorder(selected ? theme.accent : theme.ink.opacity(0.26), lineWidth: selected ? 2 : 1)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(applying)
            .accessibilityLabel(side.rawValue)
            .accessibilityValue(bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0.count), countStyle: .file) } ?? "Deleted")
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    @ViewBuilder private func copyPreview(_ side: Choice, exists: Bool) -> some View {
        Group {
            if !exists {
                Text("This copy was deleted.").foregroundStyle(theme.secondaryInk)
            } else if let source = previews?.source {
                let wideSource = width >= 600
                ScrollView(wideSource ? [.vertical, .horizontal] : .vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(source.rows) { row in
                            let line = side == .local ? row.local : row.remote
                            HStack(alignment: .top, spacing: 6) {
                                Text(line.map { String($0.number) } ?? "")
                                    .frame(width: wideSource ? 26 : 20, alignment: .trailing).foregroundStyle(theme.secondaryInk)
                                Text(line.map { String($0.text) } ?? " ").fixedSize(horizontal: wideSource, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 2)
                            .background(row.changed ? theme.accent.opacity(0.14) : Color.clear)
                        }
                    }
                    .font(.system(size: 12, design: .monospaced))
                    .padding(.trailing, 4)
                }
                .scrollBounceBehavior(.basedOnSize)
            } else if let image = side == .local ? previews?.local : previews?.remote {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Text("No preview").foregroundStyle(theme.secondaryInk)
            }
        }
        .frame(maxWidth: .infinity).frame(height: previewHeight)
        .background(theme.canvas)
        .clipped()
    }
}
