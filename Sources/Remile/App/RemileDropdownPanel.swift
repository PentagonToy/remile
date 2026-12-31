import AppKit
import SwiftUI

/// A menu anchored to a control without macOS popover chrome.
struct RemileDropdownPanel<Content: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    var edge: Edge = .bottom
    var dismissOnTriggerClick = true
    @ViewBuilder let content: () -> Content
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.workspaceCoveredByModal) private var covered

    func makeNSView(context: Context) -> NSView { NSView() }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func updateNSView(_ anchor: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isPresented = $isPresented
        if isPresented && !covered {
            coordinator.present(content().modifier(RemileMenuSurface(theme: theme)).environment(\.workspaceVisualTheme, theme)
                .environment(\.colorScheme, scheme), from: anchor, edge: edge, nativeShadow: theme != .pop,
                                dismissOnTriggerClick: dismissOnTriggerClick)
        } else {
            coordinator.close()
            if isPresented {
                let binding = $isPresented
                Task { @MainActor in binding.wrappedValue = false }
            }
        }
    }

    static func dismantleNSView(_ anchor: NSView, coordinator: Coordinator) {
        coordinator.close()
    }

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }

        func contains(_ window: NSWindow?) -> Bool {
            var window = window
            while let current = window {
                if current === self { return true }
                window = current.parent
            }
            return false
        }
    }

    @MainActor final class Coordinator: NSObject, NSWindowDelegate {
        var isPresented: Binding<Bool>?
        private weak var anchor: NSView?
        private var panel: Panel?
        private var host: NSHostingView<AnyView>?
        private var mouseMonitor: Any?
        private var keyMonitor: Any?
        private var presentation: Task<Void, Never>?
        private var contextLocation: NSPoint?
        private var anchorRect: NSRect?
        private var dismissOnTriggerClick = false

        func contains(_ window: NSWindow?) -> Bool { panel?.contains(window) == true }

        func present(_ content: some View, from anchor: NSView, edge: Edge, nativeShadow: Bool,
                     at location: NSPoint? = nil, relativeTo rect: NSRect? = nil, dismissOnTriggerClick: Bool = false) {
            self.anchor = anchor
            contextLocation = location
            anchorRect = rect
            self.dismissOnTriggerClick = dismissOnTriggerClick
            let view = AnyView(content)
            if let host, let panel, let parent = anchor.window {
                host.rootView = view
                panel.appearance = anchor.effectiveAppearance
                panel.hasShadow = nativeShadow
                position(panel, host: host, in: parent, anchor: anchor, edge: edge)
                return
            }
            presentation?.cancel()
            presentation = Task { @MainActor [weak self, weak anchor] in
                guard !Task.isCancelled, let self, isPresented?.wrappedValue == true,
                      let anchor, let parent = anchor.window else { return }
                let host = NSHostingView(rootView: view)
                let panel = Panel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
                panel.appearance = anchor.effectiveAppearance
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.hasShadow = nativeShadow
                panel.animationBehavior = .none
                panel.isReleasedWhenClosed = false
                panel.delegate = self
                panel.contentView = host
                self.panel = panel
                self.host = host
                position(panel, host: host, in: parent, anchor: anchor, edge: edge)
                parent.addChildWindow(panel, ordered: .above)
                panel.makeKeyAndOrderFront(nil)
                mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                    MainActor.assumeIsolated {
                        guard let self else { return event }
                        return self.routeClick(event)
                    }
                }
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    MainActor.assumeIsolated {
                        guard let self, event.window === panel, event.keyCode == 53,
                              (panel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return event }
                        self.dismiss()
                        return nil
                    }
                }
            }
        }

        func refit(edge: Edge) {
            guard let panel, let host, let anchor, let parent = anchor.window else { return }
            host.layoutSubtreeIfNeeded()
            position(panel, host: host, in: parent, anchor: anchor, edge: edge)
        }

        static func visibleFrame(for window: NSWindow, at location: NSPoint? = nil) -> NSRect {
            let screen = location.flatMap { point in NSScreen.screens.first { $0.frame.contains(point) } }
            return (screen ?? window.screen)?.visibleFrame ?? window.frame
        }

        private func position(_ panel: Panel, host: NSHostingView<AnyView>, in parent: NSWindow, anchor: NSView, edge: Edge) {
            let button = contextLocation.map { NSRect(origin: $0, size: .zero) }
                ?? parent.convertToScreen(anchor.convert(anchorRect ?? anchor.bounds, to: nil))
            let screen = Self.visibleFrame(for: parent, at: contextLocation)
            let size = host.fittingSize
            let below = button.minY - size.height - 2
            let above = button.maxY + 2
            var point = NSPoint(x: button.minX, y: below >= screen.minY ? below : above)
            switch edge {
            case .top: point.y = above + size.height <= screen.maxY ? above : below
            case .bottom: break
            case .leading, .trailing:
                let left = button.minX - size.width - 2
                let right = button.maxX + 2
                point.x = edge == .leading ? (left >= screen.minX ? left : right)
                    : (right + size.width <= screen.maxX ? right : left)
                point.y = button.maxY - size.height
            }
            point.x = max(screen.minX, min(point.x, screen.maxX - size.width))
            point.y = max(screen.minY, min(point.y, screen.maxY - size.height))
            let frame = NSRect(origin: point, size: size)
            if panel.frame != frame { panel.setFrame(frame, display: true) }
        }

        func routeClick(_ event: NSEvent) -> NSEvent? {
            guard let panel, !panel.contains(event.window) else { return event }
            if contextLocation == nil, anchorRect == nil, let anchor, event.window === anchor.window,
               anchor.bounds.intersection(anchor.visibleRect).contains(anchor.convert(event.locationInWindow, from: nil)) {
                guard dismissOnTriggerClick, event.type == .leftMouseDown,
                      !event.modifierFlags.contains(.control) else { return event }
                // Handle the second click here, before focus loss can dismiss the panel and retrigger the button.
                dismiss()
                return nil
            }
            dismiss()
            return event
        }

        func windowDidResignKey(_ notification: Notification) {
            guard let losingPanel = notification.object as? Panel else { return }
            Task { @MainActor [weak self, weak losingPanel] in
                guard let self, let losingPanel, panel === losingPanel,
                      !losingPanel.contains(NSApp.keyWindow) else { return }
                dismiss()
            }
        }

        private func dismiss() {
            close()
            if isPresented?.wrappedValue == true { isPresented?.wrappedValue = false }
        }

        func close() {
            presentation?.cancel()
            presentation = nil
            if let mouseMonitor {
                NSEvent.removeMonitor(mouseMonitor)
                self.mouseMonitor = nil
            }
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
            if let panel {
                let parent = panel.parent
                let needsFocus = panel.isKeyWindow && NSApp.isActive
                panel.delegate = nil
                parent?.removeChildWindow(panel)
                panel.orderOut(nil)
                if needsFocus { parent?.makeKey() }
            }
            panel = nil
            host = nil
            contextLocation = nil
            anchorRect = nil
        }
    }
}

