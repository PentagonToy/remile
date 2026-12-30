import AppKit
import CoreText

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

    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes indexes: UnsafePointer<Int>,
                       font: NSFont, forGlyphRange range: NSRange) -> Int {
        guard Thread.isMainThread, let formatting = (layoutManager as? EditorSpellingLayout)?.shelterFormatting,
              range.length > 0 else { return 0 }
        return MainActor.assumeIsolated {
            let characters = NSRange(location: indexes[0], length: indexes[range.length - 1] - indexes[0] + 1)
            guard formatting.hasPresentations(in: characters) else { return 0 }
            var properties = Array(UnsafeBufferPointer(start: props, count: range.length))
            var replacement = Array(UnsafeBufferPointer(start: glyphs, count: range.length))
            var bullet: UniChar = 0x2022
            var bulletGlyph: CGGlyph = 0
            let hasBullet = CTFontGetGlyphsForCharacters(font as CTFont, &bullet, &bulletGlyph, 1)
            for offset in properties.indices {
                let index = indexes[offset]
                if formatting.seats[index] != nil { properties[offset] = .controlCharacter }
                else if formatting.isHidden(index) { properties[offset] = .null }
                else if hasBullet, formatting.bullets.contains(index) { replacement[offset] = bulletGlyph }
            }
            layoutManager.setGlyphs(replacement, properties: properties, characterIndexes: indexes, font: font, forGlyphRange: range)
            return range.length
        }
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt charIndex: Int) -> NSLayoutManager.ControlCharacterAction {
        guard Thread.isMainThread else { return action }
        return MainActor.assumeIsolated {
            (layoutManager as? EditorSpellingLayout)?.shelterFormatting?.seats[charIndex] == nil ? action : .whitespace
        }
    }

    func layoutManager(_ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int,
                       for textContainer: NSTextContainer, proposedLineFragment: NSRect,
                       glyphPosition: NSPoint, characterIndex: Int) -> NSRect {
        guard Thread.isMainThread else { return .zero }
        return MainActor.assumeIsolated {
            guard let seat = (layoutManager as? EditorSpellingLayout)?.shelterFormatting?.seats[characterIndex] else { return .zero }
            return NSRect(origin: .zero, size: seat.size)
        }
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange range: NSRange) -> Bool {
        guard Thread.isMainThread, range.length > 0,
              let formatting = (layoutManager as? EditorSpellingLayout)?.shelterFormatting else { return false }
        return MainActor.assumeIsolated {
            guard !formatting.inlineSeats.isEmpty else { return false }
            let first = layoutManager.characterIndexForGlyph(at: range.location)
            let last = layoutManager.characterIndexForGlyph(at: NSMaxRange(range) - 1)
            let baseline = baselineOffset.pointee
            var ascent = baseline
            var descent = rect.pointee.height - baseline
            let characters = min(first, last)..<(max(first, last) + 1)
            for character in formatting.inlineSeats.rangeView(of: characters).joined() {
                if let seat = formatting.seats[character], let seatBaseline = seat.baseline {
                    ascent = max(ascent, seatBaseline)
                    descent = max(descent, seat.size.height - seatBaseline)
                }
            }
            let height = ascent + descent
            guard height > rect.pointee.height else { return false }
            used.pointee.size.height += height - rect.pointee.height
            rect.pointee.size.height = height
            baselineOffset.pointee = ascent
            return true
        }
    }
}

final class EditorSpellingLayout: NSLayoutManager {
    struct InlineCompletionTail {
        let glyphs: NSRange
        let advance: CGFloat
        let sourceLength: Int
    }

    var inlineCompletionTail: InlineCompletionTail?
    private var validInlineCompletionTail: InlineCompletionTail? {
        guard let tail = inlineCompletionTail, tail.sourceLength == textStorage?.length else { return nil }
        return tail
    }

    func inlineCompletionOffset(for glyph: Int) -> CGFloat {
        guard let tail = validInlineCompletionTail, NSLocationInRange(glyph, tail.glyphs) else { return 0 }
        return tail.advance
    }

    private func sourcePoint(for point: NSPoint, in container: NSTextContainer) -> NSPoint {
        guard let tail = validInlineCompletionTail else { return point }
        let bounds = boundingRect(forGlyphRange: tail.glyphs, in: container)
        guard point.y >= bounds.minY, point.y <= bounds.maxY,
              point.x >= bounds.minX, point.x <= bounds.maxX + tail.advance else { return point }
        return NSPoint(x: max(bounds.minX, point.x - tail.advance), y: point.y)
    }
    override func glyphIndex(for point: NSPoint, in container: NSTextContainer,
                             fractionOfDistanceThroughGlyph partialFraction: UnsafeMutablePointer<CGFloat>?) -> Int {
        super.glyphIndex(for: sourcePoint(for: point, in: container), in: container, fractionOfDistanceThroughGlyph: partialFraction)
    }
    override func characterIndex(for point: NSPoint, in container: NSTextContainer,
                                 fractionOfDistanceBetweenInsertionPoints partialFraction: UnsafeMutablePointer<CGFloat>?) -> Int {
        super.characterIndex(for: sourcePoint(for: point, in: container), in: container, fractionOfDistanceBetweenInsertionPoints: partialFraction)
    }

