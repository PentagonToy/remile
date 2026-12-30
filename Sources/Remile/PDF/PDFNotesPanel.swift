import SwiftUI
import PDFKit

struct PDFNotesPanel: View {
    @ObservedObject var session: PDFSession
    var filename = "Untitled.pdf"
    @FocusState private var filterFocused: Bool
    @State private var showAuthor = false
    @Environment(\.workspaceVisualTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceCommandBar {
                if !session.comments.isEmpty || !session.noteQuery.isEmpty {
                    WorkspaceQueryField(hasQuery: !session.noteQuery.isEmpty, isFocused: filterFocused, clear: {
                        session.noteQuery = ""
                        filterFocused = true
                    }) {
                        TextField("Filter notes", text: $session.noteQuery).focused($filterFocused)
                    }
                } else {
                    Text("Notes").font(theme.panelHeadingFont).accessibilityAddTraits(.isHeader)
                    Spacer()
                }
                Button {
                    session.beginComment()
                } label: { SymbolIcon(systemName: "square.and.pencil") }
                    .disabled(!canComment || session.draftContext != nil)
                    .accessibilityLabel("Add note").remileHelp("Add a note on this page")
                if !session.comments.isEmpty { PDFCommentExportMenu(session: session, name: filename) }
            }
            if session.loadingComments && session.comments.isEmpty && session.draftContext == nil {
                PreferenceProgress("Loading notes…").frame(maxHeight: .infinity)
            } else {
                notes
            }
        }.background(theme.pane)
    }

    private var canComment: Bool {
        guard let document = session.document else { return false }
        return document.allowsCommenting && !document.isEncrypted && !document.isLocked
    }

    private var notes: some View {
        let threads = session.visibleThreads
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if threads.isEmpty && session.draftContext == nil {
                        RemileEmptyState(session.noteQuery.isEmpty ? "No notes yet" : "No matching notes",
                                         detail: session.noteQuery.isEmpty && canComment ? "Select text or add a note to this page." : nil)
                    }
                    ForEach(threads) { thread in
                        VStack(alignment: .leading, spacing: 0) {
                            message(thread.root, hasReplies: !thread.replies.isEmpty)
                            ForEach(thread.replies) { reply in
                                WorkspaceRule().padding(.horizontal, 12)
                                message(reply).padding(.leading, 14)
                            }
                        }
                        if thread.id != threads.last?.id { WorkspaceRule(subdued: true).padding(.vertical, 8) }
                    }
                    if let context = session.draftContext,
                       session.noteDraftTarget == nil || !threads.contains(where: containsDraft) {
                        composer(context).id("note-composer")
                    }
                }
                .padding(12).scrollContentGutter()
            }
            .onChange(of: session.draftContext) { _, context in
                if context != nil { DispatchQueue.main.async { proxy.scrollTo("note-composer", anchor: .bottom) } }
            }
            .onChange(of: session.selectedComment) { _, id in
                if let id, session.draftContext == nil { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private func containsDraft(_ thread: PDFSession.Thread) -> Bool {
        thread.root.id == session.noteDraftTarget || thread.replies.contains { $0.id == session.noteDraftTarget }
    }

    private func composer(_ context: String, author: String? = nil) -> some View {
        let title = session.isEditingNote ? "Edit note" : session.isReplyDraft ? author.map { "Reply to " + $0 } ?? "Reply to note" : "New note"
        return ReviewComposer(title: title,
                       context: context, submitTitle: session.isReplyDraft ? "Reply" : session.isEditingNote ? "Save" : "Add",
                       draft: $session.draft, problem: session.editingError, cancel: session.cancelComment,
                       submit: session.saveComment) {
            DisclosureGroup(session.author.isEmpty ? "Author" : "Author · " + session.author, isExpanded: $showAuthor) {
                TextField("Author (optional)", text: $session.author).modifier(PreferenceFieldStyle()).padding(.top, 4)
            }.font(RemileType.small)
        }.background(theme.toolbar)
    }

    private func message(_ comment: PDFSession.Comment, hasReplies: Bool = false) -> some View {
        let selected = session.selectedComment == comment.id
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text(authorName(comment)).font(RemileType.callout.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    Button("Page \(comment.pageNumber)") { session.reveal(comment) }
                        .buttonStyle(RemileActionStyle(emphasis: .quiet)).remileHelp("Show note on the page")
                }
                if let parent = session.parentComment(of: comment) {
                    Text("Reply to \(authorName(parent))").font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk)
                        .lineLimit(1)
                }
                Text(comment.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        noteDate(comment)
                        Spacer(minLength: 0)
                        noteActions(comment, hasReplies: hasReplies)
                    }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 4) {
                        noteDate(comment)
                        HStack(spacing: 6) { noteActions(comment, hasReplies: hasReplies) }
                    }
                }
            }.font(RemileType.callout).padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? RemileStyle.accent.opacity(0.14) : Color.clear)
                .accessibilityAddTraits(selected ? .isSelected : [])
            if session.noteDraftTarget == comment.id, session.draftContext != nil {
                WorkspaceRule()
                composer("", author: authorName(comment)).id("note-composer")
            }
        }.id(comment.id)
    }

    private func authorName(_ comment: PDFSession.Comment) -> String {
        let name = comment.author.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Unknown author" : name
    }

    @ViewBuilder private func noteDate(_ comment: PDFSession.Comment) -> some View {
        if let date = comment.annotation.modificationDate {
            Text(date, format: .dateTime.day().month(.abbreviated).year())
                .font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk)
        }
    }

    @ViewBuilder private func noteActions(_ comment: PDFSession.Comment, hasReplies: Bool) -> some View {
        Button("Reply") { session.beginReply(comment) }
            .buttonStyle(RemileActionStyle(emphasis: .quiet))
            .disabled(!canComment || session.draftContext != nil)
        let canEdit = canComment && session.draftContext == nil
        RemileCommandMenu(title: "Note actions", iconOnly: true, commands: [
            .init(title: "Edit note", enabled: canEdit) { session.beginEditingNote(comment.annotation) },
            .init(title: comment.parent == nil && hasReplies ? "Delete thread" : "Delete note",
                  enabled: canEdit, role: .destructive) { session.deleteAnnotation(comment) }
        ]) { SymbolIcon(systemName: "ellipsis") }
            .remileHelp("Edit or delete this note")
    }
}
