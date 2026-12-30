import SwiftUI
import AppKit

@MainActor final class EditorWritingReview: ObservableObject {
    struct Request: Equatable {
        var file: String? = nil
        let source: String
        let enabled: Bool
        let language: String
        let dictionary: String
    }
    struct Issue: Identifiable {
        let range: NSRange
        let message: String
        var replacement: String?
        var alternatives: [String] = []
        var id: Int { range.location }
        var isSpelling: Bool { message == "Spelling" }
    }
    @Published var issues: [Issue] = []
    @Published var checking = false
    @Published var presented = false
    private let suggestionPanel = RemileDropdownPanel<EmptyView>.Coordinator()
    private var suggestion: WritingWordState?
    private var proofreadingTask: Task<Void, Never>?
    private var generation = UUID()
    private(set) var source = ""
    func check(_ source: String, enabled: Bool, language: String, editor: MarkdownEditorController) async {
        dismissSuggestion()
        let token = UUID(); generation = token; self.source = source
        issues = []; editor.writingIssues = []; checking = enabled
        guard enabled, !source.isEmpty else { checking = false; return }
        do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
        guard !Task.isCancelled else { return }
        let excluded = EditorSpellcheck.excluded(source), masked = NSMutableString(string: source)
        for range in excluded { masked.replaceCharacters(in: range, with: String(repeating: " ", count: range.length)) }
        var options: [NSSpellChecker.OptionKey: Any] = [:]
        if language != "Automatic" { options[.orthography] = NSOrthography.defaultOrthography(forLanguage: language) }
        let text = masked as String
        let tag = editor.textView?.spellCheckerDocumentTag ?? 0
        NSSpellChecker.shared.requestChecking(of: text, range: NSRange(location: 0, length: masked.length), types: NSTextCheckingResult.CheckingType.spelling.rawValue | NSTextCheckingResult.CheckingType.grammar.rawValue, options: options, inSpellDocumentWithTag: tag) { [weak self, weak editor] _, results, _, _ in
            Task { @MainActor in
                guard let self, self.generation == token, let editor else { return }
                var issues: [Issue] = []
                let dictionary = EditorDictionary.current
                let original = source as NSString
                for result in dictionary.checkingResults(Array(results.prefix(100)), in: original)
                    where EditorSpellcheck.accepts(result.range, excluded: excluded) {
                    if result.resultType == .spelling {
                        let choices = NSSpellChecker.shared.guesses(forWordRange: result.range, in: source, language: language == "Automatic" ? nil : language, inSpellDocumentWithTag: tag) ?? []
                        issues.append(.init(range: result.range, message: "Spelling", replacement: choices.first, alternatives: Array(choices.prefix(3))))
                    } else if result.resultType == .grammar {
                        for detail in result.grammarDetails ?? [] {
                            guard let relative = detail[NSGrammarRange] as? NSValue else { continue }
                            let range = NSRange(location: result.range.location + relative.rangeValue.location, length: relative.rangeValue.length)
                            guard NSMaxRange(range) <= (source as NSString).length, EditorSpellcheck.accepts(range, excluded: excluded) else { continue }
                            issues.append(.init(range: range, message: "Grammar", replacement: (detail[NSGrammarCorrections] as? [String])?.first, alternatives: Array(((detail[NSGrammarCorrections] as? [String]) ?? []).prefix(3))))
                        }
                    }
                }
                for range in EditorSpellcheck.sentenceOpenings(source) where !dictionary.protects(range, in: original)
                    && !issues.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) {
                    let word = (source as NSString).substring(with: range)
                    issues.append(.init(range: range, message: "Grammar", replacement: word.prefix(1).uppercased() + word.dropFirst()))
                }
                var seen = Set<Int>()
                self.issues = Array(issues.sorted { $0.range.location < $1.range.location }.filter { seen.insert($0.range.location).inserted }.prefix(100))
                self.checking = false; editor.writingIssues = self.issues
            }
        }
    }
    func dismissSuggestion() {
        proofreadingTask?.cancel()
        proofreadingTask = nil
        suggestion = nil
        suggestionPanel.close()
    }
    func pauseChecking() {
        generation = UUID()
        if checking { checking = false }
        dismissSuggestion()
    }
    func suggestSpelling(_ range: NSRange, in view: NSTextView, editor: MarkdownEditorController) -> Bool {
        guard view.isEditable, editor.spellingEnabled, !view.hasMarkedText(),
              range.location != NSNotFound, (1...128).contains(range.length) else { return false }
        let expected = view.string, source = expected as NSString
        guard NSMaxRange(range) <= source.length,
              EditorSpellcheck.accepts(range, excluded: editor.spellingExclusions(in: expected)),
              !EditorDictionary.current.protects(range, in: source),
              let word = EditorDictionary.term(source.substring(with: range)) else { return false }
        let setting = UserDefaults.standard.string(forKey: "editor.language") ?? "Automatic"
        let language = setting == "Automatic" ? nil : setting
        let checker = NSSpellChecker.shared, tag = view.spellCheckerDocumentTag
        let flagged = self.source == expected ? issues.first { $0.range == range && $0.isSpelling } : nil
        let choices: [String]
        if let flagged {
            choices = flagged.alternatives
        } else {
            let line = source.lineRange(for: range)
            let selection = NSRange(location: range.location - line.location, length: range.length)
            let text = source.substring(with: line)
            let preceding = max(0, selection.location - 1)
            let start = (text as NSString).rangeOfComposedCharacterSequence(at: preceding).location
            let misspelling = checker.checkSpelling(of: text, startingAt: start, language: language, wrap: false, inSpellDocumentWithTag: tag, wordCount: nil)
            guard misspelling == selection else { return false }
            choices = Array((checker.guesses(forWordRange: selection, in: text, language: language, inSpellDocumentWithTag: tag) ?? []).prefix(3))
        }
        dismissSuggestion()
        let state = WritingWordState(); state.title = "Spelling"; state.choices = choices
        return showSuggestion(state, range: range, in: view, editor: editor, addToDictionary: { [weak self, weak view] in
            guard let view, view.isEditable, view.string == expected,
                  EditorDictionary.current.adding(word) != nil else { return }
            EditorDictionaryStore.shared.change(word)
            view.setSpellingState(0, range: range)
            self?.dismissSuggestion()
        })
    }

    func proofread(_ range: NSRange, in view: NSTextView, editor: MarkdownEditorController) {
        guard range.location != NSNotFound, range.length > 0, range.length <= 2000, NSMaxRange(range) <= (view.string as NSString).length, WritingProofreading.enabled else { return }
        dismissSuggestion()
        let expected = view.string, selected = (view.string as NSString).substring(with: range)
        guard !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let state = WritingWordState(); state.title = "Grammar · " + WritingProofreading.provider; state.width = 360
        guard showSuggestion(state, range: range, in: view, editor: editor) else { return }
        guard EditorSpellcheck.accepts(range, excluded: EditorSpellcheck.excluded(expected)) else { state.detail = "Select prose without code, maths or TeX commands."; return }
        state.loading = true
        proofreadingTask = Task { @MainActor [weak self, weak state, weak view] in
            do {
                let result = try await WritingProofreading.suggest(text: selected)
                let choices = result.choices
                guard !Task.isCancelled, let state, self?.suggestion === state, view?.string == expected else { return }
                state.title = "Grammar · " + result.provider
                state.choices = Array(choices.filter { !$0.isEmpty && $0 != selected && $0.utf16.count <= 4000 && !$0.contains("\\") && !$0.contains("$") && !$0.lowercased().contains("<source") && !$0.lowercased().contains("</source") }.prefix(3))
                state.loading = false
                state.detail = "No grammar changes suggested."
            } catch {
                guard !Task.isCancelled, let state, self?.suggestion === state else { return }
                state.loading = false; state.detail = error.localizedDescription
            }
        }
    }

    private func showSuggestion(_ state: WritingWordState, range: NSRange, in view: NSTextView, editor: MarkdownEditorController,
                                addToDictionary: (() -> Void)? = nil) -> Bool {
        guard let layout = view.layoutManager, let container = view.textContainer, view.window != nil else { return false }
        var anchor = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
        anchor.origin.x += view.textContainerOrigin.x; anchor.origin.y += view.textContainerOrigin.y
        anchor = anchor.intersection(view.visibleRect)
        guard !anchor.isEmpty else { return false }
        let expected = view.string
        let theme = editor.visualTheme
        let dark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let content = WritingWordSuggestion(state: state, addToDictionary: addToDictionary, resize: { [weak suggestionPanel] in
            Task { @MainActor in suggestionPanel?.refit(edge: .bottom) }
        }) { [weak self, weak editor, weak view] replacement in
            if view?.isEditable == true { editor?.replaceWritingIssue(range, with: replacement, source: expected) }
            self?.dismissSuggestion()
        }
        .modifier(RemileMenuSurface(theme: theme))
        .environment(\.workspaceVisualTheme, theme)
        .environment(\.colorScheme, dark ? .dark : .light)
        suggestion = state
        suggestionPanel.isPresented = Binding(get: { [weak self, weak state] in
            guard let state else { return false }
            return self?.suggestion === state
        }, set: { [weak self, weak state] shown in
            guard !shown, let state, self?.suggestion === state else { return }
            self?.dismissSuggestion()
        })
        suggestionPanel.present(content, from: view, edge: .bottom, nativeShadow: theme == .retro, relativeTo: anchor)
        return true
    }
}

