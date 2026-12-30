import AppKit
import SwiftUI
import XCTest
@testable import Remile

final class OverleafOnlineBarTests: XCTestCase {
    @MainActor func testRecoveredDraftPreviewShowsTextNearTheChange() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = OverleafDraft.Recovery(path: "main.tex", file: root.appendingPathComponent("main.tex"))
        let unchanged = String(repeating: "Earlier paragraph.\n", count: 40)
        let current = "Browser title.\n" + unchanged + "The browser kept this version."
        let saved = "Writer title.\n" + unchanged + "The writer saved this sentence."
        try saved.write(to: draft.file, atomically: true, encoding: .utf8)
        let caret = (current as NSString).range(of: "kept").location
        let preview = try draft.preview(comparedTo: current, near: caret)
        XCTAssertEqual(preview.source, saved)
        let highlight = try XCTUnwrap(preview.change)
        XCTAssertGreaterThan(highlight.location, unchanged.utf16.count)
        let changedText = (saved as NSString).substring(with: highlight)
        XCTAssertTrue(changedText.contains("writer saved"))
        XCTAssertFalse(changedText.contains("Earlier paragraph"))

        if let directory = ProcessInfo.processInfo.environment["REMILE_OVERLEAF_BAR_CAPTURE"] {
            for dark in [false, true] {
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 324, height: 140),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let host = NSHostingView(rootView: RecoveredDraftPreview(draft: draft, current: current, caret: caret)
                    .environment(\.colorScheme, dark ? .dark : .light))
                window.contentView = host
                try await Task.sleep(for: .milliseconds(150))
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                    to: URL(fileURLWithPath: directory).appendingPathComponent("draft-preview-\(dark ? "dark" : "light").png"))
            }
        }
    }

    @MainActor func testRecoveredDraftNoticeStaysInTheEditorAndKeepsTypingFocus() throws {
        _ = NSApplication.shared
        let visible = CGRect(x: 0, y: 0, width: 250, height: 150)
        let frame = try XCTUnwrap(MarkdownEditorController.draftNoticeFrame(
            caret: CGRect(x: 240, y: 128, width: 0, height: 18), visible: visible,
            textStart: 29, size: CGSize(width: 28, height: 28)))
        XCTAssertEqual(frame, CGRect(x: 0.5, y: 122, width: 28, height: 28))

        for dark in [false, true] {
            let editor = MarkdownEditorController(), scroll = editor.makeView()
            let window = DraftNoticeTestWindow(contentRect: NSRect(x: 0, y: 0, width: 410, height: 230),
                                               styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { editor.suspend(); window.close() }
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = scroll
            let source = "\\section{A shared draft}\n\nThe local writer continues here.\n\nThe rest of the section stays visible."
            editor.update(source, size: 15, serif: false, document: "main.tex")
            scroll.layoutSubtreeIfNeeded()
            let view = try XCTUnwrap(editor.textView)
            XCTAssertTrue(window.makeFirstResponder(view))
            let selection = NSRange(location: (source as NSString).range(of: "continues").location, length: 0)
            view.setSelectedRange(selection)
            let file = URL(fileURLWithPath: "/tmp/example.tex")
            editor.showRecoveredDraft(.init(path: "other.tex", file: file))
            XCTAssertFalse(scroll.subviews.contains { $0 is NSHostingView<RecoveredDraftNotice> })
            editor.showRecoveredDraft(.init(path: "main.tex", file: file))
            let notice = try XCTUnwrap(scroll.subviews.first { $0 is NSHostingView<RecoveredDraftNotice> })
            XCTAssertTrue(scroll.bounds.contains(notice.frame))
            if scroll.rulersVisible, let ruler = scroll.verticalRulerView {
                XCTAssertGreaterThanOrEqual(notice.frame.minX, scroll.convert(ruler.bounds, from: ruler).maxX)
            }
            let textStart = view.textContainerOrigin.x + (view.textContainer?.lineFragmentPadding ?? 0)
            XCTAssertLessThanOrEqual(notice.frame.maxX, scroll.convert(CGPoint(x: textStart, y: 0), from: view).x)
            XCTAssertTrue(window.firstResponder === view)
            XCTAssertEqual(view.selectedRange(), selection)

            if let directory = ProcessInfo.processInfo.environment["REMILE_OVERLEAF_BAR_CAPTURE"] {
                let bitmap = try XCTUnwrap(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds))
                scroll.cacheDisplay(in: scroll.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                    to: URL(fileURLWithPath: directory).appendingPathComponent("draft-caret-\(dark ? "dark" : "light").png"))
            }
            view.insertText("still ", replacementRange: selection)
            XCTAssertTrue(view.string.contains("still continues"))
            XCTAssertNil(notice.superview)
        }
    }

    @MainActor func testUnsavedBarCaptureUsesDirtySourceInBothAppearances() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "Body".write(to: root.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false, displayName: "A quiet page")
        let library = OverleafLibrary(directory: root.appendingPathComponent("Library"))
        library.offlineMode = true
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24), name: "Fixture", account: "Fixture", branch: "main")
        project.updateBuffer("main.tex", to: "Unsaved body")
        XCTAssertTrue(project.dirty)
        for dark in [false, true] {
            let host = NSHostingView(rootView: OverleafSyncControl(library: library, project: project, connection: connection).environment(\.colorScheme, dark ? .dark : .light))
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = NSRect(x: 0, y: 0, width: 560, height: 48); host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            if let directory = ProcessInfo.processInfo.environment["REMILE_OVERLEAF_BAR_CAPTURE"] {
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: directory).appendingPathComponent("unsaved-\(dark ? "dark" : "light")-560.png"))
            }
        }
    }
    @MainActor func testLocalCopyErrorKeepsTheWideToolbarControlIconSized() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "Body".write(to: root.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false, displayName: "Local copy")
        let library = OverleafLibrary(directory: root.appendingPathComponent("Library"))
        library.offlineMode = true
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24),
                                            name: "Fixture", account: "Fixture", branch: "main")
        let lease = try library.writerLease(connection)
        defer { withExtendedLifetime(lease) {} }
        let live = project.liveWorkspace
        live.connectVisible(project: project, library: library, connection: connection)
        defer { live.setVisible(false) }
        await live.retry()
        XCTAssertTrue(live.loadingLocalCopy)
        XCTAssertNotNil(live.issue)

        for theme in WorkspaceVisualTheme.allCases {
            for dark in [false, true] {
                let content = OverleafSyncControl(library: library, project: project, connection: connection, compact: false)
                    .environment(\.workspaceVisualTheme, theme).environment(\.colorScheme, dark ? .dark : .light)
                let host = NSHostingController(rootView: content)
                host.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let size = host.view.fittingSize
                XCTAssertEqual(size.width, RemileControl.toolHit, accuracy: 1)
                if let path = ProcessInfo.processInfo.environment["REMILE_OVERLEAF_BAR_CAPTURE"] {
                    let view = host.view
                    view.frame = CGRect(origin: .zero, size: size)
                    view.layoutSubtreeIfNeeded()
                    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    let appearance = dark ? "dark" : "light"
                    let directory = URL(fileURLWithPath: path)
                    let file = "overleaf-copy-error-\(theme.rawValue)-\(appearance).png"
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent(file))

                    let workspace = NSHostingController(rootView: TeXWorkspace(project: project, close: {}, title: "Overleaf",
                        freeOverleaf: true, overleafConnection: connection, overleafLibrary: library)
                        .environment(\.workspaceVisualTheme, theme).environment(\.colorScheme, dark ? .dark : .light))
                    let canvas = workspace.view
                    canvas.appearance = view.appearance
                    canvas.frame = CGRect(x: 0, y: 0, width: 1200, height: 360)
                    canvas.layoutSubtreeIfNeeded()
                    let frame = canvas.bounds
                    let image = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: frame))
                    canvas.cacheDisplay(in: frame, to: image)
                    let pixels = try XCTUnwrap(image.cgImage)
                    let toolbar = try XCTUnwrap(pixels.cropping(to: CGRect(
                        x: 0, y: 0, width: pixels.width, height: Int(CGFloat(pixels.width) / frame.width * 50)
                    )))
                    try XCTUnwrap(NSBitmapImageRep(cgImage: toolbar).representation(using: .png, properties: [:]))
                        .write(to: directory.appendingPathComponent("overleaf-toolbar-\(theme.rawValue)-\(appearance).png"))
                }
            }
        }
    }

    @MainActor func testReviewDecisionControlsAppearances() throws {
        _ = NSApplication.shared
        for dark in [false, true] {
            for enabled in [false, true] {
                let view = HStack(spacing: RemileControl.spacing) {
                    SymbolLabel("Added", systemImage: "plus").foregroundStyle(RemileStyle.success)
                    Spacer(minLength: RemileControl.spacing)
                    OverleafReviewDecisionButtons(changeID: "capture", disabledReason: enabled ? nil : "Wait for compilation to finish.") { _ in }
                }.font(RemileType.caption).padding(RemileControl.rowSpacing)
                    .background(RemileStyle.sidebar).environment(\.colorScheme, dark ? .dark : .light)
                let host = NSHostingView(rootView: view)
                host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                host.frame = NSRect(x: 0, y: 0, width: 260, height: 56)
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                if let directory = ProcessInfo.processInfo.environment["REMILE_OVERLEAF_BAR_CAPTURE"] {
                    let name = "review-\(dark ? "dark" : "light")-\(enabled ? "enabled" : "disabled").png"
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
                }
            }
        }
    }
    @MainActor func testOfflineBarFitsBothWidthsAndAppearances() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "\\documentclass{article}\n\\begin{document}A page.\\end{document}".write(to: root.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false, displayName: "A quiet page")
        let library = OverleafLibrary(directory: root.appendingPathComponent("Library"))
        library.offlineMode = true
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24), name: "A paper", account: "Research", branch: "main")
        project.compiling = true
        await project.liveWorkspace.start(project: project, library: library, connection: connection)
        await project.liveWorkspace.retry()
        project.compiling = false
        XCTAssertFalse(project.overleafEditingLocked)
        for dark in [false, true] {
            for width in [560.0, 1200.0] {
                for theme in WorkspaceVisualTheme.allCases {
                    let view = TeXWorkspace(project: project, close: {}, title: "Overleaf", overleafConnection: connection, overleafLibrary: library)
                        .environment(\.colorScheme, dark ? .dark : .light)
                        .environment(\.workspaceVisualTheme, theme)
                    let host = NSHostingView(rootView: view)
                    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    host.frame = NSRect(x: 0, y: 0, width: width, height: 460)
                    host.layoutSubtreeIfNeeded()
                    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    if let directory = ProcessInfo.processInfo.environment["REMILE_OVERLEAF_BAR_CAPTURE"] {
                        let name = "offline-\(theme.rawValue.lowercased())-\(dark ? "dark" : "light")-\(Int(width)).png"
                        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
                    }
                    XCTAssertEqual(host.bounds.width, width)
                }
            }
        }
        await project.liveWorkspace.stop()
    }
}

private final class DraftNoticeTestWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}
