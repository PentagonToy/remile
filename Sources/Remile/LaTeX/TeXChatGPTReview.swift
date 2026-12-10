import SwiftUI
import CryptoKit

struct TeXChatGPTReview: View {
    @ObservedObject var project: TeXProject
    let diagnostic: TeXDiagnostic
    let openLog: () -> Void
    @ObservedObject private var connection = ChatGPTConnection.shared
    @StateObject private var state = State()
    @Environment(\.dismiss) private var dismiss
    private final class State: ObservableObject {
        @Published var busy = false
        @Published var error: String?
        @Published var explanation: String?
        @Published var edit: ChatGPTEdit?
        @Published var settings = false
        var file = ""
        var before = ""
        var task: Task<Void, Never>?
        var key = ""
        var buffers: [String: String] = [:]
        var log = ""
        var main = ""
    }
    private var focus: TeXDiagnostic { TeXDiagnostics.repairFocus(diagnostic, entries: project.diagnostics) }
    private var needsRecompile: Bool { project.compiling || project.diagnosticsAreStale }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { GPTMark(); Text("Fix LaTeX error").font(RemileType.heading); Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            if needsRecompile {
                Text(project.compiling ? "Wait for the build to finish." : "Recompile to check the current source.")
                    .font(RemileType.callout)
            } else if state.busy {
                ProgressView("Checking the build error…").controlSize(.small).padding(.vertical, 8)
            }
            else if let edit = state.edit {
                Text(state.file).font(RemileType.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if let reason = edit.shortReason {
                    Text(reason).font(RemileType.callout).lineLimit(2)
                }
                HStack(alignment: .top) { preview("Current", edit.before, colour: RemileStyle.warning); preview("Suggested", edit.after, colour: RemileStyle.success) }.frame(height: 112)
                HStack {
                    Spacer()
                    Button("Apply and compile") { apply(edit) }
                        .buttonStyle(RemileActionStyle(emphasis: .primary))
                        .disabled(project.buffers != state.buffers || project.log != state.log || project.main != state.main)
                }
            } else if let explanation = state.explanation {
                Text(explanation).font(RemileType.callout).lineLimit(3).textSelection(.enabled)
                Button("View build log") { openLog(); dismiss() }
            } else {
                Text(state.error ?? focus.displayMessage).font(RemileType.callout).lineLimit(2)
                HStack {
                    if !connection.connected { Button("Connect ChatGPT") { state.settings = true } }
                    else { Button(state.error == nil ? "Suggest fix" : "Try again") { request() }.disabled(AIUsage.shared.reason != nil) }
                    if state.error != nil { Button("View build log") { openLog(); dismiss() } }
                }
            }
        }.padding(18).frame(width: 460).background(RemileStyle.background)
            .task { if connection.connected, state.task == nil { request() } }
            .sheet(isPresented: $state.settings) { ChatGPTSettings() }
            .onDisappear { state.task?.cancel() }
    }
    private func preview(_ label: String, _ source: String, colour: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(label).font(RemileType.caption.weight(.semibold)); ScrollView([.horizontal, .vertical]) { Text(source).font(.system(size: 13, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .topLeading).padding(12) }.background(colour.opacity(0.09), in: RoundedRectangle(cornerRadius: 6)) }.frame(maxWidth: .infinity)
    }
    private func request() {
        guard !state.busy, !project.compiling, !project.diagnosticsAreStale, AIUsage.shared.reason == nil else { return }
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
        state.key = connection.model + file + SHA256.hash(data: Data((source + String(decoding: data, as: UTF8.self)).utf8)).map { String(format: "%02x", $0) }.joined()
        if let edit = TeXFixCache.entries.first(where: { $0.key == state.key })?.edit { state.edit = edit; return }
        state.busy = true
        state.task = Task {
            defer { state.busy = false }
            do {
                let response = try await connection.respond(String(decoding: data, as: UTF8.self), instructions: AssistantPrompts.latexRepair)
                try Task.checkCancellation()
                guard !needsRecompile, project.buffers == state.buffers, project.log == state.log, project.main == state.main else { throw ChatGPTIdentity.Failure("Recompile to check the current source.") }
                let reply = try? ChatGPTEdit.parseRepair(response, source: source)
                guard let edit = reply?.edit else {
                    state.explanation = reply?.nextStep ?? "Check the first error in the build log."
                    return
                }
                state.edit = edit; TeXFixCache.entries.append((state.key, edit)); TeXFixCache.entries = Array(TeXFixCache.entries.suffix(8))
            } catch is CancellationError { }
            catch {
                let message = error.localizedDescription
                state.error = message.count <= 140 && !message.contains(where: \.isNewline) ? message : "ChatGPT could not complete the request."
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
            guard project.applyTool(file: state.file, before: state.before, after: after, name: "ChatGPT LaTeX fix") else { throw ChatGPTIdentity.Failure(project.message ?? "Could not apply this edit.") }
            project.markExternalEdit(file: state.file, before: state.before, after: after)
            project.compile(); dismiss()
        } catch {
            state.edit = nil
            state.error = error.localizedDescription
        }
    }
}

@MainActor private enum TeXFixCache { static var entries: [(key: String, edit: ChatGPTEdit)] = [] }
