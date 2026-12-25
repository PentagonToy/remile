import AppKit
import SwiftUI

struct InlineWordCompletion {
    static let contextBefore = 2_400
    static let contextAfter = 480
    private static let maximumWordLength = 48
    private static let maximumPhraseWords = 6
    private static let maximumProseWords = 3
    private static let articles: Set<String> = ["a", "an", "the"]
    static let sentenceEnding = ".!?。！？"
    let prefix: String
    let maximumWords: Int
    let allowsNextWord: Bool

    var maximumTypedLength: Int { maximumWords * (Self.maximumWordLength + 1) - 1 }

    init?(before: String, minimumLetters: Int = 3, allowNextWord: Bool = false, finishesWordOnly: Bool = false) {
        allowsNextWord = allowNextWord && !finishesWordOnly
        if allowsNextWord, before.last == " " {
            var previousText = before.dropLast()
            if let last = previousText.last, (Self.sentenceEnding + ",;:").contains(last) { previousText = previousText.dropLast() }
            if let previous = InlineWordCompletion(before: String(previousText), minimumLetters: 1),
               previous.prefix.last?.isLetter == true {
                prefix = ""
                maximumWords = Self.maximumPhraseWords
                return
            }
        }
        let prefix = String(before.reversed().prefix(48).prefix(while: Self.isWordCharacter).reversed())
        guard prefix.count <= 47, prefix.first?.isLetter == true,
              prefix.lazy.filter(\.isLetter).prefix(minimumLetters).count == minimumLetters,
              before.dropLast(prefix.count).last != "\\" else { return nil }
        self.prefix = prefix
        maximumWords = finishesWordOnly ? 1 : Self.maximumPhraseWords
    }

    func insertion(for word: some StringProtocol) -> String? {
        guard word.count <= Self.maximumWordLength, word.count > prefix.count, word.first?.isLetter == true, word.last?.isLetter == true,
              word.prefix(prefix.count).lowercased() == prefix.lowercased(),
              word.allSatisfy(Self.isWordCharacter) else { return nil }
        return String(word.dropFirst(prefix.count))
    }

    /// Convert either provider's answer to an insertable, single-line prose suffix.
    func proseSuffix(from answer: some StringProtocol, before: String = "", after: String = "", latex: Bool = false) -> String? {
        func acronym(_ text: Substring) -> Substring? {
            latex ? InlineStructuredCompletion.knownAcronym(atStartOf: text, before: before, after: after) : nil
        }
        let source = Substring(answer)
        let firstMacro = prefix.isEmpty ? acronym(source) : nil
        let first = firstMacro ?? source.prefix(while: Self.isWordCharacter)
        guard first.lowercased() != "none" else { return nil }
        let keepsTypedWord = allowsNextWord && first == prefix && prefix.last?.isLetter == true
        guard var suffix = keepsTypedWord ? "" : firstMacro.map({ String($0) }) ?? insertion(for: first) else { return nil }
        var rest = source.dropFirst(first.count)
        for _ in 1..<maximumWords {
            guard rest.first == " " else { break }
            let macro = acronym(rest.dropFirst())
            let word = macro ?? rest.dropFirst().prefix(while: Self.isWordCharacter)
            guard word != "NONE" else { return nil }
            guard macro != nil || (word.count <= Self.maximumWordLength &&
                  word.first?.isLetter == true && word.last?.isLetter == true) else { break }
            suffix += " " + word
            rest = rest.dropFirst(1 + word.count)
        }
        guard !suffix.isEmpty else { return nil }
        // Compare whole words, excluding a suffix that finishes the already typed word.
        let nextWords = keepsTypedWord || prefix.isEmpty ? suffix[...] : suffix.drop(while: { $0 != " " })
        guard InlineStructuredCompletion.usesSupportedNumbers(in: nextWords, before: before, after: after) else { return nil }
        let continuation = Self.proseWords(nextWords)
        if !continuation.isEmpty {
            if continuation.prefix(3).elementsEqual(Self.proseWords(after.prefix(120)).prefix(min(3, continuation.count))) { return nil }
            if continuation.count <= 3,
               continuation.elementsEqual(Self.proseWords(before.suffix(180)).suffix(continuation.count)) { return nil }
        }
        let opening = Self.proseWords(suffix[...]).prefix(3)
        if opening.count == 3 {
            let recent = Array(Self.proseWords(before.suffix(180)).suffix(12))
            let following = Self.proseWords(after.prefix(120)).prefix(3)
            if opening.elementsEqual(following) { return nil }
            if firstMacro == nil, recent.count >= 3, (0...recent.count - 3).contains(where: {
                opening.elementsEqual(recent[$0..<$0 + 3])
            }) { return nil }
        }
        var words = 0
        for (index, word) in suffix.split(separator: " ").enumerated() {
            let completeWord = index == 0 && !keepsTypedWord ? prefix + word : String(word)
            if !Self.articles.contains(completeWord.lowercased()) { words += 1 }
            if words == Self.maximumProseWords { return String(suffix[..<word.endIndex]) }
        }
        return suffix
    }

