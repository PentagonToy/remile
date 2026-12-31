import AppKit
import PDFKit

/// Keep geometry only. Read text from the current attachment on demand.
struct RemarkableInk: Codable, Equatable, Sendable {
    let background: String
    var bounds: [Int: CGRect]

    func compared(to previous: RemarkableReference?) -> Self {
        guard let previous, previous.ink?.background != background else { return self }
        return Self(background: background, bounds: [:])
    }

    static func nearbyLine(on page: PDFPage, ink: CGRect) -> String? {
        let crop = page.bounds(for: .cropBox)
        guard page.rotation == 0, page.document?.allowsCopying == true, crop.contains(ink),
              ink.width > 0, ink.height > 0, ink.height <= crop.height * 0.06,
              let selection = page.selection(for: ink.insetBy(dx: -24, dy: -10)) else { return nil }
        let candidates = selection.selectionsByLine().compactMap { line -> (CGFloat, String)? in
            let rect = line.bounds(for: page)
            guard !rect.isEmpty, let text = page.selectionForLine(at: CGPoint(x: rect.midX, y: rect.midY))?.string?
                .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            let dx = max(0, rect.minX - ink.maxX, ink.minX - rect.maxX)
            let dy = abs(ink.midY - rect.midY)
            guard dy <= max(6, rect.height) else { return nil }
            return (hypot(dx, dy), String(text.prefix(220)))
        }.sorted { $0.0 < $1.0 }
        guard let first = candidates.first, candidates.count == 1 || candidates[1].0 - first.0 > 2 else { return nil }
        return first.1
    }
}

/// Experimental Paper Pro Move canvas. Custom transforms fail in the helper rather than moving ink silently.
enum RemarkablePDF {
    static func render(_ reply: RemarkableCloudReply, in folder: URL) throws -> URL {
        try prepare(reply, in: folder).file
    }

