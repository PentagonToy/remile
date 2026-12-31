import Foundation

enum TeXUsageReview {
    enum Kind: String, CaseIterable {
        case references = "References"
        case acronyms = "Acronyms"
    }

    struct Item: Identifiable {
        let kind: Kind
        let key: String
        let file: String
        let line: Int
        let range: NSRange
        let detail: String
        var needsReview: Bool = false
        var id: String { "\(kind.rawValue):\(file):\(range.location)" }
    }

    struct Report {
        let items: [Item]
        let referenceNote: String?
        let acronymNote: String?
        var spacing: [String: [NSRange]] = [:]
    }

    struct Cleanup {
        let files: [String: String]
        let removals: [Item]
        var removed: Int { removals.count }
        let uncertain: Int
        let note: String?
        var spacingFiles: [String] = []
    }

    static func cleanup(_ kind: Kind, in build: TeXBuild) throws -> Cleanup {
        let report = try inspect(build, kind: kind)
        let candidates = report.items
        let certain = candidates.filter { !$0.needsReview }
        let removals = Dictionary(grouping: certain, by: \.file)
        var files: [String: String] = [:]
        for path in Set(removals.keys).union(report.spacing.keys) {
            guard let source = build.buffers[path] else { throw failure("The source changed.") }
            files[path] = try removing(removals[path] ?? [], from: source, spacing: report.spacing[path] ?? [])
        }
        return Cleanup(files: files, removals: certain, uncertain: candidates.count - certain.count,
                       note: kind == .references ? report.referenceNote : report.acronymNote,
                       spacingFiles: report.spacing.keys.sorted())
    }

    private static let sourceLimit = 32_000_000
    private static let fieldLinks = ["crossref", "xref", "xdata", "entryset", "related"]
    private static let lineReference = try! NSRegularExpression(
        pattern: #"\{\s*([^{}\\%,\s]+(?:\s*,\s*[^{}\\%,\s]+)*)\s*\}"#
    )
    private static let uncertainAcronymCommands: Set<String> = [
        "csname", "catcode", "scantokens", "glsaddall", "glsaddallunused", "acuseall", "acusedall",
        "acronymused", "glsaddkey", "glsaddstoragekey", "GlsXtrLoadResources", "loadglsentries"
    ]

