import SwiftUI

struct WriterInspectorHeading: View {
    let title: String
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            Text(theme == .retro ? title.uppercased() : title)
                .font(theme.controlFont.weight(.semibold)).tracking(theme == .retro ? 1 : 0)
                .fixedSize().accessibilityAddTraits(.isHeader)
            WorkspaceRule()
        }
    }
}

struct WriterPageControls: View {
    @ObservedObject var model: WriterModel
    private func value<T>(_ key: WritableKeyPath<WriterPageStyle, T>) -> Binding<T> {
        Binding(get: { model.pageStyle[keyPath: key] }, set: { var style = model.pageStyle; style[keyPath: key] = $0; model.setPageStyle(style) })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WriterInspectorHeading(title: "Paper")
            RemileMenuPicker(title: "Paper size", value: model.paper,
                             selection: Binding(get: { model.paper }, set: { model.resizePaper($0, landscape: model.landscape) }),
                             options: PaperSize.allCases.map(\.rawValue), label: { $0 })
            RemileSegmentedControl(title: "Orientation",
                                   selection: Binding(get: { model.landscape }, set: { model.resizePaper(model.paper, landscape: $0) }),
                                   options: [false, true], label: { $0 ? "Landscape" : "Portrait" })
            WriterInspectorHeading(title: "Columns")
            WriterColumns(model: model)
            WriterInspectorHeading(title: "Header & footer")
            TextField("Header", text: value(\.header)).modifier(PreferenceFieldStyle())
            TextField("Footer", text: value(\.footer)).modifier(PreferenceFieldStyle())
            Toggle("Top line", isOn: value(\.topLine))
            Toggle("Bottom line", isOn: value(\.bottomLine))
            Toggle("Page numbers", isOn: value(\.pageNumbers))
            Toggle("Rulers", isOn: $model.showRulers).padding(.top, 8)
        }.font(RemileType.caption).tint(RemileStyle.accent)
    }
}
