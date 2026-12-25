import AppKit
import Combine
import PDFKit
import UniformTypeIdentifiers
import CryptoKit

@MainActor final class WriterModel: NSObject, ObservableObject {
    let identity = UUID()
    let storage = NSTextStorage()
    let layout = EditorSpellingLayout()
    let undo = UndoManager()
    @Published private(set) var revision = UUID()
    @Published private(set) var dirty = false
    @Published var selected: UUID?
    @Published var paper = PaperSize.a4.rawValue
    @Published var landscape = false
    @Published var font = WriterFont.times
    @Published var size = 12.0
    @Published var bold = false
    @Published var italic = false
    @Published var list = WriterList.none
    @Published var alignment = 0
    @Published var leading = 1.0
    @Published private(set) var zoom = 1.0
    private(set) var fitMode: PageFit? = .page
    @Published var showRulers = false
    @Published var palette = WriterPalette.okabeIto
    @Published var colour: UInt32 = 0x000000
    @Published var lineWidth = 1.5
    @Published var startArrow = WriterObject.Arrow.none
    @Published var endArrow = WriterObject.Arrow.none
    @Published var fill = false
    @Published var fillColour: UInt32 = 0xE69F00
    @Published var fillOpacity = 0.12
    @Published private(set) var pageStyle = WriterPageStyle()
    @Published var error: String?
    @Published var rendering = false
    @Published private(set) var loading = false
    @Published private(set) var pages = 1
    private(set) var objectRevision = 0
    private(set) var objects: [WriterObject] = [] {
        didSet { objectRevision &+= 1 }
    }
    private(set) var url: URL?
    var foreignDocument: WriterForeignDocument?
    private var sourceFingerprint: String?
    weak var activeText: NSTextView?
    weak var canvas: WriterCanvas?
    weak var desk: WriterDesk?
    var didVisit: ((URL) -> Void)?
    var textChanged: (() -> Void)?
    var pageSize: CGSize { (PaperSize(rawValue: paper) ?? .a4).points(landscape: landscape) }
    var title: String { url?.deletingPathExtension().lastPathComponent ?? "Untitled" }
    var selectedObject: WriterObject? { objects.first { $0.id == selected } }
    var attributes: [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle(); style.alignment = NSTextAlignment(rawValue: alignment) ?? .left; style.lineHeightMultiple = leading
        return [.font: WriterFont.styled(font.family, size: size, bold: bold, italic: italic), .foregroundColor: WriterPalette.colour(colour), .paragraphStyle: style.copy() as! NSParagraphStyle]
    }
    override init() { super.init(); undo.groupsByEvent = false; undo.levelsOfUndo = 30; storage.addLayoutManager(layout); layout.allowsNonContiguousLayout = false }
    private func recordUndo(name: String = "Edit", _ action: @escaping (WriterModel) -> Void) {
        let opensGroup = undo.groupingLevel == 0
        if opensGroup { undo.beginUndoGrouping() }
        undo.registerUndo(withTarget: self, handler: action)
        undo.setActionName(name)
        if opensGroup { undo.endUndoGrouping() }
    }
    func revisionChanged() { revision = UUID(); canvas?.paginate() }
    func changed() { if !dirty { dirty = true }; revision = UUID(); textChanged?() }
    func setPages(_ count: Int) { if pages != count { pages = count } }
    func choose(_ object: WriterObject?) {
        if selected != object?.id { selected = object?.id }
        if let object { bold = object.bold == true; italic = object.italic == true; font = WriterFont.allCases.first { $0.family == object.font } ?? .times; size = object.fontSize; alignment = object.alignment; colour = object.hex; lineWidth = object.width; fill = object.filled; fillColour = object.fillHex ?? object.hex; fillOpacity = object.fillOpacity ?? 0.12; startArrow = object.startArrow; endArrow = object.endArrow }
    }
    func add(_ kind: WriterObject.Kind) {
        guard objects.count < 100 else { error = "Use up to 100 shapes."; return }
        var item = WriterObject(kind: kind); item.page = canvas?.currentPage ?? 0
        item.bold = bold; item.italic = italic; item.font = font.family; item.fontSize = size; item.alignment = alignment
        item.hex = colour; item.width = lineWidth; item.filled = fill; item.fillHex = fillColour; item.fillOpacity = fillOpacity; item.startArrow = startArrow; item.endArrow = endArrow
        if kind == .line { item.end.y = item.start.y }
        if kind == .table { item.end = CGPoint(x: 420, y: 280) }
        item.start.y += Double(objects.filter { $0.page == item.page }.count % 8) * 22; item.end.y += Double(objects.filter { $0.page == item.page }.count % 8) * 22
        let before = objects; objects.append(item); registerObjects(before); choose(item); changed()
    }
    func insertObject(_ item: WriterObject) {
        let before = objects; objects.append(item); registerObjects(before); choose(item); changed()
    }
    func update(_ item: WriterObject, undoable: Bool = true) {
        guard let index = objects.firstIndex(where: { $0.id == item.id }), objects[index] != item else { return }
        let before = objects; objects[index] = item
        if undoable { registerObjects(before); changed() } else { if !dirty { dirty = true }; canvas?.synchronise(reflow: false) }
    }
    func finishDrag(from before: [WriterObject]) { if objects != before { registerObjects(before); changed(); canvas?.paginate() } }
    private func registerObjects(_ before: [WriterObject]) {
        recordUndo(name: "Object") { target in let after = target.objects; target.objects = before; target.registerObjects(after); target.changed() }
    }
    func resizeTable(rows: Int, columns: Int) {
        guard var object = selectedObject, object.kind == .table, (1...12).contains(rows), (1...12).contains(columns) else { return }
        var cells = Array(repeating: "", count: rows * columns)
        for row in 0..<min(rows, object.rows) { for column in 0..<min(columns, object.columns) { cells[row * columns + column] = object.cells[row * object.columns + column] } }
        object.rows = rows; object.columns = columns; object.cells = cells; update(object)
    }
    func deleteShape() { guard let selected else { return }; let before = objects; objects.removeAll { $0.id == selected }; registerObjects(before); self.selected = nil; changed() }
    func format() {
        if var object = selectedObject {
            object.hex = colour; object.width = lineWidth; object.startArrow = startArrow; object.endArrow = endArrow; object.filled = fill; object.fillHex = fillColour; object.fillOpacity = fillOpacity
            object.bold = bold; object.italic = italic; object.font = font.family; object.fontSize = size; object.alignment = alignment; update(object); return
        }
        guard let view = activeText else { return }
        var values = attributes
        if storage.length > 0, let existing = storage.attribute(.paragraphStyle, at: min(view.selectedRange().location, storage.length - 1), effectiveRange: nil) as? NSParagraphStyle {
            let style = existing.mutableCopy() as! NSMutableParagraphStyle
            style.alignment = NSTextAlignment(rawValue: alignment) ?? .left; style.lineHeightMultiple = leading
            values[.paragraphStyle] = style.copy() as! NSParagraphStyle
        }
        view.typingAttributes = values
        let range = view.selectedRange(), paragraph = (storage.string as NSString).paragraphRange(for: range)
        guard paragraph.length > 0 else { return }
        let before = storage.attributedSubstring(from: paragraph), after = NSMutableAttributedString(attributedString: before)
        if range.length > 0 { after.addAttributes([.font: values[.font]!, .foregroundColor: values[.foregroundColor]!], range: NSRange(location: range.location - paragraph.location, length: range.length)) }
        after.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: after.length)) { value, subrange, _ in
            let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            style.alignment = NSTextAlignment(rawValue: alignment) ?? .left; style.lineHeightMultiple = leading
            after.addAttribute(.paragraphStyle, value: style.copy() as! NSParagraphStyle, range: subrange)
        }
        guard !before.isEqual(to: after) else { return }
        replaceRange(paragraph, with: after)
    }
    private func replaceRange(_ range: NSRange, with text: NSAttributedString) {
        guard NSMaxRange(range) <= storage.length else { return }
        let before = storage.attributedSubstring(from: range)
        recordUndo { $0.replaceRange(NSRange(location: range.location, length: text.length), with: before) }
        storage.replaceCharacters(in: range, with: text)
        changed()
        canvas?.paginate()
    }

    func editText(_ range: NSRange, replacement: String, dryRun: Bool) throws {
        guard !loading, activeText?.hasMarkedText() != true else {
            throw EditorSourceMutation.Failure("editor_busy", "Finish opening the document or composing text before editing.")
        }
        var includesAttachment = false
        storage.enumerateAttribute(.attachment, in: range) { value, _, stop in
            if value != nil { includesAttachment = true; stop.pointee = true }
        }
        guard !includesAttachment else {
            throw EditorSourceMutation.Failure("invalid_range", "Choose a text range without an inline object.")
        }
        guard !dryRun else { return }
        var style = storage.length == 0 ? attributes :
            storage.attributes(at: min(range.location, storage.length - 1), effectiveRange: nil)
        style.removeValue(forKey: .attachment)
        replaceRange(range, with: NSAttributedString(string: replacement, attributes: style))
    }
    func reflectStyle(_ view: NSTextView) {
        guard selected == nil else { return }
        let attributes = view.typingAttributes
        if let value = attributes[.font] as? NSFont {
            let traits = NSFontManager.shared.traits(of: value)
            let nextBold = traits.contains(.boldFontMask), nextItalic = traits.contains(.italicFontMask)
            let nextFont = WriterFont.allCases.first { $0.family == value.familyName } ?? .times
            if bold != nextBold { bold = nextBold }
            if italic != nextItalic { italic = nextItalic }
            if font != nextFont { font = nextFont }
            if size != value.pointSize { size = value.pointSize }
        }
        if let value = attributes[.foregroundColor] as? NSColor {
            let nextColour = WriterPalette.hex(value)
            if colour != nextColour { colour = nextColour }
        }
        if let value = attributes[.paragraphStyle] as? NSParagraphStyle {
            let nextList = WriterList.allCases.first { $0.format == value.textLists.first?.markerFormat } ?? .none
            let nextLeading = value.lineHeightMultiple > 0 ? value.lineHeightMultiple : 1.0
            if list != nextList { list = nextList }
            if alignment != value.alignment.rawValue { alignment = value.alignment.rawValue }
            if leading != nextLeading { leading = nextLeading }
        }
    }
    func bullet() { applyList(list == .bullet ? .none : .bullet) }
    func applyList(_ choice: WriterList) {
        guard let view = activeText, selectedObject == nil else { return }
        let range = (storage.string as NSString).paragraphRange(for: view.selectedRange())
        let result = NSMutableAttributedString(string: "")
        let source = storage.string as NSString
        var location = range.location, number = 1
        let newList = choice.format.map { NSTextList(markerFormat: $0, options: 0) }
        while location < NSMaxRange(range) {
            let paragraph = source.paragraphRange(for: NSRange(location: location, length: 0))
            let text = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: paragraph))
            let style = (text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            if let old = style.textLists.first {
                // Strip only a marker belonging to an actual list paragraph.
                let line = text.string as NSString
                if let tab = text.string.firstIndex(of: "\t"), text.string.distance(from: text.string.startIndex, to: tab) < 20 {
                    let length = (String(text.string[...tab]) as NSString).length
                    if line.length >= length { text.deleteCharacters(in: NSRange(location: 0, length: length)) }
                } else if old.markerFormat == .disc && text.string.hasPrefix("• ") { text.deleteCharacters(in: NSRange(location: 0, length: 2)) }
            } else if text.string.hasPrefix("• ") { text.deleteCharacters(in: NSRange(location: 0, length: 2)) }
            style.textLists = newList.map { [$0] } ?? []
            style.firstLineHeadIndent = 0; style.headIndent = newList == nil ? 0 : 24
            if let newList {
                let attrs = text.length > 0 ? text.attributes(at: 0, effectiveRange: nil) : attributes
                text.insert(NSAttributedString(string: WriterList.marker(newList, number: number), attributes: attrs), at: 0)
            }
            if text.length > 0 { text.addAttribute(.paragraphStyle, value: style.copy() as! NSParagraphStyle, range: NSRange(location: 0, length: text.length)) }
            result.append(text); location = NSMaxRange(paragraph); number += 1
        }
        if range.length == 0 {
            let style = NSMutableParagraphStyle(); style.textLists = newList.map { [$0] } ?? []; style.headIndent = newList == nil ? 0 : 24
            var attrs = attributes; attrs[.paragraphStyle] = style.copy() as! NSParagraphStyle
            if let newList { result.append(NSAttributedString(string: WriterList.marker(newList, number: 1), attributes: attrs)) }
            view.typingAttributes = attrs
        }
        replaceRange(range, with: result)
        view.setSelectedRange(NSRange(location: range.location, length: result.length))
        list = choice; canvas?.paginate()
    }
    func insertHorizontalRule(in view: NSTextView) -> Bool {
        guard !view.hasMarkedText(),
              let marker = MarkdownEditing.ruleMarker(storage.string, selection: view.selectedRange()),
              let container = view.textContainer else { return false }
        let width = floor(container.size.width - 2 * container.lineFragmentPadding - 2)
        guard width.isFinite, width > 0 else { return false }
        let image = NSImage(size: NSSize(width: width, height: 10), flipped: false) { rect in
            NSColor(white: 0.26, alpha: 1).setFill()
            NSRect(x: rect.minX, y: rect.midY, width: rect.width, height: 1).fill()
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(origin: .zero, size: image.size)
        let rule = NSMutableAttributedString(attachment: attachment)
        rule.append(NSAttributedString(string: "\n", attributes: view.typingAttributes))
        view.breakUndoCoalescing()
        let opensGroup = undo.groupingLevel == 0
        if opensGroup { undo.beginUndoGrouping() }
        defer { if opensGroup { undo.endUndoGrouping() } }
        view.insertText(rule, replacementRange: marker)
        undo.setActionName("Insert Horizontal Rule")
        view.breakUndoCoalescing()
        return true
    }

    func insertListNewline(in view: NSTextView) -> Bool {
        let caret = view.selectedRange()
        guard caret.length == 0, storage.length > 0, caret.location <= storage.length else { return false }
        let source = storage.string as NSString
        let paragraph = source.paragraphRange(for: caret)
        guard paragraph.length > 0, let style = storage.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle,
              let current = style.textLists.first else { return false }
        let line = source.substring(with: paragraph)
        guard let tab = line.firstIndex(of: "\t") else { return false }
        let prefix = (String(line[...tab]) as NSString).length
        var attrs = storage.attributes(at: min(caret.location, storage.length - 1), effectiveRange: nil)
        if line.dropFirst(prefix).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let plain = style.mutableCopy() as! NSMutableParagraphStyle
            plain.textLists = []; plain.headIndent = 0; plain.firstLineHeadIndent = 0
            attrs[.paragraphStyle] = plain.copy() as! NSParagraphStyle
            view.insertText(NSAttributedString(string: "", attributes: attrs), replacementRange: NSRange(location: paragraph.location, length: prefix))
            view.typingAttributes = attrs; list = .none
        } else {
            var number = 2, previous = paragraph.location
            while previous > 0 {
                let before = source.paragraphRange(for: NSRange(location: previous - 1, length: 0))
                let previousStyle = storage.attribute(.paragraphStyle, at: before.location, effectiveRange: nil) as? NSParagraphStyle
                guard previousStyle?.textLists.first === current else { break }
                number += 1; previous = before.location
            }
            attrs[.paragraphStyle] = style
            view.insertText(NSAttributedString(string: "\n" + WriterList.marker(current, number: number), attributes: attrs), replacementRange: caret)
            view.typingAttributes = attrs
        }
        return true
    }
    func insertFormula(_ source: String) async {
        guard !rendering, source.utf8.count <= 10_000 else { return }
        var count = 0
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in if value != nil { count += 1 } }
        guard count < 100 else { error = "Use up to 100 equations."; return }
        rendering = true; defer { rendering = false }
        do {
            let markup = try MathMarkup.render(source, display: false)
            let image = try await WordArt.image(markup)
            let columnWidth = (pageSize.width - 112 - Double(pageStyle.columnCount - 1) * 20) / Double(pageStyle.columnCount)
            let scale = min(size / 12, columnWidth / image.size.width, (pageSize.height - 112) / image.size.height)
            image.size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            guard let view = activeText else { throw ReferenceFailure("Click in the document first.") }
            let attachment = NSTextAttachment(); attachment.image = image; attachment.bounds = CGRect(origin: CGPoint(x: 0, y: -3), size: image.size)
            let string = NSMutableAttributedString(attachment: attachment)
            string.addAttributes([.init("remile.formula"): source], range: NSRange(location: 0, length: string.length))
            view.insertText(string, replacementRange: view.selectedRange())
        } catch { self.error = error.localizedDescription }
    }
    func setPageStyle(_ style: WriterPageStyle) {
        guard style.valid, style != pageStyle else { return }
        let before = pageStyle
        recordUndo(name: "Page") { $0.setPageStyle(before) }
        pageStyle = style
        if before.columnCount != style.columnCount { fitInlineImages() }
        changed(); canvas?.synchronise()
    }
    private func fitInlineImages() {
        let width = (pageSize.width - 112 - Double(pageStyle.columnCount - 1) * 20) / Double(pageStyle.columnCount)
        var replacements: [(NSRange, NSTextAttachment)] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let original = value as? NSTextAttachment, let image = original.image ?? (original.attachmentCell as? NSTextAttachmentCell)?.image, image.size.width > 0, image.size.height > 0 else { return }
            let scale = min(1, width / image.size.width, (pageSize.height - 112) / image.size.height)
            let replacement = NSTextAttachment(); replacement.image = image
            replacement.bounds = CGRect(origin: original.bounds.origin, size: CGSize(width: image.size.width * scale, height: image.size.height * scale))
            replacements.append((range, replacement))
        }
        for (range, replacement) in replacements { storage.addAttribute(.attachment, value: replacement, range: range) }
    }
    func setZoom(_ value: Double, fit: PageFit? = nil) {
        guard value.isFinite else { return }
        fitMode = fit
        let scale = min(2, max(0.25, value))
        if zoom != scale { zoom = scale }
    }
    func fitPage(_ mode: PageFit = .page) {
        desk?.fitPage(mode)
    }
    func fitWidth() { fitPage(.width) }
    func resizePaper(_ name: String, landscape: Bool) {
        guard PaperSize(rawValue: name) != nil, name != paper || landscape != self.landscape else { return }
        let before = (paper, self.landscape)
        recordUndo { $0.resizePaper(before.0, landscape: before.1) }
        let oldSize = pageSize
        paper = name; self.landscape = landscape
        let newSize = pageSize
        for index in objects.indices {
            objects[index].start = CGPoint(x: objects[index].start.x * newSize.width / oldSize.width, y: objects[index].start.y * newSize.height / oldSize.height)
            objects[index].end = CGPoint(x: objects[index].end.x * newSize.width / oldSize.width, y: objects[index].end.y * newSize.height / oldSize.height)
        }
        fitInlineImages(); changed(); canvas?.paginate()
    }
    @discardableResult func save(to destination: URL? = nil) -> Bool {
        canvas?.window?.makeFirstResponder(nil)
        do {
            if destination == nil, !dirty, url != nil { return true }
            var output = destination ?? url
            let current = url?.resolvingSymlinksInPath().standardizedFileURL
            var bytes: Data?
            if let requested = output, requested.resolvingSymlinksInPath().standardizedFileURL == current, let foreignDocument {
                bytes = try foreignDocument.updating(self)
                if bytes == nil {
                    guard destination == nil else { throw ReferenceFailure("This edit needs a DOCX copy to keep the original Word file.") }
                    output = nil
                }
            }
            guard let output = output ?? chooseDestination(pdf: false, copy: foreignDocument != nil) else { return false }
            guard output.pathExtension.lowercased() == "docx" else { throw ReferenceFailure("Save as DOCX. Use Export for a PDF copy.") }
            let replacesCurrent = output.resolvingSymlinksInPath().standardizedFileURL == current
            if replacesCurrent {
                if foreignDocument != nil && bytes == nil { throw ReferenceFailure("Choose a different name for the DOCX copy.") }
            } else { bytes = nil }
            let data = try bytes ?? WriterArchive.encode(self)
            let nextForeign = try bytes == nil ? nil : WriterForeignDocument(archive: WordArchive(data), text: storage)
            try StorageFileAccess.requireWritable(output)
            if replacesCurrent {
                try StorageFileAccess.replace(output, with: data) { try requireUnchangedSource($0) }
            } else {
                try data.write(to: output, options: .atomic)
            }
            foreignDocument = nextForeign
            url = output; sourceFingerprint = digest(data); dirty = false; revision = UUID(); didVisit?(output); return true
        }
        catch { self.error = error.localizedDescription; return false }
    }
    private func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    nonisolated static func digestFile(_ source: URL) throws -> String {
        let values = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, (values.fileSize ?? Int.max) <= 32_000_000 else { throw ReferenceFailure("Use a DOCX smaller than 32 MB.") }
        let file = try FileHandle(forReadingFrom: source); defer { try? file.close() }
        var hash = SHA256(), count = 0
        while let chunk = try file.read(upToCount: 65_536), !chunk.isEmpty {
            try Task.checkCancellation()
            count += chunk.count; guard count <= 32_000_000 else { throw ReferenceFailure("The Word file is too large.") }; hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func readPackage(_ url: URL) throws -> (archive: WordArchive, fingerprint: String) {
        let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard attributes.isRegularFile == true, (attributes.fileSize ?? Int.max) <= 32_000_000 else {
            throw ReferenceFailure("Use a DOCX smaller than 32 MB.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: 32_000_001) ?? Data()
        guard bytes.count <= 32_000_000 else { throw ReferenceFailure("The Word file is too large.") }
        return (try WordArchive(bytes), SourceDigest.hex(try SourceDigest.cancellableSHA256(bytes)))
    }
    private func requireUnchangedSource(_ source: URL) throws {
        guard let sourceFingerprint, try Self.digestFile(source) == sourceFingerprint else { throw ReferenceFailure("This file changed outside Writer. Save a copy to keep both versions.") }
    }
    func chooseDestination(pdf: Bool, exporting: Bool = false, copy: Bool = false, chooseFormat: Bool = true) -> URL? {
        let panel = NSSavePanel(); panel.title = exporting ? "Export a copy" : copy ? "Save a copy" : "Save"; panel.prompt = exporting ? "Export" : "Save"
        panel.nameFieldStringValue = title + (copy ? " copy" : "") + (pdf ? ".pdf" : ".docx")
        panel.allowedContentTypes = [UTType(filenameExtension: pdf ? "pdf" : "docx")!]
        let choice = WriterSaveFormat(panel: panel, pdf: pdf)
        if exporting && chooseFormat { panel.accessoryView = choice.view }
        return withExtendedLifetime(choice) { panel.runModal() == .OK ? panel.url : nil }
    }
    func exportCopy() {
        canvas?.window?.makeFirstResponder(nil)
        guard let output = chooseDestination(pdf: true, exporting: true) else { return }
        do { try requireCopyDestination(output); try data(for: output).write(to: output, options: .atomic) } catch { self.error = error.localizedDescription }
    }
    @discardableResult func saveAs(to output: URL? = nil) -> Bool {
        guard let output = output ?? chooseDestination(pdf: false, copy: true) else { return false }
        return save(to: output)
    }
    private func requireCopyDestination(_ output: URL) throws {
        guard output.standardizedFileURL != url?.standardizedFileURL else { throw ReferenceFailure("Choose a different name for the exported copy.") }
        try StorageFileAccess.requireWritable(output)
    }
    func data(for destination: URL) throws -> Data {
        if destination.pathExtension.lowercased() == "docx" { return try WriterArchive.encode(self) }
        if destination.pathExtension.lowercased() == "pdf", let canvas { return try canvas.pdf() }
        throw ReferenceFailure("Choose DOCX or PDF.")
    }
    func exportPDF(to destination: URL? = nil) {
        canvas?.window?.makeFirstResponder(nil)
        guard let destination = destination ?? chooseDestination(pdf: true, exporting: true, chooseFormat: false), let canvas else { return }
        do { try requireCopyDestination(destination); try canvas.pdf().write(to: destination, options: .atomic) } catch { self.error = error.localizedDescription }
    }
    func printDocument() {
        canvas?.window?.makeFirstResponder(nil)
        do {
            guard let canvas, let document = PDFDocument(data: try canvas.pdf()), let operation = document.printOperation(for: NSPrintInfo.shared.copy() as? NSPrintInfo, scalingMode: .pageScaleToFit, autoRotate: true) else { throw ReferenceFailure("Could not prepare this document for printing.") }
            operation.run()
        } catch { self.error = error.localizedDescription }
    }
    func open() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [UTType(filenameExtension: "docx")!]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { _ = await openFile(url) }
    }
    @discardableResult func openFile(_ url: URL, recordRecent: Bool = true) async -> Bool {
        guard !loading, confirmLeaving() else { return false }
        let expected = revision
        loading = true; defer { loading = false }
        do {
            let (archive, fingerprint) = try await Task.detached(priority: .userInitiated) {
                try Self.readPackage(url)
            }.value
            let candidate = WriterModel()
            try await WriterForeignImport.load(archive, into: candidate)
            let currentFingerprint = try await Task.detached(priority: .userInitiated) {
                try Self.digestFile(url)
            }.value
            try Task.checkCancellation()
            guard revision == expected else { throw ReferenceFailure("The document changed. Open the file again.") }
            guard currentFingerprint == fingerprint else { throw ReferenceFailure("The file changed while opening. Open it again.") }
            load(text: candidate.storage, objects: candidate.objects, paper: candidate.paper, landscape: candidate.landscape, pageStyle: candidate.pageStyle)
            self.url = url; sourceFingerprint = fingerprint; foreignDocument = candidate.foreignDocument; dirty = false; error = nil
            undo.removeAllActions(); selected = nil; revision = UUID(); canvas?.rebuild()
            if recordRecent { didVisit?(url) }
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func replaceBody(_ text: NSAttributedString) {
        let before = NSAttributedString(attributedString: storage)
        recordUndo { $0.replaceBody(before) }
        storage.setAttributedString(text); changed(); canvas?.paginate()
    }
    func load(text: NSAttributedString, objects: [WriterObject], paper: String, landscape: Bool, pageStyle: WriterPageStyle = WriterPageStyle()) {
        storage.setAttributedString(text); self.objects = objects; self.paper = paper; self.landscape = landscape; self.pageStyle = pageStyle
    }
    func confirmLeaving(in window: NSWindow? = nil, decision: (() -> RemileSaveDecision.Choice)? = nil) -> Bool {
        guard !loading else { error = "Wait for the document to open."; return false }
        guard dirty else { return true }
        switch decision?() ?? RemileSaveDecision.run(document: url?.lastPathComponent ?? "Untitled", in: window) {
        case .save: return save()
        case .discard: return true
        case .cancel: return false
        }
    }
}

@MainActor private final class WriterSaveFormat: NSObject {
    let panel: NSSavePanel
    let popup = NSPopUpButton()
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 44))
    init(panel: NSSavePanel, pdf: Bool) {
        self.panel = panel; super.init()
        popup.addItems(withTitles: ["DOCX", "PDF"]); popup.selectItem(at: pdf ? 1 : 0); popup.target = self; popup.action = #selector(change)
        let label = NSTextField(labelWithString: "Format"); label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 72).isActive = true
        let row = NSStackView(views: [label, popup])
        row.orientation = .horizontal; row.alignment = .centerY; row.spacing = 8; row.translatesAutoresizingMaskIntoConstraints = false
        popup.setAccessibilityLabel("Export format"); popup.widthAnchor.constraint(equalToConstant: 160).isActive = true
        view.addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20), row.centerYAnchor.constraint(equalTo: view.centerYAnchor), row.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20)])
        change()
    }
    @objc private func change() {
        let ext = popup.indexOfSelectedItem == 1 ? "pdf" : "docx"
        panel.allowedContentTypes = [UTType(filenameExtension: ext)!]
        panel.nameFieldStringValue = (panel.nameFieldStringValue as NSString).deletingPathExtension + "." + ext
    }
}
