import AppKit
import SwiftUI

/// One bounded search result over an immutable editor snapshot. No background work while closed.
enum EditorFindEngine {
    static let sourceLimit = 4_000_000
    static let matchLimit = 20_000
    struct Options: Equatable { var caseSensitive = false; var regularExpression = false; var wholeWord = false }
    struct Result {
        let source: String
        let expression: NSRegularExpression?
        let matches: [NSTextCheckingResult]
        let truncated: Bool
        let error: String?
    }
    static func search(_ source: String, query: String, options: Options) -> Result {
        func failure(_ message: String) -> Result { .init(source: "", expression: nil, matches: [], truncated: false, error: message) }
        guard !query.isEmpty else { return .init(source: "", expression: nil, matches: [], truncated: false, error: nil) }
        let text = source as NSString
        guard text.length <= sourceLimit, query.utf16.count <= 2000 else { return failure("Use a shorter document or search term.") }
        var pattern = options.regularExpression ? query : NSRegularExpression.escapedPattern(for: query)
        if options.wholeWord { pattern = #"(?<![\p{L}\p{N}_])(?:"# + pattern + #")(?![\p{L}\p{N}_])"# }
        guard let expression = try? NSRegularExpression(pattern: pattern, options: options.caseSensitive ? [] : [.caseInsensitive]) else { return failure("Check the regular expression.") }
        var matches: [NSTextCheckingResult] = [], truncated = false, stopped = false
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(250))
        expression.enumerateMatches(in: source, options: [.reportProgress], range: NSRange(location: 0, length: text.length)) { match, _, stop in
            if Task.isCancelled || ContinuousClock.now > deadline { stopped = true; stop.pointee = true; return }
            if let match {
                if matches.count == matchLimit { truncated = true; stop.pointee = true }
                else { matches.append(match) }
            }
        }
        if stopped { return failure("Search took too long. Try a simpler expression.") }
        return .init(source: source, expression: expression, matches: matches, truncated: truncated, error: nil)
    }
    static func replacingAll(_ result: Result, replacement: String, regex: Bool) -> String? {
        guard !result.truncated, result.error == nil, replacement.utf16.count <= 2000 else { return nil }
        let source = result.source as NSString, output = NSMutableString(capacity: (result.source as NSString).length), limit = sourceLimit * 2
        var location = 0
        for match in result.matches {
            guard !Task.isCancelled else { return nil }
            output.append(source.substring(with: NSRange(location: location, length: match.range.location - location)))
            output.append(Self.replacement(replacement, match: match, result: result, regex: regex))
            guard output.length <= limit else { return nil }
            location = NSMaxRange(match.range)
        }
        guard output.length + source.length - location <= limit else { return nil }
        output.append(source.substring(from: location))
        return output as String
    }
    static func replacement(_ replacement: String, match: NSTextCheckingResult, result: Result, regex: Bool) -> String {
        regex ? result.expression!.replacementString(for: match, in: result.source, offset: 0, template: replacement) : replacement
    }
}

