import AppKit
import CoreText
import PDFKit

var checks = 0
func expect(_ condition: @autoclosure () -> Bool, _ label: String) {
    precondition(condition(), label); checks += 1
}
func rejects(_ label: String, operation: () async throws -> PDFPageOCR.Output, matching: (Error) -> Bool) async {
    do { _ = try await operation(); preconditionFailure(label) }
    catch { expect(matching(error), label + ": \(error)") }
}
func image(_ text: String, extra: String = "") -> CGImage {
    let context = CGContext(data: nil, width: 1000, height: 600, bitsPerComponent: 8,
                            bytesPerRow: 4000, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1000, height: 600))
    for (value, y) in [(text, 380.0), (extra, 30.0)] where !value.isEmpty {
        let string = NSAttributedString(string: value, attributes: [.font: NSFont.systemFont(ofSize: 35), .foregroundColor: NSColor.black])
        context.textPosition = CGPoint(x: 140, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(string), context)
    }
    return context.makeImage()!
}
func fixture() -> Data {
    let bytes = NSMutableData()
    var media = CGRect(x: 0, y: 0, width: 1000, height: 600)
    let context = CGContext(consumer: CGDataConsumer(data: bytes)!, mediaBox: &media, nil)!
    for text in ["LOCAL OCR PAGE ONE", "SECOND PAGE PRIVATE"] {
        context.beginPDFPage(nil)
        context.draw(image(text, extra: "OUTSIDE CROP MARKER"), in: media)
        context.endPDFPage()
    }
    context.closePDF()
    let document = PDFDocument(data: bytes as Data)!
    document.page(at: 0)!.setBounds(CGRect(x: 100, y: 100, width: 800, height: 400), for: .cropBox)
    return document.dataRepresentation()!
}

private actor RecordedProgress {
    var values: [PDFPageOCR.Progress] = []
    func append(_ value: PDFPageOCR.Progress) { values.append(value) }
}

@MainActor
func runChecks() async throws {
    _ = NSApplication.shared
    let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let original = fixture(), source = directory.appendingPathComponent("raster-only.pdf")
    try original.write(to: source)
    let document = PDFDocument(data: original)!
    expect(document.pageCount == 2 && document.page(at: 0)!.numberOfCharacters == 0, "Fixture is a two-page scan")
    let bitmap = try PDFPageOCR.raster(document.page(at: 0)!.pageRef!)
    expect(bitmap.width == 2200 && bitmap.height == 1100, "Crop box determines bounded raster aspect ratio")

    let progress = RecordedProgress()
    let whole = try await PDFPageOCR.searchable(data: original) { value in await progress.append(value) }
    let updates = await progress.values
    expect(updates.map(\.completed) == [0, 1, 2] && updates.allSatisfy { $0.total == 2 }, "Full-document progress reports both pages")
    expect(whole.pagesAdded == 2 && whole.scannedPages == 2, "Both scan pages received a layer")
    let output = whole.data!, reopened = PDFDocument(data: output)!
    expect(output.starts(with: original), "The searchable revision preserves the original PDF objects")
    try output.write(to: directory.appendingPathComponent("searchable.pdf"))
    let first = reopened.page(at: 0)!, second = reopened.page(at: 1)!
    expect(first.string?.uppercased().contains("LOCAL OCR PAGE ONE") == true, "Saved first page has actual selectable text")
    expect(second.string?.uppercased().contains("SECOND PAGE PRIVATE") == true, "Saved second page has actual selectable text")
    expect(first.string?.uppercased().contains("OUTSIDE CROP") == false, "Recognition is constrained to the visible crop")
    let hits = reopened.findString("LOCAL OCR PAGE ONE", withOptions: [.caseInsensitive])
    expect(hits.count == 1, "The PDF reader can search for the new text")
    let bounds = hits[0].bounds(for: first)
    expect(bounds.intersects(CGRect(x: 140, y: 370, width: 390, height: 45)), "The searchable text sits over the scanned words")
    let selected = first.selection(for: bounds)
    expect(selected?.string?.contains("LOCAL OCR PAGE ONE") == true, "Selecting the scanned words yields copyable text")
    let processed = try PDFPageOCR.raster(first.pageRef!)
    expect(bitmap.dataProvider?.data as Data? == processed.dataProvider?.data as Data?, "OCR leaves the original rendering pixel-identical")
    expect((try? Data(contentsOf: source)) == original, "Recognition leaves the source file untouched until Save")

    let single = try await PDFPageOCR.searchable(data: original, page: 2)
    let mixed = PDFDocument(data: single.data!)!
    expect(single.pagesAdded == 1 && mixed.page(at: 0)!.numberOfCharacters == 0, "Current Page changes only the requested page")
    expect(mixed.page(at: 1)!.string?.uppercased().contains("SECOND PAGE PRIVATE") == true, "Current Page produces a searchable PDF")
    let repeated = try await PDFPageOCR.searchable(data: single.data!)
    expect(repeated.scannedPages == 1 && repeated.pagesAdded == 1, "Existing searchable pages are skipped")
    let noChanges = try await PDFPageOCR.searchable(data: output)
    expect(noChanges.data == nil && noChanges.scannedPages == 0, "Running OCR again does not duplicate text")

    await rejects("Invalid bytes are rejected", operation: { try await PDFPageOCR.searchable(data: Data("invalid".utf8)) }, matching: { if case PDFPageOCR.Failure.invalidPDF = $0 { return true }; return false })
    await rejects("Out-of-range page is rejected", operation: { try await PDFPageOCR.searchable(data: original, page: 3) }, matching: { if case PDFPageOCR.Failure.page = $0 { return true }; return false })
    let encrypted = PDFDocument(data: original)!.dataRepresentation(options: [PDFDocumentWriteOption.ownerPasswordOption: "owner", PDFDocumentWriteOption.userPasswordOption: "reader"])!
    await rejects("Encrypted PDFs cannot lose their protection", operation: { try await PDFPageOCR.searchable(data: encrypted) }, matching: { if case PDFPageOCR.Failure.protected = $0 { return true }; return false })
    let cancelled = Task { try await PDFPageOCR.searchable(data: original); }
    cancelled.cancel()
    await rejects("A cancelled pass cannot publish OCR output", operation: { try await cancelled.value }, matching: { $0 is CancellationError })

    let blank = NSImage(size: CGSize(width: 320, height: 320), flipped: false) { rect in
        NSColor.white.setFill()
        rect.fill()
        return true
    }
    document.insert(PDFPage(image: blank)!, at: document.pageCount)
    let withBlank = try await PDFPageOCR.searchable(data: document.dataRepresentation()!)
    expect(withBlank.scannedPages == 3 && withBlank.pagesAdded == 2, "Blank pages are counted and left unchanged")
    expect(PDFDocument(data: withBlank.data!)!.page(at: 2)!.numberOfCharacters == 0, "No phantom text is added to a blank page")
    print("\(checks) searchable OCR checks passed.")
}

Task { @MainActor in
    do { try await runChecks(); exit(0) }
    catch { print("OCR checks failed: \(error)"); exit(1) }
}
RunLoop.main.run()
