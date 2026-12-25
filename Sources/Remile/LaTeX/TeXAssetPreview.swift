import SwiftUI
import PDFKit
import ImageIO
import UniformTypeIdentifiers

/// File previews never replace the compiled document or write to the project.
enum TeXAssetData {
    struct TextPreview {
        let contents: String
        let portion: String?
    }

    static let textByteLimit = 256 * 1024
    private static let logExtensions: Set<String> = ["log", "blg"]
    private static let ansiColour = try! NSRegularExpression(pattern: "\\u001B\\[[0-9;]*m")

    static func text(root: URL, path: String) throws -> TextPreview? {
        let url = try TeXFileSystem.url(path, root: root)
        let ext = url.pathExtension.lowercased()
        if ext == "eps" { return nil }
        if let type = UTType(filenameExtension: ext), type.conforms(to: .image) || type == .pdf { return nil }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize else { return nil }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let header = Array(try handle.read(upToCount: 2) ?? Data())
        let utf16 = header == [0xff, 0xfe] || header == [0xfe, 0xff]
        let limited = size > textByteLimit
        let readsTail = limited && !utf16 && logExtensions.contains(ext)
        try handle.seek(toOffset: readsTail ? UInt64(size - textByteLimit) : 0)
        var bytes = try handle.read(upToCount: textByteLimit) ?? Data()
        if readsTail {
            bytes = bytes.drop(while: { $0 & 0xc0 == 0x80 })
        }
        var contents = String(data: bytes, encoding: utf16 ? .utf16 : .utf8)
        if contents == nil, limited, !readsTail {
            // A bounded read can end in the middle of an encoded character.
            for step in (utf16 ? [2] : [1, 2, 3]) where contents == nil && bytes.count >= step {
                contents = String(data: bytes.dropLast(step), encoding: utf16 ? .utf16 : .utf8)
            }
        }
        guard var contents, contents.unicodeScalars.allSatisfy({ scalar in
            let code = scalar.value
            return (code >= 32 && !(127...159).contains(code)) || [9, 10, 12, 13, 27].contains(code)
        }) else { return nil }
        if contents.contains("\u{1B}") {
            contents = ansiColour.stringByReplacingMatches(in: contents, range: NSRange(contents.startIndex..., in: contents), withTemplate: "")
        }
        let portion = limited ? (readsTail ? "Last 256 KB" : "First 256 KB") : nil
        return TextPreview(contents: contents, portion: portion)
    }

    static func load(root: URL, path: String, configuration: TeXConfiguration) throws -> Data {
        let url = try TeXFileSystem.url(path, root: root)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? Int.max) <= 64 * 1024 * 1024 else { throw TeXFileSystem.Failure(errorDescription: "Preview supports files up to 64 MB.") }
        guard url.pathExtension.lowercased() == "eps" else { return try Data(contentsOf: url) }
        let converter = URL(fileURLWithPath: configuration.directory).appendingPathComponent("epstopdf")
        guard FileManager.default.isExecutableFile(atPath: converter.path) else { throw TeXFileSystem.Failure(errorDescription: "EPS preview needs epstopdf from your TeX installation.") }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("remile-preview-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try FileManager.default.copyItem(at: url, to: temporary.appendingPathComponent("image.eps"))
        let process = Process(); process.executableURL = converter; process.currentDirectoryURL = temporary
        process.arguments = ["--restricted", "--outfile=image.pdf", "./image.eps"]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = configuration.executablePath
        process.environment = environment; process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let deadline = Date().addingTimeInterval(15)
        while process.isRunning && Date() < deadline { try Task.checkCancellation(); Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { process.terminate(); throw TeXFileSystem.Failure(errorDescription: "EPS preview timed out.") }
        guard process.terminationStatus == 0 else { throw TeXFileSystem.Failure(errorDescription: "Could not preview this EPS graphic.") }
        let output = temporary.appendingPathComponent("image.pdf")
        guard (try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= 64 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        return try Data(contentsOf: output)
    }
    static let imagePixelLimit = 4096
    static func document(_ bytes: Data, extension kind: String) -> PDFDocument? {
        if ["pdf", "eps"].contains(kind.lowercased()) { return PDFDocument(data: bytes) }
        if kind.lowercased() == "svg", let image = NSImage(data: bytes), image.size.width > 0, image.size.height > 0 {
            let scale = min(1, CGFloat(imagePixelLimit) / max(image.size.width, image.size.height))
            image.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            guard let page = PDFPage(image: image) else { return nil }
            let document = PDFDocument(); document.insert(page, at: 0); return document
        }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: imagePixelLimit, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              let page = PDFPage(image: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))) else { return nil }
        let document = PDFDocument(); document.insert(page, at: 0); return document
    }
}

