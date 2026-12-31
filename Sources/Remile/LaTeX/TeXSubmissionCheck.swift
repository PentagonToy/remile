import SwiftUI

@MainActor final class TeXSubmissionCheck: ObservableObject {
    @Published var rows = [TeXSubmissionComparison.Row(), TeXSubmissionComparison.Row()]
    @Published private(set) var running = false
    private(set) var stopped = false
    @Published private(set) var findings: [TeXDiagnostic] = []
    @Published private(set) var anonymousReview = false
    private(set) var mode: TeXSubmissionComparison.Mode = .submission
    private(set) var buffers: [String: String] = [:]
    private var revision: (Int, Int, String)?
    private(set) var bundle: TeXSubmissionComparison.Bundle?
    private(set) var bundleIssue: String?
    private(set) var sourceSnapshot: URL?
    private var job: TeXCompileJob?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    func isCurrent(for project: TeXProject) -> Bool {
        revision.map { $0 == (project.editRevision, project.fileRevision, project.main) } ?? false
    }

    func start(project: TeXProject, mode: TeXSubmissionComparison.Mode, anonymousReview: Bool, completion: @escaping () -> Void) {
        guard !running else { return }
        let previous = mode == .copy ? rows[0] : nil
        let previousFindings = mode == .copy ? findings : nil
        let root = project.root, main = project.main, buffers = project.buffers
        self.buffers = buffers; bundle = nil; bundleIssue = nil
        self.mode = mode
        self.anonymousReview = anonymousReview
        revision = (project.editRevision, project.fileRevision, main)
        rows = [previous ?? .init(), .init()]
        if previous == nil { findings = [] }
        stopped = false
        running = true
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
            }
        }
        task = Task { @MainActor [weak self] in
            let owner = self; defer { withExtendedLifetime(owner) { } }
            do {
                let (result, findings) = try await Task.detached {
                    do {
                        let result = try TeXSubmissionComparison.run(root: root, main: main, buffers: buffers, configuration: configuration,
                                                                     output: output, job: job, mode: mode, previous: previous,
                                                                     anonymousReview: anonymousReview, progress: publish)
                        let findings = previousFindings ?? result.rows[0].findings()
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
                self.findings = findings; self.bundle = result.bundle
                self.bundleIssue = result.bundleIssue
            } catch {
                if let self, self.generation == generation {
                    self.stopped = error is CancellationError
                    let detail = self.stopped ? "Stopped" : error.localizedDescription
                    let index = mode == .copy || (mode == .comparison && self.rows[1].state != "waiting") ? 1 : 0
                    if mode == .copy && self.rows[1].state == "passed" {
                        self.bundleIssue = detail
                    } else {
                        self.rows[index] = .init(state: "failed", detail: detail, recheckStarted: self.rows[index].recheckStarted)
                    }
                    if self.rows[1].state == "waiting" {
                        self.rows[1] = .init(state: "skipped", detail: "Not checked")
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

struct TeXSubmissionProgress {
    enum Status: String {
        case pending = "Pending", skipped = "Skipped", stopped = "Stopped"
        case checking = "Checking…", applying = "Applying…", suggested = "Suggested"
        case failed = "Needs review", passed = "Passed", applied = "Applied", copyPassed = "Copy passed"
    }

    var original: Status
    var tools: Status = .pending
    var recheck: Status = .pending
    var result: Status = .pending

    init(original: TeXSubmissionComparison.Row, copy: TeXSubmissionComparison.Row?,
         running: Bool, stopped: Bool, verified: Bool) {
        let failure: Status = stopped ? .stopped : .failed
        if let copy {
            self.original = original.state == "passed" ? .passed : .failed
            guard copy.recheckStarted else {
                tools = running ? .applying : failure
                if !running { recheck = .skipped; result = .skipped }
                return
            }
            tools = .applied
            guard copy.state == "passed" else {
                recheck = running ? .checking : failure
                if !running { result = .skipped }
                return
            }
            recheck = .passed
            result = running ? .checking : (verified ? .copyPassed : failure)
        } else if running {
            self.original = .checking
        } else if original.state == "passed" {
            self.original = .passed
            tools = .skipped
            recheck = .skipped
            result = .passed
        } else {
            self.original = failure
            if original.canEmbed && !stopped {
                tools = .suggested
            } else {
                tools = .skipped
                recheck = .skipped
                result = .skipped
            }
        }
    }
}

struct TeXSubmissionReview: View {
    @ObservedObject var project: TeXProject
    @ObservedObject var check: TeXSubmissionCheck
    @Environment(\.workspaceVisualTheme) private var theme
    private var result: TeXSubmissionComparison.Row { check.rows[0] }
    private var sourceChanged: Bool { !check.isCurrent(for: project) }
    private var copy: TeXSubmissionComparison.Row { check.rows[1] }
    private var checkingCopy: Bool { check.mode == .copy }
    private var canEmbed: Bool {
        check.mode == .submission && result.canEmbed && !check.running && !check.stopped && !sourceChanged
    }
    @State private var showsLog = false
    @State private var showsCopyLog = false
    @State private var exportNotice: String?

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle(check.anonymousReview ? "Anonymous review check" : "Submission check")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !sourceChanged && check.mode != .comparison {
                progress.padding(RemileDialogSize.margin)
                WorkspaceRule(subdued: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let exportNotice {
                        Text(exportNotice).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    report
                }.padding([.leading, .vertical], RemileDialogSize.margin)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .scrollContentGutter()
            }.scrollBounceBehavior(.basedOnSize)
            RemileActionBar {
                HStack(spacing: RemileControl.spacing) {
                    if check.running { Button("Stop") { check.stop() } }
                    else {
                        Button(checkingCopy ? "Recheck original" : "Check again") {
                            exportNotice = nil
                            project.compareSubmission(mode: check.anonymousReview ? .project : .submission, anonymousReview: check.anonymousReview)
                        }
                        if !result.log.isEmpty || !copyLog.isEmpty {
                            Button("View log") { showsCopyLog = (checkingCopy || result.log.isEmpty) && !copyLog.isEmpty; showsLog = true }
                        }
                    }
                }
            } actions: {
                Button("Close") { project.showsSubmission = false }.keyboardShortcut(.cancelAction)
                if canEmbed {
                    Button("Embed references and recheck") {
                        exportNotice = nil
                        project.compareSubmission(mode: .copy)
                    }
                    .buttonStyle(RemileActionStyle(emphasis: .primary))
                    .disabled(project.compiling)
                } else if !check.running, !sourceChanged, let bundle = check.bundle {
                    Button("Apply to original") {
                        guard check.isCurrent(for: project), !project.overleafEditingLocked,
                              let before = check.buffers[project.main],
                              project.applyTool(file: project.main, before: before, after: bundle.main, name: "Embed references") else {
                            exportNotice = "Could not apply the changes. Check the original again."
                            return
                        }
                        exportNotice = nil
                        project.compareSubmission()
                    }
                    .disabled(project.overleafEditingLocked || project.compiling)
                    Button("Export ZIP…") { project.exportSubmissionCopy { exportNotice = $0 } }
                        .buttonStyle(RemileActionStyle(emphasis: .primary))
                }
            }
        }.font(theme.controlFont).foregroundStyle(theme.ink).background(theme.canvas)
            .remileDialogSize(.browser, height: 480)
            .remileSheet(isPresented: $showsLog) {
                VStack(spacing: 0) {
                    WorkspaceCommandBar {
                        RemileDialogTitle("Compilation log")
                        Spacer(minLength: RemileControl.spacing)
                    }
                    if !result.log.isEmpty && !copyLog.isEmpty {
                        RemileSegmentedControl(title: "Log", selection: $showsCopyLog, options: [false, true],
                                               label: { $0 ? (checkingCopy ? "Submission copy" : "Reference check") : "Current source" })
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

    private var copyLog: String { copy.log }

    private var progress: some View {
        let steps = TeXSubmissionProgress(original: result, copy: checkingCopy ? copy : nil,
                                          running: check.running, stopped: check.stopped, verified: check.bundle != nil)
        return HStack(alignment: .top, spacing: 8) {
            step("Original", steps.original)
            if check.mode != .project {
                step("Writing tools", steps.tools)
                step("Recheck", steps.recheck)
            }
            step("Result", steps.result)
        }
    }

    private func step(_ title: String, _ status: TeXSubmissionProgress.Status) -> some View {
        let color: Color = switch status {
        case .failed: RemileStyle.deletion
        case .pending, .skipped, .stopped: theme.secondaryInk.opacity(0.2)
        default: theme.accent
        }
        return VStack(spacing: 4) {
            Capsule().fill(color).frame(height: 3).padding(.bottom, 4)
            Text(title).font(RemileType.caption.weight(.semibold))
            Text(status.rawValue).font(RemileType.small)
                .foregroundStyle(status == .failed ? RemileStyle.deletion : theme.secondaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(status.rawValue)
    }

    @ViewBuilder private var report: some View {
        if check.running {
            HStack(spacing: 10) {
                RemileProgress().controlSize(.small)
                Text(check.rows.first(where: { $0.state == "running" })?.detail
                     ?? (checkingCopy ? (copy.state == "passed" ? "Verifying PDF text…" : "Preparing copy…") : "Preparing source…"))
            }
        } else if sourceChanged {
            Text("Project changed. Check again.").font(theme.panelHeadingFont)
        } else if check.stopped {
            Text("Check stopped").font(theme.panelHeadingFont)
        } else {
            if checkingCopy {
                copyReport
                WorkspaceRule(subdued: true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Original unchanged").font(theme.panelHeadingFont)
                    Text(result.detail).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                }
            } else {
                VStack(alignment: .leading, spacing: RemileControl.spacing) {
                    let passed = result.state == "passed"
                    let subject = check.anonymousReview ? "Anonymous review" : "Original"
                    SymbolLabel(subject + (passed ? " passed" : " needs review"),
                                systemImage: passed ? "checkmark.circle" : "exclamationmark.triangle")
                        .font(theme.dialogHeadingFont)
                    if !passed || check.anonymousReview {
                        Text(result.detail).font(RemileType.callout)
                    } else {
                        Text(result.neededRerun ? "References resolved after multiple pdfLaTeX passes." : "References resolved with pdfLaTeX.")
                            .font(RemileType.callout)
                    }
                }
            }
            if canEmbed {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Writing tools").font(theme.controlFont.weight(.semibold))
                    Text("Embed references in a temporary copy of \(project.main).")
                        .font(RemileType.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !check.findings.isEmpty {
                let subject = checkingCopy ? "Original issues" : "Source issues"
                DisclosureGroup("\(subject) (\(check.findings.count))") { findingList }
            }
        }
    }

    private var copyReport: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let bundle = check.bundle {
                let multiple = copy.neededRerun || bundle.firstPassPDFMatches == false
                SymbolLabel("Submission copy passed",
                            systemImage: "checkmark.circle").font(theme.dialogHeadingFont)
                Text("References embedded. Final PDF text matches the normal build.")
                    .font(RemileType.callout)
                if multiple {
                    SymbolLabel("Requires multiple pdfLaTeX passes.", systemImage: "exclamationmark.triangle")
                        .font(theme.controlFont.weight(.semibold))
                } else if bundle.firstPassPDFMatches == nil {
                    Text("First-pass PDF text could not be compared.").font(RemileType.caption)
                }
            } else {
                SymbolLabel("Copy needs review", systemImage: "exclamationmark.triangle").font(theme.dialogHeadingFont)
                Text(check.bundleIssue ?? copy.detail).font(RemileType.callout)
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var findingList: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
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
        let label = findingLabel(entry)
        return VStack(alignment: .leading, spacing: 4) {
            Text(label).font(RemileType.callout).fixedSize(horizontal: false, vertical: true)
            if let location {
                Text("\(location.file):\(location.line + 1)").font(RemileType.caption)
                    .foregroundStyle(RemileStyle.secondaryInk).lineLimit(1).truncationMode(.middle)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, RemileControl.rowSpacing)
    }

    private func findingLabel(_ entry: TeXDiagnostic) -> String {
        let message = entry.displayMessage
        guard entry.severity == .warning else { return message }
        let unresolved = #"^(?:[^:]+: )?(Citation|Reference) [\x60'‘](.+?)['’](?: on page \S+)? undefined.*$"#
        return message.replacingOccurrences(of: unresolved, with: "$1 “$2” is undefined", options: .regularExpression)
    }
}
