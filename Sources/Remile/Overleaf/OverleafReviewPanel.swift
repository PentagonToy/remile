import SwiftUI
import UniformTypeIdentifiers

struct OverleafReviewPanel: View {
    @ObservedObject var project: TeXProject
    let connection: OverleafConnection
    var archiveRead: (OverleafThreadArchive) -> Void
    @ObservedObject private var reply: OverleafReplyDraft
    @ObservedObject private var network = NetworkAccessState.shared
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.openURL) private var openURL
    @StateObject private var state = ReviewState()
    @AppStorage(OverleafReviewAccess.key) private var reviewEnabled = false

    init(project: TeXProject, connection: OverleafConnection, archiveRead: @escaping (OverleafThreadArchive) -> Void = { _ in }) {
        self.project = project
        self.connection = connection
        self.archiveRead = archiveRead
        _reply = ObservedObject(wrappedValue: project.overleafReply)
    }

    private enum Section: String, CaseIterable {
        case comments = "Comments", changes = "Changes"
    }

    private enum Scope: String, CaseIterable {
        case project = "Project", file = "Current file"
    }

    private final class ReviewState: ObservableObject {
        @Published var snapshot: OverleafReviewSnapshot? {
            didSet {
                reviewers = snapshot?.reviewers ?? []
                if !reviewer.isEmpty && !reviewers.contains(reviewer) { reviewer = "" }
            }
        }
        private(set) var reviewers: [String] = []
        @Published var reviewer = ""
        @Published var busy = false
        @Published var applying = false
        var operation: Task<Void, Never>?
        @Published var failure: String?
        @Published var tab = Section.comments
        @Published var scope = Scope.project
        @Published var resolved = false
        @Published var refreshID = UUID()
        @Published var signIn = false
        @Published var needsSignIn = false
        @Published var selected: String?
    }
    var body: some View {
        Group {
            if reviewEnabled {
                content
            } else {
                VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
                    Text("Overleaf review").font(RemileType.callout.weight(.semibold))
                    Text("Read comments and reply to collaborators on Overleaf.")
                        .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: RemileControl.spacing) {
                        Button("Enable review") { reviewEnabled = true }
                            .buttonStyle(RemileActionStyle(emphasis: .primary))
                        ExternalLink("Terms", destination: URL(string: "https://www.overleaf.com/legal")!)
                            .font(RemileType.caption).foregroundStyle(RemileStyle.accent)
                            .accessibilityLabel("Overleaf terms")
                    }
                }.padding(RemileControl.rowSpacing)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(theme.pane)
            }
        }.onChange(of: reviewEnabled) { _, enabled in
            if !enabled {
                state.operation?.cancel()
                state.snapshot = nil
                project.overleafReview = nil
            }
        }
    }
    private var snapshot: OverleafReviewSnapshot? { state.snapshot ?? project.overleafReview }
    private var loadingFirstSnapshot: Bool { state.busy && !network.offline && snapshot == nil }
    private var refreshingSnapshot: Bool { state.busy && !network.offline && snapshot != nil }

    private var content: some View {
        VStack(spacing: 0) {
            reviewHeader
            if let status = state.failure ?? state.snapshot?.warning {
                Text(status).font(RemileType.caption)
                    .foregroundStyle(state.failure == nil ? RemileStyle.secondaryInk : RemileStyle.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            if state.needsSignIn { Button("Connect Overleaf") { state.signIn = true }.padding(8) }
            if loadingFirstSnapshot {
                PreferenceProgress("Loading review…").frame(maxHeight: .infinity)
            } else {
                reviewEntries
            }
        }
        .background(theme.pane)
        .onDisappear { state.operation?.cancel() }
        .task(id: state.refreshID) {
            if state.snapshot == nil { state.snapshot = project.overleafReview }
            await refresh()
        }
        .onChange(of: network.offline) { _, offline in
            if !offline { state.refreshID = UUID() }
        }
        .remileSheet(isPresented: $state.signIn, onDismiss: { state.refreshID = UUID() }) {
            OverleafSignIn(profile: connection.profileID, projectID: connection.projectID) { state.signIn = false }
        }
    }

    private var reviewEntries: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let snapshot = snapshot?.filtered(by: state.reviewer, keeping: reply.thread) {
                        if state.tab == .comments { comments(snapshot) }
                        else { changes(snapshot) }
                    } else {
                        empty("Review unavailable")
                    }
                }.padding(10).scrollContentGutter()
            }.onChange(of: reply.thread) { _, thread in
                if thread != nil { DispatchQueue.main.async { proxy.scrollTo("reply-composer", anchor: .bottom) } }
            }
        }
    }

    private var reviewHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                reviewTitleRow(compact: false)
                reviewTitleRow(compact: true)
            }
            scopeSelector
            HStack(spacing: RemileControl.spacing) {
                if state.reviewers.count > 1 {
                    RemileMenuPicker(title: "Reviewer", value: state.reviewer.isEmpty ? "All reviewers" : state.reviewer,
                                     selection: $state.reviewer, options: [""] + state.reviewers,
                                     label: { $0.isEmpty ? "All reviewers" : $0 })
                    Spacer(minLength: 0)
                }
                if state.tab == .comments {
                    Toggle("Resolved", isOn: $state.resolved).toggleStyle(RemileCheckboxStyle())
                        .fixedSize().accessibilityLabel("Show resolved comments")
                }
            }
        }.padding(.horizontal, DocumentTabMetrics.inset)
            .padding(.bottom, RemileControl.spacing)
            .background(theme.pane)
            .overlay(alignment: .bottom) { WorkspaceRule() }
    }

    private func reviewTitleRow(compact: Bool) -> some View {
        HStack(spacing: 0) {
            reviewTabs.fixedSize()
            Spacer(minLength: RemileControl.spacing / 2)
            reviewActions(showStatus: true, hideOfflineRefresh: compact).fixedSize()
        }
    }

    private var reviewTabs: some View {
        WorkspaceTabs(title: "Review entries", selection: $state.tab, options: Section.allCases,
                      height: RemileControl.toolHit, label: \.rawValue)
    }

    private var scopeSelector: some View {
        RemileSegmentedControl(title: "Review scope", selection: $state.scope,
                               options: Scope.allCases, label: \.rawValue)
            .frame(maxWidth: .infinity)
    }

    private var offlineStatus: some View {
        Text("Offline").font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk)
    }

    private func reviewActions(showStatus: Bool, hideOfflineRefresh: Bool = false) -> some View {
        HStack(spacing: 0) {
            if showStatus && network.offline { offlineStatus }
            if !hideOfflineRefresh || !network.offline {
                Button { state.refreshID = UUID() } label: {
                    if refreshingSnapshot { RemileProgress().controlSize(.small) }
                    else { SymbolIcon(systemName: "arrow.clockwise", pointSize: 15) }
                }.disabled(state.busy || state.applying || reply.sending || network.offline)
                    .remileHelp("Refresh review").accessibilityLabel(refreshingSnapshot ? "Refreshing review" : "Refresh review")
            }
            let canExport = state.snapshot != nil && !state.busy && !state.applying
            RemileCommandMenu(title: "Review actions", iconOnly: true, commands: [
                .init(title: "Open in Overleaf", enabled: !network.offline) {
                    if !network.offline { openURL(connection.webURL) }
                },
                .init(title: "Disable review connection", enabled: !state.applying && !reply.sending) { reviewEnabled = false },
                .init(title: state.reviewer.isEmpty ? "Export as Markdown…" : "Export reviewer as Markdown…", enabled: canExport, startsGroup: true) { export(json: false) },
                .init(title: state.reviewer.isEmpty ? "Export as JSON…" : "Export reviewer as JSON…", enabled: canExport) { export(json: true) },
                .init(title: "Full review with sources…", enabled: canExport, action: exportPackage)
            ]) { SymbolIcon(systemName: "ellipsis", pointSize: 15) }
                .remileHelp("Review actions")
        }.buttonStyle(RemileToolStyle())
    }

    @ViewBuilder private func comments(_ snapshot: OverleafReviewSnapshot) -> some View {
        let threads = snapshot.archive.threads.filter {
            $0.id == reply.thread || ((state.resolved || !$0.resolved) && inScope(snapshot.anchors[$0.id]))
        }
        if threads.isEmpty { empty(state.resolved ? "No comments" : "No open comments") }
        ForEach(threads) { thread in
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    if let anchor = snapshot.anchors[thread.id] {
                        location(anchor, highlight: .comment, selection: "thread:" + thread.id)
                    } else { Text("Project comment").foregroundStyle(RemileStyle.secondaryInk) }
                    Spacer(minLength: 0)
                    if thread.resolved { Text("Resolved").foregroundStyle(RemileStyle.secondaryInk).fixedSize() }
                }.font(RemileType.small).padding(.bottom, 8)
                ForEach(thread.messages) { message in
                    if message.id != thread.messages.first?.id { WorkspaceRule().padding(.vertical, 7) }
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(message.author).font(RemileType.caption.weight(.semibold))
                            Spacer(minLength: 4)
                            if let timestamp = message.timestamp { date(timestamp).font(RemileType.small) }
                        }
                        Text(message.text).font(RemileType.callout).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }.padding(.leading, message.id == thread.messages.first?.id ? 0 : 11)
                }
                if reply.thread == thread.id {
                    WorkspaceRule().padding(.top, 8)
                    replyComposer(thread)
                        .padding(.horizontal, -12).padding(.bottom, -12).id("reply-composer")
                } else if !thread.resolved && !thread.messages.isEmpty {
                    HStack {
                    Button("Reply") { reply.begin(thread.id) }
                        .buttonStyle(RemileActionStyle(emphasis: .quiet)).padding(.top, 6)
                        .disabled(reply.thread != nil || network.offline)
                        .remileHelp(network.offline ? "Go online to reply" : "Reply to this Overleaf thread")
                        Spacer(minLength: 0)
                        if reply.sentThread == thread.id {
                            Text("Reply sent").font(RemileType.small).foregroundStyle(RemileStyle.success)
                        }
                    }
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(state.selected == "thread:" + thread.id ? theme.accent.opacity(0.13) : Color.clear)
            if thread.id != threads.last?.id { WorkspaceRule(subdued: true) }
        }
        if let id = reply.thread, !threads.contains(where: { $0.id == id }) {
            ReviewComposer(title: "Unsent reply", context: "This thread is no longer available.", submitTitle: "Send reply",
                           draft: $reply.text, unavailable: "The draft is still available to copy.",
                           cancel: reply.discard, submit: {}) { EmptyView() }
                .id("reply-composer")
        }
    }

    private func replyComposer(_ thread: OverleafThreadArchive.Thread) -> some View {
        let unavailable = network.offline ? "Go online to send this reply."
            : state.applying ? "Wait for the change to finish." : thread.resolved ? "This thread has been resolved."
            : reply.deliveryUnconfirmed ? "Check delivery in Overleaf." : nil
        return ReviewComposer(title: "Reply in thread", context: "Visible to Overleaf collaborators", submitTitle: "Send reply",
                              draft: $reply.text, submitting: reply.sending, unavailable: unavailable, problem: reply.problem,
                              cancel: reply.discard, submit: {
            reply.send(connection) { archive in
                guard reviewEnabled, var snapshot = project.overleafReview else { return }
                let order = Dictionary(uniqueKeysWithValues: snapshot.archive.threads.enumerated().map { ($1.id, $0) })
                snapshot.archive = archive
                snapshot.archive.threads.sort { (order[$0.id] ?? .max) < (order[$1.id] ?? .max) }
                state.snapshot = snapshot
                project.overleafReview = snapshot
                archiveRead(snapshot.archive)
            }
        }) {
            if reply.deliveryUnconfirmed {
                ExternalLink("Check thread in Overleaf", destination: connection.webURL)
                    .font(RemileType.caption)
            }
        }.background(theme.toolbar)
    }

    @ViewBuilder private func changes(_ snapshot: OverleafReviewSnapshot) -> some View {
        let changes = snapshot.changes.filter { inScope($0.anchor) }
        if changes.isEmpty { empty(snapshot.warning == nil ? "No tracked changes" : "Changes unavailable") }
        ForEach(changes) { change in
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    SymbolLabel(change.insertion ? "Added" : "Deleted", systemImage: change.insertion ? "plus" : "minus")
                        .foregroundStyle(change.insertion ? RemileStyle.success : RemileStyle.warning)
                    Spacer(minLength: 0)
                    OverleafReviewDecisionButtons(changeID: change.id, disabledReason: disabledReason(change)) { decide(change, accept: $0) }
                }
                location(change.anchor, highlight: .change, selection: "change:" + change.id)
                Text(change.text).textSelection(.enabled)
                    .strikethrough(!change.insertion, color: RemileStyle.deletion)
                HStack {
                    if let author = change.author { Text(author).fontWeight(.semibold) }
                    if let timestamp = change.timestamp { date(timestamp) }
                }.foregroundStyle(RemileStyle.secondaryInk)
            }.font(RemileType.caption).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.canvas, in: RoundedRectangle(cornerRadius: theme.controlRadius))
                .overlay(selectionBorder("change:" + change.id))
        }
    }

    private func inScope(_ anchor: OverleafReviewSnapshot.Anchor?) -> Bool {
        state.scope == .project || anchor?.file == project.selected
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
    }
    @ViewBuilder private func date(_ value: String) -> some View {
        if let date = OverleafReviewSnapshot.date(value) {
            Text(date, format: .dateTime.day().month(.abbreviated).hour().minute()).foregroundStyle(
                RemileStyle.secondaryInk)
        }
    }
    private func selectionBorder(_ id: String) -> some View {
        RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(
            state.selected == id ? RemileStyle.accent : RemileStyle.ink.opacity(0.16), lineWidth: 1
        ).allowsHitTesting(false)
    }
    private func disabledReason(_ change: OverleafReviewSnapshot.Change) -> String? {
        if network.offline { return "Go online to review changes." }
        if reply.sending { return "Wait for the reply to send." }
        if state.applying { return "Updating the change…" }
        if state.busy { return "Refreshing review…" }
        if !change.singleRange { return "Review this grouped change in Overleaf." }
        if project.compiling { return "Wait for compilation to finish." }
        if project.dirty || project.liveWorkspace.pendingDocumentCount > 0 { return "Wait for saved changes to sync." }
        if !project.canReviewChanges { return "Finish syncing, then refresh review." }
        if change.anchor.location(in: project.buffers) == nil { return "Refresh review to match the current source." }
        return nil
    }
    private func location(
        _ anchor: OverleafReviewSnapshot.Anchor, highlight: TeXProject.SourceJump.Highlight, selection: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                navigate(anchor, highlight: highlight, selection: selection)
            } label: {
                Text(anchor.file).multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain).foregroundStyle(RemileStyle.accent)
            .disabled(anchor.location(in: project.buffers) == nil)
            .remileHelp(
                anchor.location(in: project.buffers) == nil
                    ? "Available after synchronisation and review refresh" : "Show in source")
        }
    }
    private func navigate(
        _ anchor: OverleafReviewSnapshot.Anchor, highlight: TeXProject.SourceJump.Highlight, selection: String
    ) {
        state.selected = selection
        guard let target = anchor.location(in: project.buffers) else { return }
        project.visit(.init(location: target, highlight: highlight))
    }
    private func export(json: Bool) {
        guard let snapshot = state.snapshot?.filtered(by: state.reviewer) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = json ? [.json] : [.remileMarkdown]
        panel.nameFieldStringValue =
            connection.name.replacingOccurrences(of: "/", with: "-") + " review." + (json ? "json" : "md")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try snapshot.export(json: json).write(to: url, options: .atomic) } catch {
            state.failure = error.localizedDescription
        }
    }
    private func exportPackage() {
        guard let snapshot = state.snapshot else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.title = "Export review and text sources"
        panel.nameFieldStringValue = connection.name.replacingOccurrences(of: "/", with: "-") + " review.zip"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let sources = project.buffers
        state.busy = true
        Task { @MainActor in
            defer { state.busy = false }
            do {
                try await Task.detached(priority: .utility) {
                    try OverleafReviewPackage.write(snapshot, sources: sources, to: url, replacing: true)
                }.value
            } catch { state.failure = error.localizedDescription }
        }
    }
    private func decide(_ change: OverleafReviewSnapshot.Change, accept: Bool) {
        guard !state.applying, let operation = project.decideReviewChange else { return }
        state.applying = true
        state.failure = nil
        state.operation = Task { @MainActor in
            defer {
                state.applying = false
                state.operation = nil
            }
            do {
                try await operation(change, accept)
                await refresh()
            } catch is CancellationError {} catch {
                let message = error.localizedDescription
                await refresh()
                state.failure = message
            }
        }
    }
    private func refresh() async {
        guard !network.offline else { return }
        state.busy = true
        state.failure = nil
        state.needsSignIn = false
        defer { state.busy = false }
        do {
            let snapshot = try await OverleafReviewService.read(
                connection, paths: project.treeFiles, main: project.main, sources: project.buffers)
            guard !Task.isCancelled else { return }
            archiveRead(snapshot.archive)
            state.snapshot = snapshot
            project.overleafReview = snapshot
            reply.reconcile(snapshot.archive)
            state.needsSignIn = snapshot.needsConnection
        } catch is CancellationError {} catch {
            if !Task.isCancelled {
                state.failure = error.localizedDescription
                state.needsSignIn = (error as? OverleafWebClient.Failure)?.needsConnection == true
            }
        }
    }
}

struct OverleafReviewDecisionButtons: View {
    let changeID: String
    var disabledReason: String? = nil
    let decide: (Bool) -> Void
    var body: some View {
        HStack(spacing: RemileControl.spacing) {
            Button {
                decide(true)
            } label: {
                SymbolIcon(systemName: "checkmark")
            }
            .accessibilityLabel("Accept change")
            .accessibilityIdentifier("overleaf.accept." + changeID)
            .remileHelp(disabledReason ?? "Accept · keep this change in Overleaf")
            Button {
                decide(false)
            } label: {
                SymbolIcon(systemName: "xmark")
            }
            .accessibilityLabel("Reject change")
            .accessibilityIdentifier("overleaf.reject." + changeID)
            .remileHelp(disabledReason ?? "Reject · restore the source before this change")
        }.buttonStyle(RemileToolStyle()).foregroundStyle(RemileStyle.accent).disabled(disabledReason != nil)
    }
}
