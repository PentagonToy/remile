import AppKit
import Combine
import SwiftUI

@MainActor
final class MarkdownEditorController: NSObject, ObservableObject, NSTextViewDelegate {
    private(set) var scroll: NSScrollView?
    private(set) var textView: NSTextView?
    weak var writingReview: EditorWritingReview?
    var writingIssues: [EditorWritingReview.Issue] = [] { didSet { scheduleStyle() } }
    var texTheme: TeXEditorTheme?
    var completionFile: URL?
    var externalRanges: [NSRange] = [] { didSet { if oldValue != externalRanges { scheduleStyle() } } }
    var showExternalEdits = false { didSet { if oldValue != showExternalEdits { scheduleStyle() } } }
    var syncToPreview: ((Int) -> Void)?
    var sourceSyncHint: TeXSync.TextHint? {
        guard let view = textView else { return nil }
        return TeXSync.hint(in: view.string, offset: view.selectedRange().location)
    }
    var inspectCitation: ((String) -> Void)?
    var citationCompletion: ((String, NSRange, Bool) async -> EditorCompletion.Context?)?
    var prepareCitation: ((EditorCompletion.Item) throws -> Void)?
    var citationFailure: ((String) -> Void)?
    private let completion = EditorCompletionPanel()
    private var completionTask: Task<Void, Never>?
    // Keep an empty next slot out of the source until another citation is entered.
    private var citationContinuation: (source: String, selection: NSRange)?
    private var pendingFind: NSTextFinder.Action?
    private var pendingCompletion = false
    let findState = EditorFindState()
    private var findHost: NSHostingView<EditorFindBar>?
    private var draftNotice: NSView?
    private var focusMode = false
    private static let markdownPatterns = ["(?m)^#{1,6}\\s+.*$", "`[^`\\n]+`", "\\*\\*[^*\\n]+\\*\\*", "\\[[^]\\n]+\\]\\([^\\n)]+\\)"].compactMap { try? NSRegularExpression(pattern: $0) }
    private var appliedTheme: String?
    private var hasStyled = false
    private var documentID: String?
    let mathPreview = TeXMathPreviewState()
    private var equationPreviewEnabled = true
    private var pairing = false
    private let assistance = EditorAssistance()
    private var flashTask: Task<Void, Never>?
    private var flashRange = NSRange(location: 0, length: 0)
    private var flashColour = RemileStyle.amber
    private var pendingLocation: (Int, String)?
    var changed: (String) -> Void = { _ in }
    private var styling: Task<Void, Never>?
    private var styledRange = NSRange(location: 0, length: 0)
    private var scrollObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    private var networkObserver: AnyCancellable?
    private var appliedLanguage: String?
    private var appliedDictionary: [String] = []
    private var spellingSource = ""
    private var spellingExcluded: [NSRange] = []
    var spellingEnabled: Bool {
        let key = texTheme == nil ? "markdown.spellcheck" : "editor.spellcheck"
        return UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
    func makeView() -> NSScrollView {
        if let scroll { scroll.removeFromSuperview(); return scroll }
        let scroll = NSScrollView(); scroll.borderType = .noBorder; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.findBarPosition = .belowContent
        scroll.clipsToBounds = true
        let view = MarkdownSourceTextView(frame: .zero)
        view.textContainer?.replaceLayoutManager(EditorSpellingLayout())
        view.layoutManager?.delegate = EditorSpellingMarks.source
        view.isRichText = false; view.allowsUndo = true; view.usesFindBar = true; view.isIncrementalSearchingEnabled = true
        view.isAutomaticQuoteSubstitutionEnabled = false; view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false; view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.inlinePredictionType = .no
        view.isVerticallyResizable = true; view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]; view.minSize = NSSize(width: 0, height: 0); view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true; view.textContainerInset = NSSize(width: 24, height: 24)
        view.delegate = self; view.setAccessibilityLabel("Markdown source")
        view.backgroundColor = NSColor(RemileStyle.surface); view.textColor = NSColor(RemileStyle.ink)
        view.sourceInteraction = { [weak self] in self?.fadeFlash(); self?.writingReview?.dismissSuggestion(); self?.dismissDraftNotice() }
        view.inspectCitation = { [weak self] key in self?.inspectCitation?(key) }
        view.proofreadSelection = { [weak self, weak view] range in
            guard let self, let view else { return }
            self.writingReview?.proofread(range, in: view, editor: self)
        }
        view.suggestSpelling = { [weak self, weak view] range in
            guard let self, let view else { return false }
            return self.writingReview?.suggestSpelling(range, in: view, editor: self) ?? false
        }
        view.completionKey = { [weak self] event in
            guard let self else { return false }
            if event.keyCode == 53, self.citationContinuation != nil {
                self.citationContinuation = nil
                self.completionTask?.cancel()
            }
            if self.completion.key(event) { return true }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if self.texTheme != nil, modifiers == .command, event.charactersIgnoringModifiers == "/" { self.toggleComment(); return true }
            return false
        }
        view.attached = { [weak self] in self?.applyPendingFind(); if self?.pendingCompletion == true { self?.pendingCompletion = false; self?.complete() } }
        view.findAction = { [weak self] in self?.find($0) }
        view.explicitCompletion = { [weak self] in guard let self, self.texTheme != nil else { return false }; self.complete(); return true }
        view.resigned = { [weak self] in
            self?.citationContinuation = nil
            self?.completionTask?.cancel()
            self?.completion.dismiss()
            self?.assistance.cancel()
            if let self, CopilotExtension.enabled {
                CopilotExtension.shared.closeDocument(file: self.completionFile, latex: self.texTheme != nil)
            }
        }
        completion.citationAccepted = { [weak self, weak view] in
            guard let self, let view else { return }
            self.citationContinuation = (view.string, view.selectedRange())
            self.scheduleCompletion(explicit: true)
        }
        view.focusChanged = { [weak self] focused in
            if focused { self?.scheduleMathPreview() } else { self?.mathPreview.clear() }
        }
        view.syncSelection = { [weak self] in guard let self else { return }; self.syncToPreview?(self.selectedLine) }
        scroll.documentView = view; ReaderScrolling.configure(scroll); self.scroll = scroll; textView = view
        findState.view = view
        findState.layoutChanged = { [weak self] in self?.updateFindBar() }
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.dismissDraftNotice(); self?.scheduleStyle(); self?.scroll?.verticalRulerView?.needsDisplay = true }
        }
        settingsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in guard let self, let view = self.textView else { return }; self.applyPreferences(view) }
        }
        networkObserver = Publishers.CombineLatest(AIUsage.shared.$online, NetworkAccessState.shared.$offline)
            .dropFirst().sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshWordCompletion() }
            }
        return scroll
    }
    private func applyPreferences(_ view: NSTextView) {
        let previewEnabled = UserDefaults.standard.object(forKey: TeXMathPreviewState.preference) as? Bool ?? true
        if equationPreviewEnabled != previewEnabled {
            equationPreviewEnabled = previewEnabled
            if previewEnabled { scheduleMathPreview() } else { mathPreview.clear() }
        }
        let focus = UserDefaults.standard.bool(forKey: "editor.focusMode")
        if focusMode != focus { focusMode = focus; scheduleStyle() }
        let key = texTheme == nil ? "markdown.lineNumbers" : "latex.lineNumbers"
        let numbers = UserDefaults.standard.object(forKey: key) as? Bool ?? true
        if numbers, scroll?.verticalRulerView == nil, let scroll { scroll.verticalRulerView = EditorLineRuler(scroll: scroll); scroll.hasVerticalRuler = true }
        if scroll?.rulersVisible != numbers { scroll?.rulersVisible = numbers }
        if numbers { scroll?.verticalRulerView?.needsDisplay = true }
        let spellcheck = spellingEnabled
        if view.isGrammarCheckingEnabled != spellcheck { view.isGrammarCheckingEnabled = spellcheck }
        if view.isContinuousSpellCheckingEnabled != spellcheck { view.isContinuousSpellCheckingEnabled = spellcheck }
        let language = UserDefaults.standard.string(forKey: "editor.language") ?? "Automatic"
        if appliedLanguage != language {
            appliedLanguage = language
            NSSpellChecker.shared.automaticallyIdentifiesLanguages = language == "Automatic"
            if language != "Automatic" { NSSpellChecker.shared.setLanguage(language) }
        }
        let dictionary = EditorDictionary.current.words
        if dictionary != appliedDictionary {
            appliedDictionary = dictionary
            NSSpellChecker.shared.setIgnoredWords(dictionary, inSpellDocumentWithTag: view.spellCheckerDocumentTag)
            if spellcheck, view.window != nil {
                let types = NSTextCheckingResult.CheckingType.spelling.union(.grammar).rawValue
                view.checkText(in: NSRange(location: 0, length: (view.string as NSString).length), types: types, options: [:])
            }
        }
        refreshWordCompletion()
    }

    private func refreshWordCompletion() {
        guard assistance.preferencesChanged(), let view = textView,
              view.window?.firstResponder === view, !findState.visible, !completion.visible else { return }
        assistance.schedule(view, file: completionFile, latex: texTheme != nil)
    }
    func update(_ source: String, size: CGFloat, serif: Bool, document: String? = nil) {
        guard let view = textView else { return }
        let sameDocument = documentID == document
        if !sameDocument {
            dismissDraftNotice()
            citationContinuation = nil
            completionTask?.cancel()
            assistance.cancel()
            writingReview?.dismissSuggestion()
            documentID = document
            view.undoManager?.removeAllActions()
            clearFlash()
            completion.dismiss()
        }
        var needsStyle = !hasStyled
        if view.string != source, !view.hasMarkedText() {
            citationContinuation = nil
            needsStyle = true
            let selection = sameDocument && texTheme != nil
                ? EditorProvenance.anchoredSelection(view.selectedRange(), before: view.string, after: source)
                : NSIntersectionRange(view.selectedRange(), NSRange(location: 0, length: (source as NSString).length))
            let origin = scroll?.contentView.bounds.origin ?? .zero
            clearFlash(); completion.dismiss(); assistance.cancel()
            view.string = source
            findState.sourceChanged()
            view.setSelectedRange(NSIntersectionRange(selection, NSRange(location: 0, length: (source as NSString).length)))
            scroll?.contentView.scroll(to: origin)
        }
        let palette = texTheme?.palette
        (view as? MarkdownSourceTextView)?.markdownMode = texTheme == nil
        (view as? MarkdownSourceTextView)?.equationTemplatesEnabled = texTheme == nil || mathDocument != nil
        view.setAccessibilityLabel(texTheme == nil ? "Markdown source" : "LaTeX source")
        let theme = texTheme?.rawValue ?? "Markdown"
        if appliedTheme != theme {
            appliedTheme = theme; needsStyle = true
            let background = palette?.background ?? NSColor(RemileStyle.surface)
            let appearance = texTheme == .paper ? NSAppearance(named: .aqua) : nil
            scroll?.appearance = appearance; view.appearance = appearance
            scroll?.drawsBackground = true; scroll?.backgroundColor = background
            scroll?.contentView.drawsBackground = true; scroll?.contentView.backgroundColor = background
            view.drawsBackground = true; view.backgroundColor = background
            scroll?.needsDisplay = true; scroll?.contentView.needsDisplay = true; view.needsDisplay = true
            view.textColor = palette?.ink ?? NSColor(RemileStyle.ink)
        }
        let font = serif ? NSFont.systemFont(ofSize: size).withDesign(.serif) : NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        if view.font != font {
            needsStyle = true
            let style = NSMutableParagraphStyle(); style.lineSpacing = size * 0.32
            view.font = font; view.defaultParagraphStyle = style
            view.typingAttributes = [.font: font, .foregroundColor: palette?.ink ?? NSColor(RemileStyle.ink), .paragraphStyle: style]
            view.textStorage?.addAttributes([.font: font, .paragraphStyle: style], range: NSRange(location: 0, length: (view.string as NSString).length))
        }
        applyPreferences(view)
        if needsStyle { hasStyled = true; scheduleStyle() }
        if let pending = pendingLocation { pendingLocation = nil; reveal(line: pending.0, text: pending.1) }
        if !sameDocument || needsStyle { scheduleMathPreview() }
    }
    func textDidChange(_ notification: Notification) {
        dismissDraftNotice()
        findState.sourceChanged()
        guard let view = textView else { return }
        if !continuesCitation(in: view) { citationContinuation = nil }
        fadeFlash(); changed(view.string); scroll?.verticalRulerView?.needsDisplay = true; scheduleStyle(); if !findState.visible { scheduleCompletion(); assistance.schedule(view, file: completionFile, latex: texTheme != nil) }
        scheduleMathPreview()
    }

    func showRecoveredDraft(_ draft: OverleafDraft.Recovery) {
        guard documentID == draft.path, let scroll, let view = textView, let window = view.window,
              window.isKeyWindow, window.firstResponder === view, !view.hasMarkedText() else { return }
        let selection = NSRange(location: view.selectedRange().location, length: 0)
        let screen = view.firstRect(forCharacterRange: selection, actualRange: nil)
        let caret = scroll.convert(window.convertFromScreen(screen), from: nil)
        var visible = scroll.convert(scroll.contentView.bounds, from: scroll.contentView)
        if scroll.rulersVisible, let ruler = scroll.verticalRulerView {
            let rulerEdge = scroll.convert(ruler.bounds, from: ruler).maxX
            let leading = min(max(visible.minX, rulerEdge), visible.maxX)
            visible = CGRect(x: leading, y: visible.minY, width: visible.maxX - leading, height: visible.height)
        }
        let textOrigin = view.textContainerOrigin.x + (view.textContainer?.lineFragmentPadding ?? 0)
        let textStart = scroll.convert(CGPoint(x: textOrigin, y: 0), from: view).x
        let host = NSHostingView(rootView: RecoveredDraftNotice(draft: draft) { [weak view] in
            (view?.string ?? "", view?.selectedRange().location ?? 0)
        })
        guard let frame = Self.draftNoticeFrame(caret: caret, visible: visible, textStart: textStart, size: host.fittingSize) else { return }
        dismissDraftNotice()
        host.frame = frame
        scroll.addSubview(host, positioned: .above, relativeTo: nil)
        draftNotice = host
    }

    static func draftNoticeFrame(caret: CGRect, visible: CGRect, textStart: CGFloat, size: CGSize) -> CGRect? {
        let margin = textStart - visible.minX
        guard caret.height > 0, visible.intersects(caret.insetBy(dx: -1, dy: 0)),
              margin >= size.width, size.height <= visible.height else { return nil }
        let x = visible.minX + (margin - size.width) / 2
        let y = min(max(caret.midY - size.height / 2, visible.minY), visible.maxY - size.height)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    func dismissDraftNotice() {
        draftNotice?.removeFromSuperview()
        draftNotice = nil
    }
    func textView(_ view: NSTextView, didCheckTextIn range: NSRange, types checkingTypes: NSTextCheckingTypes, options: [NSSpellChecker.OptionKey: Any] = [:], results: [NSTextCheckingResult], orthography: NSOrthography, wordCount: Int) -> [NSTextCheckingResult] {
        let excluded = spellingExclusions(in: view.string)
        let inProse = results.filter { EditorSpellcheck.accepts($0.range, excluded: excluded) }
        return EditorDictionary.current.checkingResults(inProse, in: view.string as NSString)
    }
    func spellingExclusions(in source: String) -> [NSRange] {
        if spellingSource != source { spellingSource = source; spellingExcluded = EditorSpellcheck.excluded(source) }
        return spellingExcluded
    }
    func table() -> MarkdownTable? { guard let view = textView else { return nil }; return MarkdownTable.parse(view.string, selection: view.selectedRange()) ?? MarkdownTable.empty(at: view.selectedRange()) }
    func applyTable(_ table: MarkdownTable, expected: String) -> Bool {
        guard let view = textView, view.string == expected else { return false }
        let text = view.string as NSString
        let before = table.range.location > 0 && text.character(at: table.range.location - 1) != 10 ? "\n" : ""
        let after = NSMaxRange(table.range) < text.length && text.character(at: NSMaxRange(table.range)) != 10 ? "\n" : ""
        apply(.init(range: table.range, text: before + table.markdown + after, selection: NSRange(location: table.range.location + (before as NSString).length, length: 0)), name: "Edit Table")
        return true
    }
    func selectWritingIssue(_ range: NSRange, source: String) {
        guard let view = textView, view.string == source, NSMaxRange(range) <= (source as NSString).length else { return }
        view.window?.makeFirstResponder(view); view.setSelectedRange(range); view.scrollRangeToVisible(range)
    }
    func replaceWritingIssue(_ range: NSRange, with replacement: String, source: String) {
        guard textView?.string == source, NSMaxRange(range) <= (source as NSString).length else { return }
        apply(.init(range: range, text: replacement, selection: NSRange(location: range.location + (replacement as NSString).length, length: 0)), name: "Writing suggestion")
    }
    func suspend() {
        dismissDraftNotice()
        citationContinuation = nil
        completionTask?.cancel()
        completionTask = nil
        styling?.cancel()
        styling = nil
        clearFlash()
        completion.dismiss()
        assistance.cancel()
        writingReview?.dismissSuggestion()
        findState.close()
        mathPreview.clear()
        spellingSource = ""
        spellingExcluded = []
        changed = { _ in }
        if CopilotExtension.enabled { CopilotExtension.shared.closeDocument(file: completionFile, latex: texTheme != nil) }
    }
    func pasteMarkdown() { (textView as? MarkdownSourceTextView)?.pasteMarkdown(nil) }
    func textViewDidChangeSelection(_ notification: Notification) {
        if let view = textView, !continuesCitation(in: view) { citationContinuation = nil }
        completion.dismiss(); if focusMode { scheduleStyle() }; if let view = textView { assistance.selectionChanged(view) }
        scheduleMathPreview()
    }
    private var mathDocument: String? {
        guard texTheme != nil, let documentID, (documentID as NSString).pathExtension.lowercased() == "tex" else { return nil }
        return documentID
    }
    private func scheduleMathPreview() {
        guard equationPreviewEnabled, let document = mathDocument, let view = textView else { return }
        mathPreview.schedule(in: view, document: document)
    }
    private func continuesCitation(in view: NSTextView) -> Bool {
        guard let citationContinuation else { return false }
        return citationContinuation.source == view.string && citationContinuation.selection == view.selectedRange()
    }

    private func scheduleCompletion(explicit: Bool = false) {
        completionTask?.cancel()
        completionTask = Task { @MainActor [weak self] in
            if !explicit { do { try await Task.sleep(for: .milliseconds(160)) } catch { return } }
            guard !Task.isCancelled, let self, let view = self.textView,
                  view.window?.firstResponder === view, !view.hasMarkedText() else { return }
            let source = view.string, selection = view.selectedRange()
            let appending = self.continuesCitation(in: view)
            let custom = self.texTheme == nil ? nil : await self.citationCompletion?(source, selection, appending)
            guard !Task.isCancelled, view.string == source, view.selectedRange() == selection,
                  !appending || self.continuesCitation(in: view) else { return }
            if self.texTheme != nil, ReferenceCitationCompletion.prefix(source, selection: selection) != nil, custom == nil { self.completion.dismiss(); return }
            self.completion.show(in: view, tex: self.texTheme != nil, custom: custom, prepare: self.prepareCitation, failure: self.citationFailure, explicit: explicit)
            if self.completion.visible { self.assistance.cancel() }
        }
    }
    private func scheduleStyle() {
        styling?.cancel()
        styling = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            self?.highlightVisibleText()
        }
    }
    /// Temporary layout attributes preserve canonical source, selection and native Undo.
    private func highlightVisibleText() {
        guard let view = textView, !view.hasMarkedText(), let layout = view.layoutManager, let container = view.textContainer else { return }
        let text = view.string as NSString
        guard text.length > 0 else { return }
        let glyphs = layout.glyphRange(forBoundingRect: view.visibleRect, in: container)
        let visible = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let start = max(0, visible.location - 1000), end = min(text.length, NSMaxRange(visible) + 2000)
        let range = NSRange(location: start, length: min(30_000, max(0, end - start)))
        let old = NSIntersectionRange(styledRange, NSRange(location: 0, length: text.length))
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: old)
        layout.removeTemporaryAttribute(.underlineStyle, forCharacterRange: old)
        layout.removeTemporaryAttribute(.underlineColor, forCharacterRange: old)
        layout.removeTemporaryAttribute(EditorSpellingMarks.reviewSpelling, forCharacterRange: old)
        styledRange = range
        if let palette = texTheme?.palette {
            for token in TeXSyntax.tokens(view.string, range: range) {
                let colour: NSColor
                switch token.kind { case .command: colour = palette.command; case .punctuation: colour = palette.punctuation; case .comment: colour = palette.comment }
                layout.addTemporaryAttribute(.foregroundColor, value: colour, forCharacterRange: token.range)
            }
        } else {
        for regex in Self.markdownPatterns {
            for match in regex.matches(in: view.string, range: range) { layout.addTemporaryAttribute(.foregroundColor, value: NSColor(RemileStyle.accent), forCharacterRange: match.range) }
        }
        }
        if focusMode {
            let paragraph = text.paragraphRange(for: NSRange(location: min(view.selectedRange().location, max(0, text.length - 1)), length: 0))
            let dim = (texTheme?.palette.ink ?? NSColor(RemileStyle.ink)).withAlphaComponent(0.34)
            if range.location < paragraph.location { layout.addTemporaryAttribute(.foregroundColor, value: dim, forCharacterRange: NSRange(location: range.location, length: min(NSMaxRange(range), paragraph.location) - range.location)) }
            if NSMaxRange(paragraph) < NSMaxRange(range) { let start = max(range.location, NSMaxRange(paragraph)); layout.addTemporaryAttribute(.foregroundColor, value: dim, forCharacterRange: NSRange(location: start, length: NSMaxRange(range) - start)) }
        }
        for issue in writingIssues {
            let marked = NSIntersectionRange(issue.range, range)
            guard marked.length > 0 else { continue }
            if issue.isSpelling {
                layout.addTemporaryAttribute(EditorSpellingMarks.reviewSpelling, value: true, forCharacterRange: marked)
            } else {
                layout.addTemporaryAttribute(.underlineStyle, value: NSUnderlineStyle.patternDot.rawValue | NSUnderlineStyle.single.rawValue, forCharacterRange: marked)
                layout.addTemporaryAttribute(.underlineColor, value: NSColor.systemOrange, forCharacterRange: marked)
            }
        }
        if showExternalEdits {
            for external in externalRanges {
                let marked = NSIntersectionRange(external, range)
                if marked.length > 0 { layout.addTemporaryAttribute(.foregroundColor, value: NSColor.systemPurple, forCharacterRange: marked) }
            }
        }
    }
    func apply(_ change: MarkdownEditing.Change, name: String, focus: Bool = true) {
        guard let view = textView, !view.hasMarkedText() else { return }
        let origin = focus ? nil : scroll?.contentView.bounds.origin
        if focus { view.window?.makeFirstResponder(view) }
        view.breakUndoCoalescing()
        view.insertText(change.text, replacementRange: change.range)
        view.setSelectedRange(change.selection); view.undoManager?.setActionName(name); view.breakUndoCoalescing()
        if !focus {
            completionTask?.cancel()
            assistance.cancel()
        }
        if let origin, let scroll {
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
    func wrap(_ before: String, _ after: String, name: String) {
        guard let view = textView else { return }
        apply(MarkdownEditing.wrap(view.string, selection: view.selectedRange(), before: before, after: after), name: name)
    }
    func prefix(_ marker: String, name: String) {
        guard let view = textView else { return }
        apply(MarkdownEditing.prefix(view.string, selection: view.selectedRange(), marker: marker), name: name)
    }
    func find(_ action: NSTextFinder.Action = .showFindInterface) {
        completionTask?.cancel(); completion.dismiss(); assistance.cancel()
        pendingFind = action
        applyPendingFind()
    }
    private func applyPendingFind() {
        guard let action = pendingFind, let view = textView, let window = view.window else { return }
        pendingFind = nil
        window.makeFirstResponder(view)
        findState.perform(action)
    }
    private func updateFindBar() {
        guard let scroll else { return }
        if findState.visible {
            let host = findHost ?? NSHostingView(rootView: EditorFindBar(state: findState))
            host.sizingOptions = []
            host.frame = NSRect(x: 0, y: 0, width: scroll.bounds.width, height: 40 + (findState.showsReplace ? 36 : 0) + (findState.error == nil ? 0 : 24))
            host.autoresizingMask = [.width]
            findHost = host; scroll.findBarView = host; scroll.isFindBarVisible = true
            scroll.findBarViewDidChangeHeight()
        } else { scroll.isFindBarVisible = false; scroll.findBarView = nil; findHost = nil }
    }
    func complete() {
        guard let view = textView, let window = view.window else { pendingCompletion = true; return }
        window.makeFirstResponder(view)
        if texTheme != nil { scheduleCompletion(explicit: true) }
        else { view.complete(nil) }
    }
    var selectedLine: Int {
        guard let view = textView else { return 0 }
        return (view.string as NSString).substring(to: min(view.selectedRange().location, (view.string as NSString).length)).filter { $0 == "\n" }.count
    }
    func reveal(line: Int, text selected: String = "") {
        clearFlash()
        guard let view = textView else { pendingLocation = (line, selected); return }
        let text = view.string as NSString; var index = 0
        for _ in 0..<line { guard index < text.length else { break }; index = NSMaxRange(text.lineRange(for: NSRange(location: index, length: 0))) }
        var range = NSRange(location: min(index, text.length), length: 0)
        if !selected.isEmpty {
            let found = text.range(of: selected, options: [], range: NSRange(location: range.location, length: min(4000, text.length - range.location)))
            if found.location != NSNotFound { range = found }
        }
        view.setSelectedRange(range); view.scrollRangeToVisible(range); view.window?.makeFirstResponder(view)
    }
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        if texTheme != nil, !textView.hasMarkedText(), affectedCharRange == textView.selectedRange(),
           continuesCitation(in: textView), let replacementString,
           textView.undoManager?.isUndoing != true, textView.undoManager?.isRedoing != true {
            citationContinuation = nil
            if replacementString == "}" {
                completionTask?.cancel()
                textView.setSelectedRange(NSRange(location: affectedCharRange.location + 1, length: 0))
                return false
            }
            if replacementString == "," || replacementString.first.map({ ReferenceBibTeX.validToken(String($0)) }) == true {
                let insertion = ", " + (replacementString == "," ? "" : replacementString)
                apply(.init(range: affectedCharRange, text: insertion,
                            selection: NSRange(location: affectedCharRange.location + insertion.utf16.count, length: 0)),
                      name: "Continue Citation")
                return false
            }
        }
        if texTheme != nil, !pairing, !textView.hasMarkedText(), replacementString == "}",
           let change = EditorCompletion.closeEnvironment(textView.string, selection: affectedCharRange) {
            pairing = true; defer { pairing = false }; apply(change, name: "Complete Environment"); return false
        }
        guard !pairing, !textView.hasMarkedText(), UserDefaults.standard.object(forKey: "markdown.autoPair") as? Bool ?? true,
              let replacementString else { return true }
        let change: MarkdownEditing.Change?
        if (replacementString == "_" || replacementString == "^"), mathDocument != nil {
            guard (textView as? MarkdownSourceTextView)?.typingMathScript == true,
                  textView.undoManager?.isUndoing != true, textView.undoManager?.isRedoing != true else { return true }
            change = TeXMathEditing.scriptChange(textView.string, selection: affectedCharRange, marker: replacementString)
        } else {
            change = MarkdownEditing.pair(textView.string, range: affectedCharRange, replacement: replacementString)
        }
        guard let change else { return true }
        pairing = true; defer { pairing = false }
        apply(change, name: "Pair Delimiters"); return false
    }
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if texTheme == nil {
            let navigation: MarkdownTable.Navigation?
            switch commandSelector {
            case #selector(NSResponder.insertTab(_:)): navigation = .next
            case #selector(NSResponder.insertBacktab(_:)): navigation = .previous
            case #selector(NSResponder.insertNewline(_:)) where NSEvent.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty:
                navigation = .nextRow
            default: navigation = nil
            }
            if let navigation, let change = MarkdownTable.navigate(textView.string, selection: textView.selectedRange(), action: navigation) {
                if !change.text.isEmpty { apply(change, name: "Add Table Row") }
                else { textView.setSelectedRange(change.selection) }
                textView.scrollRangeToVisible(change.selection)
                return true
            }
        }
        if commandSelector == #selector(NSResponder.insertTab(_:)) {
            if mathDocument != nil, let destination = TeXMathEditing.tabDestination(textView.string, selection: textView.selectedRange()) {
                let range = NSRange(location: destination, length: 0)
                textView.setSelectedRange(range)
                textView.scrollRangeToVisible(range)
                return true
            }
            if assistance.accept(textView) { return true }
            if texTheme != nil, let change = EditorSourceEditing.indent(textView.string, selection: textView.selectedRange(), reverse: false) { apply(change, name: "Indent"); return true }
        }
        if commandSelector == #selector(NSResponder.insertBacktab(_:)), texTheme != nil, let change = EditorSourceEditing.indent(textView.string, selection: textView.selectedRange(), reverse: true) { apply(change, name: "Outdent"); return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            let dismissed = assistance.cancel()
            if findState.visible { findState.close(); return true }
            if dismissed { return true }
        }
        guard !textView.hasMarkedText(), commandSelector == #selector(NSResponder.insertNewline(_:)), NSEvent.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
              let change = MarkdownEditing.newline(textView.string, selection: textView.selectedRange()) else { return false }
        apply(change, name: "Continue List"); return true
    }
    func toggleComment() {
        guard let view = textView, let change = EditorSourceEditing.toggleComment(view.string, selection: view.selectedRange()) else { return }
        apply(change, name: "Toggle Comment")
    }
    @discardableResult func reveal(range: NSRange, colour: NSColor = RemileStyle.amber, select: Bool = true, deletion: Bool = false) -> Bool {
        guard let view = textView, let layout = view.layoutManager, range.location >= 0, range.length >= 0, NSMaxRange(range) <= (view.string as NSString).length else { return false }
        clearFlash(); flashRange = range; flashColour = colour
        view.setSelectedRange(select ? range : NSRange(location: range.location, length: 0)); view.scrollRangeToVisible(range); view.window?.makeFirstResponder(view)
        if deletion, range.length == 0 { (view as? MarkdownSourceTextView)?.reviewDeletionOffset = range.location }
        else if range.length > 0 { layout.addTemporaryAttribute(.backgroundColor, value: flashColour.withAlphaComponent(0.3), forCharacterRange: range) }
        return true
    }
    func flash(line: Int, colour: NSColor = RemileStyle.amber) {
        flashColour = colour
        guard let view = textView, let layout = view.layoutManager else { return }
        flashTask?.cancel()
        let text = view.string as NSString
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSIntersectionRange(flashRange, NSRange(location: 0, length: text.length)))
        var index = 0
        for _ in 0..<line { guard index < text.length else { break }; index = NSMaxRange(text.lineRange(for: NSRange(location: index, length: 0))) }
        guard index < text.length else { return }
        let range = text.lineRange(for: NSRange(location: index, length: 0)); flashRange = range
        layout.addTemporaryAttribute(.backgroundColor, value: flashColour.withAlphaComponent(0.3), forCharacterRange: range)
    }
    private func clearFlash() {
        flashTask?.cancel(); flashTask = nil
        (textView as? MarkdownSourceTextView)?.reviewDeletionOffset = nil
        if let view = textView { view.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSIntersectionRange(flashRange, NSRange(location: 0, length: (view.string as NSString).length))) }
        flashRange = NSRange(location: 0, length: 0)
    }
    private func fadeFlash() {
        if (textView as? MarkdownSourceTextView)?.reviewDeletionOffset != nil { clearFlash(); return }
        guard flashRange.length > 0, flashTask == nil else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { clearFlash(); return }
        let range = flashRange
        flashTask = Task { @MainActor [weak self] in
            for step in 1...18 {
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                guard let self, let view = self.textView else { return }
                let safe = NSIntersectionRange(range, NSRange(location: 0, length: (view.string as NSString).length))
                view.layoutManager?.addTemporaryAttribute(.backgroundColor, value: self.flashColour.withAlphaComponent(0.3 * (1 - Double(step) / 18)), forCharacterRange: safe)
            }
            self?.clearFlash()
        }
    }
    deinit { if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }; if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) } }
}

