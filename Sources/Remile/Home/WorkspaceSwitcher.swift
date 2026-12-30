import SwiftUI

struct WorkspaceSwitcher: View {
    @ObservedObject var model: HomeModel
    @ObservedObject private var libraryReader: ReadingSession
    @Environment(\.workspaceVisualTheme) private var theme
    @State private var showsChoices = false

    private enum Destination: String {
        case home = "Home", search = "Search", surf = "Surf", reference = "Reference", overleaf = "Overleaf Library"
        case shelter = "Shelter", extensions = "Extensions", editor = "Resume Editor", reader = "Resume Reading"
        case closeEditor = "Close Editor Document", closeReader = "Close Reading Document"
        case settings = "Settings", guide = "User Guide"
    }

    init(model: HomeModel) {
        self.model = model
        libraryReader = model.libraryReader
    }

    var body: some View {
        let destinations = groups
        let groupStarts = Set(destinations.dropFirst().compactMap(\.first))
        return Button { showsChoices.toggle() } label: {
            HStack(spacing: 4) {
                wordmark
                SymbolIcon(systemName: "chevron.down", slot: RemileSymbol.detailSize, pointSize: 9)
                    .accessibilityHidden(true)
            }.contentShape(Rectangle())
        }.buttonStyle(RemilePressStyle())
            .background {
                RemileDropdownPanel(isPresented: $showsChoices) {
                    RemileMenuChoices(title: "Switch workspace", selection: nil, options: destinations.flatMap { $0 },
                                      label: \.rawValue, hint: nil, choose: open, dismiss: { showsChoices = false },
                                      separatorBefore: { groupStarts.contains($0) })
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
        .fixedSize()
        .foregroundStyle(RemileStyle.ink)
        .onChange(of: theme) { showsChoices = false }
        .accessibilityLabel("Switch workspace")
        .remileHelp("Switch workspace")
    }

    private var wordmark: some View {
        RemileBrand.wordmark(in: theme)
            .frame(minHeight: RemileControl.toolHit)
    }

    private var groups: [[Destination]] {
        var documents: [Destination] = []
        if model.hasEditor { documents.append(.editor) }
        if libraryReader.url != nil { documents.append(.reader) }
        if model.hasEditor { documents.append(.closeEditor) }
        if libraryReader.url != nil { documents.append(.closeReader) }
        return [[.home, .search, .surf, .reference, .overleaf, .shelter, .extensions], documents, [.settings, .guide]]
            .filter { !$0.isEmpty }
    }

    private func open(_ destination: Destination) {
        showsChoices = false
        switch destination {
        case .home: model.showWorkspace(.home)
        case .search: model.showWorkspace(.search)
        case .surf: model.showWorkspace(.surf)
        case .reference: model.showWorkspace(.reference)
        case .overleaf: model.showOverleafLibrary()
        case .shelter: model.showWorkspace(.shelter)
        case .extensions: model.showWorkspace(.extensions)
        case .editor: model.resumeEditor()
        case .reader: model.resumeLibraryDocument()
        case .closeEditor: model.closeEditor()
        case .closeReader: model.closeLibraryDocument()
        case .settings: model.settingsPresented = true
        case .guide: model.guidePresented = true
        }
    }
}
