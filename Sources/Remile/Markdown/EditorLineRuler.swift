import AppKit

@MainActor final class EditorLineRuler: NSRulerView {
    static let gutterWidth: CGFloat = 46
    private var firstVisibleLine = (offset: 0, number: 1)

    func sourceChanged(at location: Int) {
        if location <= firstVisibleLine.offset { firstVisibleLine = (0, 1) }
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
        var number = lineNumber(at: position, in: source)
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
    private func lineNumber(at offset: Int, in source: NSString) -> Int {
        let previous = firstVisibleLine.offset
        let start = min(previous, offset)
        let distance = abs(offset - previous)
        guard distance > 0 else { return firstVisibleLine.number }
        var count = 0
        source.enumerateSubstrings(in: NSRange(location: start, length: distance), options: [.byLines, .substringNotRequired]) { _, _, _, _ in
            count += 1
        }
        let number = firstVisibleLine.number + (offset > previous ? count : -count)
        firstVisibleLine = (offset, number)
        return number
    }

}
