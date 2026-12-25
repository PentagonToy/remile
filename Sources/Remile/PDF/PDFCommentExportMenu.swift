import SwiftUI
import UniformTypeIdentifiers

struct PDFCommentExportMenu: View {
    @ObservedObject var session: PDFSession
    let name: String
    @StateObject private var state = State()
    private final class State: ObservableObject { @Published var error: String? }
    var body: some View {
        RemileCommandMenu(title: "Export comments", iconOnly: true, commands: [
            .init(title: "Markdown…") { save(.markdown) },
            .init(title: "JSON…") { save(.json) }
        ]) { SymbolIcon(systemName: "square.and.arrow.up") }
            .remileHelp("Export comments")
            .disabled(session.document?.isLocked != false)
            .remileNotice("Unable to export comments", message: $state.error)
    }
    private func save(_ format: PDFCommentExport.Format) {
        let panel = NSSavePanel(); panel.allowedContentTypes = format == .json ? [.json] : [.remileMarkdown]
        panel.nameFieldStringValue = (name as NSString).deletingPathExtension + " comments." + (format == .json ? "json" : "md")
        guard panel.runModal() == .OK, let output = panel.url else { return }
        do { try PDFCommentExport.data(session.exportComments(name: name), format: format).write(to: output, options: .atomic) }
        catch { state.error = error.localizedDescription }
    }
}
