import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Vision

/// Run local recognition on one raster at a time and write a selectable layer into a PDF copy.
enum PDFPageOCR {
    static let maximumBytes = 256 * 1024 * 1024
    static let maximumRasterEdge = 2200

    enum Failure: LocalizedError {
        case invalidPDF, tooLarge, protected, signed, page, rendering, output, changed, outputLimit

        var errorDescription: String? {
            switch self {
            case .invalidPDF: return "This PDF could not be opened for text recognition."
            case .tooLarge: return "Text recognition supports PDFs up to 256 MB."
            case .protected: return "This PDF does not allow changes to its text."
            case .signed: return "Adding searchable text would affect this PDF’s signatures."
            case .page: return "This page is no longer available."
            case .rendering: return "This page could not be prepared for recognition."
            case .output: return "The searchable PDF could not be verified. No changes were kept."
            case .changed: return "The PDF changed during recognition. Try again."
            case .outputLimit: return "This PDF exceeds the supported recognition size."
            }
        }
    }

    struct Progress: Sendable {
        let completed: Int
        let total: Int
    }

    struct Output: Sendable {
        let data: Data?
        let pagesAdded: Int
        let scannedPages: Int
        var indexText: [Int: String] = [:]
    }

    private struct Raster {
        let image: CGImage
        let toPage: CGAffineTransform

        func point(_ normalised: CGPoint) -> CGPoint {
            CGPoint(x: normalised.x * CGFloat(image.width), y: normalised.y * CGFloat(image.height)).applying(toPage)
        }
    }

    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private var request: VNRecognizeTextRequest?

        func check() throws {
            if lock.withLock({ stopped }) { throw CancellationError() }
            try Task.checkCancellation()
        }

        func register(_ request: VNRecognizeTextRequest) throws {
            try lock.withLock {
                guard !stopped else { throw CancellationError() }
                self.request = request
            }
        }

        func finishRequest() {
            lock.withLock { request = nil }
        }

