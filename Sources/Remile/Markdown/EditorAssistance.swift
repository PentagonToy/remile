import AppKit
import SwiftUI

struct InlineWordCompletion {
    let prefix: String

    init?(before: String) {
        let prefix = String(before.reversed().prefix(48).prefix(while: Self.isWordCharacter).reversed())
        guard (3...47).contains(prefix.count), prefix.first?.isLetter == true,
              before.dropLast(prefix.count).last != "\\" else { return nil }
        self.prefix = prefix
    }

    func insertion(for word: some StringProtocol) -> String? {
        guard word.count <= 48, word.count > prefix.count, word.last?.isLetter == true,
              word.prefix(prefix.count).lowercased() == prefix.lowercased(),
              word.allSatisfy(Self.isWordCharacter) else { return nil }
        return String(word.dropFirst(prefix.count))
    }

    func contextualSuffix(before: String, after: String) -> String? {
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

    private static func clauses(_ text: Substring) -> [[Substring]] {
        text.split(omittingEmptySubsequences: false) { $0.isNewline || ".!?;。！？".contains($0) }
            .map { $0.split { !isWordCharacter($0) } }
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || "-'’".contains(character)
    }
}

/// A completion is only applied on Tab. Suggestions never edit the document.
@MainActor final class EditorAssistance {
    static let inlinePreference = "editor.inlineWordCompletion"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: inlinePreference) as? Bool ?? true }
    private var task: Task<Void, Never>?
    private var ghost: NSTextField?
    private var proposal: (source: String, selection: NSRange, text: String)?

    func cancel() { task?.cancel(); task = nil; ghost?.removeFromSuperview(); ghost = nil; proposal = nil }

    func selectionChanged(_ view: NSTextView) {
        if let proposal, !Self.matches(view, source: proposal.source, selection: proposal.selection) { cancel() }
    }

    func preferencesChanged() {
        if !Self.isEnabled { cancel() }
    }

    func schedule(_ view: NSTextView) {
        cancel()
        guard Self.isEnabled else { return }
        let source = view.string
        task = Task { @MainActor [weak self, weak view] in
            guard !Task.isCancelled, let self, let view else { return }
            let selection = view.selectedRange()
            let ns = source as NSString, offset = selection.location
            guard Self.matches(view, source: source, selection: selection), offset <= ns.length else { return }
            let typedContext = ns.substring(with: NSRange(location: max(0, offset - 128), length: min(128, offset)))
            guard let completion = InlineWordCompletion(before: typedContext) else { return }

            var lineEnd = 0
            ns.getLineStart(nil, end: nil, contentsEnd: &lineEnd, for: selection)
            let remaining = ns.substring(with: NSRange(location: offset, length: max(0, lineEnd - offset)))
            guard remaining.allSatisfy({ $0.isWhitespace }) else { return }
            let before = ns.substring(with: NSRange(location: max(0, offset - 8_000), length: min(8_000, offset)))
            let after = ns.substring(with: NSRange(location: offset, length: min(8_000, ns.length - offset)))
            if let text = completion.contextualSuffix(before: before, after: after) {
                self.show(text, in: view, source: source, selection: selection)
                return
            }

            do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
            guard Self.isEnabled, Self.matches(view, source: source, selection: selection) else { return }
            let context = String(before.suffix(384))
            let words = await Self.contextualCandidates(in: context, prefix: completion.prefix, tag: view.spellCheckerDocumentTag)
            guard !Task.isCancelled, Self.isEnabled, Self.matches(view, source: source, selection: selection),
                  let text = words.lazy.compactMap({ completion.insertion(for: $0) }).first else { return }
            self.show(text, in: view, source: source, selection: selection)
        }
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

    private func show(_ text: String, in view: NSTextView, source: String, selection: NSRange) {
        guard let window = view.window, let layout = view.layoutManager, let container = view.textContainer else { return }
        layout.ensureLayout(for: container)
        let caret = view.firstRect(forCharacterRange: selection, actualRange: nil)
        guard caret.height > 0 else { return }
        let rect = view.convert(window.convertFromScreen(caret), from: nil)
        let field = NSTextField(labelWithString: text)
        field.font = view.font; field.textColor = .secondaryLabelColor; field.alphaValue = 0.65; field.isSelectable = false
        field.sizeToFit(); field.frame.origin = NSPoint(x: rect.minX, y: rect.minY)
        view.addSubview(field); ghost = field; proposal = (source, selection, text)
    }

    func accept(_ view: NSTextView) -> Bool {
        guard Self.isEnabled, let proposal,
              Self.matches(view, source: proposal.source, selection: proposal.selection) else { cancel(); return false }
        cancel(); view.breakUndoCoalescing(); view.insertText(proposal.text, replacementRange: proposal.selection); view.undoManager?.setActionName("Accept Suggestion"); view.breakUndoCoalescing(); return true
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
        Picker("Writing language", selection: $language) {
            Text("Automatic").tag("Automatic")
            ForEach(NSSpellChecker.shared.availableLanguages.sorted(), id: \.self) { value in Text(Self.languageTitle(value)).tag(value) }
        }
        Toggle("Check spelling", isOn: $spellcheck)
        Toggle("Inline word completion", isOn: $inlineCompletion)
    }
}