    weak var shelterFormatting: ShelterLiveFormatting?
    var markdownRules: [Int] = []

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                if let shelterFormatting {
                    drawShelterCode(shelterFormatting, glyphs: glyphsToShow, origin: origin)
                    drawRules(shelterFormatting.ruleStarts, glyphs: glyphsToShow, origin: origin, retro: shelterFormatting.retro)
                } else {
                    drawRules(markdownRules, glyphs: glyphsToShow, origin: origin, retro: false)
                }
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    @MainActor private func drawRules(_ indices: some Collection<Int>, glyphs: NSRange, origin: NSPoint, retro: Bool) {
        guard !indices.isEmpty else { return }
        let visible = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        for index in indices where NSLocationInRange(index, visible) {
            let glyph = glyphIndexForCharacter(at: index)
            let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            guard line.width.isFinite, line.width > 12 else { continue }
            NSColor(RemileStyle.ink).withAlphaComponent(retro ? 0.42 : 0.28).setFill()
            NSRect(x: origin.x + line.minX + 6, y: origin.y + line.midY, width: line.width - 12, height: 1).fill()
        }
    }

    @MainActor private func drawShelterCode(_ formatting: ShelterLiveFormatting, glyphs: NSRange, origin: NSPoint) {
        guard !formatting.codeBlocks.isEmpty, let length = textStorage?.length else { return }
        let visible = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        for code in formatting.codeBlocks where NSMaxRange(code) <= length {
            let range = NSIntersectionRange(code, visible)
            guard range.length > 0 else { continue }
            let glyphRange = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard let container = textContainer(forGlyphAt: glyphRange.location, effectiveRange: nil) else { continue }
            let visibleBounds = boundingRect(forGlyphRange: glyphRange, in: container)
            let frame = NSRect(x: origin.x, y: origin.y + visibleBounds.minY,
                               width: container.size.width, height: visibleBounds.height)
            guard frame.width.isFinite, frame.height > 0 else { continue }
            let radius: CGFloat = formatting.retro ? 0 : 6
            let panel = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
            NSColor(RemileStyle.ink).withAlphaComponent(formatting.retro ? 0.075 : 0.055).setFill()
            panel.fill()
        }
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if let tail = validInlineCompletionTail {
            let end = NSMaxRange(glyphsToShow)
            let leadingEnd = min(end, tail.glyphs.location)
            if glyphsToShow.location < leadingEnd {
                super.drawGlyphs(forGlyphRange: NSRange(location: glyphsToShow.location,
                    length: leadingEnd - glyphsToShow.location), at: origin)
            }
            let trailingStart = max(glyphsToShow.location, NSMaxRange(tail.glyphs))
            if trailingStart < end {
                super.drawGlyphs(forGlyphRange: NSRange(location: trailingStart, length: end - trailingStart), at: origin)
            }
            // The preview can move the suffix into a dirty rect which has no glyphs of its own.
            super.drawGlyphs(forGlyphRange: tail.glyphs, at: NSPoint(x: origin.x + tail.advance, y: origin.y))
        } else {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        }
        guard Thread.isMainThread, let shelterFormatting else { return }
        MainActor.assumeIsolated { drawShelterEquations(shelterFormatting, glyphs: glyphsToShow, origin: origin) }
    }

    @MainActor private func drawShelterEquations(_ shelterFormatting: ShelterLiveFormatting, glyphs: NSRange, origin: NSPoint) {
        guard let sourceLength = textStorage?.length else { return }
        let visible = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        for (index, seat) in shelterFormatting.seats
            where NSLocationInRange(index, visible) && NSMaxRange(seat.range) <= sourceLength {
            let glyph = glyphIndexForCharacter(at: index)
            guard NSLocationInRange(glyph, glyphs),
                  let container = textContainer(forGlyphAt: glyph, effectiveRange: nil) else { continue }
            let bounds = boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            let y: CGFloat
            if let baseline = seat.baseline {
                let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                y = line.minY + location(forGlyphAt: glyph).y - baseline
            } else {
                y = bounds.midY - seat.size.height / 2
            }
            let target = NSRect(x: origin.x + bounds.minX, y: origin.y + y,
                                width: seat.size.width, height: seat.size.height)
            seat.image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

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