struct TeXAssetPreview: View {
    @ObservedObject var project: TeXProject
    @StateObject private var state = PreviewState()
    @StateObject private var zoom = ReaderZoom()
    @StateObject private var controller = TeXPDFController()
    @Environment(\.workspaceVisualTheme) private var interfaceTheme
    private final class PreviewState: ObservableObject {
        @Published var document: PDFDocument?
        @Published var text: TeXAssetData.TextPreview?
        @Published var error: String?
        @Published var externalError: String?
        @Published var loading = true
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text((project.selected as NSString).lastPathComponent).font(RemileType.caption).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if state.document != nil {
                    ReaderPageControl(current: controller.page, total: controller.pages, go: controller.go)
                    ReaderZoomControls(zoom: zoom)
                } else if let text = state.text {
                    if let portion = text.portion {
                        Text(portion).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                    }
                    Button(action: openInTextEdit) { SymbolIcon(systemName: "arrow.up.forward") }
                        .accessibilityLabel("Open in TextEdit").remileHelp("Open in TextEdit")
                }
            }.buttonStyle(RemileToolStyle()).frame(height: RemileControl.toolHit).padding(.horizontal, 10).background(RemileStyle.editorBar)
            if state.loading { RemileProgress().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if let document = state.document { TeXPDFPreview(document: document, zoom: zoom, controller: controller, jump: nil) }
            else if let text = state.text {
                TeXPlainTextPreview(contents: text.contents)
                    .background(interfaceTheme.canvas)
            }
            else {
                ContentUnavailableView {
                    Label {
                        Text("Preview unavailable")
                    } icon: {
                        SymbolIcon(systemName: "doc", slot: RemileSymbol.emptySlot, pointSize: RemileSymbol.emptySize)
                    }
                } description: { Text(state.error ?? "This file has no built-in preview.") }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(TeXPDFPreview.canvas)
        .task(id: project.root.path + "/" + project.selected + ":" + String(project.fileRevision)) { await load() }
        .remileNotice("Couldn’t open in TextEdit", message: $state.externalError)
    }
    @MainActor private func load() async {
        state.loading = true; state.document = nil; state.text = nil; state.error = nil
        let root = project.root, path = project.selected, configuration = TeXConfiguration.current, revision = project.fileRevision
        do {
            let worker = Task.detached(priority: .userInitiated) { () throws -> (PDFDocument?, TeXAssetData.TextPreview?) in
                if let text = try TeXAssetData.text(root: root, path: path) { return (nil, text) }
                let bytes = try TeXAssetData.load(root: root, path: path, configuration: configuration)
                try Task.checkCancellation()
                return (TeXAssetData.document(bytes, extension: (path as NSString).pathExtension), nil)
            }
            let (document, text) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            guard project.root == root, project.selected == path, project.fileRevision == revision else { return }
            if let text { state.text = text }
            else if let document, document.pageCount > 0 { state.document = document }
            else { state.error = "This file has no built-in preview." }
        } catch is CancellationError { return }
        catch { guard !Task.isCancelled else { return }; state.error = error.localizedDescription }
        state.loading = false
    }

    private func openInTextEdit() {
        do {
            let url = try TeXFileSystem.url(project.selected, root: project.root)
            guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else {
                throw TeXFileSystem.Failure(errorDescription: "TextEdit is unavailable on this Mac.")
            }
            NSWorkspace.shared.open([url], withApplicationAt: application, configuration: .init()) { _, error in
                if let error { Task { @MainActor in state.externalError = error.localizedDescription } }
            }
        } catch { state.externalError = error.localizedDescription }
    }
}

private struct TeXPlainTextPreview: NSViewRepresentable {
    let contents: String
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.isSelectable = true
            text.isRichText = false
            text.drawsBackground = false
            text.layoutManager?.allowsNonContiguousLayout = true
            text.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            text.textContainerInset = NSSize(width: 14, height: 12)
            text.setAccessibilityLabel("File contents")
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView else { return }
        text.textColor = RemileStyle.text(dark: scheme == .dark)
        if text.string != contents { text.string = contents }
    }
}
