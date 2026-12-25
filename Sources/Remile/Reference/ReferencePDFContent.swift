import PDFKit
import CryptoKit

/// Only coalesce local, unmarked copies of the same paper. Ambiguity keeps both files.
enum ReferencePDFContent {
    static func same(_ first: Data, _ second: Data) -> Bool {
        guard let a = PDFDocument(data: first), let b = PDFDocument(data: second),
              a.pageCount == b.pageCount, a.pageCount > 0, eligible(a), eligible(b),
              sameOutline(a.outlineRoot, b.outlineRoot, depth: 0) else { return false }
        var hasText = false
        for index in 0..<a.pageCount {
            guard !Task.isCancelled, autoreleasepool(invoking: {
                guard let p = a.page(at: index), let q = b.page(at: index),
                      p.rotation == q.rotation, sameRect(p.bounds(for: .mediaBox), q.bounds(for: .mediaBox)),
                      sameRect(p.bounds(for: .cropBox), q.bounds(for: .cropBox)),
                      p.label == q.label, let text = p.string, text == q.string,
                      p.annotations.count == q.annotations.count else { return false }
                for (left, right) in zip(p.annotations, q.annotations) {
                    guard left.type == "Link", right.type == "Link", sameRect(left.bounds, right.bounds),
                          left.contents == right.contents, sameAction(left.action, right.action) else { return false }
                }
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { hasText = true }
                guard let image = pixels(p) else { return false }
                return image == pixels(q)
            }) else { return false }
        }
        return hasText
    }

    // PDF writers round coordinates differently on export.
    private static func sameRect(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.001 && abs(a.minY - b.minY) < 0.001 &&
        abs(a.width - b.width) < 0.001 && abs(a.height - b.height) < 0.001
    }

    private static func eligible(_ document: PDFDocument) -> Bool {
        guard !document.isEncrypted, let catalog = document.documentRef?.catalog else { return false }
        var object: CGPDFObjectRef?
        for key in ["AcroForm", "Perms", "Collection", "AF", "OCProperties", "AA"] {
            if CGPDFDictionaryGetObject(catalog, key, &object) { return false }
        }
        var names: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(catalog, "Names", &names), let names {
            if CGPDFDictionaryGetObject(names, "EmbeddedFiles", &object) || CGPDFDictionaryGetObject(names, "JavaScript", &object) { return false }
        }
        return true
    }

    private static func sameOutline(_ a: PDFOutline?, _ b: PDFOutline?, depth: Int) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        guard depth < 32, a.label == b.label, a.numberOfChildren == b.numberOfChildren,
              sameAction(a.action, b.action) else { return false }
        for i in 0..<a.numberOfChildren {
            guard sameOutline(a.child(at: i), b.child(at: i), depth: depth + 1) else { return false }
        }
        return true
    }

    private static func sameAction(_ a: PDFAction?, _ b: PDFAction?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x as PDFActionURL, y as PDFActionURL): return x.url == y.url
        case let (x as PDFActionGoTo, y as PDFActionGoTo):
            guard let p = x.destination.page, let q = y.destination.page else { return false }
            return p.document?.index(for: p) == q.document?.index(for: q) && x.destination.point == y.destination.point
        default: return false
        }
    }

    // Render one pair at a time, including margins outside the crop box.
    private static func pixels(_ page: PDFPage) -> Data? {
        guard let ref = page.pageRef else { return nil }
        let box = ref.getBoxRect(.mediaBox)
        guard box.width > 0, box.height > 0, box.width <= 2048, box.height <= 2048 else { return nil }
        let width = Int(ceil(box.width)), height = Int(ceil(box.height))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(ref)
        guard let data = context.data else { return nil }
        return withExtendedLifetime(context) { Data(SHA256.hash(data: Data(bytesNoCopy: data, count: context.bytesPerRow * height, deallocator: .none))) }
    }
}