    static func inspect(_ build: TeXBuild, kind: Kind? = nil) throws -> Report {
        guard build.buffers.values.reduce(0, { $0 + $1.utf8.count }) <= sourceLimit else {
            throw failure("This project is too large to review at once.")
        }
        let output = build.pdf.deletingPathExtension()
        let recorder = try read(output.appendingPathExtension("fls"))
        let active = recordedSources(recorder, build: build)
        guard active.contains(build.main) else { throw failure("The build did not record the main source.") }

        var commands: [String: [TeXSourceTools.Command]] = [:]
        for (file, source) in build.buffers where !file.lowercased().hasSuffix(".bib") {
            try Task.checkCancellation()
            commands[file] = try TeXSourceTools.commands(source)
        }
        guard !active.contains(where: { commands[$0]?.contains { $0.name == "includeonly" } == true }) else {
            throw failure("Run a full build without \\includeonly before reviewing unused items.")
        }

        let multipleMains = commands.filter { file, source in
            ["tex", "ltx"].contains((file as NSString).pathExtension.lowercased()) &&
                source.contains { $0.name == "documentclass" }
        }.count > 1
        let aux = try auxiliaryCommands(at: output.appendingPathExtension("aux"))
        var references: [Item] = []
        var spacing: [String: [NSRange]] = [:]
        var referenceNote: String?
        if kind != .acronyms {
            do {
                if let bibliography = try bibliography(build, output: output, aux: aux) {
                    references = try reviewReferences(bibliography, multipleMains: multipleMains)
                    if kind == .references {
                        spacing = extraBlankLines(bibliography, in: build, removing: Set(references.filter { !$0.needsReview }.map(\.key)))
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                referenceNote = error.localizedDescription
            }
        }
        let acronyms = kind == .references ? [] : try reviewAcronyms(
            build, output: output, recorder: recorder, active: active, commands: commands,
            aux: aux, multipleMains: multipleMains
        )
        let acronymNote = acronyms.isEmpty ? "No unused acronym candidates in supported definitions." : nil
        let items = (references + acronyms).sorted {
            if $0.file != $1.file { return $0.file.localizedStandardCompare($1.file) == .orderedAscending }
            return $0.range.location < $1.range.location
        }
        return Report(items: items, referenceNote: referenceNote, acronymNote: acronymNote, spacing: spacing)
    }

    // Only whitespace between two parsed entries qualifies. Keep indentation and the original line endings.
    private static func extraBlankLines(_ bibliography: Bibliography, in build: TeXBuild, removing: Set<String>) -> [String: [NSRange]] {
        var result: [String: [NSRange]] = [:]
        for (path, rows) in Dictionary(grouping: bibliography.records.values, by: \.file) {
            guard let text = build.buffers[path] as NSString? else { continue }
            let entries = rows.map(\.entry).sorted { $0.range.location < $1.range.location }
            for (left, right) in zip(entries, entries.dropFirst()) {
                guard !removing.contains(left.record.key), !removing.contains(right.record.key) else { continue }
                let start = NSMaxRange(left.range), count = right.range.location - start
                guard count >= 3 else { continue }
                let gap = text.substring(with: NSRange(location: start, length: count))
                guard gap.allSatisfy(\.isWhitespace), let first = gap.firstIndex(where: \.isNewline),
                      let last = gap.lastIndex(where: \.isNewline), first < last else { continue }
                let middle = gap.index(after: first)..<last
                guard gap[middle].contains(where: \.isNewline) else { continue }
                let range = NSRange(middle, in: gap)
                result[path, default: []].append(NSRange(location: start + range.location, length: range.length))
            }
        }
        return result
    }

    static func removing(_ items: [Item], from source: String, spacing: [NSRange] = []) throws -> String {
        let text = NSMutableString(string: source)
        var end = text.length
        var gaps = spacing[...]
        for item in items.sorted(by: { $0.range.location > $1.range.location }) {
            while let gap = gaps.last, gap.location >= NSMaxRange(item.range) {
                text.deleteCharacters(in: gap)
                gaps.removeLast()
            }
            guard !item.needsReview, item.range.location >= 0, item.range.length > 0, NSMaxRange(item.range) <= end else {
                throw failure("An item changed. Review the current source again.")
            }
            if item.kind == .references { removeReference(in: text, at: item.range) }
            else { text.deleteCharacters(in: item.range) }
            end = item.range.location
        }
        for gap in gaps.reversed() { text.deleteCharacters(in: gap) }
        return text as String
    }

    private static func removeReference(in text: NSMutableString, at range: NSRange) {
        func spacing(_ code: unichar) -> Bool { code == 32 || code == 9 || code == 10 || code == 13 }
        var start = range.location, end = NSMaxRange(range)
        while start > 0, spacing(text.character(at: start - 1)) { start -= 1 }
        while end < text.length, spacing(text.character(at: end)) { end += 1 }
        let before = text.substring(with: NSRange(location: start, length: range.location - start))
        let after = text.substring(with: NSRange(location: NSMaxRange(range), length: end - NSMaxRange(range)))
        let separator = before + after
        let line = separator.first(where: \.isNewline).map(String.init)
        let indentation = after.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? ""
        let replacement: String
        if end == text.length { replacement = start == 0 ? "" : (line ?? "") }
        else if start == 0 { replacement = String(indentation) }
        else if let line { replacement = line + line + indentation }
        else { replacement = separator.isEmpty ? "" : " " }
        text.replaceCharacters(in: NSRange(location: start, length: end - start), with: replacement)
    }

    private struct Bibliography {
        let requested: Set<String>
        let rendered: Set<String>
        let records: [String: (file: String, entry: ReferenceBibTeX.Entry, line: Int)]
        let aliases: [String: String]
    }

    struct CitationSource {
        let entry: TeXSync.SourceLocation
        let citation: TeXSync.SourceLocation
    }

    static func citedRecords(_ build: TeXBuild) throws -> (records: [ReferenceRecord], sources: [String: CitationSource]) {
        let output = build.pdf.deletingPathExtension()
        let aux = try auxiliaryCommands(at: output.appendingPathExtension("aux"))
        guard let bibliography = try bibliography(build, output: output, aux: aux) else {
            throw failure("Remove the wildcard citation to check individual references.")
        }
        let active = recordedSources(try read(output.appendingPathExtension("fls")), build: build)
        var sources: [String: CitationSource] = [:]
        let names = Set(TeXSourceTools.citationCommands).subtracting(["nocite"])
        // Prefer the main file, then the first use in a stable file order.
        let paths = active.sorted { lhs, rhs in
            if lhs == build.main || rhs == build.main { return lhs != rhs && lhs == build.main }
            return lhs < rhs
        }
        for path in paths where !path.lowercased().hasSuffix(".bib") {
            guard let source = build.buffers[path] else { continue }
            var lines = LineCursor(text: source as NSString)
            for token in try tokens(in: source, names: names, citation: true) {
                for key in keys(token.arg) where bibliography.requested.contains(key) {
                    let canonical = bibliography.aliases[key] ?? key
                    guard sources[canonical] == nil, let item = bibliography.records[canonical] else { continue }
                    sources[canonical] = CitationSource(
                        entry: .init(file: item.file, line: item.line - 1),
                        citation: .init(file: path, line: lines.number(at: token.offset) - 1)
                    )
                }
            }
        }
        return (sources.keys.sorted().compactMap { bibliography.records[$0]?.entry.record }, sources)
    }

    private static func bibliography(_ build: TeXBuild, output: URL, aux: [Token]) throws -> Bibliography? {
        let control = output.appendingPathExtension("bcf")
        let biblatex = FileManager.default.fileExists(atPath: control.path)
        var requested = Set(aux.filter { $0.name == "citation" }.flatMap { keys($0.arg) })
        let sources: [String]
        if biblatex {
            let xml = try XMLDocument(xmlString: read(control), options: [.nodeLoadExternalEntitiesNever])
            sources = try xml.nodes(forXPath: "//*[local-name()='datasource']").compactMap(\.stringValue)
            requested.formUnion(try xml.nodes(forXPath: "//*[local-name()='citekey']").flatMap { keys($0.stringValue ?? "") })
        } else {
            sources = aux.filter { $0.name == "bibdata" }.flatMap { keys($0.arg) }
        }
        guard !sources.isEmpty else { throw failure("This build did not identify a project bibliography.") }
        if requested.contains(where: { $0.contains("*") }) { return nil }
        let finalLog = try read(output.appendingPathExtension("log"))
        guard finalLog.range(of: #"(?i)undefined citations|Citation[^\r\n]*undefined|Please \(re\)run Biber|Please \(re\)run BibTeX"#,
                             options: .regularExpression) == nil else {
            throw failure("Resolve the build’s citation warnings before reviewing references.")
        }
        let bibliography = try read(output.appendingPathExtension("bbl"))
        let rendered = Set(try tokens(in: bibliography, names: biblatex ? ["entry"] : ["bibitem"]).map(\.arg))
        guard !rendered.isEmpty else { throw failure("The build did not produce a readable bibliography. No references were marked for removal.") }

        var records: [String: (file: String, entry: ReferenceBibTeX.Entry, line: Int)] = [:]
        var aliases: [String: String] = [:]
        var loaded: Set<String> = []
        for name in Set(sources) {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let file = (name as NSString).pathExtension.isEmpty ? name + ".bib" : name
            guard let path = localPath(file, root: build.source), let text = build.buffers[path] else {
                throw failure("A bibliography is outside the editable project. No references were marked for removal.")
            }
            guard loaded.insert(path).inserted else { continue }
            var lines = LineCursor(text: text as NSString)
            for entry in try ReferenceBibTeX.entries(text) {
                try Task.checkCancellation()
                let key = entry.record.key
                let line = lines.number(at: entry.range.location)
                guard records.updateValue((path, entry, line), forKey: key) == nil else {
                    throw failure("The active bibliographies contain duplicate citation keys.")
                }
                for alias in keys(entry.record.fields["ids"] ?? "") {
                    guard aliases[alias] == nil || aliases[alias] == key else {
                        throw failure("The active bibliographies contain ambiguous citation aliases.")
                    }
                    aliases[alias] = key
                }
            }
        }
        guard aliases.allSatisfy({ records[$0.key] == nil || $0.key == $0.value }) else {
            throw failure("A citation alias collides with a bibliography key.")
        }
        return Bibliography(requested: requested, rendered: rendered, records: records, aliases: aliases)
    }

    private static func reviewReferences(_ bibliography: Bibliography, multipleMains: Bool) throws -> [Item] {
        let records = bibliography.records, aliases = bibliography.aliases
        let requested = bibliography.requested, rendered = bibliography.rendered
        // Keep dependencies of entries left in the copy, even when those entries are unused by this document.
        let linked = records.values.flatMap { item in fieldLinks.flatMap { keys(item.entry.record.fields[$0] ?? "") } }
        var keep: Set<String> = []
        var queue = Array(requested.union(rendered)) + linked
        while let key = queue.popLast() {
            let canonical = aliases[key] ?? key
            guard keep.insert(canonical).inserted, let record = records[canonical]?.entry.record else { continue }
            for field in fieldLinks { queue.append(contentsOf: keys(record.fields[field] ?? "")) }
        }
        guard requested.union(rendered).allSatisfy({ records[aliases[$0] ?? $0] != nil }) else {
            throw failure("Some recorded citations could not be matched to the project bibliographies.")
        }
        return records.compactMap { key, item in
            guard !keep.contains(key) else { return nil }
            return Item(kind: .references, key: key, file: item.file, line: item.line,
                        range: item.entry.range, detail: item.entry.record.title, needsReview: multipleMains)
        }
    }

    private static func reviewAcronyms(_ build: TeXBuild, output: URL, recorder: String, active: Set<String>,
                                      commands: [String: [TeXSourceTools.Command]], aux: [Token],
                                      multipleMains: Bool) throws -> [Item] {
        let packages = Set(recorder.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("INPUT ") }
            .map { (String($0.dropFirst(6)) as NSString).lastPathComponent })
        let acronymPackage = packages.contains("acronym.sty") && aux.contains { ["newacro", "acronymused"].contains($0.name) }
        let glossariesPackage = packages.contains("glossaries.sty")
        let acroPackage = packages.contains("acro.sty")

        var used = Set(aux.filter { $0.name == "acronymused" }.map(\.arg))
        var declaredAcroCounts: [String: Int] = [:]
        var hasGlossaryEvidence = false
        for token in aux {
            if token.name == "@gls@reference", let key = token.next {
                used.insert(key); hasGlossaryEvidence = true
            }
            if token.name == "ACRO", token.arg == "usage", let count = token.next {
                let parts = count.components(separatedBy: "==")
                if parts.count == 2, let value = Int(parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "{} "))) {
                    declaredAcroCounts[parts[0]] = value
                    if value > 0 { used.insert(parts[0]) }
                }
            }
        }
        for ext in ["glo", "acn"] {
            let path = output.appendingPathExtension(ext)
            guard FileManager.default.fileExists(atPath: path.path) else { continue }
            let glossary = try read(path)
            let entries = try tokens(in: glossary, names: ["glossentry"])
            hasGlossaryEvidence = hasGlossaryEvidence || !entries.isEmpty
            used.formUnion(entries.map(\.arg))
        }

