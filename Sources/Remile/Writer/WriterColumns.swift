import SwiftUI

struct WriterColumns: View {
    @ObservedObject var model: WriterModel
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            ForEach(1...2, id: \.self) { count in
                Button {
                    var page = model.pageStyle; page.columns = count; model.setPageStyle(page)
                } label: {
                    VStack(spacing: 8) {
                        symbol(count).frame(height: 28)
                        Text(count == 1 ? "1 column" : "2 columns")
                    }.frame(maxWidth: .infinity).frame(height: 66)
                    .foregroundStyle(RemileStyle.ink)
                    .background(model.pageStyle.columnCount == count ? RemileStyle.accent.opacity(0.15) : theme.field,
                                in: RoundedRectangle(cornerRadius: theme.controlRadius))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(count == 1 ? "1 column" : "2 columns")
                    .accessibilityAddTraits(model.pageStyle.columnCount == count ? .isSelected : [])
                    .remileHelp(count == 1 ? "One column for this document" : "Two columns for this document")
            }
        }.font(theme.controlFont)
    }
    private func symbol(_ count: Int) -> some View {
        SymbolIcon(systemName: count == 1 ? "rectangle" : "rectangle.split.2x1", slot: 24, pointSize: 20)
            .accessibilityHidden(true)
    }
}
