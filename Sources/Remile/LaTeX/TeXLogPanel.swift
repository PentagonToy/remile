import SwiftUI

struct TeXLogPanel: View {
    @ObservedObject var project: TeXProject
    @State private var tab = Tab.all

    private enum Tab: String, CaseIterable {
        case all = "All", errors = "Errors", warnings = "Warnings", info = "Info", terminal = "Terminal"

        var severity: TeXDiagnostic.Severity? {
            switch self {
            case .errors: .error
            case .warnings: .warning
            case .info: .info
            default: nil
            }
        }

        var emptyMessage: String {
            switch self {
            case .errors: "No errors"
            case .warnings: "No warnings"
            case .info: "No info messages"
            default: "No diagnostics"
            }
        }
    }

    var body: some View {
        let all = TeXDiagnostics.displayed(project.diagnostics)
        let grouped = Dictionary(grouping: all, by: \.severity)
        let entries = tab.severity.map { grouped[$0] ?? [] } ?? all
        let firstError = TeXDiagnostics.primaryError(all)
        VStack(spacing: 0) {
            if project.setupIssue != nil || !TeXConfiguration.current.missingTools(buffers: project.buffers).isEmpty {
                HStack {
                    Spacer()
                    if let alternative = project.alternateTeX {
                        Button("Recompile with \(alternative.name)") { project.retryWithAlternateTeX() }
                            .remileHelp("Use this TeX installation for one build")
                    }
                    Button("TeX setup") { project.setupNeeded = true }.remileHelp("View missing tools and packages")
                }.padding(.horizontal, 10).padding(.top, 8)
            }
            if !project.compiling, !project.log.isEmpty || !all.isEmpty { buildStatus(firstError: firstError) }
            if project.submissionCheck {
                Text("LaTeX only · 3 passes · no .bib/.bbl or BibTeX/Biber").font(RemileType.small).foregroundStyle(.secondary).padding(.top, 10)
            }
            filters(total: all.count, grouped: grouped).padding(10)
            if tab == .terminal {
                if project.log.isEmpty {
                    if project.compiling {
                        RemileProgress("Waiting for build output…", layout: .stacked)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        RemileEmptyState(project.compileFailed ? "No build output" : "No compilation yet")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    ScrollView {
                        Text(project.log).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    }
                }
            } else if project.compiling && entries.isEmpty {
                PreferenceProgress("Compiling…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                RemileEmptyState(project.log.isEmpty && all.isEmpty && !project.compileFailed ? "No compilation yet" : tab.emptyMessage)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(entries) { entry in
                            TeXDiagnosticRow(project: project, entry: entry, checkFirst: entry.id == firstError?.id) { tab = .terminal }
                        }
                    }.padding(10)
                }
            }
        }.font(RemileType.control).background(RemileStyle.sidebar)
            .onAppear { selectFailureTab() }
            .onChange(of: project.compileFailed) { selectFailureTab() }
    }

    private func selectFailureTab() {
        if project.compileFailed {
            tab = project.diagnostics.contains { $0.severity == .error } ? .errors : .terminal
        }
    }

    @ViewBuilder private func buildStatus(firstError: TeXDiagnostic?) -> some View {
        if project.diagnosticsAreStale || project.compileFailed || project.outputCurrent {
            HStack(spacing: RemileControl.spacing) {
                if project.diagnosticsAreStale {
                    Text("Source changed since this build").foregroundStyle(RemileStyle.warning)
                    Spacer()
                    Button("Recompile") { project.compile(submissionCheck: project.submissionCheck) }
                } else if project.compileFailed {
                    Text(firstError == nil ? (project.message ?? "Build failed") : "Build failed")
                        .foregroundStyle(RemileStyle.warning)
                    Spacer()
                    if firstError == nil || firstError?.isBuildSummary == true { Button("Open Terminal") { tab = .terminal } }
                } else {
                    Text("Build succeeded").foregroundStyle(RemileStyle.success)
                    Spacer()
                }
            }.font(RemileType.caption).padding(.horizontal, 10).padding(.top, 8)
        }
    }

    private func filters(total: Int, grouped: [TeXDiagnostic.Severity: [TeXDiagnostic]]) -> some View {
        let label: (Tab) -> String = { item in
            guard item != .terminal else { return item.rawValue }
            let count = item.severity.map { grouped[$0]?.count ?? 0 } ?? total
            return "\(item.rawValue) \(count)"
        }
        return ViewThatFits(in: .horizontal) {
            RemileSegmentedControl(title: "Build output", selection: $tab, options: Tab.allCases, label: label)
                .frame(minWidth: 380)
            VStack(spacing: RemileControl.spacing) {
                RemileSegmentedControl(title: "Build diagnostics", selection: $tab,
                                       options: [.all, .errors, .warnings], label: label)
                RemileSegmentedControl(title: "Build details", selection: $tab,
                                       options: [.info, .terminal], label: label)
            }
        }
    }
}

private struct TeXDiagnosticRow: View {
    @ObservedObject var project: TeXProject
    let entry: TeXDiagnostic
    let checkFirst: Bool
    let openLog: () -> Void
    @AppStorage(TeXRepairProvider.preference) private var repair = TeXRepairProvider.manual
    @State private var showingAdvice = false

    private var symbol: String {
        switch entry.severity {
        case .error: "xmark.octagon"
        case .warning: "exclamationmark.triangle"
        case .info: "info.circle"
        }
    }

    var body: some View {
        let location = project.diagnosticLocation(entry, allowFileOnly: true)
        let jumpLabel = entry.line == nil ? "Open source file" : "Go to source"
        HStack(spacing: RemileControl.spacing) {
            summary(file: location?.file)
                .accessibilityElement(children: .combine)
            if location != nil && !project.diagnosticsAreStale {
                Button { project.reveal(entry) } label: {
                    SymbolIcon(systemName: "scope").foregroundStyle(RemileStyle.ink)
                }.buttonStyle(RemileToolStyle()).accessibilityLabel(jumpLabel).remileHelp(jumpLabel)
            }
            if repair != .manual, entry.severity == .error, !entry.isBuildSummary, !project.diagnosticsAreStale,
               project.setupIssue == nil, !project.log.isEmpty {
                Button { showingAdvice = true } label: {
                    TeXRepairSymbol(provider: repair)
                }.buttonStyle(RemileToolStyle()).accessibilityLabel("Review a LaTeX fix with " + repair.rawValue)
                    .disabled(project.compiling)
                    .remileHelp("Review a LaTeX fix with " + repair.rawValue)
                    .onChange(of: repair) { showingAdvice = false }
                    .remilePopover(isPresented: $showingAdvice, arrowEdge: .leading) {
                        TeXRepairReview(project: project, diagnostic: entry, provider: repair, openLog: openLog) {
                            showingAdvice = false
                        }
                    }
            }
        }.padding(.horizontal, 10).padding(.vertical, 8)
            .background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: RemileRadius.control))
    }

    private func summary(file: String?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            SymbolIcon(systemName: symbol).foregroundStyle(entry.severity == .info ? RemileStyle.secondaryInk : RemileStyle.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if checkFirst { Text("Check first").font(RemileType.caption.weight(.semibold)).foregroundStyle(RemileStyle.accent) }
                Text(entry.displayMessage).font(RemileType.callout).fixedSize(horizontal: false, vertical: true)
                if let guidance = entry.localGuidance {
                    Text(guidance).font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let file = file ?? entry.file.map({ ($0 as NSString).lastPathComponent }) {
                    Text(file + (entry.line.map { ":\($0)" } ?? ""))
                        .font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
