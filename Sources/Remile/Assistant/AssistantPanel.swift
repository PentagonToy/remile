import SwiftUI

struct AssistantPanel: View {
    @ObservedObject private var network = NetworkAccessState.shared
    @AppStorage(AIConfiguration.fallbackPreference) private var fallback = true
    @ObservedObject private var usage = AIUsage.shared
    @ObservedObject var assistant: DocumentAssistant
    let passages: [AssistantPassage]
    let topic: String
    let select: (AssistantEvidence) -> Void
    let close: () -> Void
    var retrieve: (@MainActor (String) async throws -> [AssistantPassage])? = nil
    var composerActions: AnyView? = nil
    var selection: String? = nil
    var clearSelection: (() -> Void)? = nil
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.scenePhase) private var phase
    @FocusState private var composing: Bool
    @RemileMotionDisabled private var reduceMotion
    @AppStorage("assistant.provider") private var provider = "Apple Intelligence"
    private var isOff: Bool { provider == "Off" }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: RemileControl.spacing) {
                Text("Ask").font(theme.panelHeadingFont).accessibilityAddTraits(.isHeader)
                Spacer()
                if !isOff { AIProviderButton() }
                if !isOff || !assistant.turns.isEmpty || !assistant.question.isEmpty {
                    Button("Clear") { assistant.clear() }.buttonStyle(RemileActionStyle(emphasis: .quiet))
                        .disabled(assistant.turns.isEmpty && assistant.question.isEmpty)
                        .remileHelp("Clear conversation").accessibilityLabel("Clear conversation")
                }
                Button { assistant.cancel(); close() } label: { SymbolIcon(systemName: "xmark") }
                    .buttonStyle(RemileToolStyle()).remileHelp("Close Ask").accessibilityLabel("Close Ask")
            }.padding(.horizontal, 12).padding(.vertical, 3).background(theme.toolbar)
            WorkspaceRule(subdued: true)
            if !isOff {
                Text(assistant.availability.hasPrefix("On-device") ? "Apple Intelligence · " + assistant.availability : assistant.availability.isEmpty ? provider : assistant.availability)
                    .font(RemileType.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 10)
            }
            if assistant.loadingHistory {
                PreferenceProgress("Loading history…").frame(maxHeight: .infinity)
            } else if isOff && assistant.turns.isEmpty {
                offControls.frame(maxHeight: .infinity)
            } else {
                conversationList
            }
            if let message = assistant.message, assistant.turns.isEmpty {
                Text(message).font(RemileType.caption).foregroundStyle(.secondary).padding(.horizontal, 14)
            }
            if !isOff {
                composer
            } else if assistant.loadingHistory || !assistant.turns.isEmpty {
                offControls.padding(.bottom, RemileControl.rowSpacing)
            }
        }.frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.pane).onAppear { assistant.useEngine(.selected) }
            .onChange(of: provider) { assistant.useEngine(.selected) }
            .onChange(of: usage.online) { assistant.checkAvailability() }
            .onChange(of: network.offline) { assistant.useEngine(.selected) }
            .onChange(of: fallback) { assistant.useEngine(.selected) }
            .onChange(of: usage.paused) { assistant.checkAvailability() }
            .onChange(of: phase) { if phase == .active { assistant.checkAvailability() } }
    }

    private var offControls: some View {
        VStack(spacing: RemileControl.spacing) {
            Text("AI is off").font(theme.panelHeadingFont).foregroundStyle(theme.ink)
            AIProviderButton(title: "Choose AI")
        }.frame(maxWidth: .infinity)
    }

    private var conversationList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if assistant.turns.isEmpty {
                        Text("Ask about this document").font(RemileType.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(assistant.turns) { turn in conversation(turn) }
                    if assistant.working {
                        HStack(spacing: 8) {
                            if assistant.progress == nil { RemileProgress().controlSize(.small).accessibilityHidden(true) }
                            Text(assistant.stage).font(RemileType.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Stop") { assistant.cancel() }.font(RemileType.caption)
                        }
                        if let progress = assistant.progress {
                            RemileProgress(value: progress).accessibilityLabel("Reading PDF pages")
                        }
                    }
                    Color.clear.frame(height: 1).id("conversation-bottom")
                }.padding(14)
            }
            .onChange(of: assistant.turns.count) { scrollToEnd(proxy) }
            .onChange(of: assistant.working) { scrollToEnd(proxy) }
        }
    }

    @ViewBuilder private var composer: some View {
        if let selection {
            VStack(alignment: .leading, spacing: 6) {
                HStack { SymbolLabel("Selected passage", systemImage: "text.quote"); Spacer(); Button { clearSelection?() } label: { SymbolIcon(systemName: "xmark") }.buttonStyle(.plain).remileHelp("Remove selected passage") }
                Text(selection).lineLimit(3).foregroundStyle(.secondary)
            }.font(RemileType.caption).padding(10).background(RemileStyle.ink.opacity(0.04), in: RoundedRectangle(cornerRadius: theme.controlRadius)).padding(.horizontal, 12)
        }
        if let composerActions {
            composerActions.padding(.horizontal, 12).padding(.top, 10)
        }
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message Ask", text: $assistant.question, axis: .vertical)
                .lineLimit(1...5).textFieldStyle(.plain).focused($composing).padding(.vertical, 7).padding(.leading, 12)
                .onSubmit { ask() }.accessibilityIdentifier("ask.message")
            Button { ask() } label: {
                SymbolIcon(systemName: "arrow.up")
            }.buttonStyle(RemileActionStyle(emphasis: .primary, compactIcon: true)).padding(4)
                .disabled(assistant.working || assistant.loadingHistory || (passages.isEmpty && retrieve == nil))
                .remileHelp(assistant.question.isEmpty ? "Summarise document" : "Send message").accessibilityLabel("Send message")
        }
        .background(RemileStyle.sidebar, in: RoundedRectangle(cornerRadius: theme.controlRadius))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(composing ? RemileStyle.accent : RemileStyle.ink.opacity(theme == .retro ? 0.38 : 0.15)).allowsHitTesting(false))
        .padding(12)
    }
    private func conversation(_ turn: AssistantTurn) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer(minLength: 30)
                Text(turn.question).textSelection(.enabled).padding(.horizontal, 13).padding(.vertical, 10)
                    .foregroundStyle(RemileStyle.onAccent).background(RemileStyle.brand, in: RoundedRectangle(cornerRadius: theme.cardRadius))
                    .accessibilityIdentifier("ask.question")
                    .contextMenu { Button("Copy") { copy(turn.question) } }
            }
            if !turn.answer.isEmpty {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 5) {
                            if turn.generalContext { Text("General context") }
                            else if let note = turn.sourceNote { Text(note) }
                            else if !turn.sources.isEmpty { SymbolLabel("Source linked", systemImage: "link") }
                        }.font(RemileType.caption).foregroundStyle(.secondary)
                        AssistantAnswerText(text: AssistantAnswerDisplay.clean(turn.answer))
                        if !turn.sources.isEmpty {
                            AssistantSources(sources: turn.sources, select: select)
                        }
                    }.padding(13).frame(maxWidth: .infinity, alignment: .leading).background((turn.sources.isEmpty || turn.generalContext ? RemileStyle.sourceUnverified : RemileStyle.sourceLinked).opacity(0.14), in: RoundedRectangle(cornerRadius: theme.cardRadius))
                    .contextMenu { Button("Copy") { copy(AssistantAnswerDisplay.clean(turn.answer)) } }
                    Spacer(minLength: 16)
                }
            }
            if let status = turn.status { Text(status).font(RemileType.caption).foregroundStyle(.secondary) }
        }
    }
    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : RemileMotion.panel) { proxy.scrollTo("conversation-bottom", anchor: .bottom) }
    }
    private func ask() {
        guard !isOff, !assistant.working, !assistant.loadingHistory else { return }
        assistant.useEngine(.selected)
        if let retrieve { assistant.ask(topic: topic, retrieve: retrieve) }
        else { assistant.ask(passages: passages, topic: topic) }
    }
}


