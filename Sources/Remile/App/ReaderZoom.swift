import SwiftUI
import PDFKit
import WebKit

@MainActor
final class ReaderZoom: ObservableObject {
    static let preference = "reader.markdownZoom"
    @Published private(set) var scale: CGFloat
    @Published private(set) var wide = false
    private weak var pdf: PDFView?
    private weak var web: WKWebView?
    private var observers: [NSObjectProtocol] = []
    private var fitting: (mode: PageFit, centre: Bool, page: PDFPage?)?
    private var appliedFit: (mode: PageFit, scale: CGFloat)?
    private weak var insetScroll: NSScrollView?
    private var originalInsets: (value: NSEdgeInsets, automatic: Bool)?
    private var layoutObserver: NSObjectProtocol?
    private var lastPDFScale: CGFloat?
    init(text: Bool = false) {
        let saved = UserDefaults.standard.double(forKey: Self.preference)
        scale = text && saved > 0 ? min(3, max(0.5, saved / 100)) : 1
    }
    var label: String { "\(Int((scale * 100).rounded()))%" }
    func attach(_ view: PDFView) {
        guard pdf !== view else { return }
        restoreScrollInsets()
        observers.forEach(NotificationCenter.default.removeObserver); observers = []
        if let layoutObserver { NotificationCenter.default.removeObserver(layoutObserver); self.layoutObserver = nil }
        let retainedScale = pdf?.scaleFactor ?? lastPDFScale
        pdf = view
        if let retainedScale, fitting == nil {
            view.autoScales = false
            view.scaleFactor = retainedScale
            publishPDFScaleAfterLayout(in: view)
        } else { fitting = fitting ?? (.page, false, nil) }
        view.postsFrameChangedNotifications = true
        observers.append(NotificationCenter.default.addObserver(forName: .PDFViewScaleChanged, object: view, queue: .main) { [weak self, weak view] _ in
            Task { @MainActor [weak self, weak view] in
                guard let self, let view, self.pdf === view else { return }
                self.publishPDFScale(view.scaleFactor)
            }
        })
        completePendingFit(in: view)
        if fitting != nil {
            observeLayout(of: view)
            Task { @MainActor [weak self, weak view] in
                if let view { self?.completePendingFit(in: view) }
            }
        }
    }

    func detach(_ view: PDFView) {
        guard pdf === view else { return }
        restoreScrollInsets()
        lastPDFScale = view.scaleFactor
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if let layoutObserver { NotificationCenter.default.removeObserver(layoutObserver); self.layoutObserver = nil }
        pdf = nil
    }