struct EditorWritingReviewButton: View {
    @Environment(\.workspaceVisualTheme) private var theme
    @AppStorage("editor.language") private var language = "Automatic"
    @ObservedObject var review: EditorWritingReview
    let editor: MarkdownEditorController
    var reveal: () -> Void = {}
    var body: some View {
        Button { review.presented.toggle() } label: {
            HStack(spacing: 4) { SymbolIcon(systemName: "text.badge.checkmark"); if !review.issues.isEmpty { Text("\(review.issues.count)").monospacedDigit() } }
        }.remileHelp("Spelling and grammar").accessibilityLabel("Spelling and grammar")
            .remilePopover(isPresented: $review.presented, dismissOnTriggerClick: true) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Spelling and grammar").font(theme.panelHeadingFont).accessibilityAddTraits(.isHeader)
                    EditorLanguagePicker(language: $language)
                    if review.checking { RemileProgress("Checking…").controlSize(.small) }
                    else if review.issues.isEmpty { Text("No suggestions").foregroundStyle(.secondary) }
                    else { ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(review.issues) { issue in
                                VStack(alignment: .leading, spacing: 5) {
                                    let source = review.source as NSString
                                    let valid = issue.range.location >= 0 && NSMaxRange(issue.range) <= source.length
                                    let phrase = valid ? source.substring(with: issue.range) : issue.message
                                    Button {
                                        reveal()
                                        Task { @MainActor in
                                            await Task.yield()
                                            editor.selectWritingIssue(issue.range, source: review.source)
                                        }
                                    } label: {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(phrase).font(RemileType.callout.weight(.medium)).lineLimit(2)
                                            Text(issue.message).font(RemileType.caption).foregroundStyle(.secondary)
                                        }.frame(maxWidth: .infinity, alignment: .leading)
                                    }.buttonStyle(.plain).remileHelp("Show in source")
                                    if let replacement = issue.replacement {
                                        Button("Use “\(replacement)”") {
                                            reveal()
                                            Task { @MainActor in
                                                await Task.yield()
                                                editor.replaceWritingIssue(issue.range, with: replacement, source: review.source)
                                                review.presented = false
                                            }
                                        }
                                    }
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 280) }
                }.padding(18).frame(width: 320).font(theme.controlFont).background(theme.surface)
            }
    }
}

