import Foundation

/// Distinguishes grouped prose from LaTeX arguments such as keys, paths and options.
struct TeXProseGroup {
    let start: Int
    let allowsProse: Bool

    private struct Argument {
        let command: String
        var index = 0

        var isProse: Bool { TeXProseGroup.proseArgument[command] == index }
        var hasMoreArguments: Bool {
            if let last = TeXProseGroup.proseArgument[command] { return index <= last }
            return index == 0 || !TeXProseGroup.singleArgument.contains(command)
        }
    }

    private struct Group {
        let content: TeXProseGroup
        let closing: String
        let next: Argument?
    }

    private static let proseArgument: [String: Int] = [
        "chapter": 0, "section": 0, "subsection": 0, "subsubsection": 0, "paragraph": 0, "subparagraph": 0,
        "title": 0, "caption": 0, "footnote": 0, "emph": 0, "textbf": 0, "textit": 0, "textsl": 0,
        "textsc": 0, "textrm": 0, "textsf": 0, "textnormal": 0, "underline": 0,
        "href": 1, "acro": 1, "newacro": 1, "acroplural": 1, "newacroplural": 1,
        "newacronym": 2, "newabbreviation": 2
    ]
    private static let singleArgument: Set<String> = ["begin", "end", "cite", "citep", "citet", "ref", "label",
        "ac", "acs", "acp", "input", "include", "includegraphics", "url", "documentclass", "usepackage"]
    private static let tokens = try! NSRegularExpression(pattern: #"\\[A-Za-z@]+\*?|\\[^\r\n]|%[^\r\n]*|[{}\[\]]"#)

    static func atCaret(in before: String) -> TeXProseGroup? {
        guard before.contains("{") else { return nil }
        let source = before as NSString
        var groups: [Group] = []
        var pending: Argument?
        var lastEnd = 0
        tokens.enumerateMatches(in: before, range: NSRange(location: 0, length: source.length)) { match, _, _ in
            guard let match else { return }
            let range = match.range
            let gap = NSRange(location: lastEnd, length: range.location - lastEnd)
            if pending != nil, source.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted, range: gap).location != NSNotFound {
                pending = nil
            }
            lastEnd = NSMaxRange(range)
            let token = source.substring(with: range)
            let insideProse = groups.last?.content.allowsProse ?? true
            switch token {
            case "{":
                let allowsProse = insideProse && (pending?.isProse ?? true)
                pending?.index += 1
                if pending?.hasMoreArguments == false { pending = nil }
                groups.append(Group(content: TeXProseGroup(start: lastEnd, allowsProse: allowsProse), closing: "}", next: pending))
                pending = nil
            case "[" where pending != nil || groups.last?.closing == "]":
                groups.append(Group(content: TeXProseGroup(start: lastEnd, allowsProse: false), closing: "]", next: pending))
                pending = nil
            case "}" where groups.last?.closing == token, "]" where groups.last?.closing == token:
                pending = groups.popLast()?.next
            default:
                if token.hasPrefix("%") { return }
                let name = token.dropFirst().prefix(while: { $0.isLetter || $0 == "@" })
                pending = token.hasPrefix("\\") && !name.isEmpty ? Argument(command: String(name)) : nil
            }
        }
        return groups.last?.content
    }
}
