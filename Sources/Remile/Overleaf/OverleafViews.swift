import SwiftUI

struct RecoveredDraftNotice: View {
    let draft: OverleafDraft.Recovery
    let current: () -> (source: String, caret: Int)
    @State private var showsPreview = false

    var body: some View {
        Button { showsPreview.toggle() } label: {
            SymbolIcon(systemName: "chevron.down", slot: RemileControl.iconSlot - 4, pointSize: RemileSymbol.detailSize)
                .foregroundStyle(RemileStyle.accent)
                .frame(height: RemileControl.iconSlot + 2)
                .background(RemileStyle.accent.opacity(0.18), in: Capsule())
                .frame(width: RemileControl.height, height: RemileControl.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(RemilePressStyle())
        .modifier(RemilePointerFeedback())
        .accessibilityLabel("Draft saved on this Mac")
        .remileHelp("Preview saved draft")
        .fixedSize()
        .popover(isPresented: $showsPreview, arrowEdge: .top) {
            let snapshot = current()
            RecoveredDraftPreview(draft: draft, current: snapshot.source, caret: snapshot.caret)
        }
    }
}

struct RecoveredDraftPreview: View {
    let draft: OverleafDraft.Recovery
    let current: String
    let caret: Int
    @State private var preview: OverleafDraft.Recovery.Preview?
    @State private var failed = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Your earlier text").font(RemileType.control.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Saved on this Mac").font(RemileType.caption)
                    .foregroundStyle(RemileStyle.secondaryInk)
            }
            Group {
                if let preview, !preview.source.isEmpty {
                    RecoveredDraftSource(preview: preview)
                } else if preview != nil || failed {
                    Text(failed ? "The saved draft could not be read." : "The saved draft is empty.")
                        .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                        .padding(.horizontal, 10)
                } else {
                    ProgressView().controlSize(.small).accessibilityLabel("Reading saved draft")
                        .padding(.horizontal, 10)
                }
            }
            .frame(width: 296, height: 72, alignment: .leading)
            .background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: RemileRadius.control))
            .clipShape(RoundedRectangle(cornerRadius: RemileRadius.control))
            .overlay {
                RoundedRectangle(cornerRadius: RemileRadius.control)
                    .strokeBorder(RemileStyle.divider(contrast)).allowsHitTesting(false)
            }
        }
        .padding(14)
        .foregroundStyle(RemileStyle.ink)
        .background(RemileStyle.background)
        .task {
            let worker = Task.detached(priority: .userInitiated) { try? draft.preview(comparedTo: current, near: caret) }
            let loaded = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            preview = loaded
            failed = loaded == nil
        }
    }
}

