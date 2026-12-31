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
        .remilePopover(isPresented: $showsPreview, arrowEdge: .top, dismissOnTriggerClick: true) {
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
                    RemileProgress().controlSize(.small).accessibilityLabel("Reading saved draft")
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
    let reviewFiles: () -> Void
    @ObservedObject private var live: OverleafOnlineWorkspace
    @State private var accounts = false
    @State private var localCopyDetails: String?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    init(library: OverleafLibrary, project: TeXProject, connection: OverleafConnection, compact: Bool = false, connectionFailed: @escaping () -> Void = {}, reviewFiles: @escaping () -> Void = {}) {
        self.library = library; self.project = project; self.connection = connection
        self.compact = compact; self.connectionFailed = connectionFailed; self.reviewFiles = reviewFiles
        live = project.liveWorkspace
    }
    var body: some View {
        let state = status
        let ink = state.warning ? RemileStyle.warning : RemileStyle.secondaryInk
        let drafts = live.recoveredDraftsDirectory
        let detail = drafts == nil ? state.detail : state.detail + " A local draft is available from the sync menu."
        let localCopyIssue = live.loadingLocalCopy ? live.issue : nil
        let iconOnly = compact || !live.reviewableAttachmentPaths.isEmpty || localCopyIssue != nil
        return RemileCommandMenu(title: "Overleaf sync", iconOnly: iconOnly,
                                 commands: syncCommands(drafts: drafts, localCopyIssue: localCopyIssue)) {
            HStack(spacing: 4) {
                if let icon = state.icon {
                    icon
                } else {
                    RemileProgress().controlSize(.small)
                        .frame(width: RemileControl.iconSlot, height: RemileControl.iconSlot)
                        .accessibilityHidden(true)
                }
                if !iconOnly, let label = state.label { Text(label) }
            }
            .foregroundStyle(ink)
            .frame(minWidth: RemileControl.toolHit, minHeight: RemileControl.toolHit)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Overleaf sync").accessibilityValue(detail)
        .remileHelp(detail)
        .remileNotice("Couldn’t open local copy", message: $localCopyDetails)
        .fixedSize()
            .onAppear {
                project.canReviewChanges = live.reviewDecisionsReady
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
            .onChange(of: live.reviewDecisionsReady) { project.canReviewChanges = $0 }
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
    private var needsReview: Bool { live.requiresGitReview && !live.loadingLocalCopy }

    private func syncCommands(drafts: URL?, localCopyIssue: String?) -> [RemileMenuCommand] {
        let canSync = live.enabled && !live.connecting && !live.reviewing && !live.syncingFiles && !offline
            && (live.usesLiveSync || live.hasGitCheckout || live.canConnectGit)
        var commands: [RemileMenuCommand] = []
        if let localCopyIssue {
            commands.append(.init(title: "Show error details") { localCopyDetails = localCopyIssue })
        }
        if needsReview {
            commands.append(.init(title: "Review changes", enabled: !live.connecting, action: reviewChanges))
        }
        commands.append(.init(title: live.canConnectGit ? "Connect Git" : "Sync now",
                              enabled: canSync, startsGroup: needsReview) {
            Task {
                await live.retry(allowKeychainApproval: true)
                if !live.reviewableAttachmentPaths.isEmpty, live.connected, !live.syncingFiles { reviewFiles() }
            }
        })
        let held = live.heldSourcePaths
        if held.count == 1, let path = held.first {
            commands.append(.init(title: "Open held file") { project.visit(file: path) })
        } else if !held.isEmpty {
            let files = held.map { path in
                RemileMenuCommand(title: path) { project.visit(file: path) }
            }
            commands.append(.init(title: "Files held locally", children: files))
        }
        commands.append(.init(title: "Overleaf projects", startsGroup: true) { library.openLibrary() })
        if !live.usesLiveSync { commands.append(.init(title: "Git token…") { accounts = true }) }
        commands.append(.init(title: "Open in browser", enabled: !NetworkAccess.offline) {
            if !NetworkAccess.offline { openURL(connection.webURL) }
        })
        if let drafts { commands.append(.init(title: "Open recovered drafts") { NSWorkspace.shared.open(drafts) }) }
        if let recovery = live.recoveryDirectory { commands.append(.init(title: "Recovery copies") { NSWorkspace.shared.open(recovery) }) }
        return commands
    }

    private func reviewChanges() { Task { await live.reviewGit() } }

    private var status: (icon: SymbolIcon?, label: String?, detail: String, warning: Bool) {
        if project.dirty, let message = project.message, message.hasPrefix("Save failed:") {
            return (SymbolIcon(systemName: "exclamationmark.icloud"), "Couldn’t save", message, true)
        }
        if live.loadingLocalCopy {
            if let issue = live.issue {
                return (SymbolIcon(systemName: "exclamationmark.icloud"), nil, issue, true)
            }
            return (nil, nil, "Opening the local project copy.", false)
        }
        if offline {
            let detail = project.dirty ? "Saving edits on this Mac while offline." : "Your edits stay on this Mac while offline."
            return (SymbolIcon(systemName: "icloud.slash"), "Offline", detail, false)
        }
        if !live.usesLiveSync, !live.hasGitCheckout {
            if live.canConnectGit, live.connecting {
                return (nil, "Connecting…", "Checking this copy against Overleaf.", false)
            }
            if let issue = live.gitConnectionIssue {
                return (SymbolIcon(systemName: "exclamationmark.icloud"), "Git not connected", issue, true)
            }
            let detail = live.canConnectGit ? "Choose Connect Git to check this copy against Overleaf." : "Git sync is unavailable for this project. Open it in Overleaf to collaborate."
            return (SymbolIcon(systemName: "icloud.slash"), project.dirty ? nil : "On this Mac", detail, false)
        }
        if needsReview {
            return (SymbolIcon(systemName: "exclamationmark.icloud"), "Review changes",
                    live.issue ?? "Overleaf changes need review.", true)
        }
        if live.syncingFiles {
            return (nil, nil, "Syncing with Overleaf.", false)
        }
        if let issue = live.issue {
            return (SymbolIcon(systemName: "exclamationmark.icloud"), live.pauseReason, issue, true)
        }
        if live.connected, !live.heldSourcePaths.isEmpty {
            return (SymbolIcon(systemName: "exclamationmark.icloud"), "Local edits held",
                    "Live sync supports plain text files up to 2 MB. Other files continue to sync.", true)
        }
        if live.connecting {
            return (nil, nil, "Checking Overleaf.", false)
        }
        if live.pendingDocumentCount > 0 {
            let detail = project.dirty ? "Saving edits on this Mac before syncing." : "Saved on this Mac. Waiting to sync with Overleaf."
            return (SymbolIcon(systemName: "icloud"), nil, detail, false)
        }
        if live.hasQueuedFileChanges {
            return (SymbolIcon(systemName: "icloud"), nil, "Saved on this Mac. Waiting to sync file changes with Overleaf.", false)
        }
        if !live.reviewableAttachmentPaths.isEmpty {
            return (SymbolIcon(systemName: "exclamationmark.icloud"), "File changes to review",
                    "Choose Sync now to check both copies.", true)
        }
        if live.hasLocalFileChanges {
            return (SymbolIcon(systemName: "icloud.slash"), "Local file changes",
                    "Some project files are only on this Mac. Open the project in Overleaf to manage them.", true)
        }
        if live.connected, let confirmation = live.lastConfirmedAt {
            return (SymbolIcon(systemName: "checkmark.icloud"), nil, "Synced with Overleaf. Last confirmed " + confirmation.formatted(date: .abbreviated, time: .shortened) + ".", false)
        }
        return (SymbolIcon(systemName: "icloud"), nil, "Saved on this Mac. Connecting to Overleaf automatically.", false)
    }

}

struct OverleafComparison: View {
    @Environment(\.workspaceVisualTheme) private var theme
    @ObservedObject var library: OverleafLibrary
    let review: OverleafGit.Review
    let reload: (URL) -> Void
    @State private var path: String?
    @State private var versions: [String: OverleafGit.ReviewVersion] = [:]
    @State private var hunks: OverleafGit.HunkChoices = [:]
    @State private var mode = Mode.compare
    @State private var showsFiles = true
    @State private var rows: OverleafComparisonRows?
    @State private var changeIndex = 0
    @Environment(\.colorScheme) private var scheme
    @RemileMotionDisabled private var reduceMotion

    private enum Mode: String, CaseIterable { case compare = "Compare", conflicts = "Conflicts", combined = "Combined" }

    private var selected: OverleafGit.Change? { review.changes.first { $0.path == path } ?? review.changes.first }
    private func needsChoice(_ file: OverleafGit.Change) -> Bool {
        guard file.conflict, versions[file.path] == nil else { return false }
        guard let plan = file.conflictPlan else { return true }
        return hunks[file.path]?.count != plan.hunks.count
    }
    private var unresolved: Bool { review.changes.contains(where: needsChoice) }
    private var applyingDisabled: Bool { library.busy || library.offlineMode }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let selected {
                ReaderSplit(isPresented: showsFiles, initial: 200, minimum: 160, maximum: 320, minimumContent: 480,
                            label: "changed files", paneSurface: RemileStyle.sidebar, contentSurface: RemileStyle.background,
                            overlaysBoundary: true, pane: { files }, content: { comparison(for: selected) })
                    .animation(reduceMotion ? nil : RemileMotion.panel, value: showsFiles)
            } else {
                SymbolLabel("Everything matches", systemImage: "checkmark.circle")
                    .foregroundStyle(RemileStyle.success)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 760, idealWidth: 1200, maxWidth: .infinity, minHeight: 480, idealHeight: 760, maxHeight: .infinity)
        .background(RemileStyle.background).background(ComparisonWindowSizing())
        .interactiveDismissDisabled(library.busy)
        .onChange(of: review.id, initial: true) {
            versions.removeAll()
            hunks.removeAll()
            path = review.changes.first?.path
            mode = review.changes.first?.conflictPlan == nil ? .compare : .conflicts
        }
    }

    private var header: some View {
        HStack(spacing: RemileControl.rowSpacing) {
            if selected != nil {
                Button { showsFiles.toggle() } label: { SymbolIcon(systemName: "sidebar.left") }
                    .buttonStyle(RemileToolStyle()).remileHelp(showsFiles ? "Hide changed files" : "Show changed files")
                    .accessibilityLabel("Toggle changed files").accessibilityValue(showsFiles ? "Expanded" : "Collapsed")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Review Overleaf changes").font(RemileType.heading)
                Text(review.connection.name).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
            }
            .lineLimit(1)
            Spacer()
            if library.busy { RemileProgress().controlSize(.small).accessibilityLabel("Applying reviewed changes") }
            if let selected { actions(for: selected) }
            Button { library.dismissReview() } label: { SymbolIcon(systemName: "xmark") }
                .buttonStyle(RemileToolStyle()).keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close comparison").remileHelp("Close comparison")
                .disabled(library.busy)
        }
        .padding(.horizontal, 20).padding(.vertical, RemileControl.rowSpacing)
        .foregroundStyle(RemileStyle.ink)
        .background(scheme == .light ? RemileStyle.sidebar : RemileStyle.editorBar)
    }

    @ViewBuilder private func actions(for file: OverleafGit.Change) -> some View {
        if mode == .combined {
            RemileCommandMenu(title: "Apply combined changes", commands: combinedActions) {
                Text("Apply combined changes")
            }
            .fixedSize()
            .disabled(unresolved || applyingDisabled)
        } else if mode == .conflicts {
            Button("Preview combined") { mode = .combined }
                .buttonStyle(RemileActionStyle(emphasis: .primary))
                .disabled(needsChoice(file) || library.busy)
        } else if let version = versions[file.path], file.versionsDiffer {
            let title = version == .local
                ? (file.localExists ? "Publish This Mac version to Overleaf" : "Remove file from Overleaf")
                : (file.remoteExists ? "Apply Overleaf version to this Mac" : "Remove file from this Mac")
            Button(title) {
                Task { await library.applyVersion(version, path: file.path, reload: reload) }
            }
            .buttonStyle(RemileActionStyle(emphasis: .primary))
            .remileHelp("Applies to \(file.path)")
            .disabled(applyingDisabled)
        }
    }

    private var combinedActions: [RemileMenuCommand] {
        var items: [RemileMenuCommand] = [.init(title: "Update this Mac") { finishCombined(publish: false) }]
        if review.localChanges {
            items.append(.init(title: "Publish to Overleaf") { finishCombined(publish: true) })
        }
        return items
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: RemileControl.spacing) {
            Text("Changed files · \(review.changes.count)").font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(review.changes) { change in
                        Button {
                            path = change.path
                            if change.conflictPlan != nil && needsChoice(change) { mode = .conflicts }
                            else if mode == .conflicts || (mode == .combined && needsChoice(change)) { mode = .compare }
                        } label: {
                            HStack {
                                Text(change.path).lineLimit(2)
                                Spacer()
                                if needsChoice(change) {
                                    SymbolIcon(systemName: "exclamationmark.circle").foregroundStyle(RemileStyle.warning)
                                        .accessibilityLabel("Choose a version for this file")
                                }
                            }
                            .padding(RemileControl.spacing)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(selected?.path == change.path ? RemileStyle.accent.opacity(0.14) : .clear,
                                        in: RoundedRectangle(cornerRadius: RemileRadius.control))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected?.path == change.path ? .isSelected : [])
                    }
                }
            }
        }
        .padding(.horizontal, RemileControl.rowSpacing).padding(.top, 16)
        .foregroundStyle(RemileStyle.ink)
        .background(RemileStyle.sidebar)
    }

    private func comparison(for file: OverleafGit.Change) -> some View {
        VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
            HStack(spacing: RemileControl.rowSpacing) {
                Text(file.path).font(RemileType.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                if mode == .compare && !file.conflict {
                    ViewThatFits(in: .horizontal) {
                        Text(file.versionsDiffer ? "Choose a version for this file" : "Both versions match")
                            .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                            .fixedSize()
                        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                    }
                }
                if mode == .compare, let rows, rows.changeStarts.count > 1 {
                    changeNavigation(count: rows.changeStarts.count)
                }
                RemileSegmentedControl(title: "Preview", selection: $mode,
                                       options: file.conflictPlan == nil ? [.compare, .combined] : Mode.allCases,
                                       label: { $0.rawValue })
                    .frame(width: file.conflictPlan == nil ? 174 : 270)
            }
            if mode == .conflicts, let plan = file.conflictPlan {
                OverleafConflictChoices(plan: plan, wholeFile: versions[file.path], choices: Binding(
                    get: { hunks[file.path] ?? [:] },
                    set: { versions[file.path] = nil; hunks[file.path] = $0 }
                )).id(file.path).disabled(library.busy)
            } else if mode == .compare {
                if file.conflict, versions[file.path] == nil {
                    Text(file.conflictPlan == nil ? "Choose the version to keep." : "Choosing a whole file replaces your choices in Conflicts.")
                        .font(RemileType.caption).foregroundStyle(RemileStyle.warning)
                }
                ComparisonColumns(localExists: file.localExists, remoteExists: file.remoteExists, version: versions[file.path],
                                  choose: file.versionsDiffer && !library.busy ? { hunks[file.path] = nil; versions[file.path] = $0 } : nil,
                                  comparison: rows, changeIndex: changeIndex)
                    .id(review.id.uuidString + "/" + file.path)
            } else {
                if unresolved {
                    Text("Resolve all conflicts before applying changes.")
                        .font(RemileType.caption).foregroundStyle(RemileStyle.warning)
                }
                if needsChoice(file) {
                    Spacer()
                } else {
                    let contents = file.conflictPlan?.resolved(hunks[file.path] ?? [:])
                        ?? (file.conflict ? (versions[file.path] == .local ? file.local : file.remote) : file.result)
                    let start = OverleafComparisonExcerpt.firstLine(local: file.local, remote: file.remote)
                    sourceColumn("Combined", excerpt: .init(contents, startingAt: start), theme: theme)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(RemileStyle.ink)
        .task(id: review.id.uuidString + "/" + file.path) {
            rows = nil
            changeIndex = 0
            let local = file.local, remote = file.remote
            let worker = Task.detached(priority: .userInitiated) { OverleafComparisonRows(local: local, remote: remote) }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            if !Task.isCancelled { rows = result }
        }
    }

    private func changeNavigation(count: Int) -> some View {
        let position = "Change \(changeIndex + 1) of \(count)"
        return HStack(spacing: 0) {
            Button { changeIndex -= 1 } label: { SymbolIcon(systemName: "chevron.up") }
                .disabled(changeIndex == 0).remileHelp("Previous change").accessibilityLabel("Previous change")
                .accessibilityValue(position)
            Button { changeIndex += 1 } label: { SymbolIcon(systemName: "chevron.down") }
                .disabled(changeIndex + 1 >= count).remileHelp("Next change").accessibilityLabel("Next change")
                .accessibilityValue(position)
        }.buttonStyle(RemileToolStyle()).fixedSize()
    }

    private func finishCombined(publish: Bool) {
        let choices = versions.mapValues { $0 == .local }
        Task { await library.finish(choices: choices, hunks: hunks, publish: publish, reload: reload) }
    }
}

struct OverleafConflictChoices: View {
    @Environment(\.workspaceVisualTheme) private var theme
    let plan: OverleafConflictPlan
    var wholeFile: OverleafGit.ReviewVersion?
    @Binding var choices: [Int: OverleafGit.ReviewVersion]

    var body: some View {
        VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
            if let wholeFile {
                Text("Using the entire \(wholeFile == .local ? "This Mac" : "Overleaf") version. Pick a section to start combining edits.")
                    .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
            } else {
                Text("\(choices.count) of \(plan.hunks.count) resolved · Other edits kept")
                    .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
                    ForEach(plan.hunks) { hunk in
                        WorkspaceRule()
                        HStack(spacing: RemileControl.rowSpacing) {
                            Text("Conflict \(hunk.id + 1)").font(RemileType.callout.weight(.semibold))
                            Text(verbatim: hunk.context).font(.system(.caption, design: .monospaced))
                                .lineLimit(1).truncationMode(.middle).foregroundStyle(theme.secondaryInk)
                        }
                        HStack(alignment: .top, spacing: RemileControl.rowSpacing) {
                            side("This Mac", hunk.local, hunk.id, .local)
                            side("Overleaf", hunk.remote, hunk.id, .overleaf)
                        }
                    }
                }.scrollContentGutter()
            }
        }
    }

    private func side(_ title: String, _ text: String, _ id: Int, _ version: OverleafGit.ReviewVersion) -> some View {
        let selected = choices[id] == version
        return Button { choices[id] = version } label: {
            VStack(alignment: .leading, spacing: RemileControl.spacing) {
                HStack(spacing: RemileControl.spacing) {
                    SymbolIcon(systemName: selected ? "checkmark.circle" : "circle")
                    Text(title).font(RemileType.callout.weight(.semibold))
                }.foregroundStyle(selected ? theme.accent : theme.secondaryInk)
                Text(verbatim: text.isEmpty ? "Remove lines" : String(text.dropLast()))
                    .font(.system(.body, design: .monospaced)).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(RemileControl.rowSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? theme.accent.opacity(0.09) : theme.pane,
                        in: RoundedRectangle(cornerRadius: theme.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(selected ? theme.accent : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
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
    let changeStarts: [Row.ID]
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
        changeStarts = aligned.indices.compactMap { index in
            aligned[index].changed && (index == 0 || !aligned[index - 1].changed) ? aligned[index].id : nil
        }
        hasMore = ours.hasMore || theirs.hasMore
    }
}

private struct ComparisonColumns: View {
    @Environment(\.workspaceVisualTheme) private var visualTheme
    let localExists: Bool
    let remoteExists: Bool
    let version: OverleafGit.ReviewVersion?
    let choose: ((OverleafGit.ReviewVersion) -> Void)?
    @Environment(\.colorScheme) private var scheme
    let comparison: OverleafComparisonRows?
    let changeIndex: Int

    var body: some View {
        GeometryReader { viewport in
            let inset = ScrollContentSpacing.gutter
            let gap = RemileControl.spacing * 2
            let cardWidth = max(0, (viewport.size.width - gap) / 2)
            let lineWidth = max(0, cardWidth - inset * 2)
            let lineGap = gap + inset * 2
            let card = RoundedRectangle(cornerRadius: visualTheme.cardRadius)
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: gap) {
                    cardTitle(.local, width: cardWidth)
                    cardTitle(.overleaf, width: cardWidth)
                }

                if let comparison {
                    ScrollViewReader { reader in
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
                                    .id(row.id)
                                }
                                if comparison.hasMore {
                                    Text("Preview shows up to 2,000 lines per version").foregroundStyle(.secondary)
                                }
                            }
                            .font(.system(size: 12, design: .monospaced))
                            .padding(.horizontal, inset)
                            .padding(.vertical, RemileControl.spacing)
                        }
                        .onChange(of: changeIndex, initial: true) { _, index in
                            if comparison.changeStarts.indices.contains(index) {
                                reader.scrollTo(comparison.changeStarts[index], anchor: .center)
                            }
                        }
                    }
                } else {
                    RemileProgress().controlSize(.small)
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

        }

    }

    private func cardTitle(_ candidate: OverleafGit.ReviewVersion, width: CGFloat) -> some View {
        let selected = candidate == version
        let label = SymbolLabel(candidate == .local ? "This Mac" : "Overleaf",
                                systemImage: candidate == .local ? "laptopcomputer" : "icloud")
            .font(RemileType.callout.weight(.semibold))
            .foregroundStyle(selected ? RemileStyle.accent : RemileStyle.ink)
            .padding(.horizontal, RemileControl.rowSpacing)
            .frame(minWidth: 124, minHeight: RemileControl.toolHit)
            .background(selected ? RemileStyle.accent.opacity(0.13) : RemileStyle.editorBar,
                        in: RoundedRectangle(cornerRadius: RemileRadius.control))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: RemileRadius.control)
                        .strokeBorder(RemileStyle.accent.opacity(0.75))
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        return VStack(spacing: 4) {
            if let choose {
                Button { choose(candidate) } label: { label }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
            } else {
                label.accessibilityAddTraits(.isHeader)
            }
            if candidate == .local ? !localExists : !remoteExists {
                Text("File absent").font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
            }
        }
        .frame(width: width)
        .padding(.top, RemileControl.spacing)
    }

    private func rowTint(_ line: OverleafComparisonRows.Line?, color: Color, width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(line == nil ? .clear : color.opacity(scheme == .light ? 0.13 : 0.19))
            .frame(width: width)
    }

    private func line(_ value: OverleafComparisonRows.Line?, width: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: RemileControl.spacing) {
            if let value {
                Text(verbatim: String(value.number))
                    .foregroundStyle(RemileStyle.secondaryInk).frame(width: 40, alignment: .trailing)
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

private func sourceColumn(_ title: String, excerpt: OverleafComparisonExcerpt, theme: WorkspaceVisualTheme) -> some View {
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
        }.background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: theme.controlRadius))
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
