import AppKit

/// The default follows the app appearance. Paper keeps a warm light background.
enum TeXEditorTheme: String, CaseIterable {
    case remile = "remile.", paper = "Paper"
    var title: String { self == .remile ? "Default" : "Paper" }
    struct Palette {
        let background: NSColor
        let ink: NSColor
        let command: NSColor
        let comment: NSColor
        let punctuation: NSColor
        let reference: NSColor
        let externalEdit: NSColor
    }

    func palette(for theme: WorkspaceVisualTheme) -> Palette {
        if self == .paper { return Self.paperPalette }
        if theme == .print { return Self.printPalette }
        return theme == .pop ? Self.popPalette : Self.adaptivePalette
    }

    private static let printPalette = Palette(
        background: RemileStyle.adaptiveNSColor(RemilePalette.printCanvas),
        ink: RemileStyle.adaptiveNSColor(RemilePalette.printInk),
        command: RemileStyle.adaptiveNSColor(RemilePalette.printAccent),
        comment: RemileStyle.adaptiveNSColor(RemilePalette.success),
        punctuation: RemileStyle.adaptiveNSColor(RemilePalette.printSecondary),
        reference: RemileStyle.adaptiveNSColor(RemilePalette.popCodeReference),
        externalEdit: RemileStyle.adaptiveNSColor(RemilePalette.popCodeExternalEdit)
    )

    private static let popPalette = Palette(
        background: RemileStyle.adaptiveNSColor(RemilePalette.popCanvas),
        ink: RemileStyle.adaptiveNSColor(RemilePalette.popInk),
        command: RemileStyle.adaptiveNSColor(RemilePalette.popCodeCommand),
        comment: RemileStyle.adaptiveNSColor(RemilePalette.popCodeComment),
        punctuation: RemileStyle.adaptiveNSColor(RemilePalette.popSecondaryInk),
        reference: RemileStyle.adaptiveNSColor(RemilePalette.popCodeReference),
        externalEdit: RemileStyle.adaptiveNSColor(RemilePalette.popCodeExternalEdit)
    )

    private static let lightPalette = Palette(
        background: RemileStyle.canvas(dark: false), ink: RemileStyle.text(dark: false),
        command: RemileStyle.brass(dark: false),
        comment: NSColor(srgbRed: 0.20, green: 0.39, blue: 0.29, alpha: 1),
        punctuation: RemileStyle.secondaryText(dark: false), reference: RemileStyle.sourceTarget(dark: false),
        externalEdit: NSColor(srgbRed: 0.49, green: 0.20, blue: 0.54, alpha: 1)
    )

    private static let paperPalette = Palette(
        background: RemileStyle.paper, ink: lightPalette.ink, command: lightPalette.command,
        comment: lightPalette.comment, punctuation: lightPalette.punctuation, reference: lightPalette.reference,
        externalEdit: lightPalette.externalEdit
    )

    private static let adaptivePalette: Palette = {
        let dark = Palette(
            background: RemileStyle.canvas(dark: true), ink: RemileStyle.text(dark: true),
            command: RemileStyle.amber,
            comment: RemileStyle.sage, punctuation: RemileStyle.secondaryText(dark: true),
            reference: RemileStyle.sourceTarget(dark: true), externalEdit: .systemPurple
        )
        func adaptive(_ key: KeyPath<Palette, NSColor>) -> NSColor {
            NSColor(name: nil) { appearance in
                (appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : lightPalette)[keyPath: key]
            }
        }
        return Palette(background: adaptive(\.background), ink: adaptive(\.ink), command: adaptive(\.command),
                       comment: adaptive(\.comment), punctuation: adaptive(\.punctuation),
                       reference: adaptive(\.reference), externalEdit: adaptive(\.externalEdit))
    }()

}

enum TeXSyntax {
    enum Kind { case command, punctuation, reference, comment }
    struct Token { let range: NSRange; let kind: Kind }
    private static let rules: [(NSRegularExpression, Kind)] = [
        (#"\\(?:[a-zA-Z@]+|[^a-zA-Z\s])"#, .command),
        (#"[{}\[\]$&_^]"#, .punctuation),
        (#"(?m)(?<!\\)(?:\\\\)*(%[^\n]*)"#, .comment)
    ].compactMap { pattern, kind in (try? NSRegularExpression(pattern: pattern)).map { ($0, kind) } }
    private static let referenceCommands = Set(TeXSourceTools.citationCommands + TeXSourceTools.crossReferenceCommands + ["label"])

    static func tokens(_ source: String, range: NSRange) -> [Token] {
        let text = source as NSString
        var tokens = rules.flatMap { regex, kind in
            regex.matches(in: source, range: range).map { match in
                let span = kind == .comment ? match.range(at: 1) : match.range
                if kind == .command, span.length == 2, [40, 41, 91, 93].contains(text.character(at: span.location + 1)) {
                    return Token(range: span, kind: .punctuation)
                }
                return Token(range: span, kind: kind)
            }
        }
        // Colour only literal targets. Group punctuation and comments keep their own styles.
        // The editor supplies its bounded viewport slice, not the whole manuscript.
        if source.contains("{"), let commands = try? TeXSourceTools.commands(source, allowIncompleteLiteral: true) {
            for command in commands where referenceCommands.contains(command.name) && NSIntersectionRange(command.range, range).length > 0 {
                for key in literalTargets(in: text, after: NSMaxRange(command.range)) {
                    let visible = NSIntersectionRange(key, range)
                    if visible.length > 0 { tokens.append(Token(range: visible, kind: .reference)) }
                }
            }
        }
        return tokens
    }

    private static func literalTargets(in text: NSString, after command: Int) -> [NSRange] {
        var start = TeXSourceTools.skipSpace(text, command)
        if start < text.length, text.character(at: start) == 42 {
            start = TeXSourceTools.skipSpace(text, start + 1)
        }
        while start < text.length, text.character(at: start) == 91 {
            guard let option = try? TeXSourceTools.argument(text, from: start, opening: 91, closing: 93) else { return [] }
            start = TeXSourceTools.skipSpace(text, option.end)
        }
        guard let argument = try? TeXSourceTools.argument(text, from: start) else { return [] }
        let end = argument.end - 1
        var cursor = TeXSourceTools.skipSpace(text, start + 1)
        var keys: [NSRange] = []
        while cursor < end {
            let first = cursor
            while cursor < end, ![9, 10, 13, 32, 37, 44, 92, 123, 125].contains(text.character(at: cursor)) { cursor += 1 }
            guard cursor > first else { return [] }
            if cursor - first != 1 || text.character(at: first) != 42 {
                keys.append(NSRange(location: first, length: cursor - first))
            }
            cursor = TeXSourceTools.skipSpace(text, cursor)
            if cursor == end { break }
            guard cursor < end, text.character(at: cursor) == 44 else { return [] }
            cursor = TeXSourceTools.skipSpace(text, cursor + 1)
        }
        return keys
    }
}
