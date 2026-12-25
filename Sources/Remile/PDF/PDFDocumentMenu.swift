import AppKit
import SwiftUI

struct PDFDocumentMenu: View {
    var reader: ReadingSession?
    @ObservedObject var zoom: ReaderZoom
    let compact: Bool
    let showsOverview: Bool
    @State private var applications: [PDFFileAccess.Application] = []

    var body: some View {
        RemileCommandMenu(title: "PDF options", iconOnly: true, commands: commands) {
            SymbolIcon(systemName: "ellipsis")
        }.remileHelp("PDF options")
        .task(id: reader?.url) {
            applications = reader?.url.map(PDFFileAccess.applications(for:)) ?? []
        }
    }

    private var commands: [RemileMenuCommand] {
        var items = compact ? zoom.menuCommands(enabled: !showsOverview) : []
        if let reader, let url = reader.url {
            let openWith: [RemileMenuCommand] = applications.map { application in
                .init(title: application.name) { reader.openPDF(in: application.url) }
            }
            items.append(.init(title: "Open With", startsGroup: compact,
                               children: openWith.isEmpty ? [.init(title: "No other PDF apps", enabled: false)] : openWith))
            items.append(.init(title: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) })
            items.append(.init(title: reader.hasPDFLocalEdits ? "Reload PDF…" : "Reload PDF", startsGroup: true) { reader.reloadPDFFile() })
        }
        return items
    }
}

struct PDFFileNotice: View {
    @ObservedObject var reader: ReadingSession

    var body: some View {
        if let message = reader.pdfSaveFailure?.message ?? reader.pdfFileError
            ?? (reader.pdfChangedOutside ? "This PDF changed in another app." : nil) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: RemileControl.spacing) {
                    notice(message).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: RemileControl.spacing)
                    actions.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: RemileControl.spacing) {
                    notice(message).fixedSize(horizontal: false, vertical: true)
                    HStack { Spacer(minLength: 0); actions }
                }
            }
            .padding(RemileControl.spacing).frame(maxWidth: .infinity, alignment: .leading)
            .buttonStyle(RemileActionStyle()).background(RemileStyle.editorBar)
        }
    }

    private func notice(_ message: String) -> some View {
        Text(message).font(RemileType.caption).foregroundStyle(RemileStyle.ink).textSelection(.enabled)
    }

    private var actions: some View {
        HStack(spacing: RemileControl.spacing) {
            if let failure = reader.pdfSaveFailure {
                Button("Dismiss") { reader.dismissPDFSaveFailure() }
                if failure.offersCopy { saveCopy }
            } else if reader.pdfChangedOutside {
                Button(reader.hasPDFLocalEdits ? "Reload…" : "Reload") { reader.reloadPDFFile() }
                saveCopy
            } else {
                Button("Dismiss") { reader.dismissPDFFileError() }
            }
        }
    }

    private var saveCopy: some View {
        Button("Save a Copy…") { reader.saveCopy() }
            .buttonStyle(RemileActionStyle(emphasis: .primary))
    }
}

struct PDFReloadConfirmation: View {
    @ObservedObject var reader: ReadingSession
    let isVisible: Bool

    var body: some View {
        let target = reader.identity
        Color.clear.remileDecision("Reload this PDF?", isPresented: Binding(
            get: { isVisible && reader.confirmsPDFReload },
            set: { reader.confirmsPDFReload = $0 }
        ), action: "Reload", cancel: "Keep Editing", message: "Reloading discards your unsaved edits.", destructive: true) {
            reader.reloadPDFFile(confirmedFor: target)
        }.allowsHitTesting(false)
    }
}
