import SwiftUI

/// Use the same native symbol and control size as adjacent workspace tools.
struct TeXExportButton: View {
    @ObservedObject var project: TeXProject
    var body: some View {
        Menu {
            Button("PDF…") { project.export() }.disabled(project.pdf == nil)
            Button("Word (.docx)…") { project.exportRendered(.docx) }.disabled(project.pdf == nil)
            Button("Markdown (.md)…") { project.exportRendered(.markdown) }.disabled(project.pdf == nil)
            Button("Source (.zip)…") { project.exportSource() }
        } label: {
            DocumentActionIcon(action: .export)
                .frame(width: RemileControl.toolHit, height: RemileControl.toolHit)
                .contentShape(Rectangle())
        }.menuStyle(.button).buttonStyle(.plain).tint(RemileStyle.ink).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Export").remileHelp("Export a document or its source")
    }
}
