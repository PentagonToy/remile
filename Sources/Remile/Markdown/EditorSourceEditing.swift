import Foundation

enum EditorSourceEditing {
    static let indentWidth = 4
    static let defaultMarkdownFontSize = 16.0
    static let defaultTeXFontSize = 14
    static let listEnvironments: Set<String> = ["itemize", "enumerate", "description", "list", "trivlist"]
    private static let contextLimit = 8_192
    private static let itemLine = try! NSRegularExpression(pattern: #"^\\item(?=[ \t\[]|$)[ \t]*(\[[^\]\n]*\])?[ \t]*(.*)$"#)
    private static let openingLine = try! NSRegularExpression(pattern: #"^\\begin\{([A-Za-z][A-Za-z0-9@*_-]*)\}(?:[ \t]*\[[^\]\n]*\])?[ \t]*(?:%.*)?$"#)
    private static let environmentTokens = try! NSRegularExpression(pattern: #"\\(?:(begin|end)\{([A-Za-z][A-Za-z0-9@*_-]*)\}|[^A-Za-z\r\n])|%[^\r\n]*"#)
    private static let literalBoundaries = try! NSRegularExpression(pattern: #"(?m)^[ \t]*\\(begin|end)\{(?:verbatim\*?|Verbatim|lstlisting|minted|comment)\}"#)

    static func newline(_ source: String, selection: NSRange) -> MarkdownEditing.Change? {
        let text = source as NSString
        guard selection.length == 0, selection.location >= 0, selection.location <= text.length else { return nil }

        var lineStart = 0, contentEnd = 0
        text.getLineStart(&lineStart, end: nil, contentsEnd: &contentEnd, for: selection)
        guard lineStart <= selection.location, selection.location <= contentEnd,
              contentEnd - lineStart <= contextLimit else { return nil }

        let prefix = text.substring(with: NSRange(location: lineStart, length: selection.location - lineStart))
        let indent = String(prefix.prefix { $0 == " " || $0 == "\t" })
        let before = String(prefix.dropFirst(indent.count))
        let suffix = text.substring(with: NSRange(location: selection.location, length: contentEnd - selection.location))
        let tail = suffix.trimmingCharacters(in: .whitespaces)
        func insert(_ value: String) -> MarkdownEditing.Change {
            .init(range: selection, text: value, selection: NSRange(location: selection.location + value.utf16.count, length: 0))
        }

        let prefixRange = NSRange(location: 0, length: before.utf16.count)
        if let item = itemLine.firstMatch(in: before, range: prefixRange), tail.isEmpty,
           !insideLiteralBlock(text, before: lineStart), !TeXMathEditing.isInMath(text, caret: selection.location) {
            let itemText = (before as NSString).substring(with: item.range(at: 2))
            if item.range(at: 1).location == NSNotFound,
               itemText.trimmingCharacters(in: .whitespaces).isEmpty {
                let start = lineStart + indent.utf16.count
                return .init(range: NSRange(location: start, length: contentEnd - start), text: "",
                             selection: NSRange(location: start, length: 0))
            }
            return insert("\n" + indent + "\\item ")
        }

        if let opening = openingLine.firstMatch(in: before, range: prefixRange),
           !insideLiteralBlock(text, before: lineStart) {
            let name = (before as NSString).substring(with: opening.range(at: 1))
            let unit = indent.hasSuffix("\t") ? "\t" : String(repeating: " ", count: indentWidth)
            let body = indent + unit + (listEnvironments.contains(name) ? "\\item " : "")
            let closing = "\\end{\(name)}"
            if tail.hasPrefix(closing) {
                let spaces = suffix.prefix { $0 == " " || $0 == "\t" }.utf16.count
                return .init(range: NSRange(location: selection.location, length: spaces),
                             text: "\n" + body + "\n" + indent,
                             selection: NSRange(location: selection.location + 1 + body.utf16.count, length: 0))
            }
            if tail.isEmpty, text.length - contentEnd <= contextLimit,
               !hasClosingEnvironment(name, in: text.substring(from: contentEnd)) {
                return .init(range: selection, text: "\n" + body + "\n" + indent + closing,
                             selection: NSRange(location: selection.location + 1 + body.utf16.count, length: 0))
            }
            if tail.isEmpty { return insert("\n" + body) }
        }

        return indent.isEmpty ? nil : insert("\n" + indent)
    }

    private static func insideLiteralBlock(_ text: NSString, before offset: Int) -> Bool {
        let start = max(0, offset - contextLimit)
        let context = text.substring(with: NSRange(location: start, length: offset - start))
        let matches = literalBoundaries.matches(in: context, range: NSRange(location: 0, length: context.utf16.count))
        guard let last = matches.last else { return false }
        return (context as NSString).substring(with: last.range(at: 1)) == "begin"
    }

    private static func hasClosingEnvironment(_ name: String, in source: String) -> Bool {
        let text = source as NSString
        var depth = 1
        var found = false
        environmentTokens.enumerateMatches(in: source, range: NSRange(location: 0, length: text.length)) { match, _, stop in
            guard let match, match.range(at: 2).location != NSNotFound,
                  text.substring(with: match.range(at: 2)) == name else { return }
            depth += text.substring(with: match.range(at: 1)) == "begin" ? 1 : -1
            if depth == 0 { found = true; stop.pointee = true }
        }
        return found
    }

    static func indent(_ source: String, selection: NSRange, reverse: Bool) -> MarkdownEditing.Change? {
        let text = source as NSString
        guard selection.location <= text.length, NSMaxRange(selection) <= text.length else { return nil }
        if selection.length == 0 && !reverse {
            let line = text.lineRange(for: selection)
            let prefix = text.substring(with: NSRange(location: line.location, length: selection.location - line.location))
            let column = prefix.reduce(0) { count, character in
                character == "\t" ? count + indentWidth - count % indentWidth : count + 1
            }
            let spaces = indentWidth - column % indentWidth
            return .init(range: selection, text: String(repeating: " ", count: spaces),
                         selection: NSRange(location: selection.location + spaces, length: 0))
        }
        let range = text.lineRange(for: NSRange(location: selection.location, length: max(0, selection.length - 1)))
        let lines = text.substring(with: range).components(separatedBy: "\n")
        let replacement = lines.enumerated().map { i, line -> String in
            guard !(i == lines.count - 1 && line.isEmpty) else { return line }
            if !reverse { return String(repeating: " ", count: indentWidth) + line }
            if line.hasPrefix("\t") { return String(line.dropFirst()) }
            return String(line.dropFirst(line.prefix(indentWidth).prefix(while: { $0 == " " }).count))
        }.joined(separator: "\n")
        return .init(range: range, text: replacement, selection: NSRange(location: range.location, length: selection.length == 0 ? 0 : (replacement as NSString).length))
    }
    static func toggleComment(_ source: String, selection: NSRange) -> MarkdownEditing.Change? {
        let text = source as NSString
        guard selection.location <= text.length, NSMaxRange(selection) <= text.length else { return nil }
        let range = text.lineRange(for: NSRange(location: selection.location, length: max(0, selection.length - 1)))
        let lines = text.substring(with: range).components(separatedBy: "\n")
        let nonempty = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let uncomment = !nonempty.isEmpty && nonempty.allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix("%") }
        let replacement = lines.enumerated().map { i, line -> String in
            if i == lines.count - 1 && line.isEmpty { return line }
            let prefix = String(line.prefix(while: { $0 == " " || $0 == "\t" })), rest = String(line.dropFirst(prefix.count))
            if uncomment { return prefix + (rest.hasPrefix("% ") ? String(rest.dropFirst(2)) : rest.hasPrefix("%") ? String(rest.dropFirst()) : rest) }
            return prefix + "% " + rest
        }.joined(separator: "\n")
        return .init(range: range, text: replacement, selection: NSRange(location: range.location, length: (replacement as NSString).length))
    }
}
