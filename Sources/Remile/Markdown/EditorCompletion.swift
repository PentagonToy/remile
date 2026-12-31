import AppKit
import WebKit

/// Local, deterministic completion shared by Markdown mathematics and TeX projects.
enum EditorCompletion {
    struct Item: Equatable {
        struct Citation: Equatable {
            let metadata: String
            let fullMetadata: String
            let key: String
            let source: String
            let appends: Bool
        }
        let label: String
        let insertion: String
        var caret: Int? = nil
        var referenceID: UUID? = nil
        var detail: String? = nil
        var continuesCitation = false
        var citation: Citation?
    }
    struct Context {
        let range: NSRange
        let items: [Item]
        var inMath: Bool? = nil
        var dismissOnTyping = false
        var citationQuery: String?

        func exactArgumentCommand(in source: String) -> Item? {
            let typed = (source as NSString).substring(with: range)
            guard typed.hasPrefix("\\") else { return nil }
            return items.first { $0.citation == nil && $0.label.contains("{}") && EditorCompletion.commandName($0.label) == typed }
        }
    }
    static let environments = ["align", "align*", "aligned", "equation", "equation*", "gather", "gather*", "itemize", "enumerate", "description", "figure", "table", "tabular", "cases", "matrix", "pmatrix", "bmatrix", "split", "document", "abstract"]
    private static let documentCommands = ["item ", "includegraphics{}", "includesvg{}", "section{}", "subsection{}", "subsubsection{}", "chapter{}", "part{}", "paragraph{}", "caption{}", "label{}", "ref{}", "eqref{}", "autoref{}", "cref{}", "pageref{}", "cite{}", "citep{}", "citet{}", "parencite{}", "textcite{}", "texttt{}", "emph{}", "input{}", "include{}", "subfile{}", "usepackage{}", "documentclass{}", "bibliography{}", "bibliographystyle{}", "addbibresource{}", "printbibliography", "newcommand{}{}", "renewcommand{}{}", "newenvironment{}{}{}", "DeclareMathOperator{}{}", "title{}", "author{}", "date{}", "maketitle", "tableofcontents", "footnote{}", "url{}", "href{}{}", "centering", "hline", "toprule", "midrule", "bottomrule", "textwidth", "linewidth", "newpage", "clearpage", "vspace{}", "hspace{}"].map { "\\" + $0 }
    private static let texCommands = MathCompletion.commands + documentCommands.filter { !MathMarkup.completionTemplates.contains($0) }
    private static let mathCommands = Set(MathCompletion.commands).subtracting(documentCommands)
    private static let commandPrefix = try! NSRegularExpression(pattern: #"(?<!\\)(?:\\\\)*(\\[A-Za-z@]*)$"#)
    private static let environmentPrefix = try! NSRegularExpression(pattern: #"(?<!\\)\\(begin|end)\{([A-Za-z*]*)$"#)

    static func commandRange(_ prefix: String, cursor: Int) -> NSRange? {
        let length = prefix.utf16.count
        guard let match = commandPrefix.firstMatch(in: prefix, range: NSRange(location: 0, length: length)) else { return nil }
        let commandLength = match.range(at: 1).length
        return NSRange(location: cursor - commandLength, length: commandLength)
    }

    // Replace a command's remaining letters only when the chosen name preserves them.
    static func commandTail(_ text: NSString, cursor: Int) -> String {
        var end = cursor
        while end < text.length, end - cursor < 240 {
            let unit = text.character(at: end)
            guard (65...90).contains(unit) || (97...122).contains(unit) || unit == 64 else { break }
            end += 1
        }
        return text.substring(with: NSRange(location: cursor, length: end - cursor))
    }

    static func matchesCommand(_ template: String, prefix: String, tail: String) -> Bool {
        if tail.isEmpty { return template.hasPrefix(prefix) }
        let name = commandName(template)
        return prefix != "\\" && name.hasPrefix(prefix) && name.dropFirst(prefix.count).hasSuffix(tail)
    }

    private static let commonMath = ["frac{}{}", "sqrt{}", "sum", "int", "partial", "nabla", "alpha", "beta"].map { "\\" + $0 }
    private static let commonText = ["begin{}", "cite{}", "ref{}", "section{}", "label{}", "textbf{}", "emph{}", "includegraphics{}"].map { "\\" + $0 }
    private static let shortcuts = ["/": "frac{}{}", ".": "cdot", "6": "partial", "8": "infty",
                                    "a": "alpha", "b": "beta", "g": "gamma", "d": "delta",
                                    "t": "tau", "l": "lambda", "p": "pi", "s": "sigma"]

    static func commandName(_ template: String) -> Substring {
        template.prefix { $0 != "{" && !$0.isWhitespace }
    }

    static func mathPreference(for items: [Item], in text: NSString, caret: Int, checkpoint: TeXMathEditing.Checkpoints.Ticket? = nil) -> Bool? {
        guard items.contains(where: { mathCommands.contains($0.label) }),
              items.contains(where: { !mathCommands.contains($0.label) }) else { return nil }
        return TeXMathEditing.isInMath(text, caret: caret, checkpoint: checkpoint)
    }

    static func orderedCommands(_ items: [Item], matching typed: String, inMath: Bool?, usage: [String: Int]?) -> [Item] {
        let broadPrefix = typed.utf16.count <= 2
        return items.sorted { left, right in
            let a = commandName(left.label), b = commandName(right.label)
            if (a == typed) != (b == typed) { return a == typed }
            if a.hasPrefix("\\") != b.hasPrefix("\\") { return a.hasPrefix("\\") }
            if let inMath {
                let leftMath = mathCommands.contains(left.label)
                let rightMath = mathCommands.contains(right.label)
                if leftMath != rightMath { return leftMath == inMath }
            }
            if let usage {
                let leftWeight = TeXCommandRanking.weight(a, nearby: usage)
                let rightWeight = TeXCommandRanking.weight(b, nearby: usage)
                if leftWeight != rightWeight { return leftWeight > rightWeight }
            }
            if broadPrefix {
                let leftAdditional = MathCompletion.additionalCommands.contains(left.label)
                let rightAdditional = MathCompletion.additionalCommands.contains(right.label)
                if leftAdditional != rightAdditional { return !leftAdditional }
            }
            return a == b ? left.label < right.label : a < b
        }
    }

    static func commandItem(_ template: String, text: NSString, cursor: Int, detail: String? = nil) -> Item {
        let name = commandName(template)
        if template.hasSuffix("{}"), cursor < text.length, text.character(at: cursor) == 123 {
            return Item(label: template, insertion: String(name), caret: name.utf16.count + 1, detail: detail)
        }
        return Item(label: template, insertion: template, caret: MathCompletion.insertionSelection(template, location: 0).location, detail: detail)
    }

    static func closeEnvironment(_ source: String, selection: NSRange) -> MarkdownEditing.Change? {
        let text = source as NSString
        guard selection.length == 0, selection.location <= text.length else { return nil }
        let line = text.lineRange(for: selection), count = selection.location - line.location
        guard count <= 240 else { return nil }
        let prefix = text.substring(with: NSRange(location: line.location, length: count)) as NSString
        guard let regex = try? NSRegularExpression(pattern: #"^([ \t]*)\\begin\{([A-Za-z*]+)$"#), let match = regex.firstMatch(in: prefix as String, range: NSRange(location: 0, length: prefix.length)) else { return nil }
        let name = prefix.substring(with: match.range(at: 2)), indent = prefix.substring(with: match.range(at: 1))
        guard environments.contains(name) else { return nil }
        let closing = selection.location < text.length && text.character(at: selection.location) == 125 ? 1 : 0
        let tail = text.substring(with: NSRange(location: selection.location + closing, length: min(1000, text.length - selection.location - closing)))
        guard !tail.contains("\\end{\(name)}") else { return nil }
        let body = indent + "    " + (EditorSourceEditing.listEnvironments.contains(name) ? "\\item " : "")
        return .init(range: NSRange(location: selection.location, length: closing), text: "}\n" + body + "\n" + indent + "\\end{\(name)}", selection: NSRange(location: selection.location + 2 + (body as NSString).length, length: 0))
    }
    static func environmentContext(_ names: [String], name: String, text: NSString, cursor: Int, expand: Bool, indent: String, limit: Int) -> Context? {
        let matches = names.filter { $0.hasPrefix(name) }.prefix(limit)
        guard !matches.isEmpty else { return nil }
        let closing = cursor < text.length && text.character(at: cursor) == 125 ? 1 : 0
        let tail = text.substring(with: NSRange(location: cursor + closing, length: min(1000, text.length - cursor - closing)))
        let items = matches.map { environment -> Item in
            let end = "\\end{\(environment)}"
            guard expand, !tail.contains(end) else { return Item(label: environment, insertion: environment + "}") }
            let body = indent + "    " + (EditorSourceEditing.listEnvironments.contains(environment) ? "\\item " : "")
            let first = environment + "}\n" + body
            return Item(label: environment, insertion: first + "\n" + indent + end, caret: first.utf16.count)
        }
        return Context(range: NSRange(location: cursor - name.utf16.count, length: name.utf16.count + closing), items: items)
    }

    static func context(_ source: String, selection: NSRange, tex: Bool, explicit: Bool = false,
                        checkpoint: TeXMathEditing.Checkpoints.Ticket? = nil,
                        commandLimit: Int = 8, commandUsage: [String: Int]? = nil, mathOnly: Bool = false) -> Context? {
        let value = source as NSString
        guard selection.length == 0, selection.location > 0, selection.location <= value.length else { return nil }
        let available = tex ? environments : ["align", "aligned", "cases", "matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "gathered", "smallmatrix"]
        let start = max(0, selection.location - 240)
        let line = value.substring(with: NSRange(location: start, length: selection.location - start))
        let prefix = line.components(separatedBy: "\n").last ?? ""
        // Avoid comments and escaped commands; only inspect a small line suffix during typing.
        let units = Array(prefix.utf16)
        for i in units.indices where units[i] == 37 {
            var slash = i
            while slash > 0 && units[slash - 1] == 92 { slash -= 1 }
            if (i - slash).isMultiple(of: 2) { return nil }
        }
        let environment = environmentPrefix.firstMatch(in: prefix, range: NSRange(location: 0, length: units.count))
        if prefix.dropLast().last == "@", let key = prefix.last, let name = shortcuts[String(key)],
           prefix.dropLast(2).last.map({ !$0.isLetter && !$0.isNumber && $0 != "\\" }) ?? true {
            let range = NSRange(location: selection.location - 2, length: 2)
            let maths = tex ? TeXMathEditing.isInMath(value, caret: range.location, checkpoint: checkpoint)
                : mathOnly || (selection.location <= 200_000 && MathCompletion.insideMath(Array(value.substring(to: selection.location).utf16)))
            guard maths, commandTail(value, cursor: selection.location).isEmpty else { return nil }
            return Context(range: range, items: [commandItem("\\" + name, text: value, cursor: selection.location)], inMath: true)
        }
        let command = commandRange(prefix, cursor: selection.location)
        guard environment != nil || command != nil else { return nil }
        guard tex || mathOnly || (selection.location <= 200_000 && MathCompletion.insideMath(Array(value.substring(to: selection.location).utf16))) else { return nil }
        if let match = environment {
            let raw = prefix as NSString
            let name = raw.substring(with: match.range(at: 2))
            let opening = raw.substring(with: match.range(at: 1)) == "begin"
            let indent = String(prefix.prefix { $0 == " " || $0 == "\t" })
            if let context = environmentContext(available, name: name, text: value, cursor: selection.location,
                                                expand: tex && opening, indent: indent, limit: 8) { return context }
        }
        guard let command, !tex || TeXMathEditing.allowsCommand(in: value, caret: command.location, checkpoint: checkpoint) else { return nil }
        let typed = value.substring(with: command)
        let tail = commandTail(value, cursor: selection.location)
        let replacement = NSRange(location: command.location, length: command.length + tail.utf16.count)
        let end = NSMaxRange(replacement)
        if typed == "\\" {
            guard tail.isEmpty else { return nil }
            let math = !tex || TeXMathEditing.isInMath(value, caret: command.location, checkpoint: checkpoint)
            let choices = (math ? commonMath : commonText).prefix(commandLimit)
            return Context(range: command, items: choices.map { commandItem($0, text: value, cursor: end) }, inMath: math)
        }
        let name = typed.dropFirst()
        var items: [Item] = []
        if "begin".hasPrefix(name), name != "begin", "begin".dropFirst(name.count).hasSuffix(tail) {
            let item = commandItem("\\begin{}", text: value, cursor: end)
            items.append(Item(label: "\\begin{…}", insertion: item.insertion, caret: item.caret))
        }
        for environment in available where tail.isEmpty && name.count >= 2 && environment.hasPrefix(name) {
            let body = EditorSourceEditing.listEnvironments.contains(environment) ? "    \\item " : "    "
            let insertion = "\\begin{\(environment)}\n" + body + "\n\\end{\(environment)}"
            items.append(Item(label: environment + " block", insertion: insertion, caret: ("\\begin{\(environment)}\n" + body as NSString).length))
        }
        let commands = tex ? texCommands : MathCompletion.commands
        for template in commands where matchesCommand(template, prefix: typed, tail: tail) && template != typed + tail {
            items.append(commandItem(template, text: value, cursor: end))
        }
        if items.isEmpty, tail.isEmpty, name.count >= (explicit ? 2 : 3), !commands.contains(typed) {
            // Abbreviations such as \frc are useful only when no literal prefix matches.
            for template in commands where template.hasPrefix(typed.prefix(2)) {
                var rest = commandName(template).dropFirst(2)
                if name.dropFirst().allSatisfy({ letter in
                    guard let next = rest.firstIndex(of: letter) else { return false }
                    rest = rest[rest.index(after: next)...]
                    return true
                }) {
                    items.append(commandItem(template, text: value, cursor: end, detail: "Abbreviation"))
                }
            }
        }
        guard !items.isEmpty else { return nil }
        let inMath = tex ? mathPreference(for: items, in: value, caret: command.location, checkpoint: checkpoint) : nil
        let usage = tex ? (commandUsage ?? TeXCommandRanking.nearbyUsage(in: value, excluding: command)) : nil
        let ranked = orderedCommands(items, matching: typed, inMath: inMath, usage: usage)
        return Context(range: replacement, items: Array(ranked.prefix(commandLimit)), inMath: inMath)
    }
}

@MainActor final class EditorCompletionPanel: NSObject {
    private var panel: NSPanel?
    private var outsideMonitor: Any?
    private var windowObserver: NSObjectProtocol?
    private weak var view: NSTextView?
    private var context: EditorCompletion.Context?
    private var source = ""
    private var caret = NSRange()
    private var index = 0
    private var prepare: ((EditorCompletion.Item) throws -> Void)?
    private var failure: ((String) -> Void)?
    private var buttons: [NSButton] = []
    private var footerText: NSTextField?
    private var footer: NSView?
    private var mathPreview: CompletionMathPreview?
    private var previewedTemplate: String?
    var citationAccepted: (() -> Void)?
    var visualTheme = WorkspaceVisualTheme.defaultTheme { didSet { if oldValue != visualTheme { dismiss() } } }
    var visible: Bool { panel?.isVisible == true }
    func isRefreshing(afterEditIn view: NSTextView) -> Bool {
        visible && self.view === view && source != view.string
    }
    func show(in view: NSTextView, tex: Bool, custom: EditorCompletion.Context? = nil, checkpoint: TeXMathEditing.Checkpoints.Ticket? = nil, prepare: ((EditorCompletion.Item) throws -> Void)? = nil, failure: ((String) -> Void)? = nil, explicit: Bool = false, mathOnly: Bool = false) {
        guard view.window?.firstResponder === view, !view.hasMarkedText(), let context = custom ?? EditorCompletion.context(view.string, selection: view.selectedRange(), tex: tex, explicit: explicit, checkpoint: checkpoint, mathOnly: mathOnly), let window = view.window else { dismiss(); return }
        self.prepare = prepare; self.failure = failure
        self.view = view; self.context = context; source = view.string; caret = view.selectedRange(); index = 0
        let panel = self.panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.appearance = view.effectiveAppearance
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let hasCitations = context.items.contains { $0.citation != nil }
        let hasDetails = context.items.contains { $0.detail != nil }
        let rowHeight: CGFloat = hasCitations ? 31 : 27
        let inset: CGFloat = hasCitations ? 1 : 5
        let screen = window.screen?.visibleFrame ?? window.frame
        let reservedHeight: CGFloat = hasCitations ? 60 : 55
        let availableRows = max(1, Int((screen.height - reservedHeight - 2 * inset) / rowHeight))
        let visibleRows = min(context.items.count, availableRows, hasCitations ? 5 : 8)
        let scrolls = visibleRows < context.items.count
        let rowsHeight = CGFloat(visibleRows) * rowHeight
        let labelWidth = context.items.map { ($0.label as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let preferredWidth = hasCitations ? min(590, max(320, window.frame.width * 0.7))
            : hasDetails ? min(520, max(300, window.frame.width * 0.38))
            : min(520, max(180, ceil(labelWidth) + 66))
        let availableWidth = hasCitations ? min(screen.width, window.frame.width - 16) : screen.width
        let width = min(preferredWidth, max(180, availableWidth))
        panel.isReleasedWhenClosed = false; panel.hasShadow = visualTheme == .pop; panel.backgroundColor = .clear
        let stack = NSStackView(); stack.orientation = .vertical; stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        let innerWidth = width - 2 * inset
        if hasCitations {
            stack.addArrangedSubview(citationBar("Filter citations", trailing: context.citationQuery ?? "", width: innerWidth))
            addRule(to: stack, width: innerWidth)
        }
        let rows = scrolls ? NSStackView() : stack
        let rowWidth = innerWidth
        if scrolls {
            rows.orientation = .vertical
            rows.alignment = .leading
            rows.spacing = 0
        }
        buttons = context.items.enumerated().map { number, item in
            let button = NSButton(title: item.label, target: self, action: #selector(choose(_:))); button.tag = number; button.isBordered = false; button.alignment = .left; button.font = font
            button.heightAnchor.constraint(equalToConstant: rowHeight).isActive = true; button.widthAnchor.constraint(equalToConstant: rowWidth).isActive = true
            if let citation = item.citation {
                configureCitationRow(button, title: item.label, citation: citation, width: rowWidth - (scrolls ? 14 : 0))
            } else if let preview = MathMarkup.completionPreview(item.label) {
                button.title = ""
                let label = CompletionRowLabel(labelWithString: item.label), badge = CompletionRowLabel(labelWithString: preview)
                label.font = button.font; label.lineBreakMode = .byTruncatingMiddle
                badge.font = .systemFont(ofSize: 17)
                badge.textColor = .secondaryLabelColor; badge.alignment = .right
                for field in [label, badge] { field.translatesAutoresizingMaskIntoConstraints = false; field.setAccessibilityElement(false); button.addSubview(field) }
                NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 6), label.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                    label.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -10), badge.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -6),
                    badge.centerYAnchor.constraint(equalTo: button.centerYAnchor), badge.widthAnchor.constraint(equalToConstant: 42)])
                button.toolTip = [item.label, preview, item.detail].compactMap { $0 }.joined(separator: "\n")
                button.setAccessibilityLabel("Complete " + item.label)
                button.setAccessibilityValue(preview)
            } else {
                button.toolTip = [item.label, item.detail].compactMap { $0 }.joined(separator: "\n")
                button.setAccessibilityLabel("Complete " + item.label)
            }
            rows.addArrangedSubview(button)
            return button
        }
        if scrolls {
            let listHeight = CGFloat(context.items.count) * rowHeight
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.scrollerStyle = .overlay
            scroll.autohidesScrollers = true
            scroll.verticalScrollElasticity = .none
            scroll.contentView.clipsToBounds = true
            let document = CompletionListView(frame: NSRect(x: 0, y: 0, width: innerWidth, height: listHeight))
            scroll.documentView = document
            document.addSubview(rows)
            rows.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                rows.leadingAnchor.constraint(equalTo: document.leadingAnchor),
                rows.topAnchor.constraint(equalTo: document.topAnchor),
                rows.widthAnchor.constraint(equalToConstant: rowWidth),
                rows.heightAnchor.constraint(equalToConstant: listHeight),
                scroll.widthAnchor.constraint(equalToConstant: innerWidth),
                scroll.heightAnchor.constraint(equalToConstant: rowsHeight),
            ])
            stack.addArrangedSubview(scroll)
        }
        let hasMathTemplates = context.items.contains { $0.mathPreviewTemplate != nil }
        let detailHeight: CGFloat = 54
        footerText = nil
        footer = nil
        previewedTemplate = nil
        if !hasCitations, hasDetails || hasMathTemplates {
            addRule(to: stack, width: innerWidth)
            let container = NSView()
            container.widthAnchor.constraint(equalToConstant: width - 18).isActive = true
            container.heightAnchor.constraint(equalToConstant: detailHeight).isActive = true
            stack.addArrangedSubview(container)
            footer = container
        }
        if let footer, hasDetails {
            let field = NSTextField(wrappingLabelWithString: ""); field.font = .systemFont(ofSize: 12)
            field.textColor = .secondaryLabelColor
            field.maximumNumberOfLines = 3
            install(field, in: footer)
            footerText = field
        }
        if hasCitations {
            addRule(to: stack, width: innerWidth)
            stack.addArrangedSubview(citationBar("↑↓ Choose", trailing: "↵ Insert citation", width: innerWidth, separatesLabels: true))
        }
        let background = panelBackground(appearance: view.effectiveAppearance)
        background.addSubview(stack); stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: background.leadingAnchor), stack.trailingAnchor.constraint(equalTo: background.trailingAnchor), stack.topAnchor.constraint(equalTo: background.topAnchor), stack.bottomAnchor.constraint(equalTo: background.bottomAnchor)])
        panel.contentView = background
        let height = rowsHeight + 2 * inset + (footer == nil ? 0 : detailHeight + 1) + (hasCitations ? 60 : 0)
        let rect = view.firstRect(forCharacterRange: caret, actualRange: nil)
        let leading = hasCitations ? max(screen.minX, window.frame.minX + 8) : screen.minX
        let trailing = hasCitations ? min(screen.maxX, window.frame.maxX - 8) : screen.maxX
        let below = rect.minY - height - 3
        let y = below >= screen.minY ? below : max(screen.minY, min(rect.maxY + 3, screen.maxY - height))
        panel.setFrame(NSRect(x: max(leading, min(rect.minX, trailing - width)), y: y, width: width, height: height), display: false)
        if self.panel !== panel {
            window.addChildWindow(panel, ordered: .above)
            self.panel = panel
            observeDismissal(in: window)
        }
        background.layoutSubtreeIfNeeded()
        refresh(); panel.orderFront(nil)
    }

    private func observeDismissal(in window: NSWindow) {
        outsideMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window !== self.panel { self.dismiss() }
                return event
            }
        }
        windowObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                                object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
    }
    private func configureCitationRow(_ button: NSButton, title: String, citation: EditorCompletion.Item.Citation, width: CGFloat) {
        button.title = ""
        let heading = CompletionRowLabel(labelWithString: title)
        heading.font = citationFont(13)
        heading.textColor = NSColor(RemileStyle.ink)
        let metadata = CompletionRowLabel(labelWithString: citation.metadata)
        metadata.font = citationFont(11)
        metadata.textColor = NSColor(RemileStyle.secondaryInk)
        metadata.alignment = .right
        let labels = citation.metadata.isEmpty ? [heading] : [heading, metadata]
        var leading: CGFloat = 9
        if citation.appends {
            let icon = CompletionRowIcon()
            icon.image = SymbolIcon.nativeImage(systemName: "plus", description: nil, pointSize: RemileSymbol.detailSize)
            icon.contentTintColor = NSColor(RemileStyle.accent)
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.setAccessibilityElement(false)
            button.addSubview(icon)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: leading),
                icon.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: RemileControl.iconSlot),
                icon.heightAnchor.constraint(equalToConstant: RemileControl.iconSlot),
            ])
            leading += RemileControl.iconSlot + 4
        }
        for label in labels {
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            label.setAccessibilityElement(false)
            button.addSubview(label)
            label.centerYAnchor.constraint(equalTo: button.centerYAnchor).isActive = true
        }
        heading.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: leading).isActive = true
        if citation.metadata.isEmpty {
            heading.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: width - 11).isActive = true
        } else {
            NSLayoutConstraint.activate([
                heading.trailingAnchor.constraint(lessThanOrEqualTo: metadata.leadingAnchor, constant: -10),
                metadata.trailingAnchor.constraint(equalTo: button.leadingAnchor, constant: width - 11),
                metadata.widthAnchor.constraint(equalToConstant: min(width * 0.36, ceil(metadata.intrinsicContentSize.width))),
            ])
        }
        button.toolTip = [title, citation.fullMetadata, citation.key, citation.source].filter { !$0.isEmpty }.joined(separator: "\n")
        button.setAccessibilityLabel((citation.appends ? "Add citation for " : "Cite ") + title)
        button.setAccessibilityValue(citation.fullMetadata)
    }

    private func panelBackground(appearance: NSAppearance) -> NSView {
        let background = NSView()
        background.wantsLayer = true
        appearance.performAsCurrentDrawingAppearance {
            let edge = visualTheme == .pop ? NSColor(RemilePop.edge) : NSColor(visualTheme.ink).withAlphaComponent(0.46)
            background.layer?.backgroundColor = NSColor(visualTheme.field).cgColor
            background.layer?.borderColor = edge.cgColor
            background.layer?.borderWidth = visualTheme == .pop ? 1.5 : 1
        }
        background.layer?.masksToBounds = true
        background.layer?.cornerRadius = visualTheme.controlRadius
        return background
    }

    private func citationBar(_ title: String, trailing: String, width: CGFloat, separatesLabels: Bool = false) -> NSView {
        let title = NSTextField(labelWithString: title)
        let value = NSTextField(labelWithString: trailing)
        for field in [title, value] {
            field.font = citationFont(11)
            field.lineBreakMode = .byTruncatingTail
        }
        title.textColor = .secondaryLabelColor
        title.setContentCompressionResistancePriority(.init(751), for: .horizontal)
        let row = NSStackView()
        row.distribution = .gravityAreas
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 0, left: 11, bottom: 0, right: 11)
        row.spacing = 12
        row.addView(title, in: .leading)
        row.addView(value, in: separatesLabels ? .trailing : .leading)
        NSLayoutConstraint.activate([row.widthAnchor.constraint(equalToConstant: width), row.heightAnchor.constraint(equalToConstant: 29)])
        return row
    }

    private func citationFont(_ size: CGFloat) -> NSFont {
        visualTheme == .retro ? .monospacedSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size)
    }

    private func addRule(to stack: NSStackView, width: CGFloat) {
        let rule = NSBox()
        rule.boxType = .separator
        NSLayoutConstraint.activate([rule.widthAnchor.constraint(equalToConstant: width), rule.heightAnchor.constraint(equalToConstant: 1)])
        stack.addArrangedSubview(rule)
    }
    func key(_ event: NSEvent) -> Bool {
        guard visible, let view, view.string == source, view.selectedRange() == caret, !view.hasMarkedText(),
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 125: index = min(buttons.count - 1, index + 1); refresh(); return true
        case 126: index = max(0, index - 1); refresh(); return true
        case 48 where context?.dismissOnTyping == true: dismiss(); return false
        case 36, 48: accept(); return true
        case 53: dismiss(); return true
        default:
            if context?.dismissOnTyping == true { dismiss() }
            return false
        }
    }
    private func refresh() {
        guard let context, context.items.indices.contains(index) else { return }
        for (number, button) in buttons.enumerated() {
            let isCitation = context.items[number].citation != nil
            button.contentTintColor = NSColor(visualTheme.ink)
            button.wantsLayer = true
            button.effectiveAppearance.performAsCurrentDrawingAppearance {
                let selection = NSColor(RemileStyle.accent).withAlphaComponent(isCitation ? 0.26 : 0.18)
                button.layer?.backgroundColor = (number == index ? selection : .clear).cgColor
            }
            button.layer?.cornerRadius = isCitation ? 0 : max(0, visualTheme.controlRadius - 2)
        }
        if let scroll = buttons[index].enclosingScrollView {
            scroll.layoutSubtreeIfNeeded()
            buttons[index].scrollToVisible(buttons[index].bounds)
        }
        let item = context.items[index]
        let text = item.detail ?? ""
        footerText?.stringValue = text
        footerText?.toolTip = text
        showMathPreview(item.mathPreviewTemplate)
    }

    private func showMathPreview(_ template: String?) {
        guard let footer else { return }
        if let template, template == previewedTemplate, mathPreview?.superview === footer {
            mathPreview?.isHidden = false
            footerText?.isHidden = true
            return
        }
        guard let template, let markup = try? MathMarkup.render(template, display: true) else {
            mathPreview?.isHidden = true
            footerText?.isHidden = false
            return
        }
        let web: CompletionMathPreview
        if let mathPreview {
            web = mathPreview
        } else {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.defaultWebpagePreferences.allowsContentJavaScript = false
            web = CompletionMathPreview(frame: .zero, configuration: configuration)
            web.navigationDelegate = web
            web.setAccessibilityLabel("Equation template")
            mathPreview = web
        }
        if web.superview !== footer { install(web, in: footer) }
        let dark = panel?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let html = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
        <style>
        :root { color-scheme: \(dark ? "dark" : "light"); }
        body { margin: 0; height: 100vh; display: grid; place-items: center; overflow: hidden;
               background: Canvas; color: CanvasText; font-size: 22px; }
        math { margin: 0; }
        \(MathMarkup.presentationStyle)
        \(MathMarkup.accentColorStyle(dark ? "#fff4e4" : "#252033"))
        </style><body>\(markup)</body>
        """
        previewedTemplate = template
        web.display(html)
        web.isHidden = false
        footerText?.isHidden = true
    }

    private func install(_ view: NSView, in container: NSView) {
        container.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
    @objc private func choose(_ button: NSButton) { index = button.tag; accept() }
    private func accept() {
        guard let view, let context, context.items.indices.contains(index), view.string == source, view.selectedRange() == caret, !view.hasMarkedText() else { dismiss(); return }
        let item = context.items[index]
        do { try prepare?(item) } catch { failure?(error.localizedDescription); dismiss(); return }
        dismiss()
        view.window?.makeFirstResponder(view); view.breakUndoCoalescing(); view.insertText(item.insertion, replacementRange: context.range)
        view.setSelectedRange(NSRange(location: context.range.location + (item.caret ?? (item.insertion as NSString).length), length: 0)); view.undoManager?.setActionName("Complete TeX"); view.breakUndoCoalescing()
        if item.continuesCitation { citationAccepted?() }
    }
    func dismiss() {
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor); self.outsideMonitor = nil }
        if let windowObserver { NotificationCenter.default.removeObserver(windowObserver); self.windowObserver = nil }
        panel?.orderOut(nil)
        if let panel { panel.parent?.removeChildWindow(panel) }
        panel = nil
        context = nil
        view = nil
        source = ""
        caret = NSRange()
        prepare = nil
        failure = nil
        buttons = []
        footerText = nil
        footer = nil
        mathPreview = nil
        previewedTemplate = nil
    }

    deinit {
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
    }
}

private extension EditorCompletion.Item {
    var mathPreviewTemplate: String? {
        guard citation == nil, detail == nil else { return nil }
        return MathCompletion.previewTemplate(label)
    }
}

private final class CompletionMathPreview: WKWebView, WKNavigationDelegate {
    private var pendingNavigation: WKNavigation?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func display(_ html: String) {
        alphaValue = 0
        pendingNavigation = loadHTMLString(html, baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let navigation, navigation === pendingNavigation else { return }
        pendingNavigation = nil
        alphaValue = 1
    }
}

/// Labels keep the whole completion row clickable.
private final class CompletionRowLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class CompletionRowIcon: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class CompletionListView: NSView {
    override var isFlipped: Bool { true }
}
