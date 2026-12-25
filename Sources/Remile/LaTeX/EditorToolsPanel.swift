import SwiftUI

struct EditorToolsPanel: View {
    @ObservedObject var project: TeXProject
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.undoManager) private var windowUndoManager
    @FocusState private var focusedTool: Tool?
    private let availableSize: CGSize
    private let sourceUndoManager: () -> UndoManager?
    private let dismiss: () -> Void
    @AppStorage("editor.focusMode") private var focus = false
    @State private var selection: Tool
    @State private var proposal: Proposal?
    @State private var pendingBibliography: BibliographyRequest?
    @State private var message: String?
    @State private var pendingUsage: UsageRequest?
    @State private var usageTask: Task<Void, Never>?
    @State private var usageProposal: UsageProposal?

    init(project: TeXProject, tool: Tool = .focus, availableSize: CGSize,
         sourceUndoManager: @escaping () -> UndoManager? = { nil }, dismiss: @escaping () -> Void) {
        self.project = project
        self.availableSize = availableSize
        self.sourceUndoManager = sourceUndoManager
        self.dismiss = dismiss
        _selection = State(initialValue: tool)
    }

    private var bibliographyTool: Tool {
        TeXSourceTools.hasEmbeddedBibliography(project.buffers[project.main] ?? "") ? .restore : .bibliography
    }

    private var toolChoices: [Tool] { [.focus, .notes, bibliographyTool, .unusedReferences, .unusedAcronyms] }

    var body: some View {
        let width = min(560, max(1, availableSize.width - 32))
        let height = min(392, max(1, availableSize.height - 32))
        VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle("Writing tools")
                    .frame(maxWidth: .infinity, minHeight: RemileControl.height, alignment: .leading)
            }
            if let proposal { review(proposal) }
            else if let usageProposal { reviewUsage(usageProposal) }
            else { tools(sidebarWidth: min(224, width * 0.42)) }
            WorkspaceRule(emphasized: true)
            footer.background(theme.toolbar)
        }
        .frame(width: width, height: height)
        .font(theme.controlFont).foregroundStyle(theme.ink).tint(theme.accent)
        .background(theme.canvas)
        .onExitCommand(perform: dismiss)
        .onChange(of: selection) { message = nil }
        .onChange(of: bibliographyTool) { previous, current in
            if selection == previous { selection = current }
        }
        .onChange(of: project.compiling) { _, compiling in
            if !compiling { finishBibliography(); finishUsage() }
        }
        .onDisappear { usageTask?.cancel() }
    }

    private func tools(sidebarWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(toolChoices) { tool in toolButton(tool) }
                }.padding(RemileControl.spacing)
            }
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityLabel("Writing tools")
            .frame(width: sidebarWidth).background(theme.pane)
            .disabled(pendingBibliography != nil || pendingUsage != nil || usageTask != nil)
            .onMoveCommand(perform: moveToolSelection)
            .task { focusedTool = selection }
            WorkspaceRule(vertical: true)
            ScrollView {
                Example(tool: selection)
                    .padding(16).frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func toolButton(_ tool: Tool) -> some View {
        let selected = tool == selection
        let popSelected = theme == .pop && selected
        let shape = RoundedRectangle(cornerRadius: theme.controlRadius)
        return Button { selection = tool } label: {
            SymbolLabel(tool.label, systemImage: tool.symbol)
                .labelStyle(SymbolLabelStyle())
                .font(theme.controlFont.weight(selected ? .semibold : .regular))
                .lineLimit(1).foregroundStyle(popSelected ? theme.primaryInk : theme.ink)
                .padding(.horizontal, RemileControl.spacing)
                .frame(maxWidth: .infinity, minHeight: RemileControl.toolHit, alignment: .leading)
                .background(selected ? (popSelected ? theme.primaryFill : theme.accent.opacity(0.13)) : .clear, in: shape)
                .overlay {
                    if focusedTool == tool && !popSelected {
                        shape.strokeBorder(theme.accent.opacity(0.75)).allowsHitTesting(false)
                    }
                }
                .popFrame(popSelected, radius: theme.controlRadius, depth: 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
        .focused($focusedTool, equals: tool).focusEffectDisabled()
        .accessibilityAddTraits(selected ? .isSelected : [])
        .remileHelp(tool.label)
    }

    private func moveToolSelection(_ direction: MoveCommandDirection) {
        guard direction == .up || direction == .down,
              let index = toolChoices.firstIndex(of: focusedTool ?? selection) else { return }
        let next = index + (direction == .up ? -1 : 1)
        guard toolChoices.indices.contains(next) else { return }
        selection = toolChoices[next]
        focusedTool = selection
    }

    private func review(_ proposal: Proposal) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(proposal.title).font(theme.panelHeadingFont)
            Text(proposal.file).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                .truncationMode(.middle).lineLimit(1).remileHelp(proposal.file)
            HStack(spacing: 12) {
                sourcePreview("Before", proposal.before)
                sourcePreview("After", proposal.after)
            }
            Text(proposal.bibliography == nil
                 ? "Undo restores the edit. Save writes your project."
                 : "Run Submission check before saving.")
                .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func sourcePreview(_ title: String, _ source: String) -> some View {
        PreferenceSection(title) {
            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: String(source.prefix(150_000)))
                    .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    .fixedSize().frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func reviewUsage(_ proposal: UsageProposal) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(proposal.title).font(theme.panelHeadingFont)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(proposal.cleanup.removals) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: item.key).font(.system(.callout, design: .monospaced).weight(.semibold))
                            if !item.detail.isEmpty {
                                Text(verbatim: item.detail).font(RemileType.control)
                            }
                            Text(verbatim: "\(item.file):\(item.line)")
                                .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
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
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if pendingBibliography != nil {
                RemileProgress().controlSize(.small)
                Text("Compiling bibliography…").font(RemileType.caption)
            } else if pendingUsage != nil || usageTask != nil {
                RemileProgress().controlSize(.small)
                Text(pendingUsage != nil ? "Compiling for review…" : "Reading usage records…").font(RemileType.caption)
            } else if let message {
                Text(message).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                .buttonStyle(RemileActionStyle())
            if let proposal {
                Button("Apply to editor") { apply(proposal) }
                    .buttonStyle(RemileActionStyle(emphasis: .primary)).keyboardShortcut(.defaultAction)
            } else if let usageProposal {
                Button("Apply changes") { applyUsage(usageProposal) }
                    .buttonStyle(RemileActionStyle(emphasis: .primary))
            } else {
                Button(selection == .focus ? (focus ? "Turn off" : "Turn on") : "Review changes") {
                    switch selection {
                    case .focus: focus.toggle(); dismiss()
                    case .notes: prepareNotes()
                    case .bibliography: prepareBibliography()
                    case .restore: prepareRestore()
                    case .unusedReferences: prepareUsage(.references)
                    case .unusedAcronyms: prepareUsage(.acronyms)
                    }
                }
                .buttonStyle(RemileActionStyle(emphasis: .primary)).keyboardShortcut(.defaultAction)
                .disabled(selection != .focus && (project.overleafEditingLocked || project.compiling ||
                    pendingBibliography != nil || pendingUsage != nil || usageTask != nil))
            }
        }.padding(.horizontal, 14).padding(.vertical, RemileControl.spacing)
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

    private func prepareUsage(_ kind: TeXUsageReview.Kind) {
        guard pendingUsage == nil, usageTask == nil, !project.compiling, !project.overleafEditingLocked else { return }
        let snapshot = BibliographyRequest(root: project.root, main: project.main, buffers: project.buffers)
        pendingUsage = UsageRequest(kind: kind, snapshot: snapshot)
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
            let worker = Task.detached(priority: .userInitiated) { try TeXUsageReview.cleanup(kind, in: build) }
            do {
                let cleanup = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard request.snapshot.matches(project), project.fileRevision == revision, !project.compiling else {
                    message = "The source changed. Run the tool again."
                    return
                }
                guard cleanup.removed > 0 else {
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
        case bibliography = "Embed references"
        case restore = "Restore references"
        case unusedReferences = "Remove unused references"
        case unusedAcronyms = "Remove unused acronyms"

        var id: Self { self }
        var label: String {
            switch self {
            case .notes: "Remove notes"
            case .unusedReferences: "Unused references"
            case .unusedAcronyms: "Unused acronyms"
            default: rawValue
            }
        }
        var symbol: String {
            switch self {
            case .focus: "text.alignleft"
            case .notes: "text.bubble"
            case .bibliography, .restore, .unusedReferences: "books.vertical"
            case .unusedAcronyms: "text.bubble"
            }
        }
        var usageKind: TeXUsageReview.Kind? {
            switch self {
            case .unusedReferences: .references
            case .unusedAcronyms: .acronyms
            default: nil
            }
        }
        var detail: String {
            switch self {
            case .focus: "Dim the text around the paragraph you are editing."
            case .notes: "Remove % notes from the current file. Keep TeX directives."
            case .bibliography: "Embed the compiled bibliography."
            case .restore: "Reconnect the original .bib files."
            case .unusedReferences: "Remove uncited bibliography entries."
            case .unusedAcronyms: "Remove unused acronym definitions."
            }
        }
    }

    private struct UsageRequest {
        let kind: TeXUsageReview.Kind
        let snapshot: BibliographyRequest
    }

    private struct UsageProposal {
        let request: UsageRequest
        let cleanup: TeXUsageReview.Cleanup
        let fileRevision: Int

        var title: String {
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

    struct Example: View {
        let tool: Tool
        @Environment(\.workspaceVisualTheme) private var theme

        var body: some View {
            VStack(alignment: .leading, spacing: RemileControl.spacing) {
                Text(tool.usageKind == nil ? tool.rawValue : tool.label)
                    .font(theme.panelHeadingFont).accessibilityAddTraits(.isHeader)
                Text(tool.detail).font(RemileType.control).foregroundStyle(theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                PreferenceSection(exampleHeading) {
                    switch tool {
                    case .focus:
                        VStack(alignment: .leading, spacing: RemileControl.spacing) {
                            Text("We measured the inlet velocity.").foregroundStyle(theme.secondaryInk)
                            Text("The model resolves the flame front.").fontWeight(.semibold)
                            Text("The next section compares the results.").foregroundStyle(theme.secondaryInk)
                        }.font(.system(size: 12, design: .monospaced))
                    case .notes:
                        comparison(before: "% Check caption units.\n" + #"\caption{Flame speed}"#,
                                   after: #"\caption{Flame speed}"#)
                    case .bibliography:
                        comparison(before: #"\bibliography{references}"#, after: Self.inlineExample)
                    case .restore:
                        comparison(before: Self.inlineExample, after: #"\bibliography{references}"#)
                    case .unusedReferences:
                        comparison(before: Self.harbourReference + "\n" + Self.beaconReference, after: Self.harbourReference)
                    case .unusedAcronyms:
                        comparison(before: Self.sightAcronym + "\n" + #"\acro{fov}{Field of view}"#, after: Self.sightAcronym)
                    }
                }.padding(.top, 4)
            }
        }

        private var exampleHeading: String {
            switch tool {
            case .unusedReferences: #"Example · with \cite{harbour}"#
            case .unusedAcronyms: #"Example · with \ac{los}"#
            default: "Example"
            }
        }

        private static let harbourReference = """
        @misc{harbour, title={Harbour},
          author={{Pentagon Toy}}}
        """
        private static let beaconReference = """
        @misc{beacon, title={Beacon},
          author={{Pentagon Toy}}}
        """
        private static let sightAcronym = #"\acro{los}{Line of sight}"#

        private static let inlineExample = #"""
        \begin{thebibliography}{1}
        \bibitem{harbour} Pentagon Toy.
        \emph{Harbour}.
        \end{thebibliography}
        """#

        private func comparison(before: String, after: String) -> some View {
            VStack(alignment: .leading, spacing: RemileControl.spacing) {
                sample("Before", before)
                WorkspaceRule(subdued: true)
                sample("After", after)
            }
        }

        private func sample(_ title: String, _ text: String) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(theme.controlFont.weight(.semibold)).foregroundStyle(theme.secondaryInk)
                Text(verbatim: text).font(.system(size: 12, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
