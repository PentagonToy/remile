import Foundation

enum TeXCommandRanking {
    private static let common: [String: Int] = [
        #"\begin"#: 12, #"\end"#: 12, #"\cite"#: 12, #"\ref"#: 12, #"\section"#: 12,
        #"\caption"#: 10, #"\label"#: 10, #"\includegraphics"#: 10, #"\item"#: 10,
        #"\centering"#: 9, #"\subsection"#: 9, #"\textbf"#: 9, #"\frac"#: 9,
        #"\chapter"#: 8, #"\emph"#: 8, #"\sqrt"#: 8, #"\sum"#: 8,
        #"\color"#: 7, #"\footnote"#: 7, #"\textit"#: 7,
        #"\cdot"#: 6, #"\circ"#: 6, #"\eqref"#: 6, #"\usepackage"#: 6,
        #"\citep"#: 5, #"\citet"#: 5, #"\ce"#: 5, #"\textcolor"#: 5
    ]

    static func nearbyUsage(in source: NSString, excluding command: NSRange) -> [String: Int] {
        let start = max(0, command.location - 8_000)
        let end = min(source.length, NSMaxRange(command) + 8_000)
        let sample = source.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        let typed = NSRange(location: command.location - sample.location, length: command.length)
        guard let commands = try? TeXSourceTools.commands(source.substring(with: sample), allowIncompleteLiteral: true) else { return [:] }
        var counts: [String: Int] = [:]
        for item in commands where NSIntersectionRange(item.range, typed).length == 0 {
            counts["\\" + item.name, default: 0] += 1
        }
        return counts
    }

    static func weight(_ name: Substring, nearby: [String: Int]) -> Int {
        let key = String(name)
        let repeatedUses = min(4, max(0, nearby[key, default: 0] - 1))
        return common[key, default: 0] + repeatedUses * 3
    }
}
