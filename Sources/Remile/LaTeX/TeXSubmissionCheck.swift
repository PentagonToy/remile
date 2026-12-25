import SwiftUI

@MainActor final class TeXSubmissionCheck: ObservableObject {
    @Published var rows = [TeXSubmissionComparison.Row(), TeXSubmissionComparison.Row()]
    @Published private(set) var running = false
    @Published private(set) var findings: [TeXDiagnostic] = []
    @Published private(set) var anonymousReview = false
    private(set) var compareEmbedded = true
    private(set) var buffers: [String: String] = [:]
    private var revision: (Int, Int, String)?
    private(set) var embedded: String?
    private var cachedOutput: URL?
    private var job: TeXCompileJob?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    func isCurrent(for project: TeXProject) -> Bool {
        revision.map { $0 == (project.editRevision, project.fileRevision, project.main) } ?? false
    }

    func start(project: TeXProject, compareEmbedded: Bool, anonymousReview: Bool, completion: @escaping () -> Void) {
        guard !running else { return }
        let root = project.root, main = project.main, buffers = project.buffers
        self.buffers = buffers; embedded = nil
        self.compareEmbedded = compareEmbedded
        self.anonymousReview = anonymousReview
        revision = (project.editRevision, project.fileRevision, main)
        rows = [.init(), .init()]; findings = []; running = true
        let generation = UUID(); self.generation = generation
        let job = TeXCompileJob(); self.job = job
        let configuration = TeXConfiguration.current
        TeXCache.discard(cachedOutput)
        let output = TeXCache.allocate("Submission"); cachedOutput = output
        let publish: @Sendable (Int, TeXSubmissionComparison.Row) -> Void = { [weak self] index, row in
            Task { @MainActor [weak self] in guard let self, self.generation == generation, self.running else { return }; self.rows[index] = row }
        }
        task = Task { @MainActor [weak self] in
            let owner = self; defer { withExtendedLifetime(owner) { } }
            do {
                let (result, findings) = try await Task.detached {
                    let result = try TeXSubmissionComparison.run(root: root, main: main, buffers: buffers, configuration: configuration,
                                                                 output: output, job: job, compareEmbedded: compareEmbedded,
                                                                 anonymousReview: anonymousReview, progress: publish)
                    return (result, result.rows[0].findings())
                }.value
                guard let self, self.generation == generation else { return }
                self.rows = result.rows; self.findings = findings; self.embedded = result.embedded
            } catch {
                if let self { for index in self.rows.indices where ["waiting", "running"].contains(self.rows[index].state) { self.rows[index] = .init(state: "failed", detail: error is CancellationError ? "Stopped" : error.localizedDescription) } }
            }
            self?.running = false; self?.job = nil; completion()
        }
    }
    deinit { TeXCache.discard(cachedOutput) }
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

struct TeXSubmissionPopover: View {
    @ObservedObject var project: TeXProject
    @ObservedObject var check: TeXSubmissionCheck
    private var result: TeXSubmissionComparison.Row { check.rows[0] }
    private var sourceChanged: Bool { !check.isCurrent(for: project) }
    private var sourceSnapshot: URL? {
        result.logPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent().appendingPathComponent("Source") }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(check.anonymousReview ? "Anonymous review check" : "Submission check").font(RemileType.heading)
            if check.running {
                HStack(spacing: 8) {
                    RemileProgress().controlSize(.small)
                    Text("Checking source…")
                }
            } else if sourceChanged {
                Text("Project changed. Check again.")
            } else if result.state == "passed" {
                SymbolLabel(result.detail, systemImage: "checkmark.circle.fill")
            } else if check.findings.isEmpty {
                Text(result.detail).fixedSize(horizontal: false, vertical: true)
            } else {
                ViewThatFits(in: .vertical) {
                    findingList.fixedSize(horizontal: false, vertical: true)
                    ScrollView { findingList.padding(.trailing, ScrollContentSpacing.gutter) }
                }.frame(maxHeight: 224, alignment: .topLeading).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if check.running { Button("Stop") { check.stop() } }
                else if sourceChanged || result.detail == "Stopped" {
                    Button("Check again") {
                        project.compareSubmission(compareEmbedded: check.compareEmbedded, anonymousReview: check.anonymousReview)
                    }
                } else if result.state == "failed", let path = result.logPath {
                    Button("View log") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                }
                Spacer()
                Button("Done") { project.showsSubmission = false }.keyboardShortcut(.cancelAction)
            }
        }.padding(20).frame(width: 380)
    }

    private var findingList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(check.findings) { entry in
                if entry.id != check.findings.first?.id { WorkspaceRule() }
                if let location = project.diagnosticLocation(entry, snapshot: sourceSnapshot) {
                    Button {
                        guard check.isCurrent(for: project) else { return }
                        project.showsSubmission = false
                        project.visit(file: location.file, line: location.line)
                    } label: {
                        HStack(spacing: RemileControl.spacing) {
                            finding(entry, location: location)
                            SymbolIcon(systemName: "scope").accessibilityHidden(true)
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
