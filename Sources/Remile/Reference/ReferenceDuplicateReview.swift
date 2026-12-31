import SwiftUI

struct ReferenceDuplicateReview: View {
    @ObservedObject var model: ReferenceModel
    let records: [ReferenceRecord]
    @Environment(\.workspaceVisualTheme) private var theme
    @StateObject private var state = Presentation()
    @RemileDismiss private var dismiss
    private final class Presentation: ObservableObject {
        @Published var preferred: UUID?
        @Published var align = false
        @Published var fields: [String: String] = [:]
        @Published var explicitFields: [String: String] = [:]
    }
    private var ranked: [ReferenceRecord] { ReferenceMergePlan.ranked(records) }
    private var selected: ReferenceRecord? { records.first { $0.id == state.preferred } }
    private var spansLibraries: Bool { Set(records.map(\.library)).count > 1 }
    var body: some View {
        VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle("Merge references")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            WorkspaceRule()
            let candidates = ranked
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Choose a base reference").font(theme.panelHeadingFont)
                        Text("Missing details are filled from the other records.")
                            .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                    }
                    VStack(spacing: 0) {
                        ForEach(candidates) { record in
                            baseRow(record, recommended: record.id == candidates.first?.id)
                            WorkspaceRule(subdued: true)
                        }
                    }
                    let conflicts = ReferenceMergePlan.conflicts(records)
                    if !conflicts.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Choose values").font(theme.controlFont.weight(.semibold))
                            ForEach(conflicts, id: \.self) { field in conflict(field, candidates: candidates) }
                        }
                    }
                    if let selected {
                        let merged = previewRecord(selected)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(spansLibraries ? "Preview for the base library" : "Merged reference")
                                .font(theme.controlFont.weight(.semibold))
                            Text(merged.displayTitle)
                                .font(RemileType.callout).fixedSize(horizontal: false, vertical: true)
                            Text([ReferenceColumn.publication.value(merged), merged.year,
                                  "\(Set(records.flatMap(\.attachments).map(\.id)).count) PDFs kept"]
                                .filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                        }
                    }
                    if spansLibraries {
                        VStack(alignment: .leading, spacing: 5) {
                            Toggle("Align metadata across libraries", isOn: $state.align)
                            Text("Each library keeps a reference. Turn this on to apply the selected values to all libraries.")
                                .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(RemileDialogSize.margin).scrollContentGutter()
            }
            RemileActionBar {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Duplicates within each collection are removed. PDFs are kept. Citation keys may change.")
                        .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                    if let error = model.error { Text(error).foregroundStyle(RemileStyle.warning).font(RemileType.caption) }
                }.fixedSize(horizontal: false, vertical: true)
            } actions: {
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(RemileActionStyle(emphasis: .quiet)).keyboardShortcut(.cancelAction)
                Button("Merge") { if let id = state.preferred { model.merge(records, preferred: id, alignMetadata: state.align, resolvedFields: state.fields) { dismiss() } } }
                    .buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(state.preferred == nil || model.busy)
            }
        }.remileDialogSize(.management, height: 490).background(RemileStyle.background).tint(RemileStyle.accent)
            .onAppear { state.preferred = ranked.first?.id; prepare() }
            .onChange(of: state.preferred) { prepare() }
    }

    private func baseRow(_ record: ReferenceRecord, recommended: Bool) -> some View {
        let isSelected = state.preferred == record.id
        return ReferenceReviewChoice(selected: isSelected, action: { state.preferred = record.id }) {
            Text(record.displayTitle).font(theme.controlFont.weight(isSelected ? .semibold : .regular))
                .fixedSize(horizontal: false, vertical: true)
            Text([ReferenceMergePlan.status(record), record.citationKey, recommended ? "Recommended" : ""]
                .filter { !$0.isEmpty }.joined(separator: " · "))
                .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
            .accessibilityLabel(record.displayTitle + ", " + ReferenceMergePlan.status(record) + ", " + record.citationKey + (recommended ? ", recommended" : ""))
    }

    private func conflict(_ field: String, candidates: [ReferenceRecord]) -> some View {
        let title = ["doi": "DOI", "issn": "ISSN", "isbn": "ISBN", "url": "URL", "urldate": "Accessed", "journal": "Publication", "number": "Issue"][field] ?? field.capitalized
        let values = candidates.compactMap { $0.fields[field] }.filter { !$0.isEmpty }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(RemileType.caption.weight(.semibold)).foregroundStyle(theme.secondaryInk)
                .accessibilityAddTraits(.isHeader)
            if candidates.contains(where: { ($0.fields[field] ?? "").isEmpty }) {
                ReferenceReviewChoice(selected: state.fields[field]?.isEmpty != false, action: {
                    state.fields[field] = nil
                    state.explicitFields[field] = ""
                }) {
                    Text("Leave blank").font(theme.controlFont)
                }.accessibilityLabel(title + ": Leave blank")
            }
            ForEach(values, id: \.self) { value in
                let selected = state.fields[field] == value
                let sources = candidates.filter { $0.fields[field] == value }
                    .map { [ReferenceMergePlan.status($0), $0.citationKey].filter { !$0.isEmpty }.joined(separator: " · ") }
                    .joined(separator: "; ")
                ReferenceReviewChoice(selected: selected, action: {
                    state.fields[field] = value
                    state.explicitFields[field] = value
                }) {
                    Text(ReferenceText.field(field, value))
                        .font(theme.controlFont.weight(selected ? .semibold : .regular))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(sources).font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                    .accessibilityLabel(title + ": " + ReferenceText.field(field, value) + ", " + sources)
            }
        }
    }
    private func previewRecord(_ selected: ReferenceRecord) -> ReferenceRecord {
        var merged = selected
        merged.fields = state.fields
        return merged
    }
    private func prepare() {
        if let id = state.preferred {
            var fields = ReferenceMergePlan.fields(records, preferred: id)
            for (field, chosen) in state.explicitFields { fields[field] = chosen.isEmpty ? nil : chosen }
            state.fields = fields
        }
    }
}

private struct ReferenceReviewChoice<Content: View>: View {
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Circle().strokeBorder(selected ? theme.accent : theme.secondaryInk, lineWidth: 1.5)
                    .background { if selected { Circle().fill(theme.accent).padding(4) } }
                    .frame(width: 14, height: 14).padding(.top, 2).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4, content: content)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.horizontal, 10).padding(.vertical, 8).contentShape(Rectangle())
                .background(selected ? theme.accent.opacity(0.13) : Color.clear,
                            in: RoundedRectangle(cornerRadius: theme.controlRadius))
        }.buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
