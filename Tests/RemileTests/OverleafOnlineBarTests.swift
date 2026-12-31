import AppKit
import SwiftUI
import XCTest
@testable import Remile

final class OverleafOnlineBarTests: XCTestCase {
    @MainActor func testConflictAndReviewerLayoutsInBothThemes() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let name = "remile.review-layout." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.set(true, forKey: OverleafReviewAccess.key)
        let offline = UserDefaults.standard.object(forKey: NetworkAccessGate.preference) as? Bool
        NetworkAccess.gate.setOffline(true)
        defer {
            defaults.removePersistentDomain(forName: name)
            NetworkAccess.gate.setOffline(offline ?? false)
            if offline == nil { UserDefaults.standard.removeObject(forKey: NetworkAccessGate.preference) }
        }
        let local = "\\section{Results}\nWe sampled 20 points.\n\\section{Discussion}\nThe trend is clear.\n"
        let remote = "\\section{Results}\nWe sampled 24 points.\n\\section{Discussion}\nThe trend is consistent.\n"
        let merged = "\\section{Results}\n<<<<<<< HEAD\nWe sampled 20 points.\n=======\nWe sampled 24 points.\n>>>>>>> abc\n\\section{Discussion}\n<<<<<<< HEAD\nThe trend is clear.\n=======\nThe trend is consistent.\n>>>>>>> abc\n"
        let plan = try XCTUnwrap(OverleafConflictPlan(merged: merged, local: local, remote: remote, head: "abc"))
        try Data(local.utf8).write(to: root.appendingPathComponent("main.tex"))
        let project = try TeXProject(root, historyEnabled: false)
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24), name: "Study", account: "Test", branch: "main")
        let threads = ["Ada Lane", "Bo Lin"].map { author in
            OverleafThreadArchive.Thread(id: author, resolved: false, resolvedAt: nil,
                messages: [.init(id: author, author: author, text: "Check the sample size.", timestamp: nil)])
        }
        project.overleafReview = .init(archive: .init(schemaVersion: 1, project: "Study", projectID: connection.projectID, threads: threads))
        for theme in WorkspaceVisualTheme.allCases {
            let panel = OverleafReviewPanel(project: project, connection: connection).defaultAppStorage(defaults)
            let choices = OverleafConflictChoices(plan: plan, choices: .constant([0: .overleaf]))
                .padding(16).foregroundStyle(theme.ink).background(theme.canvas)
            for (suffix, width, view) in [("conflicts", 500, AnyView(choices)), ("review-compact", 280, AnyView(panel)),
                                          ("review", 300, AnyView(panel))] {
                let host = NSHostingView(rootView: view.environment(\.workspaceVisualTheme, theme)
                    .environment(\.colorScheme, .dark).frame(width: CGFloat(width), height: 420))
                let frame = CGRect(x: 0, y: 0, width: width, height: 420)
                let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: .darkAqua)
                window.contentView = host
                host.frame = CGRect(origin: .zero, size: frame.size)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(50))
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.bounds.width, frame.width, "\(theme.rawValue) \(suffix) at \(width) pt")
                // Ask SwiftUI to fit the proposed pane, rather than its unconstrained ideal width.
                let measured = NSHostingController(rootView: view.environment(\.workspaceVisualTheme, theme)
                    .environment(\.colorScheme, .dark)).sizeThatFits(in: frame.size)
                XCTAssertLessThanOrEqual(measured.width, frame.width, "\(theme.rawValue) \(suffix) at \(width) pt")
                if let path = ProcessInfo.processInfo.environment["REMILE_PEOPLE_CAPTURE"] {
                    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                        .write(to: URL(fileURLWithPath: path).appendingPathComponent("\(theme.rawValue)-\(suffix).png"))
                }
                window.contentView = nil
            }
        }
    }

    @MainActor func testPeopleFitBesideSyncInBothThemes() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = "\\section{Results}\n\nWe compare the measured velocities.\n\n\\subsection{Boundary conditions}\n\nThe inlet temperature remains constant.\n"
        try Data(source.utf8).write(to: root.appendingPathComponent("main.tex"))
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24), name: "Study", account: "Test", branch: "main")
        let library = OverleafLibrary(directory: root.appendingPathComponent("Library"))
        library.offlineMode = true
        for theme in WorkspaceVisualTheme.allCases {
            for width in [560, 1200] {
                let dark = width == 1200
                let project = try TeXProject(root, historyEnabled: false, displayName: "Boundary conditions")
                let session = project.collaborators
                project.compiling = true
                await project.liveWorkspace.start(project: project, library: library, connection: connection)
                await project.liveWorkspace.retry()
                project.compiling = false
                let people = OverleafPeopleButton(project: project, presence: session, compact: !dark)
                let control = people.buttonStyle(RemileToolStyle())
                XCTAssertEqual(NSHostingView(rootView: control).fittingSize.width, 0)
                let workspace = TeXWorkspace(project: project, close: {}, title: "Overleaf",
                    overleafConnection: connection, overleafLibrary: library)
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .environment(\.workspaceVisualTheme, theme)
                let host = NSHostingView(rootView: workspace)
                let frame = CGRect(x: 0, y: 0, width: width, height: 380)
                let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.contentView = host
                host.frame = frame
                host.layoutSubtreeIfNeeded()
                session.start(id: "self", editor: project.sourceEditor) {}
                for (i, name) in ["Ada Lane", "Bo Lin", "Jon Bell", "Emma Stone"].enumerated() {
                    let value: OverleafLiveWire.JSON = .object([
                        "id": .string("client\(i)"), "name": .string(name), "row": .int(i * 2),
                        "column": .int(10), "doc_id": .string(i < 2 ? "doc" : "other")
                    ])
                    session.receive(.init(name: "clientTracking.clientUpdated", args: [value]),
                                    paths: ["doc": "main.tex", "other": "methods.tex"],
                                    buffers: ["main.tex": source, "methods.tex": source]) { _ in source }
                }
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.bounds.width, CGFloat(width))
                let buttonSize = NSHostingView(rootView: control).fittingSize
                XCTAssertLessThanOrEqual(buttonSize.width, dark ? 112 : RemileControl.toolHit)
                XCTAssertEqual(buttonSize.height, RemileControl.toolHit)
                let panel = NSHostingView(rootView: OverleafPeopleList(presence: session, jump: { _ in })
                    .environment(\.workspaceVisualTheme, theme))
                panel.appearance = window.appearance
                panel.frame = CGRect(origin: .zero, size: panel.fittingSize)
                panel.layoutSubtreeIfNeeded()
                XCTAssertEqual(panel.bounds.width, RemileControl.compactPopoverWidth)
                let editor = try XCTUnwrap(project.sourceEditor.textView as? MarkdownSourceTextView)
                XCTAssertEqual(editor.collaborators.count, 2)
                if let path = ProcessInfo.processInfo.environment["REMILE_PEOPLE_CAPTURE"] {
                    for (suffix, view) in [("editor", host as NSView), ("list", panel as NSView)] {
                        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        let file = "\(theme.rawValue)-\(width)-\(suffix).png"
                        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path).appendingPathComponent(file))
                    }
                }
                session.clear()
                window.contentView = nil
                await project.liveWorkspace.stop()
            }
        }
    }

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
