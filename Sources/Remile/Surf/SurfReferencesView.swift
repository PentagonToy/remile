import SwiftUI

struct SurfReferenceResults {
    let visible: [ReferenceRecord]
    let eligible: Set<UUID>

    init(_ papers: [ReferenceRecord], holdings: [String: SurfLocalPDF.Holding], query: String, missingOnly: Bool) {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var candidates = Set<UUID>()
        visible = papers.filter { paper in
            let selectable = paper.fields["doi"].map { holdings[$0] != .pdf } ?? false
            guard !missingOnly || selectable else { return false }
            if !terms.isEmpty {
                let text = [paper.displayTitle, paper.contributors, paper.year, paper.fields["doi"] ?? ""].joined(separator: " ")
                guard terms.allSatisfy({ text.localizedStandardContains($0) }) else { return false }
            }
            if selectable { candidates.insert(paper.id) }
            return true
        }
        eligible = candidates
    }

    func toggleVisible(in selection: inout Set<UUID>) {
        if eligible.isSubset(of: selection) { selection.subtract(eligible) }
        else { selection.formUnion(eligible) }
    }
}

struct SurfReferencesView: View {
    @Environment(\.workspaceVisualTheme) private var theme
    @RemileDismiss private var dismiss
    let parent: ReferenceRecord
    let add: ([ReferenceRecord]) -> Void
    @State private var papers: [ReferenceRecord] = []
    @State private var holdings: [String: SurfLocalPDF.Holding] = [:]
    @State private var selection = Set<UUID>()
    @State private var query = ""
    @State private var missingOnly = false
    @FocusState private var filterFocused: Bool
    @State private var loading = true
    @State private var issue: String?

    private func holding(_ paper: ReferenceRecord) -> SurfLocalPDF.Holding? {
        guard let doi = paper.fields["doi"] else { return nil }
        return holdings[doi] ?? .missing
    }

    var body: some View {
        let results = SurfReferenceResults(papers, holdings: holdings, query: query, missingOnly: missingOnly)
        VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle("Find references")
                Spacer()
                if loading { RemileProgress().controlSize(.small).accessibilityLabel("Finding references") }
            }
            Text(parent.displayTitle).font(theme.controlFont.weight(.semibold))
                .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).padding(16)
            WorkspaceRule()
            if !papers.isEmpty {
                WorkspaceCommandBar(emphasized: false) {
                    WorkspaceQueryField(hasQuery: !query.isEmpty, isFocused: filterFocused, clear: {
                        query = ""
                        filterFocused = true
                    }) {
                        TextField("Title, author, year or DOI", text: $query).focused($filterFocused)
                    }
                    Toggle("Missing PDFs (\(results.eligible.count))", isOn: $missingOnly)
                        .toggleStyle(RemileCheckboxStyle()).fixedSize()
                }
            }
            if papers.count >= 500 {
                Text("Showing up to 500 references.").font(RemileType.caption).foregroundStyle(theme.secondaryInk)
            }
            if let issue {
                Text(issue).font(RemileType.caption).foregroundStyle(RemileStyle.warning).padding(RemileControl.spacing)
            }
            if papers.isEmpty {
                Text(loading ? "Looking up references…" : issue == nil ? "No references listed for this DOI." : "")
                    .foregroundStyle(theme.secondaryInk).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if results.visible.isEmpty {
                Text("No matching references.").foregroundStyle(theme.secondaryInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(results.visible) { paper in
                            row(paper)
                            WorkspaceRule(subdued: true)
                        }
                    }.padding(.horizontal, 16).scrollContentGutter()
                }
            }
            WorkspaceRule()
            WorkspaceCommandBar {
                let all = !results.eligible.isEmpty && results.eligible.isSubset(of: selection)
                Button(all ? "Deselect visible" : "Select missing PDFs") {
                    results.toggleVisible(in: &selection)
                }.buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(results.eligible.isEmpty)
                let hidden = selection.subtracting(results.eligible).count
                if hidden > 0 {
                    Text("\(hidden) selected outside filter").font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                }
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(RemileActionStyle()).keyboardShortcut(.cancelAction)
                Button(selection.isEmpty ? "Add to tray" : "Add \(selection.count) to tray") {
                    let chosen = papers.filter { selection.contains($0.id) }
                    dismiss()
                    add(chosen)
                }.buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(selection.isEmpty)
            }
        }
        .remileDialogSize(.browser, height: 560)
        .foregroundStyle(theme.ink).background(theme.canvas)
        .task {
            defer { loading = false }
            do {
                for try await results in ReferenceCitationLookup.references(parent.fields["doi"] ?? "") {
                    let added = results.dropFirst(papers.count).compactMap { $0.fields["doi"] }
                    if !added.isEmpty {
                        let found = await SurfLocalPDF.shared.holdings(for: added)
                        holdings.merge(found) { _, latest in latest }
                    }
                    guard !Task.isCancelled else { return }
                    papers = results
                }
            } catch {
                if !Task.isCancelled { issue = papers.isEmpty ? "Could not load references." : "Some details could not be loaded." }
            }
        }
    }

    private func row(_ paper: ReferenceRecord) -> some View {
        let state = holding(paper)
        return Toggle(isOn: Binding(get: { selection.contains(paper.id) }, set: { value in
            if value { selection.insert(paper.id) } else { selection.remove(paper.id) }
        })) {
            HStack(alignment: .firstTextBaseline, spacing: RemileControl.rowSpacing) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(paper.displayTitle).font(RemileType.callout.weight(.semibold)).lineLimit(3)
                    Text([paper.shortContributors, paper.year, paper.fields["doi"] ?? ""]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(RemileType.caption).foregroundStyle(theme.secondaryInk).lineLimit(1)
                }
                Spacer()
                Text(state?.rawValue ?? "No DOI").font(RemileType.caption).foregroundStyle(theme.secondaryInk).fixedSize()
            }
        }
        .toggleStyle(RemileCheckboxStyle()).disabled(state == nil || state == .pdf)
        .padding(.vertical, RemileControl.rowSpacing)
    }
}