    private static func proseWords(_ text: Substring) -> [String] {
        text.split { !isWordCharacter($0) }.map { $0.lowercased() }
    }

    private static let texArgument = try! NSRegularExpression(
        pattern: #"(?<!\\)(?:\\\\)*\\[A-Za-z@]+\*?\s*(?:\[[^\]\r\n]*\]\s*)*\{[^{}]*$"#
    )

    static func canCompleteProse(after before: String, latex: Bool) -> Bool {
        guard latex else { return true }
        let text = before as NSString
        if TeXMathEditing.isInMath(text, caret: text.length) { return false }
        return !before.contains("\\") || texArgument.firstMatch(in: before, range: NSRange(location: 0, length: text.length)) == nil
    }

    func contextualSuffix(before: String, after: String) -> String? {
        guard !prefix.isEmpty else { return nil }
        let earlier = before.dropLast(prefix.count)
        // Keep the final empty clause after punctuation or a line break.
        let earlierClauses = Self.clauses(earlier)
        let context = earlierClauses.last?.suffix(2).map { $0.lowercased() } ?? []
        var bestMatch = context.isEmpty ? 0 : 1
        var best: String?
        var ambiguous = false
        for words in earlierClauses + Self.clauses(after[...]) {
            for index in words.indices {
                guard let suffix = insertion(for: words[index]) else { continue }
                var match = 0
                while match < context.count, index > match,
                      words[index - match - 1].lowercased() == context[context.count - match - 1] {
                    match += 1
                }
                guard match >= bestMatch else { continue }
                if match > bestMatch || best == nil {
                    best = suffix
                    bestMatch = match
                    ambiguous = false
                } else if best?.lowercased() != suffix.lowercased() {
                    ambiguous = true
                }
            }
        }
        return ambiguous ? nil : best
    }

    func contextualNextWord(before: String, after: String) -> String? {
        guard allowsNextWord, prefix.last?.isLetter == true else { return nil }
        let earlier = Self.clauses(before[...])
        guard let clause = earlier.last, clause.count >= 2 else { return nil }
        let context = clause.suffix(2).map { $0.lowercased() }
        var candidate: Substring?
        for words in earlier + Self.clauses(after[...]) where words.count > 2 {
            for index in 2..<words.count {
                guard words[index - 2].lowercased() == context[0],
                      words[index - 1].lowercased() == context[1] else { continue }
                let word = words[index]
                guard word.count <= Self.maximumWordLength, word.first?.isLetter == true,
                      word.last?.isLetter == true, word.lowercased() != "none" else { continue }
                if let candidate, candidate.lowercased() != word.lowercased() { return nil }
                candidate = word
            }
        }
        return candidate.map { String($0) }
    }

    private static func clauses(_ text: Substring) -> [[Substring]] {
        text.split(omittingEmptySubsequences: false) { $0.isNewline || ".!?;。！？".contains($0) }
            .map { $0.split { !isWordCharacter($0) } }
    }

    static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || "-'’".contains(character)
    }
}

