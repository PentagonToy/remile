import SwiftUI

struct WriterLaTeXSheet: View {
    @Binding var source: String
    let cancel: () -> Void
    let insert: (String) -> Void
    @FocusState private var editing: Bool
    @Environment(\.workspaceVisualTheme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Insert equation").font(RemileType.heading).accessibilityAddTraits(.isHeader)
            TextEditor(text: $source).font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden).focused($editing).accessibilityLabel("LaTeX source")
                .frame(maxWidth: .infinity).frame(height: 120).padding(8)
                .background(theme.field, in: RoundedRectangle(cornerRadius: theme.controlRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: theme.controlRadius)
                        .strokeBorder(RemileStyle.ink.opacity(theme == .retro ? 0.32 : 0.15)).allowsHitTesting(false)
                }
            HStack {
                Button("Cancel", action: cancel).buttonStyle(RemileActionStyle()).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Insert") { insert(source) }.buttonStyle(RemileActionStyle(emphasis: .primary))
                    .disabled(source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 440).background(theme.pane).tint(RemileStyle.accent)
            .onAppear { editing = true }
    }
}
