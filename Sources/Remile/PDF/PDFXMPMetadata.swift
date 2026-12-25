import ImageIO
import PDFKit

enum PDFXMPMetadata {
    static func dublinCoreTags(in document: PDFDocument) -> [String: CGImageMetadataTag] {
        var stream: CGPDFStreamRef?
        var format = CGPDFDataFormat.raw
        guard let catalog = document.documentRef?.catalog, CGPDFDictionaryGetStream(catalog, "Metadata", &stream), let stream,
              let data = CGPDFStreamCopyData(stream, &format), CFDataGetLength(data) <= 256_000,
              let metadata = CGImageMetadataCreateFromXMPData(data),
              let tags = CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag] else { return [:] }
        var result: [String: CGImageMetadataTag] = [:]
        for tag in tags where CGImageMetadataTagCopyNamespace(tag) as String? == "http://purl.org/dc/elements/1.1/" {
            if let name = CGImageMetadataTagCopyName(tag) as String?, result[name] == nil { result[name] = tag }
        }
        return result
    }
}
