import SwiftUI

/// Use the same native symbol and control size as adjacent workspace tools.
struct TeXExportButton: View {
    @ObservedObject var project: TeXProject
    let overleafConnection: OverleafConnection?
    @State private var copyError: String?

    var body: some View {
        var commands: [RemileMenuCommand] = [
            .init(title: "PDF…", enabled: project.pdf != nil) { project.export() },
            .init(title: "Word (.docx)…", enabled: project.pdf != nil) { project.exportRendered(.docx) },
            .init(title: "Markdown (.md)…", enabled: project.pdf != nil) { project.exportRendered(.markdown) },
            .init(title: "Source (.zip)…") { project.exportSource() }
        ]
        if let overleafConnection {
            commands.append(.init(title: LocalDocumentIDs.Kind.latex.copyTitle, startsGroup: true) {
                OverleafProjectIDButton.copyID(overleafConnection)
            })
        } else if !project.isDraft {
            commands.append(.init(title: LocalDocumentIDs.Kind.latex.copyTitle, startsGroup: true) {
                LocalDocumentIDs.copy(project.root, kind: .latex) { copyError = $0 }
            })
        }
        return RemileCommandMenu(title: "Export", iconOnly: true, commands: commands) {
            DocumentActionIcon(action: .export)
        }
        .remileHelp("Export a document or its source")
        .remileNotice("Unable to copy project ID", message: $copyError)
    }
}
