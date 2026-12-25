import SwiftUI
import PDFKit

struct ReferencePreview: View {
    @Environment(\.workspaceVisualTheme) private var theme
    let record: ReferenceRecord
    @ObservedObject var model: ReferenceModel
    let openPDF: (URL, Int) -> Void
    let addFiles: () -> Void
    var removeFiles: () -> Void = {}
    @StateObject private var state = Presentation()
    @FocusState private var editingFocus: String?
    private final class Presentation: ObservableObject {
        @Published var attachmentID: UUID?
        @Published var requestedPage: Int?
        @Published var preview: Preview?
        @Published var failedRequest: Request?
        @Published var downloadRequest: Request?
        @Published var editingField: String?
        @Published var draft = ""
        @Published var abstractExpanded = false
        var saving = false
        var snapshot: ReferenceRecord?
        let renderer = ReferenceThumbnailRenderer()
    }
    private struct Request: Equatable {
        let attachment: UUID
        let digest: String
        let page: Int

        func matches(_ other: Request?) -> Bool {
            attachment == other?.attachment && digest == other?.digest
        }
    }
    private struct Preview {
        let request: Request
        let page: ReferenceThumbnailRenderer.Page
    }
    private var attachment: ReferenceAttachment? {
        guard let id = state.attachmentID ?? model.previewAttachments[record.id] else { return record.attachments.first }
        return record.attachments.first { $0.matches(id) } ?? record.attachments.first
    }
    var body: some View {
        let attachment = attachment
        let request = attachment.map {
            Request(attachment: $0.id, digest: $0.sha256,
                    page: state.requestedPage ?? model.previewPages[$0.id] ?? 0)
        }
        let preview = state.preview.flatMap { $0.request.matches(request) ? $0.page : nil }
        return ScrollView {
            VStack(spacing: 14) {
                titleHeading
                let linked = model.linkedRemarkable(record)
                if !linked.isEmpty {
                    VStack(alignment: .leading, spacing: RemileControl.spacing) {
                        Text("reMarkable").font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                        ForEach(linked) { source in
                            HStack {
                                Button {
                                    model.selectLibrary(source.library)
                                    model.selected = source.id; model.selectedIDs = [source.id]
                                } label: { SymbolLabel(source.displayTitle, systemImage: "scribble.variable").lineLimit(2) }
                                    .buttonStyle(.plain).remileHelp("View reMarkable notes")
                                Spacer(minLength: 0)
                            }.contextMenu {
                                Button("Disconnect") { model.connectRemarkable(source, to: record, disconnect: true) }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if record.attachments.count > 1 {
                    RemileMenuPicker(title: "PDF", value: attachment?.name ?? "Choose a PDF", selection: Binding(get: { self.attachment?.id }, set: {
                        state.requestedPage = nil
                        state.attachmentID = $0
                        model.previewAttachments[record.id] = $0
                    }), options: record.attachments.map { Optional($0.id) }, label: { id in
                        record.attachments.first { $0.id == id }?.name ?? ""
                    })
                }
                if let preview, let attachment {
                    let index = min(request?.page ?? preview.index, preview.count - 1)
                    HStack(spacing: RemileControl.spacing) {
                        pageButton(-1, index: index, count: preview.count, attachment: attachment.id)
                        Button { model.openAttachment(attachment, from: record, page: preview.index, openPDF: openPDF) } label: {
                            Image(decorative: preview.image, scale: 1).resizable().scaledToFit()
                                .frame(maxWidth: 150, maxHeight: 160).shadow(color: .black.opacity(0.15), radius: 3, y: 2)
                        }.buttonStyle(.plain).accessibilityLabel("Open PDF").remileHelp("Open PDF")
                            .contextMenu { attachmentActions(attachment, page: index) }
                        pageButton(1, index: index, count: preview.count, attachment: attachment.id)
                    }.frame(maxWidth: .infinity).frame(height: 165)
                    HStack(spacing: 8) {
                        Button {
                            model.openAttachment(attachment, from: record, page: preview.index, openPDF: openPDF)
                        } label: { SymbolLabel("Open PDF", systemImage: "doc.richtext") }
                            .buttonStyle(RemileActionStyle())
                            .disabled(model.busy || model.openingAttachment)
                        Text("\(preview.index + 1) / \(preview.count)")
                            .font(RemileType.caption).monospacedDigit().foregroundStyle(RemileStyle.secondaryInk)
                    }
                } else if let request, request == state.downloadRequest, let attachment {
                    Button { model.openAttachment(attachment, from: record, page: request.page, openPDF: openPDF) } label: {
                        SymbolLabel("Open PDF", systemImage: "icloud.and.arrow.down")
                    }.buttonStyle(RemileActionStyle())
                        .disabled(model.busy || model.openingAttachment)
                        .remileHelp("Download and open this PDF")
                        .contextMenu { attachmentActions(attachment, page: request.page) }
                } else if request != nil, request != state.failedRequest {
                    DeferredProgress { RemileProgress().controlSize(.small) }.frame(height: 150)
                } else {
                    HStack(spacing: 8) {
                        SymbolIcon(systemName: "paperclip").accessibilityHidden(true)
                        Text("Attachment").font(RemileType.small)
                        Spacer(minLength: 4)
                        if record.trashed == nil {
                            Button("Attach…", action: addFiles).buttonStyle(RemileActionStyle(emphasis: .quiet))
                                .remileHelp("Attach a local PDF to this reference")
                        }
                    }.foregroundStyle(RemileStyle.secondaryInk).frame(maxWidth: .infinity).padding(.vertical, 4)
                    if let request, request == state.failedRequest {
                        Text("This PDF is unavailable. Add another copy to keep reading.")
                            .font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                WorkspaceRule()
                VStack(spacing: 0) {
                    ForEach(ReferenceMetadata.rows(record).filter { $0.id != "title" }) { row in
                        if row.id == "abstract" {
                            DisclosureGroup("Abstract", isExpanded: $state.abstractExpanded) {
                                Text(row.value).font(RemileType.caption).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).lineSpacing(3).padding(.top, 6)
                            }.font(RemileType.caption).padding(.vertical, 10)
                        } else {
                            HStack(alignment: .top, spacing: 10) {
                                Text(row.label).font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk)
                                    .lineLimit(1).fixedSize(horizontal: true, vertical: false).frame(width: 78, alignment: .trailing)
                                if row.id == "kind", record.trashed == nil, !model.showingTrash {
                                    RemileCommandMenu(title: "Type", commands: ReferenceKind.allCases.map { kind in
                                        .init(title: kind.label, checked: kind.label == row.value) {
                                            model.save(kind.applying(to: record), existing: true, selectAfterSave: false)
                                        }
                                    }) { Text(row.value).lineLimit(1) }
                                        .disabled(model.busy || state.editingField != nil || state.saving)
                                        .remileHelp("Change reference type")
                                } else if state.editingField == row.id {
                                    TextField(row.label, text: $state.draft).modifier(PreferenceFieldStyle(focused: editingFocus == row.id))
                                        .focused($editingFocus, equals: row.id).disabled(model.busy)
                                        .onAppear { editingFocus = row.id }
                                        .onSubmit { commit() }
                                        .onExitCommand { state.editingField = nil; state.snapshot = nil }
                                        .background(InlineEditBoundary(cancel: { state.editingField = nil; state.snapshot = nil }) { commit() })
                                        .remileHelp("Return or click elsewhere to save · Esc cancels")
                                } else {
                                    Text(row.value).textSelection(.enabled).lineSpacing(2).frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle()).highPriorityGesture(TapGesture(count: 2).onEnded { edit(row) })
                                        .accessibilityAction(named: "Edit value") { edit(row) }
                                }
                            }.font(RemileType.caption).padding(.vertical, 7).padding(.horizontal, 2).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if let suggestedKey {
                        Button("Regenerate key") { model.regenerate(record) }
                            .buttonStyle(RemileActionStyle(emphasis: .quiet)).font(RemileType.caption)
                            .disabled(model.busy || state.editingField != nil)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 86)
                            .remileHelp("Use \(suggestedKey). Update documents using the old key.")
                    }
                }.padding(.top, 6).contextMenu {
                    Button("Copy BibTeX", systemImage: "doc.on.clipboard") { model.copy([record]) }
                }
            }.padding(14).scrollContentGutter()
        }.onDisappear { commit() }.background(theme.pane)
            .task(id: request) { await load(request, attachment: attachment) }
    }
    private var suggestedKey: String? {
        guard !model.repository.isReadOnly, !model.showingTrash, record.trashed == nil,
              record.citationKeyLocked != true, record.originalKey == nil, record.remarkable == nil, record.zotero == nil,
              !record.contributors.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !record.year.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let parts = record.key.split(separator: "_", maxSplits: 2)
        guard parts.count >= 2, parts[0] == "Reference" || parts[1] == "nd" else { return nil }
        let key = model.repository.citationKeyRule.key(for: record)
        return key == record.key ? nil : key
    }
    @ViewBuilder private func attachmentActions(_ attachment: ReferenceAttachment, page: Int) -> some View {
        Button("Open PDF") { model.openAttachment(attachment, from: record, page: page, openPDF: openPDF) }
            .disabled(model.busy || model.openingAttachment)
        Button("Reveal in Finder") { model.revealAttachment(attachment) }
        if record.trashed == nil {
            Divider()
            Button(record.attachments.count == 1 ? "Remove attachment" : "Remove attachments…",
                   systemImage: "trash", role: .destructive, action: removeFiles)
                .disabled(model.busy)
        }
    }

    private var titleHeading: some View {
                Group {
                    if state.editingField == "title" {
                        TextField("Title", text: $state.draft, axis: .vertical).modifier(PreferenceFieldStyle())
                            .focused($editingFocus, equals: "title").disabled(model.busy)
                            .onAppear { editingFocus = "title" }.onSubmit { commit() }
                            .onExitCommand { state.editingField = nil; state.snapshot = nil }
                            .background(InlineEditBoundary(cancel: { state.editingField = nil; state.snapshot = nil }) { commit() })
                    } else {
                        Text(record.displayTitle).textSelection(.enabled)
                            .contentShape(Rectangle()).highPriorityGesture(TapGesture(count: 2).onEnded { editTitle() })
                            .accessibilityAction(named: "Edit title") { editTitle() }
                    }
                }.font(.system(size: 17, weight: .semibold)).lineSpacing(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)

    }
    private func editTitle() {
        if let row = ReferenceMetadata.rows(record).first(where: { $0.id == "title" }) { edit(row) }
    }
    private func edit(_ row: ReferenceMetadataRow) {
        guard record.trashed == nil, !model.showingTrash, !model.busy, !state.saving, row.id == "key" || record.fields[row.id] != nil else { return }
        state.snapshot = record; state.draft = row.id == "key" ? record.citationKey : record.fields[row.id] ?? ""; state.editingField = row.id
    }
    private func commit() {
        guard var draft = state.snapshot, let field = state.editingField, !state.saving else { return }
        do {
            let value = state.draft.trimmingCharacters(in: .whitespacesAndNewlines)
            if field == "title", value.isEmpty { throw ReferenceFailure("Add a title before saving.") }
            if field == "key" {
                guard !value.isEmpty, ReferenceBibTeX.validToken(value) else { throw ReferenceFailure("Enter a valid citation key.") }
                draft.key = value
            } else { draft.fields[field] = value.isEmpty ? nil : value }
            _ = try ReferenceBibTeX.export([draft])
            if draft.fields == state.snapshot?.fields && draft.key == state.snapshot?.key { state.editingField = nil; state.snapshot = nil; return }
            state.saving = true
            model.save(draft, existing: true, selectAfterSave: false, renameKey: field == "key", onFailure: { state.saving = false }) {
                state.saving = false; state.editingField = nil; state.snapshot = nil
            }
        } catch { model.error = error.localizedDescription }
    }
    private func pageButton(_ offset: Int, index: Int, count: Int, attachment: UUID) -> some View {
        let next = index + offset
        let title = offset < 0 ? "Previous preview page" : "Next preview page"
        return Button {
            model.previewPages[attachment] = next
            state.requestedPage = next
        } label: {
            SymbolIcon(systemName: offset < 0 ? "chevron.left" : "chevron.right")
        }.buttonStyle(RemileToolStyle()).disabled(next < 0 || next >= count)
            .accessibilityLabel(title).remileHelp(title)
    }
    private func load(_ request: Request?, attachment: ReferenceAttachment?) async {
        guard !Task.isCancelled else { return }
        state.failedRequest = nil
        state.downloadRequest = nil
        guard let request, let attachment else {
            state.preview = nil
            await state.renderer.clear()
            return
        }
        if state.preview?.request.matches(request) == false { state.preview = nil }
        let url = model.repository.attachmentURL(attachment)
        do {
            let page = try await state.renderer.render(url: url, digest: request.digest, page: request.page)
            try Task.checkCancellation()
            state.preview = Preview(request: request, page: page)
        } catch is CancellationError { }
        catch ReferenceThumbnailRenderer.Placeholder.notDownloaded {
            guard !Task.isCancelled else { return }
            state.downloadRequest = request
        } catch {
            guard !Task.isCancelled else { return }
            state.preview = nil
            state.failedRequest = request
        }
    }
}

actor ReferenceThumbnailRenderer {
    enum Placeholder: Error { case notDownloaded }

    struct Page: Sendable {
        let image: CGImage
        let index: Int
        let count: Int
    }

    private var source: URL?
    private var digest: String?
    private var document: PDFDocument?

    func clear() {
        guard !Task.isCancelled else { return }
        document = nil
        source = nil
        digest = nil
    }

    func render(url: URL, digest: String, page: Int) throws -> Page {
        try Task.checkCancellation()
        if url != source || digest != self.digest || document == nil {
            clear()
            guard !StoragePaths.isPlaceholder(url) else { throw Placeholder.notDownloaded }
            let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard let bytes, bytes <= 200_000_000,
                  let pdf = PDFDocument(url: url), !pdf.isLocked, pdf.pageCount > 0 else {
                throw ReferenceFailure("This PDF is unavailable.")
            }
            try Task.checkCancellation()
            document = pdf
            source = url
            self.digest = digest
        }
        guard let document else { throw ReferenceFailure("This PDF is unavailable.") }
        let count = document.pageCount
        let index = min(max(0, page), count - 1)
        try Task.checkCancellation()
        let thumbnail = document.page(at: index)?.thumbnail(of: CGSize(width: 150, height: 160), for: .cropBox)
        guard let image = thumbnail?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw ReferenceFailure("This PDF page is unavailable.")
        }
        return Page(image: image, index: index, count: count)
    }
}
