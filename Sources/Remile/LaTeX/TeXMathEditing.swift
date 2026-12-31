import Foundation

enum TeXMathEditing {
    struct Formula: Equatable, Sendable {
        let start: Int
        let source: String
        let display: Bool
        var highlightOffset: Int? = nil
    }

    private struct Delimiter {
        let end: String
        let start: Int
        let display: Bool
        let environment: String?
    }

    private static let displayEnvironments: Set<String> = [
        "displaymath", "equation", "equation*", "align", "align*", "gather", "gather*"
    ]
    private static let otherMathEnvironments: Set<String> = [
        "math", "eqnarray", "eqnarray*", "flalign", "flalign*", "xalignat", "xalignat*", "xxalignat"
    ]
    private static let tableEnvironments: Set<String> = ["align", "align*", "gather", "gather*"]
    private static let literalEnvironments: Set<String> = ["verbatim", "verbatim*", "Verbatim", "lstlisting", "minted"]
    private static let literalArguments = MathMarkup.textArgumentCommands.union(["label", "ref", "eqref", "cite", "url"])
    private static let tokens: NSRegularExpression = {
        let arguments = literalArguments.sorted().joined(separator: "|")
        return try! NSRegularExpression(pattern:
            #"%[^\r\n]*|\\verb\*?([^a-zA-Z\s])[^\r\n]*?(?:\1|(?=[\r\n]|$))|\\(?:begin|end)\s*\{([A-Za-z*]+)\}|\\(?:"# +
            arguments + #")\*?\s*\{|\\(?:[A-Za-z@]+|[^\r\n])|\$\$?|[{}]"#)
    }()
    private static let numberingCommands = try! NSRegularExpression(
        pattern: #"(?<!\\)((?:\\\\)*)\\(?:label\s*\{[^{}]*\}|(?:notag|nonumber)(?![A-Za-z@]))"#
    )
    private static let maximumFormula = 4_096

    static func fraction(_ source: String, selection: NSRange, checkpoint: Checkpoints.Ticket? = nil) -> MarkdownEditing.Change? {
        let text = source as NSString
        guard selection.length > 0, selection.length <= maximumFormula,
              selection.location <= text.length - selection.length,
              let start = scan(text, caret: selection.location, preview: false, checkpoint: checkpoint),
              scan(text, caret: NSMaxRange(selection), preview: false, checkpoint: checkpoint)?.start == start.start else { return nil }
        let numerator = text.substring(with: selection)
        guard !numerator.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !numerator.contains(where: \.isNewline), !numerator.contains(#"\begin"#), !numerator.contains(#"\end"#) else { return nil }
        var depth = 0
        for offset in selection.location..<NSMaxRange(selection) where !escaped(text, at: offset) {
            switch text.character(at: offset) {
            case 123: depth += 1
            case 125: depth -= 1
            case 37, 38: return nil
            case 92 where offset + 1 < text.length && text.character(at: offset + 1) == 92: return nil
            default: break
            }
            if depth < 0 { return nil }
        }
        guard depth == 0 else { return nil }
        return .init(range: selection, text: "\\frac{\(numerator)}{}", selection: NSRange(location: NSMaxRange(selection) + 8, length: 0))
    }

    private static let cells = try! NSRegularExpression(
        pattern: #"%[^\r\n]*|\\(begin|end)\{([a-zA-Z*]+)\}|\\\\(?:\[[^\]]*\])?|\\.|[{}&]"#
    )
    private static let matrices: Set<String> = ["matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "smallmatrix", "cases"]

    static func matrixDestination(_ source: String, selection: NSRange, backwards: Bool, checkpoint: Checkpoints.Ticket? = nil) -> Int? {
        let text = source as NSString, caret = selection.location
        guard selection.length == 0, let math = scan(text, caret: caret, preview: false, checkpoint: checkpoint),
              caret - math.start < maximumFormula else { return nil }
        let lower = max(0, math.start - 24)
        let region = NSRange(location: lower, length: min(text.length, math.start + maximumFormula) - lower)
        var starts = [Int](), stack = [String](), depth = 0
        for match in cells.matches(in: source, range: region) {
            let end = NSMaxRange(match.range)
            if end < math.start { continue }
            let token = text.substring(with: match.range)
            if match.range(at: 1).location != NSNotFound {
                let name = text.substring(with: match.range(at: 2))
                if token.hasPrefix("\\begin") {
                    if stack.isEmpty && !matrices.contains(name) { continue }
                    stack.append(name)
                    if stack.count == 1 { starts = [end] }
                } else if let last = stack.last {
                    guard last == name else { return nil }
                    stack.removeLast()
                    if stack.isEmpty, let first = starts.first, first <= caret, caret <= match.range.location {
                        guard depth == 0, let index = starts.lastIndex(where: { $0 <= caret }) else { return nil }
                        let target = index + (backwards ? -1 : 1)
                        guard starts.indices.contains(target) else { return nil }
                        var offset = starts[target]
                        while offset < match.range.location, [9, 10, 13, 32].contains(text.character(at: offset)) { offset += 1 }
                        return offset
                    }
                }
            } else if stack.count == 1 {
                if token == "{" { depth += 1 }
                if token == "}" { depth -= 1 }
                if depth == 0, token == "&" || token.hasPrefix(#"\\"#) { starts.append(end) }
            }
        }
        return nil
    }

    static func scriptChange(_ source: String, selection: NSRange, marker: String, checkpoint: Checkpoints.Ticket? = nil) -> MarkdownEditing.Change? {
        let text = source as NSString
        let caret = selection.location
        guard marker == "_" || marker == "^", selection.length == 0, caret > 0, caret <= text.length,
              caret == text.length || text.character(at: caret) != 123 else { return nil }
        guard !escaped(text, at: caret),
              scan(text, caret: caret, preview: false, checkpoint: checkpoint) != nil else { return nil }
        return .init(range: selection, text: marker + "{}", selection: NSRange(location: caret + 2, length: 0))
    }

    private static let sizedDelimiters = [
        "(": ")", "[": "]", "<": ">", "|": "|",
        #"\{"#: #"\}"#, #"\|"#: #"\|"#, #"\langle"#: #"\rangle"#,
        #"\lvert"#: #"\rvert"#, #"\lVert"#: #"\rVert"#, #"\lfloor"#: #"\rfloor"#, #"\lceil"#: #"\rceil"#
    ]
    private static let plainDelimiters = ["(": ")", "[": "]", "{": "}"]
    private static let escapedDelimiters = ["(": #"\)"#, "[": #"\]"#, "{": #"\}"#, "|": #"\|"#]
    private static let sizingCommands = [
        #"\left"#: #"\right"#, #"\bigl"#: #"\bigr"#, #"\Bigl"#: #"\Bigr"#,
        #"\biggl"#: #"\biggr"#, #"\Biggl"#: #"\Biggr"#
    ]
    private static let sizedOpening = try! NSRegularExpression(pattern: #"\\(?:left|[bB]igg?l)[ \t]*"#)
    private static let sizedClosers = Set(sizingCommands.values.flatMap { command in sizedDelimiters.values.map { command + $0 } })
    private static let delimiterKeys = Set(sizedDelimiters.keys.compactMap(\.last) +
                                          plainDelimiters.keys.compactMap(\.last) +
                                          sizedDelimiters.values.compactMap(\.last) + ["}"])

    static func delimiterChange(_ source: String, selection: NSRange, replacement: String, checkpoint: Checkpoints.Ticket? = nil) -> MarkdownEditing.Change? {
        guard replacement.count == 1, let character = replacement.first, delimiterKeys.contains(character) else { return nil }
        let text = source as NSString, caret = selection.location
        guard caret <= text.length, selection.length <= text.length - caret else { return nil }
        let start = max(0, caret - 32)
        let prefix = (text.substring(with: NSRange(location: start, length: caret - start)) + replacement) as NSString
        let next = text.substring(with: NSRange(location: NSMaxRange(selection), length: min(16, text.length - NSMaxRange(selection))))

        let prefixRange = NSRange(location: 0, length: prefix.length)
        if let match = sizedOpening.matches(in: prefix as String, range: prefixRange).last,
           !escaped(text, at: start + match.range.location) {
            let opening = prefix.substring(with: match.range).trimmingCharacters(in: .whitespaces)
            let delimiter = prefix.substring(from: NSMaxRange(match.range))
            if let command = sizingCommands[opening], let closing = sizedDelimiters[delimiter],
               isInMath(text, caret: start + match.range.location, checkpoint: checkpoint) {
                let closer = command + closing
                if next.drop(while: \.isWhitespace).hasPrefix(closer) {
                    return MarkdownEditing.wrap(source, selection: selection, before: replacement, after: "")
                }
                // A user adding an opener before existing text can select the contents to wrap.
                if selection.length > 0 || next.isEmpty || next.first?.isWhitespace == true ||
                    next.first.map({ "$)]}".contains($0) }) == true || next.hasPrefix(#"\end"#) ||
                    closingDelimiter(at: next) != nil {
                    return MarkdownEditing.wrap(source, selection: selection, before: replacement, after: closer)
                }
            }
        }

        if caret > 0, escaped(text, at: caret), let closer = escapedDelimiters[replacement] {
            let inMath = isInMath(text, caret: caret - 1, checkpoint: checkpoint)
            if replacement == "{" || replacement == "|" || !inMath {
                return MarkdownEditing.wrap(source, selection: selection, before: replacement, after: next.hasPrefix(closer) ? "" : closer)
            }
        }

        if selection.length == 0, let closer = closingDelimiter(at: next), closer.last == character {
            let typedLength = closer.utf16.count - replacement.utf16.count
            let typed = prefix.hasSuffix(closer) && caret >= typedLength ? typedLength : 0
            let opening = caret - typed
            if (typed > 0 || ")]}>|".contains(character)), !escaped(text, at: opening),
               isInMath(text, caret: opening, checkpoint: checkpoint) {
                return .init(range: NSRange(location: opening, length: typed), text: "",
                             selection: NSRange(location: opening + closer.utf16.count, length: 0))
            }
        }

        // The general editor already pairs before whitespace and plain closers.
        if let closing = plainDelimiters[replacement], selection.length == 0, !escaped(text, at: caret),
           (next.hasPrefix("$") || next.hasPrefix(#"\)"#) || next.hasPrefix(#"\]"#) ||
            next.hasPrefix(#"\end"#) || closingDelimiter(at: next) != nil), isInMath(text, caret: caret, checkpoint: checkpoint) {
            return MarkdownEditing.wrap(source, selection: selection, before: replacement, after: closing)
        }
        return nil
    }

    private static func closingDelimiter(at tail: String) -> String? {
        sizedClosers.first(where: { tail.hasPrefix($0) }) ??
            escapedDelimiters.values.first(where: { tail.hasPrefix($0) })
    }

    private static let argumentCommand = try! NSRegularExpression(pattern: #"\\([A-Za-z]+)\s*$"#)

    static func tabDestination(_ source: String, selection: NSRange, checkpoint: Checkpoints.Ticket? = nil) -> Int? {
        let text = source as NSString
        let caret = selection.location
        guard selection.length == 0, caret > 0, caret < text.length, !escaped(text, at: caret) else { return nil }
        if text.character(at: caret) == 92 {
            let tail = text.substring(with: NSRange(location: caret, length: min(16, text.length - caret)))
            guard let closer = closingDelimiter(at: tail), isInMath(text, caret: caret, checkpoint: checkpoint) else { return nil }
            return caret + closer.utf16.count
        }
        let lowerBound = max(0, caret - maximumFormula)
        guard text.character(at: caret) == 125,
              let opening = openingBrace(in: text, before: caret, lowerBound: lowerBound), opening > 0 else { return nil }
        let preceding = text.character(at: opening - 1)
        if (preceding == 94 || preceding == 95), !escaped(text, at: opening - 1),
           isInMath(text, caret: caret, checkpoint: checkpoint) { return caret + 1 }

        if let command = commandBeforeBrace(in: text, opening: opening, lowerBound: lowerBound),
           isInMath(text, caret: command.start, checkpoint: checkpoint) {
            return command.count > 1 && caret + 1 < text.length && text.character(at: caret + 1) == 123 ? caret + 2 : caret + 1
        }
        guard preceding == 125, !escaped(text, at: opening - 1),
              let first = openingBrace(in: text, before: opening - 1, lowerBound: lowerBound),
              let command = commandBeforeBrace(in: text, opening: first, lowerBound: lowerBound), command.count > 1,
              isInMath(text, caret: command.start, checkpoint: checkpoint) else { return nil }
        return caret + 1
    }

    private static func commandBeforeBrace(in text: NSString, opening: Int, lowerBound: Int) -> (start: Int, count: Int)? {
        let prefix = text.substring(with: NSRange(location: lowerBound, length: opening - lowerBound))
        guard let match = argumentCommand.firstMatch(in: prefix, range: NSRange(location: 0, length: (prefix as NSString).length)),
              !escaped(text, at: lowerBound + match.range.location),
              let count = MathMarkup.completionArgumentCounts[(prefix as NSString).substring(with: match.range(at: 1))] else { return nil }
        return (lowerBound + match.range.location, count)
    }

    private static func openingBrace(in text: NSString, before end: Int, lowerBound: Int) -> Int? {
        var depth = 0
        for offset in (lowerBound..<end).reversed() {
            let character = text.character(at: offset)
            guard (character == 123 || character == 125), !escaped(text, at: offset) else { continue }
            if character == 125 { depth += 1 }
            else if depth == 0 { return offset }
            else { depth -= 1 }
        }
        return nil
    }

    private static func escaped(_ text: NSString, at offset: Int) -> Bool {
        var start = offset
        while start > 0, text.character(at: start - 1) == 92 { start -= 1 }
        return !(offset - start).isMultiple(of: 2)
    }

    final class Checkpoints: @unchecked Sendable {
        struct Ticket: Sendable {
            fileprivate let cache: Checkpoints
            fileprivate let revision: UInt64

            fileprivate func start(before caret: Int, preview: Bool) -> Int {
                cache.lock.withLock {
                    guard cache.revision == revision else { return 0 }
                    return cache.offsets[preview]?.last(where: { $0 < caret }) ?? 0
                }
            }

            fileprivate func record(_ added: [Int], preview: Bool) {
                guard !added.isEmpty else { return }
                cache.lock.withLock {
                    guard cache.revision == revision else { return }
                    cache.offsets[preview] = Array(Set(cache.offsets[preview] ?? []).union(added).sorted().suffix(256))
                }
            }
        }

        private let lock = NSLock()
        private var offsets: [Bool: [Int]] = [:]
        private var revision: UInt64 = 0

        func ticket() -> Ticket { lock.withLock { Ticket(cache: self, revision: revision) } }

        func invalidate(from location: Int) {
            lock.withLock {
                revision &+= 1
                offsets[false]?.removeAll { $0 >= location }
                offsets[true]?.removeAll { $0 >= location }
            }
        }
    }

    static func formula(_ source: String, selection: NSRange, checkpoint: Checkpoints.Ticket? = nil) -> Formula? {
        guard selection.length == 0 else { return nil }
        return scan(source as NSString, caret: selection.location, preview: true, checkpoint: checkpoint)
    }

    static func isInMath(_ text: NSString, caret: Int, checkpoint: Checkpoints.Ticket? = nil) -> Bool {
        scan(text, caret: caret, preview: false, checkpoint: checkpoint) != nil
    }

    static func allowsAcronym(in text: NSString, caret: Int) -> Bool {
        scan(text, caret: caret, preview: false, checkpoint: nil, prose: .outsideGroups) != nil
    }

    static func allowsProse(in text: NSString, caret: Int) -> Bool {
        scan(text, caret: caret, preview: false, checkpoint: nil, prose: .includingGroups) != nil
    }

    static func allowsCommand(in text: NSString, caret: Int, checkpoint: Checkpoints.Ticket?) -> Bool {
        scan(text, caret: caret, preview: false, checkpoint: checkpoint, prose: .commands) != nil
    }

    private enum ProseScope { case outsideGroups, includingGroups, commands }

    private static func scan(_ text: NSString, caret: Int, preview: Bool, checkpoint: Checkpoints.Ticket?, prose: ProseScope? = nil) -> Formula? {
        guard caret >= 0, caret <= text.length else { return nil }
        var delimiter: Delimiter?
        var literalEnd: String?
        var textGroupDepth = 0
        var braceDepth = 0
        var end = caret
        var excluded = false
        var comments: [NSRange] = []

        let limit = min(text.length, caret + maximumFormula)
        let start = checkpoint?.start(before: caret, preview: preview) ?? 0
        var lastCheckpoint = start
        var added: [Int] = []
        tokens.enumerateMatches(in: text as String, options: [.withTransparentBounds],
                                range: NSRange(location: start, length: limit - start)) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let match else { return }
            let range = match.range
            let token = text.substring(with: range)
            let comment = token.hasPrefix("%")
            let literalMarker = match.range(at: 1)
            let verbatim = literalMarker.location != NSNotFound
            let openVerbatim = verbatim && (NSMaxRange(literalMarker) == NSMaxRange(range)
                || text.character(at: literalMarker.location) != text.character(at: NSMaxRange(range) - 1))
            if range.location < caret && (NSMaxRange(range) > caret || ((comment || openVerbatim) && NSMaxRange(range) == caret)) {
                excluded = true
                stop.pointee = true
                return
            }

            let environmentRange = match.range(at: 2)
            let environment = environmentRange.location == NSNotFound ? nil : text.substring(with: environmentRange)
            let beginsEnvironment = token.hasPrefix("\\begin")
            let closesMath = delimiter.map { current in
                if let name = current.environment { return environment == name && !beginsEnvironment }
                return token == current.end
            } ?? false

            if range.location >= caret {
                if !preview || delimiter == nil || literalEnd != nil || textGroupDepth > 0 {
                    stop.pointee = true
                } else if closesMath {
                    end = range.location
                    stop.pointee = true
                } else if comment {
                    comments.append(range)
                }
                return
            }

            // Only resume after a complete structural token with no open context.
            defer {
                let end = NSMaxRange(range)
                if checkpoint != nil, end - lastCheckpoint >= 2048, end < caret,
                   delimiter == nil, literalEnd == nil, textGroupDepth == 0,
                   closesMath || comment || token == "}" || (environment != nil && !beginsEnvironment) {
                    if added.count < 256 { added.append(end) }
                    else { added[255] = end }
                    lastCheckpoint = end
                }
            }

            if let active = literalEnd {
                if environment == active, !beginsEnvironment { literalEnd = nil }
                return
            }
            if prose == .outsideGroups {
                if token == "{" || (token.hasPrefix("\\") && token.hasSuffix("{") && token != #"\{"# && environment == nil) { braceDepth += 1 }
                if token == "}" { braceDepth = max(0, braceDepth - 1) }
            }
            if comment {
                if preview, delimiter != nil { comments.append(range) }
                return
            }
            if verbatim { return }

            if textGroupDepth > 0 {
                if token.hasSuffix("{"), token != #"\{"# { textGroupDepth += 1 }
                if token == "}" { textGroupDepth -= 1 }
                return
            }

            if let environment, beginsEnvironment, literalEnvironments.contains(environment) || (prose != nil && environment == "comment") {
                literalEnd = environment
            } else if closesMath {
                delimiter = nil
                comments.removeAll(keepingCapacity: true)
            } else if delimiter != nil, token.hasPrefix("\\"), token.hasSuffix("{"), token != #"\{"# {
                textGroupDepth = 1
            } else if delimiter == nil {
                let start = NSMaxRange(range)
                switch token {
                case "$", "$$":
                    delimiter = Delimiter(end: token, start: start, display: token == "$$", environment: nil)
                case #"\("#:
                    delimiter = Delimiter(end: #"\)"#, start: start, display: false, environment: nil)
                case #"\["#:
                    delimiter = Delimiter(end: #"\]"#, start: start, display: true, environment: nil)
                default:
                    if let environment, beginsEnvironment,
                       displayEnvironments.contains(environment) || (!preview && MathMarkup.mathEnvironments.contains(environment))
                       || (prose != nil && otherMathEnvironments.contains(environment)) {
                        delimiter = Delimiter(end: "", start: start, display: true, environment: environment)
                    }
                }
            }
        }
        if !Task.isCancelled { checkpoint?.record(added, preview: preview) }
        if prose != nil {
            guard !Task.isCancelled, !excluded, literalEnd == nil,
                  prose == .commands || (delimiter == nil && braceDepth == 0) else { return nil }
            return Formula(start: caret, source: "", display: false)
        }
        guard !Task.isCancelled, !excluded, literalEnd == nil, textGroupDepth == 0,
              let delimiter, delimiter.start <= caret else { return nil }
        if !preview { return Formula(start: delimiter.start, source: "", display: delimiter.display) }
        if end == caret {
            while end < limit, text.character(at: end) == 125 { end += 1 }
        }
        guard end - delimiter.start <= maximumFormula else { return nil }
        let source = NSMutableString(string: text.substring(with: NSRange(location: delimiter.start, length: end - delimiter.start)))
        var offset = caret - delimiter.start
        for comment in comments.reversed() where comment.location >= delimiter.start && NSMaxRange(comment) <= end {
            if comment.location < caret { offset -= comment.length }
            source.deleteCharacters(in: NSRange(location: comment.location - delimiter.start, length: comment.length))
        }
        let clean = numberingCommands.stringByReplacingMatches(
            in: source as String, range: NSRange(location: 0, length: source.length), withTemplate: "$1"
        )
        var formula = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !formula.isEmpty else { return nil }
        if let environment = delimiter.environment, tableEnvironments.contains(environment) {
            let opener = "\\begin{\(environment)}"
            formula = opener + formula + "\\end{\(environment)}"
            if environment == "align" || environment == "align*" {
                let prefix = (source as NSString).substring(to: offset)
                let cleanPrefix = numberingCommands.stringByReplacingMatches(
                    in: prefix, range: NSRange(location: 0, length: offset), withTemplate: "$1"
                )
                let leading = clean.prefix(while: \.isWhitespace).count
                let position = max(0, min(cleanPrefix.count - leading, clean.trimmingCharacters(in: .whitespacesAndNewlines).count))
                return Formula(start: delimiter.start, source: formula, display: true, highlightOffset: opener.count + position)
            }
        }
        return Formula(start: delimiter.start, source: formula, display: delimiter.display)
    }
}
