import SwiftUI

struct SearchFilterEditor: View {
    @Binding var draft: LibrarySearchFilter
    let folders: [LibraryFolder]
    let hasActiveFilters: Bool
    let apply: () -> Void
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RemileDialogTitle("Search filters")
            LabeledContent("Folder") {
                let folder = folders.first { $0.id == draft.folderID }
                RemileMenuPicker(title: "Folder", value: folder.map(folderTitle) ?? "All folders", selection: $draft.folderID,
                                 options: [nil] + folders.map { Optional($0.id) },
                                 label: { id in folders.first { $0.id == id }.map(folderTitle) ?? "All folders" },
                                 hint: { id in folders.first { $0.id == id }?.path ?? "All folders" })
            }
            LabeledContent("File name") {
                TextField("File name contains", text: $draft.fileName, prompt: Text("Contains any text"))
                    .labelsHidden().modifier(PreferenceFieldStyle()).onSubmit(apply)
            }
            LabeledContent("Format") {
                RemileMenuPicker(title: "Format", value: draft.kind.rawValue, selection: $draft.kind,
                                 options: LibrarySearchFilter.Kind.allCases, label: \.rawValue)
            }
            Toggle("Require all words", isOn: $draft.requireAllWords)
            HStack {
                Button("Clear filters") { draft = .init(); apply() }.disabled(!draft.isActive && !hasActiveFilters)
                Spacer()
                Button("Apply", action: apply).buttonStyle(RemileActionStyle(emphasis: .primary)).keyboardShortcut(.defaultAction)
            }
        }.font(theme.controlFont).labelStyle(.titleAndIcon).buttonStyle(RemileActionStyle())
            .padding(18).frame(width: 310).background(RemileStyle.background).tint(RemileStyle.accent)
    }

    private func folderTitle(_ folder: LibraryFolder) -> String {
        folders.contains { $0.id != folder.id && $0.name == folder.name } ? folder.path : folder.name
    }
}
