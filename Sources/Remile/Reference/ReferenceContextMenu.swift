import AppKit
import SwiftUI

struct ReferenceContextMenu: NSViewRepresentable {
    let makeMenu: () -> NSMenu?

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.makeMenu = makeMenu }

    final class Surface: NSView {
        var makeMenu: (() -> NSMenu?)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent,
                  event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) else { return nil }
            return super.hitTest(point)
        }

        override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }
    }

    static func add(_ title: String, to menu: NSMenu, symbol: String? = nil, action: @escaping () -> Void) {
        RemileContextMenus.add(title, to: menu, symbol: symbol, action: action)
    }

    static func submenu(_ title: String, in menu: NSMenu, symbol: String? = nil, populate: (NSMenu) -> Void) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let symbol { item.image = SymbolIcon.nativeImage(systemName: symbol, description: nil, pointSize: RemileSymbol.menuSize) }
        let submenu = NSMenu(title: title)
        populate(submenu)
        item.submenu = submenu
        menu.addItem(item)
    }
}
