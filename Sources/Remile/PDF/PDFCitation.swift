import PDFKit

/// Citation marks are view state, never annotations written into the source PDF.
enum PDFCitation {
    static func selections(on page: PDFPage, excerpt: String) -> [PDFSelection] {
        guard let text = page.string else { return [] }
        let citation = AssistantCitation(location: AssistantLocation(path: "", unit: 0, label: ""), text: excerpt)
        return citation.ranges(in: text).compactMap { range in
            guard let selection = page.selection(for: range) else { return nil }
            selection.color = HighlightColor.yellow.color.withAlphaComponent(0.4)
            return selection
        }
    }
}

@MainActor
final class PDFCitationHighlights: NSObject, @preconcurrency PDFPageOverlayViewProvider {
    private var citation: AssistantCitation?
    private struct WeakOverlay { weak var view: HighlightOverlay? }
    private var overlays: [ObjectIdentifier: WeakOverlay] = [:]
    func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> NSView? {
        let overlay = HighlightOverlay(pdfView: view, page: page)
        update(overlay); overlays[ObjectIdentifier(page)] = WeakOverlay(view: overlay)
        return overlay
    }
    func update(_ citation: AssistantCitation?) {
        guard self.citation?.id != citation?.id else { return }
        self.citation = citation; overlays = overlays.filter { $0.value.view != nil }
        for item in overlays.values {
            if let overlay = item.view { update(overlay) }
        }
    }

    private func update(_ overlay: HighlightOverlay) {
        guard let citation, let page = overlay.page, let document = page.document, citation.location.unit > 0,
              document.index(for: page) == citation.location.unit - 1 else { overlay.update([]); return }
        overlay.update(PDFCitation.selections(on: page, excerpt: citation.text))
    }
}
