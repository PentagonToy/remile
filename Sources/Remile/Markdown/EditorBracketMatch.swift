import Foundation

struct EditorBracketMatch: Equatable {
    let bracket: Int
    let mate: Int?

    private static let pairs: [unichar: unichar] = [40: 41, 91: 93, 123: 125]
    private static let tokens = try! NSRegularExpression(
        pattern: #"\\(begin|end)\{(verbatim\*?|Verbatim|lstlisting|minted|comment)\}|\\verb\*?([^a-zA-Z\s])[^\r\n]*?(?:\3|(?=[\r\n]|$))|\\[^\r\n]|%[^\r\n]*|[()\[\]{}]"#
    )
    private static let distance = 4_096

    static func find(in text: NSString, at caret: Int) -> Self? {
        guard caret >= 0, caret <= text.length else { return nil }
        let adjacent = [caret - 1, caret].filter { offset in
            guard offset >= 0, offset < text.length else { return false }
            let unit = text.character(at: offset)
            return pairs[unit] != nil || pairs.values.contains(unit)
        }
        guard !adjacent.isEmpty else { return nil }

        let lower = max(0, caret - distance)
        let upper = min(text.length, caret + distance)
        let first = lower == 0 ? 0 : NSMaxRange(text.lineRange(for: NSRange(location: lower - 1, length: 1)))
        guard first <= adjacent[0] else { return nil }
        let local = text.substring(with: NSRange(location: first, length: upper - first))
        let fragment = local as NSString
        var literal: String?
        var brackets: [(offset: Int, unit: unichar)] = []
        tokens.enumerateMatches(in: local, range: NSRange(location: 0, length: fragment.length)) { match, _, _ in
            guard let match else { return }
            if match.range(at: 1).location != NSNotFound {
                let environment = fragment.substring(with: match.range(at: 2))
                let opening = fragment.substring(with: match.range(at: 1)) == "begin"
                if opening, literal == nil { literal = environment }
                if !opening, literal == environment { literal = nil }
            } else if literal == nil, match.range.length == 1 {
                let unit = fragment.character(at: match.range.location)
                if pairs[unit] != nil || pairs.values.contains(unit) {
                    brackets.append((first + match.range.location, unit))
                }
            }
        }

        guard let index = brackets.firstIndex(where: { adjacent.contains($0.offset) }) else { return nil }
        let target = brackets[index]
        let forward = pairs[target.unit] != nil
        guard let partner = pairs[target.unit] ?? pairs.first(where: { $0.value == target.unit })?.key else { return nil }
        let direction = forward ? 1 : -1
        var depth = 1
        for position in stride(from: index + direction, to: forward ? brackets.count : -1, by: direction) {
            let item = brackets[position]
            if item.unit == target.unit { depth += 1 }
            if item.unit == partner { depth -= 1 }
            if depth == 0 { return Self(bracket: target.offset, mate: item.offset) }
        }
        // An unscanned portion of the file may still contain the partner.
        guard forward ? upper == text.length : first == 0 else { return nil }
        return Self(bracket: target.offset, mate: nil)
    }
}
