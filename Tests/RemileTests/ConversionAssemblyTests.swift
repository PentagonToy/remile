import AppKit
import PDFKit
import XCTest
@testable import Remile

final class ConversionAssemblyTests: XCTestCase {
    @MainActor func testBatchAddKeepsFirstOccurrenceAndValidatesBeforeChangingSelection() {
        let files = ["two.pdf", "one.pdf", "three.pdf"].map { URL(fileURLWithPath: $0) }
        let convert = ConversionModel()
        let combine = CombinationModel()
        for batch in [[files[0], files[0]], [files[1], files[0], files[2], files[1]]] {
            convert.add(batch)
            combine.add(batch)
        }
        XCTAssertEqual(convert.inputs, files)
        XCTAssertEqual(combine.inputs, files)
        combine.add([URL(fileURLWithPath: "other.md")])
        XCTAssertNotNil(combine.error)
        XCTAssertEqual(combine.inputs, files)
        convert.combined = files[0]
        convert.add(files)
        XCTAssertEqual(convert.combined, files[0])
    }

    func testPreviewsCombineMixedFilesInChosenOrderAndRejectMissingInputs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let image = root.appendingPathComponent("first.png")
        let pixel = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
                                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(pixel.representation(using: .png, properties: [:])).write(to: image)

        let source = root.appendingPathComponent("existing.pdf")
        let bounds = CGRect(x: 0, y: 0, width: 240, height: 360)
        var pageBounds = bounds
        let context = try XCTUnwrap(CGContext(source as CFURL, mediaBox: &pageBounds, nil))
        context.beginPDFPage(nil)
        context.fill(bounds)
        context.endPDFPage()
        context.closePDF()
        let original = try Data(contentsOf: source)

        let failed = root.appendingPathComponent("missing.png")
        let converter = DocumentConverter(temporaryRoot: root)
        let batch = try await converter.prepare([image, source, failed], progress: { _, _ in })
        XCTAssertNotNil(batch.items.last?.message)
        XCTAssertThrowsError(try batch.combinedPDF(in: [source, image, failed]))

        let ready = try await converter.prepare([image, source], progress: { _, _ in })
        let url = try ready.combinedPDF(in: [source, image])
        let combined = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(combined.pageCount, 2)
        XCTAssertEqual(combined.page(at: 0)?.bounds(for: .mediaBox).size, bounds.size)
        XCTAssertEqual(combined.page(at: 1)?.bounds(for: .mediaBox).size, CGSize(width: 612, height: 792))
        XCTAssertEqual(try Data(contentsOf: source), original)
    }
}
