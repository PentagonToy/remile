import SwiftUI

@MainActor final class TeXSubmissionCheck: ObservableObject {
    @Published var rows = [TeXSubmissionComparison.Row(), TeXSubmissionComparison.Row()]
    @Published private(set) var running = false
    @Published private(set) var stage = 0
    @Published private(set) var findings: [TeXDiagnostic] = []
    @Published private(set) var anonymousReview = false
    private(set) var compareEmbedded = true
    private(set) var buffers: [String: String] = [:]
    private var revision: (Int, Int, String)?
    private(set) var embedded: String?
    private(set) var bundle: TeXSubmissionComparison.Bundle?
    private(set) var bundleIssue: String?
    @Published private(set) var verificationLog: String?
    private(set) var sourceSnapshot: URL?
    private var job: TeXCompileJob?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    func isCurrent(for project: TeXProject) -> Bool {
        revision.map { $0 == (project.editRevision, project.fileRevision, project.main) } ?? false
    }

    func start(project: TeXProject, compareEmbedded: Bool, anonymousReview: Bool, completion: @escaping () -> Void) {
        guard !running else { return }
        let root = project.root, main = project.main, buffers = project.buffers
        self.buffers = buffers; embedded = nil; bundle = nil; bundleIssue = nil; verificationLog = nil
        self.compareEmbedded = compareEmbedded
        self.anonymousReview = anonymousReview
        revision = (project.editRevision, project.fileRevision, main)
        rows = [.init(), .init()]; findings = []; stage = 0; running = true
        let generation = UUID(); self.generation = generation
        let job = TeXCompileJob(); self.job = job
        let configuration = TeXConfiguration.current
        let output = TeXCache.allocate("Submission")
        sourceSnapshot = output.appendingPathComponent("Current/Source")
        let publish: @Sendable (Int, TeXSubmissionComparison.Row) -> Void = { [weak self] index, row in
            let visible: TeXSubmissionComparison.Row = {
                var value = row; value.logPath = nil; value.pdf = nil; return value
            }()
            Task { @MainActor [weak self] in
                guard let self, self.generation == generation, self.running else { return }
                self.rows[index] = visible
                if visible.state == "running", visible.detail != "Preparing source…" {
                    self.stage = max(self.stage, index == 0 ? 1 : 2)
                }
            }
        }
        task = Task { @MainActor [weak self] in
            let owner = self; defer { withExtendedLifetime(owner) { } }
            do {
                let (result, findings) = try await Task.detached {
                    do {
                        let result = try TeXSubmissionComparison.run(root: root, main: main, buffers: buffers, configuration: configuration,
                                                                     output: output, job: job, compareEmbedded: compareEmbedded,
                                                                     anonymousReview: anonymousReview, progress: publish)
                        let findings = result.rows[0].findings()
                        try TeXCache.discardImmediately(output)
                        return (result, findings)
                    } catch {
                        do { try TeXCache.discardImmediately(output) }
                        catch {
                            TeXCache.discard(output)
                            throw TeXFileSystem.Failure(errorDescription: "Could not remove the temporary submission copy: \(error.localizedDescription)")
                        }
                        throw error
                    }
                }.value
                guard let self, self.generation == generation else { return }
                try job.checkCancellation()
                self.rows = result.rows.map { row in
                    var row = row; row.logPath = nil; row.pdf = nil; return row
                }
                self.findings = findings; self.embedded = result.embedded; self.bundle = result.bundle
                self.bundleIssue = result.bundleIssue; self.verificationLog = result.verificationLog; self.stage = 3
            } catch {
                if let self, self.generation == generation {
                    let pending = self.rows.indices.filter { ["waiting", "running"].contains(self.rows[$0].state) }
                    for index in pending.isEmpty ? [0] : pending {
                        self.rows[index] = .init(state: "failed", detail: error is CancellationError ? "Stopped" : error.localizedDescription)
                    }
                }
            }
            self?.running = false; self?.job = nil; completion()
        }
    }
    func stop() { job?.stop() }
    var json: [[String: Any]] {
        rows.enumerated().map { index, row in
            var value: [String: Any] = ["kind": index == 0 ? "current" : "embedded", "state": row.state, "detail": row.detail,
                                        "log": row.log, "logPath": row.logPath ?? "", "pdf": row.pdf ?? ""]
            if anonymousReview {
                value["anonymityFindings"] = row.anonymityFindings.map { entry in
                    var finding: [String: Any] = ["message": entry.message]
                    finding["file"] = entry.file
                    finding["line"] = entry.line
                    return finding
                }
            }
            return value
        }
    }
}