@MainActor final class EditorFindState: ObservableObject {
    @Published var query = "" { didSet { schedule() } }
    @Published var replacement = ""
    @Published var options = EditorFindEngine.Options() { didSet { schedule() } }
    @Published var visible = false
    @Published var showsReplace = false
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var count = 0
    @Published private(set) var current = -1
    @Published private(set) var truncated = false
    @Published private(set) var focus = UUID()
    weak var view: NSTextView?
    var layoutChanged: (() -> Void)?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var result: EditorFindEngine.Result?
    private var waitingToStart = false
    private var pendingSteps = 0
    var countLabel: String { busy ? "Searching…" : truncated ? "20,000+" : count == 0 ? "0 matches" : "\(current + 1) / \(count)" }
    var canReplace: Bool { !busy && result?.source == view?.string && count > 0 && view?.isEditable == true && view?.hasMarkedText() == false }
    func perform(_ action: NSTextFinder.Action) {
        switch action {
        case .hideFindInterface: close()
        case .hideReplaceInterface: showsReplace = false; layoutChanged?()
        case .showFindInterface, .showReplaceInterface:
            visible = true
            showsReplace = action == .showReplaceInterface || showsReplace
            layoutChanged?(); focus = UUID(); schedule(immediate: true)
        case .nextMatch: move(1)
        case .previousMatch: move(-1)
        case .setSearchString:
            if let view, view.selectedRange().length > 0, view.selectedRange().length <= 2000 {
                query = (view.string as NSString).substring(with: view.selectedRange())
            }
        case .replace: replace(all: false)
        case .replaceAll: replace(all: true)
        case .replaceAndFind: replace(all: false)
        default: break
        }
    }
    func close() {
        task?.cancel(); task = nil; generation = UUID()
        waitingToStart = false; pendingSteps = 0
        visible = false; busy = false; result = nil; count = 0; current = -1; error = nil
        layoutChanged?()
        if let view { view.window?.makeFirstResponder(view) }
    }
    func sourceChanged() { if visible { schedule(revealMatch: false) } }
    func toggleReplace() { showsReplace.toggle(); layoutChanged?() }
    private func schedule(immediate: Bool = false, pendingSteps: Int = 0, revealMatch: Bool = true) {
        task?.cancel(); generation = UUID(); result = nil; error = nil; count = 0; current = -1; truncated = false
        waitingToStart = false
        self.pendingSteps = pendingSteps
        guard visible, let view, !query.isEmpty else { busy = false; return }
        busy = true; waitingToStart = !immediate
        let source = view.string, query = query, options = options, generation = generation
        let selection = view.selectedRanges
        let editorWasFocused = view.window?.firstResponder === view
        task = Task { @MainActor [weak self] in
            if !immediate { do { try await Task.sleep(for: .milliseconds(120)) } catch { return } }
            guard !Task.isCancelled, self?.generation == generation else { return }
            self?.waitingToStart = false
            let work = Task.detached(priority: .userInitiated) { EditorFindEngine.search(source, query: query, options: options) }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled, self.generation == generation, let view = self.view, view.string == source else { return }
            self.busy = false; self.result = result; self.error = result.error; self.count = result.matches.count; self.truncated = result.truncated
            let caret = view.selectedRange().location
            let first = result.matches.firstIndex(where: { $0.range.location >= caret }) ?? 0
            let n = result.matches.count
            let steps = self.pendingSteps
            let offset = steps > 0 ? steps - 1 : steps
            self.pendingSteps = 0
            self.current = n == 0 ? -1 : ((first + offset % n) % n + n) % n
            // A search finishing in the background must not steal an editing selection.
            let editingResumed = view.window?.firstResponder === view && !editorWasFocused
            if steps != 0 || (revealMatch && !editingResumed && view.selectedRanges == selection) {
                self.reveal()
            }
        }
    }
    func move(_ offset: Int) {
        if busy, result == nil, !query.isEmpty {
            pendingSteps += offset
            if waitingToStart { schedule(immediate: true, pendingSteps: pendingSteps) }
            return
        }
        guard !busy, let result, result.source == view?.string, count > 0 else { return }
        current = (current + offset + count) % count; reveal()
    }
    private func reveal() {
        guard let result, result.matches.indices.contains(current), let view, view.string == result.source,
              !view.hasMarkedText() else { return }
        let range = result.matches[current].range
        view.setSelectedRange(range); view.scrollRangeToVisible(range)
    }
    func replace(all: Bool) {
        guard canReplace, let result, let view else { return }
        if all && truncated { error = "Narrow the search before replacing all matches."; return }
        guard !all || !result.matches.isEmpty, result.matches.indices.contains(current) else { return }
        if all {
            task?.cancel(); generation = UUID(); let generation = generation
            let replacement = replacement, regex = options.regularExpression
            busy = true
            task = Task { @MainActor [weak self] in
                let work = Task.detached(priority: .userInitiated) { EditorFindEngine.replacingAll(result, replacement: replacement, regex: regex) }
                let text = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                guard let self, !Task.isCancelled, self.generation == generation else { return }
                self.busy = false
                guard let view = self.view, view.string == result.source else { self.sourceChanged(); return }
                guard let text else { self.error = "Use a shorter replacement or a narrower search."; return }
                self.apply(text, range: NSRange(location: 0, length: (result.source as NSString).length), all: true, to: view)
            }
        } else {
            let match = result.matches[current]
            let text = EditorFindEngine.replacement(replacement, match: match, result: result, regex: options.regularExpression)
            guard text.utf16.count <= EditorFindEngine.sourceLimit else { error = "Use a shorter replacement."; return }
            apply(text, range: match.range, all: false, to: view)
        }
    }
    private func apply(_ text: String, range: NSRange, all: Bool, to view: NSTextView) {
        view.window?.makeFirstResponder(view)
        view.breakUndoCoalescing(); view.insertText(text, replacementRange: range)
        view.undoManager?.setActionName(all ? "Replace All" : "Replace"); view.breakUndoCoalescing()
        if visible { schedule() }
    }
}