    static func prepare(_ reply: RemarkableCloudReply, in folder: URL) throws -> (file: URL, ink: RemarkableInk?) {
        guard let pages = reply.pages, !pages.isEmpty, pages.count <= 500 else {
            throw ReferenceFailure("The received document has no supported pages.")
        }
        let background: PDFDocument?
        if let path = reply.background {
            background = PDFDocument(url: try child(path, in: folder))
        } else {
            background = nil
        }
        if reply.background != nil && background == nil {
            throw ReferenceFailure("The original PDF could not be opened.")
        }
        let file = folder.appendingPathComponent("received.pdf")
        if let background, let path = reply.background, pages.count == background.pageCount,
            pages.enumerated().allSatisfy({ $0.element.svg == nil && $0.element.backgroundPage == $0.offset }) {
            // Preserve the complete original, including its text encoding and metadata.
            let original = try Data(contentsOf: child(path, in: folder), options: .mappedIfSafe)
            try original.write(to: file, options: .atomic)
            return (file, nil)
        }
        // Older notebooks retain a wider canvas even when opened on a Move.
        // Expand to the generated ink bounds rather than clipping those pages.
        let inkBounds = pages.compactMap(\.bounds)
        guard inkBounds.allSatisfy({ $0.count == 4 && $0.allSatisfy { $0.isFinite && abs($0) <= 10000 } }) else {
            throw ReferenceFailure("Unsupported ink bounds.")
        }
        let halfWidth = inkBounds.reduce(954 * 72.0 / 226 / 2) { width, box in
            max(width, abs(box[0]), abs(box[0] + box[2]))
        }
        let topPadding = max(0, -(inkBounds.map { $0[1] }.min() ?? 0))
        let bottom = inkBounds.reduce(1696 * 72.0 / 226) { height, box in max(height, box[1] + box[3]) }
        let canvas = CGSize(width: halfWidth * 2, height: bottom + topPadding)
        var mediaBox = CGRect(origin: .zero, size: canvas)
        let renderedFile = folder.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: renderedFile) }
        guard let consumer = CGDataConsumer(url: renderedFile as CFURL),
            let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        var marks: [Int: CGRect] = [:]
        for (index, page) in pages.enumerated() {
            try Task.checkCancellation()
            try autoreleasepool {
                let source: PDFPage?
                if let index = page.backgroundPage {
                    guard let document = background, index >= 0, index < document.pageCount,
                        let original = document.page(at: index), page.svg == nil || original.rotation == 0
                    else {
                        throw ReferenceFailure(
                            "This PDF page layout is not supported yet. Export it from reMarkable instead.")
                    }
                    source = original
                } else {
                    source = nil
                }
                context.beginPDFPage(nil)
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(CGRect(origin: .zero, size: canvas))
                if let source, page.svg != nil {
                    let bounds = source.bounds(for: .mediaBox)
                    guard bounds.width > 0, bounds.height > 0 else { throw ReferenceFailure("Invalid PDF page size.") }
                    let scale = min(canvas.width / bounds.width, canvas.height / bounds.height)
                    context.saveGState()
                    context.translateBy(
                        x: (canvas.width - bounds.width * scale) / 2, y: (canvas.height - bounds.height * scale) / 2)
                    context.scaleBy(x: scale, y: scale)
                    source.draw(with: .mediaBox, to: context)
                    context.restoreGState()
                }
                if let svg = page.svg {
                    guard let box = page.bounds, box.count == 4, box.allSatisfy({ $0.isFinite && abs($0) <= 10000 }),
                        box[2] > 0, box[3] > 0,
                        let image = NSImage(contentsOf: try child(svg, in: folder))
                    else { throw ReferenceFailure("The handwriting could not be rendered.") }
                    let graphics = NSGraphicsContext(cgContext: context, flipped: false)
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = graphics
                    let ink = CGRect(x: canvas.width / 2 + box[0], y: canvas.height - topPadding - box[1] - box[3],
                                     width: box[2], height: box[3])
                    if source != nil { marks[index] = ink }
                    image.draw(in: ink, from: .zero, operation: .sourceOver, fraction: 1)
                    NSGraphicsContext.restoreGraphicsState()
                }
                context.endPDFPage()
            }
        }
        context.closePDF()
        guard let result = PDFDocument(url: renderedFile), result.pageCount == pages.count else {
            throw ReferenceFailure("The received PDF is incomplete.")
        }
        // Copy unmarked source pages instead of fitting them to the device canvas.
        // This also retains searchable text, page boxes, rotation and PDF annotations.
        for (index, page) in pages.enumerated() where page.svg == nil {
            try Task.checkCancellation()
            guard let originalIndex = page.backgroundPage else { continue }
            guard let original = background?.page(at: originalIndex)?.copy() as? PDFPage else {
                throw ReferenceFailure("The original PDF page could not be preserved.")
            }
            result.removePage(at: index)
            result.insert(original, at: index)
        }
        if let attributes = background?.documentAttributes { result.documentAttributes = attributes }
        guard result.write(to: file) else { throw CocoaError(.fileWriteUnknown) }
        guard !marks.isEmpty, let path = reply.background, background?.allowsCopying == true else { return (file, nil) }
        let original = try Data(contentsOf: child(path, in: folder), options: .mappedIfSafe)
        let digest = SourceDigest.hex(try SourceDigest.cancellableSHA256(original))
        return (file, RemarkableInk(background: digest, bounds: marks))
    }
    static func child(_ name: String, in root: URL) throws -> URL {
        var component = root
        for part in name.split(separator: "/") {
            component.appendPathComponent(String(part))
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: component.path)) == nil else {
                throw ReferenceFailure("Symbolic links are not permitted in received documents.")
            }
        }
        let path = root.appendingPathComponent(name).standardizedFileURL.resolvingSymlinksInPath()
        let parent = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        guard !name.hasPrefix("/"), path.path.hasPrefix(parent) else {
            throw ReferenceFailure("Unsafe received document path.")
        }
        return path
    }
}
