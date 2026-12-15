import AppKit

/// Recolour AppKit's spelling state at draw time so corrections and the document stay intact.
final class EditorSpellingMarks: NSObject, NSLayoutManagerDelegate {
    // The documented NSSpellingStateSpellingFlag bit has different Swift spellings across SDKs.
    static let spellingFlag = 1 << 0
    static let reviewSpelling = NSAttributedString.Key("remile.reviewSpelling")
    static let style = NSUnderlineStyle.single.union(.patternDot)
    @MainActor static let source = EditorSpellingMarks(colour: NSColor(RemileStyle.accent))
    @MainActor static let paper = EditorSpellingMarks(colour: RemileStyle.gold)

    let ink: NSColor
    private init(colour: NSColor) { ink = colour }

    static func usesDots(_ attrs: [NSAttributedString.Key: Any]) -> Bool {
        if attrs[reviewSpelling] as? Bool == true { return true }
        let state = attrs[.spellingState] as? Int ?? 0
        return state & spellingFlag != 0 && attrs[.underlineStyle] == nil
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUseTemporaryAttributes attrs: [NSAttributedString.Key: Any],
                       forDrawingToScreen toScreen: Bool, atCharacterIndex charIndex: Int,
                       effectiveRange effectiveCharRange: NSRangePointer?) -> [NSAttributedString.Key: Any]? {
        guard toScreen else { return nil }
        let state = attrs[.spellingState] as? Int ?? 0
        let dots = Self.usesDots(attrs)
        guard dots || state & Self.spellingFlag != 0 else { return attrs }
        var drawing = attrs
        drawing[.spellingState] = state & ~Self.spellingFlag
        if dots {
            drawing[.underlineStyle] = Self.style.rawValue
            drawing[.underlineColor] = ink
        }
        return drawing
    }
}

final class EditorSpellingLayout: NSLayoutManager {
    override func drawUnderline(forGlyphRange glyphRange: NSRange, underlineType style: NSUnderlineStyle,
                                baselineOffset: CGFloat, lineFragmentRect: NSRect,
                                lineFragmentGlyphRange: NSRange, containerOrigin: NSPoint) {
        if style == EditorSpellingMarks.style, glyphRange.length > 0, let marks = delegate as? EditorSpellingMarks,
           let container = textContainer(forGlyphAt: glyphRange.location, effectiveRange: nil) {
            let index = characterIndexForGlyph(at: glyphRange.location)
            let attrs = temporaryAttributes(atCharacterIndex: index, effectiveRange: nil)
            if EditorSpellingMarks.usesDots(attrs), textStorage?.attribute(.underlineStyle, at: index, effectiveRange: nil) == nil {
                let baseline = containerOrigin.y + lineFragmentRect.minY + location(forGlyphAt: glyphRange.location).y
                let dots = NSBezierPath()
                let diameter: CGFloat = 2.25
                enumerateEnclosingRects(forGlyphRange: glyphRange,
                                        withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                        in: container) { rect, _ in
                    for x in stride(from: rect.minX + 0.5, through: rect.maxX - diameter, by: 4.1) {
                        dots.appendOval(in: NSRect(x: containerOrigin.x + x, y: baseline + 3.2,
                                                   width: diameter, height: diameter))
                    }
                }
                marks.ink.setFill()
                dots.fill()
                return
            }
        }
        super.drawUnderline(forGlyphRange: glyphRange, underlineType: style, baselineOffset: baselineOffset,
                            lineFragmentRect: lineFragmentRect, lineFragmentGlyphRange: lineFragmentGlyphRange,
                            containerOrigin: containerOrigin)
    }
}
