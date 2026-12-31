import SwiftUI
import PDFKit

@MainActor final class TeXPDFController: NSObject, ObservableObject {
    weak var view: PDFView?
    let canvas: PDFCanvasReuse<TeXPreviewPDFView>
    init(canvas: PDFCanvasReuse<TeXPreviewPDFView>? = nil) {
        self.canvas = canvas ?? PDFCanvasReuse()
        super.init()
    }
    weak var zoom: ReaderZoom?
    var elasticScrolling: Bool?
    @Published private(set) var page = 0
    @Published private(set) var pages = 0
    private var pageObserver: NSObjectProtocol?
    private var scrollObserver: NSObjectProtocol?
    private var pageUpdate: Task<Void, Never>?
    private weak var observedClip: NSClipView?
    private var clickMonitor: Any?
    private var pendingClick: NSEvent?
    private var pendingJump: TeXProject.PDFJump?
    private var readingPosition: TeXSync.PDFLocation?
    var reverse: (TeXSync.PDFLocation) -> Void = { _ in }
    private var lastJump: UUID?
    private var highlight: Task<Void, Never>?
    func attach(_ view: PDFView) {
        if let pageObserver { NotificationCenter.default.removeObserver(pageObserver) }
        observeViewport(nil)
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        highlight?.cancel()
        self.view = view
        pageObserver = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedulePageUpdate() }
        }
        updatePage()
        // PDFKit's internal text view owns selection gestures. Observe its event
        // without competing with or consuming the native word-selection gesture.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated { self?.observeSelectionGesture(event) }
            return event
        }
    }
    func detach() {
        pageUpdate?.cancel()
        pageUpdate = nil
        if let view { readingPosition = location(at: viewportCenter(in: view)) }
        if let pageObserver { NotificationCenter.default.removeObserver(pageObserver); self.pageObserver = nil }
        observeViewport(nil)
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor); self.clickMonitor = nil }
        highlight?.cancel(); pendingJump = nil; pendingClick = nil; view = nil
    }
    deinit {
        if let pageObserver { NotificationCenter.default.removeObserver(pageObserver) }
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        highlight?.cancel()
    }
    // PDFKit can post both page and scroll notifications for the same frame.
    func schedulePageUpdate() {
        guard pageUpdate == nil else { return }
        pageUpdate = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self else { return }
            self.pageUpdate = nil
            self.updatePage()
        }
    }
    func updatePage() {
        observeViewport(view?.documentView?.enclosingScrollView?.contentView)
        let count = view?.document?.pageCount ?? 0
        let visiblePage = view.flatMap { $0.page(for: viewportCenter(in: $0), nearest: true) ?? $0.currentPage }
        let index = visiblePage.flatMap { view?.document?.index(for: $0) }
        let number = index.map { $0 < count ? $0 + 1 : 1 } ?? (count > 0 ? 1 : 0)
        if pages != count { pages = count }
        if page != number { page = number }
    }
    private func observeViewport(_ clip: NSClipView?) {
        guard clip !== observedClip || (clip == nil && scrollObserver != nil) else { return }
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        scrollObserver = nil
        observedClip = clip
        guard let clip else { return }
        clip.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedulePageUpdate() }
        }
    }
    func go(_ number: Int) {
        guard number > 0, let view, let target = view.document?.page(at: number - 1) else { return }
        if !scroll(to: target.bounds(for: view.displayBox), on: target, in: view, centered: false) {
            view.go(to: target)
        }
        updatePage()
    }
    func observeSelectionGesture(_ event: NSEvent) {
        if event.type == .leftMouseDragged {
            if let down = pendingClick, hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y) > 5 { pendingClick = nil }
            return
        }
        guard event.window === view?.window else { return }
        if event.type == .leftMouseDown { pendingClick = event.clickCount == 2 ? event : nil }
        else if event.type == .leftMouseUp {
            defer { pendingClick = nil }
            if let pendingClick { _ = handleDoubleClick(pendingClick) }
        }
    }
    @discardableResult func handleDoubleClick(_ event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown, event.clickCount == 2, let view,
              let window = view.window, event.window === window else { return false }
        let point = view.convert(event.locationInWindow, from: nil)
        guard view.visibleRect.contains(point), let hit = view.hitTest(view.convert(point, to: view.superview)), !(hit is NSScroller),
              let page = view.page(for: point, nearest: false), let document = view.document, page.document === document,
              let location = location(at: point) else { return false }
        guard let root = window.contentView,
              let top = root.hitTest(root.convert(event.locationInWindow, from: nil)), top === view || top.isDescendant(of: view) else { return false }
        reverse(location)
        return true
    }
    private func location(at point: NSPoint) -> TeXSync.PDFLocation? {
        guard let view, let page = view.page(for: point, nearest: true), let document = view.document else { return nil }
        let local = view.convert(point, to: page), box = page.bounds(for: .mediaBox)
        var result = TeXSync.PDFLocation(page: document.index(for: page) + 1, x: max(0, local.x - box.minX), y: max(0, box.maxY - local.y))
        var offset = page.characterIndex(at: local)
        // PDF text-stream order can disagree with the glyph under the pointer.
        // Use PDFKit's selected word and its page bounds before refining a source token.
        if let word = page.selectionForWord(at: local)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !word.isEmpty,
           let text = page.string as NSString?, text.length <= 100_000 {
            var range = NSRange(location: 0, length: text.length), matched: Int?
            while range.length > 0 {
                let found = text.range(of: word, options: [], range: range)
                guard found.location != NSNotFound else { break }
                if page.selection(for: found)?.bounds(for: page).insetBy(dx: -2, dy: -2).contains(local) == true { matched = found.location; break }
                range = NSRange(location: NSMaxRange(found), length: text.length - NSMaxRange(found))
            }
            guard let matched else { return result }
            offset = matched
        } else { return result }
        if offset >= 0, let text = page.string as NSString?, text.length <= 100_000, offset < text.length {
            let start = max(0, offset - 180), count = min(360, text.length - start)
            result.hint = .init(text: text.substring(with: NSRange(location: start, length: count)), offset: offset - start)
        }
        return result
    }
    func currentLocation() -> TeXSync.PDFLocation? {
        guard let view else { return nil }
        if let selection = view.currentSelection, let page = selection.pages.first, page.document === view.document {
            let bounds = selection.bounds(for: page)
            return location(at: view.convert(NSPoint(x: bounds.midX, y: bounds.midY), from: page))
        }
        return location(at: viewportCenter(in: view))
    }

    private func viewportCenter(in view: PDFView) -> NSPoint {
        guard let clip = view.documentView?.enclosingScrollView?.contentView else {
            return NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        }
        return view.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.midY), from: clip)
    }
    func show(_ jump: TeXProject.PDFJump?) {
        if let jump, jump.id != lastJump { pendingJump = jump }
        showPendingJump()
    }
    func showPendingJump() {
        observeViewport(view?.documentView?.enclosingScrollView?.contentView)
        guard let view, view.window != nil, view.bounds.width > 0, view.bounds.height > 0,
              view.documentView?.bounds.isEmpty == false, let document = view.document else { return }
        if pendingJump == nil, let position = readingPosition, document.pageCount > 0 {
            let location = TeXSync.PDFLocation(page: min(position.page, document.pageCount), x: position.x, y: position.y)
            pendingJump = .init(location: location, restoring: true)
        }
        readingPosition = nil
        guard let jump = pendingJump, jump.id != lastJump, jump.location.page > 0 else { return }
        let number = jump.restoring ? min(jump.location.page, document.pageCount) : jump.location.page
        guard number > 0, let page = document.page(at: number - 1) else { return }
        pendingJump = nil
        lastJump = jump.id
        highlight?.cancel(); highlight = nil
        view.clearSelection(); view.highlightedSelections = nil
        let box = page.bounds(for: .mediaBox)
        guard PDFContentRegions.valid(box), jump.location.x.isFinite, jump.location.y.isFinite else { return }
        let point = NSPoint(x: min(box.maxX, max(box.minX, box.minX + jump.location.x)),
                            y: min(box.maxY, max(box.minY, box.maxY - jump.location.y)))
        let anchor = NSRect(x: point.x - 0.5, y: point.y - 0.5, width: 1, height: 1)
        if jump.restoring {
            if !scroll(to: anchor, on: page, in: view, centered: true, animated: false) {
                view.go(to: anchor, on: page)
            }
            return
        }
        let selection = syncSelection(on: page, near: point, hint: jump.location.hint)
        let target = selection?.bounds(for: page) ?? anchor
        if !scroll(to: target, on: page, in: view, centered: true) { view.go(to: target, on: page) }
        guard let selection else { return }
        let color = NSColor(RemileStyle.accent), opacity = 0.43
        selection.color = color.withAlphaComponent(opacity)
        view.highlightedSelections = [selection]
        highlight = Task { @MainActor [weak view] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let view, let document = view.document, page.document === document else { return }
            if AnimationPolicy.enabled() {
                for step in 1...18 {
                    guard view.document === document else { return }
                    selection.color = color.withAlphaComponent(opacity * (1 - Double(step) / 18))
                    view.highlightedSelections = [selection]
                    do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                }
            }
            if view.document === document { view.highlightedSelections = nil }
        }
    }

    private func syncSelection(on page: PDFPage, near point: NSPoint, hint: TeXSync.TextHint?) -> PDFSelection? {
        if let hint, let text = page.string, text.utf16.count <= 16_000,
           let range = TeXSync.refine(.init(file: "", line: 0), source: text, hint: hint).range,
           let selection = page.selection(for: range) {
            let bounds = selection.bounds(for: page)
            if PDFContentRegions.valid(bounds), abs(bounds.midY - point.y) < 140, abs(bounds.midX - point.x) < 300 {
                return selection
            }
        }
        if let line = page.selectionForLine(at: point), PDFContentRegions.valid(line.bounds(for: page)) { return line }
        let box = page.bounds(for: .mediaBox)
        let band = NSRect(x: box.minX, y: point.y - 7, width: box.width, height: 14).intersection(box)
        guard let nearby = page.selection(for: band), PDFContentRegions.valid(nearby.bounds(for: page)) else { return nil }
        return nearby
    }

    private func scroll(to target: CGRect, on page: PDFPage, in view: PDFView, centered: Bool, animated: Bool = true) -> Bool {
        guard let scroll = view.documentView?.enclosingScrollView, scroll.window != nil else { return false }
        let clip = scroll.contentView
        let rect = clip.convert(view.convert(target, from: page), from: view)
        guard PDFContentRegions.valid(rect), clip.bounds.height > 0 else { return false }
        let y = centered ? rect.midY - clip.bounds.height / 2
            : (clip.isFlipped ? rect.minY : rect.maxY - clip.bounds.height)
        let x = centered ? rect.midX - clip.bounds.width / 2 : nil
        NativeScrollMotion.attach(scroll).scroll(to: y, x: x, animated: animated)
        return true
    }
}

