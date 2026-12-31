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

    @MainActor func testReferenceContextMenuShowsTrashWithoutScrollingWhenItFits() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspace = ReferenceWorkspace(model: ReferenceModel(repository: ReferenceRepository(root: directory)), goHome: {})
        var record = ReferenceRecord(fields: ["title": "A test paper"])
        record.attachments = [.init(name: "Paper.pdf", sha256: "", bytes: 0)]
        let menu = try XCTUnwrap(workspace.referenceMenu(for: record))
        let rows = menu.items.filter { !$0.isSeparatorItem }
        XCTAssertGreaterThan(rows.count, 10)
        XCTAssertEqual(rows.last?.title, "Move to Trash")

        let themePreference = WorkspaceVisualTheme.preference
        let previousTheme = UserDefaults.standard.object(forKey: themePreference)
        defer { UserDefaults.standard.set(previousTheme, forKey: themePreference) }
        var panelSize: CGSize?
        for theme in WorkspaceVisualTheme.allCases {
            UserDefaults.standard.set(theme.rawValue, forKey: themePreference)
            let root = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
            root.appearance = NSAppearance(named: .darkAqua)
            root.menu = menu
            let window = makeWindow(containing: root)
            let router = RemileContextMenus()
            let event = try mouseEvent(for: window, type: .rightMouseDown)
            defer { root.menu = nil; _ = router.route(event); window.close() }
            let screen = try XCTUnwrap(window.screen ?? NSScreen.main)
            let expectedHeight = CGFloat(rows.count) * RemileControl.height
            try XCTSkipUnless(screen.visibleFrame.height >= expectedHeight + RemileControl.spacing)

            XCTAssertNil(router.route(event))
            for _ in 0..<30 where window.childWindows?.isEmpty != false {
                try await Task.sleep(for: .milliseconds(10))
            }
            let panel = try XCTUnwrap(window.childWindows?.first)
            let content = try XCTUnwrap(panel.contentView)
            content.layoutSubtreeIfNeeded()
            XCTAssertGreaterThanOrEqual(panel.frame.height, expectedHeight)
            XCTAssertEqual(panel.hasShadow, theme != .pop)
            if let panelSize {
                XCTAssertEqual(panel.frame.size, panelSize, "Context menu shifted in \(theme)")
            } else { panelSize = panel.frame.size }
            XCTAssertTrue(screen.visibleFrame.contains(panel.frame))
            if let path = ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] {
                let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
                content.cacheDisplay(in: content.bounds, to: bitmap)
                let name = "reference-context-\(theme.rawValue.lowercased()).png"
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                    to: URL(fileURLWithPath: path).appendingPathComponent(name))
            }
        }
    }

    @MainActor func testReferenceSendsOnlySelectedPapersWithoutPDFsToSurf() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = ReferenceRepository(root: directory)
        let records = try repository.add([
            ReferenceRecord(fields: ["title": "A first journal article"]),
            ReferenceRecord(fields: ["title": "A second journal article"]),
            ReferenceRecord(type: "dataset", fields: ["title": "A dataset with files at its source"]),
            ReferenceRecord(fields: ["title": "An unselected reference"]),
        ])
        let model = ReferenceModel(repository: repository)
        model.load()
        for _ in 0..<100 where model.items.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.items.count, records.count)
        model.selectedIDs = Set(records.prefix(3).map(\.id))
        model.selected = records[0].id
        var sent: [ReferenceRecord] = []
        let workspace = ReferenceWorkspace(model: model, goHome: nil, findPDFsInSurf: { sent = $0 })
        let menu = try XCTUnwrap(workspace.referenceMenu(for: records[0]))
        let action = try XCTUnwrap(menu.item(withTitle: "Find PDFs in Surf"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(action.action), to: action.target, from: action))
        for _ in 0..<20 where sent.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(Set(sent.map(\.id)), Set(records.prefix(2).map(\.id)))

        if let output = ProcessInfo.processInfo.environment["REMILE_SETTINGS_CAPTURES"] {
            for theme in WorkspaceVisualTheme.allCases {
                for dark in [false, true] {
                    let host = NSHostingController(rootView: workspace
                        .environment(\.workspaceVisualTheme, theme).environment(\.colorScheme, dark ? .dark : .light))
                    for width in [560, 1100] {
                        let size = CGSize(width: width, height: 520)
                        let view = host.view
                        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                        view.frame = CGRect(origin: .zero, size: size)
                        view.layoutSubtreeIfNeeded()
                        XCTAssertLessThanOrEqual(host.sizeThatFits(in: size).width, size.width)
                        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        let name = "reference-find-pdfs-\(theme.rawValue)-\(dark ? "dark" : "light")-\(width).png"
                        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                            to: URL(fileURLWithPath: output).appendingPathComponent(name))
                    }
                }
            }
        }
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
