import SwiftUI

struct EditorToolsPanel: View {
    @ObservedObject var project: TeXProject
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.undoManager) private var windowUndoManager
    private let availableSize: CGSize
    private let sourceUndoManager: () -> UndoManager?
    private let dismiss: () -> Void
    @AppStorage("editor.focusMode") private var focus = false
    @State private var section: Section
    @State private var proposal: Proposal?
    @State private var pendingBibliography: BibliographyRequest?
    @State private var message: String?
    @State private var pendingUsage: UsageRequest?
    @State private var usageTask: Task<Void, Never>?
    @State private var usageProposal: UsageProposal?
    @State private var citations: CitationReview?
    @State private var showMatches = false

    init(project: TeXProject, tool: Tool = .focus, availableSize: CGSize,
         sourceUndoManager: @escaping () -> UndoManager? = { nil }, dismiss: @escaping () -> Void) {
        self.project = project
        self.availableSize = availableSize
        self.sourceUndoManager = sourceUndoManager
        self.dismiss = dismiss
        _section = State(initialValue: tool.section)
    }

    private var bibliographyTool: Tool {
        TeXSourceTools.hasEmbeddedBibliography(project.buffers[project.main] ?? "") ? .restore : .bibliography
    }

    fileprivate enum Section: String, CaseIterable {
        case write = "Write", references = "References", submit = "Submit"
    }

    var body: some View {
        let width = RemileDialogSize.management.width(in: availableSize.width)
        let height = RemileDialogSize.management.height(384, in: availableSize.height)
        VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle("Writing tools")
                    .frame(maxWidth: .infinity, minHeight: RemileControl.height, alignment: .leading)
            }
            if let proposal { review(proposal) }
            else if let usageProposal { reviewUsage(usageProposal) }
            else if let citations { reviewCitations(citations) }
            else { tools }
            footer.background(theme.toolbar)
        }
        .frame(width: width, height: height)
        .font(theme.controlFont).foregroundStyle(theme.ink).tint(theme.accent)
        .background(theme.canvas)
        .onExitCommand {
            if proposal != nil { proposal = nil; message = nil }
            else if usageProposal != nil { usageProposal = nil; message = nil }
            else if citations != nil { citations = nil }
            else { dismiss() }
        }
        .onChange(of: section) { message = nil }
        .onChange(of: project.compiling) { _, compiling in
            if !compiling { finishBibliography(); finishUsage() }
        }
        .onDisappear { usageTask?.cancel() }
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: 0) {
            categories
                .disabled(pendingBibliography != nil || pendingUsage != nil || usageTask != nil)
            WorkspaceRule(subdued: true).padding(.top, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch section {
                    case .write:
                        actionRow(.focus)
                        WorkspaceRule(subdued: true)
                        actionRow(.notes)
                        WorkspaceRule(subdued: true)
                        actionRow(.unusedAcronyms)
                    case .references:
                        actionRow(.checkCitations)
                        WorkspaceRule(subdued: true)
                        actionRow(.unusedReferences)
                        WorkspaceRule(subdued: true)
                        actionRow(bibliographyTool)
                    case .submit:
                        submissionRow
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    .padding(.trailing, ScrollContentSpacing.gutter)
            }.scrollBounceBehavior(.basedOnSize)
        }.padding([.horizontal, .top], RemileDialogSize.margin)
    }

    private var categories: some View {
        ViewThatFits(in: .horizontal) {
            RemileSegmentedControl(title: "Writing tool categories", selection: $section,
                                   options: Section.allCases, label: \.rawValue)
                .frame(minWidth: 330)
            VStack(spacing: 4) {
                ForEach(Section.allCases, id: \.self) { option in
                    Button { section = option } label: {
                        HStack {
                            Text(option.rawValue)
                            Spacer(minLength: RemileControl.spacing)
                            if section == option {
                                SymbolIcon(systemName: "checkmark", slot: RemileSymbol.detailSize, pointSize: 10)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .buttonStyle(PreferenceChoiceStyle(selected: section == option))
                    .accessibilityAddTraits(section == option ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Writing tool categories")
        }
    }

    private func actionRow(_ tool: Tool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
                toolDescription(tool).frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)
                toolAction(tool).fixedSize()
            }
            VStack(alignment: .leading, spacing: RemileControl.spacing) {
                toolDescription(tool)
                toolAction(tool).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }.padding(.vertical, 12)
    }

    private func toolDescription(_ tool: Tool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(tool.label).font(theme.controlFont.weight(.semibold))
            Text(tool.detail).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func toolAction(_ tool: Tool) -> some View {
        if tool == .focus {
            Toggle("Focus paragraph", isOn: $focus).toggleStyle(RemileSwitchStyle(showsLabel: false))
        } else {
            Button {
                switch tool {
                case .notes: prepareNotes()
                case .bibliography: prepareBibliography()
                case .restore: prepareRestore()
                case .checkCitations: prepareUsage(.references, checkCitations: true)
                case .unusedReferences: prepareUsage(.references)
                case .unusedAcronyms: prepareUsage(.acronyms)
                case .focus: break
                }
            } label: {
                actionLabel(tool == .checkCitations ? "Check…" : "Review…")
            }
            .buttonStyle(RemileActionStyle())
            .accessibilityLabel(tool == .checkCitations ? "Check citations" : "Review \(tool.label)")
            .disabled(project.overleafEditingLocked || project.compiling || pendingBibliography != nil || pendingUsage != nil || usageTask != nil)
        }
    }

    private var submissionRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                submissionDescription.frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)
                submissionAction.fixedSize()
            }
            VStack(alignment: .leading, spacing: RemileControl.spacing) {
                submissionDescription
                submissionAction.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }.padding(.vertical, 12)
    }

    private var submissionDescription: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Submission check").font(theme.controlFont.weight(.semibold))
            Text("Check the original, then try fixes on a copy before exporting or applying them.")
                .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func actionLabel(_ title: String) -> some View {
        Text(title).frame(minWidth: 60)
    }

    private var submissionAction: some View {
        Button {
            dismiss()
            project.compareSubmission()
        } label: {
            actionLabel("Check…")
        }.buttonStyle(RemileActionStyle()).disabled(project.compiling)
    }

    private func review(_ proposal: Proposal) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(proposal.title).font(theme.panelHeadingFont)
            Text(proposal.file).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                .truncationMode(.middle).lineLimit(1).remileHelp(proposal.file)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    sourcePreview("Before", proposal.before).frame(minWidth: 220)
                    sourcePreview("After", proposal.after).frame(minWidth: 220)
                }
                VStack(spacing: 12) {
                    sourcePreview("Before", proposal.before).frame(minHeight: 100)
                    sourcePreview("After", proposal.after).frame(minHeight: 100)
                }
            }
            if proposal.before.count > 150_000 || proposal.after.count > 150_000 {
                Text("Each preview shows at most the first 150,000 characters.")
                    .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
            }
            Text(proposal.bibliography == nil
                 ? "Undo restores the edit. Save writes your project."
                 : "Run Submission check before saving.")
                .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
        }.padding(RemileDialogSize.margin).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func sourcePreview(_ title: String, _ source: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(RemileType.caption.weight(.semibold)).foregroundStyle(theme.secondaryInk)
            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: String(source.prefix(150_000)))
                    .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    .fixedSize().frame(maxWidth: .infinity, alignment: .topLeading).padding(10)
            }
            .background(theme.pane)
            .overlay {
                if theme == .retro {
                    Rectangle().strokeBorder(theme.ink.opacity(0.25)).allowsHitTesting(false)
                }
            }
            .popFrame(theme == .pop, radius: theme.controlRadius)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private struct CitationReview {
        let items: [TeXCitationCheck.Finding]
        let sources: [String: TeXUsageReview.CitationSource]
        let snapshot: BibliographyRequest
    }

    private func sourceLink(_ location: TeXSync.SourceLocation, snapshot: BibliographyRequest) -> some View {
        Button {
            guard snapshot.matches(project) else { message = "The source changed. Check again."; return }
            guard project.isComposingSource?() != true else { return }
            dismiss()
            project.visit(.init(location: location))
        } label: {
            Text(verbatim: "\(location.file):\(location.line + 1)")
                .font(RemileType.caption).underline().lineLimit(1).truncationMode(.middle)
        }
        .buttonStyle(.plain)
        .remileHelp("Show \(location.file) at line \(location.line + 1)")
    }

    private func reviewCitations(_ review: CitationReview) -> some View {
        let items = review.items
        let warnings = items.prefix(while: \.warning)
        let matches = items.dropFirst(warnings.count)
        return VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
            Text("OpenAlex · \(items.count) cited · \(warnings.count) to review").font(theme.panelHeadingFont)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RemileControl.spacing) {
                    ForEach(warnings) { item in citationRow(item, review: review) }
                    if !matches.isEmpty {
                        DisclosureGroup("Matching references (\(matches.count))", isExpanded: $showMatches) {
                            ForEach(matches) { item in citationRow(item, review: review) }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).scrollContentGutter()
            }
        }.padding(RemileDialogSize.margin)
    }

    private func citationRow(_ item: TeXCitationCheck.Finding, review: CitationReview) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                Text(verbatim: item.id).font(theme.controlFont.weight(.semibold))
                Text(item.summary).foregroundStyle(item.warning ? RemileStyle.warning : theme.secondaryInk)
                if !item.evidence.isEmpty { Text(verbatim: item.evidence) }
                if !item.doi.isEmpty { Text(verbatim: item.doi).font(RemileType.caption).foregroundStyle(theme.secondaryInk) }
            }.textSelection(.enabled)
            if let source = review.sources[item.id] {
                HStack(spacing: RemileControl.rowSpacing) {
                    sourceLink(source.entry, snapshot: review.snapshot)
                    sourceLink(source.citation, snapshot: review.snapshot)
                }
            }
            WorkspaceRule()
        }.padding(.vertical, 4)
    }

    private func reviewUsage(_ proposal: UsageProposal) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(proposal.title).font(theme.panelHeadingFont)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(proposal.cleanup.spacingFiles, id: \.self) { path in
                        Text("Keep one blank line between entries · \(path)")
                        WorkspaceRule()
                    }
                    ForEach(proposal.cleanup.removals) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: item.key).font(.system(.callout, design: .monospaced).weight(.semibold))
                            if !item.detail.isEmpty {
                                Text(verbatim: item.detail).font(RemileType.control)
                            }
                            sourceLink(.init(file: item.file, line: item.line - 1), snapshot: proposal.request.snapshot)
                        }
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        WorkspaceRule()
                    }
                }.padding(.trailing, 10)
            }
            if proposal.cleanup.uncertain > 0 {
                Text("\(proposal.cleanup.uncertain) uncertain entries will be kept.")
                    .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
            }
            Text("Undo restores all changes.")
                .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
        }.padding(RemileDialogSize.margin).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var footer: some View {
        RemileActionBar {
            if pendingBibliography != nil {
                HStack(spacing: RemileControl.spacing) {
                    RemileProgress().controlSize(.small).accessibilityHidden(true)
                    Text("Compiling bibliography…").font(RemileType.caption)
                }
            } else if pendingUsage != nil || usageTask != nil {
                HStack(spacing: RemileControl.spacing) {
                    RemileProgress().controlSize(.small).accessibilityHidden(true)
                    Text(pendingUsage != nil ? "Compiling for review…" : "Reading usage records…").font(RemileType.caption)
                }
            } else if let message {
                Text(message).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } actions: {
            if let proposal {
                Button("Back") { self.proposal = nil; message = nil }.keyboardShortcut(.cancelAction)
                    .buttonStyle(RemileActionStyle())
                Button("Apply to editor") { apply(proposal) }
                    .buttonStyle(RemileActionStyle(emphasis: .primary)).keyboardShortcut(.defaultAction)
            } else if citations != nil {
                Button("Back") { citations = nil }.keyboardShortcut(.cancelAction).buttonStyle(RemileActionStyle())
            } else if let usageProposal {
                Button("Back") { self.usageProposal = nil; message = nil }.keyboardShortcut(.cancelAction)
                    .buttonStyle(RemileActionStyle())
                Button(usageProposal.cleanup.spacingFiles.isEmpty ? "Remove \(usageProposal.cleanup.removed)" : "Apply changes") { applyUsage(usageProposal) }
                    .buttonStyle(RemileActionStyle(emphasis: .primary))
                    .accessibilityLabel(usageProposal.title)
            } else {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    .buttonStyle(RemileActionStyle())
            }
        }
    }

    private func prepareNotes() {
        let file = project.selected
        guard let before = project.buffers[file] else { message = "Select a source file."; return }
        do {
            let edit = try TeXTools.prepare("strip-notes", project: project, file: file)
            guard edit.count > 0 else { message = "No author notes in this file."; return }
            let title = edit.count == 1 ? "Remove 1 author note" : "Remove \(edit.count) author notes"
            proposal = Proposal(file: file, before: before, after: edit.source, title: title, root: project.root)
            message = nil
        } catch { message = error.localizedDescription }
    }

    private func prepareBibliography() {
        let request = BibliographyRequest(root: project.root, main: project.main, buffers: project.buffers)
        pendingBibliography = request
        message = nil
        if project.build?.buffers != request.buffers || project.build?.main != request.main || project.compileFailed {
            project.compile()
        }
        if !project.compiling { finishBibliography() }
    }

    private func prepareRestore() {
        let file = project.main
        guard let before = project.buffers[file] else { return }
        do {
            let edit = try TeXTools.prepare("restore-bibliography", project: project, file: file)
            proposal = Proposal(file: file, before: before, after: edit.source, title: edit.title,
                                root: project.root, references: edit.references)
            message = nil
        } catch { message = error.localizedDescription }
    }

    private func finishBibliography() {
        guard let request = pendingBibliography else { return }
        pendingBibliography = nil
        guard request.matches(project) else { message = "The source changed. Review it again."; return }
        guard !project.compileFailed, let before = request.buffers[request.main] else {
            message = "Compile the current project successfully first."
            return
        }
        do {
            let edit = try TeXTools.prepare("embed-bibliography", project: project, file: request.main)
            proposal = Proposal(file: request.main, before: before, after: edit.source, title: edit.title,
                                root: request.root, bibliography: request)
        } catch { message = error.localizedDescription }
    }

    private func prepareUsage(_ kind: TeXUsageReview.Kind, checkCitations: Bool = false) {
        guard pendingUsage == nil, usageTask == nil, !project.compiling, !project.overleafEditingLocked else { return }
        let snapshot = BibliographyRequest(root: project.root, main: project.main, buffers: project.buffers)
        pendingUsage = UsageRequest(kind: kind, snapshot: snapshot, checkCitations: checkCitations)
        message = nil
        project.compile(scratch: true, usageReview: true)
        if !project.compiling { finishUsage() }
    }

    private func finishUsage() {
        guard let request = pendingUsage else { return }
        pendingUsage = nil
        guard request.snapshot.matches(project), project.outputCurrent, !project.compileFailed, !project.diagnosticsAreStale,
              let build = project.build else {
            message = "A successful full build of the current source is required."
            return
        }
        let revision = project.fileRevision
        let kind = request.kind
        usageTask = Task { @MainActor in
            defer { usageTask = nil }
            do {
                if request.checkCitations {
                    let (records, sources) = try await Task.detached(priority: .userInitiated) { try TeXUsageReview.citedRecords(build) }.value
                    try Task.checkCancellation()
                    guard !records.isEmpty else { message = "No cited bibliography entries found."; return }
                    guard request.snapshot.matches(project), project.fileRevision == revision else {
                        message = "The source changed. Check again."
                        return
                    }
                    let results = try await TeXCitationCheck.check(records)
                    try Task.checkCancellation()
                    guard request.snapshot.matches(project), project.fileRevision == revision, !project.compiling else {
                        message = "The source changed. Check again."
                        return
                    }
                    showMatches = false
                    citations = CitationReview(items: results, sources: sources, snapshot: request.snapshot)
                    return
                }
                let worker = Task.detached(priority: .userInitiated) { try TeXUsageReview.cleanup(kind, in: build) }
                let cleanup = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard request.snapshot.matches(project), project.fileRevision == revision, !project.compiling else {
                    message = "The source changed. Run the tool again."
                    return
                }
                guard !cleanup.files.isEmpty else {
                    message = cleanup.note ?? (cleanup.uncertain > 0
                        ? "No entries could be removed with confidence."
                        : "No unused entries found.")
                    return
                }
                usageProposal = UsageProposal(request: request, cleanup: cleanup, fileRevision: revision)
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    private func applyUsage(_ proposal: UsageProposal) {
        guard proposal.request.snapshot.matches(project), proposal.fileRevision == project.fileRevision,
              !project.compiling else {
            usageProposal = nil
            message = "The source changed. Review it again."
            return
        }
        guard let undo = sourceUndoManager() ?? windowUndoManager else {
            message = "Open a source file to enable Undo before removing entries."
            return
        }
        guard project.applyCleanup(proposal.cleanup.files, expected: proposal.request.snapshot.buffers,
                                   name: proposal.title, undo: undo) else {
            message = project.message
            return
        }
        dismiss()
    }

    private func apply(_ proposal: Proposal) {
        guard project.root == proposal.root, project.buffers[proposal.file] == proposal.before, !project.compiling,
              (proposal.references.isEmpty || proposal.file == project.main),
              proposal.bibliography?.matches(project) != false else {
            self.proposal = nil
            message = "The source changed. Review it again."
            return
        }
        do { try TeXTools.requireReferences(proposal.references, in: project) }
        catch { message = error.localizedDescription; return }
        if project.applyTool(file: proposal.file, before: proposal.before, after: proposal.after, name: proposal.title) {
            dismiss()
        } else { message = project.message }
    }
}

extension EditorToolsPanel {
    enum Tool: String, Identifiable {
        case focus = "Focus paragraph"
        case notes = "Remove author notes"
        case checkCitations = "Citation check"
        case bibliography = "Embed references"
        case restore = "Restore references"
        case unusedReferences = "Remove unused references"
        case unusedAcronyms = "Remove unused acronyms"

        var id: Self { self }
        fileprivate var section: Section {
            switch self {
            case .focus, .notes, .unusedAcronyms: .write
            case .checkCitations, .bibliography, .restore, .unusedReferences: .references
            }
        }
        var label: String {
            switch self {
            case .notes: "Remove notes"
            case .unusedReferences: "Unused references"
            case .unusedAcronyms: "Unused acronyms"
            default: rawValue
            }
        }
        var detail: String {
            switch self {
            case .focus: "Dim the text around the paragraph you are editing."
            case .notes: "Remove % notes from the current file. Keep TeX directives."
            case .checkCitations: "Verify cited DOIs and retractions with OpenAlex."
            case .bibliography: "Insert the bibliography into your source."
            case .restore: "Reconnect the original .bib files."
            case .unusedReferences: "Remove uncited entries and tidy spacing."
            case .unusedAcronyms: "Remove unused acronym definitions."
            }
        }
    }

    private struct UsageRequest {
        let kind: TeXUsageReview.Kind
        let snapshot: BibliographyRequest
        let checkCitations: Bool
    }

    private struct UsageProposal {
        let request: UsageRequest
        let cleanup: TeXUsageReview.Cleanup
        let fileRevision: Int

        var title: String {
            if cleanup.removed == 0 { return "Tidy bibliography spacing" }
            let noun = request.kind == .references ? "reference" : "acronym"
            return "Remove \(cleanup.removed) unused \(noun)\(cleanup.removed == 1 ? "" : "s")"
        }
    }

    private struct Proposal {
        let file: String
        let before: String
        let after: String
        let title: String
        let root: URL
        var bibliography: BibliographyRequest?
        var references: [String] = []
    }

    private struct BibliographyRequest {
        let root: URL
        let main: String
        let buffers: [String: String]

        @MainActor func matches(_ project: TeXProject) -> Bool {
            root == project.root && main == project.main && buffers == project.buffers
        }
    }

}
