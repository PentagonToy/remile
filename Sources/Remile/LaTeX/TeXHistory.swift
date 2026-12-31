import Foundation

enum TeXHistory {
    struct Revision: Codable, Identifiable {
        var id = UUID()
        var date = Date()
        let file: String
        let source: String
        var marker: String? = nil
    }
    static var intervalMinutes: Int { min(30, max(1, UserDefaults.standard.object(forKey: "latex.historyMinutes") as? Int ?? 3)) }
    static func retained(_ revisions: [Revision]) -> [Revision] {
        var bytes = 0
        return Array(revisions.prefix(50)).filter { item in bytes += item.source.utf8.count; return bytes <= 16_000_000 }
    }
    static func directory(_ root: URL) -> URL {
        let key = SourceDigest.sha256(root.standardizedFileURL.path)
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("local.remile.app/EditorHistory/" + key)
    }
    static func read(_ root: URL) -> [Revision] {
        let folder = directory(root)
        let urls = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isSymbolicLinkKey])) ?? []).filter { $0.pathExtension == "json" }.sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        var total = 0
        return urls.prefix(50).compactMap { url in
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]), values.isSymbolicLink != true, let size = values.fileSize, size <= 8_100_000, total + size <= 16_000_000 else { return nil }
            total += size
            return try? JSONDecoder().decode(Revision.self, from: Data(contentsOf: url))
        }.sorted { $0.date > $1.date }
    }
    static func substantial(_ before: String, _ after: String) -> Bool {
        let a = Array(before.utf16), b = Array(after.utf16)
        var head = 0, tail = 0
        while head < min(a.count, b.count), a[head] == b[head] { head += 1 }
        while tail < min(a.count, b.count) - head, a[a.count - tail - 1] == b[b.count - tail - 1] { tail += 1 }
        return max(a.count, b.count) - head - tail >= 24
    }
    static func clearAll() throws {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("local.remile.app/EditorHistory")
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.trashItem(at: folder, resultingItemURL: nil) }
    }
    @discardableResult static func record(root: URL, file: String, source: String, marker: String? = nil, previous cached: [Revision]? = nil) throws -> Revision? {
        guard source.utf8.count <= 4_000_000 else { throw CocoaError(.fileWriteOutOfSpace) }
        let previous = cached ?? read(root)
        guard marker != nil || previous.first(where: { $0.file == file })?.source != source else { return nil }
        let folder = directory(root); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let revision = Revision(file: file, source: source, marker: marker)
        try JSONEncoder().encode(revision).write(to: folder.appendingPathComponent(revision.id.uuidString + ".json"), options: .atomic)
        // Keep bounded local text history; the project itself is never pruned.
        let retainedNames = Set(retained([revision] + previous).map { $0.id.uuidString + ".json" })
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "json" && !retainedNames.contains(file.lastPathComponent) && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil { try FileManager.default.removeItem(at: file) }
        return revision
    }
}

