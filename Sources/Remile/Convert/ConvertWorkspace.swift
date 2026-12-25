import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ConversionModel: ObservableObject {
    enum Output: String, CaseIterable { case combined = "One PDF", separate = "Separate PDFs" }

    @Published var output: Output = .combined
    @Published var combined: URL?
    @Published var combinedSaved: URL?
    @Published var inputs: [URL] = []
    @Published var batch: ConversionBatch?
    @Published var selected: UUID?
    @Published var busy = false
    @Published var saving = false
    @Published var activeFile = ""
    @Published var fraction: Double?
    @Published var stopping = false
    @Published var completed = 0
    @Published var total = 0
    @Published var message: String?
    @Published var saved: [UUID: URL] = [:]
    private let converter = DocumentConverter()
    private var task: Task<Void, Never>?
    private var generation = UUID()
    var selectedItem: ConversionItem? { batch?.items.first { $0.id == selected } }

    func choose() {
        guard !busy && !saving else { return }
        let panel = NSOpenPanel()
        panel.title = "Convert to PDF"; panel.prompt = "Choose Files"
        panel.message = "PDF, images, Word and Markdown"
        panel.allowedContentTypes = [.pdf, .image, .remileMarkdown, .init(filenameExtension: "doc") ?? .data,
                                     .init(filenameExtension: "docx") ?? .data]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        add(panel.urls)
    }
    func add(_ urls: [URL]) {
        guard !busy && !saving else { return }
        var seen = Set(inputs)
        let additions = urls.filter { $0.isFileURL && seen.insert($0).inserted }
        guard !additions.isEmpty else { return }
        clearBatch()
        inputs.append(contentsOf: additions)
        message = nil
    }
    func remove(_ url: URL) {
        guard !busy && !saving else { return }
        clearBatch(); inputs.removeAll { $0 == url }; message = nil
    }
    func move(_ url: URL, by offset: Int) {
        guard !busy && !saving, let index = inputs.firstIndex(of: url), inputs.indices.contains(index + offset) else { return }
        inputs.move(fromOffsets: IndexSet(integer: index), toOffset: index + offset + (offset > 0 ? 1 : 0))
        if let combined { try? FileManager.default.removeItem(at: combined) }
        combined = nil; combinedSaved = nil; message = nil
    }
    private func clearBatch() {
        if let batch { DocumentConverter.discard(batch) }
        batch = nil; selected = nil; saved = [:]; combined = nil; combinedSaved = nil
    }
    func convert() {
        guard !busy && !saving && !inputs.isEmpty else { return }
        clearBatch(); busy = true; stopping = false; activeFile = ""; fraction = nil; message = nil; total = inputs.count; completed = 0
        let token = UUID(); generation = token
        let files = inputs
        task = Task { [self] in
            do {
                let result = try await converter.prepare(files, progress: { [weak self] done, count in
                    await self?.progress(done, total: count, generation: token)
                }, detail: { [weak self] name, fraction in
                    Task { @MainActor in
                        guard let self, self.generation == token, self.busy else { return }
                        if self.activeFile != name { self.fraction = nil }
                        self.activeFile = name
                        self.fraction = fraction.map { max(self.fraction ?? 0, $0) }
                    }
                })
                guard !Task.isCancelled && token == generation else { DocumentConverter.discard(result); return }
                batch = result; selected = result.items.first(where: { $0.output == nil })?.id ?? result.items.first?.id
                if result.items.count > result.outputs.count {
                    message = "\(result.items.count - result.outputs.count) files could not be converted."
                } else if output == .combined && files.count > 1 {
                    combined = try await assemble(result, order: files)
                }
            } catch is CancellationError {
                if token == generation { message = "Cancelled" }
            } catch {
                if token == generation { message = error.localizedDescription }
            }
            if token == generation { busy = false; stopping = false; task = nil }
        }
    }
    var wantsCombined: Bool { output == .combined && inputs.count > 1 }

    func prepareCombined() {
        guard !busy && !saving, combined == nil, let batch, batch.outputs.count == inputs.count else { return }
        let order = inputs, token = UUID()
        generation = token; busy = true; stopping = false
        activeFile = "Combining PDFs…"; completed = 0; total = 1; fraction = nil; message = nil
        task = Task {
            do {
                let url = try await assemble(batch, order: order)
                if !Task.isCancelled, generation == token { combined = url }
            } catch is CancellationError {
                if generation == token { message = "Cancelled" }
            } catch {
                if generation == token { message = error.localizedDescription }
            }
            if generation == token { busy = false; stopping = false; task = nil }
        }
    }

    private func assemble(_ batch: ConversionBatch, order: [URL]) async throws -> URL {
        activeFile = "Combining PDFs…"; fraction = nil
        let worker = Task.detached(priority: .userInitiated) { try batch.combinedPDF(in: order) }
        let url = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: url)
            throw CancellationError()
        }
        return url
    }

    func savePDF(_ source: URL, name: String) {
        guard !busy && !saving else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = name + ".pdf"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        guard !inputs.contains(where: { $0.resolvingSymlinksInPath() == destination.resolvingSymlinksInPath() }) else {
            message = "Choose a new filename to keep the original."; return
        }
        saving = true
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try Data(contentsOf: source, options: .mappedIfSafe).write(to: destination, options: .atomic)
                }.value
                combinedSaved = destination
                message = "Saved \(destination.lastPathComponent)."
            } catch { message = error.localizedDescription }
            saving = false
        }
    }

    private func progress(_ completed: Int, total: Int, generation: UUID) {
        guard generation == self.generation else { return }
        self.completed = completed; self.total = total
    }
    func cancel() { stopping = true; task?.cancel() }
    func close() {
        generation = UUID(); task?.cancel(); task = nil; clearBatch()
    }
    func save() {
        guard !busy && !saving, let batch, !batch.outputs.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = "Save converted documents"; panel.prompt = "Save Here"
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        saving = true
        let previous = Set(saved.keys)
        Task {
            let report = await Task.detached { DocumentConverter.save(batch, to: directory, excluding: previous) }.value
            saved.merge(report.saved) { _, new in new }
            message = "\(saved.count) PDFs saved." + (report.errors.isEmpty ? "" : "\n" + report.errors.joined(separator: "\n"))
            saving = false
        }
    }
}

