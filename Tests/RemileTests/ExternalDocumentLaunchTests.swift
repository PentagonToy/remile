import XCTest
import AppKit
@testable import Remile

final class ExternalDocumentLaunchTests: XCTestCase {
    @MainActor func testWindowAttachmentIsReportedAfterConstruction() {
        _ = NSApplication.shared
        let view = WindowCloseGuard.AttachmentView()
        var attached: NSWindow?
        view.attached = { attached = $0 }
        XCTAssertNil(attached)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = view
        XCTAssertTrue(attached === window)
        window.contentView = nil
        attached = nil
        window.contentView = view
        XCTAssertTrue(attached === window, "Moving back to a window must retry registration")
        window.contentView = nil
    }
    @MainActor func testOrdinaryActionsWaitForTheirWindow() {
        _ = NSApplication.shared
        let windows = RemileWindows()
        var calls = 0
        windows.perform { _ in calls += 1 }
        let home = windows.makeHome(recordRecent: false)
        XCTAssertEqual(calls, 0)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        windows.register(home, window: window)
        XCTAssertEqual(calls, 1)
    }
    @MainActor func testQueuedExternalOpenIsAppliedBeforeWindowRegistration() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("README.md")
        let windows = RemileWindows()
        windows.openExternalDocument(file)
        let home = windows.makeHome(recordRecent: false)
        XCTAssertTrue(home.opening, "The initial surface must show opening, not Home")
        for _ in 0..<100 where home.opening { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(home.error, "A missing file must finish through the normal error path")
        let another = windows.makeHome(recordRecent: false)
        XCTAssertNil(another.reader.url, "Consume the launch request exactly once")
    }

    @MainActor func testExternalDocumentsKeepTheManuscriptOpenAndReuseTheirOwnWindow() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("main.tex")
        try "\\documentclass{article}\n\\begin{document}\nOriginal.\n\\end{document}\n".write(to: source, atomically: true, encoding: .utf8)
        let second = directory.appendingPathComponent("section.tex")
        try "Discussion.".write(to: second, atomically: true, encoding: .utf8)
        let note = directory.appendingPathComponent("Note.md")
        try "Notes".write(to: note, atomically: true, encoding: .utf8)

        let windows = RemileWindows()
        let manuscript = windows.makeHome(recordRecent: false)
        let project = try TeXProject(directory)
        project.updateBuffer("main.tex", to: "Unsaved manuscript")
        manuscript.texProject = project
        manuscript.resumeEditor()
        let manuscriptWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        let noteWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        defer { noteWindow.orderOut(nil); manuscriptWindow.orderOut(nil) }
        windows.register(manuscript, window: manuscriptWindow)
        var requests: [URL] = []
        windows.bindOpeningWindows(home: { XCTFail("Expected a document window") }, document: { requests.append($0) })

        windows.openExternalDocument(note)
        windows.openExternalDocument(note)
        XCTAssertEqual(requests.map(\.path), [note.resolvingSymlinksInPath().path])
        let reader = windows.makeHome(externalDocument: try XCTUnwrap(requests.first), recordRecent: false)
        windows.register(reader, window: noteWindow)
        for _ in 0..<100 where reader.opening { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(reader.closesWithDocument)
        XCTAssertEqual(reader.reader.url?.path, requests.first?.path)
        XCTAssertTrue(manuscript.texProject === project)
        XCTAssertEqual(project.buffers["main.tex"], "Unsaved manuscript")

        windows.openExternalDocument(note)
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(windows.active === reader)
        windows.openExternalDocument(second)
        XCTAssertEqual(project.selected, "section.tex")
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(windows.active === manuscript)
    }

    @MainActor func testNamedMarkdownAutosaveKeepsEditsWhenTheFileChangesOnDisk() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Note.md")
        let bom = Data([0xef, 0xbb, 0xbf])
        try (bom + Data("Original".utf8)).write(to: file)
        let session = ReadingSession(autosavesText: true)
        try session.open(file, recordRecent: false)
        XCTAssertFalse(session.dirty)
        session.document.content = .markdown("Saved automatically")
        for _ in 0..<60 where session.dirty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(try Data(contentsOf: file), bom + Data("Saved automatically".utf8))
        XCTAssertFalse(session.dirty)

        let externalEditor = try FileHandle(forWritingTo: file)
        try externalEditor.truncate(atOffset: 0)
        try externalEditor.write(contentsOf: Data("Other editor".utf8))
        try externalEditor.close()
        session.document.content = .markdown("Keep my changes")
        for _ in 0..<60 where session.textSaveError == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Other editor")
        XCTAssertEqual(session.bytes, bom + Data("Keep my changes".utf8))
        XCTAssertTrue(session.dirty)
        XCTAssertNotNil(session.textSaveError)
    }

    @MainActor func testLocalLaTeXAutosaveWritesTheSourceWithoutClosingItsProject() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("main.tex")
        let original = "\\documentclass{article}\n\\begin{document}\nOriginal.\n\\end{document}\n"
        try original.write(to: file, atomically: true, encoding: .utf8)
        let project = try TeXProject(directory, historyEnabled: false, autosavesSource: true)
        let edited = original.replacingOccurrences(of: "Original", with: "Saved automatically")
        project.updateBuffer("main.tex", to: edited)
        for _ in 0..<60 where project.dirty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), edited)
        XCTAssertFalse(project.dirty)
        XCTAssertEqual(project.openFiles, ["main.tex"])

        try original.write(to: file, atomically: true, encoding: .utf8)
        project.updateBuffer("main.tex", to: edited + "% Another change\n")
        for _ in 0..<60 where project.sourceSaveError == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(project.sourceSaveError)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), original)
        XCTAssertTrue(project.dirty)
        XCTAssertFalse(project.save())
        XCTAssertTrue(project.message?.contains("changed outside remile") == true)
    }
}
