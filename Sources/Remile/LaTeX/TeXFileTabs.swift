import SwiftUI

/// File names and order only. All tabs share the project's existing editor and buffers.
struct TeXFileTabs<Tools: View>: View {
    @ObservedObject var project: TeXProject
    let showFiles: () -> Void
    let focused: Bool
    @ViewBuilder let tools: () -> Tools
    @StateObject private var drag = TeXFileTabDragState()
    @RemileMotionDisabled private var reduceMotion
    @Environment(\.workspaceVisualTheme) private var theme
    init(project: TeXProject, showFiles: @escaping () -> Void, focused: Bool = false,
         @ViewBuilder tools: @escaping () -> Tools = { EmptyView() }) {
        self.project = project
        self.showFiles = showFiles
        self.tools = tools
        self.focused = focused
    }

    var body: some View {
        HStack(spacing: RemileControl.spacing) {
            GeometryReader { geometry in tabs(width: geometry.size.width) }
            tools()
            CopilotCompletionButton()
            ReaderThemeButton()
        }.padding(.horizontal, DocumentTabMetrics.inset)
            .frame(height: DocumentTabMetrics.height).background { WorkspaceFocusBar(focused: focused) }
    }
    private func tabs(width: CGFloat) -> some View {
        let gap = DocumentTabMetrics.spacing
        let viewport = max(0, width - RemileControl.toolHit - RemileControl.spacing)
        let gaps = CGFloat(max(0, project.openFiles.count - 1)) * gap
        let tabWidth = min(DocumentTabMetrics.maximumWidth, max(DocumentTabMetrics.minimumWidth, (viewport - gaps) / CGFloat(max(1, project.openFiles.count))))
        let contentWidth = CGFloat(project.openFiles.count) * tabWidth + gaps
        return HStack(spacing: RemileControl.spacing) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: gap) {
                        ForEach(project.openFiles, id: \.self) { file in
                            tab(file, width: tabWidth).id(file)
                        }
                    }.frame(height: DocumentTabMetrics.height, alignment: .center)
                        .animation(reduceMotion ? nil : RemileMotion.disclosure, value: project.openFiles)
                }.frame(width: min(contentWidth, viewport))
                    .onAppear { proxy.scrollTo(project.selected) }
                    .onChange(of: project.selected) { _, file in proxy.scrollTo(file) }
                    .onChange(of: width) { _, _ in proxy.scrollTo(project.selected) }
                    .onChange(of: project.openFiles) { _, _ in proxy.scrollTo(project.selected) }
            }
            let openFiles = Set(project.openFiles)
            let otherFiles = Array(project.files.lazy.filter { !openFiles.contains($0) }.prefix(40))
            RemileCommandMenu(title: "Open a project file", iconOnly: true, commands: otherFiles.map { file in
                .init(title: file) { project.selected = file }
            } + [
                .init(title: "New file…", startsGroup: !otherFiles.isEmpty) { project.newFile(); showFiles() },
                .init(title: "Show project files", action: showFiles)
            ]) { SymbolIcon(systemName: "plus") }
                .remileHelp("Open a project file")
            Spacer(minLength: 0)
        }
    }
    private func tab(_ file: String, width: CGFloat) -> some View {
        HStack(spacing: 0) {
            Text((file as NSString).lastPathComponent).font(theme.controlFont)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, DocumentTabMetrics.inset).frame(height: DocumentTabMetrics.labelHeight)
                .accessibilityHidden(true)
                .overlay { TeXFileTabSurface(project: project, file: file, drag: drag, rename: {
                    project.newItemDraft = .init(kind: .rename(file)); showFiles()
                }) }
            Button { project.closeFileTab(file) } label: { SymbolIcon(systemName: "xmark", pointSize: RemileSymbol.detailSize).foregroundStyle(.secondary) }
                .buttonStyle(RemileToolStyle()).disabled(project.openFiles.count == 1)
                .accessibilityLabel("Close \((file as NSString).lastPathComponent)")
                .remileHelp("Close tab. Keep the file and its edits in the project.")
        }.frame(width: width, height: DocumentTabMetrics.height)
            .foregroundStyle(file == project.selected ? RemileStyle.ink : RemileStyle.secondaryInk)
            .modifier(WorkspaceTabSelection(selected: file == project.selected, verticalInset: RemileControl.tabVerticalInset))
            .overlay(alignment: drag.after ? .trailing : .leading) {
                Capsule().fill(RemileStyle.accent).frame(width: DocumentTabMetrics.markerWidth, height: DocumentTabMetrics.markerHeight)
                    .opacity(drag.target == file ? 1 : 0).allowsHitTesting(false)
            }
            .opacity(drag.source == file ? 0.45 : 1)
    }
}
