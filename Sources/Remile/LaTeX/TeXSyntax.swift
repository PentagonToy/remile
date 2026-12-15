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
        let externalEdit: NSColor
    }

    var palette: Palette { self == .paper ? Self.paperPalette : Self.adaptivePalette }

    private static let lightPalette = Palette(
        background: RemileStyle.canvas(dark: false), ink: RemileStyle.text(dark: false),
        command: NSColor(srgbRed: 0.13, green: 0.34, blue: 0.62, alpha: 1),
        comment: NSColor(srgbRed: 0.20, green: 0.39, blue: 0.29, alpha: 1),
        punctuation: NSColor(srgbRed: 0.55, green: 0.28, blue: 0.06, alpha: 1),
        externalEdit: NSColor(srgbRed: 0.49, green: 0.20, blue: 0.54, alpha: 1)
    )

    private static let paperPalette = Palette(
        background: RemileStyle.paper, ink: lightPalette.ink, command: lightPalette.command,
        comment: lightPalette.comment, punctuation: lightPalette.punctuation, externalEdit: lightPalette.externalEdit
    )

    private static let adaptivePalette: Palette = {
        let dark = Palette(
            background: RemileStyle.canvas(dark: true), ink: RemileStyle.text(dark: true),
            command: NSColor(srgbRed: 0.62, green: 0.75, blue: 0.96, alpha: 1),
            comment: RemileStyle.sage, punctuation: RemileStyle.amber, externalEdit: .systemPurple
        )
        func adaptive(_ key: KeyPath<Palette, NSColor>) -> NSColor {
            NSColor(name: nil) { appearance in
                (appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : lightPalette)[keyPath: key]
            }
        }
        return Palette(background: adaptive(\.background), ink: adaptive(\.ink), command: adaptive(\.command),
                       comment: adaptive(\.comment), punctuation: adaptive(\.punctuation), externalEdit: adaptive(\.externalEdit))
    }()

}

enum TeXSyntax {
    enum Kind { case command, punctuation, comment }
    struct Token { let range: NSRange; let kind: Kind }
    private static let rules: [(NSRegularExpression, Kind)] = [
        (#"\\(?:[a-zA-Z@]+|[^a-zA-Z\s])"#, .command),
        (#"[{}\[\]$&_^]"#, .punctuation),
        (#"(?m)(?<!\\)(?:\\\\)*(%[^\n]*)"#, .comment)
    ].compactMap { pattern, kind in (try? NSRegularExpression(pattern: pattern)).map { ($0, kind) } }
    static func tokens(_ source: String, range: NSRange) -> [Token] {
        rules.flatMap { regex, kind in regex.matches(in: source, range: range).map { Token(range: kind == .comment ? $0.range(at: 1) : $0.range, kind: kind) } }
    }
}
