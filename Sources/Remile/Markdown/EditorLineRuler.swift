import AppKit

/// A logical line boundary makes nearby line lookups independent of the file length.
struct EditorLineAnchor {
    private var offset = 0
    private var line = 0

    mutating func invalidate(from location: Int) {
        if location <= offset { self = Self() }
    }

    mutating func lineNumber(at boundary: Int, in source: NSString) -> Int {
        guard boundary != offset else { return line }
        let start = min(offset, boundary)
        var count = 0
        source.enumerateSubstrings(in: NSRange(location: start, length: abs(boundary - offset)), options: [.byLines, .substringNotRequired]) { _, _, _, _ in
            count += 1
        }
        line += boundary > offset ? count : -count
        offset = boundary
        return line
    }
}

@MainActor final class EditorLineRuler: NSRulerView {
    static let gutterWidth: CGFloat = 46
    private var firstVisibleLine = EditorLineAnchor()

    func sourceChanged(at location: Int) {
        firstVisibleLine.invalidate(from: location)
        needsDisplay = true
    }

    init(scroll: NSScrollView) {
        super.init(scrollView: scroll, orientation: .verticalRuler)
        ruleThickness = Self.gutterWidth
        clipsToBounds = true
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func drawHashMarksAndLabels(in rect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: bounds).addClip()
        NSColor(RemileStyle.editorBar).setFill(); bounds.fill()
        guard let view = scrollView?.documentView as? NSTextView, let layout = view.layoutManager, let container = view.textContainer else { return }
        let source = view.string as NSString
        let origin = view.textContainerOrigin
        let viewport = view.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let visible = layout.characterRange(forGlyphRange: layout.glyphRange(forBoundingRect: viewport, in: container), actualGlyphRange: nil)
        var position = source.lineRange(for: NSRange(location: min(visible.location, source.length), length: 0)).location
        var number = firstVisibleLine.lineNumber(at: position, in: source) + 1
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor(RemileStyle.secondaryInk)]
        while position < source.length, position <= NSMaxRange(visible) {
            let glyph = layout.glyphIndexForCharacter(at: position)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let point = convert(NSPoint(x: 0, y: line.minY + view.textContainerOrigin.y), from: view)
            let label = String(number) as NSString
            label.draw(at: NSPoint(x: ruleThickness - label.size(withAttributes: attributes).width - 9, y: point.y), withAttributes: attributes)
            position = NSMaxRange(source.lineRange(for: NSRange(location: position, length: 0))); number += 1
        }
    }
}
