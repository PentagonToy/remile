import AppKit
import SwiftUI

final class UserGuidePresentation: ObservableObject {
    enum Topic: String, CaseIterable {
        case search = "Search", reference = "Reference", pdf = "PDF", latex = "LaTeX", overleaf = "Overleaf"
        case shelter = "Shelter", writing = "Writing", assistant = "AI & privacy", commandLine = "Command line"

        var symbol: String? {
            switch self {
            case .search: "magnifyingglass"
            case .reference: "books.vertical"
            case .pdf: "doc.richtext"
            case .latex: "chevron.left.forwardslash.chevron.right"
            case .overleaf: "leaf"
            case .shelter: nil
            case .writing: "square.and.pencil"
            case .assistant: "sparkles"
            case .commandLine: "terminal"
            }
        }

        var instructions: [(String, String)] {
            switch self {
            case .search: [
                ("Index a folder", "Use Indexed folders to add PDFs or Markdown from your Mac."),
                ("Find a passage", "Enter keywords and press Return. Use Find evidence for a complete sentence."),
                ("Check the source", "Select a match to see the original page or section.")
            ]
            case .reference: [
                ("Save a paper", "Drop a PDF or BibTeX on Reference, or use Save reference in Search."),
                ("Insert a citation", "In a LaTeX source file, type \\cite{ or open Reference from the editor."),
                ("Check the bibliography", "Choose the destination .bib when the project has more than one.")
            ]
            case .pdf: [
                ("Add a note", "Open Notes and choose Add note. Select text first to anchor the note to a passage."),
                ("Reply to a note", "Choose Reply below the message, then Add reply. Press ⌘Return from the editor to submit."),
                ("Keep your edits", "Press ⌘S to save the PDF. Use Export to share the notes as Markdown or JSON.")
            ]
            case .latex: [
                ("Open a project", "Open the project folder. Use Files to choose a source file."),
                ("Build the PDF", "Choose Compile. View errors from the compile toolbar if the build stops."),
                ("Move between source and PDF", "Use SyncTeX to find the corresponding source or PDF location.")
            ]
            case .overleaf: [
                ("Connect a project", "Use the Overleaf workspace to choose a project and download its files."),
                ("Read a comment", "Open Review. Select Current file to show its threads and changes."),
                ("Send a reply", "Choose Reply in the thread. Send reply posts it to your collaborators on Overleaf.")
            ]
            case .shelter: [
                ("Write a note", "Open Shelter and choose New note or press ⌘N. Your edits save as you write."),
                ("Write with sources", "Open Reference to insert a citation. Headings and maths render as you write."),
                ("Organise notes", "Control-click a note or folder to rename it, move it, or send it to the Trash."),
                ("Continue on another Mac", "Connect both Macs to the same remile folder in Settings → Storage. Open Shelter to resume your latest note.")
            ]
            case .writing: [
                ("Start a document", "Choose Writer or Markdown from Home."),
                ("Preview Markdown", "Choose Split to type beside the preview."),
                ("Resume later", "Choose Continue on Home. The button shows the name and type of your latest document.")
            ]
            case .assistant: [
                ("Choose a provider", "Open Settings → AI. Apple Intelligence runs on this Mac."),
                ("Check what leaves your Mac", "ChatGPT receives your question and relevant context when you ask.")
            ]
            case .commandLine: [
                ("Find a command", "Search help by task, such as “edit note” or “manage extensions”."),
                ("Read only what you need", "Use --find to jump to a passage or --start-line and --lines to choose an excerpt."),
                ("Apply an edit", "Use a saved file path or an editor target. Pass the hash from read and check the change with --dry-run.")
            ]
            }
        }
    }

    @Published var topic = Topic.search
    @Published var more = false
}

struct UserGuide: View {
    @Environment(\.workspaceVisualTheme) private var theme
    @RemileDismiss private var dismiss
    @ObservedObject private var network = NetworkAccessState.shared
    @StateObject private var state: UserGuidePresentation
    @State private var copiedHelp = false

    private let takeTour: () -> Void

    init(presentation: UserGuidePresentation? = nil, takeTour: @escaping () -> Void = {}) {
        self.takeTour = takeTour
        _state = StateObject(wrappedValue: presentation ?? UserGuidePresentation())
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceCommandBar {
                RemileDialogTitle("User guide")
                Spacer()
                Button("Take the tour") {
                    dismiss()
                    takeTour()
                }.buttonStyle(RemileActionStyle())
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 0) {
                topics
                WorkspaceRule(vertical: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        topicLabel(state.topic)
                            .font(RemileType.windowTitle).accessibilityAddTraits(.isHeader)
                        WorkspaceRule()
                        ForEach(state.topic.instructions, id: \.0) { heading, instruction in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(heading).font(RemileType.section)
                                Text(instruction).foregroundStyle(RemileStyle.secondaryInk)
                                    .fixedSize(horizontal: false, vertical: true)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if state.topic == .assistant {
                            DisclosureGroup("Usage and history", isExpanded: $state.more) {
                                Text("Your plan’s usage limits apply. Use Settings → AI to manage saved conversations.")
                                    .foregroundStyle(RemileStyle.secondaryInk).padding(.top, 6)
                            }
                        }
                        if state.topic == .commandLine { commandLineHelp }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(20).scrollContentGutter()
                }.id(state.topic).scrollBounceBehavior(.basedOnSize)
            }
            WorkspaceRule()
            HStack {
                Spacer()
                ExternalLink("Full documentation", destination: URL(string: "https://pentagontoy.github.io/remile/")!)
                    .disabled(network.offline)
            }.font(RemileType.small).padding(.horizontal, 14).padding(.vertical, 8)
        }.font(RemileType.control).remileDialogSize(.browser, height: 620).background(theme.canvas)
            .onChange(of: state.topic) { _, _ in copiedHelp = false }
    }

    private var commandLineHelp: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(#"remile --help --find "edit note""#)
                .font(.system(.body, design: .monospaced)).textSelection(.enabled)
            Text("If remile is missing from your PATH, copy the bundled help command into Terminal.")
                .foregroundStyle(RemileStyle.secondaryInk).fixedSize(horizontal: false, vertical: true)
            if let executable = Bundle.main.executableURL {
                Button(copiedHelp ? "Copied" : "Copy bundled help command") {
                    let quoted = "'" + executable.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
                    NSPasteboard.general.clearContents()
                    copiedHelp = NSPasteboard.general.setString(quoted + " --cli --help", forType: .string)
                }.buttonStyle(RemileActionStyle())
            }
        }
    }

    private var topics: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(UserGuidePresentation.Topic.allCases, id: \.self) { topic in
                Button { state.topic = topic } label: {
                    topicLabel(topic).labelStyle(RemileNavigationLabelStyle())
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                        .padding(.horizontal, 8).contentShape(Rectangle())
                        .background(topic == state.topic ? RemileStyle.accent.opacity(0.14) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: theme.controlRadius))
                }.buttonStyle(RemilePressStyle()).modifier(RemilePointerFeedback())
                    .accessibilityAddTraits(topic == state.topic ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }.padding(9).frame(width: 168).background(theme.pane)
    }

    private func topicLabel(_ topic: UserGuidePresentation.Topic) -> some View {
        Label {
            Text(topic.rawValue)
        } icon: {
            if let symbol = topic.symbol {
                SymbolIcon(systemName: symbol, artwork: topic == .pdf ? .pdf : topic == .latex ? .latex : nil)
            }
            else { ActionArtwork(.shelter) }
        }
    }
}
