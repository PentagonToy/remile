import Foundation

/// An on-demand text snapshot. Asset paths are listed without loading their bytes.
enum EditorSourceRead {
    struct Excerpt: Codable {
        var startLine: Int? = nil
        var lines: Int? = nil
        var find: String? = nil
        var before: Int? = nil

        func fields(in source: String) throws -> [String: Any] {
            let text = source as NSString
            let match: NSRange?
            if let find {
                let found = text.range(of: find, options: .literal)
                guard !find.isEmpty, found.location != NSNotFound else {
                    throw Failure("No exact match. Change --find or read a range with --start-line.")
                }
                match = found
            } else {
                match = nil
            }
            let limit = min(500, max(1, lines ?? 80))
            let maxUnits = 8_000
            let contextStart = match.map { match in
                let line = text.lineRange(for: NSRange(location: match.location, length: 0))
                var location = line.location
                for _ in 0..<min(max(0, before ?? 0), limit - 1) {
                    guard location > 0 else { break }
                    let previous = text.lineRange(for: NSRange(location: location - 1, length: 0))
                    guard NSMaxRange(line) - previous.location <= maxUnits else { break }
                    location = previous.location
                }
                return location
            }
            var firstLine = match == nil ? max(1, startLine ?? 1) : nil
            var matchedLine: Int?
            var start: Int?
            var end = 0
            var returned = 0
            var total = 0
            var truncated = false

            func include(_ range: NSRange, enclosing: NSRange) {
                total += 1
                if let match {
                    if firstLine == nil, range.location == contextStart { firstLine = total }
                    if matchedLine == nil, NSLocationInRange(match.location, enclosing) { matchedLine = total }
                }
                guard let firstLine, total >= firstLine, returned < limit,
                      total - firstLine == returned, !truncated else { return }
                let lower = start ?? range.location
                let upper = NSMaxRange(range)
                if upper - lower > maxUnits {
                    guard start == nil else { return }
                    let focus = match?.location ?? lower
                    let proposedStart = max(lower, min(focus - maxUnits / 2, upper - maxUnits))
                    let clipStart = text.rangeOfComposedCharacterSequence(at: proposedStart).location
                    let clipEnd = min(clipStart + maxUnits, upper)
                    start = clipStart
                    end = clipEnd == upper ? upper : text.rangeOfComposedCharacterSequence(at: clipEnd).location
                    truncated = true
                } else {
                    start = lower
                    end = upper
                }
                returned += 1
            }

            text.enumerateSubstrings(in: NSRange(location: 0, length: text.length),
                                     options: [.byLines, .substringNotRequired]) { _, range, enclosing, _ in
                include(range, enclosing: enclosing)
            }
            if source.isEmpty || source.last?.isNewline == true {
                let endOfFile = NSRange(location: text.length, length: 0)
                include(endOfFile, enclosing: endOfFile)
            }
            guard let firstLine, firstLine <= total, let start else {
                throw Failure("Choose a line between 1 and \(total).")
            }
            let range = NSRange(location: start, length: end - start)
            let nextLine = firstLine + returned
            var result: [String: Any] = [
                "source": text.substring(with: range), "startLine": firstLine, "totalLines": total,
                "nextStartLine": nextLine <= total ? nextLine as Any : NSNull(),
                "startUTF16": range.location, "lengthUTF16": range.length, "truncatedLine": truncated,
            ]
            if let match, let matchedLine {
                result["match"] = ["line": matchedLine, "startUTF16": match.location, "lengthUTF16": match.length]
            }
            return result
        }
    }

    private static let extensions: Set<String> = ["tex", "bib", "sty", "cls", "bst", "md", "markdown", "txt"]
    private static let fileLimit = 4_000_000
    private static let totalLimit = 32_000_000
    private static let sourceLimit = 2_000

    static func local(
        id: String, url: URL, kind: LocalDocumentIDs.Kind, file: String?,
        markdown: String? = nil, buffers: [String: String] = [:], main: String? = nil, dirty: Bool = false,
        excerpt: Excerpt? = nil
    ) throws -> [String: Any] {
        var response: [String: Any]
        switch kind {
        case .markdown:
            let path = url.lastPathComponent
            guard file == nil || file == path else { throw Failure("Use the Markdown document's filename with --file.") }
            let source = try markdown ?? readText(url)
            response = [
                "files": [path], "folders": [String](),
                "sources": [path: try entry(source, buffered: markdown != nil, path: path, excerpt: excerpt)],
            ]
        case .latex:
            response = try project(root: url, file: file, buffers: buffers, main: main, excerpt: excerpt)
        }
        response["ok"] = true
        response["id"] = id
        response["kind"] = kind.rawValue
        response["dirty"] = dirty
        return response
    }