struct TeXSubmissionReview: View {
    @ObservedObject var project: TeXProject
    @ObservedObject var check: TeXSubmissionCheck
    @Environment(\.workspaceVisualTheme) private var theme
    private var result: TeXSubmissionComparison.Row { check.rows[0] }
    private var sourceChanged: Bool { !check.isCurrent(for: project) }
    private var currentCheckComplete: Bool {
        guard result.state == "passed" else { return false }
        return check.anonymousReview || (result.firstPassCitationFindings?.isEmpty == true && result.firstPassReferenceFindings?.isEmpty == true)
    }
    @State private var showsLog = false
    @State private var showsCopyLog = false
    @State private var exportNotice: String?
    @State private var noteProposal: NoteProposal?
    @State private var suggestionError: String?

    private struct NoteProposal {
        let file: String
        let before: String
        let after: String
        let count: Int
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle(check.anonymousReview ? "Anonymous review check" : "Submission check")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    progress
                    WorkspaceRule(subdued: true)
                    if let exportNotice {
                        Text(exportNotice).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    report
                }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, ScrollContentSpacing.gutter)
            }.scrollBounceBehavior(.basedOnSize)
            RemileActionBar {
                HStack(spacing: RemileControl.spacing) {
                    if check.running { Button("Stop") { check.stop() } }
                    else {
                        Button("Check again") {
                            exportNotice = nil
                            project.compareSubmission(compareEmbedded: check.compareEmbedded, anonymousReview: check.anonymousReview)
                        }
                        if !result.log.isEmpty || !copyLog.isEmpty {
                            Button("View log") { showsCopyLog = result.log.isEmpty; showsLog = true }
                        }
                    }
                }
            } actions: {
                Button("Close") { project.showsSubmission = false }.keyboardShortcut(.cancelAction)
                if !check.running, !sourceChanged, check.bundle != nil {
                    Button("Export submission copy…") { project.exportSubmissionCopy { exportNotice = $0 } }
                        .buttonStyle(RemileActionStyle(emphasis: .primary))
                }
            }
        }.font(theme.controlFont).foregroundStyle(theme.ink).background(theme.canvas)
            .remileDialogSize(.browser, height: 560)
            .remileSheet(isPresented: $showsLog) {
                VStack(spacing: 0) {
                    WorkspaceCommandBar {
                        RemileDialogTitle("Compilation log")
                        Spacer(minLength: RemileControl.spacing)
                    }
                    if !result.log.isEmpty && !copyLog.isEmpty {
                        RemileSegmentedControl(title: "Log", selection: $showsCopyLog, options: [false, true],
                                               label: { $0 ? (check.verificationLog == nil ? "Reference check" : "Submission copy") : "Current source" })
                            .padding(16)
                        WorkspaceRule(subdued: true)
                    }
                    ScrollView {
                        Text(showsCopyLog ? copyLog : result.log).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    }.frame(maxHeight: .infinity)
                    RemileActionBar {} actions: {
                        Button("Done") { showsLog = false }.keyboardShortcut(.cancelAction)
                            .buttonStyle(RemileActionStyle(emphasis: .primary))
                    }
                }.remileDialogSize(.management, height: 440).background(theme.canvas)
                    .foregroundStyle(theme.ink).tint(theme.accent)
            }
    }

    private var copyLog: String { check.verificationLog ?? check.rows[1].log }

    private func progressStatus(_ index: Int) -> String {
        if index < check.stage { return "Completed" }
        if index > check.stage { return "Not started" }
        if check.running { return "In progress" }
        if check.stage == 3 { return "Completed" }
        if check.rows.contains(where: { $0.detail == "Stopped" }) { return "Stopped" }
        if check.rows.contains(where: { $0.state == "failed" }) { return "Interrupted" }
        return "Not started"
    }

    private var progress: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(Array(["Prepare", "Compile", "References", "Report"].enumerated()), id: \.offset) { index, title in
                let status = progressStatus(index)
                let interrupted = status == "Stopped" || status == "Interrupted"
                VStack(spacing: 8) {
                    Capsule().fill(interrupted ? RemileStyle.warning : index <= check.stage ? theme.accent : theme.secondaryInk.opacity(0.2)).frame(height: 3)
                    VStack(spacing: 2) {
                        Text(title).font(RemileType.caption.weight(index == check.stage ? .semibold : .regular))
                        if index == 1, !check.anonymousReview {
                            Text("(pdfLaTeX)").font(RemileType.small).foregroundStyle(theme.secondaryInk)
                        }
                        if interrupted {
                            Text(status).font(RemileType.small).foregroundStyle(RemileStyle.warning)
                        }
                    }.foregroundStyle(index == check.stage ? theme.ink : theme.secondaryInk)
                }.frame(maxWidth: .infinity, alignment: .top)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(title), \(status)" + (index == 1 && !check.anonymousReview ? ", pdfLaTeX" : ""))
            }
        }
    }

    @ViewBuilder private var report: some View {
        if check.running {
            HStack(spacing: 10) {
                RemileProgress().controlSize(.small)
                Text(check.rows.first(where: { $0.state == "running" })?.detail ?? "Preparing source…")
            }
            Text("The check uses a temporary copy of this project.")
                .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
        } else if sourceChanged {
            Text("Project changed. Check again.").font(theme.panelHeadingFont)
        } else if let proposal = noteProposal {
            noteReview(proposal)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(check.bundle == nil ? (currentCheckComplete ? "Check complete" : "Review needed") : "Submission copy ready")
                    .font(theme.panelHeadingFont)
                Text(check.bundle == nil ? result.detail : "First-pass citations resolved. The final PDF text matches the normal build.")
                    .foregroundStyle(theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
                if check.bundle != nil {
                    Text("The copy uses one additional bibliography file. Your project stays unchanged.")
                        .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                    if let matches = check.bundle?.firstPassPDFMatches {
                        Text(matches ? "First-pass PDF text matches the normal build." : "First-pass PDF text differs from the normal build. Review the PDF and journal requirements.")
                            .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("First-pass PDF text could not be compared.")
                            .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                    }
                } else if let citations = result.firstPassCitationFindings, !check.anonymousReview {
                    Text(citations.isEmpty ? "No undefined citations were reported on the first pass." : "Some citations were undefined on the first pass.")
                        .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                }
                if let issue = check.bundleIssue {
                    Text(issue).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                } else if check.compareEmbedded, ["failed", "unavailable"].contains(check.rows[1].state) {
                    Text("Submission copy: \(check.rows[1].detail)")
                        .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !check.anonymousReview {
                    if let references = check.bundle?.firstPassReferenceFindings ?? result.firstPassReferenceFindings {
                        Text(references.isEmpty
                             ? "No undefined cross-references were reported on the first pass."
                             : "Some cross-references were undefined on the first pass. Another pass may be needed.")
                            .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                    } else {
                        Text("First-pass cross-references could not be checked.")
                            .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                    }
                }
            }
            if !check.findings.isEmpty {
                if check.bundle != nil {
                    DisclosureGroup("Current source findings") { findingList }
                } else {
                    Text("Needs attention").font(theme.controlFont.weight(.semibold))
                    findingList
                }
            }
            if !check.anonymousReview {
                WorkspaceRule(subdued: true)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Writing suggestions").font(theme.controlFont.weight(.semibold))
                    Text("Review optional changes before applying them.")
                        .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                    Button("Review notes in current file") { prepareNotes() }
                        .disabled(project.overleafEditingLocked)
                    if let suggestionError { Text(suggestionError).font(RemileType.caption).foregroundStyle(theme.secondaryInk) }
                }
            }
        }
    }

    private func prepareNotes() {
        let file = project.selected
        guard let before = project.buffers[file] else { suggestionError = "Select a source file first."; return }
        do {
            let edit = try TeXTools.prepare("strip-notes", project: project, file: file)
            guard edit.count > 0 else { suggestionError = "No author notes in this file."; return }
            noteProposal = NoteProposal(file: file, before: before, after: edit.source, count: edit.count)
            suggestionError = nil
        } catch { suggestionError = error.localizedDescription }
    }

    private func noteReview(_ proposal: NoteProposal) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review \(proposal.count) author note\(proposal.count == 1 ? "" : "s")")
                .font(theme.panelHeadingFont)
            Text(proposal.file).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    notePreview("Before", proposal.before).frame(minWidth: 220)
                    notePreview("After", proposal.after).frame(minWidth: 220)
                }
                VStack(spacing: 16) {
                    notePreview("Before", proposal.before)
                    notePreview("After", proposal.after)
                }
            }
            if proposal.before.count > 150_000 || proposal.after.count > 150_000 {
                Text("Each preview shows at most the first 150,000 characters.")
                    .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
            }
            HStack {
                Button("Back") { noteProposal = nil }
                Spacer()
                Button("Remove notes") {
                    guard !project.overleafEditingLocked, check.isCurrent(for: project), project.buffers[proposal.file] == proposal.before else {
                        noteProposal = nil; suggestionError = "The source changed. Check again."; return
                    }
                    if project.applyTool(file: proposal.file, before: proposal.before, after: proposal.after, name: "Remove author notes") {
                        noteProposal = nil
                    } else { suggestionError = project.message }
                }.buttonStyle(RemileActionStyle(emphasis: .primary))
            }
            if let suggestionError { Text(suggestionError).font(RemileType.caption).foregroundStyle(theme.secondaryInk) }
        }
    }

    private func notePreview(_ title: String, _ source: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(RemileType.caption.weight(.semibold)).foregroundStyle(theme.secondaryInk)
            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: String(source.prefix(150_000))).font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled).fixedSize().frame(maxWidth: .infinity, alignment: .topLeading)
            }.frame(maxHeight: 180)
        }.frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var findingList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(check.findings) { entry in
                if entry.id != check.findings.first?.id { WorkspaceRule() }
                if let location = project.diagnosticLocation(entry, snapshot: check.sourceSnapshot) {
                    Button {
                        guard check.isCurrent(for: project) else { return }
                        project.showsSubmission = false
                        project.visit(file: location.file, line: location.line)
                    } label: {
                        HStack(spacing: RemileControl.spacing) {
                            finding(entry, location: location)
                            Text("Open").font(RemileType.small).foregroundStyle(theme.accent)
                                .accessibilityHidden(true)
                        }.modifier(RemilePointerFeedback())
                    }.buttonStyle(RemilePressStyle()).accessibilityHint("Go to source")
                } else {
                    finding(entry, location: nil)
                }
            }
        }
    }

    private func finding(_ entry: TeXDiagnostic, location: TeXSync.SourceLocation?) -> some View {
        let label = findingLabel(entry, hasLocation: location != nil)
        return VStack(alignment: .leading, spacing: 4) {
            Text(label).font(RemileType.callout).fixedSize(horizontal: false, vertical: true)
            if let location {
                Text("\(location.file):\(location.line + 1)").font(RemileType.caption)
                    .foregroundStyle(RemileStyle.secondaryInk).lineLimit(1).truncationMode(.middle)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, RemileControl.rowSpacing)
    }

    private func findingLabel(_ entry: TeXDiagnostic, hasLocation: Bool) -> String {
        let message = entry.displayMessage
        guard hasLocation, entry.severity == .warning else { return message }
        let unresolved = #"^(?:[^:]+: )?(Citation|Reference) [\x60'‘](.+?)['’](?: on page \S+)? undefined(?: on input line \d+)?\.?$"#
        return message.replacingOccurrences(of: unresolved, with: "$1 “$2” is undefined", options: .regularExpression)
    }
}