        let globalUncertainty = commands.values.contains { file in
            file.contains { uncertainAcronymCommands.contains($0.name) }
        }
        var candidates: [Item] = []
        var mentions: Set<String> = []
        for (file, source) in build.buffers where !file.lowercased().hasSuffix(".bib") {
            try Task.checkCancellation()
            let text = source as NSString
            var definitions: [NSRange] = []
            var lines = LineCursor(text: text)
            for command in commands[file] ?? [] {
                let name = command.name
                let evidence = (["acro", "newacro"].contains(name) && acronymPackage) ||
                    (name == "newacronym" && glossariesPackage && hasGlossaryEvidence)
                guard ["acro", "newacro", "newacronym", "DeclareAcronym"].contains(name),
                      let parsed = try? definition(command, in: text) else { continue }
                definitions.append(parsed.range)
                guard active.contains(file), !used.contains(parsed.key) else { continue }
                let proven = evidence || (name == "DeclareAcronym" && acroPackage && declaredAcroCounts[parsed.key] == 0)
                let lineRange = text.lineRange(for: parsed.range)
                let before = text.substring(with: NSRange(location: lineRange.location, length: parsed.range.location - lineRange.location))
                let after = text.substring(with: NSRange(location: NSMaxRange(parsed.range), length: NSMaxRange(lineRange) - NSMaxRange(parsed.range)))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let standalone = before.trimmingCharacters(in: .whitespaces).isEmpty && after.isEmpty
                candidates.append(Item(kind: .acronyms, key: parsed.key, file: file, line: lines.number(at: parsed.range.location),
                                       range: standalone ? lineRange : parsed.range, detail: parsed.detail,
                                       needsReview: !proven || globalUncertainty || !standalone))
            }
            let outside = NSMutableString(string: source)
            for range in definitions.reversed() where NSMaxRange(range) <= outside.length {
                outside.replaceCharacters(in: range, with: String(repeating: " ", count: range.length))
            }
            lineReference.enumerateMatches(in: outside as String, range: NSRange(location: 0, length: outside.length)) { match, _, _ in
                if let match { mentions.formUnion(keys(outside.substring(with: match.range(at: 1)))) }
            }
        }
        let duplicates = Dictionary(grouping: candidates, by: \.key).mapValues(\.count)
        return candidates.map {
            var item = $0
            item.needsReview = item.needsReview || multipleMains || mentions.contains(item.key) || duplicates[item.key, default: 0] > 1
            return item
        }
    }

    private static func definition(_ command: TeXSourceTools.Command, in text: NSString) throws -> (key: String, range: NSRange, detail: String) {
        var offset = NSMaxRange(command.range)
        func argument(optional: Bool = false) throws -> String? {
            let index = TeXSourceTools.skipSpace(text, offset)
            if optional, index == text.length || text.character(at: index) != 91 { return nil }
            let value = try TeXSourceTools.argument(text, from: index, opening: optional ? 91 : 123, closing: optional ? 93 : 125)
            offset = value.end
            return value.text
        }
        if command.name == "newacronym" { _ = try argument(optional: true) }
        guard let key = try argument(), ReferenceBibTeX.validToken(key) else { throw failure("Unsupported acronym key.") }
        if ["acro", "newacro"].contains(command.name) { _ = try argument(optional: true) }
        if command.name == "newacronym" { _ = try argument() }
        let detail = try argument() ?? ""
        return (key, NSRange(location: command.range.location, length: offset - command.range.location), detail)
    }

    private struct Token { let name: String; let arg: String; let next: String?; let offset: Int }
    private static func tokens(in source: String, names: Set<String>, pairs: Set<String> = [], citation: Bool = false) throws -> [Token] {
        let text = source as NSString
        return try TeXSourceTools.commands(source).compactMap { command in
            guard names.contains(command.name) else { return nil }
            var offset = NSMaxRange(command.range)
            var start = TeXSourceTools.skipSpace(text, offset)
            if citation, start < text.length, text.character(at: start) == 42 {
                offset = start + 1
                start = TeXSourceTools.skipSpace(text, offset)
            }
            while command.name == "bibitem" || citation, start < text.length, text.character(at: start) == 91 {
                offset = try TeXSourceTools.argument(text, from: start, opening: 91, closing: 93).end
                start = TeXSourceTools.skipSpace(text, offset)
            }
            let brace = TeXSourceTools.skipSpace(text, offset)
            guard brace < text.length, text.character(at: brace) == 123 else { return nil }
            let argument = try TeXSourceTools.argument(text, from: brace)
            let next = pairs.contains(command.name) ? try TeXSourceTools.argument(text, from: argument.end).text : nil
            return Token(name: command.name, arg: argument.text, next: next, offset: command.range.location)
        }
    }

    private static func auxiliaryCommands(at entry: URL) throws -> [Token] {
        let directory = entry.deletingLastPathComponent()
        var pending = [entry.lastPathComponent], visited: Set<String> = [], result: [Token] = [], bytes = 0
        while let path = pending.popLast() {
            try Task.checkCancellation()
            guard let relative = localPath(path, root: directory), relative.hasSuffix(".aux") else {
                throw failure("The build references an auxiliary file outside its output.")
            }
            guard visited.insert(relative).inserted else { continue }
            let text = try read(directory.appendingPathComponent(relative))
            bytes += text.utf8.count
            guard visited.count <= 256, bytes <= sourceLimit else { throw failure("The build usage records are too large.") }
            let items = try tokens(in: text, names: ["@input", "bibdata", "citation", "newacro", "acronymused", "@gls@reference", "ACRO"],
                                   pairs: ["@gls@reference", "ACRO"])
            for item in items where item.name == "@input" { pending.append(item.arg) }
            result += items.filter { $0.name != "@input" }
        }
        return result
    }

    private static func recordedSources(_ recorder: String, build: TeXBuild) -> Set<String> {
        Set(recorder.split(whereSeparator: \.isNewline).compactMap { line in
            guard line.hasPrefix("INPUT "), let path = localPath(String(line.dropFirst(6)), root: build.source),
                  build.buffers[path] != nil else { return nil }
            return path
        })
    }

    private static func localPath(_ path: String, root: URL) -> String? {
        let prefix = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appendingPathComponent(path)
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard resolved.hasPrefix(prefix) else { return nil }
        return String(resolved.dropFirst(prefix.count))
    }

    private static func read(_ url: URL) throws -> String {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4_000_000 else {
            throw failure("A build usage record is missing or too large.")
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static func keys(_ string: String) -> [String] {
        string.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private struct LineCursor {
        let text: NSString
        var position = 0
        var line = 1

        mutating func number(at offset: Int) -> Int {
            while position < offset {
                let next = NSMaxRange(text.lineRange(for: NSRange(location: position, length: 0)))
                guard next <= offset, next > position else { break }
                position = next
                line += 1
            }
            return line
        }
    }

    private static func failure(_ message: String) -> TeXSourceTools.Failure { .init(errorDescription: message) }
}
