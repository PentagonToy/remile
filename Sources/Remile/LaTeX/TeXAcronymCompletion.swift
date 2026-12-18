import Foundation

enum TeXAcronymCompletion {
    struct Definition {
        let key: String
        let short: String
        let long: String
        let plural: String
        let glossary: Bool

        func commands(for word: String, capitalised: Bool) -> [String] {
            let isPlural = plural == word && short != word && key != word
            guard isPlural || short == word || key == word else { return [] }
            let command = glossary ? (isPlural ? "glspl" : "gls") : (isPlural ? "acp" : "ac")
            let capital = command.prefix(1).uppercased() + command.dropFirst()
            return (capitalised ? [capital, command] : [command, capital]).map { "\\\($0){\(key)}" }
        }
    }

    struct Index {
        var definitions: [Definition] = []
        var imports: [String] = []
    }

    private static let relevant = try! NSRegularExpression(
        pattern: #"\\(?:acro|newacro|acroplural|newacroplural|DeclareAcronym|newacronym|newabbreviation|input|include|subfile|usepackage|RequirePackage|documentclass)\b"#
    )
    private static let wordEnd = try! NSRegularExpression(pattern: #"[\p{L}\p{M}\p{N}_-]+$"#)
    private static let wordStart = try! NSRegularExpression(pattern: #"^[\p{L}\p{M}\p{N}_-]"#)
    private static let paragraphBreak = try! NSRegularExpression(pattern: #"(?:\r?\n)[ \t]*\r?\n[ \t\r\n]*$"#)
    private static let documentStart = try! NSRegularExpression(pattern: #"\\begin\s*\{document\}\s*$"#)

    static func word(in text: NSString, cursor: Int, line: String) -> (String, NSRange)? {
        let lineLength = line.utf16.count
        guard let match = wordEnd.firstMatch(in: line, range: NSRange(location: 0, length: lineLength)),
              match.range.length >= 2 else { return nil }
        let range = NSRange(location: cursor - match.range.length, length: match.range.length)
        guard range.location == 0 || text.character(at: range.location - 1) != 92 else { return nil }
        let word = text.substring(with: range)
        guard word.unicodeScalars.contains(where: CharacterSet.uppercaseLetters.contains) else { return nil }
        if cursor < text.length {
            let end = NSMaxRange(text.rangeOfComposedCharacterSequence(at: cursor))
            let next = text.substring(with: NSRange(location: cursor, length: end - cursor))
            guard wordStart.firstMatch(in: next, range: NSRange(location: 0, length: next.utf16.count)) == nil else { return nil }
        }
        return (word, range)
    }

    static func startsSentence(_ text: NSString, at location: Int) -> Bool {
        let start = max(0, location - 300)
        let prefix = text.substring(with: NSRange(location: start, length: location - start))
        let range = NSRange(location: 0, length: prefix.utf16.count)
        if paragraphBreak.firstMatch(in: prefix, range: range) != nil ||
            documentStart.firstMatch(in: prefix, range: range) != nil { return true }
        let previous = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if previous.isEmpty { return start == 0 }
        guard prefix.last?.isWhitespace == true else { return false }
        let sentence = previous.reversed().drop(while: { "\"’”')]}".contains($0) })
        guard let punctuation = sentence.first else { return false }
        if punctuation == "?" || punctuation == "!" { return true }
        guard punctuation == "." else { return false }
        let lastWord = String(sentence.dropFirst().prefix(while: \.isLetter).reversed()).lowercased()
        return lastWord.count > 1 && !["dr", "fig", "eq", "vs", "al", "etc", "mr", "ms", "prof"].contains(lastWord)
    }

    static func index(_ source: String) -> Index {
        let text = source as NSString
        guard relevant.firstMatch(in: source, range: NSRange(location: 0, length: text.length)) != nil,
              let commands = try? TeXSourceTools.commands(source) else { return Index() }
        var result = Index(), plurals: [String: String] = [:]
        for command in commands {
            guard !Task.isCancelled else { break }
            var offset = NSMaxRange(command.range)
            func argument(optional: Bool = false) -> String? {
                guard let value = try? TeXSourceTools.argument(text, from: offset,
                    opening: optional ? 91 : 123, closing: optional ? 93 : 125) else { return nil }
                offset = value.end
                return value.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            switch command.name {
            case "input", "include", "subfile":
                if let path = argument() { result.imports.append(path) }
            case "usepackage", "RequirePackage", "documentclass":
                _ = argument(optional: true)
                let suffix = command.name == "documentclass" ? ".cls" : ".sty"
                if let names = argument() {
                    result.imports.append(contentsOf: names.split(separator: ",").map {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines) + suffix
                    })
                }
            case "acro", "newacro":
                guard let key = argument(), validKey(key) else { continue }
                let short = argument(optional: true) ?? key
                guard let long = argument() else { continue }
                result.definitions.append(.init(key: key, short: short, long: long, plural: short + "s", glossary: false))
            case "acroplural", "newacroplural":
                guard let key = argument(), validKey(key) else { continue }
                let short = argument(optional: true) ?? key + "s"
                if argument() != nil { plurals[key] = short }
            case "DeclareAcronym":
                guard let key = argument(), validKey(key), let fields = argument().map(properties),
                      let short = fields["short"], let long = fields["long"] else { continue }
                let plural = fields["short-plural-form"] ?? short + (fields["short-plural"] ?? "s")
                result.definitions.append(.init(key: key, short: short, long: long, plural: plural, glossary: false))
            case "newacronym", "newabbreviation":
                let fields = argument(optional: true).map(properties) ?? [:]
                guard let key = argument(), validKey(key), let short = argument(), let long = argument() else { continue }
                let plural = fields["shortplural"] ?? short + "s"
                result.definitions.append(.init(key: key, short: short, long: long, plural: plural, glossary: true))
            default: break
            }
        }
        result.definitions = result.definitions.map { definition in
            guard !definition.glossary, let plural = plurals[definition.key] else { return definition }
            return .init(key: definition.key, short: definition.short, long: definition.long,
                         plural: plural, glossary: false)
        }
        return result
    }

    private static func validKey(_ key: String) -> Bool {
        !key.isEmpty && key.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || "_:-./+".unicodeScalars.contains($0)
        }
    }

    private static func properties(_ input: String) -> [String: String] {
        let text = input as NSString
        var fields: [String: String] = [:]
        var start = 0, cursor = 0
        while cursor <= text.length {
            if cursor == text.length || text.character(at: cursor) == 44 {
                let field = text.substring(with: NSRange(location: start, length: cursor - start))
                let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2 {
                    let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                    let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                    let group = try? TeXSourceTools.argument(value as NSString, from: 0)
                    fields[key] = group?.end == value.utf16.count ? group?.text : value
                }
                start = cursor + 1
            } else if text.character(at: cursor) == 123,
                      let group = try? TeXSourceTools.argument(text, from: cursor) {
                cursor = group.end
                continue
            } else if text.character(at: cursor) == 92 {
                cursor += 1
            }
            cursor += 1
        }
        return fields
    }
}
