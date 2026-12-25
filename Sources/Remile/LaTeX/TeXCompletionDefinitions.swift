import Foundation

/// Read declarations without running the surrounding TeX or inferring expansion-time definitions.
struct TeXCompletionDefinitions {
    let commands: [String]
    let environments: [String]
    let dependencies: [String]

    private static let comments = try! NSRegularExpression(pattern: #"(?m)((?<!\\)(?:\\\\)*)%[^\r\n]*"#)
    private static let definitions = try! NSRegularExpression(pattern: #"""
        (?x)(?<!\\)\\(?:
            (?:newcommand|renewcommand|providecommand|DeclareRobustCommand|DeclareMathOperator)\*?\s*
                (?:\{\s*\\([A-Za-z@:_]+)\s*\}|\\([A-Za-z@:_]+)(?![A-Za-z@:_]))\s*
                (?:\[\s*([0-9])\s*\])?\s*(\[)?
            | (?:New|Renew|Provide|Declare)DocumentCommand\s*
                (?:\{\s*\\([A-Za-z@:_]+)\s*\}|\\([A-Za-z@:_]+)(?![A-Za-z@:_]))\s*(?=\{)
            | [egx]?def\s*\\([A-Za-z@:_]+)(?![A-Za-z@:_])([^{}\r\n]*)(?=\{)
        )
        """#)
    private static let environment = try! NSRegularExpression(
        pattern: #"(?<!\\)\\(?:newenvironment|renewenvironment|(?:New|Renew|Provide|Declare)DocumentEnvironment)\*?\s*\{([A-Za-z][A-Za-z0-9@:_*-]*)\}"#
    )
    private static let positional = try! NSRegularExpression(pattern: #"^(?:\x23[1-9])*$"#)
    private static let literalInput = try! NSRegularExpression(
        pattern: #"(?<!\\)\\input\s*\{\s*([A-Za-z0-9][A-Za-z0-9_.-]{0,88}\.tex)\s*\}"#
    )

    static func uncommented(_ source: String) -> String {
        comments.stringByReplacingMatches(in: source, range: NSRange(source.startIndex..., in: source), withTemplate: "$1")
    }

    init(_ source: String, publicOnly: Bool = false) {
        let text = source as NSString
        let range = NSRange(location: 0, length: text.length)
        func value(_ match: NSTextCheckingResult, _ index: Int) -> String? {
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : text.substring(with: range)
        }
        func isPublic(_ name: String) -> Bool { !publicOnly || !name.contains(where: { "@:_".contains($0) }) }
        var commands: [String] = []
        Self.definitions.enumerateMatches(in: source, range: range) { match, _, stop in
            guard !Task.isCancelled, commands.count < 1500 else { stop.pointee = true; return }
            guard let match else { return }
            let name: String
            let required: Int
            if let classic = value(match, 1) ?? value(match, 2) {
                name = classic
                let total = value(match, 3).flatMap(Int.init) ?? 0
                required = max(0, total - (value(match, 4) == nil ? 0 : 1))
            } else if let modern = value(match, 5) ?? value(match, 6) {
                name = modern
                let arguments = try? TeXSourceTools.argument(text, from: NSMaxRange(match.range))
                required = arguments.flatMap { Self.mandatoryArguments($0.text) } ?? 0
            } else if let primitive = value(match, 7), let parameters = value(match, 8) {
                name = primitive
                let placeholders = parameters.trimmingCharacters(in: .whitespaces)
                required = Self.positional.firstMatch(in: placeholders, range: NSRange(placeholders.startIndex..., in: placeholders)) == nil
                    ? 0 : placeholders.count / 2
            } else { return }
            guard isPublic(name) else { return }
            commands.append("\\" + name + String(repeating: "{}", count: min(9, required)))
        }
        self.commands = commands
        environments = Self.environment.matches(in: source, range: range).prefix(256).compactMap {
            let name = text.substring(with: $0.range(at: 1))
            return isPublic(name) ? name : nil
        }
        let includes = publicOnly ? Self.literalInput.matches(in: source, range: range).prefix(48).map {
            text.substring(with: $0.range(at: 1))
        } : []
        dependencies = (TeXEnvironment.declaredFiles(in: source) + includes).sorted()
    }

    private static func mandatoryArguments(_ specification: String) -> Int? {
        let text = specification as NSString
        var index = 0, count = 0
        while index < text.length {
            let token = text.character(at: index)
            index += 1
            switch token {
            case 109: count += 1 // m
            case 79, 62: // O{default}, >{processor}
                guard let group = try? TeXSourceTools.argument(text, from: index) else { return nil }
                index = group.end
            case 111, 115, 33, 43, 9, 10, 13, 32: break // o, s, !, + and whitespace
            default: return nil
            }
        }
        return count
    }
}
