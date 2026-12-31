import Foundation

/// Explicit, local TeX completion. Source offsets use the editor's UTF-16 coordinates.
enum MathCompletion {
    struct Context { let range: NSRange; let prefix: String }
    // Keep established suggestions near the top when only one letter was typed.
    private static let preferredNames = Set([
        "alpha", "beta", "gamma", "eta", "kappa", "xi", "upsilon", "chi", "psi", "zeta", "delta", "epsilon", "varepsilon", "theta", "lambda", "mu", "nu", "pi", "rho", "sigma", "tau", "phi", "omega",
        "Gamma", "Delta", "Theta", "Lambda", "Sigma", "Phi", "Omega", "partial", "nabla", "infty", "cdot", "times", "div", "leq", "geq", "neq", "approx", "sum", "prod", "int", "lim",
        "sin", "cos", "tan", "log", "ln", "exp", "min", "max", "sup", "inf", "det", "forall", "exists", "in", "notin", "subset", "subseteq", "cup", "cap", "rightarrow", "leftarrow", "uparrow", "downarrow", "Rightarrow", "leftrightarrow", "underline", "mathbb", "mathcal", "mathsf", "operatorname", "boldsymbol", "frac", "sqrt", "text", "mathrm", "mathbf",
        "mapsto", "longmapsto", "longrightarrow", "dots", "boxed", "overset",
        "underset", "substack", "overbrace", "underbrace",
        "overrightarrow", "overleftarrow", "overleftrightarrow", "pmod", "bmod",
        "displaystyle", "textstyle", "nexists", "nRightarrow",
        "cancel", "bcancel", "xcancel",
        "iint", "iiint", "oint", "oiint", "oiiint", "textbf", "textit",
        "cfrac", "nless", "ngtr", "nleq", "ngeq", "ncong", "nsim",
        "rightleftharpoons",
        "hphantom", "vphantom", "mathstrut", "llbracket", "rrbracket", "biguplus", "bigodot",
        "smash", "leftharpoonup", "leftharpoondown", "rightharpoonup", "rightharpoondown",
        "twoheadrightarrow", "twoheadleftarrow", "rightleftarrows", "multimap", "approxeq", "boxplus", "boxtimes",
    ])
    static let commands = MathMarkup.completionTemplates.sorted()
    static let additionalCommands = Set(commands.filter { template in
        let name = template.dropFirst().prefix { $0 != "{" }
        return !preferredNames.contains(String(name))
    })

    static func context(_ source: String, selection: NSRange) -> Context? {
        let value = source as NSString
        // Explicit invocation remains bounded even for an unusually large source document.
        guard selection.length == 0, selection.location > 0, selection.location <= value.length, selection.location <= 200_000 else { return nil }
        if selection.location < value.length, letter(value.character(at: selection.location)) || value.character(at: selection.location) == 123 { return nil }
        let units = Array(value.substring(to: selection.location).utf16)
        var start = units.count
        while start > 0, letter(units[start - 1]) { start -= 1 }
        guard start > 0, units[start - 1] == 92 else { return nil }
        start -= 1
        // A command after an escaped backslash is not a command to replace.
        var slash = start
        while slash > 0, units[slash - 1] == 92 { slash -= 1 }
        guard (start - slash).isMultiple(of: 2), insideMath(Array(units[...start])) else { return nil }
        let range = NSRange(location: start, length: units.count - start)
        return Context(range: range, prefix: value.substring(with: range))
    }

    static func suggestions(_ context: Context) -> [String] {
        Array(commands.filter { $0.hasPrefix(context.prefix) && $0 != context.prefix }.prefix(12))
    }

    static func previewTemplate(_ command: String) -> String? {
        guard command.contains("{}"), commands.contains(command) else { return nil }
        return command.replacingOccurrences(of: "{}", with: "{□}")
    }

    static func insertionSelection(_ command: String, location: Int) -> NSRange {
        let value = command as NSString
        let placeholder = value.range(of: "{}")
        let offset = placeholder.location == NSNotFound ? value.length : placeholder.location + 1
        return NSRange(location: location + offset, length: 0)
    }

    private static func letter(_ value: UInt16) -> Bool { (65...90).contains(value) || (97...122).contains(value) }

    enum Region { case prose, maths, literal }

    /// Keep the state at the start of the active line. Text storage invalidates
    /// it on edits before that line, including Undo and document replacement.
    struct Scanner {
        private var offset = 0
        private var state = State()

        mutating func invalidate(from location: Int) {
            if location < offset { self = Scanner() }
        }

