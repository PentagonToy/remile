import SwiftUI

struct ReferenceSettings: View {
    var embedded = false
    @AppStorage(ReferenceKeyRule.preference) private var rule = ReferenceKeyRule.surnameYearWord.rawValue
    @AppStorage(ReferenceColumnWidths.preference) private var columnWidths = "{}"
    @AppStorage(ReferenceColumn.preference) private var columns = ReferenceColumn.defaults
    @AppStorage(ReferenceExport.abstractPreference) private var abstract = false
    var body: some View {
        PreferencePage {
            if !embedded { Text("Reference settings").font(RemileType.heading) }
            PreferenceSection("New citation keys") {
                VStack(spacing: 5) {
                    ForEach(ReferenceKeyRule.allCases, id: \.self) { format in
                        let selected = rule == format.rawValue
                        Button { rule = format.rawValue } label: {
                            HStack {
                                Text(format.label)
                                Spacer(minLength: 6)
                                Text(format.example).font(.system(.caption, design: .monospaced))
                                PreferenceSelectionMark(selected: selected)
                            }
                        }.buttonStyle(PreferenceChoiceStyle(selected: selected))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            PreferenceSection("List columns") {
                ForEach(ReferenceColumn.allCases) { column in
                    Toggle(column.label, isOn: Binding(get: { ReferenceColumn.visible(columns).contains(column) }, set: { enabled in
                        var selected = Set(ReferenceColumn.visible(columns)); if enabled { selected.insert(column) } else { selected.remove(column) }
                        columns = ReferenceColumn.allCases.filter { selected.contains($0) }.map(\.rawValue).joined(separator: ",")
                    })).disabled(column == .title)
                }
                WorkspaceRule(subdued: true)
                Button("Reset widths") { columnWidths = "{}" }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            PreferenceSection("BibTeX") {
                HStack(spacing: RemileControl.spacing / 2) {
                    Toggle("Include abstract in BibTeX", isOn: $abstract)
                    PreferenceHelp("About BibTeX abstracts", text: "Controls whether abstracts are included when you copy or export BibTeX. Imported abstracts are kept in the library.")
                }
            }
        }.frame(width: embedded ? nil : 410, height: embedded ? nil : 570)
    }
}