struct RemileMenuSurface: ViewModifier {
    let theme: WorkspaceVisualTheme

    func body(content: Content) -> some View {
        // Keep the command rows and the panel's screen-edge clamping identical.
        let depth: CGFloat = 3
        content.background(theme.field)
            .popFrame(theme == .pop, radius: theme.cardRadius, depth: depth)
            .padding([.trailing, .bottom], depth)
    }
}

private struct RemilePopover<Panel: View>: ViewModifier {
    @Binding var isPresented: Bool
    let arrowEdge: Edge
    let dismissOnTriggerClick: Bool
    @ViewBuilder let panel: () -> Panel
    @Environment(\.workspaceVisualTheme) private var theme

    func body(content: Content) -> some View {
        content.background {
            RemileDropdownPanel(isPresented: $isPresented, edge: arrowEdge, dismissOnTriggerClick: dismissOnTriggerClick) {
                panel().background(theme.canvas)
                    .foregroundStyle(theme.ink).tint(theme.accent)
                    .buttonStyle(RemileActionStyle())
                    .overlay {
                        if theme != .pop {
                            Rectangle().strokeBorder(theme.ink.opacity(0.42)).allowsHitTesting(false)
                        }
                    }
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

extension View {
    func remilePopover<Panel: View>(isPresented: Binding<Bool>, arrowEdge: Edge = .bottom,
                                   dismissOnTriggerClick: Bool = false,
                                   @ViewBuilder content: @escaping () -> Panel) -> some View {
        modifier(RemilePopover(isPresented: isPresented, arrowEdge: arrowEdge,
                                dismissOnTriggerClick: dismissOnTriggerClick, panel: content))
    }
}