        mutating func region(in text: NSString, caret: Int) -> Region {
            guard caret >= 0, caret <= text.length else { return .literal }
            let start = text.lineRange(for: NSRange(location: caret, length: 0)).location
            invalidate(from: start)
            if start > offset {
                let previous = text.substring(with: NSRange(location: offset, length: start - offset))
                state.scan(Array(previous.utf16))
                offset = start
            }
            let line = text.substring(with: NSRange(location: start, length: caret - start))
            var current = state
            current.scan(Array(line.utf16))
            if current.math != nil { return .maths }
            if current.fence != nil || current.codeRun > 0 || line.hasPrefix("    ") || line.hasPrefix("\t") { return .literal }
            if let link = line.range(of: "[[", options: .backwards), !line[link.upperBound...].contains("]]") { return .literal }
            if let link = line.range(of: "](", options: .backwards), !line[link.upperBound...].contains(")") { return .literal }
            return .prose
        }
    }

    static func insideMath(_ units: [UInt16]) -> Bool {
        var state = State()
        state.scan(units)
        return state.math != nil
    }

    private struct State {
        enum Delimiter: Equatable { case inlineDollar, displayDollar, paren, bracket, environment(String) }
        var math: Delimiter?, fence: (UInt16, Int)?, codeRun = 0

        mutating func scan(_ units: [UInt16]) {
            var index = 0, lineStart = true
            let beginPrefix: [UInt16] = [92, 98, 101, 103, 105, 110, 123]
            let endPrefix: [UInt16] = [92, 101, 110, 100, 123]
            while index < units.count {
                let current = units[index], next: UInt16? = index + 1 < units.count ? units[index + 1] : nil
                if lineStart, math == nil, codeRun == 0 {
                    var marker = index
                    while marker < units.count, units[marker] == 32, marker - index < 4 { marker += 1 }
                    if marker - index <= 3, marker < units.count, units[marker] == 96 || units[marker] == 126 {
                        var end = marker
                        while end < units.count, units[end] == units[marker] { end += 1 }
                        let count = end - marker
                        if count >= 3 {
                            if let existing = fence {
                                if existing.0 == units[marker], count >= existing.1 {
                                    var trailing = end
                                    while trailing < units.count, units[trailing] == 32 || units[trailing] == 9 { trailing += 1 }
                                    if trailing == units.count || units[trailing] == 10 || units[trailing] == 13 { fence = nil }
                                }
                            } else { fence = (units[marker], count) }
                            while end < units.count, units[end] != 10 { end += 1 }
                            index = end; lineStart = false; continue
                        }
                    }
                    if marker - index == 4, fence == nil {
                        while index < units.count, units[index] != 10 { index += 1 }
                        lineStart = false; continue
                    }
                }
                if current == 10 || current == 13 {
                    if math == .inlineDollar { math = nil }
                    lineStart = true; index += 1; continue
                }
                lineStart = false
                if fence != nil { index += 1; continue }
                if current == 96, math == nil {
                    var end = index
                    while end < units.count, units[end] == 96 { end += 1 }
                    let count = end - index
                    if codeRun == 0 { codeRun = count } else if count == codeRun { codeRun = 0 }
                    index = end; continue
                }
                if codeRun > 0 { index += 1; continue }
                if current == 92, let next {
                    if math == nil, next == 98, units[index...].starts(with: beginPrefix) {
                        let start = index + beginPrefix.count
                        if let close = units[start..<min(units.count, start + 24)].firstIndex(of: 125) {
                            let name = String(decoding: units[start..<close], as: UTF16.self)
                            if MathMarkup.displayEnvironments.contains(name) {
                                math = .environment(name); index = close + 1; continue
                            }
                        }
                    } else if case .environment(let name) = math, next == 101, units[index...].starts(with: endPrefix) {
                        let closing = Array((name + "}").utf16), start = index + endPrefix.count
                        if units[start...].starts(with: closing) {
                            math = nil; index = start + closing.count; continue
                        }
                    }
                    if math == nil, next == 40 { math = .paren }
                    else if math == nil, next == 91 { math = .bracket }
                    else if math == .paren, next == 41 { math = nil }
                    else if math == .bracket, next == 93 { math = nil }
                    index += 2; continue
                }
                if current == 36 {
                    let display = next == 36
                    if math == .inlineDollar, !display { math = nil }
                    else if math == .displayDollar, display { math = nil }
                    else if math == nil {
                        if display { math = .displayDollar }
                        else if let next, next != 32, next != 9, !(48...57).contains(next) { math = .inlineDollar }
                    }
                    index += display ? 2 : 1; continue
                }
                index += 1
            }
        }
    }
}
