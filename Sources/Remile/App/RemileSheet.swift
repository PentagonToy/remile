import AppKit
import SwiftUI

private extension EnvironmentValues {
    @Entry var remileSheetDismiss: (() -> Void)? = nil
}

@propertyWrapper
struct RemileDismiss: DynamicProperty {
    @Environment(\.remileSheetDismiss) private var dismissSheet
    @Environment(\.dismiss) private var dismissSystem

    var wrappedValue: () -> Void {
        dismissSheet ?? { dismissSystem() }
    }
}

final class RemileDialogPanel: NSPanel {
    var cancel: (() -> Void)?

    init(appearance: NSAppearance) {
        super.init(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        title = "remile."
        self.appearance = appearance
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func performClose(_ sender: Any?) {
        if let cancel { cancel() } else { super.performClose(sender) }
    }
}

private extension View {
    func remileDialogContent(theme: WorkspaceVisualTheme) -> some View {
        font(theme.controlFont).foregroundStyle(theme.ink).tint(theme.accent)
            .buttonStyle(RemileActionStyle())
            .modifier(RemileDialogSurface())
            .padding(RemileControl.spacing)
            .environment(\.workspaceVisualTheme, theme)
    }
}

extension RemileDialogPanel {
    /// Synchronous decisions also serve window delegates that must return a result immediately.
    static func run<Result, Dialog: View>(title: String, cancelling fallback: Result, in window: NSWindow?,
                                           @ViewBuilder dialog: (@escaping (Result) -> Void) -> Dialog) -> Result {
        let application = NSApplication.shared
        guard !(application.modalWindow is RemileDialogPanel) else { return fallback }
        let parent = window ?? application.keyWindow ?? application.mainWindow
        let panel = RemileDialogPanel(appearance: parent?.effectiveAppearance ?? application.effectiveAppearance)
        var result = fallback
        let finish: (Result) -> Void = { [weak panel] selection in
            guard let panel, application.modalWindow === panel else { return }
            result = selection
            application.stopModal()
        }
        panel.cancel = { finish(fallback) }
        panel.loadDialog(dialog(finish), title: title, parent: parent)
        panel.center()
        if let parent, parent.isVisible, !parent.isMiniaturized, let screen = parent.screen {
            let size = panel.frame.size
            let visible = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(
                x: max(visible.minX, min(parent.frame.midX - size.width / 2, visible.maxX - size.width)),
                y: max(visible.minY, min(parent.frame.midY - size.height / 2, visible.maxY - size.height))
            ))
        }
        application.runModal(for: panel)
        panel.close()
        return result
    }

    /// AppKit controls can present the same themed sheet as a SwiftUI workspace.
    static func present<Dialog: View>(title: String, in parent: NSWindow,
                                      @ViewBuilder dialog: (@escaping () -> Void) -> Dialog) {
        let panel = RemileDialogPanel(appearance: parent.effectiveAppearance)
        let close: () -> Void = { [weak parent, weak panel] in
            guard let parent, let panel, panel.sheetParent === parent else { return }
            parent.endSheet(panel)
        }
        panel.cancel = close
        panel.loadDialog(dialog(close), title: title, parent: parent)
        parent.beginSheet(panel) { _ in panel.orderOut(nil) }
    }

    private func loadDialog<Dialog: View>(_ dialog: Dialog, title: String, parent: NSWindow?) {
        self.title = title
        setAccessibilityLabel(title)
        let host = NSHostingController(rootView: dialog.remileDialogContent(theme: .current)
            .environment(\.remileDialogViewport, parent?.contentLayoutRect.size))
        contentViewController = host
        setContentSize(host.view.fittingSize)
    }
}

extension RemileSaveDecision {
    @MainActor static func run(title: String = "Save changes?", document: String? = nil,
                               message: String = "", save: String? = "Save", discard: String = "Discard Changes",
                               cancel: String = "Cancel", defaultToSave: Bool = true, in window: NSWindow? = nil) -> Choice {
        RemileDialogPanel.run(title: title, cancelling: Choice.cancel, in: window) { choose in
            RemileSaveDecision(title: title, document: document, message: message, saveTitle: save,
                               discardTitle: discard, cancelTitle: cancel, defaultToSave: defaultToSave, choose: choose)
        }
    }
}

extension RemileNotice {
    @MainActor static func run(_ title: String, message: String, in window: NSWindow? = nil) {
        RemileDialogPanel.run(title: title, cancelling: (), in: window) { finish in
            RemileNotice(title: title, message: message) { finish(()) }
        }
    }
}

extension RemilePrompt where Content == RemileDialogMessage {
    @MainActor static func confirm(_ title: String, action: String, message: String,
                                   destructive: Bool = false, in window: NSWindow? = nil) -> Bool {
        RemileDialogPanel.run(title: title, cancelling: false, in: window) { finish in
            RemilePrompt(title: title, actionTitle: action, destructive: destructive,
                         cancel: { finish(false) }, confirm: { finish(true) }) {
                RemileDialogMessage(message)
            }
        }
    }
}

/// Use AppKit's document-modal behavior with a single remile-drawn surface.
private struct RemileSheet: NSViewRepresentable {
    let content: AnyView?
    let dismiss: () -> Void
    let onDismiss: (() -> Void)?
    @Environment(\.workspaceVisualTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var direction

    final class Anchor: NSView {
        var moved: (() -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            moved?()
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.moved = { [weak coordinator = context.coordinator] in coordinator?.updatePresentation() }
        return anchor
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func updateNSView(_ view: Anchor, context: Context) {
        let coordinator = context.coordinator
        coordinator.anchor = view
        coordinator.content = content.map {
            AnyView($0.remileDialogContent(theme: theme)
                .environment(\.colorScheme, scheme)
                .environment(\.locale, locale)
                .environment(\.layoutDirection, direction)
                .environment(\.remileSheetDismiss, dismiss))
        }
        coordinator.dismiss = dismiss
        coordinator.onDismiss = onDismiss
        coordinator.updatePresentation()
    }

    static func dismantleNSView(_ view: Anchor, coordinator: Coordinator) {
        view.moved = nil
        coordinator.close()
    }

    private final class Host: NSHostingController<AnyView> {
        var sizeChanged: (() -> Void)?

        override var preferredContentSize: NSSize {
            didSet {
                if preferredContentSize != oldValue { sizeChanged?() }
            }
        }
    }

    @MainActor final class Coordinator {
        weak var anchor: Anchor?
        var content: AnyView?
        var dismiss: (() -> Void)?
        var onDismiss: (() -> Void)?
        private weak var parent: NSWindow?
        private var panel: RemileDialogPanel?
        private var host: Host?
        private var presentation: Task<Void, Never>?
        private var resize: Task<Void, Never>?
        private var parentResize: NSObjectProtocol?

        func updatePresentation() {
            guard presentation == nil else { return }
            presentation = Task { @MainActor [weak self] in
                guard !Task.isCancelled, let self else { return }
                presentation = nil
                present()
            }
        }

        private func present() {
            guard let content, let anchor, let window = anchor.window else { close(); return }
            if let panel, let host, parent === window {
                panel.appearance = anchor.effectiveAppearance
                host.rootView = sized(content, in: window)
                return
            }
            close()
            let host = Host(rootView: sized(content, in: window))
            host.sizingOptions = [.preferredContentSize]
            let panel = RemileDialogPanel(appearance: anchor.effectiveAppearance)
            panel.contentViewController = host
            self.panel = panel
            self.host = host
            parent = window
            parentResize = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) {
                [weak self] _ in Task { @MainActor in self?.updatePresentation() }
            }
            host.sizeChanged = { [weak self] in self?.scheduleResize() }
            fit()
            window.beginSheet(panel) { [weak self, weak panel, onDismiss] _ in
                let dismiss: (() -> Void)?
                if let self, let panel, self.panel === panel {
                    dismiss = self.dismiss
                    clearPanel()
                } else {
                    dismiss = nil
                }
                Task { @MainActor in
                    dismiss?()
                    onDismiss?()
                }
            }
        }

        private func sized(_ content: AnyView, in window: NSWindow) -> AnyView {
            AnyView(content.environment(\.remileDialogViewport, window.contentLayoutRect.size))
        }

        private func scheduleResize() {
            guard resize == nil else { return }
            resize = Task { @MainActor [weak self] in
                guard !Task.isCancelled, let self else { return }
                resize = nil
                fit()
            }
        }

        private func fit() {
            guard let panel, let host else { return }
            let size = host.view.fittingSize
            guard size.width > 0, size.height > 0 else { return }
            if panel.contentRect(forFrameRect: panel.frame).size != size { panel.setContentSize(size) }
        }

        private func clearPanel() {
            if let parentResize { NotificationCenter.default.removeObserver(parentResize) }
            parentResize = nil
            resize?.cancel()
            resize = nil
            host?.sizeChanged = nil
            host = nil
            panel = nil
            parent = nil
        }

        func close() {
            presentation?.cancel()
            presentation = nil
            let closingPanel = panel
            let closingParent = parent
            clearPanel()
            if let closingPanel, let closingParent, closingParent.sheets.contains(closingPanel) {
                closingParent.endSheet(closingPanel)
            }
        }
    }
}

extension View {
    func remileSheet<Sheet: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                  @ViewBuilder content: () -> Sheet) -> some View {
        transformEnvironment(\.workspaceCoveredByModal) { $0 = $0 || isPresented.wrappedValue }.background {
            RemileSheet(content: isPresented.wrappedValue ? AnyView(content()) : nil,
                        dismiss: { isPresented.wrappedValue = false }, onDismiss: onDismiss)
                .accessibilityHidden(true)
        }
    }

    func remileSheet<Item: Identifiable, Sheet: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
                                                     @ViewBuilder content: (Item) -> Sheet) -> some View {
        transformEnvironment(\.workspaceCoveredByModal) { $0 = $0 || item.wrappedValue != nil }.background {
            RemileSheet(content: item.wrappedValue.map { AnyView(content($0).id($0.id)) },
                        dismiss: { item.wrappedValue = nil }, onDismiss: onDismiss)
                .accessibilityHidden(true)
        }
    }
}