struct ConvertWorkspace: View {
    @StateObject private var model: ConversionModel
    @MainActor init() { _model = StateObject(wrappedValue: ConversionModel()) }
    init(model: ConversionModel) { _model = StateObject(wrappedValue: model) }
    @RemileDismiss private var dismiss
    @State private var compression: URL?
    @RemileMotionDisabled private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            DocumentToolHeader(title: "Convert to PDF", busy: model.busy || model.saving) { dismiss() }
            Group {
                if model.inputs.isEmpty { emptyState }
                else {
                    ReaderSplit(initial: 252, minimum: 208, maximum: 410, minimumContent: 400, label: "conversion files", paneSurface: RemileStyle.sidebar, pane: {
                        fileQueue.frame(maxHeight: .infinity).background(RemileStyle.sidebar)
                    }, content: { preview.padding(.horizontal, 20).padding(.vertical, 12).frame(maxWidth: .infinity, maxHeight: .infinity) })
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }.frame(width: 940, height: 600)
            .background(RemileStyle.background).modifier(ReaderAppearanceModifier())
            .dropDestination(for: URL.self) { urls, _ in
                guard !model.busy && !model.saving else { return false }
                model.add(urls); return !urls.isEmpty
            }
            .animation(reduceMotion ? nil : RemileMotion.disclosure, value: model.inputs.isEmpty)
            .animation(reduceMotion ? nil : RemileMotion.disclosure, value: model.busy)
            .interactiveDismissDisabled(model.busy || model.saving)
            .remileSheet(isPresented: Binding(get: { compression != nil }, set: { if !$0 { compression = nil } })) {
                if let compression {
                    let stem = model.inputs.first?.deletingPathExtension().lastPathComponent ?? "Document"
                    let name = stem + (model.wantsCombined ? " combined.pdf" : " converted.pdf")
                    CompressWorkspace(model: CompressionModel(input: compression, name: name, protectedInputs: model.inputs))
                }
            }
            .onDisappear { model.close() }
    }

