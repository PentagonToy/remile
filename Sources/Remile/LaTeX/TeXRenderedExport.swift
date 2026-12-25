import AppKit
import PDFKit

enum TeXRenderedExport {
    enum Format: String {
        case text, docx, markdown
        var fileExtension: String { self == .text ? "txt" : self == .markdown ? "md" : "docx" }
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func destination(_ output: String?, format: Format, outside root: URL? = nil) throws -> URL? {
        guard let output else {
            if format == .text { return nil }
            throw Failure("Provide --output with a new absolute .\(format.fileExtension) path.")
        }
        let url = URL(fileURLWithPath: output)
        guard output.hasPrefix("/"), url.pathExtension.lowercased() == format.fileExtension,
              !FileManager.default.fileExists(atPath: output) else {
            throw Failure("Choose a new absolute .\(format.fileExtension) output path.")
        }
        if let root, url.deletingLastPathComponent().resolvingSymlinksInPath().path
            .appending("/").hasPrefix(root.resolvingSymlinksInPath().path.appending("/")) {
            throw Failure("Choose an output path outside the LaTeX project.")
        }
        return url
    }

    static func renderProject(root: URL, main: String, file: String?, buffers: [String: String] = [:],
                              configuration: TeXConfiguration) throws -> Data {
        func source(_ path: String) throws -> String {
            if let text = buffers[path] { return text }
            let url = try TeXFileSystem.url(path, root: root)
            guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= 4_000_000 else {
                throw Failure("Use a TeX source file of at most 4 MB.")
            }
            return try String(contentsOf: url, encoding: .utf8)
        }
        let selected = file ?? main
        guard [main, selected].allSatisfy({ OverleafSourceFiles.validPath($0) && ($0 as NSString).pathExtension.lowercased() == "tex" }) else {
            throw Failure("Use project-relative .tex paths for --main and --file.")
        }
        let selectedSource = try source(selected)
        var snapshot = buffers
        snapshot[selected] = selectedSource
        var entry = selected
        if selected != main, selectedSource.range(of: #"(?m)^\h*\\documentclass\b"#, options: .regularExpression) == nil {
            let mainSource = try source(main)
            // Common included chapters need the main preamble to resolve project commands.
            guard let start = mainSource.range(of: #"(?m)^[^%\r\n]*?\\begin\h*\{document\}"#, options: .regularExpression) else {
                throw Failure("Choose a main file with \\begin{document} before exporting an included file.")
            }
            entry = "remile-export-\(UUID().uuidString).tex"
            snapshot[entry] = String(mainSource[..<start.upperBound]) + "\n" + selectedSource + "\n\\end{document}\n"
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("remile-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let result = try TeXCompileJob().run(root: root, main: entry, buffers: snapshot, configuration: configuration, output: folder)
        guard result.success, let pdf = result.pdf else {
            let detail = TeXDiagnostics.parse(result.log).first { $0.severity == .error }?.message
            throw Failure(detail ?? "Could not compile the selected TeX source.")
        }
        return pdf
    }

    static func pages(_ selection: String?, count: Int) throws -> IndexSet {
        guard count > 0 else { throw Failure("This PDF has no pages.") }
        guard let selection else { return IndexSet(integersIn: 1...count) }
        var result = IndexSet()
        for part in selection.split(separator: ",", omittingEmptySubsequences: false) {
            let bounds = part.split(separator: "-", omittingEmptySubsequences: false)
            guard (1...2).contains(bounds.count),
                  let first = Int(bounds[0].trimmingCharacters(in: .whitespaces)),
                  let last = Int(bounds[bounds.count - 1].trimmingCharacters(in: .whitespaces)),
                  first >= 1, last >= first, last <= count else {
                throw Failure("Choose pages from 1 to \(count). Use commas for separate pages and hyphens for ranges.")
            }
            result.insert(integersIn: first...last)
        }
        return result
    }

    static func extract(_ pdf: PDFDocument, pages selection: String?) throws -> [String] {
        guard !pdf.isLocked, pdf.allowsCopying else { throw Failure("Unlock a PDF that permits text copying.") }
        let text = try pages(selection, count: pdf.pageCount).map { number in
            (pdf.page(at: number - 1)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard text.contains(where: { !$0.isEmpty }) else { throw Failure("The selected pages contain no extractable text.") }
        return text
    }

    static func write(_ pages: [String], format: Format, to url: URL, replacing: Bool = false) throws {
        let data: Data
        switch format {
        case .text:
            data = Data((pages.joined(separator: "\n\n") + "\n").utf8)
        case .markdown:
            let markdown = pages.map { page in
                page.replacingOccurrences(of: #"[\\`*_\[\]<>]"#, with: #"\\$0"#, options: .regularExpression)
                    .replacingOccurrences(of: #"(?m)^(\h*)([#+\-])(?=\h)"#, with: #"$1\\$2"#, options: .regularExpression)
                    .replacingOccurrences(of: #"(?m)^(\h*[0-9]+)([.)])(?=\h)"#, with: #"$1\\$2"#, options: .regularExpression)
            }
            data = Data((markdown.joined(separator: "\n\n---\n\n") + "\n").utf8)
        case .docx:
            let text = NSAttributedString(string: pages.joined(separator: "\n\n"),
                                          attributes: [.font: NSFont.systemFont(ofSize: 11)])
            data = try text.data(from: NSRange(location: 0, length: text.length),
                                 documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
        }
        try data.write(to: url, options: replacing ? .atomic : .withoutOverwriting)
    }

    static func response(_ pdf: PDFDocument, pages: String?, format: Format, output: URL?) throws -> [String: Any] {
        let text = try extract(pdf, pages: pages)
        if let output {
            try write(text, format: format, to: output)
            return ["ok": true, "output": output.path]
        }
        return ["ok": true, "text": text.joined(separator: "\n\n")]
    }
}