private struct RecoveredDraftSource: NSViewRepresentable {
    let preview: OverleafDraft.Recovery.Preview
    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let text = scroll.documentView as? NSTextView else { return scroll }
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        text.drawsBackground = false
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.layoutManager?.allowsNonContiguousLayout = true
        text.font = .systemFont(ofSize: 13)
        let dark = colorScheme == .dark
        text.textColor = RemileStyle.text(dark: dark)
        text.textContainerInset = NSSize(width: 8, height: 6)
        text.string = preview.source
        text.setAccessibilityLabel("Saved source")
        if let change = preview.change {
            let ink = dark ? RemileStyle.amber : RemileStyle.gold
            let base = RemileStyle.canvas(dark: dark)
            let highlight = base.blended(withFraction: 0.22, of: ink) ?? base
            text.layoutManager?.addTemporaryAttribute(.backgroundColor, value: highlight, forCharacterRange: change)
            DispatchQueue.main.async { [weak text] in
                text?.scrollRangeToVisible(change)
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}

struct OverleafSyncControl: View {
    @ObservedObject var library: OverleafLibrary
    @ObservedObject var project: TeXProject
    let connection: OverleafConnection
    let connectionFailed: () -> Void
    let compact: Bool
    @ObservedObject private var live: OverleafOnlineWorkspace
    @State private var accounts = false
    @Environment(\.scenePhase) private var scenePhase
    init(library: OverleafLibrary, project: TeXProject, connection: OverleafConnection, compact: Bool = false, connectionFailed: @escaping () -> Void = {}) {
        self.library = library; self.project = project; self.connection = connection
        self.compact = compact; self.connectionFailed = connectionFailed; live = project.liveWorkspace
    }
    var body: some View {
        let state = status
        let ink = state.warning ? RemileStyle.warning : RemileStyle.secondaryInk
        let drafts = live.recoveredDraftsDirectory
        let detail = drafts == nil ? state.detail : state.detail + " A local draft is available from the sync menu."
        HStack(spacing: RemileControl.spacing) {
            if needsReview && !compact {
                Button("Review changes", action: reviewChanges)
                    .foregroundStyle(RemileStyle.warning).disabled(live.connecting)
            }
            Menu {
                if needsReview {
                    Button("Review changes", action: reviewChanges).disabled(live.connecting)
                }
                Button(live.canConnectGit ? "Connect Git" : "Sync now") { Task { await live.retry(allowKeychainApproval: true) } }
                    .disabled(!live.enabled || live.connecting || live.reviewing || offline || (!live.hasGitCheckout && !live.canConnectGit))
                Divider()
                Button("Overleaf projects") { library.openLibrary() }
                Button("Git token…") { accounts = true }
                ExternalLink("Open in browser", destination: connection.webURL)
                if let drafts { Button("Open recovered drafts…") { NSWorkspace.shared.open(drafts) } }
                if let recovery = live.recoveryDirectory { Button("Recovery copies") { NSWorkspace.shared.open(recovery) } }
            } label: {
                HStack(spacing: 4) {
                    state.icon
                    if let label = state.label { Text(label).font(RemileType.small) }
                }
                .foregroundStyle(ink)
                .frame(minWidth: RemileControl.toolHit, minHeight: RemileControl.toolHit)
                .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .tint(ink)
            .accessibilityLabel("Overleaf sync").accessibilityValue(detail)
            .remileHelp(detail)
        }.fixedSize()
            .onAppear {
                project.canReviewChanges = live.connected && !live.syncingFiles && !live.reviewing && live.pendingDocumentCount == 0
                project.decideReviewChange = { [weak live] change, accept in
                    guard let live else { throw OverleafGit.Failure("Open the project to review changes.") }
                    try await live.decideReviewChange(change, accept: accept)
                }
                live.connectVisible(project: project, library: library, connection: connection)
            }
            .onDisappear { live.setVisible(false); project.canReviewChanges = false }
            .onChange(of: scenePhase) { phase in
                if phase == .active { live.foregrounded() }
            }
            .onChange(of: live.connected && !live.syncingFiles && !live.reviewing && live.pendingDocumentCount == 0 && live.issue == nil && !project.compiling) { project.canReviewChanges = $0 }
            .onChange(of: library.statuses[connection.id] == .online && library.review == nil) { ready in
                if ready, live.enabled, live.requiresGitReview {
                    Task { await live.start(project: project, library: library, connection: connection); await live.retry() }
                }
            }
            .onChange(of: project.editRevision) { live.edited() }
            .onChange(of: project.fileRevision) { live.edited() }
            .onChange(of: library.hasNetwork) { Task { await live.networkChanged() } }
            .onChange(of: library.offlineMode || NetworkAccess.offline) { Task { await live.networkChanged() } }
            .onChange(of: live.connectionRetriesExhausted) { _, exhausted in if exhausted { connectionFailed() } }
    }
    private var offline: Bool { !library.hasNetwork || library.offlineMode || NetworkAccess.offline }
    private var needsReview: Bool { live.requiresGitReview && !live.loadingRemote }

    private func reviewChanges() { Task { await live.reviewGit() } }

    private var status: (icon: SymbolIcon, label: String?, detail: String, warning: Bool) {
        if project.dirty, let message = project.message, message.hasPrefix("Save failed:") {
            return (SymbolIcon(systemName: "exclamationmark.circle"), "Couldn’t save", message, true)
        }
        if offline {
            let detail = project.dirty ? "Saving edits on this Mac while offline." : "Your edits stay on this Mac while offline."
            return (SymbolIcon(systemName: "icloud.slash"), "Offline", detail, false)
        }
        if !live.loadingRemote, !live.hasGitCheckout {
            if live.canConnectGit, live.connecting {
                return (SymbolIcon(systemName: "arrow.triangle.2.circlepath"), "Connecting…", "Checking this copy against Overleaf.", false)
            }
            if let issue = live.gitConnectionIssue {
                return (SymbolIcon(systemName: "exclamationmark.circle"), "Git not connected", issue, true)
            }
            let detail = live.canConnectGit ? "Choose Connect Git to check this copy against Overleaf." : "Git sync is unavailable for this project. Open it in Overleaf to collaborate."
            return (SymbolIcon(systemName: "icloud.slash"), project.dirty ? "Saving…" : "On this Mac", detail, false)
        }
        if needsReview {
            return (SymbolIcon(systemName: "exclamationmark.circle"), compact ? "Review changes" : nil,
                    live.issue ?? "Overleaf changes need review.", true)
        }
        if live.syncingFiles {
            let label = live.pendingDocumentCount > 0 ? "Syncing…" : nil
            return (SymbolIcon(systemName: "arrow.triangle.2.circlepath"), label, "Syncing with Overleaf.", false)
        }
        if let issue = live.issue {
            let label = live.loadingRemote ? "Couldn’t load" : live.pauseReason
            return (SymbolIcon(systemName: "exclamationmark.circle"), label, issue, true)
        }
        if live.loadingRemote || live.connecting {
            return (SymbolIcon(systemName: "arrow.triangle.2.circlepath"), "Checking…", "Checking Overleaf.", false)
        }
        if live.pendingDocumentCount > 0 {
            let waiting = compact ? "Sync queued" : "Waiting to sync"
            let label = project.dirty ? "Saving…" : waiting
            let detail = project.dirty ? "Saving edits on this Mac before syncing." : "Saved on this Mac. Waiting to sync with Overleaf."
            return (SymbolIcon(systemName: "icloud"), label, detail, false)
        }
        if let confirmation = live.lastConfirmedAt {
            return (SymbolIcon(systemName: "checkmark.icloud"), nil, "Synced with Overleaf. Last confirmed " + confirmation.formatted(date: .abbreviated, time: .shortened) + ".", false)
        }
        return (SymbolIcon(systemName: "icloud"), nil, "Saved on this Mac. Connecting to Overleaf automatically.", false)
    }

}

struct OverleafComparison: View {
    @ObservedObject var library: OverleafLibrary
    let review: OverleafGit.Review
    let reload: (URL) -> Void
    @StateObject private var state = State()
    @MainActor private final class State: ObservableObject { @Published var path: String?; @Published var choices: [String: Bool] = [:]; @Published var combined = false; @Published var files = true }
    @RemileMotionDisabled private var reduceMotion
    private var selected: OverleafGit.Change? { review.changes.first { $0.path == state.path } ?? review.changes.first }
    private var unresolved: Bool { review.changes.contains { $0.conflict && state.choices[$0.path] == nil } }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                if !review.changes.isEmpty {
                    Button { state.files.toggle() } label: { SymbolIcon(systemName: "sidebar.left") }
                        .buttonStyle(RemileToolStyle()).remileHelp(state.files ? "Hide changed files" : "Show changed files")
                        .accessibilityLabel("Toggle changed files").accessibilityValue(state.files ? "Expanded" : "Collapsed")
                }
                Text("Compare changes").font(RemileType.heading); Spacer(); Text(review.connection.name).foregroundStyle(.secondary).lineLimit(1)
            }
            if review.changes.isEmpty { SymbolLabel("Everything matches", systemImage: "checkmark.circle.fill").foregroundStyle(RemileStyle.success).padding(.vertical, 24) }
            else {
                ReaderSplit(isPresented: state.files, initial: 200, minimum: 160, maximum: 320, minimumContent: 480, label: "changed files", pane: {
                    VStack(alignment: .leading, spacing: 10) {
                    Text("Files · \(review.changes.count)").font(RemileType.caption).foregroundStyle(.secondary)
                    ScrollView { VStack(alignment: .leading, spacing: 6) { ForEach(review.changes) { change in
                        Button { state.path = change.path } label: { HStack { Text(change.path).lineLimit(2); Spacer(); if change.conflict { SymbolIcon(systemName: state.choices[change.path] == nil ? "exclamationmark.circle" : "checkmark.circle").foregroundStyle(.red) } }.padding(7).frame(maxWidth: .infinity, alignment: .leading).background(selected?.path == change.path ? RemileStyle.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle()) }.buttonStyle(.plain)
                    } } }
                    }.padding(.trailing, 8)
                }, content: {
                    if let selected {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack { Text(selected.path).font(RemileType.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle); Spacer(); Toggle("Combined preview", isOn: $state.combined).toggleStyle(.button).font(RemileType.caption) }
                            if state.combined {
                                let text = selected.conflict
                                    ? state.choices[selected.path].map { $0 ? selected.local : selected.remote } ?? selected.result
                                    : selected.result
                                let start = OverleafComparisonExcerpt.firstLine(local: selected.local, remote: selected.remote)
                                sourceColumn("Combined", excerpt: .init(text, startingAt: start))
                            } else {
                                ComparisonColumns(local: selected.local, remote: selected.remote)
                                    .id(review.id.uuidString + "/" + selected.path)
                            }
                            if selected.conflict {
                                Text("Overlapping edits. Choose the version to keep.").font(RemileType.caption)
                                HStack { Button("Keep local") { state.choices[selected.path] = true }; Button("Use Overleaf") { state.choices[selected.path] = false }; if let local = state.choices[selected.path] { SymbolLabel(local ? "Local selected" : "Overleaf selected", systemImage: "checkmark").font(RemileType.caption) } }
                            } else { SymbolLabel("Changes combine safely", systemImage: "checkmark.circle.fill").font(RemileType.caption).foregroundStyle(RemileStyle.success) }
                        }.padding(.leading, 8).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }).animation(reduceMotion ? nil : RemileMotion.panel, value: state.files)
            }
            if let error = library.error { Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning) }
            HStack {
                Button("Cancel") { library.dismissReview() }.keyboardShortcut(.cancelAction).disabled(library.busy)
                Spacer()
                if library.busy { ProgressView().controlSize(.small) }
                if !review.changes.isEmpty {
                    Button("Update local") { finish(false) }.disabled(unresolved || library.busy || library.offlineMode)
                    if review.localChanges { Button("Publish reviewed changes") { finish(true) }.disabled(unresolved || library.busy || library.offlineMode) }
                } else { Button("Done") { library.dismissReview() }.keyboardShortcut(.defaultAction) }
            }
        }.padding(24)
            .frame(minWidth: 760, idealWidth: 1200, maxWidth: .infinity, minHeight: 480, idealHeight: 760, maxHeight: .infinity)
            .background(RemileStyle.background).background(ComparisonWindowSizing())
            .interactiveDismissDisabled(library.busy)
    }
    private func finish(_ publish: Bool) { Task { await library.finish(choices: state.choices, publish: publish, reload: reload) } }
}