    private var emptyState: some View {
        DocumentToolEmptyState(title: "Drop files to convert", button: "Choose files…",
                               formats: "PDF, images, Word and Markdown", choose: model.choose)
    }

    private var fileQueue: some View {
        let items = Dictionary(uniqueKeysWithValues: (model.batch?.items ?? []).map { ($0.input, $0) })
        return VStack(alignment: .leading, spacing: RemileControl.spacing) {
            DocumentToolFileHeader(count: model.inputs.count, busy: model.busy || model.saving, add: model.choose)
                .scrollContentGutter()
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(Array(model.inputs.enumerated()), id: \.element) { index, url in
                        let item = items[url]
                        DocumentQueueRow(index: index, count: model.inputs.count, url: url,
                                         detail: item?.output == nil && item != nil ? item?.message : nil,
                                         selected: item?.id != nil && model.selected == item?.id,
                                         choose: item.map { item in { model.selected = item.id } },
                                         move: { model.move(url, by: $0) }, remove: { model.remove(url) },
                                         drop: { dragged in
                            guard !model.busy && !model.saving, let from = model.inputs.firstIndex(of: dragged), from != index else { return false }
                            model.move(dragged, by: index - from)
                            return true
                        })
                    }
                }.scrollContentGutter()
            }.disabled(model.busy || model.saving)
        }.padding(12)
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: RemileControl.rowSpacing) {
            if model.inputs.count > 1 {
                HStack {
                    Spacer()
                    outputButtons.disabled(model.busy || model.saving)
                }
            }
            if model.wantsCombined, let output = model.combined {
                Text("Combined PDF").font(RemileType.callout.weight(.semibold))
                ConversionPreview(url: output).id(output).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let item = model.selectedItem, !model.wantsCombined || item.output == nil {
                Text(item.input.lastPathComponent).font(RemileType.callout.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle)
                if let message = item.message { Text(message).font(RemileType.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                if let output = item.output { ConversionPreview(url: output).id(output).frame(maxWidth: .infinity, maxHeight: .infinity) }
                else { RemileEmptyState("This file needs attention", systemImage: "exclamationmark.triangle").frame(maxWidth: .infinity, maxHeight: .infinity) }
            } else {
                Text(model.busy ? "Preparing preview…" : "PDF preview")
                    .font(RemileType.callout).foregroundStyle(RemileStyle.secondaryInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var outputButtons: some View {
        HStack(spacing: 0) {
            ForEach(ConversionModel.Output.allCases, id: \.self) { output in
                let selected = model.output == output
                let help = output == .combined ? "Combine into one PDF" : "Create a PDF for each file"
                Button { model.output = output } label: {
                    SymbolIcon(systemName: output == .combined ? "doc" : "doc.on.doc")
                        .foregroundStyle(selected ? RemileStyle.accent : RemileStyle.secondaryInk)
                        .frame(width: RemileControl.toolHit, height: RemileControl.toolHit)
                        .background(selected ? RemileStyle.accent.opacity(0.17) : .clear,
                                    in: RoundedRectangle(cornerRadius: RemileRadius.control))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(output.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .remileHelp(help)
            }
        }
        .background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: RemileRadius.control))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("PDF output")
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.busy {
                HStack {
                    Text(model.stopping ? "Stopping…" : model.activeFile).font(RemileType.caption).lineLimit(1)
                    Spacer()
                    Text("\(model.completed) / \(model.total)").font(RemileType.caption).monospacedDigit()
                }
                if let fraction = model.fraction {
                    RemileProgress(value: fraction).accessibilityLabel("Conversion progress")
                } else {
                    RemileProgress(layout: .rail).accessibilityLabel("Converting")
                }
            }
            if let message = model.message { Text(message).font(RemileType.caption).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: RemileControl.rowSpacing) {
                Spacer()
                if model.saving { RemileProgress("Saving…").controlSize(.small) }
                if model.busy { Button("Stop", action: model.cancel).disabled(model.stopping) }
                else if model.wantsCombined, let combined = model.combined {
                    Button("Compress…") { compression = combined }.buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(model.saving)
                    Button("Save PDF…") {
                        let name = model.inputs.first?.deletingPathExtension().lastPathComponent ?? "Document"
                        model.savePDF(combined, name: name + " combined")
                    }.buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(model.saving).keyboardShortcut(.defaultAction)
                } else if let batch = model.batch, !batch.outputs.isEmpty {
                    if model.wantsCombined {
                        if batch.outputs.count == model.inputs.count {
                            Button("Combine PDFs", action: model.prepareCombined).buttonStyle(RemileActionStyle(emphasis: .primary)).keyboardShortcut(.defaultAction)
                        } else {
                            Button("Retry conversion", action: model.convert)
                            Button("Save ready PDFs…") { model.output = .separate; model.save() }.buttonStyle(RemileActionStyle(emphasis: .primary))
                        }
                    } else if model.inputs.count == 1, let output = batch.outputs.first {
                        Button("Compress…") { compression = output }.buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(model.saving)
                        Button("Save PDF…") {
                            let name = model.inputs.first?.deletingPathExtension().lastPathComponent ?? "Document"
                            model.savePDF(output, name: name + " converted")
                        }.buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(model.saving).keyboardShortcut(.defaultAction)
                    } else {
                        Button("Save PDFs…", action: model.save).buttonStyle(RemileActionStyle(emphasis: .primary))
                            .disabled(model.saving || model.saved.count == batch.outputs.count).keyboardShortcut(.defaultAction)
                    }
                } else if !model.inputs.isEmpty {
                    Button(model.wantsCombined ? "Create PDF" : model.inputs.count > 1 ? "Create PDFs" : "Convert to PDF", action: model.convert).buttonStyle(RemileActionStyle(emphasis: .primary))
                        .disabled(model.saving).keyboardShortcut(.defaultAction)
                }
            }
        }.padding(.horizontal, 24).padding(.vertical, RemileControl.rowSpacing)
            .background(RemileStyle.editorBar)
    }

}

private actor PreviewRenderer {
    func render(_ url: URL, page: Int) -> (NSImage?, Int) {
        autoreleasepool {
            guard let document = PDFDocument(url: url) else { return (nil, 0) }
            return (document.page(at: page)?.thumbnail(of: NSSize(width: 1224, height: 1584), for: .mediaBox), document.pageCount)
        }
    }
}

@MainActor
private final class ConversionPage: ObservableObject {
    @Published private(set) var page = 0
    @Published private(set) var image: NSImage?
    @Published private(set) var count = 0
    @Published private(set) var loading = true
    private let url: URL
    private let renderer = PreviewRenderer()
    private var task: Task<Void, Never>?
    init(url: URL) { self.url = url }
    func show(_ number: Int) {
        guard number >= 0, count == 0 || number < count else { return }
        task?.cancel(); page = number; loading = true
        let url = url
        task = Task {
            let result = await renderer.render(url, page: number)
            guard !Task.isCancelled else { return }
            image = result.0; count = result.1; loading = false
        }
    }
    func stop() { task?.cancel() }
}

struct ConversionPreview: View {
    @StateObject private var model: ConversionPage
    let initialPage: Int
    let pageChanged: (Int) -> Void
    init(url: URL, initialPage: Int = 0, pageChanged: @escaping (Int) -> Void = { _ in }) {
        self.initialPage = initialPage; self.pageChanged = pageChanged
        _model = StateObject(wrappedValue: ConversionPage(url: url))
    }
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Button { model.show(model.page - 1); pageChanged(model.page) } label: { SymbolIcon(systemName: "chevron.left") }.disabled(model.loading || model.page == 0).remileHelp("Previous preview page")
                Spacer()
                Text(model.count == 0 ? "Loading…" : "Page \(model.page + 1) of \(model.count)").font(RemileType.caption).monospacedDigit()
                Spacer()
                Button { model.show(model.page + 1); pageChanged(model.page) } label: { SymbolIcon(systemName: "chevron.right") }.disabled(model.loading || model.page + 1 >= model.count).remileHelp("Next preview page")
            }
            if model.loading { RemileProgress().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if let image = model.image {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Converted page \(model.page + 1)")
            } else {
                RemileEmptyState("Preview unavailable", systemImage: "exclamationmark.triangle")
            }
        }.task { model.show(initialPage) }.onDisappear { model.stop() }
    }
}
