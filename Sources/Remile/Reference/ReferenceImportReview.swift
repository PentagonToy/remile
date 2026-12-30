import SwiftUI

enum ReferenceImportReview {
    struct Item: Identifiable, Sendable {
        let record: ReferenceRecord
        let duplicateIDs: [UUID]
        let missing: [String]
        var id: UUID { record.id }
        var detail: String {
            duplicateIDs.isEmpty ? "Missing " + missing.joined(separator: ", ") : "Possible duplicate"
        }
    }

    static func items(_ records: [ReferenceRecord], duplicates: [UUID: [UUID]]) -> [Item] {
        records.compactMap { record -> Item? in
            guard record.reviewPDFImport == true, record.trashed == nil, !record.attachments.isEmpty else { return nil }
            let matches = duplicates[record.id, default: []].filter { $0 != record.id }
            let missing = missingFields(record)
            guard !matches.isEmpty || !missing.isEmpty else { return nil }
            return Item(record: record, duplicateIDs: matches, missing: missing)
        }.sorted { ($0.record.created, $0.id.uuidString) > ($1.record.created, $1.id.uuidString) }
    }

    static func missingFields(_ record: ReferenceRecord) -> [String] {
        let kind = ReferenceKind.classify(record)
        guard [.article, .book, .conference, .preprint, .other].contains(kind) else { return [] }
        var missing: [String] = []
        if ReferencePDFMetadata.placeholderTitle(record.title, journal: record.fields["journal"]) || record.title == "Untitled reference" { missing.append("title") }
        if record.contributors.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (!record.usesEditors && ReferencePDFMetadata.unreliableAuthor(record.authors, title: record.title)) { missing.append("author") }
        if record.year.isEmpty && (record.fields["date"] ?? "").isEmpty { missing.append("year") }
        if kind == .article && ReferenceColumn.publication.value(record).isEmpty { missing.append("journal") }
        return missing
    }

    static func keepCurrent(_ record: ReferenceRecord) -> ReferenceCleanup.Change {
        var after = record
        after.reviewPDFImport = nil
        after.citationKeyPending = nil
        return .init(before: record, after: after)
    }

    static func proposal(for record: ReferenceRecord, repository: ReferenceRepository,
                         lookup: @escaping @Sendable (ReferenceRecord) async throws -> ReferenceRecord) async throws -> ReferenceCleanup.Change? {
        let worker = Task.detached(priority: .userInitiated) {
            try ReferenceCleanup.proposals([record], repository: repository).first
        }
        let local = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        guard !NetworkAccess.offline, ReferenceRecognition.eligible(local?.after ?? record) else { return local }
        do {
            let fetched = try await lookup(local?.after ?? record)
            try Task.checkCancellation()
            return try ReferenceCleanup.onlineChange(record, local: local?.after ?? record, fetched: fetched,
                                                     keyRule: repository.citationKeyRule) ?? local
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let local { return local }
            throw error
        }
    }
}

struct ReferenceImportReviewPane: View {
    @Environment(\.workspaceVisualTheme) private var theme
    @ObservedObject var model: ReferenceModel
    let items: [ReferenceImportReview.Item]
    let size: RemileDialogSize
    let viewport: CGSize
    let close: () -> Void
    let edit: (ReferenceRecord) -> Void
    let reviewDuplicates: ([ReferenceRecord]) -> Void
    @FocusState private var closeFocused: Bool
    @State private var selectedID: UUID?
    @State private var lookupRevision: UUID?
    @State private var proposal: ReferenceCleanup.Change?
    @State private var issue: String?
    @State private var lookingUp = false
    @State private var showsQueue = false
    @State private var queueQuery = ""
    @FocusState private var queueQueryFocused: Bool

    private var selected: ReferenceImportReview.Item? { items.first { $0.id == selectedID } ?? items.first }

    private var width: CGFloat { size.width(in: viewport.width) }
    private var preferredHeight: CGFloat { size == .management ? 344 : 376 }
    private var showsSidebar: Bool { size == .splitBrowser && width >= RemileDialogSize.splitBrowser.rawValue }
    private static let lookupLabelWidth = RemileControl.labelWidth("Finding metadata…")

