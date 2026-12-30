import SwiftUI

struct SearchFilterEditor: View {
    @Binding var draft: LibrarySearchFilter
    let folders: [LibraryFolder]
    let apply: () -> Void
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            RemileDialogTitle("Search filters")
            VStack(alignment: .leading, spacing: 6) {
                Text("Folder").font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                let folder = folders.first { $0.id == draft.folderID }
                RemileMenuPicker(title: "Folder", value: folder.map(folderTitle) ?? "All folders", selection: $draft.folderID,
                                 options: [nil] + folders.map { Optional($0.id) },
                                 label: { id in folders.first { $0.id == id }.map(folderTitle) ?? "All folders" },
                                 hint: { id in folders.first { $0.id == id }?.path ?? "All folders" })
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("File name").font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                TextField("File name contains", text: $draft.fileName, prompt: Text("Any file name"))
                    .labelsHidden().modifier(PreferenceFieldStyle()).onSubmit(apply)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Format").font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                RemileSegmentedControl(title: "Format", selection: $draft.kind,
                                       options: LibrarySearchFilter.Kind.allCases,
                                       label: { $0 == .all ? "All" : $0.rawValue },
                                       hint: { $0.rawValue })
            }
            Toggle("Require all words", isOn: $draft.requireAllWords)
            RemileActionRow {
                Button("Reset") { draft = .init() }
                    .buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(!draft.isActive)
                Button("Apply", action: apply).buttonStyle(RemileActionStyle(emphasis: .primary)).keyboardShortcut(.defaultAction)
            }
        }.font(theme.controlFont).labelStyle(.titleAndIcon).buttonStyle(RemileActionStyle())
            .padding(18).frame(width: RemileControl.compactPopoverWidth).background(theme.surface).tint(theme.accent)
    }

    private func folderTitle(_ folder: LibraryFolder) -> String {
        folders.contains { $0.id != folder.id && $0.name == folder.name } ? folder.path : folder.name
    }
}
