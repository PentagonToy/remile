import SwiftUI

/// Connections retain each source record, PDF and citation key independently.
struct ReferenceLinkReview: View {
    @ObservedObject var model: ReferenceModel
    let library: ReferenceLibrary
    @RemileDismiss private var dismiss
    @Environment(\.remileDialogViewport) private var viewport
    @Environment(\.workspaceVisualTheme) private var theme
    @State private var sourceID: UUID?
    @State private var targetID: UUID?
    @State private var query = ""
    @State private var sourceQuery = ""
    @State private var choosingSource = false
    @FocusState private var queryFocused: Bool
    @FocusState private var sourceQueryFocused: Bool
    private var sources: [ReferenceRecord] { model.contents(library.id).filter { $0.trashed == nil && $0.remarkable != nil } }
    private var compact: Bool {
        guard let viewport else { return false }
        return RemileDialogSize.splitBrowser.width(in: viewport.width) < RemileDialogSize.splitBrowser.rawValue
    }

    private func targets(for source: ReferenceRecord?) -> (records: [ReferenceRecord], reasons: [UUID: String]) {
        guard let source else { return ([], [:]) }
        let eligible = Set(model.activeLibraries.filter { $0.source != "remarkable" }.map(\.id))
        let candidates = model.allRecords.filter { record in
            record.remarkable == nil && eligible.contains(record.library) &&
            record.matchesSearch(query)
        }
        let reasons = Dictionary(uniqueKeysWithValues: candidates.compactMap { record in
            ReferenceLinkMatch.reason(source, record).map { (record.id, $0) }
        })
        let ordered = candidates.sorted {
            let lhs = reasons[$0.id] != nil
            let rhs = reasons[$1.id] != nil
            return lhs != rhs ? lhs : $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending
        }
        return (ordered, reasons)
    }

