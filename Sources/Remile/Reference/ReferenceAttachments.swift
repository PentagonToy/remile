import SwiftUI

struct ReferenceAttachments: View {
    @ObservedObject var model: ReferenceModel
    let recordID: UUID
    @RemileDismiss private var dismiss
    @StateObject private var state = Presentation()
    private final class Presentation: ObservableObject { @Published var selected = Set<UUID>() }
    private var record: ReferenceRecord? { model.records.first { $0.id == recordID } }
    var body: some View {
        let attachments = record?.attachments ?? []
        return VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle("Attachments")
                Spacer()
                if !attachments.isEmpty {
                    Button(state.selected.count == attachments.count ? "Deselect all" : "Select all") {
                        if state.selected.count == attachments.count { state.selected.removeAll() }
                        else { state.selected = Set(attachments.map(\.id)) }
                    }
                    .buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(model.busy)
                }
            }
            if attachments.isEmpty {
                RemileEmptyState("No attachments")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(attachments) { file in
                            Toggle(isOn: Binding(get: { state.selected.contains(file.id) }, set: { if $0 { state.selected.insert(file.id) } else { state.selected.remove(file.id) } })) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(file.name).fixedSize(horizontal: false, vertical: true)
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(file.bytes), countStyle: .file))
                                        .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.toggleStyle(RemileCheckboxStyle()).padding(.vertical, RemileControl.spacing)
                                .accessibilityLabel("Select " + file.name)
                            if file.id != attachments.last?.id { WorkspaceRule(subdued: true) }
                        }
                    }.padding(.horizontal, RemileDialogSize.margin).scrollContentGutter()
                }.scrollBounceBehavior(.basedOnSize)
            }
            RemileActionBar {
                VStack(alignment: .leading, spacing: 4) {
                    if !state.selected.isEmpty {
                        Text("\(state.selected.count) selected").font(RemileType.caption.weight(.semibold))
                    }
                    Text("Original files stay unchanged.")
                        .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                    if let error = model.error { Text(error).font(RemileType.caption).foregroundStyle(RemileStyle.warning) }
                }.fixedSize(horizontal: false, vertical: true)
            } actions: {
                Button("Close") { dismiss() }.buttonStyle(RemileActionStyle(emphasis: .quiet)).keyboardShortcut(.cancelAction)
                Button(state.selected.isEmpty ? "Remove selected" : "Remove \(state.selected.count)", role: .destructive) {
                    if let record { model.removeAttachments(state.selected, from: record) { dismiss() } }
                }.buttonStyle(RemileActionStyle()).disabled(state.selected.isEmpty || model.busy)
                    .remileHelp("Remove selected attachments from this reference")
            }
        }.remileDialogSize(.management, height: 360).background(RemileStyle.background).tint(RemileStyle.accent)
    }
}