    var body: some View {
        VStack(spacing: 0) {
            header
            WorkspaceRule()
            if let selected {
                if showsSidebar {
                    HStack(spacing: 0) {
                        queue(compact: false).frame(width: 224)
                        WorkspaceRule(vertical: true)
                        detail(selected)
                    }
                } else if showsQueue {
                    queue(compact: true)
                } else {
                    VStack(spacing: 0) {
                        if items.count > 1 {
                            Button { showsQueue = true } label: {
                                SymbolLabel("All references", systemImage: "chevron.left")
                            }.buttonStyle(RemileActionStyle(emphasis: .quiet))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16).padding(.vertical, RemileControl.spacing)
                            WorkspaceRule(subdued: true)
                        }
                        detail(selected)
                    }
                }
            } else {
                RemileEmptyState("Imports are up to date")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: width, height: size.height(preferredHeight, in: viewport.height))
        .font(theme.controlFont).foregroundStyle(theme.ink).tint(theme.accent)
        .onAppear { closeFocused = true }
        .onChange(of: selected?.record.revision) {
            lookupRevision = nil
            proposal = nil
            issue = nil
            lookingUp = false
        }
        .task(id: lookupRevision) {
            guard let selected, lookupRevision == selected.record.revision else { return }
            await lookUp(selected.record)
        }
    }

    private var header: some View {
        HStack(spacing: RemileControl.spacing) {
            RemileDialogTitle("Import review")
            if !items.isEmpty {
                Text("\(items.count) left")
                    .font(RemileType.caption).monospacedDigit().foregroundStyle(theme.secondaryInk)
            }
            Spacer(minLength: 0)
            Button(action: close) { SymbolIcon(systemName: "xmark") }
                .buttonStyle(RemileToolStyle()).keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close import review").remileHelp("Close")
                .focused($closeFocused)
        }
        .padding(.horizontal, 16).padding(.vertical, RemileControl.tabVerticalInset)
        .background(theme.toolbar)
    }