@MainActor private final class WritingWordState: ObservableObject {
    @Published var title = ""
    var width: CGFloat = 220
    @Published var choices: [String] = []
    @Published var loading = false
    @Published var detail: String?
}
private struct WritingWordSuggestion: View {
    @ObservedObject var state: WritingWordState
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.workspaceVisualTheme) private var theme
    let addToDictionary: (() -> Void)?
    let resize: () -> Void
    let apply: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(state.title).foregroundStyle(theme.secondaryInk)
            if state.loading {
                HStack(spacing: RemileControl.spacing) {
                    RemileProgress().controlSize(.small).accessibilityHidden(true)
                    Text("Finding suggestions…").foregroundStyle(theme.secondaryInk)
                }
            }
            else if state.choices.isEmpty && addToDictionary == nil {
                Text(state.detail ?? "No suggestions").foregroundStyle(theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(state.choices.enumerated()), id: \.offset) { _, choice in
                Button { apply(choice) } label: {
                    Text(choice).font(theme.controlFont.weight(.medium)).lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).remileHelp(choice)
            }
            if let addToDictionary {
                if !state.choices.isEmpty {
                    Rectangle().fill(RemileStyle.divider(contrast)).frame(height: 1).accessibilityHidden(true)
                }
                Button(action: addToDictionary) {
                    SymbolLabel("Add to Dictionary", systemImage: "text.book.closed")
                        .labelStyle(SymbolLabelStyle())
                }
                .buttonStyle(RemileActionStyle(emphasis: .quiet))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(14).frame(width: state.width)
            .font(theme.controlFont).foregroundStyle(theme.ink).tint(theme.accent).background(theme.field)
            .overlay {
                if theme == .retro {
                    Rectangle().strokeBorder(RemileStyle.divider(contrast)).allowsHitTesting(false)
                }
            }
            .onChange(of: state.loading) { _, _ in resize() }
    }
}