    static func project(
        root: URL, file: String?, buffers: [String: String] = [:], main: String? = nil, excerpt: Excerpt? = nil
    ) throws -> [String: Any] {
        guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw Failure("The local project folder is unavailable.")
        }
        if let excerpt {
            guard let file else { throw Failure("Choose one project source with --file for an excerpt.") }
            let buffer = buffers[file]
            let source = try buffer ?? readProjectFile(file, root: root)
            let entry = try entry(source, buffered: buffer != nil, path: file, excerpt: excerpt)
            return ["root": root.path, "sources": [file: entry], "main": main as Any? ?? NSNull()]
        }
        let tree = try TeXFileSystem.snapshot(root)
        let paths = buffers.isEmpty ? tree.paths : Set(tree.paths).union(buffers.keys).sorted()
        let sources = paths.filter(isTextSource)
        let selected: [String]
        if let file {
            guard sources.contains(file) else { throw Failure("Choose a text source from the project file list.") }
            selected = [file]
        } else {
            guard sources.count <= sourceLimit else { throw Failure("Read up to 2,000 text sources at once. Use --file for one source.") }
            selected = sources
        }
        var total = 0
        var result: [String: [String: Any]] = [:]
        var mainSources: [String: String] = [:]
        for path in selected {
            let buffer = buffers[path]
            let text = try buffer ?? readProjectFile(path, root: root)
            total += text.utf8.count
            guard total <= totalLimit else { throw Failure("Read up to 32 MB of text at once. Use --file for one source.") }
            result[path] = try entry(text, buffered: buffer != nil, path: path)
            if (path as NSString).pathExtension.lowercased() == "tex" { mainSources[path] = text }
        }
        let saved = (UserDefaults.standard.dictionary(forKey: "latex.mainDocuments") as? [String: String])?[root.path]
        let inferred: String?
        if file == nil {
            inferred = TeXMainDocument.choose(sources: mainSources, saved: saved)
        } else if let saved, sources.contains(saved) {
            inferred = saved
        } else {
            inferred = sources.contains("main.tex") ? "main.tex" : nil
        }
        let folders = Set(tree.folders).union(buffers.keys.flatMap { path in
            let parts = path.split(separator: "/")
            guard parts.count > 1 else { return [String]() }
            return (1..<parts.count).map { parts.prefix($0).joined(separator: "/") }
        })
        return ["root": root.path, "files": paths, "folders": folders.sorted(), "sources": result,
                "main": (main ?? inferred) as Any? ?? NSNull()]
    }

    static func isTextSource(_ path: String) -> Bool {
        extensions.contains((path as NSString).pathExtension.lowercased())
    }

    static func readProjectFile(_ path: String, root: URL) throws -> String {
        guard isTextSource(path) else { throw Failure("Choose a text source file.") }
        return try readText(TeXFileSystem.url(path, root: root))
    }

    private static func readText(_ url: URL) throws -> String {
        try readTextFile(url).source
    }

    private static func readTextFile(_ url: URL) throws -> (source: String, hasUTF8Marker: Bool) {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? Int.max) <= fileLimit else {
            throw Failure("Read UTF-8 source files up to 4 MB: \(url.lastPathComponent)")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while data.count <= fileLimit,
              let chunk = try handle.read(upToCount: fileLimit + 1 - data.count), !chunk.isEmpty {
            data.append(chunk)
        }
        guard data.count <= fileLimit, let source = String(data: data, encoding: .utf8) else {
            throw Failure("Read UTF-8 source files up to 4 MB: \(url.lastPathComponent)")
        }
        return (source, data.starts(with: utf8Marker))
    }

    static let utf8Marker = Data([0xEF, 0xBB, 0xBF])

    static func entry(_ source: String, buffered: Bool, path: String, excerpt: Excerpt? = nil) throws -> [String: Any] {
        guard source.utf8.count <= fileLimit else { throw Failure("Read UTF-8 source files up to 4 MB: \(path)") }
        var result = try excerpt?.fields(in: source) ?? ["source": source]
        result["sha256"] = SourceDigest.sha256(source)
        result["origin"] = buffered ? "editor-buffer" : "disk"
        return result
    }

    struct DiskFile {
        let url: URL
        let root: URL?
        let path: String

        var isWriter: Bool { root == nil && url.pathExtension.lowercased() == "docx" }

        func read() throws -> String {
            try snapshot().source
        }

        func snapshot() throws -> (source: String, hasUTF8Marker: Bool) {
            if let root {
                guard try TeXFileSystem.url(path, root: root) == url else {
                    throw Failure("The source path changed. Read the file again before editing.")
                }
            }
            return try readTextFile(url)
        }
    }

    static func diskFile(_ url: URL, file: String?) throws -> DiskFile {
        let input = url.standardizedFileURL.resolvingSymlinksInPath()
        if try input.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            guard let file else { throw Failure("Choose one project source with --file. Use inspect to list the project files.") }
            guard isTextSource(file) else { throw Failure("Choose a text source file.") }
            return try DiskFile(url: TeXFileSystem.url(file, root: input), root: input, path: file)
        }
        guard (isTextSource(input.path) || input.pathExtension.lowercased() == "docx"), file == nil else {
            throw Failure("Provide a UTF-8 source or DOCX file, or use a project directory with --file.")
        }
        return DiskFile(url: input, root: nil, path: input.path)
    }

    @MainActor static func onDisk(_ url: URL, file: String?, excerpt: Excerpt?) async throws -> [String: Any] {
        let input = try diskFile(url, file: file)
        if input.isWriter { return try await WriterDiskCommands.read(input.url, excerpt: excerpt) }
        var result = try entry(input.read(), buffered: false, path: input.path, excerpt: excerpt)
        result["ok"] = true
        result["root"] = input.root?.path
        result["file"] = input.path
        return result
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