struct EditorFindBar: View {
    @ObservedObject var state: EditorFindState
    @FocusState private var queryFocused: Bool
    @Environment(\.workspaceVisualTheme) private var theme
    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                searchRow(width: geometry.size.width)
            }.frame(height: 40)
            if state.showsReplace {
                GeometryReader { geometry in
                    HStack(spacing: RemileControl.spacing) {
                        TextField("Replace with", text: $state.replacement).modifier(PreferenceFieldStyle())
                            .accessibilityLabel("Replace with").onSubmit { state.replace(all: false) }
                            .frame(minWidth: 0, maxWidth: .infinity)
                        Button("Replace") { state.replace(all: false) }.disabled(!state.canReplace).fixedSize()
                        Button(geometry.size.width < 410 ? "All" : "Replace All") { state.replace(all: true) }
                            .accessibilityLabel("Replace all").disabled(!state.canReplace || state.truncated).fixedSize()
                    }.padding(.horizontal, RemileControl.spacing).frame(height: 36)
                }.frame(height: 36)
            }
            if let error = state.error { Text(error).font(RemileType.small).foregroundStyle(RemileStyle.warning).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, RemileControl.spacing).frame(height: 24) }
        }.font(theme.controlFont).buttonStyle(RemileToolStyle()).foregroundStyle(RemileStyle.ink).tint(RemileStyle.ink).background(theme.toolbar)
            .onAppear { queryFocused = true }.onChange(of: state.focus) { _, _ in queryFocused = true }
            .onChange(of: state.error) { _, _ in state.layoutChanged?() }.onExitCommand { state.close() }
    }
    private func searchRow(width: CGFloat) -> some View {
        let compact = width < 560
        let narrow = width < 410
        return HStack(spacing: compact ? 4 : RemileControl.spacing) {
            WorkspaceQueryField(hasQuery: !state.query.isEmpty, isFocused: queryFocused, minimumWidth: 0, compact: narrow, clear: {
                state.query = ""
                queryFocused = true
            }) {
                TextField("Find in document", text: $state.query).focused($queryFocused)
                    .accessibilityLabel("Find in document").onSubmit { state.move(1) }
            }
            if compact {
                RemileCommandMenu(title: "Search options", iconOnly: true, commands: [
                    .init(title: "Match case", checked: state.options.caseSensitive) { state.options.caseSensitive.toggle() },
                    .init(title: "Use a regular expression", checked: state.options.regularExpression) { state.options.regularExpression.toggle() },
                    .init(title: "Match whole words", checked: state.options.wholeWord) { state.options.wholeWord.toggle() },
                    .init(title: "Show replace", checked: state.showsReplace) {
                        state.showsReplace.toggle()
                        state.layoutChanged?()
                    }
                ] + (narrow ? [
                    .init(title: "Previous match", enabled: state.count > 0, startsGroup: true) { state.move(-1) }
                ] : [])) { SymbolIcon(systemName: "slider.horizontal.3") }
            } else {
                HStack(spacing: 0) {
                    mode("Aa", selected: state.options.caseSensitive, help: "Match case") { state.options.caseSensitive.toggle() }
                    mode(".*", selected: state.options.regularExpression, help: "Use a regular expression") { state.options.regularExpression.toggle() }
                    mode("W", selected: state.options.wholeWord, help: "Match whole words") { state.options.wholeWord.toggle() }
                }
                Button { state.toggleReplace() } label: { SymbolIcon(systemName: "arrow.left.arrow.right") }
                    .accessibilityLabel("Show or hide replace").remileHelp("Show or hide replace")
            }
            if !narrow {
                Button { state.move(-1) } label: { SymbolIcon(systemName: "chevron.up") }
                    .accessibilityLabel("Previous match").disabled(state.count == 0)
            }
            Button { state.move(1) } label: { SymbolIcon(systemName: "chevron.down") }
                .accessibilityLabel("Next match").disabled(state.count == 0)
            Text(narrow ? compactCount : state.countLabel)
                .font(narrow ? RemileType.small.monospacedDigit() : theme.controlFont.monospacedDigit())
                .lineLimit(1).fixedSize()
                .foregroundStyle(RemileStyle.secondaryInk).frame(minWidth: narrow ? 24 : 64)
                .accessibilityLabel(state.countLabel).remileHelp(state.countLabel)
            Button { state.close() } label: { SymbolIcon(systemName: "xmark") }
                .accessibilityLabel("Close find").remileHelp("Close find · Escape")
        }.padding(.horizontal, narrow ? 6 : RemileControl.spacing).frame(height: 40)
    }

    private var compactCount: String {
        if state.busy { return "…" }
        if state.count == 0 { return "0" }
        return state.countLabel.replacingOccurrences(of: " / ", with: "/")
    }

    private func mode(_ title: String, selected: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).frame(width: RemileControl.toolHit, height: RemileControl.toolHit)
            .background(selected ? RemileStyle.accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: theme.controlRadius))
            .accessibilityLabel(help).accessibilityValue(selected ? "On" : "Off").remileHelp(help)
    }
}