@MainActor final class TeXPreviewPDFView: PageNavigationPDFView {
    weak var navigation: TeXPDFController?
    override func layout() { super.layout(); navigation?.showPendingJump() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); navigation?.showPendingJump() }
    override func changePage(forward: Bool) {
        guard let navigation, navigation.page > 0 else { super.changePage(forward: forward); return }
        navigation.go(navigation.page + (forward ? 1 : -1))
    }
}

struct TeXPDFPreview: NSViewRepresentable {
    static let canvas = Color(nsColor: .windowBackgroundColor)
    let document: PDFDocument
    let zoom: ReaderZoom
    let controller: TeXPDFController
    let jump: TeXProject.PDFJump?
    @AppStorage(ReaderScrolling.preference) private var elasticScrolling = true
    func makeCoordinator() -> TeXPDFController { controller }
    func makeNSView(context: Context) -> PDFView {
        let view = controller.canvas.take { TeXPreviewPDFView() }
        view.navigation = controller; view.autoScales = true; view.displayMode = .singlePageContinuous; view.document = document
        view.backgroundColor = .windowBackgroundColor
        ReaderScrolling.configure(view)
        zoom.attach(view); controller.zoom = zoom; controller.attach(view)
        controller.elasticScrolling = elasticScrolling
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        updateDocument(in: view)
        if controller.elasticScrolling != elasticScrolling {
            ReaderScrolling.configure(view)
            controller.elasticScrolling = elasticScrolling
        }
        controller.show(jump)
    }
    func updateDocument(in view: PDFView) {
        guard view.document !== document else { return }
        let destination = view.currentDestination
        let page = destination?.page ?? view.currentPage
        let previousIndex = page.flatMap { view.document?.index(for: $0) } ?? 0
        let index = previousIndex == NSNotFound ? 0 : previousIndex
        view.document = document
        ReaderScrolling.configure(view)
        zoom.completePendingFit(in: view)
        if let target = document.page(at: min(index, max(0, document.pageCount - 1))) {
            if let destination, index < document.pageCount {
                let bounds = target.bounds(for: view.displayBox)
                let point = CGPoint(x: min(max(destination.point.x, bounds.minX), bounds.maxX),
                                    y: min(max(destination.point.y, bounds.minY), bounds.maxY))
                view.go(to: PDFDestination(page: target, at: point))
            } else { view.go(to: target) }
        }
        controller.schedulePageUpdate()
    }
    static func dismantleNSView(_ view: PDFView, coordinator: TeXPDFController) {
        coordinator.zoom?.detach(view)
        if coordinator.view === view { coordinator.detach() }
        ReaderScrolling.detach(view)
        view.clearSelection()
        view.highlightedSelections = []
        view.document = nil
        (view as? TeXPreviewPDFView)?.navigation = nil
        coordinator.canvas.store(view)
    }
}
