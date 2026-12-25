import SwiftUI

struct SearchResultNavigation: View {
    let position: Int
    let count: Int
    let move: (Int) -> Void

    func metadata(_ location: String) -> some View {
        HStack(spacing: 4) {
            Text(location).lineLimit(1)
            Text("·").accessibilityHidden(true)
            Text("Result \(position + 1) of \(count)").fixedSize()
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Button { move(-1) } label: { SymbolIcon(systemName: "chevron.up") }
                .disabled(position == 0).accessibilityLabel("Previous result").remileHelp("Previous result")
            Button { move(1) } label: { SymbolIcon(systemName: "chevron.down") }
                .disabled(position + 1 == count).accessibilityLabel("Next result").remileHelp("Next result")
        }.buttonStyle(RemileToolStyle()).fixedSize()
    }
}

/// Keep the PDF's identity and document alive when Ask opens or closes.
struct SearchPreviewSplit<Assistant: View, Preview: View>: View {
    var askPresented: Bool
    var label = "Ask panel"
    var revealToken = ""
    var preferAskWhenNarrow = false
    @ViewBuilder var assistant: () -> Assistant
    @ViewBuilder var preview: () -> Preview
    @RemileMotionDisabled private var reduceMotion
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        ReaderSplit(side: .trailing, isPresented: askPresented, animatesResizing: false, initial: 320, minimum: 260, maximum: 440, minimumContent: 280, preferPaneWhenNarrow: preferAskWhenNarrow, label: label, revealToken: revealToken, paneSurface: theme.pane, overlaysBoundary: true, pane: {
            ZStack {
                if askPresented { assistant().modifier(RemileNavigationContent()).transition(RemileMotion.arrival) }
            }.animation(reduceMotion ? nil : RemileMotion.panel, value: askPresented)
        }, content: {
            preview().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        })
    }
}