struct OverleafComparisonExcerpt {
    let firstLine: Int
    let lines: [Substring]
    let hasMore: Bool

    static func firstLine(local: String, remote: String) -> Int {
        guard local != remote else { return 1 }
        var line = 1
        for (lhs, rhs) in zip(local, remote) {
            guard lhs == rhs else { break }
            if lhs.isNewline { line += 1 }
        }
        return max(1, line - 5)
    }

    init(_ text: String, startingAt firstLine: Int) {
        self.firstLine = firstLine
        var remaining = text[...]
        for _ in 1..<firstLine {
            guard let newline = remaining.firstIndex(where: \.isNewline) else { break }
            remaining = remaining[remaining.index(after: newline)...]
        }
        let split = remaining.split(maxSplits: 2_000, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        lines = Array(split.prefix(2_000))
        hasMore = split.count > lines.count
    }
}

struct OverleafComparisonRows: Sendable {
    struct Line: Sendable {
        let number: Int
        let text: Substring
    }

    struct Row: Identifiable, Sendable {
        enum ID: Hashable { case local(Int), remote(Int) }

        let id: ID
        let local: Line?
        let remote: Line?
        let changed: Bool
    }

    let rows: [Row]
    let hasMore: Bool

    init(local: String, remote: String) {
        let start = OverleafComparisonExcerpt.firstLine(local: local, remote: remote)
        let ours = OverleafComparisonExcerpt(local, startingAt: start)
        let theirs = OverleafComparisonExcerpt(remote, startingAt: start)
        let difference = theirs.lines.difference(from: ours.lines)
        let removals = Set(difference.removals.compactMap { if case let .remove(offset, _, _) = $0 { offset } else { nil } })
        let insertions = Set(difference.insertions.compactMap { if case let .insert(offset, _, _) = $0 { offset } else { nil } })
        var localIndex = 0
        var remoteIndex = 0
        var aligned: [Row] = []
        aligned.reserveCapacity(max(ours.lines.count, theirs.lines.count))
        while localIndex < ours.lines.count || remoteIndex < theirs.lines.count {
            let removed = removals.contains(localIndex)
            let inserted = insertions.contains(remoteIndex)
            let localNumber = start + localIndex
            let remoteNumber = start + remoteIndex
            var localLine: Line?
            var remoteLine: Line?
            if localIndex < ours.lines.count, removed || !inserted {
                localLine = Line(number: localNumber, text: ours.lines[localIndex])
                localIndex += 1
            }
            if remoteIndex < theirs.lines.count, inserted || !removed {
                remoteLine = Line(number: remoteNumber, text: theirs.lines[remoteIndex])
                remoteIndex += 1
            }
            let id: Row.ID = localLine == nil ? .remote(remoteNumber) : .local(localNumber)
            aligned.append(Row(id: id, local: localLine, remote: remoteLine, changed: removed || inserted))
        }
        rows = aligned
        hasMore = ours.hasMore || theirs.hasMore
    }
}

private struct ComparisonColumns: View {
    let local: String
    let remote: String
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var comparison: OverleafComparisonRows?