    var body: some View {
        let sources = self.sources
        let source = sources.first { $0.id == sourceID }
        let targets = compact && choosingSource ? (records: [ReferenceRecord](), reasons: [UUID: String]()) : targets(for: source)
        let target = targets.records.first { $0.id == targetID }
        let connected = target.map { source?.linkedReferences?.contains($0.id) == true } ?? false
        return VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle("Connect to Libraries")
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.busy)
            }
            if sources.isEmpty {
                RemileEmptyState("No reMarkable references to connect")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if compact && choosingSource {
                sourceList(sources, compact: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    if !compact {
                        sourceList(sources, compact: false).frame(width: 260)
                        WorkspaceRule(vertical: true)
                    }
                    targetList(source: source, targets: targets, compact: compact)
                }
                .disabled(model.busy)
                RemileActionBar {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Each reference keeps its own files and citation key.")
                            .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                        if let error = model.error { Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning) }
                    }.fixedSize(horizontal: false, vertical: true)
                } actions: {
                    Button(connected ? "Disconnect" : "Connect") {
                        if let source, let target { model.connectRemarkable(source, to: target, disconnect: connected) }
                    }.buttonStyle(RemileActionStyle(emphasis: connected ? .standard : .primary))
                        .disabled(source == nil || target == nil || model.busy)
                }
            }
        }.remileDialogSize(.splitBrowser, height: 480)
            .background(RemileStyle.background).tint(RemileStyle.accent).interactiveDismissDisabled(model.busy)
            .onAppear { sourceID = sources.first?.id; choosingSource = compact && sources.count > 1 }
            .onChange(of: sourceID) { _, _ in targetID = nil }
            .onChange(of: sources.map(\.id)) { _, ids in
                if sourceID.map({ !ids.contains($0) }) ?? !ids.isEmpty {
                    sourceID = ids.first
                    choosingSource = compact && ids.count > 1
                }
            }
    }

    private func sourceList(_ sources: [ReferenceRecord], compact: Bool) -> some View {
        let visible = sources.filter { $0.matchesSearch(sourceQuery) }
        return VStack(alignment: .leading, spacing: RemileControl.spacing) {
            Text("From reMarkable").font(RemileType.control.weight(.semibold)).accessibilityAddTraits(.isHeader)
            WorkspaceQueryField(hasQuery: !sourceQuery.isEmpty, isFocused: sourceQueryFocused, minimumWidth: 0, clear: {
                sourceQuery = ""
                sourceQueryFocused = true
            }) {
                TextField("Find a source", text: $sourceQuery).focused($sourceQueryFocused)
            }
            if visible.isEmpty {
                RemileEmptyState("No matching references").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(visible) { record in
                    Button {
                        sourceID = record.id
                        if compact { choosingSource = false }
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: RemileControl.spacing) {
                            Text(record.displayTitle).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                            if sourceID == record.id { Text("Selected").font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk) }
                        }.padding(RemileControl.spacing).contentShape(Rectangle())
                            .background(sourceID == record.id ? theme.accent.opacity(0.13) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: theme.controlRadius))
                    }.buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
                        .accessibilityLabel("Choose " + record.displayTitle).remileHelp(record.displayTitle)
                        .accessibilityAddTraits(sourceID == record.id ? .isSelected : [])
                }.listStyle(.plain).scrollContentBackground(.hidden)
            }
        }.padding(16).disabled(model.busy)
    }

    private func targetList(source: ReferenceRecord?, targets: (records: [ReferenceRecord], reasons: [UUID: String]), compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: RemileControl.spacing) {
            if compact {
                Button { choosingSource = true } label: { SymbolLabel("Sources", systemImage: "chevron.left") }
                    .buttonStyle(RemileActionStyle(emphasis: .quiet)).accessibilityLabel("Choose a different source")
                if let source {
                    Text(source.displayTitle).font(RemileType.control.weight(.semibold)).lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                }
            } else {
                Text("In Libraries").font(RemileType.control.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if let source {
                    Text("For " + source.displayTitle).font(RemileType.caption)
                        .foregroundStyle(RemileStyle.secondaryInk).lineLimit(2).remileHelp(source.displayTitle)
                }
            }
            WorkspaceQueryField(hasQuery: !query.isEmpty, isFocused: queryFocused, minimumWidth: 0, clear: {
                query = ""
                queryFocused = true
            }) {
                TextField("Find in Libraries", text: $query).focused($queryFocused)
            }
            if targets.records.isEmpty {
                RemileEmptyState(query.isEmpty ? "No library references available" : "No matching references")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(targets.records) { record in
                    Button { targetID = record.id } label: {
                        HStack(alignment: .firstTextBaseline, spacing: RemileControl.spacing) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(record.displayTitle).lineLimit(3)
                                Text(model.libraries.first(where: { $0.id == record.library })?.name ?? "")
                                    .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                                if let reason = targets.reasons[record.id] {
                                    Text(reason).font(RemileType.caption).foregroundStyle(RemileStyle.accent)
                                }
                                if source?.linkedReferences?.contains(record.id) == true {
                                    Text("Connected").font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            if targetID == record.id { Text("Selected").font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk) }
                        }.padding(RemileControl.spacing).contentShape(Rectangle())
                            .background(targetID == record.id ? theme.accent.opacity(0.13) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: theme.controlRadius))
                    }.buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
                        .accessibilityAddTraits(targetID == record.id ? .isSelected : []).remileHelp(record.displayTitle)
                }.listStyle(.plain).scrollContentBackground(.hidden)
            }
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

enum ReferenceLinkMatch {
    static func reason(_ source: ReferenceRecord, _ target: ReferenceRecord) -> String? {
        for field in ["doi", "url"] {
            let doi = ReferenceDuplicates.normaliseDOI(source.fields[field] ?? "")
            if doi.hasPrefix("10."), doi.contains("/"), [target.fields["doi"], target.fields["url"]].compactMap({ $0 }).contains(where: { ReferenceDuplicates.normaliseDOI($0) == doi }) { return "Same DOI" }
        }
        let hashes = Set(source.attachments.map(\.sha256))
        if target.attachments.contains(where: { hashes.contains($0.sha256) }) { return "Same PDF" }
        return ReferenceDuplicates.lookup([source, target])[source.id] != nil ? "Similar reference" : nil
    }
}
