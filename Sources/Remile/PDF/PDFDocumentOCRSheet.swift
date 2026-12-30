import PDFKit
import SwiftUI

struct PDFDocumentOCRSheet: View {
    let session: PDFSession
    let document: PDFDocument
    let currentPage: Int
    @Environment(\.workspaceVisualTheme) private var theme
    @RemileDismiss private var dismiss
    @State private var work: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var scope = Scope.document
    @State private var completed = 0
    @State private var total = 0
    @State private var message: String?
    @State private var canRetry = false

    private enum Scope: String, CaseIterable {
        case document = "Entire Document"
        case page = "Current Page"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            RemileDialogTitle("Recognise PDF Text")
            RemileSegmentedControl(title: "Recognition scope", selection: Binding(get: { scope }, set: select),
                                   options: Scope.allCases, label: \.rawValue)
                .frame(maxWidth: 300)
            VStack(alignment: .leading, spacing: RemileControl.spacing) {
                Text(message ?? progressMessage).font(RemileType.callout)
                    .foregroundStyle(theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(work != nil ? .updatesFrequently : [])
                if work != nil {
                    RemileProgress(value: Double(completed), total: Double(max(1, total)))
                        .accessibilityLabel("Text recognition")
                }
            }
            HStack {
                Spacer()
                if work != nil {
                    Button("Stop", action: stop).keyboardShortcut(.cancelAction)
                } else {
                    if canRetry { Button("Try Again") { start(scope) } }
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(22)
        .remileDialogSize(.confirmation)
        .onAppear { start(scope) }
        .onDisappear { work?.cancel() }
    }

    private var progressMessage: String {
        if completed >= total { return "Adding searchable text…" }
        if scope == .page { return "Recognising page \(currentPage)…" }
        return "Recognising page \(completed + 1) of \(total)…"
    }

    private func select(_ next: Scope) {
        guard next != scope else { return }
        scope = next
        start(next)
    }

    private func start(_ scope: Scope) {
        work?.cancel()
        let attempt = UUID()
        generation = attempt
        message = nil
        canRetry = false
        completed = 0
        total = scope == .page ? 1 : document.pageCount
        work = Task {
            do {
                let output = try await session.recogniseText(in: document, page: scope == .page ? currentPage : nil) { value in
                    await updateProgress(value, attempt: attempt)
                }
                guard generation == attempt, !Task.isCancelled else { return }
                work = nil
                if output.pagesAdded > 0 { dismiss() }
                else { message = output.scannedPages > 0 ? "No readable text found." : "This text is already searchable." }
            } catch is CancellationError {
            } catch {
                guard generation == attempt, !Task.isCancelled else { return }
                work = nil
                message = error.localizedDescription
                canRetry = true
            }
        }
    }

    @MainActor private func updateProgress(_ value: PDFPageOCR.Progress, attempt: UUID) {
        guard generation == attempt else { return }
        completed = value.completed
        total = value.total
    }

    private func stop() {
        generation = UUID()
        work?.cancel()
        work = nil
        message = "Recognition stopped."
        canRetry = true
    }
}
