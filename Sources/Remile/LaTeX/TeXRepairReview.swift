import SwiftUI
import CryptoKit

struct TeXRepairReview: View {
    @Environment(\.workspaceVisualTheme) private var visualTheme
    @ObservedObject var project: TeXProject
    let diagnostic: TeXDiagnostic
    let provider: TeXRepairProvider
    let openLog: () -> Void
    let close: () -> Void
    @ObservedObject private var connection = ChatGPTConnection.shared
    @ObservedObject private var gemma = GemmaRepair.shared
    @ObservedObject private var usage = AIUsage.shared
    @ObservedObject private var network = NetworkAccessState.shared
    @StateObject private var state = State()
    private final class State: ObservableObject {
        @Published var busy = false
        @Published var error: String?
        @Published var explanation: String?
        @Published var edit: ChatGPTEdit?
        @Published var settings = false
        var file = ""
        var before = ""
        var task: Task<Void, Never>?
        var buffers: [String: String] = [:]
        var log = ""
        var main = ""
    }
    private var focus: TeXDiagnostic { TeXDiagnostics.repairFocus(diagnostic, entries: project.diagnostics) }
    private var needsRecompile: Bool { project.compiling || project.diagnosticsAreStale }
    private var needsConnection: Bool {
        provider == .gemma ? !gemma.saved : usage.needsConnection
    }
    private var unavailable: String? {
        if provider == .manual { return "LaTeX repair is off." }
        if network.offline || !usage.online { return "Go online to request a fix." }
        if provider == .chatGPT { return usage.active ? "ChatGPT is answering another request." : usage.reason }
        if gemma.busy { return "Gemma 4 is checking another error." }
        return gemma.quotaMessage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: RemileControl.spacing) {
                TeXRepairSymbol(provider: provider)
                    .accessibilityHidden(true)
                RemileDialogTitle("Fix LaTeX error")
                Spacer()
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
            if needsRecompile {
                Text(project.compiling ? "Wait for the build to finish." : "Recompile to check the current source.")
                    .font(RemileType.callout)
            } else if state.busy {
                PreferenceProgress("Checking the error…")
                    .frame(minHeight: 72)
            } else if let edit = state.edit {
                Text(state.file).font(RemileType.caption).foregroundStyle(visualTheme.secondaryInk)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                if let reason = edit.shortReason {
                    Text(reason).font(RemileType.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let excerpt = TeXRepairExcerpt(edit)
                preview("Current", change: excerpt.current, context: excerpt, colour: RemileStyle.warning)
                preview("Suggested", change: excerpt.suggested, context: excerpt, colour: RemileStyle.success)
                HStack {
                    Spacer()
                    Button("Apply and compile") { apply(edit) }
                        .buttonStyle(RemileActionStyle(emphasis: .primary))
                        .disabled(project.buffers != state.buffers || project.log != state.log || project.main != state.main)
                }
            } else if let explanation = state.explanation {
                Text(explanation).font(RemileType.callout).lineLimit(3).textSelection(.enabled)
                Button("View build log") { openLog(); close() }
            } else {
                Text(state.error ?? focus.displayMessage).font(RemileType.callout).lineLimit(3)
                if !needsConnection, let unavailable, unavailable != state.error {
                    SettingsHint(unavailable)
                } else if !needsConnection && state.error == nil {
                    SettingsHint("Send the relevant source and build diagnostics to " + (provider == .gemma ? "Cloudflare Workers AI." : "ChatGPT."))
                }
                HStack {
                    if needsConnection { Button("Open AI Settings") { state.settings = true } }
                    else {
                        Button(state.error == nil ? "Suggest Fix" : "Try Again", action: request)
                            .buttonStyle(RemileActionStyle(emphasis: .primary)).disabled(unavailable != nil)
                    }
                    if state.error != nil { Button("View build log") { openLog(); close() } }
                }
            }
        }.padding(18).remileDialogSize(.form).background(RemileStyle.background)
            .remileSheet(isPresented: $state.settings) { ChatGPTSettings() }
            .onDisappear { state.task?.cancel() }
    }
    private func preview(_ label: String, change: Substring, context: TeXRepairExcerpt, colour: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: visualTheme.controlRadius)
        let snippet = highlightedCode(change, context: context, colour: colour)
        return VStack(alignment: .leading, spacing: RemileControl.spacing) {
            Text(label).font(visualTheme.controlFont.weight(.semibold)).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .vertical) {
                snippet
                ScrollView { snippet.padding(.trailing, ScrollContentSpacing.gutter - RemileControl.rowSpacing) }
            }
            .frame(maxHeight: 128, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .background(visualTheme.field, in: shape)
            .overlay { shape.strokeBorder(colour.opacity(0.55)).allowsHitTesting(false) }
        }
    }

