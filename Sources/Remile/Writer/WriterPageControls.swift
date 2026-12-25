import SwiftUI

struct WriterPageControls: View {
    @ObservedObject var model: WriterModel
    private func value<T>(_ key: WritableKeyPath<WriterPageStyle, T>) -> Binding<T> {
        Binding(get: { model.pageStyle[keyPath: key] }, set: { var style = model.pageStyle; style[keyPath: key] = $0; model.setPageStyle(style) })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Paper").font(RemileType.caption.weight(.semibold))
            RemileMenuPicker(title: "Paper size", value: model.paper,
                             selection: Binding(get: { model.paper }, set: { model.resizePaper($0, landscape: model.landscape) }),
                             options: PaperSize.allCases.map(\.rawValue), label: { $0 })
            RemileSegmentedControl(title: "Orientation",
                                   selection: Binding(get: { model.landscape }, set: { model.resizePaper(model.paper, landscape: $0) }),
                                   options: [false, true], label: { $0 ? "Landscape" : "Portrait" })
            Text("Columns").font(RemileType.caption.weight(.semibold)).padding(.top, 8)
            WriterColumns(model: model)
            Text("Header & footer").font(RemileType.caption.weight(.semibold)).padding(.top, 8)
            TextField("Header", text: value(\.header)).modifier(PreferenceFieldStyle())
            TextField("Footer", text: value(\.footer)).modifier(PreferenceFieldStyle())
            Toggle("Top line", isOn: value(\.topLine))
            Toggle("Bottom line", isOn: value(\.bottomLine))
            Toggle("Page numbers", isOn: value(\.pageNumbers))
            Toggle("Rulers", isOn: $model.showRulers).padding(.top, 8)
        }.font(RemileType.caption).tint(RemileStyle.accent)
    }
}
