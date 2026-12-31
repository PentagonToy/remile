import SwiftUI

struct ReferenceEditor: View {
    @State private var enteredKey = ""
    @Environment(\.workspaceVisualTheme) private var visualTheme
    @ObservedObject var model: ReferenceModel
    let existing: Bool
    @StateObject private var state: Presentation
    private final class Presentation: ObservableObject {
        @Published var draft: ReferenceRecord
        @Published var citation: String
        @Published var citationMode: Bool
        @Published var error: String?
        init(record: ReferenceRecord?, citation: String) { draft = record ?? ReferenceRecord(); self.citation = citation; citationMode = !citation.isEmpty }
    }
    @RemileDismiss private var dismiss
    init(model: ReferenceModel, record: ReferenceRecord? = nil, citation: String = "") {
        self.model = model; existing = record != nil
        _state = StateObject(wrappedValue: Presentation(record: record, citation: citation))
    }
    var body: some View {
        VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle(existing ? "Edit reference" : "Add reference")
                Spacer(minLength: RemileControl.spacing)
            }
            RemileSegmentedControl(title: "Entry", selection: Binding(get: { state.citationMode }, set: selectMode),
                                   options: [false, true], label: { $0 ? "BibTeX" : "Details" })
                .padding(.horizontal, RemileDialogSize.margin).padding(.vertical, 12)
            WorkspaceRule(subdued: true)
            if state.citationMode {
                VStack(alignment: .leading, spacing: 8) {
                    TextEditor(text: $state.citation).font(.system(size: 13, design: .monospaced)).frame(maxHeight: .infinity).scrollContentBackground(.hidden).padding(8).background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: visualTheme.cardRadius))
                    Text("Edit one BibTeX entry.").font(RemileType.caption).foregroundStyle(.secondary)
                }.padding(RemileDialogSize.margin).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView { Form {
                    TextField("Title", text: field("title"))
                    TextField("Authors", text: field("author"), prompt: Text("Separate names with and"))
                    TextField("Year", text: field("year"))
                    if existing {
                        if state.draft.citationKeyPending == true { TextField("Citation key", text: $enteredKey, prompt: Text("Metadata needed")) }
                        else { TextField("Citation key", text: $state.draft.key) }
                    }
                    else { LabeledContent("Citation key", value: ReferenceKeyRule.current.key(for: state.draft)).font(RemileType.caption) }
                    TextField("Journal / book", text: field("journal"))
                    DisclosureGroup("Publication details") {
                        ForEach(["publisher", "booktitle", "editor", "date", "volume", "number", "pages", "edition", "series", "address", "school", "institution", "organization"], id: \.self) { name in
                            TextField(["number": "Issue", "booktitle": "Book / proceedings", "address": "Place", "organization": "Organisation", "school": "University" ][name] ?? name.capitalized, text: field(name))
                        }
                    }
                    DisclosureGroup("Identifiers and details") {
                        ForEach(["isbn", "issn", "pmid", "pmcid", "urldate", "language", "keywords", "license"], id: \.self) { name in
                            TextField(["isbn": "ISBN", "issn": "ISSN", "pmid": "PMID", "pmcid": "PMCID", "urldate": "Accessed", "license": "Licence"][name] ?? name.capitalized, text: field(name))
                        }
                    }
                    TextField("DOI", text: field("doi"))
                    TextField("URL", text: field("url"))
                    TextField("Abstract", text: field("abstract"), axis: .vertical).lineLimit(3...8)
                    TextField("Notes", text: field("note"), axis: .vertical).lineLimit(2...4)
                    LabeledContent("Type") {
                        RemileMenuPicker(title: "Type", value: ReferenceKind.classify(state.draft).label,
                                         selection: Binding(get: { ReferenceKind.classify(state.draft) },
                                                            set: { state.draft = $0.applying(to: state.draft) }),
                                         options: ReferenceKind.allCases, label: \.label)
                    }
                    if ReferenceKind.classify(state.draft) == .other { TextField("BibTeX type", text: $state.draft.type) }
                }.modifier(PreferenceFieldStyle()) }.padding(RemileDialogSize.margin).frame(maxHeight: .infinity)
            }
            RemileActionBar {
                VStack(alignment: .leading, spacing: 4) {
                    if let error = state.error { Text(error) }
                    if let error = model.error { Text(error) }
                }.foregroundStyle(RemileStyle.warning).font(RemileType.caption)
                    .fixedSize(horizontal: false, vertical: true)
            } actions: {
                if model.busy { RemileProgress().controlSize(.small).accessibilityLabel("Updating Reference") }
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(RemileActionStyle(emphasis: .quiet)).keyboardShortcut(.cancelAction)
                Button("Save") { save() }.buttonStyle(RemileActionStyle(emphasis: .primary)).keyboardShortcut(.defaultAction).disabled(model.busy)
            }
        }.remileDialogSize(.form, height: 510).background(RemileStyle.background).tint(RemileStyle.accent)
    }
    private func field(_ name: String) -> Binding<String> { Binding(get: { state.draft.fields[name] ?? "" }, set: { state.draft.fields[name] = $0 }) }
    private func selectMode(_ citationMode: Bool) {
        guard citationMode != state.citationMode else { return }
        do {
            if citationMode {
                guard state.draft.citationKeyPending != true else { throw ReferenceFailure("Finish the reference metadata or set a citation key first.") }
                state.citation = try ReferenceBibTeX.export([state.draft])
            }
            else { state.draft = try ReferenceBibTeX.applying(state.citation, to: state.draft) }
            state.error = nil; state.citationMode = citationMode
        } catch { state.error = error.localizedDescription }
    }
    private func save() {
        do {
            if state.citationMode {
                state.draft = try ReferenceBibTeX.applying(state.citation, to: state.draft)
            }
            if state.draft.citationKeyPending == true, !enteredKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                state.draft.key = enteredKey.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !state.draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, state.draft.fields["title"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { throw ReferenceFailure("Add a title before saving.") }
            _ = try ReferenceBibTeX.export([state.draft]); state.error = nil
            model.save(state.draft, existing: existing, renameKey: existing, onSaved: { dismiss() })
        } catch { state.error = error.localizedDescription }
    }
}
