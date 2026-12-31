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
    var liveFormatting = false {
        didSet {
            guard oldValue != liveFormatting else { return }
            shelterFormatting = liveFormatting ? ShelterLiveFormatting() : nil
            textView?.layoutManager?.allowsNonContiguousLayout = liveFormatting
        }
    }
    private var shelterFormatting: ShelterLiveFormatting?
    private var baseFont: NSFont?
    private(set) var visualTheme = WorkspaceVisualTheme.defaultTheme
    var completionFile: URL?
    var externalRanges: [NSRange] = [] { didSet { if showExternalEdits, oldValue != externalRanges { scheduleStyle() } } }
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
    private var suggestionsVisible = true
    var shelterColorScheme: ColorScheme? {
        didSet { if oldValue != shelterColorScheme { scheduleStyle() } }
    }
    func setVisualTheme(_ theme: WorkspaceVisualTheme) {
        completion.visualTheme = theme
        if visualTheme != theme {
            visualTheme = theme
            scheduleStyle()
        }
    }
    private var completionTask: Task<Void, Never>?
    private struct PendingTeXAcceptance {
        let source: String
        let selection: NSRange
        let event: NSEvent
        var following: [NSEvent] = []
    }
    private var pendingTeXAcceptance: PendingTeXAcceptance?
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
    struct DocumentPosition {
        let selection: NSRange
        let origin: NSPoint
    }

    func position(in file: String) -> DocumentPosition? {
        guard documentID == file, let view = textView, !view.hasMarkedText() else { return nil }
        return DocumentPosition(selection: view.selectedRange(), origin: scroll?.contentView.bounds.origin ?? .zero)
    }

    func restorePosition(_ position: DocumentPosition?) {
        guard let view = textView, !view.hasMarkedText() else { return }
        clearFlash()
        let length = view.string.utf16.count
        let selection = position?.selection ?? NSRange(location: 0, length: 0)
        let start = min(selection.location, length)
        view.setSelectedRange(NSRange(location: start, length: min(selection.length, length - start)))
        if let scroll {
            scroll.contentView.scroll(to: position?.origin ?? .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
    private var texDocumentPositions: [String: DocumentPosition] = [:]
    let selectionChanges = PassthroughSubject<Void, Never>()
    func showCollaborators(_ peers: [OverleafPresence.Peer]) {
        guard let view = textView as? MarkdownSourceTextView else { return }
        view.showCollaborators(peers.filter { $0.offset != nil && $0.path != nil && $0.path == documentID })
    }
    private var caretLineAnchor = EditorLineAnchor()
    var resumeCaret: (file: String, offset: Int, digest: String)?
    func caretOffset(for file: String, source: String) -> Int? {
        guard documentID == file, let textView, !textView.hasMarkedText(), textView.string == source else { return nil }
        return textView.selectedRange().location
    }
    func caretLine(in file: String) -> Int? {
        guard documentID == file, let textView, !textView.hasMarkedText(), let storage = textView.textStorage else { return nil }
        let source = storage.mutableString
        let caret = min(textView.selectedRange().location, source.length)
        let boundary = source.lineRange(for: NSRange(location: caret, length: 0)).location
        return caretLineAnchor.lineNumber(at: boundary, in: source)
    }
    let mathPreview = TeXMathPreviewState()
    private var equationPreviewEnabled = true
    private var equationCaretReveal: Task<Void, Never>?
    private var pairing = false
    private let assistance: EditorAssistance
    override init() {
        assistance = EditorAssistance()
        super.init()
    }
    init(assistance: EditorAssistance) {
        self.assistance = assistance
        super.init()
    }
    private var flashTask: Task<Void, Never>?
    private var flashRange = NSRange(location: 0, length: 0)
    private var flashColour = RemileStyle.amber
    private var pendingLocation: (line: Int, text: String)?
    private var pendingSyncLocation: TeXSync.SourceLocation?
    var changed: (String) -> Void = { _ in }
    private var styling: Task<Void, Never>?
    private var styledRange = NSRange(location: 0, length: 0)
    private var styleInvalidated = true
    private var storageObserver: NSObjectProtocol?
    private var softWrapTask: Task<Void, Never>?
    private var completionViewportTask: Task<Void, Never>?
    private var softWrapRange: NSRange?
    private var softWrapEnabled = false
    private var softWrapWidth: CGFloat = 0
    let mathCheckpoints = TeXMathEditing.Checkpoints()
    private var markdownScanner = MathCompletion.Scanner()
    private var scrollObserver: NSObjectProtocol?
    private var liveScrollObservers: [NSObjectProtocol] = []
    private var scrolling = false
    private var styledWidth: CGFloat = 0
    private var ruleRanges: [NSRange] = []
    private var ruleTask: Task<Void, Never>?
    private var ruleScan: (range: NSRange, matches: [NSRange]?)?
    private var settingsObserver: NSObjectProtocol?
    private var networkObserver: AnyCancellable?
    private var appliedLanguage: String?
    private var appliedSpelling: Bool?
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
        scroll.contentView = SourceEditorClipView(frame: scroll.contentView.frame)
        scroll.clipsToBounds = true
        let view = MarkdownSourceTextView(frame: .zero)
        view.textContainer?.replaceLayoutManager(EditorSpellingLayout())
        view.layoutManager?.delegate = EditorSpellingMarks.source
        view.layoutManager?.allowsNonContiguousLayout = liveFormatting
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
        view.sourceWidthChanged = { [weak self, weak view] in
            if let self, let view { self.updateWritingInset(view) }
            self?.completionViewportTask?.cancel()
            self?.completionViewportTask = Task { @MainActor [weak self, weak view] in
                await Task.yield()
                guard !Task.isCancelled, let self, let view else { return }
                self.assistance.viewportChanged(view, reflowAll: true)
            }
        }
        view.suggestAtCaret = { [weak self, weak view] in
            guard let self, let view, self.suggestionsVisible,
                  view.window?.firstResponder === view else { return }
            self.scheduleInline(in: view)
        }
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
        view.completionKey = { [weak self, weak view] event in
            guard let self, let view, self.suggestionsVisible else { return false }
            if event.keyCode == 53, event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                let pending = self.pendingTeXAcceptance
                let dismissesCompletion = self.completion.visible || pending != nil
                self.pendingTeXAcceptance = nil
                self.citationContinuation = nil
                self.completionTask?.cancel()
                self.completionTask = nil
                if dismissesCompletion {
                    self.completion.dismiss()
                    for event in pending?.following ?? [] { view.performDefaultKey(event) }
                    return true
                }
            } else if self.pendingTeXAcceptance != nil {
                self.pendingTeXAcceptance?.following.append(event)
                return true
            }
            if self.completion.key(event) { return true }
            if self.assistance.acceptWholeSuggestion(event, in: view) { return true }
            if self.acceptTeXBeforePopup(event, in: view) { return true }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if self.texTheme != nil, modifiers == .command, event.charactersIgnoringModifiers == "/" { self.toggleComment(); return true }
            return false
        }
        view.attached = { [weak self] in
            self?.scheduleStyle(viewportOnly: true)
            self?.applyPendingFind()
            self?.applyPendingSyncLocation()
            if self?.pendingCompletion == true { self?.pendingCompletion = false; self?.complete() }
        }
        view.findAction = { [weak self] in self?.find($0) }
        view.explicitCompletion = { [weak self] in guard let self, self.texTheme != nil else { return false }; self.complete(); return true }
        view.resigned = { [weak self] closeDocument in
            self?.dismissSourceCompletions()
            if closeDocument, let self, CopilotExtension.enabled {
                CopilotExtension.shared.closeDocument(file: self.completionFile, latex: self.texTheme != nil)
            }
        }
        completion.citationAccepted = { [weak self, weak view] in
            guard let self, let view else { return }
            self.citationContinuation = (view.string, view.selectedRange())
            self.scheduleCompletion(explicit: true)
        }
        view.focusChanged = { [weak self] focused in
            self?.updateBracketMatch(focused: focused)
            if self?.liveFormatting == true { self?.scheduleStyle() }
            if focused {
                EditorAssistance.prepareForEditing()
                self?.scheduleMathPreview()
            } else {
                self?.mathPreview.clear()
            }
        }
        view.followLink = { [weak self] index in self?.followShelterLink(at: index) ?? false }
        view.syncSelection = { [weak self] in guard let self else { return }; self.syncToPreview?(self.selectedLine) }
        scroll.documentView = view; ReaderScrolling.configure(scroll); self.scroll = scroll; textView = view
        findState.view = view
        findState.layoutChanged = { [weak self] in self?.updateFindBar() }
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.dismissDraftNotice()
                self?.scheduleStyle(viewportOnly: true)
                if let self, let view = self.textView { self.assistance.viewportChanged(view) }
                if let self, self.texTheme != nil, let width = self.textView?.textContainer?.size.width,
                   abs(width - self.softWrapWidth) > 0.5 { self.scheduleSoftWrap() }
                self?.scroll?.verticalRulerView?.needsDisplay = true
            }
        }
        liveScrollObservers = [NSScrollView.willStartLiveScrollNotification, NSScrollView.didEndLiveScrollNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: scroll, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.scrolling = name == NSScrollView.willStartLiveScrollNotification
                    if !self.scrolling && self.liveFormatting { self.scheduleStyle() }
                }
            }
        }
        if let storage = view.textStorage {
            storageObserver = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: .main) { [weak self] notification in
                guard let storage = notification.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
                MainActor.assumeIsolated {
                    self?.sourceEdited(in: storage.editedRange, changeInLength: storage.changeInLength)
                }
            }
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

    private func updateWritingInset(_ view: NSTextView) {
        let inset = liveFormatting ? max(24, (view.bounds.width - 800) / 2) : 24
        guard abs(view.textContainerInset.width - inset) > 0.5 else { return }
        view.textContainerInset = NSSize(width: inset, height: 24)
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
        let numbers = !liveFormatting && (UserDefaults.standard.object(forKey: key) as? Bool ?? true)
        if numbers, scroll?.verticalRulerView == nil, let scroll { scroll.verticalRulerView = EditorLineRuler(scroll: scroll); scroll.hasVerticalRuler = true }
        if scroll?.rulersVisible != numbers { scroll?.rulersVisible = numbers }
        if numbers { scroll?.verticalRulerView?.needsDisplay = true }
        let spellcheck = spellingEnabled
        if appliedSpelling != spellcheck {
            appliedSpelling = spellcheck
            if !spellcheck { view.clearEditorSpellingMarks() }
        }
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
            view.clearEditorSpellingMarks()
            NSSpellChecker.shared.setIgnoredWords(dictionary, inSpellDocumentWithTag: view.spellCheckerDocumentTag)
            if spellcheck, view.window != nil {
                let types = NSTextCheckingResult.CheckingType.spelling.union(.grammar).rawValue
                view.checkText(in: NSRange(location: 0, length: (view.string as NSString).length), types: types, options: [:])
            }
        }
        refreshWordCompletion()
    }

    private func refreshWordCompletion() {
        guard assistance.preferencesChanged(), suggestionsVisible, let view = textView,
              view.window?.firstResponder === view, !completion.visible else { return }
        scheduleInline(in: view)
    }

    private func scheduleInline(in view: NSTextView) {
        if texTheme == nil, markdownScanner.region(in: view.string as NSString, caret: view.selectedRange().location) != .prose {
            assistance.cancel()
            return
        }
        assistance.schedule(view, file: completionFile, latex: texTheme != nil)
    }
    func update(_ source: String, size: CGFloat, serif: Bool, document: String? = nil) {
        guard let view = textView else { return }
        updateWritingInset(view)
        let sameDocument = documentID == document
        let restoresTeXPosition = texTheme != nil && !sameDocument && !view.hasMarkedText()
        if restoresTeXPosition, let previous = documentID {
            texDocumentPositions[previous] = position(in: previous)
        }
        if !sameDocument {
            cancelRuleScan()
            equationCaretReveal?.cancel()
            equationCaretReveal = nil
            dismissDraftNotice()
            pendingTeXAcceptance = nil
            citationContinuation = nil
            completionTask?.cancel()
            completionTask = nil
            assistance.cancel()
            writingReview?.dismissSuggestion()
            mathCheckpoints.invalidate(from: 0)
            markdownScanner.invalidate(from: 0)
            caretLineAnchor = EditorLineAnchor()
            documentID = document
            view.undoManager?.removeAllActions()
            clearFlash()
            completion.dismiss()
        }
        var needsStyle = !hasStyled
        if !SourceDigest.same(view.string, source), !view.hasMarkedText() {
            citationContinuation = nil
            needsStyle = true
            let selection = sameDocument && texTheme != nil
                ? EditorProvenance.anchoredSelection(view.selectedRange(), before: view.string, after: source)
                : NSIntersectionRange(view.selectedRange(), NSRange(location: 0, length: (source as NSString).length))
            let origin = scroll?.contentView.bounds.origin ?? .zero
            clearFlash(); completion.dismiss(); assistance.cancel()
            pendingTeXAcceptance = nil
            view.string = source
            findState.sourceChanged()
            view.setSelectedRange(NSIntersectionRange(selection, NSRange(location: 0, length: (source as NSString).length)))
            scroll?.contentView.scroll(to: origin)
        }
        let palette = texTheme?.palette(for: visualTheme)
        if let sourceView = view as? MarkdownSourceTextView, sourceView.markdownMode != (texTheme == nil) {
            sourceView.markdownMode = texTheme == nil
            if let scroll { scroll.reflectScrolledClipView(scroll.contentView) }
        }
        (view as? MarkdownSourceTextView)?.equationTemplatesEnabled = texTheme == nil || mathDocument != nil
        (view as? MarkdownSourceTextView)?.insertShelterBlock = liveFormatting ? { [weak self] block, selection in
            self?.insert(block, selection: selection)
        } : nil
        view.setAccessibilityLabel(liveFormatting ? "Shelter note" : texTheme == nil ? "Markdown source" : "LaTeX source")
        let theme = (texTheme?.rawValue ?? "Markdown") + visualTheme.rawValue
        if appliedTheme != theme {
            appliedTheme = theme; needsStyle = true
            let background = palette?.background ?? NSColor(visualTheme.surface)
            let appearance = texTheme == .paper ? NSAppearance(named: .aqua) : nil
            scroll?.appearance = appearance; view.appearance = appearance
            scroll?.drawsBackground = true; scroll?.backgroundColor = background
            scroll?.contentView.drawsBackground = true; scroll?.contentView.backgroundColor = background
            view.drawsBackground = true; view.backgroundColor = background
            scroll?.needsDisplay = true; scroll?.contentView.needsDisplay = true; view.needsDisplay = true
            view.textColor = palette?.ink ?? NSColor(visualTheme.ink)
        }
        let font: NSFont
        if serif { font = NSFont.systemFont(ofSize: size).withDesign(.serif) }
        else if liveFormatting, visualTheme == .pop { font = NSFont.systemFont(ofSize: size) }
        else { font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular) }
        if baseFont != font {
            needsStyle = true
            baseFont = font
            let style = NSMutableParagraphStyle(); style.lineSpacing = size * 0.32
            view.font = font; view.defaultParagraphStyle = style
            view.typingAttributes = [.font: font, .foregroundColor: palette?.ink ?? NSColor(visualTheme.ink), .paragraphStyle: style]
            view.textStorage?.addAttributes([.font: font, .paragraphStyle: style], range: NSRange(location: 0, length: (view.string as NSString).length))
        }
        applyPreferences(view)
        if needsStyle || softWrapEnabled != (texTheme != nil) { scheduleSoftWrap() }
        if needsStyle { hasStyled = true; scheduleStyle() }
        if restoresTeXPosition {
            restorePosition(document.flatMap { texDocumentPositions[$0] })
        }
        if let caret = resumeCaret, let document, !document.isEmpty, !view.hasMarkedText() {
            resumeCaret = nil
            if caret.file == document, caret.offset >= 0, caret.offset <= (source as NSString).length,
               SourceDigest.sha256(source) == caret.digest {
                let position = NSRange(location: caret.offset, length: 0)
                view.setSelectedRange(position)
                view.scrollRangeToVisible(position)
            }
        }
        if let pending = pendingLocation {
            pendingLocation = nil
            reveal(line: pending.line, text: pending.text)
        }
        applyPendingSyncLocation()
        if !sameDocument || needsStyle {
            updateBracketMatch()
            scheduleMathPreview()
        }
        if !sameDocument { selectionChanges.send() }
    }
    func textDidChange(_ notification: Notification) {
        dismissDraftNotice()
        findState.sourceChanged()
        guard let view = textView else { return }
        if !continuesCitation(in: view) { citationContinuation = nil }
        fadeFlash(); changed(view.string); scroll?.verticalRulerView?.needsDisplay = true; scheduleStyle()
        if suggestionsVisible, view.window?.firstResponder === view {
            if texTheme == nil {
                let region = markdownScanner.region(in: view.string as NSString, caret: view.selectedRange().location)
                if region == .maths {
                    completion.show(in: view, tex: false, mathOnly: true)
                } else {
                    completion.dismiss()
                }
                if region == .prose { assistance.schedule(view, file: completionFile, latex: false) }
                else { assistance.cancel() }
            } else if !view.hasMarkedText(), view.selectedRange().length == 0, let text = view.textStorage?.mutableString,
                      view.selectedRange().location > 0, view.selectedRange().location <= text.length,
                      text.character(at: view.selectedRange().location - 1) == 92 {
                // A backslash should never wait for the project index or an AI response.
                assistance.cancel()
                scheduleCompletion(localOnly: true)
            } else {
                scheduleCompletion()
                assistance.schedule(view, file: completionFile, latex: true)
            }
        }
        updateBracketMatch()
        scheduleMathPreview()
        view.checkCompletedEditorWord { [weak self] in self?.spellingEnabled == true }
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
        guard !results.isEmpty else { return results }
        let source = view.string
        let excluded = spellingExclusions(in: source)
        let inProse = results.filter { EditorSpellcheck.accepts($0.range, excluded: excluded) }
        return EditorDictionary.current.checkingResults(inProse, in: source as NSString)
    }
    func spellingExclusions(in source: String) -> [NSRange] {
        if spellingSource != source { spellingSource = source; spellingExcluded = EditorSpellcheck.excluded(source) }
        return spellingExcluded
    }
    func selectWritingIssue(_ range: NSRange, source: String) {
        guard let view = textView, view.string == source, NSMaxRange(range) <= (source as NSString).length else { return }
        view.window?.makeFirstResponder(view); view.setSelectedRange(range); view.scrollRangeToVisible(range)
    }
    func replaceWritingIssue(_ range: NSRange, with replacement: String, source: String) {
        guard textView?.string == source, NSMaxRange(range) <= (source as NSString).length else { return }
        apply(.init(range: range, text: replacement, selection: NSRange(location: range.location + (replacement as NSString).length, length: 0)), name: "Writing suggestion")
    }
    func setSuggestionsVisible(_ visible: Bool) {
        guard suggestionsVisible != visible else { return }
        suggestionsVisible = visible
        guard !visible else { return }
        dismissSourceCompletions()
        writingReview?.dismissSuggestion()
        mathPreview.clear()
        dismissDraftNotice()
    }

    private func dismissSourceCompletions() {
        pendingCompletion = false
        pendingTeXAcceptance = nil
        citationContinuation = nil
        completionTask?.cancel()
        completionTask = nil
        completion.dismiss()
        assistance.cancel()
    }

    func suspend() {
        completionViewportTask?.cancel()
        completionViewportTask = nil
        dismissDraftNotice()
        pendingSyncLocation = nil
        dismissSourceCompletions()
        styling?.cancel()
        styling = nil
        cancelRuleScan()
        clearFlash()
        writingReview?.dismissSuggestion()
        findState.close()
        equationCaretReveal?.cancel()
        equationCaretReveal = nil
        mathPreview.clear()
        spellingSource = ""
        spellingExcluded = []
        changed = { _ in }
        if CopilotExtension.enabled { CopilotExtension.shared.closeDocument(file: completionFile, latex: texTheme != nil) }
    }
    func pasteMarkdown() { (textView as? MarkdownSourceTextView)?.pasteMarkdown(nil) }
    func textViewDidChangeSelection(_ notification: Notification) {
        if let view = textView, !continuesCitation(in: view) { citationContinuation = nil }
        if textView.map({ completion.isRefreshing(afterEditIn: $0) }) != true { completion.dismiss() }
        if focusMode || liveFormatting || !ruleRanges.isEmpty { scheduleStyle() }
        if let view = textView, (view as? MarkdownSourceTextView)?.trackingCompletionClick != true { assistance.selectionChanged(view) }
        updateBracketMatch()
        scheduleMathPreview()
        selectionChanges.send()
    }

    private func updateBracketMatch(focused: Bool? = nil) {
        guard let view = textView as? MarkdownSourceTextView else { return }
        let selection = view.selectedRange()
        guard texTheme != nil, focused ?? (view.window?.firstResponder === view),
              selection.length == 0, !view.hasMarkedText(), let storage = view.textStorage else {
            view.bracketMatch = nil
            return
        }
        view.bracketMatch = EditorBracketMatch.find(in: storage.string as NSString, at: selection.location)
    }

    private var mathDocument: String? {
        guard texTheme != nil, let documentID, (documentID as NSString).pathExtension.lowercased() == "tex" else { return nil }
        return documentID
    }
    private func scheduleMathPreview() {
        guard suggestionsVisible, equationPreviewEnabled, let document = mathDocument, let view = textView else { return }
        if mathPreview.overlaySize != .zero, mathPreview.content?.document == document,
           view.window?.firstResponder === view { revealCaretAboveEquationPreview() }
        mathPreview.schedule(in: view, document: document, checkpoint: mathCheckpoints.ticket())
    }
    private func continuesCitation(in view: NSTextView) -> Bool {
        guard let citationContinuation else { return false }
        return citationContinuation.source == view.string && citationContinuation.selection == view.selectedRange()
    }

    private func scheduleCompletion(explicit: Bool = false, localOnly: Bool = false) {
        guard suggestionsVisible else { return }
        completionTask?.cancel()
        completionTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self else { return }
            guard let view = self.textView, view.window?.firstResponder === view, !view.hasMarkedText() else {
                self.completionTask = nil
                self.pendingTeXAcceptance = nil
                return
            }
            let source = view.string, selection = view.selectedRange()
            let appending = self.continuesCitation(in: view)
            let custom = self.texTheme == nil || localOnly ? nil : await self.citationCompletion?(source, selection, appending)
            guard !Task.isCancelled else { return }
            self.completionTask = nil
            guard self.suggestionsVisible, view.window?.firstResponder === view, !view.hasMarkedText(), view.string == source,
                  view.selectedRange() == selection, !appending || self.continuesCitation(in: view) else {
                self.pendingTeXAcceptance = nil
                self.completion.dismiss()
                return
            }
            if let pending = self.pendingTeXAcceptance, let sourceView = view as? MarkdownSourceTextView {
                self.pendingTeXAcceptance = nil
                if pending.source == source, pending.selection == selection {
                    let context = custom ?? EditorCompletion.context(source, selection: selection, tex: true, checkpoint: self.mathCheckpoints.ticket())
                    if let context, let item = context.exactArgumentCommand(in: source) {
                        self.acceptTeXCommand(item, range: context.range)
                    } else {
                        self.completion.dismiss()
                        sourceView.performDefaultKey(pending.event)
                    }
                    for event in pending.following { sourceView.keyDown(with: event) }
                    return
                }
            }
            if self.texTheme != nil, ReferenceCitationCompletion.prefix(source, selection: selection) != nil, custom == nil { self.completion.dismiss(); return }
            self.completion.show(in: view, tex: self.texTheme != nil, custom: custom, checkpoint: self.mathCheckpoints.ticket(), prepare: self.prepareCitation, failure: self.citationFailure, explicit: explicit)
            if self.completion.visible { self.assistance.cancel() }
            else if explicit, self.texTheme != nil, CopilotExtension.canComplete {
                self.assistance.schedule(view, file: self.completionFile, latex: true)
            }
        }
    }

    private func acceptTeXBeforePopup(_ event: NSEvent, in view: MarkdownSourceTextView) -> Bool {
        guard texTheme != nil, completionTask?.isCancelled == false, view.window?.firstResponder === view, !view.hasMarkedText(),
              [36, 48].contains(event.keyCode), event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty else { return false }
        let source = view.string, selection = view.selectedRange()
        guard selection.length == 0, selection.location > 0 else { return false }
        if citationCompletion == nil, let context = EditorCompletion.context(source, selection: selection, tex: true, checkpoint: mathCheckpoints.ticket()),
           let item = context.exactArgumentCommand(in: source) {
            completionTask?.cancel()
            completionTask = nil
            acceptTeXCommand(item, range: context.range)
            return true
        }
        let text = source as NSString, start = max(0, selection.location - 240)
        let suffix = text.substring(with: NSRange(location: start, length: selection.location - start))
        let line = suffix.components(separatedBy: "\n").last ?? ""
        guard citationCompletion != nil, EditorCompletion.commandRange(line, cursor: selection.location) != nil else { return false }
        pendingTeXAcceptance = .init(source: source, selection: selection, event: event)
        return true
    }

    private func acceptTeXCommand(_ item: EditorCompletion.Item, range: NSRange) {
        completion.dismiss()
        assistance.cancel()
        let destination = range.location + (item.caret ?? item.insertion.utf16.count)
        apply(.init(range: range, text: item.insertion, selection: NSRange(location: destination, length: 0)), name: "Complete TeX")
    }
    private func sourceEdited(in edit: NSRange, changeInLength delta: Int) {
        mathCheckpoints.invalidate(from: edit.location)
        markdownScanner.invalidate(from: edit.location)
        caretLineAnchor.invalidate(from: edit.location)
        cancelRuleScan()
        // TextKit moves temporary attributes with the edit. Track their new extent for removal.
        if styledRange.length > 0, edit.location <= NSMaxRange(styledRange) {
            let previousEnd = NSMaxRange(edit) - delta
            if previousEnd < styledRange.location {
                styledRange.location += delta
            } else {
                let start = min(styledRange.location, edit.location)
                let end = max(NSMaxRange(styledRange) + delta, NSMaxRange(edit))
                styledRange = NSRange(location: start, length: end - start)
            }
        }
        (scroll?.verticalRulerView as? EditorLineRuler)?.sourceChanged(at: edit.location)
        if texTheme != nil { scheduleSoftWrap(range: edit) }
        scheduleStyle()
    }

    private func scheduleSoftWrap(range: NSRange? = nil) {
        if softWrapTask != nil {
            // Multiple edits may shift ranges before the queued layout pass.
            softWrapRange = nil
            return
        }
        softWrapRange = range
        softWrapTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, let view = self.textView else { return }
            let pending = self.softWrapRange
            self.softWrapTask = nil
            guard !view.hasMarkedText() else { return }
            let enabled = self.texTheme != nil
            EditorSoftWrapIndentation.apply(to: view, range: pending, enabled: enabled)
            self.softWrapEnabled = enabled
            self.softWrapWidth = view.textContainer?.size.width ?? 0
        }
    }

    private func followShelterLink(at index: Int) -> Bool {
        guard let target = shelterFormatting?.link(at: index) else { return false }
        let url = URL(string: target)
        if let scheme = url?.scheme?.lowercased(), scheme != "file" {
            if (scheme == "http" || scheme == "https"), let url, url.host != nil, !NetworkAccessState.shared.offline {
                NSWorkspace.shared.open(url)
            }
        } else {
            let file: URL?
            if url?.isFileURL == true {
                file = url?.host == nil || url?.host == "" || url?.host == "localhost" ? url : nil
            } else if target.hasPrefix("/") {
                file = URL(fileURLWithPath: target)
            } else {
                file = completionFile?.deletingLastPathComponent().appendingPathComponent(target.removingPercentEncoding ?? target)
            }
            if let file, FileManager.default.fileExists(atPath: file.path) {
                NSWorkspace.shared.activateFileViewerSelecting([file.standardizedFileURL])
            }
        }
        return true
    }

    private func scheduleStyle(viewportOnly: Bool = false) {
        if !viewportOnly { styleInvalidated = true }
        guard styling == nil else { return }
        // Coalesce queued updates without waiting for scrolling to stop.
        styling = Task { @MainActor [weak self] in
            guard let self else { return }
            self.styling = nil
            self.highlightVisibleText()
        }
    }

    private func cancelRuleScan() {
        ruleTask?.cancel()
        ruleTask = nil
        ruleScan = nil
    }

    private func viewportRules(in source: String, range: NSRange, length: Int) -> [NSRange]? {
        if let ruleScan, ruleScan.range == range { return ruleScan.matches }
        cancelRuleScan()
        let candidates = MarkdownEditing.horizontalRuleCandidates(in: source, intersecting: range)
        if candidates.isEmpty || length <= 64 * 1024 {
            let matches = MarkdownEditing.rulesOutsideFences(candidates, in: source)
            ruleScan = (range, matches)
            return matches
        }
        ruleScan = (range, nil)
        let worker = Task.detached(priority: .utility) {
            MarkdownEditing.rulesOutsideFences(candidates, in: source)
        }
        ruleTask = Task { @MainActor [weak self] in
            let matches = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self else { return }
            self.ruleTask = nil
            self.ruleScan = (range, matches)
            self.scheduleStyle()
        }
        return nil
    }

    /// Temporary layout attributes preserve canonical source, selection and native Undo.
    private func highlightVisibleText() {
        guard let view = textView, !view.hasMarkedText(), let layout = view.layoutManager,
              let container = view.textContainer, let storage = view.textStorage else { return }
        let length = storage.length
        guard length > 0 else { styledRange = NSRange(location: 0, length: 0); return }
        let origin = view.textContainerOrigin
        let rect = view.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: rect, in: container)
        let laidOut = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // A live preview can hide every glyph in the edited line until the next style pass.
        let visible = if laidOut.length == 0, liveFormatting {
            (storage.string as NSString).lineRange(for: NSRange(location: min(view.selectedRange().location, length), length: 0))
        } else {
            laidOut
        }
        guard visible.length > 0 || liveFormatting else { return }
        let nearStart = max(0, visible.location - 256)
        let nearEnd = min(length, NSMaxRange(visible) + 256)
        let width = container.size.width
        if !styleInvalidated, (!liveFormatting || width == styledWidth), styledRange.location <= nearStart, NSMaxRange(styledRange) >= nearEnd { return }

        let text = storage.string as NSString
        let start = max(0, visible.location - 1_500)
        let end = min(length, NSMaxRange(visible) + 1_500)
        let buffered = NSRange(location: start, length: end - start)
        let lines = text.lineRange(for: buffered)
        let range = lines.length <= max(30_000, buffered.length) ? lines : buffered
        if texTheme == nil && !liveFormatting, layout is EditorSpellingLayout {
            guard let matches = viewportRules(in: storage.string, range: range, length: length) else { return }
            ruleRanges = matches
        }
        let old = NSIntersectionRange(styledRange, NSRange(location: 0, length: length))
        if old.length > 0 {
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: old)
            layout.removeTemporaryAttribute(.underlineStyle, forCharacterRange: old)
            layout.removeTemporaryAttribute(.underlineColor, forCharacterRange: old)
            layout.removeTemporaryAttribute(EditorSpellingMarks.reviewSpelling, forCharacterRange: old)
        }
        styledRange = range
        styledWidth = width
        styleInvalidated = false
        if let shelterFormatting, let baseFont, let spellingLayout = layout as? EditorSpellingLayout {
            spellingLayout.shelterFormatting = shelterFormatting
            let appearance: NSAppearance.Name? = shelterColorScheme.map { $0 == .dark ? .darkAqua : .aqua }
            shelterFormatting.update(view, region: visible, font: baseFont, retro: visualTheme == .retro,
                                     appearance: appearance, deferImages: scrolling) { [weak self] in self?.scheduleStyle() }
        }
        let source = text.substring(with: range)
        let local = NSRange(location: 0, length: (source as NSString).length)
        let palette = texTheme?.palette(for: visualTheme)
        if let palette {
            for token in TeXSyntax.tokens(source, range: local) {
                let colour: NSColor
                switch token.kind {
                case .command: colour = palette.command
                case .punctuation: colour = palette.punctuation
                case .reference: colour = palette.reference
                case .comment: colour = palette.comment
                }
                let span = NSRange(location: range.location + token.range.location, length: token.range.length)
                layout.addTemporaryAttribute(.foregroundColor, value: colour, forCharacterRange: span)
            }
        } else if !liveFormatting {
            let accent = NSColor(visualTheme.accent)
            for regex in Self.markdownPatterns {
                for match in regex.matches(in: source, range: local) {
                    let span = NSRange(location: range.location + match.range.location, length: match.range.length)
                    layout.addTemporaryAttribute(.foregroundColor, value: accent, forCharacterRange: span)
                }
            }
        }
        if texTheme == nil && !liveFormatting, let spellingLayout = layout as? EditorSpellingLayout {
            let activeLine = view.window?.firstResponder === view ? text.lineRange(for: view.selectedRange()) : .init(location: 0, length: 0)
            let visible = ruleRanges.filter { NSIntersectionRange($0, activeLine).length == 0 }
            spellingLayout.markdownRules = visible.map(\.location)
            for span in visible { layout.addTemporaryAttribute(.foregroundColor, value: NSColor.clear, forCharacterRange: span) }
        }
        if focusMode {
            let paragraph = text.paragraphRange(for: NSRange(location: min(view.selectedRange().location, max(0, text.length - 1)), length: 0))
            let dim = (palette?.ink ?? NSColor(visualTheme.ink)).withAlphaComponent(0.34)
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
                if marked.length > 0 { layout.addTemporaryAttribute(.foregroundColor, value: palette?.externalEdit ?? NSColor.systemPurple, forCharacterRange: marked) }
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
    func insert(_ block: MarkdownEditing.Block, selection: NSRange? = nil) {
        guard let view = textView else { return }
        apply(MarkdownEditing.insert(block, in: view.string, selection: selection ?? view.selectedRange()), name: "Insert " + block.rawValue)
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
        guard suggestionsVisible else { return }
        guard let view = textView, let window = view.window else { pendingCompletion = true; return }
        window.makeFirstResponder(view)
        if texTheme != nil { scheduleCompletion(explicit: true) }
        else { view.complete(nil) }
    }
    var selectedLine: Int {
        guard let view = textView else { return 0 }
        return (view.string as NSString).substring(to: min(view.selectedRange().location, (view.string as NSString).length)).filter { $0 == "\n" }.count
    }
    func reveal(line: Int, text selected: String = "", centered: Bool = false) {
        clearFlash()
        guard let view = textView else { pendingLocation = (line, selected); return }
        let text = view.string as NSString; var index = 0
        for _ in 0..<line { guard index < text.length else { break }; index = NSMaxRange(text.lineRange(for: NSRange(location: index, length: 0))) }
        var range = NSRange(location: min(index, text.length), length: 0)
        if !selected.isEmpty {
            let found = text.range(of: selected, options: [], range: NSRange(location: range.location, length: min(4000, text.length - range.location)))
            if found.location != NSNotFound { range = found }
        }
        view.setSelectedRange(range)
        if centered {
            view.window?.makeFirstResponder(view)
            center(range, in: view)
        } else {
            view.scrollRangeToVisible(range)
            view.window?.makeFirstResponder(view)
        }
    }
    func revealSync(_ location: TeXSync.SourceLocation) {
        pendingSyncLocation = location
        applyPendingSyncLocation()
    }

    private func applyPendingSyncLocation() {
        guard let location = pendingSyncLocation, documentID == location.file, textView?.window != nil else { return }
        pendingSyncLocation = nil
        if let range = location.range, reveal(range: range, centered: true) { return }
        reveal(line: location.line, centered: true)
        flash(line: location.line)
    }

    func revealCaretAboveEquationPreview() {
        guard equationCaretReveal == nil, equationPreviewEnabled, let document = mathDocument,
              let view = textView, mathPreview.content?.document == document else { return }
        // Selection changes can arrive while TextKit is still processing the edit.
        // Query and adjust the current caret after that transaction has finished.
        equationCaretReveal = Task { @MainActor [weak self, weak view] in
            guard !Task.isCancelled, let self else { return }
            self.equationCaretReveal = nil
            guard let view, self.textView === view, view.window?.firstResponder === view,
                  !view.hasMarkedText(), self.equationPreviewEnabled, self.mathDocument == document,
                  self.mathPreview.content?.document == document, self.mathPreview.overlaySize != .zero else { return }
            self.scrollCaretAboveEquationPreview(in: view)
        }
    }

    private func scrollCaretAboveEquationPreview(in view: NSTextView) {
        guard let scroll, let layout = view.layoutManager, let container = view.textContainer,
              let length = view.textStorage?.length, length > 0 else { return }
        let clip = scroll.contentView
        guard clip.bounds.height > 0 else { return }

        let insertion = view.selectedRange().location
        guard insertion <= length else { return }
        let offset = min(insertion, length - 1)
        layout.ensureLayout(forCharacterRange: NSRange(location: offset, length: 1))
        let line = insertion == length && layout.extraLineFragmentTextContainer === container
            ? layout.extraLineFragmentRect
            : layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: offset), effectiveRange: nil)
        let origin = view.textContainerOrigin
        let caret = clip.convert(line.offsetBy(dx: origin.x, dy: origin.y), from: view)
        let padding = view.textContainerInset.height / 2
        let bottom = caret.maxY + padding
        var visibleBottom = clip.bounds.maxY
        let overlay = mathPreview.overlaySize
        if overlay != .zero, let window = view.window {
            let screen = view.firstRect(forCharacterRange: NSRange(location: insertion, length: 0), actualRange: nil)
            let x = clip.convert(window.convertFromScreen(screen), from: nil).midX
            if abs(x - clip.bounds.midX) <= overlay.width / 2 {
                visibleBottom -= overlay.height + TeXMathPreviewStrip.bottomInset
            }
        }
        guard bottom > visibleBottom else { return }
        let proposed = clip.bounds.offsetBy(dx: 0, dy: bottom - visibleBottom)
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func center(_ range: NSRange, in view: NSTextView) {
        guard let scroll = view.enclosingScrollView, let layout = view.layoutManager,
              let container = view.textContainer, let length = view.textStorage?.length, length > 0 else {
            view.scrollRangeToVisible(range)
            return
        }
        let visibleRange = range.length > 0 ? range : NSRange(location: min(range.location, length - 1), length: 1)
        layout.ensureLayout(forCharacterRange: visibleRange)
        let glyphs = layout.glyphRange(forCharacterRange: visibleRange, actualCharacterRange: nil)
        let bounds = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let clip = scroll.contentView
        // Lay out the visible area below the target so AppKit can scroll far enough to center it.
        layout.ensureLayout(forBoundingRect: bounds.insetBy(dx: 0, dy: -clip.bounds.height / 2), in: container)
        let origin = view.textContainerOrigin
        let target = clip.convert(bounds.offsetBy(dx: origin.x, dy: origin.y), from: view)
        NativeScrollMotion.attach(scroll).scroll(to: target.midY - clip.bounds.height / 2)
    }
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        if assistance.isInsertingSuggestion { return true }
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
        if replacementString == "/", affectedCharRange.length > 0, mathDocument != nil,
           (textView as? MarkdownSourceTextView)?.typingMathScript == true,
           textView.undoManager?.isUndoing != true, textView.undoManager?.isRedoing != true {
            change = TeXMathEditing.fraction(textView.string, selection: affectedCharRange, checkpoint: mathCheckpoints.ticket())
        } else if (replacementString == "_" || replacementString == "^"), mathDocument != nil {
            guard (textView as? MarkdownSourceTextView)?.typingMathScript == true,
                  textView.undoManager?.isUndoing != true, textView.undoManager?.isRedoing != true else { return true }
            change = TeXMathEditing.scriptChange(textView.string, selection: affectedCharRange, marker: replacementString, checkpoint: mathCheckpoints.ticket())
        } else {
            let source = textView.string
            let mathPair = mathDocument != nil && textView.undoManager?.isUndoing != true && textView.undoManager?.isRedoing != true
                ? TeXMathEditing.delimiterChange(source, selection: affectedCharRange, replacement: replacementString, checkpoint: mathCheckpoints.ticket()) : nil
            change = mathPair ?? MarkdownEditing.pair(source, range: affectedCharRange, replacement: replacementString)
        }
        guard let change else { return true }
        pairing = true; defer { pairing = false }
        apply(change, name: replacementString == "/" ? "Create Fraction" : "Pair Delimiters")
        if replacementString == "{", suggestionsVisible, texTheme != nil, textView.window?.firstResponder === textView {
            assistance.schedule(textView, file: completionFile, latex: true)
        }
        return false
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
            if assistance.accept(textView) { return true }
            if mathDocument != nil, let destination = TeXMathEditing.tabDestination(textView.string, selection: textView.selectedRange(), checkpoint: mathCheckpoints.ticket()) {
                let range = NSRange(location: destination, length: 0)
                textView.setSelectedRange(range)
                textView.scrollRangeToVisible(range)
                return true
            }
        }
        let backwards = commandSelector == #selector(NSResponder.insertBacktab(_:))
        if (backwards || commandSelector == #selector(NSResponder.insertTab(_:))), mathDocument != nil,
           let cell = TeXMathEditing.matrixDestination(textView.string, selection: textView.selectedRange(), backwards: backwards, checkpoint: mathCheckpoints.ticket()) {
            let range = NSRange(location: cell, length: 0)
            textView.setSelectedRange(range)
            textView.scrollRangeToVisible(range)
            return true
        }
        if commandSelector == #selector(NSResponder.insertTab(_:)) {
            if texTheme != nil, let change = EditorSourceEditing.indent(textView.string, selection: textView.selectedRange(), reverse: false) { apply(change, name: "Indent"); return true }
        }
        if commandSelector == #selector(NSResponder.insertBacktab(_:)), texTheme != nil, let change = EditorSourceEditing.indent(textView.string, selection: textView.selectedRange(), reverse: true) { apply(change, name: "Outdent"); return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if assistance.cancel() { return true }
            if findState.visible { findState.close(); return true }
        }
        guard commandSelector == #selector(NSResponder.insertNewline(_:)),
              NSEvent.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty else { return false }
        let source = textView.string
        let selection = textView.selectedRange()
        if texTheme != nil {
            guard let change = EditorSourceEditing.newline(source, selection: selection) else { return false }
            apply(change, name: "Insert New Line")
        } else {
            if let rule = MarkdownEditing.insertRule(source, selection: selection) {
                apply(rule, name: "Insert Horizontal Rule")
                return true
            }
            guard let change = MarkdownEditing.newline(source, selection: selection) else { return false }
            apply(change, name: "Continue List")
        }
        return true
    }
    func toggleComment() {
        guard let view = textView, let change = EditorSourceEditing.toggleComment(view.string, selection: view.selectedRange()) else { return }
        apply(change, name: "Toggle Comment")
    }
    @discardableResult func reveal(range: NSRange, colour: NSColor = RemileStyle.amber, select: Bool = true, deletion: Bool = false, centered: Bool = false) -> Bool {
        guard let view = textView, let layout = view.layoutManager, range.location >= 0, range.length >= 0, NSMaxRange(range) <= (view.string as NSString).length else { return false }
        clearFlash(); flashRange = range; flashColour = colour
        view.setSelectedRange(select ? range : NSRange(location: range.location, length: 0))
        if centered {
            view.window?.makeFirstResponder(view)
            center(range, in: view)
        } else {
            view.scrollRangeToVisible(range)
            view.window?.makeFirstResponder(view)
        }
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
        guard AnimationPolicy.enabled() else { clearFlash(); return }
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
    deinit {
        ruleTask?.cancel()
        softWrapTask?.cancel()
        completionViewportTask?.cancel()
        for observer in liveScrollObservers + [scrollObserver, storageObserver, settingsObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}

@MainActor
private final class SourceEditorClipView: NSClipView {
    override var documentRect: NSRect {
        var rect = super.documentRect
        guard let view = documentView as? MarkdownSourceTextView, !view.markdownMode, bounds.height > 0 else { return rect }
        let textBottom: CGFloat
        if view.frame.height > bounds.height {
            textBottom = view.frame.maxY - view.textContainerInset.height
        } else if let layout = view.layoutManager, let container = view.textContainer {
            // TextKit fills the viewport even when a short file uses only a few lines.
            let lastLine = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
            textBottom = view.frame.minY + view.textContainerOrigin.y + lastLine
        } else {
            return rect
        }
        // The last line can rest in the upper fifth while leaving the source unchanged.
        rect.size.height = max(rect.height, textBottom - rect.minY + floor(bounds.height * 0.8))
        return rect
    }
}

/// Native editing, explicit mathematical completion and optional local suggestion lists.
@MainActor
final class MarkdownSourceTextView: NSTextView {
    var collaborators: [OverleafPresence.Peer] = []
    var collaboratorFade: Task<Void, Never>?
    private(set) var trackingCompletionClick = false
    var reviewDeletionOffset: Int? { didSet { needsDisplay = true } }
    var bracketMatch: EditorBracketMatch? {
        didSet {
            guard bracketMatch != oldValue, let layoutManager, let count = textStorage?.length else { return }
            for index in [oldValue?.bracket, oldValue?.mate, bracketMatch?.bracket, bracketMatch?.mate].compactMap({ $0 }) where index < count {
                layoutManager.invalidateDisplay(forCharacterRange: NSRange(location: index, length: 1))
            }
        }
    }

    private func drawBracketMatch(in dirtyRect: NSRect) {
        guard let mark = bracketMatch, let layoutManager, let textContainer, let count = textStorage?.length else { return }
        let origin = textContainerOrigin
        let dirty = dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRect: dirty, in: textContainer)
        let visible = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let ink = mark.mate == nil ? NSColor(RemileStyle.deletion) : NSColor(RemileStyle.accent)
        ink.setStroke()
        for index in [mark.bracket, mark.mate].compactMap({ $0 }) where index < count && NSLocationInRange(index, visible) {
            let glyph = layoutManager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
            let advance = (layoutManager as? EditorSpellingLayout)?.inlineCompletionOffset(for: glyph.location) ?? 0
            let rect = layoutManager.boundingRect(forGlyphRange: glyph, in: textContainer)
                .offsetBy(dx: origin.x + advance, dy: origin.y).insetBy(dx: 0.5, dy: 1)
            let outline = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
            outline.lineWidth = 1
            outline.stroke()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // NSTextView clips to its text inset. The first cursor label needs the top margin.
        let showsPeers = !collaborators.isEmpty
        if showsPeers { NSGraphicsContext.saveGraphicsState() }
        super.draw(dirtyRect)
        drawBracketMatch(in: dirtyRect)
        if showsPeers {
            NSGraphicsContext.restoreGraphicsState()
            drawCollaborators(in: dirtyRect)
        }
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
    var sourceWidthChanged: () -> Void = {}
    var suggestAtCaret: () -> Void = {}
    var completionKey: (NSEvent) -> Bool = { _ in false }
    var inspectCitation: ((String) -> Void)?
    var proofreadSelection: (NSRange) -> Void = { _ in }
    var markdownMode = true
    var equationTemplatesEnabled = false
    var insertShelterBlock: ((MarkdownEditing.Block, NSRange) -> Void)?
    private(set) var typingMathScript = false
    var resigned: (Bool) -> Void = { _ in }
    var focusChanged: (Bool) -> Void = { _ in }
    var attached: () -> Void = {}
    var explicitCompletion: () -> Bool = { false }
    var findAction: ((NSTextFinder.Action) -> Void)?
    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = frame.width != newSize.width
        super.setFrameSize(newSize)
        if widthChanged { sourceWidthChanged() }
    }

    override func performTextFinderAction(_ sender: Any?) {
        if let item = sender as? NSMenuItem, let action = NSTextFinder.Action(rawValue: item.tag), let findAction { findAction(action) }
        else { super.performTextFinderAction(sender) }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { attached() }
        else { resigned(false); focusChanged(false) }
    }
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
        performDefaultKey(event)
    }
    func performDefaultKey(_ event: NSEvent) {
        typingMathScript = !markdownMode && (event.characters == "_" || event.characters == "^" || event.characters == "/")
        defer { typingMathScript = false }
        super.keyDown(with: event)
    }
    var followLink: (Int) -> Bool = { _ in false }
    override func mouseDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.clickCount == 1, modifiers == .command {
            let point = convert(event.locationInWindow, from: nil)
            let index = characterIndexForInsertion(at: point)
            if let layout = layoutManager, let container = textContainer, index < (textStorage?.length ?? 0) {
                let glyph = layout.glyphIndexForCharacter(at: index)
                let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                let advance = (layout as? EditorSpellingLayout)?.inlineCompletionOffset(for: glyph) ?? 0
                if rect.offsetBy(dx: textContainerOrigin.x + advance, dy: textContainerOrigin.y).contains(point),
                   followLink(index) { return }
            }
        }
        sourceInteraction()
        trackingCompletionClick = (layoutManager as? EditorSpellingLayout)?.inlineCompletionTail != nil
        if !trackingCompletionClick { resigned(false) }
        super.mouseDown(with: event)
        if trackingCompletionClick { trackingCompletionClick = false; resigned(false) }
        if event.clickCount == 1, modifiers.isEmpty { suggestAtCaret(); return }
        guard event.clickCount == 2 else { return }
        if modifiers.isEmpty, selectedRanges.count == 1, suggestSpelling(selectedRange()) { return }
        syncSelection()
    }
    override func becomeFirstResponder() -> Bool {
        let focused = super.becomeFirstResponder()
        if focused { focusChanged(true) }
        return focused
    }
    override func resignFirstResponder() -> Bool {
        resigned(true)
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
        let point = convert(event.locationInWindow, from: nil)
        let clickedRange = NSRange(location: characterIndexForInsertion(at: point), length: 0)
        if isSelectable, !hasMarkedText(),
           !selectedRanges.contains(where: { NSLocationInRange(clickedRange.location, $0.rangeValue) }),
           isOutsideText(at: point) {
            // AppKit selects the nearest character even in the blank area after a line.
            if selectedRange() != clickedRange { setSelectedRange(clickedRange) }
            return sourceMenu(near: clickedRange)
        }
        let nativeMenu = super.menu(for: event)
        return sourceMenu(near: clickedRange, spelling: nativeMenu?.items ?? [])
    }

    private func isOutsideText(at point: NSPoint) -> Bool {
        guard let layout = layoutManager, let container = textContainer else { return false }
        if textStorage?.length == 0 { return true }
        let location = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = layout.glyphIndex(for: location, in: container)
        guard glyph != NSNotFound else { return true }
        return !layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true).contains(location)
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
            if insertShelterBlock != nil {
                let selection = selectedRange()
                let target = NSLocationInRange(clickedRange.location, selection) ? selection : clickedRange
                let inserts = NSMenu(title: "Insert")
                for block in MarkdownEditing.Block.allCases {
                    let item = inserts.addItem(withTitle: block.rawValue, action: #selector(insertMarkdownBlock(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = BlockMenuAction(block: block, selection: target)
                }
                if !menu.items.isEmpty { menu.addItem(.separator()) }
                menu.addItem(withTitle: "Insert", action: nil, keyEquivalent: "").submenu = inserts
            }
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

    private struct BlockMenuAction {
        let block: MarkdownEditing.Block
        let selection: NSRange
    }

    @objc private func insertMarkdownBlock(_ item: NSMenuItem) {
        guard let action = item.representedObject as? BlockMenuAction else { return }
        insertShelterBlock?(action.block, action.selection)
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
        let title = "Save equation template"
        RemileDialogPanel.present(title: title, in: window) { close in
            EquationTemplatePrompt(title: title, source: source, close: close)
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
        guard let name = sender.representedObject as? String else { return }
        do { try TeXEquationTemplate.remove(name: name) }
        catch { presentError(error) }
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

extension NSFont {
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
    var liveFormatting = false
    func makeNSView(context: Context) -> NSScrollView { controller.makeView() }
    func updateNSView(_ view: NSScrollView, context: Context) {
        controller.setSuggestionsVisible(context.environment.workspaceForeground && !context.environment.workspaceCoveredByModal)
        controller.texTheme = texTheme
        controller.liveFormatting = liveFormatting
        controller.shelterColorScheme = liveFormatting ? context.environment.colorScheme : nil
        controller.setVisualTheme(context.environment.workspaceVisualTheme)
        controller.completionFile = completionFile
        controller.writingReview = writingReview
        controller.externalRanges = externalRanges; controller.showExternalEdits = showExternalEdits
        let binding = _source
        controller.changed = { binding.wrappedValue = $0 }; controller.update(source, size: size, serif: serif, document: documentID)
    }
}


private struct EquationTemplatePrompt: View {
    let title: String
    let source: String
    let close: () -> Void
    @State private var name = ""
    @State private var saveFailed = false
    @FocusState private var nameFocused: Bool

    private var canSave: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.utf8.count <= 80 && !trimmed.contains(where: \.isNewline)
    }

    var body: some View {
        RemilePrompt(title: title, actionTitle: "Save", size: .form, canConfirm: canSave,
                     cancel: close, confirm: save) {
            RemileDialogMessage("Use the same name to replace an existing template.")
            TextField("Template name", text: $name)
                .modifier(PreferenceFieldStyle())
                .focused($nameFocused)
                .task { nameFocused = true }
            if saveFailed {
                Text("Could not save the template. Check that remile storage is available. Use a selection under 4 KB. You can save up to 40 templates.")
                    .foregroundStyle(RemileStyle.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func save() {
        if TeXEquationTemplate.save(name: name, source: source) { close() }
        else { saveFailed = true }
    }
}
