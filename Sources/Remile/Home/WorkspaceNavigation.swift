import SwiftUI

/// The same destinations remain available above libraries and open documents.
struct WorkspaceNavigation: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @ObservedObject var model: HomeModel
    @ObservedObject private var overleaf: OverleafLibrary
    @ObservedObject private var libraryReader: ReadingSession

    init(model: HomeModel) {
        self.model = model
        overleaf = model.overleaf
        libraryReader = model.libraryReader
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(showsDocumentLabels: true)
            bar(showsDocumentLabels: false)
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .background(RemileStyle.sidebar)
        .overlay(alignment: .bottom) {
            if contrast == .increased {
                Rectangle().fill(RemileStyle.divider(contrast)).frame(height: 1)
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Workspaces")
    }

    private func bar(showsDocumentLabels: Bool) -> some View {
        let showsOverleafEditor = model.showsEditor && model.overleafProject != nil
        return HStack(spacing: 4) {
            destination(.home, "Home", symbol: "house")
            destination(.search, "Search", symbol: "magnifyingglass").tourTarget("search")
            destination(.reference, "Reference", symbol: "books.vertical").tourTarget("reference")
            item("Overleaf", selected: overleaf.browsing || showsOverleafEditor, action: model.showOverleaf) { OverleafMark() }.tourTarget("overleaf")
            destination(.extensions, "Extensions", symbol: "puzzlepiece.extension", showsLabel: showsDocumentLabels)
            Spacer(minLength: 8)
            if model.hasEditor {
                item(model.texProject == nil ? (model.writer == nil ? "Document" : "Writer") : "Editor",
                     showsLabel: showsDocumentLabels, selected: model.showsEditor && !showsOverleafEditor, action: model.resumeEditor) {
                    SymbolIcon(systemName: "square.and.pencil")
                }
                .accessibilityIdentifier("workspace.editor")
                .contextMenu { Button("Close Document", action: model.closeEditor) }
            }
            if libraryReader.url != nil {
                item(libraryReader.url?.pathExtension.lowercased() == "pdf" ? "PDF" : "Reading", showsLabel: showsDocumentLabels, selected: model.showsLibraryDocument, action: model.resumeLibraryDocument) {
                    SymbolIcon(systemName: "doc.richtext")
                }
                .accessibilityIdentifier("workspace.libraryDocument")
                .contextMenu { Button("Close Document", action: model.closeLibraryDocument) }
            }
            item("Settings", showsLabel: false, action: { model.settingsPresented = true }) { SymbolIcon(systemName: "gearshape") }.tourTarget("settings")
            item("User guide", showsLabel: false, action: { model.guidePresented = true }) { SymbolIcon(systemName: "book.closed") }.tourTarget("guide")
        }
    }

    private func destination(_ destination: HomeModel.Page, _ title: String, symbol: String, showsLabel: Bool = true) -> some View {
        item(title, showsLabel: showsLabel,
             selected: !model.showsEditor && !model.showsLibraryDocument && !overleaf.browsing && model.page == destination,
             action: { model.activateWorkspace(destination) }) { SymbolIcon(systemName: symbol) }
    }

    private func item<Icon: View>(_ title: String, showsLabel: Bool = true, selected: Bool = false,
                                  action: @escaping () -> Void, @ViewBuilder icon: () -> Icon) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                icon().frame(width: RemileControl.iconSlot).foregroundStyle(selected ? RemileStyle.accent : RemileStyle.ink)
                if showsLabel { Text(title).lineLimit(1) }
            }
            .font(RemileType.control.weight(selected ? .semibold : .regular))
            .foregroundStyle(RemileStyle.ink)
            .padding(.horizontal, showsLabel ? 6 : 4)
            .frame(minWidth: RemileControl.toolHit, minHeight: 34)
            .background(selected ? RemileStyle.accent.opacity(0.13) : .clear,
                        in: RoundedRectangle(cornerRadius: RemileRadius.control))
        }
        .fixedSize()
        .buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
        .accessibilityLabel(title).accessibilityAddTraits(selected ? .isSelected : [])
        .remileHelp(title)
    }
}
