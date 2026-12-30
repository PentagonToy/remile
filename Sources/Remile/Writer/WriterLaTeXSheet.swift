import SwiftUI

struct WriterLaTeXSheet: View {
    @Binding var source: String
    let cancel: () -> Void
    let insert: (String) -> Void
    @FocusState private var editing: Bool
    @Environment(\.workspaceVisualTheme) private var theme
    var body: some View {
        let tooLong = source.utf8.count > 10_000
        return VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle("Insert equation")
                Spacer(minLength: RemileControl.spacing)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("LaTeX source").font(RemileType.callout.weight(.semibold))
                TextEditor(text: $source).font(.system(.body, design: .monospaced))
                    .scrollContentBackground(.hidden).focused($editing).accessibilityLabel("LaTeX source")
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(8)
                    .background(theme.field, in: RoundedRectangle(cornerRadius: theme.controlRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: theme.controlRadius)
                            .strokeBorder(RemileStyle.ink.opacity(theme == .retro ? 0.32 : 0.15)).allowsHitTesting(false)
                    }
            }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            RemileActionBar {
                if tooLong {
                    Text("Equation source must be 10,000 bytes or less.")
                        .font(RemileType.caption).foregroundStyle(RemileStyle.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } actions: {
                Button("Cancel", role: .cancel, action: cancel)
                    .buttonStyle(RemileActionStyle(emphasis: .quiet)).keyboardShortcut(.cancelAction)
                Button("Insert") { insert(source) }.buttonStyle(RemileActionStyle(emphasis: .primary))
                    .disabled(tooLong || source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).keyboardShortcut(.defaultAction)
            }
        }.remileDialogSize(.form, height: 300).background(theme.pane).tint(RemileStyle.accent)
            .onAppear { editing = true }
    }
}
