import SwiftUI

struct ReferenceSavePanel: View {
    let filename: String
    var passage: AssistantCitation? = nil
    var project: String? = nil
    let libraries: [ReferenceLibrary]
    @Binding var library: UUID
    var existingReference = false
    var busy: Bool
    var message: String?
    var cancel: () -> Void
    var save: () -> Void
    var saveAndCite: (() -> Void)? = nil
    var citeWithoutPassage: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                ActionArtwork(.saveReference).foregroundStyle(RemileStyle.accent)
                RemileDialogTitle(passage == nil ? "Save reference" : existingReference ? "Save passage" : "Save citation evidence")
            }
            Text(filename).font(RemileType.caption).foregroundStyle(.secondary).lineLimit(2).remileHelp(filename)
            if let passage {
                Text(passage.location.label).font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk)
                Text(passage.text).font(RemileType.callout).lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10).background(RemileStyle.surface)
            }
            if let project {
                Text("Citation destination · \(project)")
                    .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
            }
            if !existingReference {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Library").font(RemileType.caption).foregroundStyle(.secondary)
                    let name = libraries.first { $0.id == library }?.name ?? "Choose a library"
                    RemileMenuPicker(title: "Reference library", value: name, selection: $library,
                                     options: libraries.map(\.id), label: { id in libraries.first { $0.id == id }?.name ?? "" })
                        .disabled(busy || (!existingReference && libraries.isEmpty))
                }
            }
            if let message { Text(message).font(RemileType.caption).foregroundStyle(RemileStyle.warning).fixedSize(horizontal: false, vertical: true) }
            Divider()
            HStack {
                if busy { RemileProgress().controlSize(.small) }
                Spacer()
                Button("Cancel", action: cancel).buttonStyle(RemileActionStyle()).keyboardShortcut(.cancelAction).disabled(busy)
                Button(existingReference ? "Save passage" : "Save", action: save)
                    .buttonStyle(RemileActionStyle(emphasis: saveAndCite == nil && citeWithoutPassage == nil ? .primary : .standard))
                    .keyboardShortcut(saveAndCite == nil && citeWithoutPassage == nil ? .defaultAction : nil)
                    .disabled(busy || (!existingReference && libraries.isEmpty))
                if let citeWithoutPassage {
                    Button("Cite saved reference…", action: citeWithoutPassage)
                        .buttonStyle(RemileActionStyle(emphasis: .primary)).keyboardShortcut(.defaultAction).disabled(busy)
                } else if let saveAndCite {
                    Button(existingReference ? "Save passage and cite…" : "Save and cite…", action: saveAndCite)
                        .buttonStyle(RemileActionStyle(emphasis: .primary)).keyboardShortcut(.defaultAction).disabled(busy || (!existingReference && libraries.isEmpty))
                }
            }
        }.padding(22).frame(width: 420).background(RemileStyle.background).tint(RemileStyle.accent)
    }
}
