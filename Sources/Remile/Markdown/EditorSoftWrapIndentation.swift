import AppKit

/// Keep wrapped source lines aligned with their existing leading whitespace.
@MainActor enum EditorSoftWrapIndentation {
    static func apply(to view: NSTextView, range: NSRange? = nil, enabled: Bool = true) {
        guard !view.hasMarkedText(), let storage = view.textStorage, storage.length > 0,
              let container = view.textContainer, let font = view.font else { return }
        let text = storage.string as NSString
        let requested = range.map { NSIntersectionRange($0, NSRange(location: 0, length: text.length)) }
            ?? NSRange(location: 0, length: text.length)
        let lines = text.lineRange(for: requested)
        let unit = (" " as NSString).size(withAttributes: [.font: font]).width
        let maximum = max(0, container.size.width - 2 * container.lineFragmentPadding) * 0.9
        let base = view.defaultParagraphStyle ?? NSParagraphStyle.default
        var updates: [(NSRange, NSParagraphStyle)] = []
        var position = lines.location
        while position < NSMaxRange(lines) {
            let line = text.lineRange(for: NSRange(location: position, length: 0))
            guard line.length > 0 else { break }
            var columns = 0
            if enabled {
                for index in line.location..<NSMaxRange(line) {
                    let character = text.character(at: index)
                    if character == 32 { columns += 1 }
                    else if character == 9 { columns += EditorSourceEditing.indentWidth - columns % EditorSourceEditing.indentWidth }
                    else { break }
                }
            }
            let indent = min(CGFloat(columns) * unit, maximum)
            let style = (base.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            style.firstLineHeadIndent = 0
            style.headIndent = indent
            let existing = storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle
            if existing != style { updates.append((line, style)) }
            position = NSMaxRange(line)
        }
        guard !updates.isEmpty else { return }
        storage.beginEditing()
        for (line, style) in updates { storage.addAttribute(.paragraphStyle, value: style, range: line) }
        storage.endEditing()
    }
}
