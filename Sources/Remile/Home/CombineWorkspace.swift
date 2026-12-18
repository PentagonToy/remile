import SwiftUI
import UniformTypeIdentifiers

@MainActor final class CombinationModel: ObservableObject {
    @Published var inputs: [URL]
    @Published var busy = false
    @Published var error: String?
    init(inputs: [URL] = []) { self.inputs = inputs }
    var kind: DocumentTools.Kind? { try? DocumentTools.kind(inputs) }
    func add(_ urls: [URL]) {
        let candidate = (inputs + urls).reduce(into: [URL]()) { files, url in
            if !files.contains(url) { files.append(url) }
        }
        do { _ = try DocumentTools.kind(candidate); inputs = candidate; error = nil }
        catch { self.error = error.localizedDescription }
    }
    func choose() {
        let panel = NSOpenPanel(); panel.title = "Choose files to combine"; panel.allowedContentTypes = [.pdf, .remileMarkdown]; panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }; add(panel.urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending })
    }
    func save(open: @escaping (URL) -> Void, close: @escaping () -> Void) {
        guard inputs.count >= 2, let kind, !busy else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = kind == .pdf ? [.pdf] : [.remileMarkdown]
        panel.nameFieldStringValue = "combined_" + (inputs.first?.deletingPathExtension().lastPathComponent ?? "Document") + (kind == .pdf ? ".pdf" : ".md")
        guard panel.runModal() == .OK, let output = panel.url else { return }
        let inputs = inputs; busy = true; error = nil
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try DocumentTools.create(.combine, inputs: inputs, destination: output) }.value
                busy = false; close(); open(output)
            } catch { self.error = error.localizedDescription; busy = false }
        }
    }
}

struct CombineWorkspace: View {
    @ObservedObject var model: CombinationModel
    let open: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            DocumentToolHeader(title: "Combine files", busy: model.busy) { dismiss() }
            Group {
                if model.inputs.isEmpty {
                    DocumentToolEmptyState(title: "Drop files to combine", button: "Choose files…",
                                           formats: "PDFs or Markdown files", choose: model.choose)
                } else { fileQueue.padding(24) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }.frame(width: 940, height: 600).background(RemileStyle.background).modifier(ReaderAppearanceModifier())
            .interactiveDismissDisabled(model.busy)
            .dropDestination(for: URL.self) { urls, _ in guard !model.busy, !urls.isEmpty else { return false }; model.add(urls); return true }
    }

    private var fileQueue: some View {
        VStack(alignment: .leading, spacing: 14) {
            DocumentToolFileHeader(count: model.inputs.count, busy: model.busy, add: model.choose)
                .scrollContentGutter()
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(Array(model.inputs.enumerated()), id: \.element) { index, url in
                        DocumentQueueRow(index: index, count: model.inputs.count, url: url,
                                         move: { offset in model.inputs.swapAt(index, index + offset) },
                                         remove: { model.inputs.remove(at: index) },
                                         drop: { dragged in
                            guard !model.busy, let from = model.inputs.firstIndex(of: dragged), from != index else { return false }
                            model.inputs.move(fromOffsets: IndexSet(integer: from), toOffset: index + (index > from ? 1 : 0))
                            return true
                        })
                    }
                }.scrollContentGutter()
            }.disabled(model.busy)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = model.error { Text(error).font(RemileType.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 12) {
                Spacer()
                if model.busy { ProgressView("Combining…").controlSize(.small) }
                else if !model.inputs.isEmpty {
                    if model.inputs.count < 2 { Text("Add one more file to combine.").font(RemileType.caption).foregroundStyle(.secondary) }
                    Button(model.kind == .markdown ? "Save Markdown…" : "Save PDF…") { model.save(open: open, close: { dismiss() }) }
                        .buttonStyle(RemileActionStyle(emphasis: .primary)).keyboardShortcut(.defaultAction).disabled(model.inputs.count < 2 || model.kind == nil)
                }
            }
        }.padding(.horizontal, 24).padding(.vertical, RemileControl.rowSpacing).background(RemileStyle.editorBar)
    }
}