/// Native editing, explicit mathematical completion and optional local suggestion lists.
@MainActor
final class MarkdownSourceTextView: NSTextView {
    var reviewDeletionOffset: Int? { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let offset = reviewDeletionOffset, offset <= (string as NSString).length, let window else { return }
        // Deleted text is absent from the buffer. Mark its insertion point without changing source or Undo.
        let screen = firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil)
        var rect = convert(window.convertFromScreen(screen), from: nil)
        rect.size.width = max(markerWidth, rect.width)
        guard rect.intersects(dirtyRect), rect.height > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: bounds).addClip()
        let marker = NSBezierPath()
        marker.move(to: NSPoint(x: rect.minX, y: rect.minY))
        marker.line(to: NSPoint(x: rect.minX, y: rect.maxY))
        marker.lineWidth = markerWidth
        marker.setLineDash([3, 2], count: 2, phase: 0)
        NSColor(RemileStyle.deletion).setStroke(); marker.stroke()
    }
    private let markerWidth: CGFloat = 2
    var syncSelection: () -> Void = {}
    var suggestSpelling: (NSRange) -> Bool = { _ in false }
    var sourceInteraction: () -> Void = {}
    var completionKey: (NSEvent) -> Bool = { _ in false }
    var inspectCitation: ((String) -> Void)?
    var proofreadSelection: (NSRange) -> Void = { _ in }
    var markdownMode = true
    var equationTemplatesEnabled = false
    private(set) var typingMathScript = false
    var resigned: () -> Void = {}
    var focusChanged: (Bool) -> Void = { _ in }
    var attached: () -> Void = {}
    var explicitCompletion: () -> Bool = { false }
    var findAction: ((NSTextFinder.Action) -> Void)?
    override func performTextFinderAction(_ sender: Any?) {
        if let item = sender as? NSMenuItem, let action = NSTextFinder.Action(rawValue: item.tag), let findAction { findAction(action) }
        else { super.performTextFinderAction(sender) }
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window != nil { attached() } else { focusChanged(false) } }
    override func complete(_ sender: Any?) { if !explicitCompletion() { super.complete(sender) } }
    override func paste(_ sender: Any?) {
        guard markdownMode else { super.paste(sender); return }
        let board = NSPasteboard.general
        if let text = board.string(forType: .string),
           let converted = MarkdownMathPaste.normalised(text, in: string, replacing: selectedRange()) {
            insertMarkdownPaste(converted, action: "Paste")
            return
        }
        if let text = board.string(forType: .string), let table = MarkdownTable.pasted(text) { insertText(table, replacementRange: selectedRange()); undoManager?.setActionName("Paste Table"); return }
        if let text = board.string(forType: .string), text.range(of: #"^https?://[^\s]+$"#, options: .regularExpression) != nil, selectedRange().length > 0 {
            let title = (string as NSString).substring(with: selectedRange())
            insertText("[" + title + "](" + text.replacingOccurrences(of: ")", with: "%29") + ")", replacementRange: selectedRange()); undoManager?.setActionName("Paste Link"); return
        }
        super.paste(sender)
    }
    @objc func pasteMarkdown(_ sender: Any?) {
        guard markdownMode else { super.paste(sender); return }
        guard let data = NSPasteboard.general.data(forType: .rtf), data.count <= 1_000_000, let rich = NSAttributedString(rtf: data, documentAttributes: nil) else { paste(sender); return }
        var output = ""
        rich.enumerateAttributes(in: NSRange(location: 0, length: rich.length)) { attributes, range, _ in
            let text = (rich.string as NSString).substring(with: range)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { output += text; return }
            let traits = (attributes[.font] as? NSFont).map { NSFontManager.shared.traits(of: $0) } ?? []
            var value = text
            if traits.contains(.boldFontMask) { value = "**" + value + "**" }
            if traits.contains(.italicFontMask) { value = "*" + value + "*" }
            if let link = attributes[.link], let url = URL(string: String(describing: link)), ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") { value = "[" + value + "](" + url.absoluteString.replacingOccurrences(of: ")", with: "%29") + ")" }
            output += value
        }
        let converted = MarkdownMathPaste.normalised(output, in: string, replacing: selectedRange())
        insertMarkdownPaste(converted ?? output, action: "Paste as Markdown")
    }
    private func insertMarkdownPaste(_ text: String, action: String) {
        breakUndoCoalescing()
        insertText(text, replacementRange: selectedRange())
        undoManager?.setActionName(action)
        breakUndoCoalescing()
    }
    override func keyDown(with event: NSEvent) {
        sourceInteraction()
        guard !completionKey(event) else { return }
        typingMathScript = !markdownMode && (event.characters == "_" || event.characters == "^")
        defer { typingMathScript = false }
        super.keyDown(with: event)
    }
    override func mouseDown(with event: NSEvent) {
        sourceInteraction(); resigned(); super.mouseDown(with: event)
        guard event.clickCount == 2 else { return }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.isEmpty, selectedRanges.count == 1, suggestSpelling(selectedRange()) { return }
        syncSelection()
    }
    override func becomeFirstResponder() -> Bool {
        let focused = super.becomeFirstResponder()
        if focused { focusChanged(true) }
        return focused
    }
    override func resignFirstResponder() -> Bool {
        resigned()
        let resigned = super.resignFirstResponder()
        if resigned { focusChanged(false) }
        return resigned
    }
    override var rangeForUserCompletion: NSRange {
        guard !hasMarkedText(), let context = MathCompletion.context(string, selection: selectedRange()) else { return NSRange(location: NSNotFound, length: 0) }
        return context.range
    }
    override func completions(forPartialWordRange charRange: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>) -> [String]? {
        guard !hasMarkedText(), let context = MathCompletion.context(string, selection: selectedRange()), context.range == charRange else { return nil }
        index.pointee = -1
        return MathCompletion.suggestions(context)
    }
    override func insertCompletion(_ word: String, forPartialWordRange charRange: NSRange, movement: Int, isFinal flag: Bool) {
        guard !hasMarkedText() else { return }
        super.insertCompletion(word, forPartialWordRange: charRange, movement: movement, isFinal: flag)
        if flag, movement != NSCancelTextMovement, MathCompletion.commands.contains(word) {
            setSelectedRange(MathCompletion.insertionSelection(word, location: charRange.location))
            undoManager?.setActionName("Complete Math Command")
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        // Let AppKit resolve the click and spelling candidates before building the source menu.
        let nativeMenu = super.menu(for: event)
        let clickedRange = NSRange(location: characterIndexForInsertion(at: convert(event.locationInWindow, from: nil)), length: 0)
        return sourceMenu(near: clickedRange, spelling: nativeMenu?.items ?? [])
    }

    func sourceMenu(near clickedRange: NSRange, spelling: [NSMenuItem] = []) -> NSMenu {
        let menu = NSMenu()
        let hasSelection = selectedRange().length > 0
        let corrections = spelling.filter { $0.action == #selector(NSTextCheckingController.changeSpelling(_:)) }
        for correction in corrections.prefix(4) {
            if let item = correction.copy() as? NSMenuItem { menu.addItem(item) }
        }
        func add(_ title: String, _ action: Selector, beginsGroup: Bool = false) {
            if beginsGroup && !menu.items.isEmpty { menu.addItem(.separator()) }
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        if !menu.items.isEmpty && (hasSelection || isEditable) { menu.addItem(.separator()) }
        if hasSelection {
            if isEditable { add("Cut", #selector(cut(_:))) }
            add("Copy", #selector(copy(_:)))
        }
        if isEditable { add("Paste", #selector(paste(_:))) }

        if inspectCitation != nil, let key = ReferenceEvidence.key(in: string, selection: clickedRange) {
            add("View Reference Source", #selector(inspectSelectedCitation(_:)), beginsGroup: true)
            menu.items.last?.representedObject = key
        }
        if isEditable {
            let mathAction = #selector(completeMathCommand(_:))
            let completeMath = validateMenuItem(NSMenuItem(title: "", action: mathAction, keyEquivalent: ""))
            if completeMath { add("Complete Math Command", mathAction, beginsGroup: true) }
            if equationTemplatesEnabled { addEquationTemplateMenu(to: menu, beginsGroup: !completeMath) }
            let proofreadAction = #selector(proofreadSelectedText(_:))
            if validateMenuItem(NSMenuItem(title: "", action: proofreadAction, keyEquivalent: "")) {
                let provider = WritingProofreading.provider == "ChatGPT" ? "ChatGPT" : "Apple Intelligence"
                add("Proofread with " + provider, proofreadAction, beginsGroup: true)
            }
        }
        return menu
    }
    private func addEquationTemplateMenu(to menu: NSMenu, beginsGroup: Bool) {
        let templates = TeXEquationTemplate.read()
        let saveAction = #selector(saveEquationTemplate(_:))
        let canSave = validateMenuItem(NSMenuItem(title: "", action: saveAction, keyEquivalent: ""))
        guard canSave || !templates.isEmpty else { return }
        let actions = NSMenu(title: "Equation Templates")
        if canSave {
            let save = actions.addItem(withTitle: "Save Selection as Template…", action: saveAction, keyEquivalent: "")
            save.target = self
        }
        if !templates.isEmpty {
            if canSave { actions.addItem(.separator()) }
            let remove = NSMenu(title: "Remove Template")
            for template in templates {
                let insert = actions.addItem(withTitle: template.name, action: #selector(insertEquationTemplate(_:)), keyEquivalent: "")
                insert.target = self
                insert.representedObject = template.source
                let delete = remove.addItem(withTitle: template.name, action: #selector(removeEquationTemplate(_:)), keyEquivalent: "")
                delete.target = self
                delete.representedObject = template.name
            }
            let removeItem = actions.addItem(withTitle: "Remove Template", action: nil, keyEquivalent: "")
            removeItem.submenu = remove
        }
        if beginsGroup && !menu.items.isEmpty { menu.addItem(.separator()) }
        let item = menu.addItem(withTitle: "Equation Templates", action: nil, keyEquivalent: "")
        item.submenu = actions
    }

    @objc private func saveEquationTemplate(_ sender: NSMenuItem) {
        guard !hasMarkedText(), let window, selectedRange().length > 0, selectedRange().length <= 4_096 else { return }
        let source = (string as NSString).substring(with: selectedRange())
        let alert = NSAlert()
        alert.messageText = "Save equation template"
        alert.informativeText = "Use the same name to replace an existing template."
        let name = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        alert.accessoryView = name
        alert.window.initialFirstResponder = name
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            if !TeXEquationTemplate.save(name: name.stringValue, source: source) {
                let error = NSAlert()
                error.messageText = "Could not save equation template"
                error.informativeText = "Use a short name and a selection under 4 KB. You can save up to 40 templates."
                error.beginSheetModal(for: window)
            }
        }
    }

    @objc private func insertEquationTemplate(_ sender: NSMenuItem) {
        guard !hasMarkedText(), let source = sender.representedObject as? String else { return }
        let range = selectedRange()
        breakUndoCoalescing()
        insertText(source, replacementRange: range)
        let caret = MathCompletion.insertionSelection(source, location: range.location)
        setSelectedRange(caret)
        scrollRangeToVisible(caret)
        undoManager?.setActionName("Insert Equation Template")
        breakUndoCoalescing()
    }

    @objc private func removeEquationTemplate(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String { TeXEquationTemplate.remove(name: name) }
    }

    @objc private func inspectSelectedCitation(_ sender: NSMenuItem) { if let key = sender.representedObject as? String { inspectCitation?(key) } }
    @objc private func proofreadSelectedText(_ sender: Any?) { proofreadSelection(selectedRange()) }
    @objc private func completeMathCommand(_ sender: Any?) { complete(sender) }
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(saveEquationTemplate(_:)) {
            return !hasMarkedText() && (1...4_096).contains(selectedRange().length)
        }
        if menuItem.action == #selector(proofreadSelectedText(_:)) {
            return !hasMarkedText() && selectedRange().length > 0 && selectedRange().length <= 2000 && WritingProofreading.enabled
        }
        if menuItem.action == #selector(completeMathCommand(_:)) {
            guard !hasMarkedText(), let context = MathCompletion.context(string, selection: selectedRange()) else { return false }
            return !MathCompletion.suggestions(context).isEmpty
        }
        return super.validateMenuItem(menuItem)
    }
}

private extension NSFont {
    func withDesign(_ design: NSFontDescriptor.SystemDesign) -> NSFont { fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: pointSize) } ?? self }
}

struct MarkdownEditor: NSViewRepresentable {
    @Binding var source: String
    let controller: MarkdownEditorController
    let size: CGFloat
    let serif: Bool
    var texTheme: TeXEditorTheme? = nil
    var documentID: String? = nil
    var completionFile: URL? = nil
    var externalRanges: [NSRange] = []
    var showExternalEdits = false
    var writingReview: EditorWritingReview? = nil
    func makeNSView(context: Context) -> NSScrollView { controller.makeView() }
    func updateNSView(_ view: NSScrollView, context: Context) {
        controller.texTheme = texTheme
        controller.completionFile = completionFile
        controller.writingReview = writingReview
        controller.externalRanges = externalRanges; controller.showExternalEdits = showExternalEdits
        let binding = _source
        controller.changed = { binding.wrappedValue = $0 }; controller.update(source, size: size, serif: serif, document: documentID)
    }
}
