import ImageIO
import PDFKit

/// Inspect the compiled document locally. Findings describe the disclosure without repeating personal details.
enum TeXAnonymityCheck {
    private static let placeholders: Set<String> = [
        "", "anonymous", "anonymous author", "anonymous authors", "anonymous author s", "anonymous submission",
        "author omitted", "authors omitted", "author withheld", "authors withheld", "withheld for review",
        "omitted for review", "omitted for double blind review", "omitted for blind review", "under review"
    ]

    static func findings(in document: PDFDocument, snapshot: URL, compiledSources: Set<String>, job: TeXCompileJob) throws -> [TeXDiagnostic] {
        var findings: [TeXDiagnostic] = []
        func warn(_ message: String, file: String? = nil, line: Int? = nil) {
            findings.append(.init(id: Int.min + findings.count, severity: .warning, message: message, file: file, line: line))
        }

        let infoAuthor = document.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String ?? ""
        if !isPlaceholder(infoAuthor) || xmpAuthors(in: document).contains(where: { !isPlaceholder($0) }) {
            warn("Author in PDF metadata.")
        }

        let frontPage = String((document.page(at: 0)?.string ?? "").prefix(40_000))
        if frontPage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            warn("Page 1 has no readable text.")
            return findings
        }
        if frontPage.range(of: #"[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}"#, options: [.regularExpression, .caseInsensitive]) != nil {
            warn("Email address on page 1.")
        }

        let pageWords = " " + words(frontPage) + " "
        for file in compiledSources.sorted() {
            try job.checkCancellation()
            let url = snapshot.appendingPathComponent(file)
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4_000_000,
                  let source = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let authors = TeXSourceTools.argumentLines(in: source, command: "author", allowsOptionalArgument: true) { declaration in
                declaration.components(separatedBy: "\\and").contains { candidate in
                    let name = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !isPlaceholder(name), name.range(of: #"^[\p{L}\p{M} .’'\-]+$"#, options: .regularExpression) != nil else { return false }
                    let literal = words(name)
                    return !literal.isEmpty && pageWords.contains(" " + literal + " ")
                }
            }
            for entry in authors { warn("Author name visible on page 1.", file: file, line: entry.line) }
        }
        return findings
    }

    private static func xmpAuthors(in document: PDFDocument) -> [String] {
        guard let creator = PDFXMPMetadata.dublinCoreTags(in: document)["creator"] else { return [] }
        let value = CGImageMetadataTagCopyValue(creator)
        if let text = value as? String { return [text] }
        return (value as? [CGImageMetadataTag] ?? []).compactMap { CGImageMetadataTagCopyValue($0) as? String }
    }

    private static func isPlaceholder(_ text: String) -> Bool { placeholders.contains(words(text)) }

    private static func words(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return folded.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }
}
