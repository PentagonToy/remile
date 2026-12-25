import Foundation

/// UTF-16 ranges match AppKit selection and undo coordinates, including emoji.
enum MarkdownEditing {
    struct Change { let range: NSRange; let text: String; let selection: NSRange }
    enum Block: String, CaseIterable {
        case code = "Code block", quote = "Quote", table = "Table", math = "Math block"
    }

    static func insert(_ block: Block, in source: String, selection: NSRange) -> Change {
        let value = source as NSString
        let safe = NSIntersectionRange(selection, NSRange(location: 0, length: value.length))
        let range = block == .table ? NSRange(location: NSMaxRange(safe), length: 0) : safe
        if block == .quote {
            if value.lineRange(for: range).length > 0 { return prefix(source, selection: range, marker: "> ") }
            return wrap(source, selection: range, before: "> ", after: "")
        }
        let boundary = CharacterSet.newlines
        func atNewline(_ index: Int) -> Bool {
            UnicodeScalar(value.character(at: index)).map(boundary.contains) ?? false
        }
        let leading = range.location > 0 && !atNewline(range.location - 1) ? "\n" : ""
        let end = NSMaxRange(range)
        let trailing = end < value.length && !atNewline(end) ? "\n" : ""
        if block == .table {
            let header = "Column 1"
            let prefix = leading + "| "
            let text = prefix + header + " | Column 2 |\n| --- | --- |\n|  |  |" + trailing
            return Change(range: range, text: text,
                          selection: NSRange(location: range.location + prefix.utf16.count, length: header.utf16.count))
        }
        let selected = value.substring(with: range)
        let fence: String
        if block == .code {
            let longest = selected.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
            fence = String(repeating: "`", count: max(3, longest + 1))
        } else { fence = "$$" }
        return wrap(source, selection: range, before: leading + fence + "\n", after: "\n" + fence + trailing)
    }
    static func wrap(_ source: String, selection: NSRange, before: String, after: String) -> Change {
        let value = source as NSString
        let range = NSIntersectionRange(selection, NSRange(location: 0, length: value.length))
        let selected = value.substring(with: range)
        return Change(range: range, text: before + selected + after, selection: NSRange(location: range.location + (before as NSString).length, length: range.length))
    }
    static func prefix(_ source: String, selection: NSRange, marker: String) -> Change {
        let value = source as NSString
        let safe = NSIntersectionRange(selection, NSRange(location: 0, length: value.length))
        let covered = NSRange(location: safe.location, length: max(0, safe.length - 1))
        let range = value.lineRange(for: covered)
        let lines = value.substring(with: range).components(separatedBy: "\n")
        let changed = lines.enumerated().map { index, line in index == lines.count - 1 && line.isEmpty ? line : marker + line }.joined(separator: "\n")
        return Change(range: range, text: changed, selection: NSRange(location: range.location, length: (changed as NSString).length))
    }
    static func pair(_ source: String, range: NSRange, replacement: String) -> Change? {
        let text = source as NSString
        guard replacement.count == 1, range.location <= text.length, NSMaxRange(range) <= text.length else { return nil }
        let pairs = ["(": ")", "[": "]", "{": "}", "\"": "\"", "`": "`", "$": "$"]
        let next = range.location < text.length ? text.substring(with: NSRange(location: range.location, length: 1)) : ""
        if range.length == 0, replacement == "$", range.location > 0, text.character(at: range.location - 1) == 36 {
            // Expand an empty inline pair, but let a manually typed fence grow by one dollar at a time.
            let start = range.location - 1
            let end = range.location + 1
            guard next == "$", start == 0 || text.character(at: start - 1) != 36,
                  end == text.length || text.character(at: end) != 36 else { return nil }
            return Change(range: NSRange(location: start, length: 2), text: "$$\n\n$$",
                          selection: NSRange(location: range.location + 2, length: 0))
        }
        if range.length == 0, replacement == next, pairs.values.contains(replacement) {
            return Change(range: range, text: "", selection: NSRange(location: range.location + 1, length: 0))
        }
        guard let closing = pairs[replacement] else { return nil }
        if range.length > 0 { return wrap(source, selection: range, before: replacement, after: closing) }
        guard next.isEmpty || next.first?.isWhitespace == true || [")", "]", "}"].contains(next) else { return nil }
        return Change(range: range, text: replacement + closing, selection: NSRange(location: range.location + 1, length: 0))
    }
    static let displayDollarFence = #"(?<!\\)(?:(?<!\$)|(?<=\\\$))\$\$(?!\$)"#

    static func horizontalRule(_ line: String, shortcut: Bool = false) -> Bool {
        guard line.prefix(while: { $0 == " " }).count <= 3,
              !line.drop(while: { $0 == " " }).hasPrefix("\t") else { return false }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let token = shortcut && trimmed.hasPrefix("\\") ? trimmed.dropFirst() : trimmed[...]
        let marks = token.filter { $0 != " " && $0 != "\t" }
        guard let marker = marks.first, "-*_".contains(marker), marks.count >= 3 else { return false }
        return marks.allSatisfy { $0 == marker }
    }

    private static let fence = try! NSRegularExpression(
        pattern: #"(?m)^ {0,3}(([`~])\2{2,})[^\r\n]*\R[\s\S]*?(?:^ {0,3}\1\2*[ \t]*(?=\R|\z)|\z)"#
    )

