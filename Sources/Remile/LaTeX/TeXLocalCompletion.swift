import Foundation

/// A lazy, bounded project index. Parsing runs on this actor rather than on the UI thread.
actor TeXLocalCompletion {
    private struct Entry {
        let source: String
        let length: Int
        let complete: Bool
        let labels: [String]
        let commands: [String]
        let packages: [String]
        let environments: [String]
        let acronyms: TeXAcronymCompletion.Index
    }
    private var entries: [String: Entry] = [:]
    private let root: URL?
    private var packageIndex = TeXPackageCompletion()
    init(root: URL? = nil) { self.root = root }
    private(set) var preparations = 0
    static let sourceBudget = 2_000_000
    static let fileBudget = 256_000
    private static let arguments = try! NSRegularExpression(
        pattern: #"(?<!\\)\\(includegraphics|includesvg|input|include|subfile|\#(TeXSourceTools.crossReferenceCommands.joined(separator: "|"))|usepackage|RequirePackage|documentclass|bibliography|addbibresource|begin|end)\*?\s*(?:\[[^\]]*\]\s*)*\{([^{}\r\n]*)$"#
    )
    private static let comments = try! NSRegularExpression(pattern: #"(?m)((?<!\\)(?:\\\\)*)%[^\r\n]*"#)
    private static let labelPattern = try! NSRegularExpression(pattern: #"\\label\{([^{}\n]+)\}"#)
    // Keep established snippets available when the TeX installation cannot be read.
    private static let colorCommands = [#"\color{}"#, #"\textcolor{}{}"#, #"\colorbox{}{}"#]
    private static let packageFallbacks = [
        "mhchem": [#"\ce{}"#, #"\pu{}"#],
        "siunitx": [#"\num{}"#, #"\unit{}"#, #"\qty{}{}"#, #"\SI{}{}"#, #"\si{}"#],
        "acronym": [#"\ac{}"#, #"\acp{}"#, #"\acs{}"#, #"\acl{}"#, #"\acf{}"#],
        "xcolor": colorCommands,
        "color": colorCommands,
    ]
    private static let packages = ["amsmath", "amssymb", "amsthm", "mathtools", "graphicx", "hyperref", "cleveref", "geometry", "fontenc", "inputenc", "babel", "polyglossia", "fontspec", "unicode-math", "biblatex", "natbib", "booktabs", "array", "tabularx", "longtable", "tikz", "pgfplots", "subcaption", "caption", "float", "enumitem", "microtype", "listings", "minted", "url", "csquotes", "setspace"] + packageFallbacks.keys
    private static let classes = ["article", "report", "book", "letter", "beamer", "memoir", "scrartcl", "scrreprt", "scrbook", "standalone"]

    func context(_ source: String, selection: NSRange, file: String, paths: [String], buffers: [String: String], main: String? = nil, checkpoint: TeXMathEditing.Checkpoints.Ticket? = nil) -> EditorCompletion.Context? {
        let text = source as NSString
        guard selection.length == 0, selection.location <= text.length, !Task.isCancelled else { return nil }
        let start = max(0, selection.location - 300)
        let raw = text.substring(with: NSRange(location: start, length: selection.location - start)) as NSString
        let lineStart = max(start, text.lineRange(for: selection).location)
        let line = text.substring(with: NSRange(location: lineStart, length: selection.location - lineStart))
        // Earlier comments can appear between the command and its argument.
        guard Self.comments.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) == nil else { return nil }
        let suffix = raw.contains("\\") ? Self.comments.stringByReplacingMatches(
            in: raw as String, range: NSRange(location: 0, length: raw.length), withTemplate: "$1"
        ) as NSString : nil
        if let suffix, let match = Self.arguments.firstMatch(in: suffix as String, range: NSRange(location: 0, length: suffix.length)) {
            let command = suffix.substring(with: match.range(at: 1)), argument = suffix.substring(with: match.range(at: 2))
            let list = ["usepackage", "RequirePackage", "bibliography", "cref", "Cref"].contains(command)
            let prefix = list ? String(argument.split(separator: ",", omittingEmptySubsequences: false).last ?? "").trimmingCharacters(in: .whitespaces) : argument
            let used = Set(argument.split(separator: ",").dropLast().map { $0.trimmingCharacters(in: .whitespaces) })
            let names: [String]
            switch command {
            case "usepackage", "RequirePackage": names = Self.packages
            case "documentclass": names = Self.classes
            case "input", "include", "subfile", "includegraphics", "includesvg", "addbibresource":
                return Self.fileContext(command, prefix: prefix, text: text, cursor: selection.location, paths: paths)
            case "bibliography": names = paths.filter { ($0 as NSString).pathExtension.lowercased() == "bib" }.map { ($0 as NSString).deletingPathExtension }
            default:
                refresh(buffers, selected: file, main: main)
                if command == "begin" || command == "end" {
                    let installed = packageDefinitions()
                    guard !Task.isCancelled else { return nil }
                    let projectEnvironments = Set(entries.values.flatMap(\.environments) + installed.flatMap { $0.definitions.environments })
                    let environments = projectEnvironments.sorted() + EditorCompletion.environments.filter { !projectEnvironments.contains($0) }
                    let indent = String(line.prefix { $0 == " " || $0 == "\t" })
                    return EditorCompletion.environmentContext(environments, name: prefix, text: text, cursor: selection.location,
                                                               expand: command == "begin", indent: indent, limit: 12)
                }
                names = Array(Set(entries.values.flatMap(\.labels)))
            }
            let candidates = names.filter { !used.contains($0) && $0.localizedCaseInsensitiveContains(prefix) }.sorted {
                let a = $0.lowercased().hasPrefix(prefix.lowercased()), b = $1.lowercased().hasPrefix(prefix.lowercased())
                return a == b ? $0 < $1 : a
            }
            guard !candidates.isEmpty else { return nil }
            return .init(range: NSRange(location: selection.location - (prefix as NSString).length, length: (prefix as NSString).length), items: candidates.prefix(12).map { .init(label: $0, insertion: $0) })
        }
        guard let range = EditorCompletion.commandRange(line, cursor: selection.location) else {
            guard (file as NSString).pathExtension.lowercased() == "tex",
                  let (word, range) = TeXAcronymCompletion.word(in: text, cursor: selection.location, line: line) else { return nil }
            refresh(buffers, selected: file, main: main)
            return acronymContext(word, range: range, text: text, file: file, main: main)
        }
        // A bare backslash has a fixed, immediate list in EditorCompletion.
        guard range.length > 1, TeXMathEditing.allowsCommand(in: text, caret: range.location, checkpoint: checkpoint) else { return nil }
        let prefix = text.substring(with: range)
        let tail = EditorCompletion.commandTail(text, cursor: selection.location)
        let replacement = NSRange(location: range.location, length: range.length + tail.utf16.count)
        refresh(buffers, selected: file, main: main)
        guard !Task.isCancelled else { return nil }

        var matches: [Substring: (template: String, detail: String)] = [:]
        func add(_ template: String, detail: String) {
            guard EditorCompletion.matchesCommand(template, prefix: prefix, tail: tail) else { return }
            let name = EditorCompletion.commandName(template)
            guard matches[name] == nil else { return }
            matches[name] = (template, detail)
        }
        let sources = [file] + entries.keys.filter { $0 != file }.sorted()
        for path in sources {
            let detail = "Defined in " + path
            for template in entries[path]?.commands ?? [] { add(template, detail: detail) }
        }
        let declared = Set(entries.values.flatMap(\.packages)).sorted()
        for file in declared where file.hasSuffix(".sty") {
            let package = String(file.dropLast(4))
            for template in Self.packageFallbacks[package] ?? [] { add(template, detail: package + " package") }
        }
        let limit = 12
        let usage = TeXCommandRanking.nearbyUsage(in: text, excluding: range)
        let generic = EditorCompletion.context(source, selection: selection, tex: true, checkpoint: checkpoint,
                                               commandLimit: limit, commandUsage: usage)
        let builtinNames = Set((generic?.items ?? []).map { EditorCompletion.commandName($0.label) })
        let installed = packageDefinitions()
        guard !Task.isCancelled else { return nil }
        for entry in installed {
            let detail = entry.file.hasSuffix(".sty") ? String(entry.file.dropLast(4)) + " package" : entry.file
            for template in entry.definitions.commands where !builtinNames.contains(EditorCompletion.commandName(template)) {
                add(template, detail: detail)
            }
        }
        guard !matches.isEmpty else { return nil }
        // A literal project or package prefix takes precedence over built-in abbreviations.
        let remaining = (generic?.items ?? []).filter {
            let name = EditorCompletion.commandName($0.label)
            return matches[name] == nil && (!name.hasPrefix("\\") || name.hasPrefix(prefix))
        }
        let projectItems = matches.values.filter { $0.template != prefix + tail }.map {
            EditorCompletion.commandItem($0.template, text: text, cursor: NSMaxRange(replacement), detail: $0.detail)
        }
        let candidates = projectItems + remaining
        let inMath = generic?.inMath ?? EditorCompletion.mathPreference(for: candidates, in: text, caret: range.location, checkpoint: checkpoint)
        let items = EditorCompletion.orderedCommands(candidates, matching: prefix, inMath: inMath, usage: usage)
        return items.isEmpty ? nil : .init(range: replacement, items: Array(items.prefix(limit)))
    }

    private func packageDefinitions() -> [(file: String, definitions: TeXCompletionDefinitions)] {
        let local = Set(entries.keys.map { ($0 as NSString).lastPathComponent })
        return packageIndex.definitions(for: entries.values.flatMap(\.packages).filter { !local.contains($0) }, root: root)
    }
    private func acronymContext(_ word: String, range: NSRange, text: NSString, file: String, main: String?) -> EditorCompletion.Context? {
        var pending = [main ?? file], visited = Set<String>(), seen = Set<String>()
        var items: [EditorCompletion.Item] = []
        let capitalised = TeXAcronymCompletion.startsSentence(text, at: range.location)
        while let path = pending.popLast() {
            guard !Task.isCancelled else { return nil }
            guard visited.insert(path).inserted, let index = entries[path]?.acronyms else { continue }
            for definition in index.definitions {
                for command in definition.commands(for: word, capitalised: capitalised) where seen.insert(command).inserted {
                    items.append(.init(label: command, insertion: command, detail: definition.long))
                }
            }
            if items.count >= 12 { break }
            let directory = (path as NSString).deletingLastPathComponent
            for reference in index.imports.reversed() where !reference.hasPrefix("/") {
                let relative = directory.isEmpty ? reference : directory + "/" + reference
                let candidates = [reference, relative].flatMap { item in
                    [item, item + ".tex"].map { ($0 as NSString).standardizingPath }
                }
                if let imported = candidates.first(where: { entries[$0] != nil }) { pending.append(imported) }
            }
        }
        guard !items.isEmpty, TeXMathEditing.allowsAcronym(in: text, caret: range.location) else { return nil }
        return .init(range: range, items: Array(items.prefix(12)), dismissOnTyping: true)
    }

    private static func fileContext(_ command: String, prefix: String, text: NSString, cursor: Int, paths: [String]) -> EditorCompletion.Context? {
        let extensions: Set<String>
        switch command {
        case "input": extensions = ["", "tex", "txt"]
        case "include", "subfile": extensions = ["", "tex"]
        case "includegraphics": extensions = ["pdf", "png", "jpg", "jpeg", "eps", "svg", "gif", "tif", "tiff"]
        case "includesvg": extensions = ["svg"]
        default: extensions = ["bib"]
        }
        let length = (prefix as NSString).length
        var end = cursor
        while end < min(text.length, cursor + 300) {
            let character = text.character(at: end)
            if character == 125 { end += 1; break }
            if [10, 13, 123, 37, 92].contains(character) { end = cursor; break }
            end += 1
        }
        if end > cursor, text.character(at: end - 1) != 125 { end = cursor }
        let omitTeXExtension = ["input", "include", "subfile"].contains(command)
        var items: [EditorCompletion.Item] = [], fallback: [EditorCompletion.Item] = [], seen = Set<String>()
        for path in paths where extensions.contains((path as NSString).pathExtension.lowercased()) {
            guard !Task.isCancelled else { return nil }
            let match = path.range(of: prefix, options: .caseInsensitive)
            guard prefix.isEmpty || match != nil else { continue }
            let short = omitTeXExtension ? TeXFileSystem.reference(path) : path
            let insertion = (prefix.lowercased().contains(".tex") ? path : short) + "}"
            guard seen.insert(insertion).inserted else { continue }
            let item = EditorCompletion.Item(label: path, insertion: insertion)
            if prefix.isEmpty || match?.lowerBound == path.startIndex { items.append(item) }
            else if fallback.count < 12 { fallback.append(item) }
            if items.count == 12 { break }
        }
        items.append(contentsOf: fallback.prefix(12 - items.count))
        return items.isEmpty ? nil : .init(range: NSRange(location: cursor - length, length: end - cursor + length), items: items)
    }
    private func refresh(_ buffers: [String: String], selected: String, main: String?) {
        var budget = Self.sourceBudget, retained = Set<String>()
        let priority = [selected] + (main.map { $0 == selected ? [] : [$0] } ?? [])
        func isSource(_ path: String) -> Bool {
            ["tex", "sty", "cls"].contains((path as NSString).pathExtension.lowercased())
        }
        let paths = priority.filter(isSource) + buffers.keys.filter { !priority.contains($0) && isSource($0) }.sorted()
        for path in paths.prefix(128) {
            guard !Task.isCancelled else { return }
            guard budget > 0 else { break }
            guard let source = buffers[path] else { continue }
            retained.insert(path)
            let limit = min(Self.fileBudget, budget)
            if let entry = entries[path], entry.complete, entry.length <= limit, entry.source == source,
               source.utf16.count == entry.length {
                budget -= entry.length
                continue
            }
            let text = source as NSString
            let sourceLength = text.length
            let length = min(sourceLength, limit)
            let complete = length == sourceLength
            let bounded = complete ? source : text.substring(with: NSRange(location: 0, length: length))
            budget -= length
            if let entry = entries[path], entry.complete == complete, entry.length == length, entry.source == bounded { continue }
            let uncommented = TeXCompletionDefinitions.uncommented(bounded)
            let clean = uncommented as NSString
            var labels: [String] = []
            Self.labelPattern.enumerateMatches(in: uncommented, range: NSRange(location: 0, length: clean.length)) { match, _, stop in
                guard !Task.isCancelled, labels.count < 1000 else { stop.pointee = true; return }
                if let match { labels.append(clean.substring(with: match.range(at: 1))) }
            }
            let definitions = TeXCompletionDefinitions(uncommented)
            guard !Task.isCancelled else { return }
            entries[path] = .init(source: bounded, length: length, complete: complete,
                                  labels: labels, commands: definitions.commands, packages: definitions.dependencies,
                                  environments: definitions.environments, acronyms: TeXAcronymCompletion.index(uncommented))
            preparations += 1
        }
        if entries.keys.contains(where: { !retained.contains($0) }) {
            entries = entries.filter { retained.contains($0.key) }
        }
    }
}
