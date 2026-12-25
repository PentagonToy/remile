import AppKit

/// Presentation keeps AppKit's storage, selection, Undo and saved Markdown in source coordinates.
@MainActor
final class ShelterLiveFormatting {
    struct Seat {
        let image: NSImage
        let range: NSRange
        let size: NSSize
        let baseline: CGFloat?
    }

    private struct Block {
        enum Content {
            case equation(NSRange, display: Bool)
            case table(MarkdownTable)
        }
        let range: NSRange
        let content: Content
    }

    private struct Syntax {
        let expression: NSRegularExpression
        let font: NSFontTraitMask
    }
    private static let code = try! NSRegularExpression(pattern: #"(?<!\\)(`+)([^\n`]+)\1"#)
    private static let inline = [
        Syntax(expression: try! NSRegularExpression(pattern: #"(?<!\\)(\*\*|__)(?=\S)([^\n]+?)(?<=\S)\1"#), font: .boldFontMask),
        Syntax(expression: try! NSRegularExpression(pattern: #"(?<![\\\*\w])(\*|_)(?=\S)([^\n*_]+?)(?<=\S)\1"#), font: .italicFontMask)
    ]
    private static let link = try! NSRegularExpression(
        pattern: #"(?<![!\\])\[([^\[\]\r\n]+)\]\((?:<([^>\r\n]+)>|([^\s()]+))(?:[ \t]+"[^"\r\n]*")?\)"#
    )
    private static let heading = try! NSRegularExpression(pattern: #"(?m)^ {0,3}(#{1,6})[ \t]+"#)
    private static let list = try! NSRegularExpression(pattern: #"(?m)^[ \t]*([-+*])[ \t]+"#)
    private static let quote = try! NSRegularExpression(pattern: #"(?m)^ {0,3}>[ \t]?"#)
    private static let fence = try! NSRegularExpression(pattern: #"(?m)^ {0,3}(([`~])\2{2,})[^\r\n]*\R([\s\S]*?)(?:(^ {0,3}\1\2*[ \t]*)(?=\R|\z)|\z)"#)
    private static let tableRule = try! NSRegularExpression(pattern: #"(?m)^ {0,3}\|[ \t]*:?-{3,}"#)
    private static let maths = try! NSRegularExpression(
        pattern: #"(?m)^ {0,3}\\begin\{("# + MathMarkup.displayEnvironments.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
            + #")\}[\s\S]*?\\end\{\1\}|"# + MarkdownEditing.displayDollarFence + #"([\s\S]+?)"# + MarkdownEditing.displayDollarFence + #"|\\\[([\s\S]+?)\\\]|(?<![\\$])\$(?![\s$])([^$\r\n]+?)(?<![\\\s])\$(?![\d$])|\\\(([^\r\n]+?)\\\)"#)

    private let mathImages = ShelterMathImages()
    private(set) var seats: [Int: Seat] = [:]
    private(set) var inlineSeats = IndexSet()
    private(set) var bullets: Set<Int> = []
    private(set) var codeBlocks: [NSRange] = []
    private(set) var ruleStarts = IndexSet()
    private var links: [(label: NSRange, destination: String)] = []
    private(set) var retro = false
    private var hidden: IndexSet = []
    private var glyphChanges = IndexSet()
    private var indexedSource: String?
    private var fences: [NSTextCheckingResult] = []
    private var blocks: [Block] = []
    private var rendered: [Int: String] = [:]
    private var unsupported = Set<Int>()
    private var pendingImages: [(NSRange, ShelterMathImages.Request)] = []
    private var previousSelection = NSRange(location: NSNotFound, length: 0)
    private var previousFont: NSFont?
    private var previousAppearance: NSAppearance.Name?
    private var previousWidth = 0
    private var needsImages = false
    private var applying = false

    func link(at index: Int) -> String? {
        links.first { NSLocationInRange(index, $0.label) }?.destination
    }

    func isHidden(_ index: Int) -> Bool { hidden.contains(index) }
    func hasPresentations(in range: NSRange) -> Bool {
        glyphChanges.intersects(integersIn: integers(in: range))
    }

    func update(_ view: NSTextView, region: NSRange, font: NSFont, retro: Bool = false,
                appearance override: NSAppearance.Name? = nil, deferImages: Bool = false, onImages: @escaping () -> Void) {
        guard !applying, !view.hasMarkedText(), let storage = view.textStorage, let layout = view.layoutManager else { return }
        let document = storage.string
        let text = document as NSString
        let bounds = NSRange(location: 0, length: text.length)
        let selection = view.window?.firstResponder === view ? view.selectedRange() : NSRange(location: NSNotFound, length: 0)
        let sourceChanged = indexedSource != document
        if sourceChanged { index(document, text: text, bounds: bounds) }
        let target = bounds
        let width = Int(max(80, min(1_800, (view.textContainer?.containerSize.width ?? view.bounds.width) - 12)))
        let appearance = override ?? view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        let changed = sourceChanged || previousSelection != selection || previousFont != font
            || previousAppearance != appearance || previousWidth != width || self.retro != retro
        let imagesReady = needsImages && !deferImages
        guard changed || imagesReady else { return }
        let anchor = (imagesReady || previousAppearance != appearance || previousWidth != width) &&
            !sourceChanged && previousSelection == selection ? scrollAnchor(view, visible: region) : nil
        if imagesReady { needsImages = false }
        previousSelection = selection
        previousFont = font; previousAppearance = appearance; previousWidth = width; self.retro = retro
        applying = true
        defer { applying = false }

        if !changed {
            placeReadyImages(storage: storage, layout: layout, width: width)
            if let anchor { restoreScroll(anchor, in: view) }
            return
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = font.pointSize * 0.30
        storage.beginEditing()
        if target.length > 0 {
            storage.addAttributes([.font: font, .paragraphStyle: paragraph, .foregroundColor: view.textColor ?? NSColor(RemileStyle.ink)], range: target)
            storage.removeAttribute(.underlineStyle, range: target)
        }
        hidden = []; bullets = []; seats = [:]; codeBlocks = []; ruleStarts = []; links = []
        inlineSeats.removeAll()
        pendingImages.removeAll(keepingCapacity: true)
        let active = selection.location == NSNotFound ? nil : text.lineRange(for: NSRange(location: min(selection.location, text.length), length: min(selection.length, max(0, text.length - selection.location))))
        var excluded = IndexSet()
        let codeFont = NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.91, weight: .regular)
        for match in fences {
            let range = NSIntersectionRange(match.range, target)
            guard range.length > 0 else { continue }
            exclude(range, in: &excluded)
            let codeStyle = NSMutableParagraphStyle()
            codeStyle.firstLineHeadIndent = 8; codeStyle.headIndent = 8
            storage.addAttributes([.font: codeFont, .paragraphStyle: codeStyle], range: range)
            codeBlocks.append(range)
            guard !reveals(match.range, selection: selection, active: nil), match.range(at: 4).location != NSNotFound else { continue }
            let opening = text.lineRange(for: NSRange(location: match.range.location, length: 0))
            hide(NSIntersectionRange(opening, target))
            hide(NSIntersectionRange(match.range(at: 4), target))
        }
        let codeSpans = Self.code.matches(in: document, range: target).filter {
            !excluded.intersects(integersIn: integers(in: $0.range))
        }
        for match in codeSpans { exclude(match.range, in: &excluded) }
        var requests: [ShelterMathImages.Request] = []
        let dark = appearance == .darkAqua
        let mathStyle = ShelterMathImages.Style(size: font.pointSize, dark: dark, retro: retro)
        var visibleRequests: [ShelterMathImages.Request] = []
        for block in blocks {
            let range = block.range
            exclude(range, in: &excluded)
            guard !reveals(range, selection: selection, active: nil),
                  let markup = markup(for: block, text: text) else { continue }
            let item: ShelterMathImages.Request
            switch block.content {
            case .table: item = .init(markup: markup, style: mathStyle, blockWidth: width)
            case .equation(_, let display):
                item = .init(markup: markup, style: mathStyle, blockWidth: MathMarkup.isTagged(markup) ? width : nil,
                             inline: !display)
            }
            if NSIntersectionRange(region, range).length > 0 { visibleRequests.append(item) }
            else { requests.append(item) }
            if let formula = mathImages.image(item) {
                place(formula, in: range, width: width, storage: storage, text: text)
            } else {
                pendingImages.append((range, item))
            }
        }
        for match in MarkdownEditing.rulePattern.matches(in: document, range: target)
            where !excluded.intersects(integersIn: integers(in: match.range)) {
            exclude(match.range, in: &excluded)
            guard !reveals(match.range, selection: selection, active: active) else { continue }
            // Retain one glyph so the rule has a normal source line and a stable scroll height.
            ruleStarts.insert(match.range.location)
            hide(NSRange(location: match.range.location + 1, length: match.range.length - 1))
            storage.addAttribute(.foregroundColor, value: NSColor.clear,
                                 range: NSRange(location: match.range.location, length: 1))
        }
        for match in Self.link.matches(in: document, range: target)
            where !excluded.intersects(integersIn: integers(in: match.range)) {
            let label = match.range(at: 1)
            let destination = match.range(at: 2).location == NSNotFound ? match.range(at: 3) : match.range(at: 2)
            guard !reveals(match.range, selection: selection, active: nil) else { continue }
            hide(NSRange(location: match.range.location, length: label.location - match.range.location))
            hide(NSRange(location: NSMaxRange(label), length: NSMaxRange(match.range) - NSMaxRange(label)))
            links.append((label, text.substring(with: destination)))
            storage.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue,
                                   .foregroundColor: NSColor(RemileStyle.accent)], range: label)
        }
        for match in Self.heading.matches(in: document, range: target) where !excluded.intersects(integersIn: integers(in: match.range)) {
            let line = text.lineRange(for: match.range)
            let level = match.range(at: 1).length
            let size = font.pointSize * max(1.05, 1.64 - CGFloat(level) * 0.10)
            storage.addAttribute(.font, value: NSFont.systemFont(ofSize: size, weight: .semibold).withDesign(.serif), range: line)
            if !reveals(match.range, selection: selection, active: active) { hide(match.range) }
        }
        for match in Self.list.matches(in: document, range: target) where !excluded.intersects(integersIn: integers(in: match.range)) {
            if !reveals(match.range, selection: selection, active: active) {
                bullets.insert(match.range(at: 1).location)
            }
        }
        for match in Self.quote.matches(in: document, range: target) where !excluded.intersects(integersIn: integers(in: match.range)) {
            let line = text.lineRange(for: match.range)
            let style = paragraph.mutableCopy() as! NSMutableParagraphStyle
            style.firstLineHeadIndent = 12; style.headIndent = 12
            storage.addAttribute(.paragraphStyle, value: style, range: line)
            if !reveals(match.range, selection: selection, active: active) { hide(match.range) }
        }
        for match in codeSpans {
            let content = match.range(at: 2)
            let basedOn = storage.attribute(.font, at: content.location, effectiveRange: nil) as? NSFont ?? font
            let styled = NSFont.monospacedSystemFont(ofSize: basedOn.pointSize * 0.91, weight: .regular)
            storage.addAttribute(.font, value: styled, range: content)
            hideDelimiters(match, selection: selection)
        }
        for syntax in Self.inline {
            for match in syntax.expression.matches(in: document, range: target)
                where !excluded.intersects(integersIn: integers(in: match.range)) {
                let content = match.range(at: 2)
                let basedOn = storage.attribute(.font, at: content.location, effectiveRange: nil) as? NSFont ?? font
                let styled = NSFontManager.shared.convert(basedOn, toHaveTrait: syntax.font)
                storage.addAttribute(.font, value: styled, range: content)
                hideDelimiters(match, selection: selection)
            }
        }
        glyphChanges = hidden
        for index in bullets { glyphChanges.insert(index) }
        for index in seats.keys { glyphChanges.insert(index) }
        storage.endEditing()
        if target.length > 0 {
            layout.invalidateGlyphs(forCharacterRange: target, changeInLength: 0, actualCharacterRange: nil)
            layout.invalidateDisplay(forCharacterRange: target)
        }
        if let anchor { restoreScroll(anchor, in: view) }
        mathImages.request(visibleRequests + requests) { [weak self] in
            self?.needsImages = true
            onImages()
        }
    }

    private func placeReadyImages(storage: NSTextStorage, layout: NSLayoutManager, width: Int) {
        let waiting = pendingImages
        pendingImages.removeAll(keepingCapacity: true)
        let text = storage.string as NSString
        var updates: [NSRange] = []
        storage.beginEditing()
        for (range, request) in waiting {
            guard let formula = mathImages.image(request) else {
                pendingImages.append((range, request))
                continue
            }
            place(formula, in: range, width: width, storage: storage, text: text)
            glyphChanges.insert(integersIn: integers(in: range))
            updates.append(range)
        }
        storage.endEditing()
        for range in updates {
            layout.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
            layout.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            layout.invalidateDisplay(forCharacterRange: range)
        }
    }

    private func place(_ formula: ShelterMathImages.Formula, in range: NSRange, width: Int,
                       storage: NSTextStorage, text: NSString) {
        let image = formula.image
        let scale = min(1, CGFloat(width) / max(1, image.size.width))
        let size = NSSize(width: ceil(image.size.width * scale), height: ceil(image.size.height * scale))
        let baseline = formula.baseline.map { $0 * size.height / image.size.height }
        if baseline != nil {
            inlineSeats.insert(range.location)
        } else {
            let line = text.lineRange(for: NSRange(location: range.location, length: 0))
            let current = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            let spacing = current?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            spacing.minimumLineHeight = max(spacing.minimumLineHeight, size.height + 5)
            storage.addAttribute(.paragraphStyle, value: spacing, range: line)
        }
        hide(range)
        hidden.remove(range.location)
        seats[range.location] = Seat(image: image, range: range, size: size, baseline: baseline)
    }

    private struct ScrollAnchor {
        let character: Int
        let offset: CGFloat
    }

    private func scrollAnchor(_ view: NSTextView, visible: NSRange) -> ScrollAnchor? {
        guard visible.length > 0, let scroll = view.enclosingScrollView, scroll.contentView.bounds.minY > 0,
              let layout = view.layoutManager else { return nil }
        let character = visible.location
        let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: character), effectiveRange: nil)
        return .init(character: character, offset: scroll.contentView.bounds.minY - view.textContainerOrigin.y - line.minY)
    }

    private func restoreScroll(_ anchor: ScrollAnchor, in view: NSTextView) {
        guard let scroll = view.enclosingScrollView, let layout = view.layoutManager else { return }
        layout.ensureLayout(forCharacterRange: NSRange(location: anchor.character, length: 1))
        let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: anchor.character), effectiveRange: nil)
        let clip = scroll.contentView
        let origin = NSPoint(x: clip.bounds.minX, y: line.minY + view.textContainerOrigin.y + anchor.offset)
        guard abs(origin.y - clip.bounds.minY) > 0.5 else { return }
        var bounds = clip.bounds
        bounds.origin = origin
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func index(_ document: String, text: NSString, bounds: NSRange) {
        indexedSource = document
        rendered.removeAll()
        unsupported.removeAll()
        fences = Self.fence.matches(in: document, range: bounds)
        var excluded = IndexSet()
        for fence in fences { exclude(fence.range, in: &excluded) }
        var tables: [Block] = []
        for match in Self.tableRule.matches(in: document, range: bounds)
            where !excluded.intersects(integersIn: integers(in: match.range)) {
            guard let table = MarkdownTable.parse(document, selection: match.range, maximumLength: 16_384),
                  !excluded.intersects(integersIn: integers(in: table.range)) else { continue }
            tables.append(Block(range: table.range, content: .table(table)))
            exclude(table.range, in: &excluded)
        }
        for match in Self.code.matches(in: document, range: bounds) { exclude(match.range, in: &excluded) }
        let equations = Self.maths.matches(in: document, range: bounds).compactMap { match -> Block? in
            guard match.range.length <= 4_096, !excluded.intersects(integersIn: integers(in: match.range)) else { return nil }
            let display = (1...3).contains { match.range(at: $0).location != NSNotFound }
            let extract = (2..<match.numberOfRanges).map { match.range(at: $0) }.first { $0.location != NSNotFound } ?? match.range
            return Block(range: match.range, content: .equation(extract, display: display))
        }
        blocks = (tables + equations).sorted { $0.range.location < $1.range.location }
    }

    private func markup(for block: Block, text: NSString) -> String? {
        let index = block.range.location
        if let markup = rendered[index] { return markup }
        guard !unsupported.contains(index) else { return nil }
        let markup: String?
        switch block.content {
        case .table(let table):
            var renderer = MarkdownHTML(baseURL: URL(fileURLWithPath: "/"), preview: true, localImages: false)
            markup = try? renderer.tableMarkup(cells: table.cells, rules: table.alignments)
        case .equation(let body, let display):
            let source = text.substring(with: body)
            guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                unsupported.insert(index)
                return nil
            }
            markup = try? MathMarkup.render(source, display: display, separateTag: true)
        }
        if let markup { rendered[index] = markup }
        else { unsupported.insert(index) }
        return markup
    }

    private func hideDelimiters(_ match: NSTextCheckingResult, selection: NSRange) {
        guard !reveals(match.range, selection: selection, active: nil) else { return }
        let marker = match.range(at: 1)
        hide(marker)
        hide(NSRange(location: NSMaxRange(match.range(at: 2)), length: marker.length))
    }

    private func reveals(_ span: NSRange, selection: NSRange, active: NSRange?) -> Bool {
        if let active { return NSIntersectionRange(span, active).length > 0 }
        if selection.length > 0 { return NSIntersectionRange(span, selection).length > 0 }
        return selection.location >= span.location && selection.location < NSMaxRange(span)
    }

    private func integers(in range: NSRange) -> Range<Int> { range.location..<NSMaxRange(range) }
    private func hide(_ range: NSRange) { hidden.insert(integersIn: integers(in: range)) }
    private func exclude(_ range: NSRange, in set: inout IndexSet) { set.insert(integersIn: integers(in: range)) }
}