    private func queue(compact: Bool) -> some View {
        let query = queueQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = items.filter { query.isEmpty || $0.record.matchesSearch(query) || $0.detail.localizedCaseInsensitiveContains(query) }
        return VStack(alignment: .leading, spacing: RemileControl.spacing) {
            HStack {
                Text("Review queue").font(theme.controlFont.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if compact {
                    Button("Back to review") { showsQueue = false }
                        .buttonStyle(RemileActionStyle(emphasis: .quiet))
                }
            }
            WorkspaceQueryField(hasQuery: !queueQuery.isEmpty, isFocused: queueQueryFocused, minimumWidth: 0, clear: {
                queueQuery = ""
                queueQueryFocused = true
            }) {
                TextField("Find a reference", text: $queueQuery).focused($queueQueryFocused)
            }
            if visible.isEmpty {
                RemileEmptyState("No matching references").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { item in
                            Button { selectedID = item.id; showsQueue = false } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.record.displayTitle).font(RemileType.entryTitle).lineLimit(2)
                                    Text(item.detail).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10).contentShape(Rectangle())
                                .background(selected?.id == item.id ? theme.accent.opacity(0.13) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: theme.controlRadius))
                            }.buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
                                .accessibilityAddTraits(selected?.id == item.id ? .isSelected : [])
                                .remileHelp(item.record.displayTitle)
                            if item.id != visible.last?.id { WorkspaceRule(subdued: true) }
                        }
                    }
                }.scrollBounceBehavior(.basedOnSize)
            }
        }.padding(12).background(theme.pane)
    }

    private func detail(_ item: ReferenceImportReview.Item) -> some View {
        let change = proposal.flatMap { $0.before.revision == item.record.revision ? $0 : nil }
        return VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    referenceTitle(item.record)
                    if item.missing.contains("title"), change == nil, item.duplicateIDs.isEmpty {
                        Text("Title needs review").font(RemileType.caption).foregroundStyle(RemileStyle.warning)
                    }
                    if !item.duplicateIDs.isEmpty {
                        duplicateCandidates(item)
                    } else if let change {
                        comparison(change)
                    } else {
                        currentMetadata(item)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }.scrollBounceBehavior(.basedOnSize)
            RemileActionBar {
                if let issue {
                    Text(issue).foregroundStyle(theme.secondaryInk).font(RemileType.caption)
                }
            } actions: {
                keepCurrent(item)
                nextActions(item, change: change)
            }
        }
    }

    private func referenceTitle(_ record: ReferenceRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(record.displayTitle).font(RemileType.documentTitle)
                .accessibilityAddTraits(.isHeader)
            if let attachment = record.attachments.first {
                Text(attachment.name)
                    .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                    .remileHelp(attachment.name)
            }
        }
    }

    private func duplicateCandidates(_ item: ReferenceImportReview.Item) -> some View {
        VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
            Text("Possible duplicates").font(RemileType.heading).accessibilityAddTraits(.isHeader)
            let candidates = model.allRecords.filter { item.duplicateIDs.contains($0.id) }
            ForEach(candidates) { duplicate in
                VStack(alignment: .leading, spacing: 4) {
                    Text(duplicate.displayTitle).fontWeight(.medium)
                    Text([duplicate.displayContributors, duplicate.year, duplicate.availableCitationKey]
                        .filter { !$0.isEmpty }.joined(separator: " · ")).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, RemileControl.spacing)
                if duplicate.id != candidates.last?.id { WorkspaceRule(subdued: true) }
            }
        }
    }

    private func keepCurrent(_ item: ReferenceImportReview.Item) -> some View {
        Button(item.duplicateIDs.isEmpty ? "Keep as is" : "Keep separate") {
            model.applyCleanup([ReferenceImportReview.keepCurrent(item.record)])
        }.buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(model.busy || lookingUp)
    }

    @ViewBuilder private func nextActions(_ item: ReferenceImportReview.Item, change: ReferenceCleanup.Change?) -> some View {
        if !item.duplicateIDs.isEmpty {
            Button("Review duplicates…") {
                let ids = Set(item.duplicateIDs + [item.id])
                reviewDuplicates(model.allRecords.filter { ids.contains($0.id) })
            }.buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(model.busy)
        } else if let change {
            Button("Apply metadata") {
                model.applyCleanup([change])
            }.buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(model.busy)
        } else if issue != nil {
            Button("Try again") { lookupRevision = item.record.revision }
                .buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(model.busy)
            Button("Edit metadata…") { edit(item.record) }
                .buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(model.busy)
        } else {
            Button("Edit metadata…") { edit(item.record) }
                .buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(model.busy || lookingUp)
            Button {
                lookupRevision = item.record.revision
            } label: {
                Text(lookingUp ? "Finding metadata…" : "Find metadata")
                    .frame(minWidth: Self.lookupLabelWidth)
            }
            .buttonStyle(RemileActionStyle(emphasis: .primary, disabledOpacity: lookingUp ? 0.75 : 0.4))
            .disabled(model.busy || lookingUp)
        }
    }

    private func currentMetadata(_ item: ReferenceImportReview.Item) -> some View {
        let record = item.record
        let fields = [
            ("author", record.usesEditors ? "Editor" : "Author", record.displayContributors),
            ("year", "Year", record.year),
            ("journal", ReferenceKind.classify(record) == .article ? "Journal" : "Publication", ReferenceColumn.publication.value(record)),
            ("key", "Citation key", record.availableCitationKey)
        ]
        return VStack(alignment: .leading, spacing: RemileControl.spacing) {
            ForEach(fields.indices, id: \.self) { index in
                let (field, label, value) = fields[index]
                VStack(alignment: .leading, spacing: 4) {
                    Text(label).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                    if item.missing.contains(field) {
                        Text(value.isEmpty ? "Missing" : value)
                            .foregroundStyle(RemileStyle.warning)
                    } else {
                        Text(value.isEmpty ? "—" : value)
                            .font(field == "key" ? RemileType.callout.monospaced() : RemileType.callout)
                    }
                }
                if index != fields.indices.last { WorkspaceRule(subdued: true) }
            }
        }
        .font(RemileType.callout).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func comparison(_ change: ReferenceCleanup.Change) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(change.fields.enumerated()), id: \.element) { index, field in
                if index > 0 { WorkspaceRule(subdued: true).padding(.vertical, 12) }
                VStack(alignment: .leading, spacing: 7) {
                    Text(field == "@key" ? "Citation key" : field == "@type" ? "Type" : field.capitalized)
                        .fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                    comparisonValue("Current", display(field, change.before, change), proposed: false)
                    comparisonValue("Proposed", display(field, change.after, change), proposed: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(RemileType.callout).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func comparisonValue(_ label: String, _ value: String, proposed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
            Text(value).foregroundStyle(proposed ? theme.ink : theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func display(_ field: String, _ record: ReferenceRecord, _ change: ReferenceCleanup.Change) -> String {
        guard let value = change.value(field, in: record), !value.isEmpty else { return "—" }
        return ReferenceText.field(field, value)
    }

    private func lookUp(_ record: ReferenceRecord) async {
        lookingUp = true
        issue = nil
        defer {
            if !Task.isCancelled {
                lookingUp = false
                lookupRevision = nil
            }
        }
        do {
            let change = try await ReferenceImportReview.proposal(for: record, repository: model.repository, lookup: model.recognitionLookup)
            try Task.checkCancellation()
            proposal = change
            if change == nil { issue = "No matching metadata found." }
        } catch is CancellationError {} catch {
            issue = error.localizedDescription
        }
    }
}