    private func highlightedCode(_ change: Substring, context: TeXRepairExcerpt, colour: Color) -> some View {
        let content: Text
        if change.isEmpty && context.leading.isEmpty && context.trailing.isEmpty {
            content = Text("Remove this text").foregroundStyle(visualTheme.secondaryInk)
        } else {
            var source = AttributedString(context.leading)
            var highlighted = AttributedString(change)
            highlighted.backgroundColor = colour.opacity(0.28)
            highlighted.underlineStyle = .single
            source += highlighted
            source += AttributedString(context.trailing)
            content = Text(source).font(.system(size: 13, design: .monospaced))
        }
        return content
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(RemileControl.rowSpacing)
    }
    private func request() {
        guard !state.busy, !needsRecompile, !needsConnection, unavailable == nil else { return }
        let entries = project.diagnostics
        let focus = TeXDiagnostics.repairFocus(diagnostic, entries: entries)
        state.error = nil; state.explanation = nil
        let location = project.diagnosticLocation(focus, allowFileOnly: true)
        if focus.file != nil, location == nil {
            state.explanation = "The compiler reported this error in a file outside the project."
            return
        }
        let file = location?.file ?? project.main
        guard let source = project.buffers[file] else { return }
        state.file = file; state.before = source; state.error = nil
        state.buffers = project.buffers; state.log = project.log; state.main = project.main
        let input = TeXDiagnostics.repairEvidence(selected: diagnostic, focus: focus, entries: entries, file: file, excerpt: Self.excerpt(source, line: focus.line), main: project.main, preamble: project.buffers[project.main] ?? "", log: project.log)
        guard let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]) else { return }
        let payload = String(decoding: data, as: UTF8.self)
        let model = provider == .gemma ? GemmaRepair.model : connection.model
        let hash = SHA256.hash(data: Data((source + payload).utf8))
        let key = provider.rawValue + "|" + model + "|" + file + "|" + hash.description
        if let edit = TeXFixCache.entries.first(where: { $0.key == key })?.edit { state.edit = edit; return }
        state.busy = true
        state.task = Task {
            defer { state.busy = false }
            do {
                @MainActor func checkSource() throws {
                    guard !needsRecompile, project.buffers == state.buffers, project.log == state.log, project.main == state.main else {
                        throw ChatGPTIdentity.Failure("Recompile to check the current source.")
                    }
                }
                let reply: (edit: ChatGPTEdit?, nextStep: String?)?
                if provider == .gemma {
                    reply = try await gemma.suggest(payload, source: source, checkSource: checkSource)
                } else {
                    let response = try await connection.respond(payload, instructions: AssistantPrompts.latexRepair)
                    try Task.checkCancellation()
                    try checkSource()
                    reply = try? ChatGPTEdit.parseRepair(response, source: source)
                }
                guard let edit = reply?.edit else {
                    state.explanation = reply?.nextStep ?? "Check the first error in the build log."
                    return
                }
                state.edit = edit; TeXFixCache.entries.append((key, edit)); TeXFixCache.entries = Array(TeXFixCache.entries.suffix(8))
            } catch is CancellationError { }
            catch {
                let message = error.localizedDescription
                guard !Task.isCancelled else { return }
                state.error = message.count <= 140 && !message.contains(where: \.isNewline) ? message : provider.rawValue + " could not complete the request."
            }
        }
    }
    static func excerpt(_ source: String, line: Int?) -> String {
        if source.utf8.count <= 12_000 { return source }
        let lines = source.components(separatedBy: "\n"), index = max(0, min(lines.count - 1, (line ?? 1) - 1))
        return AssistantEvidence.bounded(lines[max(0, index - 30)..<min(lines.count, index + 31)].joined(separator: "\n"), bytes: 12_000)
    }
    private func apply(_ edit: ChatGPTEdit) {
        do {
            guard !needsRecompile, project.buffers == state.buffers, project.log == state.log, project.main == state.main else { throw ChatGPTIdentity.Failure("Recompile to check the current source.") }
            let after = try edit.applying(to: state.before)
            guard project.applyTool(file: state.file, before: state.before, after: after, name: provider.rawValue + " LaTeX fix") else { throw ChatGPTIdentity.Failure(project.message ?? "Could not apply this edit.") }
            project.compile(); close()
        } catch {
            state.edit = nil
            state.error = error.localizedDescription
        }
    }
}

/// Keep the entire changed span, with a short excerpt of the shared context.
struct TeXRepairExcerpt {
    let leading: String
    let current: Substring
    let suggested: Substring
    let trailing: String

    init(_ edit: ChatGPTEdit) {
        let prefix = zip(edit.before, edit.after).prefix { $0 == $1 }.count
        let before = edit.before.dropFirst(prefix)
        let after = edit.after.dropFirst(prefix)
        let suffix = zip(before.reversed(), after.reversed()).prefix { $0 == $1 }.count
        let contextLength = 48
        leading = (prefix > contextLength ? "…" : "") + edit.before.prefix(prefix).suffix(contextLength)
        current = before.dropLast(suffix)
        suggested = after.dropLast(suffix)
        trailing = before.suffix(suffix).prefix(contextLength) + (suffix > contextLength ? "…" : "")
    }
}

@MainActor private enum TeXFixCache { static var entries: [(key: String, edit: ChatGPTEdit)] = [] }

struct TeXRepairSymbol: View {
    let provider: TeXRepairProvider
    @ObservedObject private var gemma = GemmaRepair.shared
    @ObservedObject private var chatGPT = ChatGPTConnection.shared
    @ObservedObject private var network = NetworkAccessState.shared

    var body: some View {
        switch provider {
        case .manual:
            EmptyView()
        case .gemma:
            SymbolIcon(systemName: gemma.saved && !network.offline && gemma.quotaMessage == nil ? "cloud.fill" : "cloud")
                .foregroundStyle(gemma.quotaMessage != nil ? RemileStyle.warning
                    : gemma.saved && !network.offline ? RemileStyle.ink : RemileStyle.secondaryInk)
        case .chatGPT:
            GPTMark().frame(width: RemileControl.iconSlot, height: RemileControl.iconSlot)
                .opacity(chatGPT.connected && !chatGPT.credentialUnavailable && !chatGPT.needsSignIn && !network.offline ? 1 : 0.55)
        }
    }
}