    static let rulePattern = try! NSRegularExpression(
        pattern: #"(?m)^ {0,3}(?:(?:-[ \t]*){3,}|(?:\*[ \t]*){3,}|(?:_[ \t]*){3,})$"#
    )

    static func horizontalRules(in source: String, intersecting target: NSRange? = nil) -> [NSRange] {
        rulesOutsideFences(horizontalRuleCandidates(in: source, intersecting: target), in: source)
    }

    static func horizontalRuleCandidates(in source: String, intersecting target: NSRange?) -> [NSRange] {
        let text = source as NSString
        let bounds = NSRange(location: 0, length: text.length)
        let visible = target.map { NSIntersectionRange(bounds, $0) } ?? bounds
        guard visible.length > 0 else { return [] }
        return rulePattern.matches(in: source, options: [.withTransparentBounds, .withoutAnchoringBounds],
                                             range: text.lineRange(for: visible)).map(\.range)
            .filter { NSIntersectionRange($0, visible).length > 0 }
    }

    static func rulesOutsideFences(_ candidates: [NSRange], in source: String) -> [NSRange] {
        guard let first = candidates.first, let last = candidates.last else { return [] }
        let candidateRange = NSUnionRange(first, last)
        var code = IndexSet()
        let bounds = NSRange(location: 0, length: source.utf16.count)
        fence.enumerateMatches(in: source, options: [.reportProgress], range: bounds) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let match else { return }
            if match.range.location >= NSMaxRange(candidateRange) {
                stop.pointee = true
                return
            }
            let overlap = NSIntersectionRange(match.range, candidateRange)
            if overlap.length > 0 { code.insert(integersIn: overlap.location..<NSMaxRange(overlap)) }
        }
        guard !Task.isCancelled else { return [] }
        return candidates.filter { !code.intersects(integersIn: $0.location..<NSMaxRange($0)) }
    }

    static func ruleMarker(_ source: String, selection: NSRange) -> NSRange? {
        let text = source as NSString
        guard selection.length == 0, selection.location <= text.length else { return nil }
        var start = 0, end = 0
        text.getLineStart(&start, end: nil, contentsEnd: &end, for: selection)
        guard end > start, end == selection.location else { return nil }
        let range = NSRange(location: start, length: end - start)
        guard horizontalRule(text.substring(with: range), shortcut: true) else { return nil }
        let preceding = NSRange(location: 0, length: selection.location)
        guard !fence.matches(in: source, range: preceding).contains(where: { NSIntersectionRange($0.range, range).length > 0 }) else { return nil }
        return range
    }

    static func insertRule(_ source: String, selection: NSRange) -> Change? {
        guard let range = ruleMarker(source, selection: selection) else { return nil }
        let text = source as NSString
        let previous = range.location > 0 ? text.lineRange(for: NSRange(location: range.location - 1, length: 0)) : nil
        let separatesParagraph = previous.map { !text.substring(with: $0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        let replacement = (separatesParagraph ? "\n" : "") + "---\n\n"
        return Change(range: range, text: replacement, selection: NSRange(location: range.location + replacement.utf16.count, length: 0))
    }

    static func newline(_ source: String, selection: NSRange) -> Change? {
        let value = source as NSString
        guard selection.length == 0, selection.location <= value.length else { return nil }
        let line = value.lineRange(for: selection)
        let prefix = value.substring(with: NSRange(location: line.location, length: selection.location - line.location))
        if let expression = try? NSRegularExpression(pattern: #"^\s*\\begin\{([A-Za-z*]+)\}\s*$"#),
           let match = expression.firstMatch(in: prefix, range: NSRange(location: 0, length: (prefix as NSString).length)) {
            let name = (prefix as NSString).substring(with: match.range(at: 1))
            let end = "\\end{\(name)}"
            if !value.substring(from: selection.location).prefix(1000).contains(end) {
                return Change(range: selection, text: "\n    \n" + end, selection: NSRange(location: selection.location + 5, length: 0))
            }
        }
        guard let regex = try? NSRegularExpression(pattern: "^(\\s*)(?:(- \\[)[ xX](\\] )|([-+*] )|([0-9]+)([.)] )|(> ))(.*)$"),
              let match = regex.firstMatch(in: prefix, range: NSRange(location: 0, length: (prefix as NSString).length)) else { return nil }
        let raw = prefix as NSString
        func group(_ number: Int) -> String { let r = match.range(at: number); return r.location == NSNotFound ? "" : raw.substring(with: r) }
        let remainder = value.substring(with: NSRange(location: selection.location, length: NSMaxRange(line) - selection.location))
        if group(8).trimmingCharacters(in: .whitespaces).isEmpty && remainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let range = NSRange(location: line.location, length: selection.location - line.location)
            return Change(range: range, text: "", selection: NSRange(location: line.location, length: 0))
        }
        let marker: String
        if !group(2).isEmpty { marker = "- [ ] " }
        else if !group(5).isEmpty {
            guard let number = Int(group(5)), number < Int.max else { return nil }
            marker = "\(number + 1)" + group(6)
        }
        else { marker = group(4).isEmpty ? group(7) : group(4) }
        let text = "\n" + group(1) + marker
        return Change(range: selection, text: text, selection: NSRange(location: selection.location + (text as NSString).length, length: 0))
    }
}
