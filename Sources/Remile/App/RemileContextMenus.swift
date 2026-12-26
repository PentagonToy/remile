import AppKit
import SwiftUI
import WebKit

/// Keep AppKit's context-sensitive commands and present them in the workspace menu.
@MainActor
final class RemileContextMenus {
    static let shared = RemileContextMenus()

    private let panel = RemileDropdownPanel<AnyView>.Coordinator()
    private var mouseMonitor: Any?
    private var pendingWebMenu: UUID?
    private var presented = false

    func install() {
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return event }
                return self.route(event)
            }
        }
    }

    func route(_ event: NSEvent) -> NSEvent? {
        pendingWebMenu = nil
        guard event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)),
              let window = event.window, let content = window.contentView else { return event }
        let location = event.locationInWindow
        let frame = content.superview ?? content
        let hit = frame.hitTest(frame.superview?.convert(location, from: nil) ?? location)
        if panel.contains(window) { return nil }

        close()
        if let slides = hit as? PDFSlideView {
            slides.rightMouseDown(with: event)
        } else if let web = hit?.sequenceToWindow().first(where: { $0 is WKWebView }) as? WKWebView {
            presentWebMenu(for: event, in: web, from: content)
        } else if let menu = Self.menu(for: event, from: hit) {
            present(menu, from: content, at: window.convertPoint(toScreen: location), modifiers: event.modifierFlags)
        }
        // The originating mouse event must never reach AppKit's menu tracker.
        return nil
    }

    static func menu(for event: NSEvent, from hit: NSView?) -> NSMenu? {
        for current in hit?.sequenceToWindow() ?? [] {
            let candidate = current.menu(for: event) ?? fieldMenu(for: event, view: current)
            if let candidate {
                candidate.update()
                if candidate.items.contains(where: { !$0.isHidden && !$0.isSeparatorItem }) { return candidate }
            }
        }
        return nil
    }

    private static func fieldMenu(for event: NSEvent, view: NSView) -> NSMenu? {
        guard let field = view as? NSTextField, field.isEnabled, field.isEditable || field.isSelectable else { return nil }
        if field.currentEditor() == nil { _ = field.window?.makeFirstResponder(field) }
        return (field.currentEditor() as? NSTextView)?.menu(for: event)
    }

    private func presentWebMenu(for event: NSEvent, in web: WKWebView, from anchor: NSView) {
        guard let window = web.window else { return }
        let token = UUID()
        pendingWebMenu = token
        let point = web.convert(event.locationInWindow, from: nil)
        let x = point.x - web.bounds.minX
        let y = web.isFlipped ? point.y - web.bounds.minY : web.bounds.maxY - point.y
        let location = window.convertPoint(toScreen: event.locationInWindow)
        let modifiers = event.modifierFlags
        let finish: @MainActor ([String: String]) -> Void = { [weak self, weak web, weak anchor] addresses in
            guard let self, self.pendingWebMenu == token else { return }
            self.pendingWebMenu = nil
            guard let web, let anchor, web.window === anchor.window, anchor.window?.isVisible == true,
                  NSApp.isActive else { return }
            self.present(Self.webMenu(for: web, addresses: addresses), from: anchor, at: location, modifiers: modifiers)
        }

        // WebKit's own context menu is asynchronous. Collect only addresses under the pointer.
        web.callAsyncJavaScript("""
            const element = document.elementFromPoint(x, y);
            return { link: element?.closest('a[href]')?.href ?? '',
                     image: element?.closest('img')?.currentSrc ?? '' };
            """, arguments: ["x": x / web.pageZoom, "y": y / web.pageZoom],
            in: nil, in: .defaultClient) { result in
                finish((try? result.get()) as? [String: String] ?? [:])
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            finish([:])
        }
    }

    private static func webMenu(for web: WKWebView, addresses: [String: String]) -> NSMenu {
        let menu = NSMenu(title: "Web content")
        for (kind, key) in [("Link", "link"), ("Image", "image")] {
            guard let address = addresses[key], let url = URL(string: address),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  url.host != nil else { continue }
            add("Open \(kind) in Browser", to: menu) { NSWorkspace.shared.open(url) }
            add(kind == "Link" ? "Copy Link" : "Copy Image Address", to: menu) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        for (title, action, key) in [
            ("Cut", #selector(NSText.cut(_:)), "x"),
            ("Copy", #selector(NSText.copy(_:)), "c"),
            ("Paste", #selector(NSText.paste(_:)), "v"),
            ("Select All", #selector(NSText.selectAll(_:)), "a")
        ] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = web
        }
        menu.addItem(.separator())
        if web.canGoBack { menu.addItem(withTitle: "Back", action: #selector(WKWebView.goBack(_:)), keyEquivalent: "").target = web }
        if web.canGoForward { menu.addItem(withTitle: "Forward", action: #selector(WKWebView.goForward(_:)), keyEquivalent: "").target = web }
        menu.addItem(withTitle: "Reload", action: #selector(WKWebView.reload(_:)), keyEquivalent: "").target = web
        menu.update()
        return menu
    }

    static func add(_ title: String, to menu: NSMenu, symbol: String? = nil, action: @escaping () -> Void) {
        let item = NSMenuItem(title: title, action: #selector(MenuAction.invoke), keyEquivalent: "")
        if let symbol { item.image = SymbolIcon.nativeImage(systemName: symbol, description: nil, pointSize: RemileSymbol.menuSize) }
        let command = MenuAction(action)
        item.representedObject = command
        item.target = command
        menu.addItem(item)
    }

    private final class MenuAction: NSObject {
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func invoke() { DispatchQueue.main.async(execute: action) }
    }

    private func present(_ menu: NSMenu, from anchor: NSView, at location: NSPoint,
                         modifiers: NSEvent.ModifierFlags) {
        guard let window = anchor.window else { return }
        presented = true
        panel.isPresented = Binding(get: { [weak self] in self?.presented == true },
                                    set: { [weak self] in self?.presented = $0 })
        let theme = WorkspaceVisualTheme.current
        let dark = anchor.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let screen = RemileDropdownPanel<AnyView>.Coordinator.visibleFrame(for: window, at: location)
        let maximumVisibleRows = max(1, Int((screen.height - RemileControl.spacing) / RemileControl.height))
        let content = RemileNativeMenu(root: menu, modifiers: modifiers, dismiss: close,
                                      resized: { [weak panel] in panel?.refit(edge: .bottom) },
                                      maximumVisibleRows: maximumVisibleRows)
            .modifier(RemileMenuSurface(theme: theme))
            .environment(\.workspaceVisualTheme, theme)
            .environment(\.colorScheme, dark ? .dark : .light)
        panel.present(content, from: anchor, edge: .bottom, nativeShadow: theme == .retro, at: location)
    }

    private func close() {
        panel.close()
        presented = false
    }
}

private extension NSView {
    func sequenceToWindow() -> [NSView] {
        var view: NSView? = self
        var result: [NSView] = []
        while let current = view, current.window === window {
            result.append(current)
            view = current.superview
        }
        return result
    }
}

private struct RemileNativeMenu: View {
    let root: NSMenu
    let modifiers: NSEvent.ModifierFlags
    let dismiss: () -> Void
    let resized: () -> Void
    let maximumVisibleRows: Int
    @State private var parents: [NSMenu] = []

    private struct Row {
        let item: NSMenuItem
        let index: Int
        let startsGroup: Bool
    }

    var body: some View {
        let menu = parents.last ?? root
        let rows = visibleRows(menu)
        let back: (() -> Void)? = parents.isEmpty ? nil : { parents.removeLast() }
        return RemileMenuChoices(
            title: menu.title.isEmpty ? "Context menu" : menu.title, selection: nil,
            options: Array(rows.indices), label: { rows[$0].item.title }, hint: { rows[$0].item.toolTip ?? rows[$0].item.title },
            choose: { index in
                let row = rows[index]
                if row.index == -1 {
                    parents.removeLast()
                } else if let submenu = row.item.submenu {
                    submenu.update()
                    parents.append(submenu)
                } else {
                    dismiss()
                    menu.performActionForItem(at: row.index)
                }
            }, dismiss: dismiss,
            separatorBefore: { rows[$0].startsGroup },
            isChecked: { rows[$0].item.state != .off },
            isEnabled: { rows[$0].index == -1 || rows[$0].item.isEnabled },
            shortcut: { row in shortcut(rows[row].item) },
            symbol: { rows[$0].index == -1 ? "chevron.left" : nil },
            nativeImage: { rows[$0].item.image },
            hasSubmenu: { rows[$0].item.hasSubmenu }, back: back, maximumVisibleRows: maximumVisibleRows
        ).id(parents.count)
            .onChange(of: parents.count) { _, _ in
                Task { @MainActor in resized() }
            }
    }

    private func visibleRows(_ menu: NSMenu) -> [Row] {
        let backTitle = menu.title.isEmpty ? "Back" : menu.title
        var rows: [Row] = parents.isEmpty ? [] : [.init(item: NSMenuItem(title: backTitle, action: nil, keyEquivalent: ""),
                                                       index: -1, startsGroup: false)]
        var separator = !rows.isEmpty
        for (index, item) in menu.items.enumerated() where !item.isHidden {
            if item.isSeparatorItem {
                separator = !rows.isEmpty
            } else if !item.isAlternate || modifiers.contains(item.keyEquivalentModifierMask) {
                rows.append(.init(item: item, index: index, startsGroup: separator))
                separator = false
            }
        }
        return rows
    }

    private func shortcut(_ item: NSMenuItem) -> KeyboardShortcut? {
        guard let key = item.keyEquivalent.first else { return nil }
        let mask = item.keyEquivalentModifierMask
        var modifiers: EventModifiers = []
        if mask.contains(.control) { modifiers.insert(.control) }
        if mask.contains(.option) { modifiers.insert(.option) }
        if mask.contains(.shift) { modifiers.insert(.shift) }
        if mask.contains(.command) { modifiers.insert(.command) }
        return KeyboardShortcut(KeyEquivalent(key), modifiers: modifiers)
    }
}