    var body: some View {
        GeometryReader { viewport in
            let inset = ScrollContentSpacing.gutter
            let gap = RemileControl.spacing * 2
            let cardWidth = max(0, (viewport.size.width - gap) / 2)
            let lineWidth = max(0, cardWidth - inset * 2)
            let lineGap = gap + inset * 2
            let card = RoundedRectangle(cornerRadius: 8)
            VStack(spacing: 0) {
                HStack(spacing: gap) {
                    cardTitle("On this Mac", width: cardWidth)
                    cardTitle("Overleaf", width: cardWidth)
                }

                if let comparison {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(comparison.rows) { row in
                                HStack(alignment: .top, spacing: lineGap) {
                                    line(row.local, width: lineWidth)
                                    line(row.remote, width: lineWidth)
                                }
                                .background {
                                    if row.changed {
                                        HStack(spacing: lineGap) {
                                            rowTint(row.local, color: RemileStyle.warning, width: lineWidth)
                                            rowTint(row.remote, color: RemileStyle.success, width: lineWidth)
                                        }
                                    }
                                }
                            }
                            if comparison.hasMore {
                                Text("Preview shows up to 2,000 lines per version").foregroundStyle(.secondary)
                            }
                        }
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.horizontal, inset)
                        .padding(.vertical, RemileControl.spacing)
                    }
                } else {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Preparing comparison")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background {
                HStack(spacing: gap) {
                    card.fill(RemileStyle.surface)
                    card.fill(RemileStyle.surface)
                }
                .accessibilityHidden(true)
            }
            .overlay {
                let rule = RemileStyle.divider(contrast)
                HStack(spacing: gap) {
                    card.strokeBorder(rule, lineWidth: 1)
                    card.strokeBorder(rule, lineWidth: 1)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .task {
            guard comparison == nil else { return }
            let local = local, remote = remote
            let worker = Task.detached(priority: .userInitiated) { OverleafComparisonRows(local: local, remote: remote) }
            let rows = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            if !Task.isCancelled { comparison = rows }
        }
    }

    private func cardTitle(_ title: LocalizedStringKey, width: CGFloat) -> some View {
        Text(title)
            .font(RemileType.callout.weight(.semibold))
            .padding(.vertical, RemileControl.spacing)
            .frame(width: width)
            .background(RemileStyle.editorBar, in: UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8))
            .accessibilityAddTraits(.isHeader)
    }

