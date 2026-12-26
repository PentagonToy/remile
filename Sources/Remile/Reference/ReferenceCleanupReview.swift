import SwiftUI

struct ReferenceCleanupReview: View {
    @Environment(\.workspaceVisualTheme) private var visualTheme
    @ObservedObject var model: ReferenceModel
    @ObservedObject private var network = NetworkAccessState.shared
    var targets: [ReferenceRecord]? = nil
    @RemileDismiss private var dismiss
    @StateObject private var state = Presentation()
    private final class Presentation: ObservableObject {
        @Published var changes: [ReferenceCleanup.Change] = []
        @Published var included = Set<UUID>()
        @Published var expanded = Set<UUID>()
        @Published var tab = 0
        @Published var loading = true
        @Published var error: String?
        @Published var group: DuplicateGroup?
        @Published var duplicateIncluded = Set<UUID>()
        @Published var progress: String?
        var loaded = false
        var lookupTask: Task<Void, Never>?
    }
    private struct DuplicateGroup: Identifiable { let records: [ReferenceRecord]; var id: UUID { records[0].id } }
    private var duplicateGroups: [DuplicateGroup] {
        let visible = Set(model.libraryRecords.filter { $0.trashed == nil }.map(\.id))
        let groups = Set(visible.compactMap { model.duplicates[$0]?.sorted { $0.uuidString < $1.uuidString } })
        let records = Dictionary(uniqueKeysWithValues: model.records.map { ($0.id, $0) })
        return groups.compactMap { ids -> DuplicateGroup? in
            let found = ids.filter(visible.contains).compactMap { records[$0] }.sorted { $0.id.uuidString < $1.id.uuidString }
            return found.count > 1 ? DuplicateGroup(records: found) : nil
        }.sorted { $0.records[0].displayTitle.localizedStandardCompare($1.records[0].displayTitle) == .orderedAscending }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(targets == nil ? "Clean up library" : "Update metadata").font(.title2.weight(.semibold))
            if targets == nil {
                RemileSegmentedControl(title: "Review", selection: $state.tab, options: [0, 1],
                                       label: { $0 == 0 ? "Metadata · \(state.changes.count)" : "Duplicates · \(duplicateGroups.count)" })
                    .disabled(state.loading)
            }
            if state.loading { VStack(spacing: 12) { RemileProgress(); if let progress = state.progress { Text(progress).font(RemileType.caption).foregroundStyle(.secondary) } }.frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if state.tab == 0 && state.changes.isEmpty { empty("No metadata changes") }
            else if state.tab == 1 && duplicateGroups.isEmpty { empty("No duplicate candidates") }
            else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if state.tab == 0 {
                            ForEach(state.changes) { change in metadata(change) }
                        } else if state.tab == 1 {
                            ForEach(duplicateGroups) { duplicate($0) }
                        }
                    }.padding(.vertical, 4).scrollContentGutter()
                }.frame(maxHeight: .infinity)
            }
            if let error = state.error ?? model.error { Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning) }
            HStack {
                Button("Close") { dismiss() }.buttonStyle(RemileActionStyle()).keyboardShortcut(.cancelAction)
                if state.progress != nil { Button("Stop") { state.lookupTask?.cancel() } }
                else if targets == nil && state.tab == 0 {
                    Button("Look up missing") { startLookup(model.libraryRecords.filter(ReferenceCleanup.needsLookup)) }
                        .disabled(state.loading || model.busy || network.offline)
                        .remileHelp("Find missing metadata and abstracts online. Review before applying.")
                }
                Spacer()
                if state.tab == 0 {
                    Button("Apply selected") { model.applyCleanup(state.changes.filter { state.included.contains($0.id) }) { dismiss() } }
                        .buttonStyle(RemileActionStyle(emphasis: .primary))
                        .disabled(state.loading || state.included.isEmpty || model.busy).keyboardShortcut(.defaultAction)
                } else {
                    Button(state.duplicateIncluded.count == duplicateGroups.count ? "Merge all" : "Merge selected") {
                        let groups = duplicateGroups.filter { state.duplicateIncluded.contains($0.id) }.map(\.records)
                        model.mergeAll(groups) { Task { await refresh() } }
                    }.buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(state.loading || model.busy || state.duplicateIncluded.isEmpty)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }.padding(24).frame(width: 580, height: 430).background(RemileStyle.background).tint(RemileStyle.accent)
            .task {
                await refresh()
                if let targets, state.error == nil, !NetworkAccess.offline, !Task.isCancelled {
                    startLookup(targets)
                }
            }
            .onDisappear { state.lookupTask?.cancel() }
            .remileSheet(item: $state.group, onDismiss: { Task { await refresh() } }) { group in ReferenceDuplicateReview(model: model, records: group.records) }
    }
    private func metadata(_ change: ReferenceCleanup.Change) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle("Include " + change.before.displayTitle, isOn: Binding(get: { state.included.contains(change.id) }, set: { if $0 { state.included.insert(change.id) } else { state.included.remove(change.id) } }))
                .toggleStyle(RemileCheckboxStyle(showsLabel: false)).padding(.top, 3)
            DisclosureGroup(isExpanded: Binding(get: { state.expanded.contains(change.id) }, set: { if $0 { state.expanded.insert(change.id) } else { state.expanded.remove(change.id) } })) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(change.fields, id: \.self) { field in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(fieldLabel(field).uppercased()).font(RemileType.small).foregroundStyle(.secondary)
                            if let old = change.value(field, in: change.before), !old.isEmpty { Text(old).foregroundStyle(.secondary) }
                            Text(change.value(field, in: change.after) ?? "Remove field").textSelection(.enabled)
                        }.font(RemileType.caption).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(.top, 10)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(change.before.displayTitle).font(RemileType.callout.weight(.medium)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    Text(change.fields.map(fieldLabel).joined(separator: " · ")).font(RemileType.caption).foregroundStyle(.secondary)
                }.remileHelp(change.before.displayTitle)
            }
        }.padding(14).background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: visualTheme.cardRadius))
    }
    private func fieldLabel(_ field: String) -> String {
        switch field {
        case "@type": return "Type"
        case "@key": return "Citation key"
        case "doi": return "DOI"
        default: return field.capitalized
        }
    }
    private func duplicate(_ group: DuplicateGroup) -> some View {
        let first = group.records[0]
        return HStack(spacing: 12) {
            Toggle("Include " + first.displayTitle, isOn: Binding(get: { state.duplicateIncluded.contains(group.id) }, set: {
                if $0 { state.duplicateIncluded.insert(group.id) } else { state.duplicateIncluded.remove(group.id) }
            })).toggleStyle(RemileCheckboxStyle(showsLabel: false))
            Button { state.group = group } label: {
            HStack(spacing: 14) {
                SymbolIcon(systemName: "doc.on.doc").foregroundStyle(RemileStyle.accent).frame(width: 22)
                VStack(alignment: .leading, spacing: 6) {
                    Text(first.displayTitle).font(RemileType.callout.weight(.medium)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(group.records.count) references · " + [first.shortContributors, first.year].filter { !$0.isEmpty }.joined(separator: " · ")).font(RemileType.caption).foregroundStyle(.secondary)
                }
                SymbolIcon(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            }.buttonStyle(.plain).remileHelp("Review duplicates: " + first.displayTitle).accessibilityLabel("Review duplicates: " + first.displayTitle)
        }.padding(14).background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: visualTheme.cardRadius)).disabled(model.busy)
    }
    private func empty(_ text: String) -> some View {
        VStack(spacing: 10) {
            SymbolIcon(systemName: "checkmark.circle", slot: RemileSymbol.emptySlot, pointSize: RemileSymbol.emptySize)
                .foregroundStyle(RemileStyle.accent).accessibilityHidden(true)
            Text(text).font(RemileType.callout).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    @MainActor private func startLookup(_ records: [ReferenceRecord]) {
        let locals = Dictionary(uniqueKeysWithValues: state.changes.map { ($0.id, $0.after) })
        let eligible = records.filter { ReferenceRecognition.eligible(locals[$0.id] ?? $0) }
        guard !eligible.isEmpty else {
            if targets == nil { state.error = "No missing metadata to look up." }
            return
        }
        state.loading = true; state.error = nil
        state.progress = "Looking up 0 of \(eligible.count)…"
        state.lookupTask = Task { await lookup(eligible, locals: locals) }
    }
    @MainActor private func lookup(_ records: [ReferenceRecord], locals: [UUID: ReferenceRecord]) async {
        defer { state.loading = false; state.progress = nil }
        do {
            var failed = 0, completed = 0
            let originals = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
            try await ReferenceCleanup.lookup(records.map { locals[$0.id] ?? $0 }, load: model.recognitionLookup) { local, fetched in
                completed += 1
                state.progress = "Looking up \(completed) of \(records.count)…"
                guard let record = originals[local.id], let fetched else { failed += 1; return }
                do {
                    if let change = try ReferenceCleanup.onlineChange(record, local: local, fetched: fetched, reviewExisting: targets != nil,
                                                                     keyRule: model.repository.citationKeyRule) {
                        if let existing = state.changes.firstIndex(where: { $0.id == record.id }) { state.changes[existing] = change }
                        else { state.changes.append(change); state.included.insert(change.id) }
                        if change.requiresReview {
                            state.included.remove(change.id)
                            state.expanded.insert(change.id)
                        }
                    }
                } catch { failed += 1 }
            }
            if failed > 0 { state.error = "Could not look up \(failed) of \(records.count) references." }
        } catch is CancellationError { }
        catch { state.error = error.localizedDescription }
    }
    @MainActor private func refresh() async {
        let records = targets ?? model.libraryRecords.filter { $0.trashed == nil }
        let repository = model.repository
        let worker = Task.detached(priority: .userInitiated) { try ReferenceCleanup.proposals(records, repository: repository) }
        do {
            let changes = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            state.changes = changes
            let ids = Set(changes.map(\.id))
            let duplicateIDs = Set(duplicateGroups.map(\.id))
            if state.loaded { state.duplicateIncluded.formIntersection(duplicateIDs) }
            else { state.duplicateIncluded = duplicateIDs }
            if state.loaded { state.included.formIntersection(ids) }
            else {
                let review = Set(changes.filter(\.requiresReview).map(\.id))
                state.included = ids.subtracting(review)
                state.expanded.formUnion(review)
                if targets == nil && changes.isEmpty && !duplicateGroups.isEmpty { state.tab = 1 }
            }
            state.loaded = true
        } catch is CancellationError { }
        catch { state.error = error.localizedDescription }
        state.loading = false
    }
}