    func attach(_ view: WKWebView) {
        web = view
        if view.pageZoom != scale { view.pageZoom = scale }
    }
    func step(_ direction: CGFloat, fine: Bool = false) { change(scale + direction * (fine ? 0.02 : 0.1)) }
    func change(_ value: CGFloat) {
        fitting = nil; appliedFit = nil; scale = min(5, max(0.25, value))
        restoreScrollInsets()
        if let layoutObserver { NotificationCenter.default.removeObserver(layoutObserver); self.layoutObserver = nil }
        if let pdf { pdf.autoScales = false; pdf.scaleFactor = scale; lastPDFScale = pdf.scaleFactor }
        web?.pageZoom = scale
    }
    private func observeLayout(of view: PDFView) {
        guard layoutObserver == nil else { return }
        layoutObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main) { [weak self, weak view] _ in
            Task { @MainActor [weak self, weak view] in
                if let view { self?.completePendingFit(in: view) }
            }
        }
    }
    func fitReadingWidth(wide width: Bool) {
        wide = width
        change(1)
    }
    func fit(_ mode: PageFit = .page) {
        fitting = (mode, true, nil)
        guard let pdf else { return }
        completePendingFit(in: pdf)
        if fitting != nil { observeLayout(of: pdf) }
    }
    func setPageLayout(_ mode: PDFDisplayMode, in view: PDFView, page: PDFPage?) {
        let anchor = page ?? view.currentPage
        let previousFit = appliedFit.flatMap { abs($0.scale - view.scaleFactor) < 0.001 ? $0.mode : nil }
        let fitMode = fitting?.mode ?? previousFit
        restoreScrollInsets()
        view.displaysAsBook = false
        view.displayMode = mode
        guard let fitMode else { appliedFit = nil; return }
        fitting = (fitMode, true, anchor)
        completePendingFit(in: view)
        if fitting != nil { observeLayout(of: view) }
    }

    /// Complete a pending fit once the document and its viewport are ready.
    func completePendingFit(in pdf: PDFView) {
        completePendingFit(in: pdf, correctingViewport: false)
    }

    private func completePendingFit(in pdf: PDFView, correctingViewport: Bool) {
        guard self.pdf === pdf, let (mode, shouldCentre, anchor) = fitting,
              let document = pdf.document, document.pageCount > 0, !document.isLocked else { return }
        if !correctingViewport { restoreScrollInsets() }
        pdf.layoutDocumentView()
        let clip = pdf.documentView?.enclosingScrollView?.contentView
        let visible = clip.map { pdf.convert($0.bounds, from: $0) } ?? pdf.bounds
        let viewport = visible.size
        let nearest = pdf.page(for: NSPoint(x: visible.midX, y: visible.midY), nearest: true)
        guard viewport.width > 1, viewport.height > 1,
              let page = anchor.flatMap({ $0.document === document ? $0 : nil })
                ?? (shouldCentre ? nearest ?? pdf.currentPage : pdf.currentPage ?? nearest)
                ?? document.page(at: 0) else { return }
        var pages = [page]
        if pdf.displayMode == .twoUp || pdf.displayMode == .twoUpContinuous {
            let index = document.index(for: page)
            if index != NSNotFound {
                let start = pdf.displaysAsBook ? (index == 0 ? -1 : 1 + ((index - 1) / 2) * 2) : (index / 2) * 2
                pages = [start, start + 1].filter { $0 >= 0 && $0 < document.pageCount }.compactMap { document.page(at: $0) }
            }
        }
        let rectangles = pages.map { pdf.convert($0.bounds(for: pdf.displayBox), from: $0) }
        let spread = rectangles.dropFirst().reduce(rectangles.first ?? .zero) { $0.union($1) }
        guard pdf.scaleFactor > 0 else { return }
        let paper = CGSize(width: spread.width / pdf.scaleFactor, height: spread.height / pdf.scaleFactor)
        guard paper.width > 0, paper.height > 0 else { return }
        let x = viewport.width / paper.width
        let y = viewport.height / paper.height
        let target = min(5, max(0.1, mode.scale(width: x, height: y)))
        fitting = nil
        if let layoutObserver { NotificationCenter.default.removeObserver(layoutObserver); self.layoutObserver = nil }
        pdf.autoScales = false
        if abs(pdf.scaleFactor - target) > 0.001 { pdf.scaleFactor = target }
        pdf.layoutDocumentView()
        appliedFit = (mode, pdf.scaleFactor)
        if shouldCentre {
            pdf.go(to: page)
            centre(pages, in: pdf, vertically: mode != .width)
            // Legacy scrollers can change the viewport when the centring insets take effect.
            if !correctingViewport, let clip = pdf.documentView?.enclosingScrollView?.contentView {
                let updated = pdf.convert(clip.bounds, from: clip).size
                if abs(updated.width - viewport.width) > 0.5 || abs(updated.height - viewport.height) > 0.5 {
                    fitting = (mode, true, page)
                    completePendingFit(in: pdf, correctingViewport: true)
                    return
                }
            }
            publishPDFScale(pdf.scaleFactor)
        } else {
            publishPDFScaleAfterLayout(in: pdf)
        }
    }
    private func publishPDFScale(_ value: CGFloat) {
        lastPDFScale = value
        if scale != value { scale = value }
    }
    private func publishPDFScaleAfterLayout(in pdf: PDFView) {
        lastPDFScale = pdf.scaleFactor
        Task { @MainActor [weak self, weak pdf] in
            guard let self, let pdf, self.pdf === pdf else { return }
            self.publishPDFScale(pdf.scaleFactor)
        }
    }
    private func centre(_ pages: [PDFPage], in pdf: PDFView, vertically: Bool) {
        guard let scroll = pdf.documentView?.enclosingScrollView, let first = pages.first else { return }
        let clip = scroll.contentView
        let spread = pages.dropFirst().reduce(pdf.convert(first.bounds(for: pdf.displayBox), from: first)) {
            $0.union(pdf.convert($1.bounds(for: pdf.displayBox), from: $1))
        }
        let page = clip.convert(spread, from: pdf)
        var bounds = clip.bounds
        bounds.origin.x = page.midX - bounds.width / 2
        if vertically, page.height <= bounds.height + 0.5 { bounds.origin.y = page.midY - bounds.height / 2 }
        // A spread can sit off centre within a larger document or against a document edge.
        let constrained = clip.constrainBoundsRect(bounds)
        let dx = (constrained.minX - bounds.minX) * pdf.scaleFactor
        let dy = vertically ? (constrained.minY - bounds.minY) * pdf.scaleFactor : 0
        if abs(dx) > 0.5 || abs(dy) > 0.5 {
            let insets = scroll.contentInsets
            if insetScroll !== scroll {
                restoreScrollInsets()
                insetScroll = scroll
                originalInsets = (insets, scroll.automaticallyAdjustsContentInsets)
            }
            scroll.automaticallyAdjustsContentInsets = false
            // A centred clip moves by half the difference between opposing insets.
            scroll.contentInsets = NSEdgeInsets(top: insets.top + max(0, dy), left: insets.left + max(0, 2 * dx),
                                               bottom: insets.bottom + max(0, -dy), right: insets.right + max(0, -2 * dx))
        }
        clip.scroll(to: bounds.origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func restoreScrollInsets() {
        if let scroll = insetScroll, let originalInsets {
            scroll.contentInsets = originalInsets.value
            scroll.automaticallyAdjustsContentInsets = originalInsets.automatic
        }
        insetScroll = nil
        originalInsets = nil
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver); if let layoutObserver { NotificationCenter.default.removeObserver(layoutObserver) } }
}