    private func rowTint(_ line: OverleafComparisonRows.Line?, color: Color, width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(line == nil ? .clear : color.opacity(0.17))
            .frame(width: width)
    }

    private func line(_ value: OverleafComparisonRows.Line?, width: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: RemileControl.spacing) {
            if let value {
                Text(verbatim: String(value.number))
                    .foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                    .accessibilityLabel("Line \(value.number)")
                Text(value.text.isEmpty ? " " : value.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(width: width, alignment: .leading)
        .padding(.vertical, 2)
    }
}

private func sourceColumn(_ title: String, excerpt: OverleafComparisonExcerpt) -> some View {
    VStack(alignment: .leading, spacing: RemileControl.spacing) {
        Text(title).font(RemileType.callout.weight(.semibold))
        GeometryReader { viewport in
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(excerpt.lines.indices, id: \.self) { index in
                        let line = excerpt.lines[index]
                        HStack(alignment: .top, spacing: RemileControl.spacing) {
                            Text(verbatim: String(excerpt.firstLine + index))
                                .foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                            Text(line.isEmpty ? " " : line).textSelection(.enabled).fixedSize(horizontal: true, vertical: false)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 2)
                    }
                    if excerpt.hasMore { Text("Preview shows up to 2,000 lines").foregroundStyle(.secondary) }
                }
                .font(.system(size: 12, design: .monospaced))
                .frame(minWidth: max(0, viewport.size.width - 16), alignment: .leading)
                .padding(RemileControl.spacing)
            }
        }.background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: 6))
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
}

/// Applies only to the comparison's own hosting window, leaving the document window unchanged.
private struct ComparisonWindowSizing: NSViewRepresentable {
    final class Surface: NSView {
        private weak var configured: NSWindow?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, self.configured !== window else { return }
                self.configured = window
                window.styleMask.insert(.resizable)
                let screen = window.screen?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
                window.contentMinSize = NSSize(width: 760, height: 480)
                window.setContentSize(NSSize(width: min(1200, screen.width - 80), height: min(760, screen.height - 100)))
            }
        }
    }
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {}
}
