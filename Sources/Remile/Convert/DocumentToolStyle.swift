import SwiftUI

struct DocumentToolHeader: View {
    let title: String
    let busy: Bool
    let close: () -> Void

    var body: some View {
        HStack {
            RemileDialogTitle(title)
            Spacer()
            Button(action: close) { SymbolIcon(systemName: "xmark") }
                .buttonStyle(RemileToolStyle()).keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close").remileHelp("Close")
                .disabled(busy)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, RemileControl.spacing)
        .background(RemileStyle.editorBar)
    }
}

struct DocumentToolEmptyState: View {
    let title: String
    let button: String
    let formats: String
    let choose: () -> Void

    var body: some View {
        VStack(spacing: RemileControl.rowSpacing) {
            Text(title).font(RemileType.heading)
            Text(formats)
                .font(RemileType.callout).foregroundStyle(RemileStyle.secondaryInk)
            Button(button, action: choose)
                .buttonStyle(RemileActionStyle(emphasis: .primary)).keyboardShortcut(.defaultAction)
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DocumentToolFileHeader: View {
    @Environment(\.workspaceVisualTheme) private var theme
    let count: Int
    let busy: Bool
    let add: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: RemileControl.spacing) {
                Text("Files").font(theme.panelHeadingFont).accessibilityAddTraits(.isHeader)
                Text(count.formatted()).font(RemileType.caption.monospacedDigit()).foregroundStyle(RemileStyle.secondaryInk)
                Spacer()
                Button(action: add) { SymbolIcon(systemName: "plus") }
                    .buttonStyle(RemileToolStyle()).disabled(busy)
                    .accessibilityLabel("Add files").remileHelp("Add files…")
            }
            if count > 1 {
                Text("Drag to reorder, or use the file’s menu.")
                    .font(RemileType.caption).foregroundStyle(theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, RemileControl.spacing)
        .accessibilityElement(children: .contain)
    }
}
