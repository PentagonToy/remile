import XCTest
import SwiftUI
@testable import Remile

@MainActor final class TeXFileTabTests: XCTestCase {
    func testFileTreeSnapshotKeepsEmptyFoldersAndSkipsLinksAndHiddenFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folders = root.appendingPathComponent("Figures/Empty")
        try FileManager.default.createDirectory(at: folders, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "Main".write(to: root.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try "Figure".write(to: root.appendingPathComponent("Figures/panel.pdf"), atomically: true, encoding: .utf8)
        try "Hidden".write(to: root.appendingPathComponent(".hidden.tex"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Alias"), withDestinationURL: folders.deletingLastPathComponent())
        let snapshot = try TeXFileSystem.snapshot(root)
        XCTAssertEqual(snapshot.paths, ["Figures/panel.pdf", "main.tex"])
        XCTAssertEqual(snapshot.folders, ["Figures", "Figures/Empty"])
        XCTAssertEqual(try TeXFileSystem.paths(root), snapshot.paths)
        XCTAssertEqual(try TeXFileSystem.folders(root), snapshot.folders)
    }

    func testTabStripLightDarkAndNarrowCaptures() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for file in ["main.tex", "method-with-a-long-file-name.tex", "references.bib"] {
            try "\\documentclass{article}\n\\begin{document}Text\\end{document}".write(to: root.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        let project = try TeXProject(root, historyEnabled: false)
        project.selected = "references.bib"; project.selected = "method-with-a-long-file-name.tex"
        for dark in [false, true] {
            for width in [560.0, 1200.0] {
                let host = NSHostingView(rootView: TeXFileTabs(project: project, showFiles: {}).environment(\.colorScheme, dark ? .dark : .light))
                host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                host.frame = NSRect(x: 0, y: 0, width: width, height: 39)
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                if let directory = ProcessInfo.processInfo.environment["REMILE_SOURCE_TAB_CAPTURE"] {
                    let name = "source-tabs-\(dark ? "dark" : "light")-\(Int(width)).png"
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
                }
            }
        }
    }
    func testRenameEditsNestedRowAndDoesNotOpenFolder() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let figures = root.appendingPathComponent("Figures")
        try FileManager.default.createDirectory(at: figures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "Main".write(to: root.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try "Figure".write(to: figures.appendingPathComponent("before.svg"), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        let frame = NSRect(x: 0, y: 0, width: 230, height: 520)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: TeXProjectSidebar(project: project))
        window.contentView = host
        host.frame = frame
        host.layoutSubtreeIfNeeded()

        func findOutline(_ view: NSView) -> NSOutlineView? {
            (view as? NSOutlineView) ?? view.subviews.lazy.compactMap(findOutline).first
        }
        let outline = try XCTUnwrap(findOutline(host))
        func row(_ path: String) -> Int? {
            (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? TeXFileTree.Node)?.file == path }
        }
        func field(_ path: String) -> NSTextField? {
            guard let row = row(path) else { return nil }
            return (outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField
        }
        func startRename(_ path: String) async throws -> NSTextField {
            project.newItemDraft = .init(kind: .rename(path))
            for _ in 0..<40 {
                if let field = field(path), field.currentEditor() != nil { return field }
                try await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
            }
            return try XCTUnwrap(nil, "Expected the name field at \(path) to have focus.")
        }
        let folderRow = try XCTUnwrap(row("Figures"))
        outline.selectRowIndexes(IndexSet(integer: folderRow), byExtendingSelection: false)
        XCTAssertEqual(project.openFiles, ["main.tex"])
        XCTAssertEqual(project.selected, "main.tex")

        let name = try await startRename("Figures/before.svg")
        let editor = try XCTUnwrap(name.currentEditor() as? NSTextView)
        let delegate = try XCTUnwrap(name.delegate as? TeXFileTree.Coordinator)
        XCTAssertEqual(editor.string, "before.svg")
        XCTAssertEqual((editor.string as NSString).substring(with: editor.selectedRange()), "before")
        XCTAssertEqual(outline.level(forRow: try XCTUnwrap(row("Figures/before.svg"))), 1)
        XCTAssertEqual(row("Figures"), folderRow)
        if let directory = ProcessInfo.processInfo.environment["REMILE_SOURCE_TAB_CAPTURE"] {
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: directory).appendingPathComponent("inline-file-rename.png"))
        }

        editor.replaceCharacters(in: editor.selectedRange(), with: "after")
        XCTAssertEqual(editor.string, "after.svg")
        XCTAssertTrue(delegate.control(name, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertTrue(FileManager.default.fileExists(atPath: figures.appendingPathComponent("after.svg").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: figures.appendingPathComponent("before.svg").path))
        XCTAssertEqual(project.openFiles, ["main.tex"])
        XCTAssertNil(project.newItemDraft)

        let folder = try await startRename("Figures")
        let folderEditor = try XCTUnwrap(folder.currentEditor() as? NSTextView)
        XCTAssertEqual((folderEditor.string as NSString).substring(with: folderEditor.selectedRange()), "Figures")
        folderEditor.string = "Artwork"
        XCTAssertTrue(delegate.control(folder, textView: folderEditor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(project.treeFolders, ["Figures"])
        XCTAssertEqual(project.selected, "main.tex")
        XCTAssertNil(project.newItemDraft)

        let folderToRename = try await startRename("Figures")
        let editorToCommit = try XCTUnwrap(folderToRename.currentEditor() as? NSTextView)
        editorToCommit.string = "Artwork"
        XCTAssertTrue(window.makeFirstResponder(outline))
        XCTAssertEqual(project.treeFolders, ["Artwork"])
        let renamedRow = try XCTUnwrap(row("Artwork/after.svg"))
        outline.selectRowIndexes(IndexSet(integer: renamedRow), byExtendingSelection: false)
        XCTAssertEqual(project.openFiles, ["main.tex"], "Selecting alone must not open another tab.")
        let coordinator = try XCTUnwrap(outline.delegate as? TeXFileTree.Coordinator)
        coordinator.activateSelection()
        XCTAssertEqual(project.selected, "Artwork/after.svg")
        XCTAssertEqual(project.openFiles, ["main.tex", "Artwork/after.svg"])
    }

    func testOutlineUpdatesEditedIncludesAndResolvesPreviouslyCachedPaths() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let chapter = root.appendingPathComponent("chapters")
        try FileManager.default.createDirectory(at: chapter, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "\\documentclass{article}\n\\input{chapters/one}\n\\section{End}\n".write(
            to: root.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try "\\section{Chapter}\n\\input{detail}\n".write(to: chapter.appendingPathComponent("one.tex"), atomically: true, encoding: .utf8)
        try #"\subsection{Nested}"#.write(to: chapter.appendingPathComponent("detail.tex"), atomically: true, encoding: .utf8)
        try #"\subsection{Unlinked notes}"#.write(
            to: root.appendingPathComponent("notes.tex"), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        defer { project.stop() }
        XCTAssertEqual(project.outline.map(\.title), ["Chapter", "Nested", "End"])

        func check(_ expected: [String]) async throws {
            for _ in 0..<50 {
                if project.outline.map(\.title) == expected { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(project.outline.map(\.title), expected)
        }
        project.selected = "chapters/one.tex"
        try await check(["Chapter"])
        project.selected = "notes.tex"
        try await check(["Unlinked notes"])
        project.selected = "main.tex"
        try await check(["Chapter", "Nested", "End"])
        project.updateBuffer("chapters/detail.tex", to: #"\subsection{Edited nested}"#)
        try await check(["Chapter", "Edited nested", "End"])
        project.updateBuffer("detail.tex", to: #"\subsection{Root detail}"#)
        try await check(["Chapter", "Root detail", "End"])
        project.updateBuffer("detail.tex", to: nil)
        try await check(["Chapter", "Edited nested", "End"])
        project.updateBuffer("chapters/one.tex", to: "\\section{Changed chapter}\n% \\input{detail}\n")
        try await check(["Changed chapter", "End"])
    }

    func testOutlineCollapseKeepsSiblingsAndDistinctRepeatedHeadings() {
        let source = #"""
        \section{Methods}
        \subsection{Setup}
        \subsubsection{Inputs}
        \subsection{Validation}
        \section{Methods}
        \subsection{Second setup}
        """#
        let headings = TeXOutlineItem.parse(source, file: "methods.tex")
        let rows = TeXOutlineItem.rows(headings, collapsed: [])
        XCTAssertEqual(rows.map(\.depth), [0, 1, 2, 1, 0, 1])
        XCTAssertEqual(rows.map(\.hasChildren), [true, true, false, false, true, false])
        let first = rows[0].id
        let collapsed = TeXOutlineItem.rows(headings, collapsed: [first])
        XCTAssertEqual(collapsed.map { $0.heading.title }, ["Methods", "Methods", "Second setup"])
        let shifted = TeXOutlineItem.parse("\n" + source, file: "methods.tex")
        XCTAssertEqual(TeXOutlineItem.rows(shifted, collapsed: [first]).map(\.id), collapsed.map(\.id))
    }

    func testOutlineSelectionAndFileContextMenu() throws {
        final class ClickedOutline: NSOutlineView {
            var rowToClick = -1
            override var clickedRow: Int { rowToClick }
        }

        let app = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["main.tex", "methods.tex"] {
            try "Source".write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let project = try TeXProject(root, historyEnabled: false)
        let outline = ClickedOutline()
        outline.allowsMultipleSelection = true
        let column = NSTableColumn(identifier: .init("files"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column

        let coordinator = TeXFileTree.Coordinator(project, showCollections: false, filter: "")
        outline.dataSource = coordinator
        outline.delegate = coordinator
        coordinator.outline = outline
        coordinator.reload()

        func click(_ file: String, modifiers: NSEvent.ModifierFlags = [], extending: Bool = false) throws {
            let row = try XCTUnwrap((0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? TeXFileTree.Node)?.file == file })
            outline.rowToClick = row
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: extending)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: modifiers,
                                                       timestamp: 0, windowNumber: 0, context: nil,
                                                       eventNumber: 0, clickCount: 1, pressure: 0))
            app.postEvent(event, atStart: true)
            let delivered = try XCTUnwrap(app.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true))
            XCTAssertEqual(delivered.modifierFlags.intersection([.command, .shift]), modifiers)
            coordinator.openClickedFile(outline)
        }

        try click("methods.tex")
        XCTAssertEqual(project.selected, "methods.tex")
        XCTAssertEqual(project.openFiles, ["main.tex", "methods.tex"])
        try click("main.tex", modifiers: .command, extending: true)
        XCTAssertEqual(outline.selectedRowIndexes.count, 2)
        XCTAssertEqual(project.selected, "methods.tex")
        let draggedRow = try XCTUnwrap(outline.item(atRow: outline.selectedRow))
        let item = try XCTUnwrap(coordinator.outlineView(outline, pasteboardWriterForItem: draggedRow) as? NSPasteboardItem)
        let payload = try XCTUnwrap(item.data(forType: TeXFileTree.Coordinator.type))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        XCTAssertEqual(Set(try XCTUnwrap(fields["files"] as? [String])), ["main.tex", "methods.tex"])

        project.collections = [.init(name: "Manuscript")]
        coordinator.reload()
        outline.rowToClick = try XCTUnwrap((0..<outline.numberOfRows).first {
            (outline.item(atRow: $0) as? TeXFileTree.Node)?.file == "methods.tex"
        })
        let menu = NSMenu()
        defer { coordinator.menuDidClose(menu) }
        coordinator.menuNeedsUpdate(menu)
        XCTAssertEqual(menu.items.map { $0.isSeparatorItem ? "|" : $0.title }, [
            "Rename", "Copy path", "Download…", "|", "Set as main document", "|",
            "Duplicate", "Move to collection", "|", "Move to Trash"
        ])
        let makeMain = try XCTUnwrap(menu.item(withTitle: "Set as main document"))
        XCTAssertTrue(app.sendAction(try XCTUnwrap(makeMain.action), to: makeMain.target, from: makeMain))
        XCTAssertEqual(project.main, "methods.tex")
        coordinator.menuDidClose(menu)
        coordinator.menuNeedsUpdate(menu)
        XCTAssertEqual(menu.items.map { $0.isSeparatorItem ? "|" : $0.title }, [
            "Rename", "Copy path", "Download…", "|", "Duplicate", "Move to collection"
        ])
    }

    func testCollectionMenuCreatesAndOpensAGroupedProjectFile() async throws {
        final class ClickedOutline: NSOutlineView {
            var rowToClick = -1
            override var clickedRow: Int { rowToClick }
        }

        let app = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: TeXCollections.location(root))
        }
        try "Main".write(to: root.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        let group = TeXCollections.Group(name: "Figures")
        project.collections = [group]
        let outline = ClickedOutline()
        let column = NSTableColumn(identifier: .init("files"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        let coordinator = TeXFileTree.Coordinator(project, showCollections: true, filter: "")
        outline.dataSource = coordinator
        outline.delegate = coordinator
        coordinator.outline = outline
        coordinator.reload()
        outline.rowToClick = try XCTUnwrap((0..<outline.numberOfRows).first {
            (outline.item(atRow: $0) as? TeXFileTree.Node)?.group == group.id
        })

        let menu = NSMenu()
        defer { coordinator.menuDidClose(menu) }
        coordinator.menuNeedsUpdate(menu)
        let newFile = try XCTUnwrap(menu.item(withTitle: "New file"))
        XCTAssertTrue(app.sendAction(try XCTUnwrap(newFile.action), to: newFile.target, from: newFile))
        for _ in 0..<50 where project.newItemDraft == nil { try await Task.sleep(for: .milliseconds(5)) }
        guard case .file("", group.id)? = project.newItemDraft?.kind else {
            return XCTFail("The create-file action should retain its collection.")
        }
        XCTAssertFalse(project.finishNewItem("main.tex"))
        XCTAssertTrue(project.finishNewItem("caption.tex"))
        XCTAssertEqual(project.selected, "caption.tex")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("caption.tex").path))
        XCTAssertEqual(TeXCollections.read(root).first?.paths, ["caption.tex"])
    }

    func testNewFileDraftAppearsInsideItsFolderOrCollection() {
        let files = ["main.tex", "sections/methods.tex"]
        let group = TeXCollections.Group(name: "Figures")
        let folderDraft = TeXProject.NewItemDraft(kind: .file("sections", collection: nil))
        let folderRoots = TeXFileTree.Coordinator.makeRoots(files: files, folders: [], collections: [],
                                                          filter: "methods", creation: folderDraft)
        XCTAssertEqual(folderRoots.first?.file, "sections")
        XCTAssertEqual(folderRoots.first?.children.first?.creation?.id, folderDraft.id)
        XCTAssertEqual(folderRoots.first?.children.last?.file, "sections/methods.tex")

        let groupDraft = TeXProject.NewItemDraft(kind: .file("", collection: group.id))
        let groupRoots = TeXFileTree.Coordinator.makeRoots(files: files, folders: [], collections: [group],
                                                         filter: "methods", creation: groupDraft)
        XCTAssertEqual(groupRoots.first?.group, group.id)
        XCTAssertEqual(groupRoots.first?.children.first?.creation?.id, groupDraft.id)
        XCTAssertTrue(groupRoots.allSatisfy { $0.creation == nil })

        let rootDraft = TeXProject.NewItemDraft(kind: .file("", collection: nil))
        let roots = TeXFileTree.Coordinator.makeRoots(files: files, folders: [], collections: [],
                                                    filter: "", creation: rootDraft)
        XCTAssertEqual(roots.first?.creation?.id, rootDraft.id)
    }

    @MainActor func testFileFilterKeepsAncestorsAndCollectionMembership() {
        let files = ["main.tex", "sections/Methods.tex", "sections/Results.tex"]
        let group = TeXCollections.Group(name: "Manuscript", paths: ["sections/Methods.tex"])
        let physical = TeXFileTree.Coordinator.makeRoots(files: files, folders: [], collections: [], filter: "methods")
        XCTAssertEqual(physical.map(\.file), ["sections"])
        XCTAssertEqual(physical.first?.children.map(\.file), ["sections/Methods.tex"])
        let collections = TeXFileTree.Coordinator.makeRoots(files: files, folders: [], collections: [group], filter: "methods")
        XCTAssertEqual(collections.map(\.group), [group.id])
        XCTAssertEqual(collections.first?.children.map(\.file), ["sections/Methods.tex"])
    }

    func testFileTreeOrdersFoldersAndKeepsEmptyAndInferredDirectories() {
        let roots = TeXFileNode.tree(
            ["figures/panel10.pdf", "figures/panel2.pdf", "main.tex", "figures/panel2.pdf", "a|b.tex"],
            folders: ["notes", "figures/empty"]
        )
        XCTAssertEqual(roots.map(\.path), ["figures", "notes", "a|b.tex", "main.tex"])
        XCTAssertEqual(roots[0].children?.map(\.path), ["figures/empty", "figures/panel2.pdf", "figures/panel10.pdf"])
        XCTAssertEqual(roots[0].children?.first?.children?.count, 0)
        XCTAssertEqual(roots[1].children?.count, 0)
        XCTAssertNil(roots[2].children)
    }

    func testFileTreeUsesDistinctPDFAndGraphicSymbols() {
        for ext in ["eps", "svg", "jpeg", "PNG", "gif", "tiff"] {
            XCTAssertEqual(TeXFileTree.Coordinator.fileSymbol(for: ext), "photo")
        }
        XCTAssertEqual(TeXFileTree.Coordinator.fileSymbol(for: "PDF"), "doc.richtext")
    }

    func testCLIFileEditsKeepTabsAndActiveSelection() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let source = root.appendingPathComponent("project")
        let mailbox = root.appendingPathComponent("Library/Application Support/local.remile.app/Automation")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mailbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let main = "\\documentclass{article}\n\\begin{document}\nIntroduction\nKeep the cursor within this sentence.\n\\end{document}\n"
        let section = "A project section.\n"
        try main.write(to: source.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try section.write(to: source.appendingPathComponent("section.tex"), atomically: true, encoding: .utf8)
        let project = try TeXProject(source, historyEnabled: true)
        let home = HomeModel(index: LibraryIndex(location: root.appendingPathComponent("index.sqlite")),
                             overleaf: OverleafLibrary(directory: root.appendingPathComponent("overleaf")))
        home.texProject = project
        let frame = NSRect(x: 0, y: 0, width: 1200, height: 600)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: TeXWorkspace(project: project, close: {}))
        window.contentView = host
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        defer { window.contentView = nil }
        let editor = try XCTUnwrap(project.sourceEditor.textView)
        XCTAssertNotNil(project.editSource)
        XCTAssertEqual(project.selected, "main.tex")
        let selection = (main as NSString).range(of: "cursor")
        editor.setSelectedRange(selection)

        let service = Task { @MainActor in await EditorBridge.serve({ home }, directory: mailbox) }
        defer { service.cancel() }
        func call(_ request: EditorBridge.Request) async throws -> [String: Any] {
            let requestURL = mailbox.appendingPathComponent(request.id.uuidString + ".request.json")
            let replyURL = mailbox.appendingPathComponent(request.id.uuidString + ".response.json")
            try JSONEncoder().encode(request).write(to: requestURL, options: .atomic)
            for _ in 0..<200 where !FileManager.default.fileExists(atPath: replyURL.path) {
                try await Task.sleep(for: .milliseconds(10))
            }
            let reply = try JSONSerialization.jsonObject(with: Data(contentsOf: replyURL))
            return try XCTUnwrap(reply as? [String: Any])
        }

        let executable = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("Remile")
        func cli(_ arguments: [String], status: Int32 = 0) async throws -> [String: Any] {
            let result = try await Task.detached {
                let child = Process()
                child.executableURL = executable
                child.arguments = ["--cli"] + arguments
                var env = ProcessInfo.processInfo.environment
                env["CFFIXED_USER_HOME"] = root.path
                child.environment = env
                let output = Pipe()
                child.standardOutput = output
                try child.run()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                child.waitUntilExit()
                return (child.terminationStatus, data)
            }.value
            XCTAssertEqual(result.0, status, arguments.joined(separator: " "))
            let output = try JSONSerialization.jsonObject(with: result.1)
            return try XCTUnwrap(output as? [String: Any])
        }

        let overview = try await cli(["help"])
        let commands = try XCTUnwrap(overview["commands"] as? [String])
        XCTAssertEqual(Set(commands.compactMap { $0.split(separator: " ").first.map(String.init) }), EditorCLIArguments.commands)
        let help = try await cli(["reference", "detach", "--help", "--json"])
        XCTAssertEqual(help["commands"] as? [String], ["reference detach"])
        XCTAssertEqual(help["options"] as? [String], ["--attachment", "--expected-revision", "--id", "--json"])

        let denied = try await call(.init(operation: "open", file: source.path))
        XCTAssertEqual(denied["ok"] as? Bool, false)
        XCTAssertTrue(home.texProject === project)

        let read = try await call(.init(operation: "read", file: "section.tex"))
        let withNote = section + "% TODO author note\n"
        let replaced = try await call(.init(operation: "replace", file: "section.tex", source: withNote,
                                            expectedSHA256: try XCTUnwrap(read["sha256"] as? String)))
        XCTAssertEqual(replaced["ok"] as? Bool, true)
        XCTAssertEqual(project.buffers["section.tex"], withNote)
        let undo = try XCTUnwrap(editor.undoManager)
        undo.undo()
        XCTAssertEqual(project.buffers["section.tex"], section)
        undo.redo()
        XCTAssertEqual(project.buffers["section.tex"], withNote)

        let transformed = try await call(.init(operation: "transform", file: "section.tex",
                                               expectedSHA256: EditorBridge.digest(withNote), action: "strip-notes", apply: true))
        XCTAssertEqual(transformed["ok"] as? Bool, true)
        XCTAssertEqual(project.buffers["section.tex"], section)
        XCTAssertEqual(project.openFiles, ["main.tex"])
        XCTAssertEqual(project.selected, "main.tex")
        XCTAssertTrue(project.backFiles.isEmpty)
        XCTAssertEqual(editor.selectedRange(), selection)

        let prefix = "% Added line.\n"
        let active = try await call(.init(operation: "replace", file: "main.tex", source: prefix + main, expectedSHA256: EditorBridge.digest(main)))
        XCTAssertEqual(active["ok"] as? Bool, true)
        XCTAssertEqual(project.buffers["main.tex"], prefix + main)
        XCTAssertEqual((editor.string as NSString).substring(with: editor.selectedRange()), "cursor")
        XCTAssertEqual(project.openFiles, ["main.tex"])

        let checked = EditorBridge.digest(prefix + main)
        var edit = EditorBridge.Request(operation: "edit", target: project.identity, file: "main.tex",
                                        source: "Changed introduction", expectedSHA256: EditorBridge.digest(main))
        edit.find = "Introduction"
        let stale = try await call(edit)
        XCTAssertEqual(stale["code"] as? String, "source_conflict")
        XCTAssertEqual(stale["currentSHA256"] as? String, checked)
        XCTAssertEqual(project.buffers["main.tex"], prefix + main)

        edit = .init(operation: "edit", target: project.identity, file: "main.tex",
                     source: "Changed introduction", expectedSHA256: checked, find: "Introduction")
        project.compiling = true
        let busy = try await call(edit)
        XCTAssertEqual(busy["code"] as? String, "compile_in_progress")
        project.compiling = false
        let command = ["edit", "--target", project.identity.uuidString, "--file", "main.tex",
                       "--find", "Introduction", "--replace", "Changed introduction", "--expected-sha256", checked]
        let preview = try await cli(command + ["--dry-run"])
        XCTAssertEqual(preview["dryRun"] as? Bool, true)
        XCTAssertEqual(preview["changed"] as? Bool, true)
        XCTAssertEqual(project.buffers["main.tex"], prefix + main)

        let applied = try await cli(command)
        XCTAssertEqual(applied["sha256"] as? String, preview["sha256"] as? String)
        XCTAssertEqual(project.buffers["main.tex"], prefix + main.replacingOccurrences(of: "Introduction", with: "Changed introduction"))
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("main.tex"), encoding: .utf8), main)
        XCTAssertEqual((editor.string as NSString).substring(with: editor.selectedRange()), "cursor")
        let saved = try await cli(["save", "--target", project.identity.uuidString])
        XCTAssertEqual(saved["ok"] as? Bool, true)
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("main.tex"), encoding: .utf8), project.buffers["main.tex"])
        if ProcessInfo.processInfo.environment["REMILE_CLI_PDF_SMOKE"] == "1" {
            let compilation = try await cli(["compile", "--target=" + project.identity.uuidString, "--wait"])
            XCTAssertEqual(compilation["ok"] as? Bool, true, project.log)
            XCTAssertEqual(compilation["compiling"] as? Bool, false)
            let pdf = try XCTUnwrap(compilation["pdf"] as? String)
            XCTAssertTrue(FileManager.default.fileExists(atPath: pdf))
            XCTAssertTrue(project.pdf?.string?.contains("Changed introduction") == true, project.log)
            let rendered = try await cli(["read", "--target=" + project.identity.uuidString, "--format=text", "--json"])
            XCTAssertTrue((rendered["text"] as? String)?.contains("Changed introduction") == true)
        }
        undo.undo()
        XCTAssertEqual(project.buffers["main.tex"], prefix + main)

        let missing = try await call(.init(operation: "edit", file: "missing.tex"))
        XCTAssertEqual(missing["code"] as? String, "file_not_found")
        let missingFolder = try await call(.init(operation: "create-file", file: "missing/extra.tex"))
        XCTAssertEqual(missingFolder["code"] as? String, "folder_not_found")

        let initial = "% Acronyms\n"
        let created = try await cli(["create-file", "--target", project.identity.uuidString, "--file", "acronym.tex", "--text", initial])
        XCTAssertEqual(created["saved"] as? Bool, true)
        XCTAssertEqual(created["sha256"] as? String, EditorBridge.digest(initial))
        let newSource = try await call(.init(operation: "read", file: "acronym.tex"))
        XCTAssertEqual(newSource["source"] as? String, initial)
        let duplicate = try await cli(["create-file", "--file", "acronym.tex", "--text", "Replacement"], status: 1)
        XCTAssertEqual(duplicate["code"] as? String, "file_exists")
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("acronym.tex"), encoding: .utf8), initial)
        XCTAssertEqual(project.openFiles, ["main.tex"])

        let selected = try await call(.init(operation: "select", file: "section.tex"))
        XCTAssertEqual(selected["ok"] as? Bool, true)
        XCTAssertEqual(project.openFiles, ["main.tex", "section.tex"])
        if ProcessInfo.processInfo.environment["REMILE_CLI_PDF_SMOKE"] == "1" {
            let hash = EditorBridge.digest(try XCTUnwrap(project.buffers["main.tex"]))
            let bad = try await cli(["edit", "--target=" + project.identity.uuidString, "--file=main.tex",
                                     "--find=Introduction", #"--replace=\remileUndefinedCommand"#, "--expected-sha256=" + hash])
            XCTAssertEqual(bad["ok"] as? Bool, true)
            let failed = try await cli(["compile", "--target", project.identity.uuidString, "--wait"], status: 1)
            XCTAssertEqual(failed["code"] as? String, "compile_failed")
            XCTAssertFalse((failed["diagnostics"] as? [[String: Any]] ?? []).isEmpty)
        }
    }

    func testSelectReorderAndCloseKeepUnsavedBuffers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for file in ["main.tex", "one.tex", "two.tex"] {
            try "\\documentclass{article}\n\\begin{document}Text\\end{document}".write(to: root.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        let project = try TeXProject(root, historyEnabled: false)
        XCTAssertEqual(project.openFiles, [project.main])
        project.selected = "one.tex"; project.selected = "two.tex"; project.selected = "one.tex"
        XCTAssertEqual(project.openFiles, ["main.tex", "one.tex", "two.tex"])
        project.cycleFileTab(forward: false)
        XCTAssertEqual(project.selected, "main.tex")
        project.cycleFileTab(forward: false)
        XCTAssertEqual(project.selected, "two.tex")
        project.cycleFileTab(forward: true)
        XCTAssertEqual(project.selected, "main.tex")
        project.updateBuffer("one.tex", to: "Unsaved writing")
        project.moveFileTab("two.tex", to: "main.tex", after: false)
        XCTAssertEqual(project.openFiles, ["two.tex", "main.tex", "one.tex"])
        XCTAssertEqual(project.selected, "two.tex")
        project.closeFileTab("one.tex")
        XCTAssertEqual(project.buffers["one.tex"], "Unsaved writing")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("one.tex").path))
        XCTAssertTrue(project.closeSelectedFileTab())
        XCTAssertEqual(project.selected, "main.tex")
        project.closeFileTab("main.tex")
        XCTAssertFalse(project.closeSelectedFileTab())
        XCTAssertEqual(project.openFiles, ["main.tex"])
        project.selected = "one.tex"
        XCTAssertEqual(project.buffers["one.tex"], "Unsaved writing")
        XCTAssertEqual(project.openFiles, ["main.tex", "one.tex"])
    }
}
