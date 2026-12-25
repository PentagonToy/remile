import AppKit
import WebKit

/// One local MathML renderer per editor. Measure and render each distinct formula once for the current note.
@MainActor
final class ShelterMathImages: NSObject, WKNavigationDelegate {
    struct Style: Hashable {
        let size: CGFloat
        let dark: Bool
        var retro = false
    }

    struct Request: Hashable {
        let markup: String
        let style: Style
        var blockWidth: Int? = nil
        var inline = false
    }

    struct Formula {
        let image: NSImage
        let baseline: CGFloat?
    }

    private var web: WKWebView?
    private var window: NSWindow?
    private var active: [Request] = []
    private var waiting: [Request] = []
    private var images: [Request: Formula] = [:]
    private var unavailable = Set<Request>()
    private var workingSet = Set<Request>()
    private var announcedFirstBatch = false
    private var unpublishedImages = false
    private var onImages: (() -> Void)?

    func image(_ request: Request) -> Formula? { images[request] }

    func request(_ formulas: [Request], onImages: @escaping () -> Void) {
        let wanted = Set(formulas)
        if wanted != workingSet {
            // Keep rendered blocks for this note and let a brief caret reveal reuse its image.
            if images.count > 384 { images = images.filter { wanted.contains($0.key) } }
            unavailable.formIntersection(wanted)
            workingSet = wanted
        }
        if active.isEmpty && waiting.isEmpty { announcedFirstBatch = false }
        var seen = Set(active)
        waiting = formulas.filter { !unavailable.contains($0) && images[$0] == nil && seen.insert($0).inserted }
        self.onImages = onImages
        start()
    }

    private func start() {
        guard active.isEmpty, let first = waiting.first else { return }
        active = Array(waiting.lazy.filter { $0.style == first.style }.prefix(8))
        let batch = Set(active)
        waiting.removeAll { batch.contains($0) }
        let web = makeWebView()
        web.configuration.preferences.inactiveSchedulingPolicy = .none
        let style = first.style
        let ink = (style.retro ? RemilePalette.ink : RemilePalette.popInk).css(dark: style.dark)
        let rule = style.retro ? (style.dark ? "#465463" : "#ccc2b2") : RemilePalette.popEdge.css(dark: style.dark)
        let header = style.retro ? (style.dark ? "#253340" : "#ece4d6") : RemilePalette.popToolbar.css(dark: style.dark)
        let formulas = active.map { item in
            let width = item.blockWidth.map { " style=\"width:\($0)px\"" } ?? ""
            let layout = item.inline ? " inline" : ""
            let marker = item.inline ? "<span class=\"baseline\"></span>" : ""
            return "<div class=\"formula\(layout)\"\(width)>\(item.markup)\(marker)</div>"
        }.joined()
        web.loadHTMLString("""
            <!doctype html><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
            <style>
            html,body { margin: 0; background: transparent; color: \(ink); color-scheme: \(style.dark ? "dark" : "light") only; }
            .formula { display: block; box-sizing: border-box; width: max-content; padding: 5px 8px; margin-bottom: 4px; font-size: \(first.style.size)px; }
            .formula.inline { padding: 2px 3px; white-space: nowrap; }
            .baseline { display: inline-block; vertical-align: baseline; width: 0; height: 0; }
            table { border-collapse: collapse; width: 100%; table-layout: fixed; font: 0.85em \(first.style.retro ? "ui-monospace, monospace" : "-apple-system, sans-serif"); }
            th,td { border: 1px solid \(rule); padding: 5px 7px; overflow-wrap: anywhere; vertical-align: top; }
            th { background: \(header); }
            math { font-family: "STIX Two Math", "Times New Roman", serif; }
            math[display="block"] { display: inline math; math-style: normal; }
            \(MathMarkup.presentationStyle)
            \(MathMarkup.accentColorStyle(ink))
            </style>\(formulas)
            """, baseURL: nil)
    }

    private func makeWebView() -> WKWebView {
        if let web { return web }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let bounds = NSRect(x: 0, y: 0, width: 1_024, height: 768)
        let view = WKWebView(frame: bounds, configuration: configuration)
        view.navigationDelegate = self
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        self.window = window
        web = view
        return view
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let batch = active
        guard !batch.isEmpty else { return }
        Task { @MainActor in
            let boxes = try? await webView.callAsyncJavaScript("""
                return Array.from(document.querySelectorAll('.formula'), element => {
                    const r = element.getBoundingClientRect();
                    let left = r.left, top = r.top;
                    let right = Math.max(r.right, r.left + element.scrollWidth);
                    let bottom = Math.max(r.bottom, r.top + element.scrollHeight);
                    for (const child of element.querySelectorAll('math, math *')) {
                        const ink = child.getBoundingClientRect();
                        left = Math.min(left, ink.left - 2);
                        top = Math.min(top, ink.top - 2);
                        right = Math.max(right, ink.right + 4);
                        bottom = Math.max(bottom, ink.bottom + 3);
                    }
                    const marker = element.querySelector('.baseline');
                    const x = Math.floor(left), y = Math.floor(top);
                    return [x, y, Math.ceil(right) - x, Math.ceil(bottom) - y,
                            marker ? marker.getBoundingClientRect().top - y : -1];
                });
                """, arguments: [:], in: nil, contentWorld: .defaultClient) as? [[CGFloat]]
            if let boxes, boxes.count == batch.count {
                await capture(batch, boxes: boxes, in: webView)
            }
            finish(batch)
        }
    }

    private func capture(_ batch: [Request], boxes: [[CGFloat]], in webView: WKWebView) async {
        let regions = zip(batch, boxes).compactMap { request, box -> (Request, CGRect, CGFloat?)? in
            guard box.count == 5, box.allSatisfy(\.isFinite), box[2] > 0,
                  box[3] > 0, box[3] <= 4_096 else { return nil }
            let baseline = request.inline && (0...box[3]).contains(box[4]) ? box[4] : nil
            return (request, CGRect(x: box[0], y: box[1], width: box[2], height: box[3]), baseline)
        }
        let bounds = regions.reduce(CGRect.null) { $0.union($1.1) }
        guard !bounds.isNull, bounds.width <= 16_384, bounds.height <= 12_288 else { return }
        let options = WKPDFConfiguration()
        options.allowTransparentBackground = true
        options.rect = bounds
        guard let data = try? await webView.pdf(configuration: options),
              let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider), let page = document.page(at: 1) else { return }
        let height = page.getBoxRect(.mediaBox).height
        for (request, rect, baseline) in regions {
            let crop = CGRect(x: rect.minX - bounds.minX, y: height - (rect.maxY - bounds.minY),
                              width: rect.width, height: rect.height)
            let image = NSImage(size: crop.size, flipped: false) { drawing in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                context.saveGState()
                context.clip(to: drawing)
                context.translateBy(x: drawing.minX - crop.minX, y: drawing.minY - crop.minY)
                context.drawPDFPage(page)
                context.restoreGState()
                return true
            }
            image.cacheMode = .bySize
            if workingSet.contains(request) { images[request] = Formula(image: image, baseline: baseline) }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(active) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(active) }

    private func finish(_ batch: [Request]) {
        let failed = batch.filter { images[$0] == nil }
        unavailable.formUnion(failed.filter { workingSet.contains($0) })
        active = []
        web?.configuration.preferences.inactiveSchedulingPolicy = .suspend
        unpublishedImages = unpublishedImages || failed.count < batch.count
        if unpublishedImages && (!announcedFirstBatch || waiting.isEmpty) {
            unpublishedImages = false
            announcedFirstBatch = true
            onImages?()
        }
        start()
    }
}
