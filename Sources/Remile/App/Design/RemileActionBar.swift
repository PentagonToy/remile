import SwiftUI

struct RemileActionRow<Actions: View>: View {
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: RemileControl.spacing, content: actions)
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .trailing, spacing: RemileControl.spacing, content: actions)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

struct RemileActionBar<Context: View, Actions: View>: View {
    @Environment(\.workspaceVisualTheme) private var theme
    @ViewBuilder let context: () -> Context
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceRule()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: RemileControl.spacing) {
                    context().fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: RemileControl.spacing)
                    HStack(spacing: RemileControl.spacing, content: actions)
                        .fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: RemileControl.spacing) {
                    context()
                    RemileActionRow(actions: actions)
                }
            }
            .padding(.horizontal, RemileDialogSize.margin)
            .padding(.vertical, RemileControl.spacing)
        }
        .background(theme.toolbar)
    }
}
