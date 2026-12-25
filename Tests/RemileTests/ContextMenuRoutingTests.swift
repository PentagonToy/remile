import AppKit
import SwiftUI
import XCTest
@testable import Remile

final class ContextMenuRoutingTests: XCTestCase {
    @MainActor func testRemileCollectsSwiftUIMenuCommandsBeforeNativeTracking() throws {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: Color.clear
            .frame(width: 200, height: 100)
            .contentShape(Rectangle())
            .contextMenu { Button("Fixture command") {} })
        let window = makeWindow(containing: host)
        defer { window.close() }
        let event = try mouseEvent(for: window, type: .rightMouseDown)
        let menu = try XCTUnwrap(RemileContextMenus.menu(for: event, from: host))
        XCTAssertEqual(menu.items.map(\.title), ["Fixture command"])
        XCTAssertTrue(menu.items[0].isEnabled)
    }

    @MainActor func testSecondaryClicksHaveOneOwnerAndPrimaryClicksPassThrough() throws {
        _ = NSApplication.shared
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let window = makeWindow(containing: root)
        defer { window.close() }
        let router = RemileContextMenus()

        let secondary = try mouseEvent(for: window, type: .rightMouseDown)
        let titleBar = try mouseEvent(for: window, type: .rightMouseDown, location: NSPoint(x: 100, y: 112))
        let controlClick = try mouseEvent(for: window, type: .leftMouseDown, modifiers: .control)
        let primary = try mouseEvent(for: window, type: .leftMouseDown)
        XCTAssertNil(router.route(secondary))
        XCTAssertNil(router.route(titleBar))
        XCTAssertNil(router.route(controlClick))
        XCTAssertTrue(router.route(primary) === primary)
    }

    @MainActor private func makeWindow(containing view: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        return window
    }

    @MainActor private func mouseEvent(for window: NSWindow, type: NSEvent.EventType,
                                      modifiers: NSEvent.ModifierFlags = [],
                                      location: NSPoint = NSPoint(x: 100, y: 50)) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location,
                                      modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
}
