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

extension NSTextView {
    @MainActor func clearEditorSpellingMarks() {
        guard let length = textStorage?.length, length > 0 else { return }
        layoutManager?.removeTemporaryAttribute(.spellingState, forCharacterRange: NSRange(location: 0, length: length))
    }

    @MainActor func checkCompletedEditorWord(isEnabled: @escaping () -> Bool) {
        let selection = selectedRange()
        guard isEnabled(), window?.firstResponder === self, !hasMarkedText(),
              selection.length == 0, let text = textStorage?.mutableString,
              let range = EditorSpellcheck.completedWord(in: text, caret: selection.location) else { return }
        let start = max(0, range.location - 96)
        let context = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: selection.location - start))
        guard context.length <= 192 else { return }
        let excerpt = text.substring(with: context)
        let word = NSRange(location: range.location - context.location, length: range.length)
        let types = NSTextCheckingResult.CheckingType.spelling.rawValue
        let language = UserDefaults.standard.string(forKey: "editor.language") ?? "Automatic"
        let options: [NSSpellChecker.OptionKey: Any] = language == "Automatic" ? [:] :
            [.orthography: NSOrthography.defaultOrthography(forLanguage: language)]
        NSSpellChecker.shared.requestChecking(of: excerpt, range: word, types: types,
                                              options: options, inSpellDocumentWithTag: spellCheckerDocumentTag) { [weak self] _, results, orthography, wordCount in
            DispatchQueue.main.async {
                guard let self, isEnabled(), self.window?.firstResponder === self, !self.hasMarkedText(),
                      let current = self.textStorage?.mutableString, NSMaxRange(context) <= current.length,
                      current.substring(with: context) == excerpt,
                      EditorSpellcheck.completedWord(in: current, caret: selection.location) == range,
                      let layout = self.layoutManager else { return }
                let marks = results.compactMap { result -> NSTextCheckingResult? in
                    guard result.resultType == .spelling, result.range.location >= word.location,
                          result.range.location <= NSMaxRange(word), result.range.length > 0,
                          result.range.length <= NSMaxRange(word) - result.range.location else { return nil }
                    return .spellCheckingResult(range: NSRange(location: context.location + result.range.location,
                                                                length: result.range.length))
                }
                guard !marks.isEmpty else { return }
                let accepted = self.delegate?.textView?(self, didCheckTextIn: range, types: types, options: options,
                                                        results: marks, orthography: orthography, wordCount: wordCount) ?? marks
                for result in accepted {
                    var offset = result.range.location
                    while offset < NSMaxRange(result.range) {
                        var span = NSRange(location: offset, length: 1)
                        let state = layout.temporaryAttribute(.spellingState, atCharacterIndex: offset,
                                                              longestEffectiveRange: &span, in: result.range) as? Int ?? 0
                        layout.addTemporaryAttribute(.spellingState, value: state | EditorSpellingMarks.spellingFlag,
                                                     forCharacterRange: span)
                        offset = NSMaxRange(span)
                    }
                }
            }
        }
    }
}
