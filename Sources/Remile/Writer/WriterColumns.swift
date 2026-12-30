import SwiftUI

struct WriterColumns: View {
    @ObservedObject var model: WriterModel
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(1...2, id: \.self) { count in
                let selected = model.pageStyle.columnCount == count
                Button {
                    var page = model.pageStyle; page.columns = count; model.setPageStyle(page)
                } label: {
                    HStack(spacing: RemileControl.spacing) {
                        symbol(count)
                        Text(count == 1 ? "1 column" : "2 columns")
                            .font(theme.controlFont.weight(selected ? .semibold : .regular))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity).frame(height: RemileControl.height)
                    .foregroundStyle(selected ? (theme == .pop ? theme.primaryInk : theme.ink) : theme.secondaryInk)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: theme.controlRadius)
                                .fill(theme == .pop ? theme.primaryFill : theme.accent.opacity(0.22))
                                .overlay {
                                    if theme == .retro {
                                        RoundedRectangle(cornerRadius: theme.controlRadius)
                                            .strokeBorder(RemileStyle.accent.opacity(0.7))
                                    }
                                }
                                .popFrame(theme == .pop, radius: theme.controlRadius)
                                .padding(2)
                        }
                    }
                    .contentShape(Rectangle())
                }.buttonStyle(RemilePressStyle())
                    .modifier(RemilePointerFeedback(horizontalInset: 2, verticalInset: 2))
                    .accessibilityLabel(count == 1 ? "1 column" : "2 columns")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .remileHelp(count == 1 ? "One column for this document" : "Two columns for this document")
            }
        }
        .background(theme.field, in: RoundedRectangle(cornerRadius: theme.controlRadius))
        .popFrame(theme == .pop, radius: theme.controlRadius)
        .overlay {
            if theme == .retro {
                RoundedRectangle(cornerRadius: theme.controlRadius)
                    .strokeBorder(RemileStyle.ink.opacity(0.22)).allowsHitTesting(false)
            }
        }
    }
    private func symbol(_ count: Int) -> some View {
        SymbolIcon(systemName: count == 1 ? "rectangle" : "rectangle.split.2x1")
            .accessibilityHidden(true)
    }
}