        func cancel() {
            let active = lock.withLock {
                stopped = true
                return request
            }
            active?.cancel()
        }
    }

    /// Page numbers are one-based. Passing nil processes the entire PDF.
    static func searchable(data: Data, page: Int? = nil, includeMixedForIndex: Bool = false,
                           progress: @escaping @Sendable (Progress) async -> Void = { _ in }) async throws -> Output {
        try Task.checkCancellation()
        guard !data.isEmpty else { throw Failure.invalidPDF }
        guard data.count <= maximumBytes else { throw Failure.tooLarge }
        let cancellation = Cancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try await recognise(data: data, page: page, includeMixedForIndex: includeMixedForIndex, cancellation: cancellation, progress: progress)
        }
        return try await withTaskCancellationHandler {
            let output = try await worker.value
            try Task.checkCancellation()
            return output
        } onCancel: {
            cancellation.cancel()
            worker.cancel()
        }
    }

    // PDFKit character bounds can be in rotated text space. Line selections use page coordinates.
    private static func nativeLines(_ page: PDFPage) -> [CGRect] {
        let range = NSRange(location: 0, length: page.numberOfCharacters)
        return page.selection(for: range)?.selectionsByLine().map { $0.bounds(for: page) }.filter { !$0.isEmpty } ?? []
    }

    static func needsBodyText(_ page: PDFPage, text: String) -> Bool {
        guard !text.isEmpty, text.utf16.count <= 120, page.numberOfCharacters <= 256, let reference = page.pageRef else { return false }
        let crop = reference.getBoxRect(.cropBox)
        let centre = crop.insetBy(dx: crop.width * 0.1, dy: crop.height * 0.15)
        let lines = nativeLines(page)
        guard !lines.isEmpty, !lines.contains(where: centre.intersects) else { return false }
        return PDFImageRegions.scan(reference).images.contains {
            let visible = $0.bounds.intersection(crop)
            return visible.width >= crop.width * 0.55 && visible.height >= crop.height * 0.45
        }
    }

    private static func recognise(data: Data, page: Int?, includeMixedForIndex: Bool, cancellation: Cancellation,
                                  progress: @escaping @Sendable (Progress) async -> Void) async throws -> Output {
        try cancellation.check()
        guard let document = PDFDocument(data: data), document.pageCount > 0 else { throw Failure.invalidPDF }
        guard !document.isLocked, !document.isEncrypted, document.allowsCopying, document.allowsDocumentChanges else {
            throw Failure.protected
        }
        guard !PDFFormPreservation.hasDigitalSignature(document) else { throw Failure.signed }
        let pages: Range<Int>
        if let page {
            guard (1...document.pageCount).contains(page) else { throw Failure.page }
            pages = (page - 1)..<page
        } else {
            pages = 0..<document.pageCount
        }

        let overlay = NSMutableData()
        guard let consumer = CGDataConsumer(data: overlay as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw Failure.output }
        var layers: [PDFOCRLayer.Page] = []
        var indexText = [Int: String]()
        var scanned = 0
        var characters = 0
        await progress(Progress(completed: 0, total: pages.count))
        for (completed, index) in pages.enumerated() {
            try cancellation.check()
            try autoreleasepool {
                guard let page = document.page(at: index), let reference = page.pageRef else { throw Failure.page }
                let existing = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !existing.isEmpty && !(includeMixedForIndex && needsBodyText(page, text: existing)) { return }
                scanned += 1
                let raster = try makeRaster(reference)
                let observations = try recognise(raster.image, cancellation: cancellation)
                let text = observations.compactMap { observation in
                    observation.topCandidates(1).first.map { (text: $0.string, region: observation) }
                }.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                guard !text.isEmpty else { return }
                characters += text.reduce(0) { $0 + $1.text.utf16.count }
                guard characters <= 10_000_000 else { throw Failure.outputLimit }

                if !existing.isEmpty {
                    let native = nativeLines(page)
                    let lines = text.filter { line in
                        let a = raster.point(line.region.bottomLeft), b = raster.point(line.region.topRight)
                        let bounds = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
                        return !native.contains { bounds.intersects($0) }
                    }
                    if !lines.isEmpty { indexText[index] = lines.map(\.text).joined(separator: "\n") }
                    return
                }

                var box = reference.getBoxRect(.cropBox)
                let media = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
                context.beginPDFPage([kCGPDFContextMediaBox: media] as CFDictionary)
                for line in text {
                    draw(line.text, region: line.region, in: raster, context: context)
                }
                context.endPDFPage()
                layers.append(PDFOCRLayer.Page(index: index, bounds: box))
            }
            try cancellation.check()
            await progress(Progress(completed: completed + 1, total: pages.count))
        }
        context.closePDF()
        try cancellation.check()
        guard !layers.isEmpty else { return Output(data: nil, pagesAdded: 0, scannedPages: scanned, indexText: indexText) }

        let output: Data
        do {
            output = try PDFOCRLayer.append(overlay as Data, pages: layers, to: document, source: data)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Failure.output
        }
        guard let reopened = PDFDocument(data: output), reopened.pageCount == document.pageCount else { throw Failure.output }
        for layer in layers {
            try cancellation.check()
            guard let page = reopened.page(at: layer.index), page.numberOfCharacters > 0,
                  page.bounds(for: .cropBox) == document.page(at: layer.index)?.bounds(for: .cropBox),
                  page.rotation == document.page(at: layer.index)?.rotation else { throw Failure.output }
        }
        return Output(data: output, pagesAdded: layers.count, scannedPages: scanned, indexText: indexText)
    }

    private static func recognise(_ image: CGImage, cancellation: Cancellation) throws -> [VNRecognizedTextObservation] {
        try cancellation.check()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.minimumTextHeight = 0.006
        try cancellation.register(request)
        defer { cancellation.finishRequest() }
        do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([request]) }
        catch { try cancellation.check(); throw error }
        try cancellation.check()
        return request.results ?? []
    }

    private static func draw(_ text: String, region: VNRectangleObservation, in raster: Raster, context: CGContext) {
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        let attributes = [kCTFontAttributeName: font] as CFDictionary
        guard let string = CFAttributedStringCreate(nil, text as CFString, attributes) else { return }
        let line = CTLineCreateWithAttributedString(string)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let advance = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        guard advance > 0, ascent + descent > 0 else { return }
        let origin = raster.point(region.bottomLeft)
        let right = raster.point(region.bottomRight)
        let top = raster.point(region.topLeft)
        let x = CGVector(dx: (right.x - origin.x) / advance, dy: (right.y - origin.y) / advance)
        let y = CGVector(dx: (top.x - origin.x) / (ascent + descent), dy: (top.y - origin.y) / (ascent + descent))
        let baseline = CGPoint(x: origin.x + y.dx * descent, y: origin.y + y.dy * descent)
        guard [x.dx, x.dy, y.dx, y.dy, baseline.x, baseline.y].allSatisfy(\.isFinite) else { return }
        context.saveGState()
        context.concatenate(CGAffineTransform(a: x.dx, b: x.dy, c: y.dx, d: y.dy, tx: baseline.x, ty: baseline.y))
        context.textMatrix = .identity
        context.textPosition = .zero
        context.setTextDrawingMode(.invisible)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// CoreGraphics supplies the crop and rotation transform. Retain its exact inverse for text placement.
    static func raster(_ page: CGPDFPage) throws -> CGImage { try makeRaster(page).image }

    private static func makeRaster(_ page: CGPDFPage) throws -> Raster {
        let crop = page.getBoxRect(.cropBox), angle = (Int(page.rotationAngle) % 360 + 360) % 360
        guard crop.origin.x.isFinite, crop.origin.y.isFinite, crop.width.isFinite, crop.height.isFinite,
              crop.width > 0, crop.height > 0, angle % 90 == 0 else { throw Failure.rendering }
        let rotated = angle == 90 || angle == 270
        let size = CGSize(width: rotated ? crop.height : crop.width, height: rotated ? crop.width : crop.height)
        let scale = CGFloat(maximumRasterEdge) / max(size.width, size.height)
        let width = max(1, min(maximumRasterEdge, Int((size.width * scale).rounded())))
        let height = max(1, min(maximumRasterEdge, Int((size.height * scale).rounded())))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure.rendering }
        let destination = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(destination)
        context.clip(to: destination)
        let transform = page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true)
            .concatenating(CGAffineTransform(scaleX: CGFloat(width) / size.width, y: CGFloat(height) / size.height))
        context.concatenate(transform)
        context.clip(to: crop)
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { throw Failure.rendering }
        return Raster(image: image, toPage: transform.inverted())
    }
}
