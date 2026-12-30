import SwiftUI
import PDFKit

/// Citation evidence leaves the manuscript, caret and scroll position in place.
struct ReferenceEvidenceView: View {
    let record: ReferenceRecord
    var format: ReferenceCitation.Format = .latex
    var embedded = false
    var insertCitation: (() throws -> Void)?
    @RemileDismiss private var dismiss
    @StateObject private var state = Presentation()
    @StateObject private var assistant = DocumentAssistant()
    @MainActor private final class Presentation: ObservableObject {
        @Published var attachment: UUID?
        @Published var data: Data?
        @Published var url: URL?
        @Published var error: String?
        @Published var loading = false
        @Published var ask = false
        @Published var showsSource = false
        @Published var passages: [ReferencePassage] = []
        @Published var saving = false
        @Published var message: String?
        var saveTask: Task<Void, Never>?
        let reader = ReferencePDFReader()
        let context = PDFAssistantContext()
    }
    @Environment(\.remileDialogViewport) private var dialogViewport
    private var dialogSize: RemileDialogSize { record.attachments.isEmpty ? .form : .workbench }
    private var compactReview: Bool {
        dialogViewport.map { dialogSize.width(in: $0.width) < RemileDialogSize.splitBrowser.rawValue } ?? false
    }

    var body: some View {
        let featured = embedded ? state.passages.first(where: { passage in record.attachments.contains(where: passage.matches) }) : nil
        let otherPassages = state.passages.filter { $0.id != featured?.id }
        let showsPDF = featured == nil || state.showsSource
        return VStack(alignment: .leading, spacing: 12) {
            if !embedded {
                HStack { Text("Reference").font(.title2.weight(.semibold)); Spacer(); Button("Done") { assistant.cancel(); dismiss() }.keyboardShortcut(.cancelAction) }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(record.displayTitle).font(embedded ? RemileType.heading : .headline).textSelection(.enabled)
                Text([record.displayContributors, record.year, record.availableCitationKey].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk).textSelection(.enabled)
            }
            if !showsPDF, !state.ask, let passage = featured {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Saved passage").font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk)
                        Spacer()
                        Text("Page \(passage.page)").font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk)
                    }
                    Text(passage.text)
                        .font(.system(size: 16, design: .serif))
                        .foregroundStyle(RemileStyle.ink)
                        .lineLimit(5)
                        .textSelection(.enabled)
                }
                .padding(12)
                .background(RemileStyle.surface, in: RoundedRectangle(cornerRadius: RemileRadius.control))
            }
            if record.attachments.isEmpty { Text("No verified PDF attached to this entry.").foregroundStyle(.secondary) }
            else if showsPDF, !embedded || record.attachments.count > 1 {
                ViewThatFits(in: .horizontal) {
                    HStack { attachmentPicker; askButton }
                    VStack(alignment: .leading, spacing: RemileControl.spacing) { attachmentPicker; askButton }
                }
            }
            if let error = state.error { Text(error).font(.callout).foregroundStyle(.secondary) }
            if state.loading { RemileProgress("Opening PDF…").controlSize(.small) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: RemileControl.spacing) { passageActions(showsPDF: showsPDF) }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: RemileControl.spacing) { passageActions(showsPDF: showsPDF) }
            }
            if featured != nil || insertCitation != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: RemileControl.spacing) { navigationActions(featured: featured, showsPDF: showsPDF) }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: RemileControl.spacing) { navigationActions(featured: featured, showsPDF: showsPDF) }
                }
            }
            if let message = state.message { Text(message).font(.caption).foregroundStyle(.secondary) }
            if !otherPassages.isEmpty {
                DisclosureGroup("Saved passages (\(otherPassages.count))") {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(otherPassages) { passage in
                                Button { reveal(passage) } label: {
                                    Text("PDF page \(passage.page) · " + passage.text).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                }.buttonStyle(.plain)
                            }
                        }.padding(.trailing, 18)
                    }.frame(maxHeight: 120)
                }
            }
            HStack(spacing: 0) {
                if !record.attachments.isEmpty, showsPDF, !state.ask || (!embedded && !compactReview) {
                    if let data = state.data {
                        ReferencePDFPreview(data: data, reader: state.reader, source: record.attachments.first(where: { $0.id == state.attachment }))
                            .id(state.attachment).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        RemileEmptyState("Source preview")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                if state.ask {
                    if !embedded, !compactReview { Divider() }
                    AssistantPanel(assistant: assistant, passages: [], topic: record.displayTitle, select: { state.reader.go($0.location.unit) }, close: { state.ask = false }, retrieve: { question in
                        guard let data = state.data, let url = state.url else {
                            return [AssistantPassage(location: .init(path: "reference:" + record.id.uuidString, unit: 0, label: "Bibliographic metadata only"), text: "Metadata only, not evidence of the paper's findings.\n" + (try ReferenceExport.bibtex([record])))]
                        }
                        let selected = (try? state.reader.selection()).flatMap { selection in state.reader.view?.currentSelection?.string.map { (page: selection.page, text: $0) } }
                        return try await state.context.passages(data: data, password: "", path: url.path, question: question, currentPage: state.reader.page, selection: selected, progress: { _ in })
                    }).frame(width: embedded || compactReview ? nil : 350)
                }
            }
            if !showsPDF, !state.ask { Spacer(minLength: 0) }
            if state.ask || !embedded {
                Text("Read-only source. Ask sends retrieved passages to the selected AI provider when you submit a question.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(embedded ? 14 : 20)
        .frame(width: embedded ? nil : dialogSize.width(in: dialogViewport?.width ?? .infinity),
               height: embedded || record.attachments.isEmpty ? nil : dialogSize.height(640, in: dialogViewport?.height ?? .infinity))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(embedded ? RemileStyle.sidebar : RemileStyle.background).tint(RemileStyle.accent)
            .task {
                do {
                    let id = record.id
                    let worker = Task.detached(priority: .userInitiated) { try ReferencePassages.list(recordID: id) }
                    let passages = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    if !Task.isCancelled { state.passages = passages }
                } catch { if !Task.isCancelled, !record.attachments.isEmpty { state.message = error.localizedDescription } }
            }
            .onAppear {
                if embedded, record.attachments.count == 1 { state.attachment = record.attachments.first?.id }
            }
            .task(id: state.attachment) {
                assistant.useHistory("reference:" + record.id.uuidString + ":" + (state.attachment?.uuidString ?? "metadata")); state.data = nil; state.url = nil; state.error = nil
                guard let id = state.attachment else { state.loading = false; return }
                state.loading = true
                do {
                    let recordID = record.id
                    let worker = Task.detached(priority: .userInitiated) { try ReferenceEvidence.attachment(recordID: recordID, attachmentID: id) }
                    let loaded = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    try Task.checkCancellation()
                    state.data = loaded.data; state.url = loaded.url
                } catch { if !Task.isCancelled { state.error = error.localizedDescription } }
                if !Task.isCancelled { state.loading = false }
            }.onDisappear {
                assistant.cancel()
                state.saveTask?.cancel()
                if let view = state.reader.view { ReferencePDFPreview.releaseDocument(from: view) }
                state.reader.pending = nil
                state.data = nil
                state.url = nil
            }
    }

    private var attachmentPicker: some View {
        let name = record.attachments.first { $0.id == state.attachment }?.name ?? "Choose an attachment"
        return RemileMenuPicker(title: "PDF", value: name, selection: $state.attachment,
                                options: [nil] + record.attachments.map { Optional($0.id) },
                                label: { id in record.attachments.first { $0.id == id }?.name ?? "Choose an attachment" })
            .layoutPriority(1)
    }

    private var askButton: some View {
        Button(state.ask ? "Close assistant" : "Ask about source") { state.ask.toggle() }
            .buttonStyle(RemileActionStyle(emphasis: .quiet))
    }

    @ViewBuilder private func passageActions(showsPDF: Bool) -> some View {
        if showsPDF {
            Button(embedded ? "Save passage" : "Save selected passage") { savePassage() }
                .buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(state.data == nil || state.saving)
        }
        if state.saving { RemileProgress().controlSize(.small).accessibilityLabel("Saving passage") }
        Button("Copy citation") {
            do {
                let citation = try ReferenceCitation.text(record, format: format)
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(citation, forType: .string)
                state.message = "Citation copied."
            } catch { state.message = error.localizedDescription }
        }.buttonStyle(RemileActionStyle(emphasis: .quiet))
        if embedded, !record.attachments.isEmpty, !showsPDF || record.attachments.count == 1 { askButton }
    }

    @ViewBuilder private func navigationActions(featured: ReferencePassage?, showsPDF: Bool) -> some View {
        if let featured {
            Button(showsPDF ? "Back to passage" : "Open source") {
                if showsPDF { state.showsSource = false }
                else { reveal(featured) }
            }.buttonStyle(RemileActionStyle(emphasis: .quiet))
        }
        if let insertCitation {
            Button("Insert citation") {
                do { try insertCitation() }
                catch { state.message = error.localizedDescription }
            }.buttonStyle(RemileActionStyle(emphasis: .primary))
        }
    }

    private func reveal(_ passage: ReferencePassage) {
        guard let attachment = record.attachments.first(where: passage.matches) else {
            state.message = "The saved PDF is no longer attached."
            return
        }
        state.showsSource = true
        state.reader.pending = passage
        if state.attachment == attachment.id { state.reader.reveal(passage) }
        else { state.attachment = attachment.id }
    }

    private func savePassage() {
        do {
            let selected = try state.reader.selection()
            guard let id = state.attachment, let attachment = record.attachments.first(where: { $0.id == id }) else { return }
            state.saving = true; state.message = nil
            state.saveTask = Task { @MainActor in
                do {
                    let recordID = record.id
                    let worker = Task.detached(priority: .userInitiated) { try ReferencePassages.save(recordID: recordID, attachmentID: id, expectedSHA256: attachment.sha256, page: selected.page, range: selected.range) }
                    let passage = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    if !Task.isCancelled {
                        if !state.passages.contains(where: { $0.id == passage.id }) { state.passages.append(passage) }
                        state.message = "Passage saved."
                    }
                } catch { if !Task.isCancelled { state.message = error.localizedDescription } }
                state.saving = false; state.saveTask = nil
            }
        } catch { state.message = error.localizedDescription }
    }
}
@MainActor final class ReferencePDFReader {
    weak var view: PDFView?
    var pending: ReferencePassage?
    var source: ReferenceAttachment?
    var positionID: UUID?
    var savedPage = 1
    var page: Int { guard let view, let current = view.currentPage, let document = view.document else { return 1 }; return document.index(for: current) + 1 }
    func go(_ page: Int) { if let document = view?.document, let target = document.page(at: max(0, page - 1)) { view?.go(to: target) } }
    func selection() throws -> (page: Int, range: NSRange) {
        guard let document = view?.document, document.allowsCopying, let selected = view?.currentSelection, selected.pages.count == 1, let page = selected.pages.first, selected.numberOfTextRanges(on: page) == 1 else { throw ReferenceFailure("Select a passage on one PDF page.") }
        return (document.index(for: page) + 1, selected.range(at: 0, on: page))
    }
    func reveal(_ passage: ReferencePassage) {
        guard let source, passage.matches(source), let document = view?.document, passage.page > 0, passage.page <= document.pageCount, let page = document.page(at: passage.page - 1), let raw = page.string as NSString?, passage.start >= 0, passage.length > 0, passage.start <= raw.length, passage.length <= raw.length - passage.start,
              raw.substring(with: NSRange(location: passage.start, length: passage.length)) == passage.text else { return }
        go(passage.page)
        view?.setCurrentSelection(page.selection(for: NSRange(location: passage.start, length: passage.length)), animate: false)
        view?.scrollSelectionToVisible(nil); pending = nil
    }
}
struct ReferencePDFPreview: NSViewRepresentable {
    let data: Data
    let reader: ReferencePDFReader
    var source: ReferenceAttachment? = nil
    var positionID: UUID? = nil

    final class Coordinator {
        var reader: ReferencePDFReader
        var positionID: UUID?
        init(reader: ReferencePDFReader, positionID: UUID?) { self.reader = reader; self.positionID = positionID }
    }

    func makeCoordinator() -> Coordinator { Coordinator(reader: reader, positionID: positionID) }

    func makeNSView(context: Context) -> PDFView {
        let previousPage = positionID != nil && reader.positionID == positionID
            ? (reader.view?.document == nil ? reader.savedPage : reader.page) : 1
        let view = PDFView(); view.autoScales = true; view.displayMode = .singlePageContinuous
        view.document = PDFDocument(data: data); reader.view = view; reader.source = source
        reader.positionID = positionID; reader.savedPage = previousPage
        if positionID != nil, let target = view.document?.page(at: max(0, previousPage - 1)) { view.go(to: target) }
        if let pending = reader.pending { reader.reveal(pending) }
        return view
    }
    // Attachment changes remove and recreate this view. Streaming Ask updates must not compare PDF bytes.
    func updateNSView(_ view: PDFView, context: Context) {
        context.coordinator.reader = reader; context.coordinator.positionID = positionID
    }
    static func dismantleNSView(_ view: PDFView, coordinator: Coordinator) {
        let reader = coordinator.reader
        if coordinator.positionID != nil, reader.positionID == coordinator.positionID, reader.view === view,
           let document = view.document, let page = view.currentPage {
            reader.savedPage = document.index(for: page) + 1
        }
        releaseDocument(from: view)
    }

    static func releaseDocument(from view: PDFView) {
        guard view.document != nil else { return }
        view.clearSelection()
        view.highlightedSelections = []
        view.document = nil
    }
}
