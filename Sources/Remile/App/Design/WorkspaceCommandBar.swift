import SwiftUI

/// The command row belongs to the current workspace, below the destination tabs.
struct WorkspaceCommandBar<Content: View>: View {
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.remileDialogViewport) private var dialogViewport
    var emphasized = true
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: RemileControl.spacing, content: content)
                .font(theme.controlFont)
                .buttonStyle(RemileToolStyle())
                .padding(.horizontal, dialogViewport == nil ? 14 : RemileDialogSize.margin)
                .padding(.vertical, 7)
            WorkspaceRule(emphasized: emphasized)
        }
        .background(theme.toolbar)
    }
}

struct WorkspaceQueryField<Field: View>: View {
    let hasQuery: Bool
    var isFocused: Bool
    var minimumWidth: CGFloat = 140
    var minimumHeight: CGFloat = 34
    var compact = false
    let clear: () -> Void
    @ViewBuilder let field: () -> Field
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: compact ? 4 : RemileControl.spacing) {
            SymbolIcon(systemName: "magnifyingglass")
                .foregroundStyle(RemileStyle.secondaryInk)
                .accessibilityHidden(true)
            field().textFieldStyle(.plain)
            if hasQuery {
                Button(action: clear) {
                    SymbolIcon(systemName: "xmark.circle.fill", pointSize: RemileSymbol.detailSize)
                }
                .buttonStyle(RemileToolStyle())
                .accessibilityLabel("Clear search")
                .remileHelp("Clear search")
            }
        }
        .font(theme.controlFont)
        .padding(.leading, compact ? 5 : 9)
        .padding(.trailing, hasQuery ? 2 : compact ? 5 : 9)
        .frame(minWidth: minimumWidth, minHeight: minimumHeight)
        .background(theme.field, in: RoundedRectangle(cornerRadius: theme.controlRadius))
        .overlay {
            let outline = theme == .pop ? RemilePop.edge : theme.ink.opacity(contrast == .increased ? 0.60 : 0.45)
            RoundedRectangle(cornerRadius: theme.controlRadius)
                .strokeBorder(isFocused ? theme.accent : outline, lineWidth: isFocused ? 2 : theme == .pop ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            if theme == .retro {
                Rectangle().fill(RemileStyle.ink.opacity(0.13)).frame(height: 1)
                    .padding(.horizontal, 2).padding(.top, 1).allowsHitTesting(false)
            }
        }
    }
}
