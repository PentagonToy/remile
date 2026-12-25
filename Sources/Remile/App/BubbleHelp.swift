import SwiftUI

/// Detail shown only after an explicit click. Hover hints use remileHelp.
struct HelpBubbleContent: View {
    let text: String
    @Environment(\.workspaceVisualTheme) private var theme
    private let style = HelpBubbleStyle.standard
    var body: some View {
        Text(text).font(theme.controlFont).fixedSize(horizontal: false, vertical: true)
            .padding(style.padding).frame(width: style.width, alignment: .leading).background(theme.canvas)
            .accessibilityAddTraits(.isStaticText)
    }
}

struct PreferenceHelp: View {
    let title: String
    let text: String
    @State private var showsHelp = false

    init(_ title: String, text: String) {
        self.title = title
        self.text = text
    }

    var body: some View {
        Button { showsHelp.toggle() } label: {
            SymbolIcon(systemName: "questionmark.circle", pointSize: RemileSymbol.detailSize)
                .frame(width: RemileControl.toolHit, height: RemileControl.toolHit)
                .contentShape(Rectangle())
        }
        .buttonStyle(RemileToolStyle())
        .accessibilityLabel(title)
        .remilePopover(isPresented: $showsHelp, dismissOnTriggerClick: true) { HelpBubbleContent(text: text) }
    }
}
