import Foundation

/// Preserve exact source syntax when nearby prose supplies the continuation.
enum InlineStructuredCompletion {
    private static let number = #"[+\-−]?(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)(?:[eE][+\-]?[0-9]+)?"#
    private static let unit = #"(?:[ \t]|\\[,;:! ]|~)*(?:\\(?:mathrm|text|textrm|mathsf)\{[\p{L}0-9 ./⋅·^+\-]+\}|\\%|[\p{L}°%]+)?"#
    private static let body = number + unit
    // Keep an inline expression intact, including spaces in its unit.
    private static let term = #"(?:(?<![\\$])\$"# + body + #"\$(?!\$)|(?<!\\)\\\("# + body + #"\\\))"#
    private static let separator = #"(?:, +(?:(?:and|or) +)?| +(?:and|or|to) +)"#
    private static let acronymKey = #"[A-Z][A-Z0-9]{1,11}"#
    private static let acronym = #"\\[aA]c[slf]?p?\{"# + acronymKey + #"\}"#
    private static let list = term + "(?:" + separator + term + "){0,5}"
    private static let continuationPattern = try! NSRegularExpression(
        pattern: "(?:" + list + "|" + acronym + "|" + acronymKey + #")(?![\p{L}\p{N}\-])"#
    )
    private static let expression = try! NSRegularExpression(pattern: "^(?:" + term + "|" + acronym + ")")
    private static let acronymCommand = try! NSRegularExpression(pattern: "^" + acronym)
    private static let comment = try! NSRegularExpression(pattern: #"(?<!\\)(?:\\\\)*%"#)
    private static let writtenNumber = try! NSRegularExpression(
        pattern: #"\b(?:zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand|million|billion)\b(?! +(?:of|another)\b)(?:[ -]+[a-z]+)?"#,
        options: .caseInsensitive
    )

    static func continuation(before: String, after: String) -> String? {
        let currentLine = before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? ""
        guard withoutComment(currentLine) == currentLine else { return nil }
        let anchor = words(in: currentLine).suffix(8)
        guard anchor.count >= 2, currentLine.last?.isLetter == true || currentLine.last == " " else { return nil }
        // Most lines do not repeat the last two words. Narrow the search before parsing any TeX.
        let phrase = anchor.suffix(2).joined(separator: " ") + " "

        var best: (length: Int, insertion: String, nextWord: String)?
        var ambiguous = false
        let nearby = before.split(whereSeparator: \.isNewline) + after.split(whereSeparator: \.isNewline)
        for line in nearby {
            let source = String(withoutComment(line))
            var search = source.startIndex..<source.endIndex
            while let occurrence = source.range(of: phrase, options: .caseInsensitive, range: search) {
                search = occurrence.upperBound..<source.endIndex
                let context = words(in: source[..<occurrence.upperBound])
                let matched = zip(anchor.reversed(), context.reversed()).prefix { $0 == $1 }.count
                guard matched >= 2, matched >= (best?.length ?? 0),
                      let match = continuationPattern.firstMatch(in: source, options: .anchored, range: NSRange(search, in: source)),
                      let range = Range(match.range, in: source) else { continue }
                let insertion = String(source[range])
                let quantity = insertion.hasPrefix("$") || insertion.hasPrefix(#"\("#)
                if matched < 3, quantity { continue }
                let following = source[range.upperBound...]
                let nextWord = quantity || following.first != " " ? "" :
                    String(following.dropFirst().prefix(while: InlineWordCompletion.isWordCharacter))
                let validWord = nextWord.count <= 48 && nextWord.first?.isLetter == true && nextWord.last?.isLetter == true
                if matched > (best?.length ?? 0) {
                    best = (matched, insertion, validWord ? nextWord : "")
                    ambiguous = false
                } else if best?.insertion != insertion {
                    ambiguous = true
                } else if best?.nextWord != nextWord {
                    best?.nextWord = ""
                }
            }
        }
        guard !ambiguous, let best, !after.drop(while: \.isWhitespace).hasPrefix(best.insertion) else { return nil }
        let next = best.nextWord.isEmpty ? "" : " " + best.nextWord
        return (before.last == " " ? "" : " ") + best.insertion + next
    }

    static func formatAcronyms(in proposal: String, before: String, after: String, finishingWord: Bool) -> String {
        guard before.contains(#"\ac{"#) || after.contains(#"\ac{"#) else { return proposal }
        let nearby = (before.split(whereSeparator: \.isNewline) + after.split(whereSeparator: \.isNewline)).map(withoutComment).joined(separator: "\n")
        return proposal.split(separator: " ", omittingEmptySubsequences: false).enumerated().map { index, word in
            guard !(finishingWord && index == 0), (2...12).contains(word.count), word.first?.isUppercase == true,
                  word.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else { return String(word) }
            let macro = #"\ac{"# + word + "}"
            guard nearby.contains(macro) else { return String(word) }
            let prose = nearby.replacingOccurrences(of: macro, with: "")
            return prose.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(word) ? String(word) : macro
        }.joined(separator: " ")
    }

    static func knownAcronym(atStartOf answer: Substring, before: String, after: String) -> Substring? {
        guard answer.first == "\\" else { return nil }
        let source = String(answer.prefix(32))
        guard let match = acronymCommand.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) else { return nil }
        let macro = answer.prefix(match.range.length)
        let nearby = before.split(whereSeparator: \.isNewline) + after.split(whereSeparator: \.isNewline)
        return nearby.contains(where: { withoutComment($0).contains(macro) }) ? macro : nil
    }

    static func usesSupportedNumbers(in prose: Substring, before: String, after: String) -> Bool {
        let text = String(prose)
        let matches = writtenNumber.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.allSatisfy { match in
            guard let range = Range(match.range, in: text) else { return false }
            let phrase = String(text[range])
            return before.range(of: phrase, options: .caseInsensitive) != nil ||
                after.range(of: phrase, options: .caseInsensitive) != nil
        }
    }

    static func acceptanceEnd(in proposal: String) -> String.Index {
        let start = proposal.firstIndex(where: { $0 != " " }) ?? proposal.endIndex
        let candidate = String(proposal[start...])
        if candidate.first == "$" || candidate.first == "\\",
           let match = expression.firstMatch(in: candidate, range: NSRange(candidate.startIndex..., in: candidate)),
           let end = proposal.utf16.index(start, offsetBy: match.range.length, limitedBy: proposal.utf16.endIndex) {
            return end < proposal.endIndex && proposal[end] == "," ? proposal.index(after: end) : end
        }
        return proposal[start...].prefix(while: { $0 != " " }).endIndex
    }

    private static func words(in text: some StringProtocol) -> [String] {
        // A clause boundary prevents a match from borrowing unrelated preceding facts.
        let clause = text.split(omittingEmptySubsequences: false) { ".!?;。！？".contains($0) }.last ?? ""
        return clause.split { !InlineWordCompletion.isWordCharacter($0) }.map { $0.lowercased() }
    }

    private static func withoutComment(_ line: Substring) -> Substring {
        guard line.contains("%") else { return line }
        let source = String(line)
        guard let match = comment.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
              let range = Range(match.range, in: line) else { return line }
        return line[..<range.lowerBound]
    }
}
