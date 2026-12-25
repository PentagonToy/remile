import SwiftUI

struct ReferenceDuplicateReview: View {
    @ObservedObject var model: ReferenceModel
    let records: [ReferenceRecord]
    @StateObject private var state = Presentation()
    @RemileDismiss private var dismiss
    private final class Presentation: ObservableObject {
        @Published var preferred: UUID?
        @Published var align = false
        @Published var fields: [String: String] = [:]
    }
    private var ranked: [ReferenceRecord] { ReferenceMergePlan.ranked(records) }
    private var selected: ReferenceRecord? { records.first { $0.id == state.preferred } }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Merge references").font(.title2.weight(.semibold))
            let candidates = ranked
            RemileMenuPicker(title: "Base record", value: selected.map(baseLabel) ?? "Choose a record",
                             selection: $state.preferred, options: candidates.map { Optional($0.id) },
                             label: { id in candidates.first { $0.id == id }.map(baseLabel) ?? "Choose a record" })
            if let selected {
                Text(ReferenceText.display(state.fields["title"] ?? selected.title)).font(RemileType.callout.weight(.medium)).lineLimit(2)
                Text([ReferenceColumn.publication.value(selected), selected.year, "\(Set(records.flatMap(\.attachments).map(\.sha256)).count) PDFs kept"].filter { !$0.isEmpty }.joined(separator: " · ")).font(RemileType.caption).foregroundStyle(.secondary)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Missing details are filled automatically.").font(RemileType.caption).foregroundStyle(.secondary)
                    ForEach(ReferenceMergePlan.conflicts(records), id: \.self) { field in
                        VStack(alignment: .leading, spacing: 6) {
                            let title = ["doi": "DOI", "issn": "ISSN", "isbn": "ISBN", "url": "URL", "urldate": "Accessed", "journal": "Publication", "number": "Issue"][field] ?? field.capitalized
                            Text(title).font(RemileType.caption).foregroundStyle(.secondary)
                            let current = state.fields[field, default: ""]
                            let values = Array(Set(records.compactMap { $0.fields[field] })).sorted()
                            RemileMenuPicker(title: title, value: current.isEmpty ? "Choose a value" : ReferenceText.field(field, current),
                                             selection: Binding(get: { state.fields[field] ?? "" }, set: { state.fields[field] = $0 }),
                                             options: values, label: { value in
                                                 let text = ReferenceText.field(field, value)
                                                 guard let record = candidates.first(where: { $0.fields[field] == value }) else { return text }
                                                 return text + " · " + ReferenceMergePlan.status(record)
                                             }).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }.padding(.vertical, 4).scrollContentGutter()
            }
            if Set(records.map(\.library)).count > 1 { Toggle("Align metadata across libraries", isOn: $state.align) }
            Text("Extra entries are removed. PDFs are kept. Citation keys may change.").font(RemileType.caption).foregroundStyle(.secondary)
            if let error = model.error { Text(error).foregroundStyle(RemileStyle.warning).font(RemileType.caption) }
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(RemileActionStyle()).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Merge") { if let id = state.preferred { model.merge(records, preferred: id, alignMetadata: state.align, resolvedFields: state.fields) { dismiss() } } }
                    .buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(state.preferred == nil || model.busy).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 580, height: 490).background(RemileStyle.background).tint(RemileStyle.accent)
            .onAppear { state.preferred = ranked.first?.id; prepare() }
            .onChange(of: state.preferred) { prepare() }
    }
    private func baseLabel(_ record: ReferenceRecord) -> String {
        ReferenceMergePlan.status(record) + " · " + record.citationKey + (record.id == ranked.first?.id ? " · Recommended" : "")
    }
    private func prepare() { if let id = state.preferred { state.fields = ReferenceMergePlan.fields(records, preferred: id) } }
}
