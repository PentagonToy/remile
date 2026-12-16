import AppKit
import PDFKit
import XCTest
@testable import Remile

@MainActor final class PDFTabOpeningTests: XCTestCase {
    func testPreparedSessionsKeepPreviouslyStoredRecentProjects() {
        let store = UserDefaults.standard
        let keys = ["reader.recentDocuments", "reader.hiddenRecentDocuments", "reader.lastOpened"]
        let previous = keys.map { store.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) { if let value { store.set(value, forKey: key) } else { store.removeObject(forKey: key) } }
        }
        let project = "/tmp/remile-existing-project", markdown = "/tmp/remile-existing-note.md"
        store.set([project, markdown], forKey: keys[0])
        store.set([String](), forKey: keys[1])
        store.set([project: 10.0, markdown: 11.0], forKey: keys[2])
        let model = HomeModel()
        model.recordRecent(URL(fileURLWithPath: "/tmp/remile-new-document.pdf"))
        XCTAssertEqual(Array((store.stringArray(forKey: keys[0]) ?? []).prefix(3)), ["/tmp/remile-new-document.pdf", project, markdown])
        XCTAssertEqual(store.dictionary(forKey: keys[2])?[project] as? Double, 10)
    }
    func testFailedDocumentOpensKeepTheCurrentWriterVisible() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = HomeModel(index: LibraryIndex(location: root.appendingPathComponent("index.sqlite")),
                              overleaf: OverleafLibrary(directory: root.appendingPathComponent("overleaf")))
        model.newWriter()
        let current = try XCTUnwrap(model.writer)
        current.replaceBody(NSAttributedString(string: "Unsaved writing"))

        let invalid = [("docx", Data("Invalid document".utf8)), ("pdf", Data("Invalid PDF".utf8)), ("md", Data([0xff]))]
        for (extensionName, bytes) in invalid {
            let input = root.appendingPathComponent("corrupt." + extensionName)
            try bytes.write(to: input)
            model.open(input, inNewPDFTab: false)
            for _ in 0..<200 where model.opening {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertFalse(model.opening)
            XCTAssertNotNil(model.error)
            XCTAssertTrue(model.writer === current)
            XCTAssertTrue(model.showsEditor)
            XCTAssertEqual(current.storage.string, "Unsaved writing")
            XCTAssertTrue(current.dirty)
        }
    }

    func testLibraryDocumentAndDraftKeepIndependentStateInTheSameWorkspace() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = HomeModel(index: LibraryIndex(location: root.appendingPathComponent("index.sqlite")),
                              overleaf: OverleafLibrary(directory: root.appendingPathComponent("overleaf")))
        let note = root.appendingPathComponent("Notes.md")
        try Data("# Library notes".utf8).write(to: note)
        model.newMarkdown()
        model.reader.document.content = .markdown("Unfinished draft")
        XCTAssertTrue(model.showsEditor)
        let draft = model.reader.identity

        model.returnFromEditor()
        XCTAssertEqual(model.page, .home)
        XCTAssertFalse(model.showsEditor)
        model.showWorkspace(.search)
        model.openLibraryDocument(note, from: .search)
        for _ in 0..<100 where model.openingLibraryDocument { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.showsLibraryDocument)
        XCTAssertEqual(model.libraryReader.url, note)
        XCTAssertTrue(model.foregroundReader === model.libraryReader)
        let reading = model.libraryReader.identity
        XCTAssertEqual(model.automationDocuments.compactMap { $0["target"] as? String }, [draft.uuidString, reading.uuidString])

        model.resumeEditor()
        XCTAssertTrue(model.showsEditor)
        XCTAssertEqual(model.reader.identity, draft)
        XCTAssertEqual(model.reader.bytes, Data("Unfinished draft".utf8))
        let mailbox = root.appendingPathComponent("Automation")
        try FileManager.default.createDirectory(at: mailbox, withIntermediateDirectories: true)
        let bridge = Task { await EditorBridge.serve({ model }, directory: mailbox) }
        defer { bridge.cancel() }
        let request = EditorBridge.Request(operation: "read", target: reading)
        let response = mailbox.appendingPathComponent(request.id.uuidString + ".response.json")
        try JSONEncoder().encode(request).write(to: mailbox.appendingPathComponent(request.id.uuidString + ".request.json"), options: .atomic)
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: response.path) { try await Task.sleep(for: .milliseconds(10)) }
        let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: response)) as? [String: Any])
        XCTAssertEqual(reply["source"] as? String, "# Library notes")
        XCTAssertTrue(model.showsEditor)
        model.activateWorkspace(.search)
        XCTAssertTrue(model.showsLibraryDocument)
        XCTAssertEqual(model.libraryReader.identity, reading)
        XCTAssertTrue(model.containsAutomationTarget(reading))
        model.activateWorkspace(.search)
        XCTAssertFalse(model.showsLibraryDocument)
        model.resumeLibraryDocument()
        XCTAssertEqual(model.libraryReader.identity, reading)
        model.closeLibraryDocument()
        XCTAssertEqual(model.page, .search)
        XCTAssertNil(model.libraryReader.url)
        XCTAssertTrue(model.reader.dirty)
    }

    func testLibraryWorkspacesResumeTheirOwnDocumentsAndReuseOneReader() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = HomeModel(index: LibraryIndex(location: root.appendingPathComponent("index.sqlite")),
                              overleaf: OverleafLibrary(directory: root.appendingPathComponent("overleaf")))
        let pdf = PDFDocument()
        let image = NSImage(size: NSSize(width: 200, height: 240))
        image.lockFocus(); NSColor.white.setFill(); NSRect(origin: .zero, size: image.size).fill(); image.unlockFocus()
        pdf.insert(try XCTUnwrap(PDFPage(image: image)), at: 0)
        let paper = root.appendingPathComponent("Paper.pdf")
        try XCTUnwrap(pdf.dataRepresentation()).write(to: paper)
        let note = root.appendingPathComponent("Notes.md")
        try Data("# Library notes".utf8).write(to: note)
        func settle() async throws {
            for _ in 0..<100 where model.openingLibraryDocument { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(model.openingLibraryDocument)
        }

        model.newWriter()
        let writer = try XCTUnwrap(model.writer)
        writer.replaceBody(NSAttributedString(string: "Unfinished Writer document"))
        model.activateWorkspace(.reference)
        model.openReferencePDF(paper, page: 0)
        try await settle()
        XCTAssertTrue(model.showsLibraryDocument)
        let paperSession = model.libraryReader.identity
        let reader = model.libraryReader

        model.overleaf.browsing = true
        model.activateWorkspace(.reference)
        XCTAssertTrue(model.showsLibraryDocument)
        XCTAssertEqual(model.libraryReader.identity, paperSession)
        XCTAssertFalse(model.overleaf.browsing)
        XCTAssertFalse(model.openingLibraryDocument)

        model.activateWorkspace(.search)
        model.openLibraryDocument(note, from: .search)
        try await settle()
        XCTAssertTrue(model.showsLibraryDocument)
        XCTAssertEqual(model.libraryReader.url, note)
        XCTAssertTrue(model.libraryReader === reader)
        XCTAssertFalse(model.containsAutomationTarget(paperSession))

        model.activateWorkspace(.reference)
        model.activateWorkspace(.home)
        await Task.yield()
        XCTAssertEqual(model.page, .home)
        XCTAssertEqual(model.libraryReader.url, note)
        XCTAssertFalse(model.openingLibraryDocument)

        model.activateWorkspace(.reference)
        try await settle()
        XCTAssertTrue(model.showsLibraryDocument)
        XCTAssertEqual(model.libraryReader.url, paper)
        XCTAssertTrue(model.libraryReader === reader)
        model.activateWorkspace(.reference)
        XCTAssertFalse(model.showsLibraryDocument)
        XCTAssertEqual(model.page, .reference)

        model.activateWorkspace(.search)
        try await settle()
        XCTAssertTrue(model.showsLibraryDocument)
        XCTAssertEqual(model.libraryReader.url, note)
        model.activateWorkspace(.reference)
        XCTAssertFalse(model.showsLibraryDocument)
        XCTAssertEqual(model.page, .reference)

        model.resumeEditor()
        XCTAssertTrue(model.showsEditor)
        XCTAssertTrue(model.writer === writer)
        XCTAssertTrue(writer.dirty)
    }

    func testBrowsingKeepsTeXAndWriterAvailableToAutomation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("Original".utf8).write(to: root.appendingPathComponent("main.tex"))
        let model = HomeModel(index: LibraryIndex(location: root.appendingPathComponent("index.sqlite")),
                              overleaf: OverleafLibrary(directory: root.appendingPathComponent("overleaf")))
        model.newWriter()
        let writer = try XCTUnwrap(model.writer)
        model.showWorkspace(.reference)
        XCTAssertFalse(model.showsEditor)
        XCTAssertEqual(model.automationTarget, writer.identity)
        model.resumeEditor()
        XCTAssertTrue(model.showsEditor)
        XCTAssertTrue(model.writer === writer)
        XCTAssertTrue(model.closeWriter())

        let project = try TeXProject(root, historyEnabled: false)
        model.texProject = project
        model.resumeEditor()
        project.updateBuffer("main.tex", to: "Unfinished LaTeX")
        model.overleaf.browsing = true
        XCTAssertFalse(model.showsEditor)
        XCTAssertEqual(model.automationTarget, project.identity)
        model.showWorkspace(.search)
        model.resumeEditor()
        XCTAssertTrue(model.showsEditor)
        XCTAssertTrue(model.texProject === project)
        XCTAssertEqual(project.buffers["main.tex"], "Unfinished LaTeX")
    }

    func testOverleafNavigationResumesTheEditorAfterReference() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "remile.overleaf-navigation." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        defaults.set(OverleafConnectionNotice.version, forKey: OverleafConnectionNotice.key)
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24),
                                            name: "Manuscript", account: "Research", branch: "main")
        let root = OverleafLibrary.projectRoot(connection, directory: directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode([connection]).write(to: directory.appendingPathComponent("projects.json"))
        try Data("Original".utf8).write(to: root.appendingPathComponent("main.tex"))
        try Data("Section".utf8).write(to: root.appendingPathComponent("section.tex"))

        let library = OverleafLibrary(directory: directory, connectionNoticeDefaults: defaults,
                                      networkAccess: NetworkAccessGate(defaults: defaults))
        let model = HomeModel(index: LibraryIndex(location: directory.appendingPathComponent("index.sqlite")), overleaf: library)
        model.showOverleaf()
        XCTAssertTrue(library.browsing)
        let project = try TeXProject(root, historyEnabled: false)
        model.texProject = project
        model.resumeEditor()
        project.visit(file: "section.tex")
        project.updateBuffer("section.tex", to: "Unfinished section")

        model.showWorkspace(.reference)
        XCTAssertEqual(model.page, .reference)
        XCTAssertFalse(model.showsEditor)
        model.showOverleaf()
        XCTAssertTrue(model.showsEditor)
        XCTAssertFalse(library.browsing)
        XCTAssertTrue(model.texProject === project)
        XCTAssertEqual(project.selected, "section.tex")
        XCTAssertEqual(project.buffers["section.tex"], "Unfinished section")

        model.returnFromEditor()
        XCTAssertTrue(library.browsing)
        XCTAssertFalse(model.showsEditor)
        model.showOverleaf()
        XCTAssertTrue(library.browsing)
        XCTAssertTrue(model.texProject === project)
    }

    func testReferenceDestinationIsReadyBeforeOverleafCloses() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = HomeModel(index: LibraryIndex(location: root.appendingPathComponent("index.sqlite")),
                              overleaf: OverleafLibrary(directory: root.appendingPathComponent("overleaf")))
        defer { try? FileManager.default.removeItem(at: root) }
        model.overleaf.browsing = true
        var destinationAtExit: HomeModel.Page?
        let observation = model.overleaf.$browsing.dropFirst().sink { browsing in
            if !browsing { destinationAtExit = model.page }
        }

        model.showWorkspace(.reference)

        XCTAssertEqual(destinationAtExit, .reference)
        XCTAssertEqual(model.page, .reference)
        XCTAssertFalse(model.overleaf.browsing)
        withExtendedLifetime(observation) {}
    }

    func testNewTabHasItsDocumentBeforeTheWindowIsRegistered() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = NSImage(size: NSSize(width: 200, height: 240))
        image.lockFocus(); NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 200, height: 240).fill(); image.unlockFocus()
        let pdf = PDFDocument(); pdf.insert(try XCTUnwrap(PDFPage(image: image)), at: 0)
        let data = try XCTUnwrap(pdf.dataRepresentation())
        let firstURL = root.appendingPathComponent("first.pdf"), secondURL = root.appendingPathComponent("second.pdf")
        try data.write(to: firstURL); try data.write(to: secondURL)
        let windows = RemileWindows()
        let first = HomeModel()
        try first.reader.open(firstURL, data: data, recordRecent: false)
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        windows.register(first, window: parent)
        var created: HomeModel?
        var count = 0
        var child: NSWindow?
        windows.createWindow = {
            count += 1
            let model = windows.makeHome(recordRecent: false)
            XCTAssertEqual(model.reader.url, secondURL, "No empty Home state may be shown in the new tab")
            XCTAssertFalse(model.opening)
            XCTAssertTrue(windows.openPDFTab(secondURL, from: first), "A prepared tab is already in flight")
            let window = NSWindow(contentRect: parent.frame, styleMask: [.titled], backing: .buffered, defer: false)
            created = model; child = window; windows.register(model, window: window)
        }
        defer {
            windows.createWindow = nil
            if let child { windows.remove(child); child.orderOut(nil) }
            windows.remove(parent); parent.orderOut(nil)
        }
        XCTAssertTrue(windows.openPDFTab(secondURL, from: first))
        XCTAssertTrue(windows.openPDFTab(secondURL, from: first))
        XCTAssertEqual(first.reader.url, firstURL)
        for _ in 0..<100 where created == nil { try await Task.sleep(for: .milliseconds(20)) }
        let second = try XCTUnwrap(created)
        XCTAssertEqual(second.reader.url, secondURL)
        XCTAssertEqual(windows.documentTabs(for: second.reader).count, 2)
        XCTAssertTrue(windows.active === second)
        XCTAssertFalse(first.reader.pdfTabVisible)
        XCTAssertTrue(second.reader.pdfTabVisible)
        windows.selectDocumentTab(ObjectIdentifier(parent))
        XCTAssertTrue(first.reader.pdfTabVisible)
        XCTAssertFalse(second.reader.pdfTabVisible)
        XCTAssertEqual(count, 1)
        XCTAssertTrue(second.index === windows.makeHome(recordRecent: false).index)
    }
}
