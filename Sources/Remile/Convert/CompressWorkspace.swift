import AppKit
import SwiftUI

@MainActor
final class CompressionModel: ObservableObject {
    @Published var original = false
    @Published var previewPage = 0
    @Published private var inputName: String?
    @Published var input: URL?
    @Published var settings = CompressionSettings()
    @Published var result: PDFCompressor.Result?
    @Published var busy = false
    @Published var saving = false
    @Published var stopping = false
    @Published var completed = 0
    @Published var total = 1
    @Published var message: String?
    private let compressor = PDFCompressor()
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private let protectedInputs: [URL]
    init(input: URL? = nil, name: String? = nil, protectedInputs: [URL] = []) {
        self.input = input
        inputName = name
        self.protectedInputs = protectedInputs
    }
    var displayName: String { inputName ?? input?.lastPathComponent ?? "" }
    func choose() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        add(url)
    }
    func add(_ url: URL) {
        guard !busy && !saving else { return }
        invalidate(); previewPage = 0; original = false; inputName = nil; input = url
    }
    func invalidate() {
        if let result { DocumentConverter.discard(result.batch) }
        result = nil; message = nil
    }
    func compress() {
        guard !busy && !saving, let input else { return }
        invalidate(); busy = true; stopping = false; completed = 0; total = 1
        let token = UUID(); generation = token
        let settings = settings
        task = Task { [self] in
            do {
                let value = try await compressor.prepare(input, settings: settings) { [weak self] done, count in
                    Task { @MainActor in
                        guard let self, self.generation == token, self.busy else { return }
                        self.completed = max(self.completed, done); self.total = count
                    }
                }
                guard !Task.isCancelled, token == generation else { DocumentConverter.discard(value.batch); throw CancellationError() }
                result = value
                message = value.reduced ? "\(Int((1 - Double(value.outputBytes) / Double(value.originalBytes)) * 100))% smaller" : settings.grayscale ? "Greyscale ready" : "Already optimised"
            } catch is CancellationError { if token == generation { message = "Cancelled" } }
            catch { if token == generation { message = error.localizedDescription } }
            if token == generation { busy = false; stopping = false; task = nil }
        }
    }
    func stop() { stopping = true; task?.cancel() }
    func close() { generation = UUID(); task?.cancel(); invalidate() }
    func save() {
        guard let result, !saving else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = ((displayName as NSString).deletingPathExtension) + " compressed.pdf"
        guard panel.runModal() == .OK, let destination = panel.url, let source = result.batch.outputs.first else { return }
        let originals = protectedInputs + [input].compactMap { $0 }
        guard !originals.contains(where: { destination.resolvingSymlinksInPath() == $0.resolvingSymlinksInPath() }) else {
            message = "Choose a new filename to keep the original."
            return
        }
        saving = true
        Task {
            do { try await Task.detached { try Data(contentsOf: source).write(to: destination, options: .atomic) }.value; message = "Saved" }
            catch { message = error.localizedDescription }
            saving = false
        }
    }
}

struct CompressWorkspace: View {
    @StateObject private var model: CompressionModel
    @MainActor init() { _model = StateObject(wrappedValue: CompressionModel()) }
    init(model: CompressionModel) { _model = StateObject(wrappedValue: model) }
    @RemileDismiss private var dismiss
    @RemileMotionDisabled private var reduceMotion
    var body: some View {
        VStack(spacing: 0) {
            DocumentToolHeader(title: "Compress PDF", busy: model.busy || model.saving) { dismiss() }
            Group {
                if model.input == nil {
                    DocumentToolEmptyState(title: "Drop a PDF to compress", button: "Choose PDF…",
                                           formats: "PDF", choose: model.choose)
                } else { content.padding(24) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }.remileDialogSize(.workbench, height: 600).background(RemileStyle.background).modifier(ReaderAppearanceModifier())
            .animation(reduceMotion ? nil : RemileMotion.disclosure, value: model.busy)
            .onChange(of: model.settings) { _, _ in model.invalidate() }
            .dropDestination(for: URL.self) { urls, _ in
                guard !model.busy && !model.saving, urls.count == 1, let url = urls.first, url.pathExtension.lowercased() == "pdf" else { return false }
                model.add(url); return true
            }
            .interactiveDismissDisabled(model.busy || model.saving).onDisappear { model.close() }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(model.displayName).font(RemileType.callout.weight(.semibold)).lineLimit(1)
                    .truncationMode(.middle).remileHelp(model.displayName)
                Spacer(minLength: RemileControl.spacing)
                Button("Change PDF…", action: model.choose)
                    .buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(model.busy || model.saving)
            }
            if let result = model.result, let output = result.batch.outputs.first, let input = model.input {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        sizeComparison(result)
                        Spacer(minLength: RemileControl.spacing)
                        previewSelection
                    }.fixedSize(horizontal: true, vertical: false).frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: RemileControl.spacing) {
                        sizeComparison(result)
                        previewSelection
                    }
                }
                ConversionPreview(url: model.original ? input : output, initialPage: model.previewPage, pageChanged: { model.previewPage = $0 }).id(model.original ? input : output).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let input = model.input {
                ConversionPreview(url: input, initialPage: model.previewPage, pageChanged: { model.previewPage = $0 }).id(input).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func sizeComparison(_ result: PDFCompressor.Result) -> some View {
        Text(ByteCountFormatter.string(fromByteCount: Int64(result.originalBytes), countStyle: .file) + " → " + ByteCountFormatter.string(fromByteCount: Int64(result.outputBytes), countStyle: .file)).monospacedDigit()
    }

    private var previewSelection: some View {
        RemileSegmentedControl(title: "Preview", selection: $model.original, options: [true, false],
                               label: { $0 ? "Original" : "Compressed" }).frame(width: 210)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.busy { RemileProgress(model.stopping ? "Stopping…" : "Compressing · \(model.completed) / \(model.total)", value: Double(model.completed), total: Double(max(1, model.total))) }
            if let message = model.message { Text(message).font(RemileType.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            HStack(spacing: 12) {
                if model.input != nil { settingsMenu }
                Spacer()
                if model.saving { RemileProgress("Saving…").controlSize(.small) }
                if model.busy { Button("Stop", action: model.stop).disabled(model.stopping) }
                else if model.input != nil {
                    if model.result == nil {
                        Button("Compress", action: model.compress).buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(model.saving).keyboardShortcut(.defaultAction)
                    } else {
                        Button("Save PDF…", action: model.save).buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(model.saving).keyboardShortcut(.defaultAction)
                    }
                }
            }
        }.padding(.horizontal, 24).padding(.vertical, RemileControl.rowSpacing)
            .background(RemileStyle.editorBar)
    }

    private var settingsMenu: some View {
        HStack(spacing: RemileControl.spacing) {
            Text("Quality").font(RemileType.callout).foregroundStyle(RemileStyle.secondaryInk)
            RemileCommandMenu(title: "Compression settings", commands: CompressionSettings.Quality.allCases.map { quality in
                .init(title: quality.rawValue, checked: model.settings.quality == quality) { model.settings.quality = quality }
            } + [
                .init(title: "Greyscale", checked: model.settings.grayscale, startsGroup: true) { model.settings.grayscale.toggle() }
            ]) { Text(model.settings.quality.rawValue + (model.settings.grayscale ? " · Greyscale" : "")) }
                .fixedSize()
            .accessibilityValue(model.settings.grayscale ? "\(model.settings.quality.rawValue), Greyscale" : model.settings.quality.rawValue)
            .disabled(model.busy || model.saving)
        }
    }
}