struct TeXOutlineItem: Identifiable, Equatable, Sendable {
    let line: Int
    let title: String
    let level: Int
    var file = ""
    var id: String { file + ":" + String(line) }
    private static let headingPattern = try! NSRegularExpression(pattern: #"^\s*\\(part|chapter|section|subsection|subsubsection|paragraph)\*?(?:\[[^\]]*\])?\{([^{}]*(?:\{[^{}]*\}[^{}]*)*)\}"#)
    private static let includePattern = try! NSRegularExpression(pattern: #"\\(?:input|include|subfile)\s*\{([^{}\\]+)\}"#)
    private static let commentPattern = try! NSRegularExpression(pattern: #"(?<!\\)%.*$"#)
    private static let levels = ["part": -2, "chapter": -1, "section": 0, "subsection": 1, "subsubsection": 2, "paragraph": 3]
    static func parse(_ source: String, file: String = "") -> [Self] {
        var result: [Self] = []
        _ = scan(source, file: file, includes: false) { event in
            if case .heading(let heading) = event { result.append(heading) }
            return true
        }
        return result
    }
    private static func heading(in text: String, line: Int, file: String) -> Self? {
        guard text.first(where: { !$0.isWhitespace }) == "\\" else { return nil }
        let ns = text as NSString
        guard let match = headingPattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let title = ns.substring(with: match.range(at: 2)).replacingOccurrences(of: #"\\[a-zA-Z]+|[{}]"#, with: "", options: .regularExpression)
        return Self(line: line, title: title, level: levels[ns.substring(with: match.range(at: 1))] ?? 0, file: file)
    }
    struct Row: Identifiable {
        struct ID: Hashable {
            let file: String
            let title: String
            let level: Int
            var occurrence = 0
        }

        let id: ID
        let heading: TeXOutlineItem
        let depth: Int
        let hasChildren: Bool
        var isCurrent = false
    }

    static func current(in headings: [Self], file: String, line: Int) -> Self? {
        headings.last { $0.file == file && $0.line <= line }
    }

    static func rows(_ headings: [Self], collapsed: Set<Row.ID>, current: Self? = nil) -> [Row] {
        var levels: [Int] = []
        var occurrences: [Row.ID: Int] = [:]
        var hiddenBelow: Int?
        var rows: [Row] = []
        for (index, heading) in headings.enumerated() {
            var id = Row.ID(file: heading.file, title: heading.title, level: heading.level)
            let previousCount = occurrences[id, default: 0]
            occurrences[id] = previousCount + 1
            id.occurrence = previousCount

            if let hiddenBelow, heading.level > hiddenBelow {
                if heading == current { rows[rows.count - 1].isCurrent = true }
                continue
            }
            hiddenBelow = nil
            while let level = levels.last, level >= heading.level { levels.removeLast() }
            let hasChildren = index + 1 < headings.count && headings[index + 1].level > heading.level
            rows.append(Row(id: id, heading: heading, depth: levels.count, hasChildren: hasChildren, isCurrent: heading == current))
            levels.append(heading.level)
            if hasChildren, collapsed.contains(id) { hiddenBelow = heading.level }
        }
        return rows
    }

    private enum Event: Sendable {
        case heading(TeXOutlineItem)
        case include(String, Int)
    }

    private static func scan(_ source: String, file: String, includes: Bool, visit: (Event) -> Bool) -> Bool {
        let sourceText = source as NSString
        var offset = 0
        var line = 0
        while offset < sourceText.length {
            if Task.isCancelled { return false }
            var lineEnd = offset, contentEnd = offset
            sourceText.getLineStart(nil, end: &lineEnd, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            let raw = sourceText.substring(with: NSRange(location: offset, length: contentEnd - offset))
            defer { offset = lineEnd; line += 1 }
            guard raw.utf8.contains(UInt8(ascii: "\\")) else { continue }
            if let heading = heading(in: raw, line: line, file: file), !visit(.heading(heading)) { return false }
            guard includes, raw.range(of: #"\in"#, options: .literal) != nil
                || raw.range(of: #"\subfile"#, options: .literal) != nil else { continue }
            let uncommented = raw.contains("%")
                ? commentPattern.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "") : raw
            let text = uncommented as NSString
            for match in includePattern.matches(in: uncommented, range: NSRange(location: 0, length: text.length)) {
                var path = text.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
                guard !path.hasPrefix("/"), !path.contains("..") else { continue }
                if (path as NSString).pathExtension.isEmpty { path += ".tex" }
                if !visit(.include(path, offset + NSMaxRange(match.range))) { return false }
            }
        }
        return true
    }

    /// Cache parsed headings and literal includes, with no second copy of the source buffers.
    struct Index: Sendable {
        private var files: [String: [Event]] = [:]

        mutating func invalidate(_ paths: [String]) {
            for path in paths { files.removeValue(forKey: path) }
        }

        mutating func outline(_ sources: [String: String], main: String, includes: Bool = true,
                              segment: ((String, Int) -> Void)? = nil) -> [TeXOutlineItem] {
            var cache = files, cachedEvents = cache.values.reduce(0) { $0 + $1.count }
            var result: [TeXOutlineItem] = [], visited = Set<String>(), bytes = 0
            func visit(_ file: String, depth: Int) {
                guard !Task.isCancelled, result.count < 2000, depth < 32, visited.count < 2000,
                      !visited.contains(file), let source = sources[file], bytes + source.utf8.count <= 16_000_000 else { return }
                visited.insert(file); bytes += source.utf8.count
                segment?(file, 0)
                func apply(_ event: Event) -> Bool {
                    guard !Task.isCancelled, result.count < 2000 else { return false }
                    switch event {
                    case .heading(let item): result.append(item)
                    case .include(let path, let resume):
                        guard includes else { return true }
                        let relative = ((file as NSString).deletingLastPathComponent as NSString).appendingPathComponent(path)
                        let count = visited.count
                        visit(sources[path] != nil ? path : relative, depth: depth + 1)
                        if visited.count != count { segment?(file, resume) }
                    }
                    return result.count < 2000
                }
                if let events = cache[file] {
                    for event in events {
                        if !apply(event) { break }
                    }
                } else {
                    var collected: [Event]? = []
                    let complete = TeXOutlineItem.scan(source, file: file, includes: true) { event in
                        if collected?.count == 4096 { collected = nil }
                        collected?.append(event)
                        return apply(event)
                    }
                    if complete, let collected, cachedEvents + collected.count <= 16_384 {
                        cache[file] = collected; cachedEvents += collected.count
                    }
                }
            }
            visit(main, depth: 0)
            if !Task.isCancelled { files = cache }
            return result
        }
    }

    static func project(_ sources: [String: String], main: String) -> [Self] {
        var index = Index()
        return index.outline(sources, main: main)
    }
}