private struct AssistantSources: View {
    let sources: [AssistantEvidence]
    let select: (AssistantEvidence) -> Void
    @StateObject private var presentation = Presentation()
    @RemileMotionDisabled private var reduceMotion
    private final class Presentation: ObservableObject { @Published var expanded = false }
    var body: some View {
        DisclosureGroup(isExpanded: $presentation.expanded) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(sources) { source in
                    Button { select(source) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("[\(source.number)] \(source.location.name) · \(source.location.label)").font(.system(size: 13, weight: .medium))
                            Text(source.text).font(RemileType.caption).lineLimit(3).foregroundStyle(.secondary)
                        }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).remileHelp("Show cited passage").accessibilityIdentifier("ask.source.\(source.number)")
                }
            }.padding(.top, 8)
        } label: {
            SymbolLabel("\(sources.count) \(sources.count == 1 ? "source" : "sources")", systemImage: "quote.bubble").font(RemileType.caption)
        }.tint(RemileStyle.accent).accessibilityIdentifier("ask.sources")
            .animation(reduceMotion ? nil : RemileMotion.disclosure, value: presentation.expanded)
    }
}


/// Native selectable paragraphs preserve readable spacing and lightweight Markdown structure.
private struct AssistantAnswerText: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(ReadableMath.display(text).components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, paragraph in
                let heading = paragraph.hasPrefix("#")
                let content = heading ? paragraph.replacingOccurrences(of: "^#{1,6}\\s+", with: "", options: .regularExpression) : paragraph
                Text((try? AttributedString(markdown: content, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(content))
                    .font(heading ? RemileType.heading : RemileType.body).lineSpacing(5)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
