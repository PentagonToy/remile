import XCTest
import CoreText
import PDFKit
@testable import Remile

@MainActor final class PDFSelectionTextTests: XCTestCase {
    func testOverlaySkipsInvalidCoordinatesDuringPDFLayout() throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 64, height: 64)
        let view = UnstableHighlightPDFView(frame: frame)
        let document = PDFDocument()
        let page = PDFPage()
        document.insert(page, at: 0)
        view.document = document
        let overlay = HighlightOverlay(pdfView: view, page: page)
        overlay.frame = frame
        view.addSubview(overlay)
        let valid = NSRect(x: 20, y: 20, width: 24, height: 24)
        let unavailable = NSRect(x: 2, y: 2, width: 8, height: 8)
        let marks = [NSRect.null, unavailable, valid].map {
            UnreadableLineSelection(page: page, ranges: [], rectangle: $0)
        }
        overlay.update(marks)
        XCTAssertEqual(overlay.rectangles, [unavailable, valid])

        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        overlay.draw(frame)
        XCTAssertEqual(view.convertedRectangles, [unavailable, valid])
        XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: 32, y: 32)).alphaComponent, 0)

        view.document = PDFDocument()
        overlay.draw(frame)
        XCTAssertEqual(view.convertedRectangles.count, 2)
    }

    func testHighlightReadsPageRangesWithoutCallingTheLineStringGetter() throws {
        _ = NSApplication.shared
        let bytes = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = try XCTUnwrap(CGDataConsumer(data: bytes))
        let writer = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        writer.beginPDFPage(nil)
        let text = NSAttributedString(string: "Remile editing fixture", attributes: [.font: NSFont.systemFont(ofSize: 16)])
        writer.textPosition = CGPoint(x: 72, y: 700)
        CTLineDraw(CTLineCreateWithAttributedString(text), writer)
        writer.endPDFPage(); writer.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: bytes as Data))
        let page = try XCTUnwrap(document.page(at: 0))
        let readable = UnreadableLineSelection(page: page, ranges: [NSRange(location: 0, length: 6)])
        XCTAssertEqual(PDFSelectionText.string(for: readable, on: page), "Remile")
        let marks = try PDFEditing.highlights(for: readable, in: document)
        XCTAssertEqual(marks.count, 1)
        XCTAssertNil(marks.first?.1.contents)
        let separated = UnreadableLineSelection(page: page, ranges: [NSRange(location: 0, length: 6), NSRange(location: 7, length: 7)])
        XCTAssertEqual(PDFSelectionText.string(for: separated, on: page), "Remileediting")

        let length = (try XCTUnwrap(page.string) as NSString).length
        for range in [
            NSRange(location: NSNotFound, length: 1),
            NSRange(location: -1, length: 1),
            NSRange(location: 0, length: -1),
            NSRange(location: 0, length: 0),
            NSRange(location: 1, length: Int.max),
            NSRange(location: length, length: 1)
        ] {
            let invalid = UnreadableLineSelection(page: page, ranges: [range])
            XCTAssertNil(PDFSelectionText.string(for: invalid, on: page))
            XCTAssertThrowsError(try PDFEditing.highlights(for: invalid, in: document))
        }
        XCTAssertTrue(page.annotations.isEmpty)
    }
}

private final class UnreadableLineSelection: PDFSelection {
    let sourcePage: PDFPage
    let textRanges: [NSRange]
    let rectangle: NSRect
    init(page: PDFPage, ranges: [NSRange], rectangle: NSRect = NSRect(x: 72, y: 700, width: 120, height: 18)) {
        sourcePage = page; textRanges = ranges
        self.rectangle = rectangle
        super.init(document: page.document!)
    }
    override var pages: [PDFPage] { [sourcePage] }
    override var string: String? { preconditionFailure("Do not call PDFKit's unsafe line string getter") }
    override func numberOfTextRanges(on page: PDFPage) -> Int { textRanges.count }
    override func range(at index: Int, on page: PDFPage) -> NSRange { textRanges[index] }
    override func selectionsByLine() -> [PDFSelection] { [self] }
    override func bounds(for page: PDFPage) -> NSRect { rectangle }
}

@MainActor private final class UnstableHighlightPDFView: PDFView {
    private(set) var convertedRectangles: [NSRect] = []
    override func convert(_ rect: NSRect, from page: PDFPage) -> NSRect {
        convertedRectangles.append(rect)
        return rect.minX == 2 ? NSRect(x: CGFloat.nan, y: 0, width: 12, height: 12) : rect
    }
}
