import SwiftUI
import UniformTypeIdentifiers

struct ManuscriptReviewPanel: View {
    @Environment(\.workspaceVisualTheme) private var visualTheme
    @ObservedObject var project: TeXProject
    @ObservedObject private var store: ManuscriptReviewStore
    @StateObject private var state = State()
    private final class State: ObservableObject {
        @Published var error: String?
        @Published var hashes: [String: String] = [:]
        @Published var confirmClear = false
    }
    init(project: TeXProject, store: ManuscriptReviewStore? = nil) { self.project = project; self.store = store ?? project.review }
    var body: some View {
        VStack(spacing: 0) {
            WorkspaceCommandBar {
                Text("Manuscript review").font(visualTheme.panelHeadingFont).accessibilityAddTraits(.isHeader)
                Spacer(minLength: RemileControl.spacing)
                AIProviderButton()
            }
            VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                actions(compact: false)
                actions(compact: true)
            }
            Text("Questions to consider.").font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
            if let message = state.error ?? store.message { Text(message).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk).textSelection(.enabled) }
            WorkspaceRule(subdued: true)
            if store.archive.runs.isEmpty && !store.running {
                Text("Review the current file. Saved questions stay until you clear them.")
                    .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(store.archive.runs.reversed()) { run in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(run.scope).font(RemileType.caption.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                            Text(run.createdAt.formatted(date: .abbreviated, time: .shortened)).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                            if run.sourceHashes.contains(where: { state.hashes[$0.key] != $0.value }) { Text("Source changed · check context").font(RemileType.caption).foregroundStyle(RemileStyle.warning) }
                            if run.questions.isEmpty { Text("No questions returned for this scope.").font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk) }
                            ForEach(run.questions) { item in
                                WorkspaceRule(subdued: true)
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(item.question).font(visualTheme.controlFont.weight(.semibold)).textSelection(.enabled)
                                    Text(item.reason).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk).textSelection(.enabled)
                                    ForEach(Array(item.anchors.enumerated()), id: \.offset) { _, anchor in
                                        Button { reveal(anchor) } label: {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(anchor.file + ":" + String(anchor.line + 1))
                                                    .foregroundStyle(visualTheme.accent).lineLimit(2)
                                                Text(anchor.quote).lineLimit(4).foregroundStyle(RemileStyle.secondaryInk)
                                            }.frame(maxWidth: .infinity, alignment: .leading)
                                        }.buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
                                            .font(RemileType.caption).remileHelp("Locate the quoted passage in the current source")
                                    }
                                }.padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }.scrollContentGutter()
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.background(RemileStyle.background)
            .task(id: String(project.editRevision) + ":" + String(project.fileRevision)) { state.hashes = project.sourceHashes }
            .remileDecision("Clear saved questions?", isPresented: $state.confirmClear,
                            action: "Move to Trash", message: store.running
                            ? "The current review will stop. Saved questions will move to Trash."
                            : "Saved questions for this project will move to Trash.", destructive: true) {
                do { try store.clear(); state.error = nil }
                catch { state.error = error.localizedDescription }
            }
    }
    private func actions(compact: Bool) -> some View {
        HStack(spacing: 8) {
            if store.running { RemileProgress().controlSize(.small).accessibilityLabel("Review in progress"); Button("Stop") { store.stop() } }
            else { Button(compact ? "Review" : "Review file") { do { state.error = nil; try store.start(buffers: project.buffers, selected: project.selected) } catch { state.error = error.localizedDescription } }.disabled(project.buffers[project.selected] == nil) }
            Spacer(minLength: 0)
            RemileCommandMenu(title: "Export review questions", iconOnly: true, commands: [
                .init(title: "Markdown…") { export(json: false) },
                .init(title: "JSON…") { export(json: true) }
            ]) { SymbolIcon(systemName: "square.and.arrow.up") }.disabled(store.archive.runs.isEmpty)
            Button("Clear…") { state.confirmClear = true }.disabled(!store.hasSavedData)
        }.font(RemileType.caption)
    }
    private func reveal(_ anchor: ReviewAnchor) {
        guard let source = project.buffers[anchor.file] else { state.error = "The source file is no longer available. The saved question is kept."; return }
        if SourceDigest.sha256(source) == anchor.sourceSHA256 { project.visit(file: anchor.file, line: anchor.line); return }
        guard source.components(separatedBy: anchor.quote).count == 2, let range = source.range(of: anchor.quote) else { state.error = "The passage has changed or is ambiguous. The saved question is kept."; return }
        project.visit(file: anchor.file, line: source[..<range.lowerBound].filter { $0 == "\n" }.count)
    }
    private func export(json: Bool) {
        let panel = NSSavePanel(); panel.allowedContentTypes = json ? [.json] : [.remileMarkdown]
        panel.nameFieldStringValue = project.displayName.replacingOccurrences(of: "/", with: "-") + " review." + (json ? "json" : "md")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { let bytes = json ? try ReviewArchive.encoder().encode(store.archive) : Data(store.archive.markdown().utf8); try bytes.write(to: url, options: .atomic) }
        catch { state.error = error.localizedDescription }
    }
}
