import AppKit
import SwiftUI

/// Build one native menu per click so view updates cannot replace an open submenu.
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

        override func rightMouseDown(with event: NSEvent) {
            if let menu = menu(for: event) {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            } else {
                super.rightMouseDown(with: event)
            }
        }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) { rightMouseDown(with: event) }
            else { super.mouseDown(with: event) }
        }
    }

    static func add(_ title: String, to menu: NSMenu, symbol: String? = nil, action: @escaping () -> Void) {
        let item = NSMenuItem(title: title, action: #selector(Command.invoke(_:)), keyEquivalent: "")
        if let symbol { item.image = SymbolIcon.nativeImage(systemName: symbol, description: nil, pointSize: RemileSymbol.menuSize) }
        let command = Command(action)
        item.representedObject = command
        item.target = command
        menu.addItem(item)
    }

    static func submenu(_ title: String, in menu: NSMenu, symbol: String? = nil, populate: (NSMenu) -> Void) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let symbol { item.image = SymbolIcon.nativeImage(systemName: symbol, description: nil, pointSize: RemileSymbol.menuSize) }
        let submenu = NSMenu(title: title)
        populate(submenu)
        item.submenu = submenu
        menu.addItem(item)
    }

    private final class Command: NSObject {
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func invoke(_ sender: NSMenuItem) { DispatchQueue.main.async(execute: action) }
    }
}
