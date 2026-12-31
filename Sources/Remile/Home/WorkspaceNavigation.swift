import SwiftUI

/// The same destinations remain available above libraries and open documents.
struct WorkspaceNavigation: View {
    @Environment(\.workspaceVisualTheme) private var theme
    @ObservedObject var model: HomeModel
    @ObservedObject private var overleaf: OverleafLibrary
    @ObservedObject private var libraryReader: ReadingSession

    init(model: HomeModel) {
        self.model = model
        overleaf = model.overleaf
        libraryReader = model.libraryReader
    }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                bar(showsCoreLabels: true, showsOtherLabels: true)
                bar(showsCoreLabels: true, showsOtherLabels: false)
                bar(showsCoreLabels: false, showsOtherLabels: false)
            }
            .padding(.horizontal, 12)
            Rectangle().fill(theme == .pop ? RemilePop.edge : theme.navigationInk.opacity(0.23))
                .frame(height: theme == .pop ? 1.5 : 1)
                .frame(height: 1.5, alignment: .top)
                .allowsHitTesting(false)
        }
        .background(theme.navigation)
        .accessibilityElement(children: .contain).accessibilityLabel("Workspaces")
    }

    private func bar(showsCoreLabels: Bool, showsOtherLabels: Bool) -> some View {
        let showsOverleafEditor = model.showsEditor && model.overleafProject != nil
        return HStack(spacing: 3) {
            RemileBrand.wordmark(in: theme)
                .foregroundStyle(theme.navigationInk)
                .fixedSize()
                .accessibilityHidden(true)
            navigationDivider.padding(.horizontal, 7)
            destination(.home, "Home", symbol: "house", showsLabel: showsCoreLabels)
            destination(.search, "Search", symbol: "magnifyingglass", showsLabel: showsCoreLabels).tourTarget("search")
            destination(.surf, "Surf", symbol: "water.waves", showsLabel: showsCoreLabels).tourTarget("surf")
            destination(.reference, "Reference", symbol: "books.vertical", showsLabel: showsCoreLabels).tourTarget("reference")
            item("Overleaf", showsLabel: showsOtherLabels, selected: overleaf.browsing || showsOverleafEditor, action: model.showOverleaf) { OverleafMark() }.tourTarget("overleaf")
            item("Shelter", showsLabel: showsOtherLabels, selected: model.showsShelter,
                 action: { model.showWorkspace(.shelter) }) { ActionArtwork(.shelter) }
                .accessibilityIdentifier("workspace.shelter").tourTarget("shelter")
            destination(.extensions, "Extensions", symbol: "puzzlepiece.extension", showsLabel: showsOtherLabels)
            Spacer(minLength: 8)
            if model.hasEditor {
                item(model.texProject == nil ? (model.writer == nil ? "Document" : "Writer") : "Editor",
                     showsLabel: showsOtherLabels, selected: model.showsEditor && !showsOverleafEditor, action: model.resumeEditor) {
                    if model.texProject != nil { SymbolIcon(systemName: "chevron.left.forwardslash.chevron.right", artwork: .latexProject) }
                    else if model.writer != nil { SymbolIcon(systemName: "text.alignleft") }
                    else { SymbolIcon(systemName: "square.and.pencil") }
                }
                .accessibilityIdentifier("workspace.editor")
                .contextMenu { Button("Close Document", action: model.closeEditor) }
            }
            if libraryReader.url != nil {
                item(libraryReader.url?.pathExtension.lowercased() == "pdf" ? "PDF" : "Reading", showsLabel: showsOtherLabels, selected: model.showsLibraryDocument, action: model.resumeLibraryDocument) {
                    SymbolIcon(systemName: "doc.richtext", artwork: libraryReader.url.flatMap { HomeDocumentKind(url: $0, overleaf: false).artwork })
                }
                .accessibilityIdentifier("workspace.libraryDocument")
                .contextMenu { Button("Close Document", action: model.closeLibraryDocument) }
            }
            navigationDivider.padding(.horizontal, 4)
            item("Settings", showsLabel: false, action: { model.settingsPresented = true }) { SymbolIcon(systemName: "gearshape") }.tourTarget("settings")
            item("User guide", showsLabel: false, action: { model.guidePresented = true }) { SymbolIcon(systemName: "book.closed") }.tourTarget("guide")
        }
    }

    private var navigationDivider: some View {
        Rectangle().fill(theme.navigationInk.opacity(0.32)).frame(width: 1, height: 17)
            .accessibilityHidden(true).allowsHitTesting(false)
    }

    private func destination(_ destination: HomeModel.Page, _ title: String, symbol: String, showsLabel: Bool = true) -> some View {
        item(title, showsLabel: showsLabel,
             selected: !model.showsEditor && !model.showsLibraryDocument && !overleaf.browsing && model.page == destination,
             action: { model.activateWorkspace(destination) }) {
            SymbolIcon(systemName: symbol, pointSize: destination == .surf ? RemileSymbol.navigationSurfSize : RemileSymbol.size)
        }
    }

    private func item<Icon: View>(_ title: String, showsLabel: Bool = true, selected: Bool = false,
                                  action: @escaping () -> Void, @ViewBuilder icon: () -> Icon) -> some View {
        let popSelected = theme == .pop && selected
        let labelColor = popSelected ? theme.primaryInk : theme.navigationInk
        let labelGap: CGFloat = 5
        let inset = showsLabel ? RemileControl.spacing : RemileControl.tabVerticalInset
        let width = showsLabel
            ? RemileControl.iconSlot + labelGap + RemileControl.labelWidth(title) + 2 * inset
            : RemileControl.toolHit
        return Button(action: action) {
            HStack(spacing: labelGap) {
                icon().scaleEffect(RemileSymbol.navigationScale).frame(width: RemileControl.iconSlot)
                    .foregroundStyle(theme == .pop ? labelColor : selected ? theme.accent : theme.secondaryInk)
                if showsLabel { Text(title).lineLimit(1) }
            }
            .font(theme.controlFont.weight(selected ? .semibold : .regular))
            .foregroundStyle(labelColor)
            // The icon slot leaves more space before the first stroke than the label leaves after its last letter.
            .offset(x: showsLabel ? -1 : 0)
            .padding(.horizontal, inset)
            .frame(minWidth: width, minHeight: RemileControl.workspaceBarHeight)
            .modifier(WorkspaceTabSelection(selected: selected && theme != .pop, verticalInset: RemileControl.tabVerticalInset))
            .background {
                if popSelected {
                    theme.primaryFill
                        .popFrame(radius: theme.controlRadius, depth: 2)
                        .padding(.horizontal, WorkspaceTabSelection.borderInset)
                        .padding(.vertical, RemileControl.tabVerticalInset)
                }
            }
            .contentShape(Rectangle())
        }
        .fixedSize()
        .buttonStyle(RemilePressStyle())
        .modifier(RemilePointerFeedback(horizontalInset: WorkspaceTabSelection.borderInset, verticalInset: RemileControl.tabVerticalInset))
        .accessibilityLabel(title).accessibilityAddTraits(selected ? .isSelected : [])
        .remileHelp(title)
    }
}