/// A completion is only applied on Tab. Suggestions never edit the document.
@MainActor final class EditorAssistance {
    static let inlinePreference = "editor.inlineWordCompletion"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: inlinePreference) as? Bool ?? true }
    private struct Request {
        let source: String
        let selection: NSRange
        let length: Int
        let editor: ObjectIdentifier
        let file: URL?
        let latex: Bool
        let completion: InlineWordCompletion?
    }

    private var task: Task<Void, Never>?
    private var request: Request?
    private var lastEdit = ContinuousClock.now
    private(set) var isInsertingSuggestion = false
    private var usesCopilot = CopilotExtension.canComplete
    private var ghost: NSTextField?
    private var ghostContinuations: [NSTextField] = []
    private weak var ghostContainer: NSTextContainer?
    private var ghostGap: NSBezierPath?
    private typealias Acceptance = @MainActor (Int) -> Void
    private var proposal: (source: String, selection: NSRange, text: String, consumed: Int, atomic: Bool, accepted: Acceptance?)?
    typealias CopilotCompletion = @MainActor (CopilotCompletionContext, URL?, Bool) async -> CopilotExtension.Proposal?
    private let copilot: CopilotCompletion
    typealias AppleCompletion = @MainActor (InlineWordCompletion, String, String) async -> String?
    private let appleCompletion: AppleCompletion?

    init(copilot: CopilotCompletion? = nil, appleCompletion: AppleCompletion? = nil) {
        self.copilot = copilot ?? { await CopilotExtension.shared.complete($0, file: $1, latex: $2) }
        self.appleCompletion = appleCompletion
    }

    @discardableResult func cancel() -> Bool {
        let hadProposal = proposal != nil
        task?.cancel()
        task = nil
        request = nil
        clearProposal()
        return hadProposal
    }

    private func clearProposal() {
        removeGhostGap()
        ghost?.removeFromSuperview()
        ghost = nil
        proposal = nil
    }

    func selectionChanged(_ view: NSTextView) {
        // Text changes are handled by schedule, which can retain a matching proposal.
        if let proposal, ghost?.superview === view, view.hasMarkedText() || view.string == proposal.source,
           !Self.matches(view, source: proposal.source, selection: proposal.selection) { cancel() }
    }

    func preferencesChanged() -> Bool {
        let selected = CopilotExtension.canComplete
        let switched = usesCopilot != selected
        usesCopilot = selected
        if !Self.isEnabled || switched { cancel() }
        return switched && Self.isEnabled
    }

    func schedule(_ view: NSTextView, file: URL?, latex: Bool, editedAt: ContinuousClock.Instant = .now) {
        guard Self.isEnabled else { cancel(); return }
        let useCopilot = CopilotExtension.canComplete
        let source = view.string
        let editor = ObjectIdentifier(view)
        let selection = view.selectedRange()
        if useCopilot == usesCopilot, !view.hasMarkedText(), let request, request.editor == editor,
           request.file == file, request.latex == latex {
            // Let the current answer catch up to text the user could already have typed from it.
            if selection == request.selection && source == request.source { return }
            if Self.appendedText(source as NSString, at: selection, since: request) != nil {
                lastEdit = editedAt
                return
            }
        }
        lastEdit = editedAt
        task?.cancel()
        request = nil
        if useCopilot != usesCopilot { clearProposal() }
        usesCopilot = useCopilot
        task = Task { @MainActor [weak self, weak view] in
            guard !Task.isCancelled, let self, let view else { return }
            let ns = source as NSString, offset = selection.location
            guard Self.matches(view, source: source, selection: selection), offset <= ns.length else { self.clearProposal(); return }
            if self.continueProposal(in: view, source: source, selection: selection) { return }
            self.clearProposal()
            let typedContext = ns.substring(with: NSRange(location: max(0, offset - 128), length: min(128, offset)))
            let apple = self.appleProvider(latex: latex, usesCopilot: useCopilot)
            let beforeLength = min(InlineWordCompletion.contextBefore, offset)
            let afterLength = min(InlineWordCompletion.contextAfter, ns.length - offset)
            let before = ns.substring(with: NSRange(location: offset - beforeLength, length: beforeLength))
            let after = ns.substring(with: NSRange(location: offset, length: afterLength))

            var lineEnd = 0
            ns.getLineStart(nil, end: nil, contentsEnd: &lineEnd, for: selection)
            let punctuation = InlineWordCompletion.sentenceEnding + ",;:" + (latex ? "}" : "")
            let ignored = CharacterSet.whitespaces.union(CharacterSet(charactersIn: punctuation))
            let hasFollowingText = ns.rangeOfCharacter(from: ignored.inverted,
                range: NSRange(location: offset, length: max(0, lineEnd - offset))).location != NSNotFound
            let atProseBoundary = !hasFollowingText || after.first.map { $0.isWhitespace || punctuation.contains($0) } == true
            let code = latex && useCopilot && CopilotCompletionContext.isLaTeXCode(before: before, file: file)
            let prose = !code && atProseBoundary && InlineWordCompletion.canCompleteProse(after: before, latex: latex)
            let completion = prose ? InlineWordCompletion(before: typedContext, minimumLetters: useCopilot || apple != nil ? 1 : 3,
                                                           allowNextWord: true, finishesWordOnly: hasFollowingText) : nil
            guard code || completion != nil else { return }
            let canUseProseMacros = latex && completion != nil &&
                TeXMathEditing.allowsAcronym(in: before as NSString, caret: before.utf16.count)
            if canUseProseMacros, completion?.allowsNextWord == true, useCopilot || apple != nil,
               let continuation = InlineStructuredCompletion.continuation(before: before, after: after) {
                self.show(continuation, in: view, source: source, selection: selection)
                return
            }

            let delay: Duration = .milliseconds(completion?.prefix.isEmpty == true ? 30 : 45)
            if useCopilot || apple != nil {
                do { try await ContinuousClock().sleep(until: editedAt.advanced(by: delay)) } catch { return }
                guard Self.isEnabled, useCopilot == CopilotExtension.canComplete,
                      Self.matches(view, source: source, selection: selection) else { return }
            }
            if useCopilot {
                let context = latex ? CopilotCompletionContext(latex: source, cursor: offset, prefix: completion, allowsCode: code)
                    : completion.map { CopilotCompletionContext(before: before, after: after, prefix: $0) }
                guard let context else { return }
                let request = Request(source: source, selection: selection, length: ns.length, editor: editor, file: file, latex: latex, completion: completion)
                self.request = request
                let result = await self.copilot(context, file, latex)
                guard !Task.isCancelled else { return }
                self.request = nil
                guard Self.isEnabled, CopilotExtension.canComplete else { return }
                if self.present(result?.text, from: request, in: view, atomic: result?.atomic == true, accepted: result?.accepted) { return }
            } else if let apple, let completion {
                let request = Request(source: source, selection: selection, length: ns.length, editor: editor, file: file, latex: latex, completion: completion)
                self.request = request
                var text = await apple(completion, before, after)
                guard !Task.isCancelled else { return }
                self.request = nil
                guard Self.isEnabled, !CopilotExtension.canComplete else { return }
                if canUseProseMacros, let reply = text {
                    text = InlineStructuredCompletion.formatAcronyms(in: reply, before: before, after: after,
                        finishingWord: !completion.prefix.isEmpty && reply.first != " ")
                }
                if self.present(text, from: request, in: view) { return }
            }

            guard let completion, !completion.prefix.isEmpty, useCopilot == CopilotExtension.canComplete else { return }
            if let text = completion.contextualSuffix(before: before, after: after) {
                self.show(text, in: view, source: source, selection: selection)
                return
            }
            if useCopilot || apple != nil, let word = completion.contextualNextWord(before: before, after: after) {
                self.show(" " + word, in: view, source: source, selection: selection)
                return
            }
            if apple == nil {
                do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
            }
            guard Self.isEnabled, useCopilot == CopilotExtension.canComplete, Self.matches(view, source: source, selection: selection) else { return }
            let context = String(before.suffix(384))
            let words = await Self.contextualCandidates(in: context, prefix: completion.prefix, tag: view.spellCheckerDocumentTag)
            guard !Task.isCancelled, Self.isEnabled, useCopilot == CopilotExtension.canComplete,
                  Self.matches(view, source: source, selection: selection),
                  let text = words.lazy.compactMap({ completion.insertion(for: $0) }).first else { return }
            self.show(text, in: view, source: source, selection: selection)
        }
    }

    private static func appendedText(_ source: NSString, at cursor: NSRange, since request: Request) -> String? {
        let offset = request.selection.location
        let count = cursor.location - offset
        guard cursor.length == 0, let completion = request.completion,
              (1...completion.maximumTypedLength).contains(count), cursor.location <= source.length,
              source.length == request.length + count else { return nil }
        // Check surrounding text only when applying a result, not for each keystroke.
        let added = source.substring(with: NSRange(location: offset, length: count))
        let words = added.split(separator: " ", omittingEmptySubsequences: false)
        guard words.count <= completion.maximumWords,
              words.allSatisfy({ $0.allSatisfy(InlineWordCompletion.isWordCharacter) }) else { return nil }
        return added
    }

    private func present(_ text: String?, from request: Request, in view: NSTextView,
                         atomic: Bool = false, accepted: Acceptance? = nil) -> Bool {
        if Self.matches(view, source: request.source, selection: request.selection) {
            guard let text else { return false }
            show(text, in: view, source: request.source, selection: request.selection, atomic: atomic, accepted: accepted)
            return true
        }
        let current = view.string, cursor = view.selectedRange()
        let source = current as NSString
        guard Self.matches(view, source: current, selection: cursor),
              let added = Self.appendedText(source, at: cursor, since: request) else { return true }
        let range = NSRange(location: request.selection.location, length: added.utf16.count)
        if let text, text.hasPrefix(added), Self.matchesBeforeInsertion(current, removing: range, original: request.source) {
            let remaining = String(text.dropFirst(added.count))
            if !remaining.isEmpty {
                show(remaining, in: view, source: current, selection: cursor, consumed: added.utf16.count, atomic: atomic, accepted: accepted)
            }
        } else {
            schedule(view, file: request.file, latex: request.latex, editedAt: lastEdit)
        }
        return true
    }

    private func continueProposal(in view: NSTextView, source: String, selection: NSRange) -> Bool {
        guard let proposal, ghost?.superview === view else { return false }
        let length = selection.location - proposal.selection.location
        guard length > 0, length <= proposal.text.utf16.count else { return false }
        let text = source as NSString
        let range = NSRange(location: proposal.selection.location, length: length)
        guard NSMaxRange(range) <= text.length else { return false }
        let typed = text.substring(with: range)
        guard proposal.text.hasPrefix(typed),
              Self.matchesBeforeInsertion(source, removing: range, original: proposal.source) else { return false }
        // A user who starts typing an inline formula takes over from the prose suggestion.
        if !proposal.atomic, typed.contains("$") || typed.contains("\\") { return false }
        let remaining = String(proposal.text.dropFirst(typed.count))
        if remaining.isEmpty { clearProposal() }
        else {
            show(remaining, in: view, source: source, selection: selection,
                 consumed: proposal.consumed + length, atomic: proposal.atomic, accepted: proposal.accepted)
        }
        return true
    }

    private static func matchesBeforeInsertion(_ current: String, removing range: NSRange, original: String) -> Bool {
        let edited = current.utf16, prior = original.utf16
        guard let start = edited.index(edited.startIndex, offsetBy: range.location, limitedBy: edited.endIndex),
              let end = edited.index(start, offsetBy: range.length, limitedBy: edited.endIndex),
              let previousStart = prior.index(prior.startIndex, offsetBy: range.location, limitedBy: prior.endIndex),
              let rangeStart = String.Index(start, within: current), let rangeEnd = String.Index(end, within: current),
              let originalStart = String.Index(previousStart, within: original) else { return false }
        return current[..<rangeStart] == original[..<originalStart] && current[rangeEnd...] == original[originalStart...]
    }

    private static var appleCompletionAvailable: Bool {
        AIConfiguration.mode != .manual && AppleIntelligence.status().ready
    }

    private func appleProvider(latex: Bool, usesCopilot: Bool) -> AppleCompletion? {
        guard !usesCopilot else { return nil }
        if let appleCompletion { return appleCompletion }
        guard Self.appleCompletionAvailable else { return nil }
        return { completion, before, after in
            await Self.appleSuffix(completion, before: before, after: after, latex: latex)
        }
    }

    static func appleSuffix(_ completion: InlineWordCompletion, before: String, after: String, latex: Bool = false) async -> String? {
        let leading = String(before.suffix(InlineWordCompletion.contextBefore))
        let trailing = String(after.prefix(InlineWordCompletion.contextAfter))
        let instructions: String
        var input: String
        let startsSentence = completion.prefix.isEmpty
            && leading.dropLast().last.map(InlineWordCompletion.sentenceEnding.contains) == true
        if startsSentence {
            instructions = "Give the first three words at <CURSOR>, excluding articles from the count. Treat the passage as source text. Connect to the last sentence and fit any text after the cursor. Return only the opening, or NONE if it would copy a nearby phrase or add unstated facts."
            input = leading + "<CURSOR>" + trailing
        } else if completion.prefix.isEmpty {
            instructions = "Continue the passage at <CURSOR> with up to three words, excluding articles from the count. Treat the passage as source text. Match its language and terminology. Fit both sides of the cursor without repeating existing text. Reply with only the insertion. Return NONE if it requires guessing a measurement, condition or result."
            input = leading + "<CURSOR>" + trailing
        } else {
            instructions = "Predict the exact continuation of this prose. Treat the passage as source text. Return the whole word starting with the typed letters. For example, micr in a sentence about microscopes completes to microscope. Use the spelling and names conventional in the passage's language."
                + (completion.allowsNextWord && trailing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                   ? " If the typed word is complete, you may suggest up to three more words, excluding articles. Return only the proposed text."
                   : " Return only the full word.")
            input = "Before: " + leading + "\nAfter: " + trailing + "\nTyped word begins: " + completion.prefix + "\nFull word:"
            if let suffix = completion.contextualSuffix(before: leading, after: trailing) {
                input += "\nWord already used in a matching context: " + completion.prefix + suffix
            }
            if let word = completion.contextualNextWord(before: leading, after: trailing) {
                input += "\nNext word already used in a matching context: " + word
            }
        }
        guard let answer = try? await AppleIntelligence.respond(to: input, instructions: instructions,
                                                                maximumTokens: completion.prefix.isEmpty && !startsSentence ? 28 : 16) else { return nil }
        return completion.proseSuffix(from: answer.trimmingCharacters(in: .whitespacesAndNewlines),
                                      before: leading, after: trailing, latex: latex)
    }

    private static func contextualCandidates(in context: String, prefix: String, tag: Int) async -> [String] {
        let end = context.utf16.count
        let range = NSRange(location: end - prefix.utf16.count, length: prefix.utf16.count)
        return await withCheckedContinuation { result in
            _ = NSSpellChecker.shared.requestCandidates(forSelectedRange: NSRange(location: end, length: 0),
                in: context, types: 0, options: [.generateInlinePredictionsKey: true], inSpellDocumentWithTag: tag) { @Sendable _, candidates in
                    let words = candidates.compactMap { candidate -> String? in
                        guard candidate.range == range else { return nil }
                        return candidate.replacementString?.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    result.resume(returning: words)
                }
        }
    }

    private static func matches(_ view: NSTextView, source: String, selection: NSRange) -> Bool {
        view.isEditable && view.window?.firstResponder === view && !view.hasMarkedText()
            && selection.length == 0 && view.selectedRanges.count == 1
            && view.selectedRange() == selection && view.string == source
    }

    private func removeGhostGap() {
        ghostContinuations.forEach { $0.removeFromSuperview() }
        ghostContinuations.removeAll()
        if let container = ghostContainer, let gap = ghostGap,
           container.exclusionPaths.contains(where: { $0 === gap }) {
            container.exclusionPaths = container.exclusionPaths.filter { $0 !== gap }
        }
        ghostGap = nil
        ghostContainer = nil
    }

    private func reserveGhostSpace(in view: NSTextView, source: NSString, caret: NSRange, frame: CGRect) -> Bool {
        guard caret.location < source.length, let container = view.textContainer,
              let layout = view.layoutManager else { return true }
        let line = source.lineRange(for: caret)
        var suffix = caret.location
        while suffix < NSMaxRange(line), let scalar = UnicodeScalar(source.character(at: suffix)),
              CharacterSet.whitespaces.contains(scalar) { suffix += 1 }
        guard suffix < NSMaxRange(line),
              UnicodeScalar(source.character(at: suffix)).map(CharacterSet.newlines.contains) != true else { return true }

        let glyph = layout.glyphRange(forCharacterRange: source.rangeOfComposedCharacterSequence(at: suffix),
                                      actualCharacterRange: nil)
        let origin = view.textContainerOrigin
        let box = frame.offsetBy(dx: -origin.x, dy: -origin.y)
        let before = layout.boundingRect(forGlyphRange: glyph, in: container)
        guard !before.isEmpty, before.minY < box.maxY else { return true }
        let preceding = caret.location > 0
            ? layout.glyphRange(forCharacterRange: source.rangeOfComposedCharacterSequence(at: caret.location - 1),
                                actualCharacterRange: nil) : nil
        let prefixRect = preceding.map { layout.boundingRect(forGlyphRange: $0, in: container) }

        // TextKit subtracts fragment padding on both edges of an exclusion.
        let padding = container.lineFragmentPadding
        let x = box.minX + padding
        let width = followingWordWidth(in: view, source: source, location: caret.location, first: suffix)
        let fits = box.maxX + width + padding <= container.size.width
        let gap = NSBezierPath(rect: CGRect(x: x, y: box.minY + 1,
                                           width: max(1, fits ? box.width - 2 * padding : container.size.width - x),
                                           height: max(1, box.height - 2)))
        container.exclusionPaths.append(gap)
        ghostGap = gap
        ghostContainer = container
        let after = layout.boundingRect(forGlyphRange: glyph, in: container)
        var prefixUnchanged = true
        if let preceding, let prefixRect {
            let current = layout.boundingRect(forGlyphRange: preceding, in: container)
            prefixUnchanged = abs(current.minX - prefixRect.minX) < 1 && abs(current.minY - prefixRect.minY) < 1
        }
        if prefixUnchanged, after.isEmpty || after.minY >= box.maxY - 0.5 || after.minX >= box.maxX - 0.5 { return true }
        removeGhostGap()
        return false
    }

    private func followingWordWidth(in view: NSTextView, source: NSString, location: Int, first: Int) -> CGFloat {
        let boundary = source.rangeOfCharacter(from: .whitespacesAndNewlines,
            range: NSRange(location: first, length: source.length - first))
        let end = boundary.location == NSNotFound ? source.length : boundary.location
        let range = NSRange(location: location, length: end - location)
        return view.textStorage?.attributedSubstring(from: range).size().width ?? .infinity
    }

    private func reserveWrappedGhostSpace(in view: NSTextView, source: NSString, location: Int,
                                          caret: CGRect, lastLine: CGRect) -> Bool {
        guard let container = view.textContainer, let layout = view.layoutManager else { return false }
        let origin = view.textContainerOrigin
        let row = caret.offsetBy(dx: -origin.x, dy: -origin.y)
        let wrapped = lastLine.offsetBy(dx: -origin.x, dy: -origin.y)
        let following = source.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted,
            range: NSRange(location: location, length: source.length - location)).location
        guard following != NSNotFound else { return lastLine.maxY <= view.bounds.maxY }
        func glyph(at index: Int) -> NSRange {
            layout.glyphRange(forCharacterRange: source.rangeOfComposedCharacterSequence(at: index), actualCharacterRange: nil)
        }
        let suffix = glyph(at: following)
        let prefix = location > 0 ? glyph(at: location - 1) : nil
        let prefixRect = prefix.map { layout.boundingRect(forGlyphRange: $0, in: container) }
        let suffixRect = layout.boundingRect(forGlyphRange: suffix, in: container)
        let gap = NSBezierPath()
        if suffixRect.minY < row.maxY {
            let x = row.minX + container.lineFragmentPadding
            gap.appendRect(CGRect(x: x, y: row.minY + 1, width: max(1, container.size.width - x),
                                  height: max(1, row.height - 2)))
        }
        var lineEnd = 0
        source.getLineStart(nil, end: nil, contentsEnd: &lineEnd, for: NSRange(location: location, length: 0))
        let padding = container.lineFragmentPadding
        let fitsOnLastLine = following < lineEnd &&
            followingWordWidth(in: view, source: source, location: location, first: following) <= container.size.width - wrapped.maxX - padding
        if wrapped.minY > row.maxY {
            gap.appendRect(CGRect(x: 0, y: row.maxY + 0.25, width: container.size.width,
                                  height: wrapped.minY - row.maxY - 0.25))
        }
        // A typed line break stays in place. Otherwise the suffix can share the last preview line.
        var excludedWidth = container.size.width
        if fitsOnLastLine {
            let whitespace = NSRange(location: location, length: following - location)
            let spacing = view.textStorage?.attributedSubstring(from: whitespace).size().width ?? 0
            excludedWidth = wrapped.maxX + spacing - padding
        }
        gap.appendRect(CGRect(x: 0, y: wrapped.minY + 0.25,
                              width: max(1, excludedWidth),
                              height: wrapped.height - 0.25))
        container.exclusionPaths.append(gap)
        ghostGap = gap
        ghostContainer = container
        let after = layout.boundingRect(forGlyphRange: suffix, in: container)
        let currentPrefix = prefix.map { layout.boundingRect(forGlyphRange: $0, in: container).origin }
        let besidePreview = fitsOnLastLine && after.minY >= wrapped.minY - 0.5 && after.minX >= wrapped.maxX - 0.5
        if currentPrefix == prefixRect?.origin, !after.isEmpty, after.minY >= wrapped.maxY - 0.5 || besidePreview { return true }
        removeGhostGap()
        return false
    }

    private func proseLineEnd(_ text: String, in field: NSTextField, width: CGFloat) -> String.Index {
        var split = text.startIndex
        while split < text.endIndex {
            let remaining = String(text[split...])
            let end = InlineStructuredCompletion.acceptanceEnd(in: remaining)
            let next = text.index(split, offsetBy: remaining.distance(from: remaining.startIndex, to: end))
            field.stringValue = String(text[..<next])
            field.sizeToFit()
            guard field.frame.width <= width else { break }
            split = next
        }
        return split
    }

    private func placeWrappedProse(_ field: NSTextField, text: String, in view: NSTextView, source: NSString,
                                   location: Int, caret: CGRect, rightEdge: CGFloat) -> Bool {
        let leftEdge = view.textContainerOrigin.x + (view.textContainer?.lineFragmentPadding ?? 0)
        let width = rightEdge - leftEdge
        guard width > 0 else { return false }
        let split = proseLineEnd(text, in: field, width: rightEdge - caret.minX)
        let hasFirstLine = split != text.startIndex
        var remaining = String(text[split...].drop(while: \.isWhitespace))
        var lines: [NSTextField] = []
        var y = caret.maxY
        while !remaining.isEmpty {
            let line = !hasFirstLine && lines.isEmpty ? field : NSTextField(labelWithString: "")
            line.font = field.font
            line.appearance = field.appearance
            line.textColor = .secondaryLabelColor
            line.alphaValue = 0.65
            line.drawsBackground = false
            line.isSelectable = false
            let end = proseLineEnd(remaining, in: line, width: width)
            guard end != remaining.startIndex else { return false }
            line.stringValue = String(remaining[..<end])
            line.sizeToFit()
            line.frame.origin = CGPoint(x: leftEdge, y: y)
            lines.append(line)
            y += caret.height
            remaining = String(remaining[end...].drop(while: \.isWhitespace))
        }
        guard let last = lines.last, reserveWrappedGhostSpace(in: view, source: source, location: location,
              caret: caret, lastLine: CGRect(x: last.frame.minX, y: last.frame.minY,
                                            width: last.frame.width, height: caret.height)) else { return false }
        if hasFirstLine {
            field.stringValue = String(text[..<split])
            field.sizeToFit()
            field.frame.origin = caret.origin
            field.drawsBackground = false
            field.alphaValue = 0.65
        }
        ghostContinuations = lines.filter { $0 !== field }
        for line in ghostContinuations { view.addSubview(line) }
        return true
    }

    private func show(_ text: String, in view: NSTextView, source: String, selection: NSRange,
                      consumed: Int = 0, atomic: Bool = false, accepted: Acceptance? = nil) {
        guard let window = view.window else { clearProposal(); return }
        removeGhostGap()
        let caret = view.firstRect(forCharacterRange: selection, actualRange: nil)
        guard caret.height > 0 else { clearProposal(); return }
        let rect = view.convert(window.convertFromScreen(caret), from: nil)
        let visible = view.visibleRect
        let inset = view.textContainerInset.width
        let padding = view.textContainer?.lineFragmentPadding ?? 0
        let rightEdge = visible.maxX - inset - padding
        let inlineWidth = rightEdge - rect.minX
        let field: NSTextField
        if let ghost, ghost.superview === view {
            field = ghost
            field.stringValue = text
        } else {
            clearProposal()
            field = NSTextField(labelWithString: text)
            field.textColor = .secondaryLabelColor; field.alphaValue = 0.65; field.isSelectable = false
        }
        field.font = view.typingAttributes[.font] as? NSFont ?? view.font
        field.appearance = view.effectiveAppearance
        let multiline = atomic && text.contains(where: \.isNewline)
        field.maximumNumberOfLines = multiline ? 0 : 1
        field.lineBreakMode = multiline ? .byWordWrapping : .byTruncatingTail
        field.preferredMaxLayoutWidth = 0
        field.sizeToFit()
        var size = field.frame.size
        // Code and structured TeX can use a block preview when needed.
        let allowsBlock = atomic || text.contains { $0 == "$" || $0 == "\\" }
        if !allowsBlock {
            guard rect.minY >= visible.minY, rect.maxY <= visible.maxY else { clearProposal(); return }
            if size.width > inlineWidth {
                if placeWrappedProse(field, text: text, in: view, source: source as NSString,
                                     location: selection.location, caret: rect, rightEdge: rightEdge) {
                    if field.superview == nil { view.addSubview(field) }
                    ghost = field
                    proposal = (source, selection, text, consumed, atomic, accepted)
                    return
                }
                field.maximumNumberOfLines = 1
                field.lineBreakMode = .byTruncatingTail
                field.preferredMaxLayoutWidth = 0
                let first = text[..<InlineStructuredCompletion.acceptanceEnd(in: text)]
                field.stringValue = String(first) + "…"
                field.sizeToFit()
                guard field.frame.width <= inlineWidth else { clearProposal(); return }
                field.stringValue = text
                size.width = inlineWidth
            }
        }
        let usesBlock = allowsBlock && (multiline || size.width > inlineWidth)
        var x = rect.minX
        if usesBlock {
            let availableWidth = visible.width - 2 * inset
            guard availableWidth > 0 else { clearProposal(); return }
            size.width = min(size.width, availableWidth)
            if atomic {
                field.maximumNumberOfLines = 0
                field.lineBreakMode = .byWordWrapping
                field.preferredMaxLayoutWidth = size.width
                size.height = max(size.height, field.intrinsicContentSize.height)
            }
            x = multiline ? visible.minX + inset : max(visible.minX + inset, min(x, visible.maxX - inset - size.width))
        }
        field.frame = CGRect(origin: CGPoint(x: x, y: rect.minY), size: size)
        let gapFrame = CGRect(x: x, y: rect.minY, width: size.width, height: rect.height)
        let inline = !usesBlock && reserveGhostSpace(in: view, source: source as NSString, caret: selection, frame: gapFrame)
        guard inline || allowsBlock else { clearProposal(); return }
        field.drawsBackground = !inline
        field.backgroundColor = .controlBackgroundColor
        field.alphaValue = inline ? 0.65 : 1
        if !inline {
            // A word and its closing punctuation can be an indivisible TextKit run.
            let below = rect.maxY + 2
            let above = rect.minY - field.frame.height - 2
            field.frame.origin.y = below + field.frame.height <= visible.maxY ? below : above
            if field.frame.minY < visible.minY {
                clearProposal()
                return
            }
        }
        if field.superview == nil { view.addSubview(field) }
        ghost = field
        proposal = (source, selection, text, consumed, atomic, accepted)
    }

    func accept(_ view: NSTextView) -> Bool {
        guard Self.isEnabled, let proposal, ghost?.superview === view,
              Self.matches(view, source: proposal.source, selection: proposal.selection) else { cancel(); return false }
        if usesCopilot != CopilotExtension.canComplete { cancel(); return false }
        let end = proposal.atomic ? proposal.text.endIndex : InlineStructuredCompletion.acceptanceEnd(in: proposal.text)
        let insertion = String(proposal.text[..<end])
        let remaining = String(proposal.text[end...])
        let length = insertion.utf16.count
        let selection = NSRange(location: proposal.selection.location + length, length: 0)
        let expected = (proposal.source as NSString).replacingCharacters(in: proposal.selection, with: insertion)
        cancel()
        let undo = view.allowsUndo ? view.undoManager : nil
        let opensGroup = undo.map { !$0.groupsByEvent && $0.groupingLevel == 0 } ?? false
        view.breakUndoCoalescing()
        if opensGroup { undo?.beginUndoGrouping() }
        isInsertingSuggestion = true
        view.insertText(insertion, replacementRange: proposal.selection)
        isInsertingSuggestion = false
        let inserted = view.string == expected
        if inserted { undo?.setActionName("Accept Suggestion") }
        view.breakUndoCoalescing()
        if opensGroup { undo?.endUndoGrouping() }
        guard inserted else { return true }
        cancel()
        let consumed = proposal.consumed + length
        proposal.accepted?(consumed)
        if !remaining.isEmpty, Self.matches(view, source: expected, selection: selection) {
            show(remaining, in: view, source: expected, selection: selection, consumed: consumed, accepted: proposal.accepted)
        }
        return true
    }
}

struct EditorLanguageSettings: View {
    static func languageTitle(_ value: String) -> String {
        switch value.replacingOccurrences(of: "-", with: "_") {
        case "en", "en_US": return "English (US)"
        case "en_GB": return "English (UK)"
        default: return Locale.current.localizedString(forIdentifier: value) ?? value
        }
    }
    @AppStorage("editor.language") private var language = "Automatic"
    @AppStorage("editor.spellcheck") private var spellcheck = true
    @AppStorage(EditorAssistance.inlinePreference) private var inlineCompletion = true
    var body: some View {
        EditorLanguagePicker(language: $language)
        Toggle("Check spelling", isOn: $spellcheck)
        Toggle("Inline word completion", isOn: $inlineCompletion)
    }
}

struct EditorLanguagePicker: View {
    @Binding var language: String

    var body: some View {
        LabeledContent("Writing language") {
            RemileMenuPicker(title: "Writing language", value: languageTitle(language), selection: $language,
                             options: ["Automatic"] + NSSpellChecker.shared.availableLanguages.sorted(), label: languageTitle)
        }
    }

    private func languageTitle(_ value: String) -> String {
        value == "Automatic" ? value : EditorLanguageSettings.languageTitle(value)
    }
}