struct ReaderZoomControls: View {
    @ObservedObject var zoom: ReaderZoom
    var text = false
    var zoomCommandsInMenu = false
    var compact = false
    var body: some View {
        HStack(spacing: 0) {
            if !compact {
                Button { zoom.step(-1) } label: { SymbolIcon(systemName: "minus").frame(width: RemileControl.toolHit, height: RemileControl.toolHit).contentShape(Rectangle()) }
                    .remileHelp("Zoom out 10 percentage points (⌘−: fine)").accessibilityLabel("Zoom out")
            }
            RemileCommandMenu(title: "Zoom", commands: zoom.menuCommands(text: text)) {
                Text(zoom.label).monospacedDigit()
            }
                .fixedSize().frame(minWidth: 70, minHeight: RemileControl.toolHit)
                .accessibilityLabel("Zoom").accessibilityValue(zoom.label)
                .remileHelp("Zoom percentage and fit options")
            if !compact {
                Button { zoom.step(1) } label: { SymbolIcon(systemName: "plus").frame(width: RemileControl.toolHit, height: RemileControl.toolHit).contentShape(Rectangle()) }
                    .remileHelp("Zoom in 10 percentage points (⌘+: fine)").accessibilityLabel("Zoom in")
                Button(action: fit) {
                    Text("Fit").frame(width: 42, height: RemileControl.toolHit).contentShape(Rectangle())
                }.remileHelp(text ? "Fit width (⌘0)" : "Fit page to available space (⌘0)").keyboardShortcut("0")
            }
        }.buttonStyle(RemileToolStyle()).font(RemileType.control).tint(.primary).fixedSize()
            .accessibilityElement(children: .contain)
            .background {
                if compact {
                    Button("", action: fit).keyboardShortcut("0").hidden().allowsHitTesting(false).accessibilityHidden(true)
                }
                if !zoomCommandsInMenu {
                    Group {
                        Button("") { zoom.step(-1, fine: true) }.keyboardShortcut("-")
                        Button("") { zoom.step(1, fine: true) }.keyboardShortcut("+")
                        Button("") { zoom.step(1, fine: true) }.keyboardShortcut("=")
                    }.hidden().allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 2)
            .foregroundStyle(.primary)

    }

    private func fit() {
        if text { zoom.fitReadingWidth(wide: true) } else { zoom.fit() }
    }
}

extension ReaderZoom {
    func menuCommands(text: Bool = false, enabled: Bool = true) -> [RemileMenuCommand] {
        let fitChoices: [RemileMenuCommand] = text ? [
            .init(title: "Reading width", enabled: enabled) { self.fitReadingWidth(wide: false) },
            .init(title: "Fit width", enabled: enabled) { self.fitReadingWidth(wide: true) }
        ] : [
            .init(title: "Fit", enabled: enabled) { self.fit() },
            .init(title: "Fit height", enabled: enabled) { self.fit(.height) },
            .init(title: "Fit width", enabled: enabled) { self.fit(.width) }
        ]
        let leading: [RemileMenuCommand] = [
            .init(title: "Zoom in", enabled: enabled) { self.step(1) },
            .init(title: "Zoom out", enabled: enabled) { self.step(-1) },
            .init(title: "Actual size · 100%", enabled: enabled, startsGroup: true) { self.change(1) }
        ]
        return leading + fitChoices + [50, 75, 125, 150, 200].map { percent in
            .init(title: "\(percent)%", enabled: enabled, startsGroup: percent == 50) { self.change(CGFloat(percent) / 100) }
        }
    }
}
