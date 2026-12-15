import AppKit
import PDFKit

/// Horizontal arrows turn pages. Vertical arrows remain native continuous scrolling.
@MainActor class PageNavigationPDFView: PDFView {
    private var pageKeys: Any?
    var receivesWindowPageKeys = false
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let pageKeys { NSEvent.removeMonitor(pageKeys); self.pageKeys = nil }
        guard window != nil else { return }
        pageKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                guard let self, event.window === self.window, self.acceptsPageKeys(from: self.window?.firstResponder) else { return false }
                return self.turnPage(with: event)
            }
            return handled ? nil : event
        }
    }
    func acceptsPageKeys(from responder: NSResponder?) -> Bool {
        if let focused = responder as? NSView {
            guard !(focused is NSControl), !((focused as? NSTextView)?.isEditable == true) else { return false }
            if focused === self || focused.isDescendant(of: self) { return true }
            return receivesWindowPageKeys && focused === window?.contentView
        }
        return receivesWindowPageKeys && responder === window
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }
    override func keyDown(with event: NSEvent) {
        if !turnPage(with: event) { super.keyDown(with: event) }
    }
    @discardableResult func turnPage(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              event.keyCode == 123 || event.keyCode == 124, document != nil else { return false }
        prepareForKeyboardPageChange()
        changePage(forward: event.keyCode == 124)
        return true
    }
    func changePage(forward: Bool) {
        if forward { goToNextPage(nil) } else { goToPreviousPage(nil) }
    }
    func prepareForKeyboardPageChange() {}
    deinit { if let pageKeys { NSEvent.removeMonitor(pageKeys) } }
}
