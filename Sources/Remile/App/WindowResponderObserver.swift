import SwiftUI
import AppKit

/// Report the native keyboard responder for this window, including changes made by commands.
struct WindowResponderObserver: NSViewRepresentable {
    let changed: (NSView?) -> Void

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        view.changed = changed
        view.refresh()
    }

    final class Marker: NSView {
        var changed: (NSView?) -> Void = { _ in }
        private var responderObservation: NSKeyValueObservation?
        private var refreshPending = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            responderObservation = nil
            let center = NotificationCenter.default
            center.removeObserver(self)
            if let window {
                responderObservation = window.observe(\.firstResponder) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
                center.addObserver(self, selector: #selector(keyStateChanged), name: NSWindow.didBecomeKeyNotification, object: window)
                center.addObserver(self, selector: #selector(keyStateChanged), name: NSWindow.didResignKeyNotification, object: window)
            }
            refresh()
        }

        @objc private func keyStateChanged() { refresh() }

        func refresh() {
            guard !refreshPending else { return }
            refreshPending = true
            // Wait for AppKit to finish transferring focus before publishing SwiftUI state.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshPending = false
                self.changed(self.window?.isKeyWindow == true ? self.window?.firstResponder as? NSView : nil)
            }
        }
    }
}
