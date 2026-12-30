import AppKit
import SwiftUI
import XCTest
@testable import Remile

final class ShelterVaultTests: XCTestCase {
    @MainActor func testNewNoteUsesSelectedFolderOrSelectedNotesFolder() {
        let folder = ShelterVault.Item.folder("Drafts/Methods")
        let note = ShelterNote(url: URL(fileURLWithPath: "/vault/Archive/Note.md"),
                               title: "Note", folder: "Archive", modified: Date())
        let selectedNote = ShelterVault.Item.note(note)
        XCTAssertEqual(ShelterWorkspace.creationFolder(selection: [folder.id], items: [folder], fallback: "Open"), "Drafts/Methods")
        XCTAssertEqual(ShelterWorkspace.creationFolder(selection: [selectedNote.id], items: [selectedNote], fallback: "Open"), "Archive")
        XCTAssertEqual(ShelterWorkspace.creationFolder(selection: [folder.id, selectedNote.id], items: [folder, selectedNote], fallback: "Open"), "Open")
        XCTAssertEqual(ShelterWorkspace.creationFolder(selection: ["folder:missing"], items: [], fallback: "Open"), "Open")
    }
    func testObsidianFolderBookmarkOnlyGrantsTheLinkedVault() throws {
        let suite = "remile.test.shelter-bookmark." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let selected = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: selected) }
        defaults.set(selected.resolvingSymlinksInPath().path, forKey: ShelterStorage.vaultPreference)
        XCTAssertNil(ShelterStorage.bookmarkedVault(defaults: defaults))
        defaults.set(try StorageFileAccess.folderBookmark(selected), forKey: ShelterStorage.vaultBookmarkPreference)
        XCTAssertEqual(ShelterStorage.bookmarkedVault(defaults: defaults)?.resolvingSymlinksInPath().path,
                       selected.resolvingSymlinksInPath().path)
        defaults.set(selected.appendingPathComponent("different").path, forKey: ShelterStorage.vaultPreference)
        XCTAssertNil(ShelterStorage.bookmarkedVault(defaults: defaults))
    }

    @MainActor func testNamedNoteAndFolderRenamePreserveOpenContent() async throws {
        try await withVault { vault, _ in
            vault.createFolder("Drafts", under: "")
            try await waitForIdle(vault)
            vault.create(in: "Drafts", named: "Chapter.md")
            try await waitForIdle(vault)
            let first = try XCTUnwrap(vault.reader.url)
            XCTAssertEqual(first.lastPathComponent, "Chapter.md")
            vault.reader.document.content = .markdown("Draft text")

            vault.create(in: "Drafts", named: "Chapter")
            try await waitForIdle(vault, expectedError: "A note with that name already exists.")
            XCTAssertEqual(vault.reader.url, first)

            vault.renameFolder("Drafts", to: "Chapters")
            try await waitForIdle(vault)
            let migrated = try XCTUnwrap(vault.reader.url)
            XCTAssertEqual(migrated.deletingLastPathComponent().lastPathComponent, "Chapters")
            XCTAssertEqual(try String(contentsOf: migrated, encoding: .utf8), "Draft text")
            XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        }
    }

    @MainActor func testMoveKeepsTheOpenNoteAndRefusesAnOccupiedDestination() async throws {
        try await withVault { vault, _ in
            vault.createFolder("Drafts", under: "")
            try await waitForIdle(vault)
            vault.createFolder("Archive", under: "")
            try await waitForIdle(vault)
            vault.create(in: "Drafts", named: "Chapter")
            try await waitForIdle(vault)
            vault.reader.document.content = .markdown("Unsaved work")
            let note = try XCTUnwrap(vault.notes.first)
            vault.move(.note(note), into: "Archive")
            try await waitForIdle(vault)
            let moved = try XCTUnwrap(vault.reader.url)
            XCTAssertEqual(moved.deletingLastPathComponent().lastPathComponent, "Archive")
            XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "Unsaved work")
            XCTAssertFalse(FileManager.default.fileExists(atPath: note.url.path))

            try "Existing".write(to: note.url, atomically: true, encoding: .utf8)
            vault.move(.note(try XCTUnwrap(vault.notes.first)), into: "Drafts")
            try await waitForIdle(vault, mayFail: true)
            XCTAssertNotNil(vault.error)
            XCTAssertEqual(try String(contentsOf: note.url, encoding: .utf8), "Existing")
            XCTAssertEqual(vault.reader.url, moved)

            vault.move(.folder("Archive"), into: "Drafts")
            try await waitForIdle(vault)
            XCTAssertEqual(vault.reader.url?.path, vault.folder.appendingPathComponent("Drafts/Archive/Chapter.md").path)
            XCTAssertEqual(vault.reader.bytes, Data("Unsaved work".utf8))
            XCTAssertFalse(ShelterVault.Item.folder("Drafts").accepts("Drafts/Archive"))
        }
    }

    @MainActor func testVaultResumesRecentNoteAndSavesBeforeSwitching() async throws {
        try await withVault { vault, defaults in
            let first = try ShelterVault.create(in: vault.folder)
            let second = try ShelterVault.create(in: vault.folder)
            try "First".write(to: first, atomically: true, encoding: .utf8)
            try "Second".write(to: second, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: first.path)
            XCTAssertNotEqual(first, second)

            vault.refresh()
            try await waitForIdle(vault)
            XCTAssertEqual(vault.reader.url, second)
            vault.reader.document.content = .markdown("Second, revised")
            vault.open(try XCTUnwrap(vault.notes.first(where: { $0.url == first })))
            let incoming = vault.folder.appendingPathComponent("From another Mac.md")
            try "Arrived while opening a note".write(to: incoming, atomically: true, encoding: .utf8)
            vault.refresh()
            try await waitForIdle(vault)
            XCTAssertEqual(vault.reader.url, first)
            XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "Second, revised")
            XCTAssertTrue(vault.notes.contains { $0.url.path == incoming.path })

            vault.create()
            try await waitForIdle(vault)
            let untitled = try XCTUnwrap(vault.reader.url)
            XCTAssertEqual(untitled.lastPathComponent, "Untitled 3.md")
            XCTAssertEqual(vault.newNoteFocus, untitled)
            vault.reader.document.content = .markdown("Vault note")
            vault.rename(try XCTUnwrap(vault.notes.first(where: { $0.url == untitled })), to: "Next steps")
            try await waitForIdle(vault)
            let renamed = try XCTUnwrap(vault.reader.url)
            XCTAssertEqual(renamed.lastPathComponent, "Next steps.md")
            XCTAssertEqual(try String(contentsOf: renamed, encoding: .utf8), "Vault note")

            let secondMac = ShelterVault(defaults: defaults)
            secondMac.refresh()
            try await waitForIdle(secondMac)
            XCTAssertEqual(secondMac.reader.url, renamed)
        }
    }

    @MainActor func testShelterCLICreateReturnsTheSavedPathAndScopedReadCommand() async throws {
        try await withVault { vault, _ in
            let created = await ShelterCommands.handle(.init(operation: "shelter", file: " Agent's Note.md",
                                                              source: "Draft", action: "create"), vault: vault)
            XCTAssertEqual(created["file"] as? String, "Agent's Note.md")
            XCTAssertEqual(created["next"] as? String, "remile shelter read --file='Agent'\\''s Note.md' --lines 12")
            let read = await ShelterCommands.handle(.init(operation: "shelter", file: "Agent's Note.md", action: "read"), vault: vault)
            XCTAssertEqual(read["source"] as? String, "Draft")
        }
    }

    @MainActor func testShelterCLIBatchValidatesAllItemsBeforeMoving() async throws {
        try await withVault { vault, _ in
            let root = vault.folder
            for name in ["Drafts", "Archive", "Occupied"] {
                try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
            }
            try "One".write(to: root.appendingPathComponent("Drafts/One.md"), atomically: true, encoding: .utf8)
            try "Two".write(to: root.appendingPathComponent("Two.md"), atomically: true, encoding: .utf8)
            try "Existing".write(to: root.appendingPathComponent("Occupied/Two.md"), atomically: true, encoding: .utf8)
            var move = EditorBridge.Request(operation: "shelter", action: "move", output: "Occupied",
                                            paths: ["Drafts", "Drafts/One.md", "Two.md"])
            let rejected = await ShelterCommands.handle(move, vault: vault)
            XCTAssertEqual(rejected["ok"] as? Bool, false)
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Drafts/One.md").path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Two.md").path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Occupied/Drafts").path))
            move.output = "Archive"
            move.dryRun = true
            let preview = await ShelterCommands.handle(move, vault: vault)
            XCTAssertEqual(preview["files"] as? [String], ["Drafts", "Two.md"])
            XCTAssertEqual(preview["dryRun"] as? Bool, true)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Archive/Drafts").path))
            move.dryRun = false
            let applied = await ShelterCommands.handle(move, vault: vault)
            XCTAssertEqual(applied["files"] as? [String], ["Drafts", "Two.md"])
            XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Archive/Drafts/One.md"), encoding: .utf8), "One")
            XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Archive/Two.md"), encoding: .utf8), "Two")
            let trash = EditorBridge.Request(operation: "shelter", action: "trash", dryRun: true,
                                             paths: ["Archive/Drafts", "Archive/Drafts/One.md", "Archive/Two.md"])
            let receipt = await ShelterCommands.handle(trash, vault: vault)
            XCTAssertEqual(receipt["files"] as? [String], ["Archive/Drafts", "Archive/Two.md"])
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Archive/Two.md").path))
            if ProcessInfo.processInfo.environment["REMILE_CLI_TRASH_SMOKE"] == "1" {
                let names = (0..<2).map { _ in "remile-test-\(UUID().uuidString).md" }
                for name in names { try name.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8) }
                let request = EditorBridge.Request(operation: "shelter", action: "trash", paths: names)
                let moved = await ShelterCommands.handle(request, vault: vault)
                XCTAssertEqual(moved["files"] as? [String], names)
                let directory = try FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: root, create: false)
                for name in names {
                    XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path))
                    let fixture = directory.appendingPathComponent(name)
                    XCTAssertEqual(try String(contentsOf: fixture, encoding: .utf8), name)
                    try FileManager.default.removeItem(at: fixture)
                }
            }
        }
    }

    @MainActor func testSelectionMovesFolderAndNoteAsOneBatch() async throws {
        try await withVault { vault, _ in
            let root = vault.folder
            for path in ["Drafts/Methods", "Archive"] {
                try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
            }
            let child = try ShelterVault.create(in: root.appendingPathComponent("Drafts/Methods"), named: "Child")
            let sibling = try ShelterVault.create(in: root, named: "Sibling")
            vault.refresh()
            try await waitForIdle(vault)
            let items = vault.items(withIDs: ["folder:Drafts", child.path, sibling.path])
            XCTAssertEqual(Set(items.map(\.id)), ["folder:Drafts", sibling.path])

            vault.move(items, into: "Archive")
            try await waitForIdle(vault)
            XCTAssertEqual(Set(vault.notes.map(\.folder)), ["Archive/Drafts/Methods", "Archive"])
        }
    }

    @MainActor func testShelterCLIReadsSmallExcerptsAndChecksRevisionBeforeEditing() async throws {
        try await withVault { vault, _ in
            var create = EditorBridge.Request(operation: "shelter", file: "Notes.md")
            create.action = "create"; create.source = "First\nSecond\nThird"
            let created = await ShelterCommands.handle(create, vault: vault)
            XCTAssertEqual(created["ok"] as? Bool, true)
            XCTAssertNil(vault.reader.url)
            var read = EditorBridge.Request(operation: "shelter", file: "Notes.md")
            read.action = "read"; read.offset = 2; read.length = 1
            let excerpt = await ShelterCommands.handle(read, vault: vault)
            XCTAssertEqual(excerpt["source"] as? String, "Second")
            XCTAssertEqual(excerpt["nextStartLine"] as? Int, 3)

            var edit = EditorBridge.Request(operation: "shelter", file: "Notes.md")
            edit.action = "edit"; edit.find = "Second"; edit.source = "Revised"
            edit.expectedSHA256 = excerpt["sha256"] as? String
            edit.dryRun = true
            let preview = await ShelterCommands.handle(edit, vault: vault)
            XCTAssertEqual(preview["changed"] as? Bool, true)
            XCTAssertEqual(preview["saved"] as? Bool, false)
            edit.dryRun = false
            let updated = await ShelterCommands.handle(edit, vault: vault)
            XCTAssertEqual(updated["saved"] as? Bool, true)
            let rejected = await ShelterCommands.handle(edit, vault: vault)
            XCTAssertEqual(rejected["code"] as? String, "source_conflict")
        }
    }

    @MainActor func testRefreshAcceptsRemoteChangesAndAutosavePreservesAConflict() async throws {
        try await withVault { vault, _ in
            let note = try ShelterVault.create(in: vault.folder)
            try "Original".write(to: note, atomically: true, encoding: .utf8)
            vault.refresh()
            try await waitForIdle(vault)
            try "Remote edit".write(to: note, atomically: true, encoding: .utf8)
            vault.refresh()
            try await waitForIdle(vault)
            XCTAssertEqual(vault.reader.bytes, Data("Remote edit".utf8))
            XCTAssertFalse(vault.reader.dirty)

            vault.reader.document.content = .markdown("Local draft")
            try "Another remote edit".write(to: note, atomically: true, encoding: .utf8)
            vault.reader.flushTextAutosave()
            vault.refresh()
            try await waitForIdle(vault)
            XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "Another remote edit")
            XCTAssertEqual(vault.reader.bytes, Data("Local draft".utf8))
            XCTAssertNotNil(vault.reader.textSaveError)
        }
    }

    @MainActor func testBackgroundingDuringTextCompositionKeepsAutosaveScheduled() async throws {
        try await withVault { vault, _ in
            let note = try ShelterVault.create(in: vault.folder)
            vault.refresh()
            try await waitForIdle(vault)
            var composing = true
            vault.reader.isComposingText = { composing }
            vault.reader.document.content = .markdown("계속 쓰기")
            vault.reader.flushTextAutosave()
            XCTAssertTrue(vault.reader.dirty)
            composing = false
            for _ in 0..<100 {
                if !vault.reader.dirty { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "계속 쓰기")
        }
    }

    @MainActor func testAutosaveKeepsEditsOpenWhenTheVaultMarkerDisappears() async throws {
        try await withVault { vault, defaults in
            let directory = vault.folder.deletingLastPathComponent().appendingPathComponent("Obsidian")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let linked = try ShelterStorage.prepareLink(to: directory, defaults: defaults)
            defaults.set(linked.path, forKey: ShelterStorage.vaultPreference)
            let note = try ShelterVault.create(in: vault.folder)
            vault.refresh()
            try await waitForIdle(vault)
            XCTAssertEqual(vault.reader.url, note)

            let marker = vault.folder.appendingPathComponent(ShelterStorage.markerName)
            let markerData = try Data(contentsOf: marker)
            try FileManager.default.removeItem(at: marker)
            vault.reader.document.content = .markdown("Local draft")
            vault.reader.flushTextAutosave()
            XCTAssertTrue(vault.reader.dirty)
            XCTAssertNotNil(vault.reader.textSaveError)
            XCTAssertEqual(try Data(contentsOf: note), Data())

            try markerData.write(to: marker)
            vault.refresh()
            try await waitForIdle(vault)
            XCTAssertFalse(vault.reader.dirty)
            XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "Local draft")
        }
    }

    @MainActor func testTreeKeepsEmptyFoldersAndShowsAncestorPathsInSearch() async throws {
        try await withVault { vault, _ in
            let lab = vault.folder.appendingPathComponent("Lab")
            let equations = lab.appendingPathComponent("Equations")
            try FileManager.default.createDirectory(at: equations, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: vault.folder.appendingPathComponent("Reading"), withIntermediateDirectories: false)
            let note = equations.appendingPathComponent("Filtering.md")
            try "# Filtering".write(to: note, atomically: true, encoding: .utf8)

            vault.refresh()
            try await waitForIdle(vault)
            XCTAssertEqual(vault.tree.rows(query: "", expanded: []).map(\.id), ["folder:Lab", "folder:Reading"])
            let matches = vault.tree.rows(query: "Filtering", expanded: [])
            XCTAssertEqual(matches.map(\.id), ["folder:Lab", "folder:Lab/Equations", note.path])
            XCTAssertEqual(matches.map(\.depth), [0, 1, 2])

            vault.create(in: "Lab/Equations")
            try await waitForIdle(vault)
            XCTAssertEqual(vault.reader.url?.path, equations.appendingPathComponent("Untitled.md").path)
            vault.createFolder("Drafts", under: "Lab")
            try await waitForIdle(vault)
            XCTAssertTrue(vault.tree.folders.contains("Lab/Drafts"))
        }
    }

    @MainActor func testLiveFormattingRendersEquationsAndKeepsMarkdownSource() async throws {
        _ = NSApplication.shared
        let editor = MarkdownEditorController()
        let scroll = editor.makeView()
        scroll.scrollerStyle = .overlay
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 420),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { editor.suspend(); window.close() }
        window.contentView = scroll
        let source = #"""
        # Equations

        A \(\frac{1}{2}\) fraction.

        The code `$literal$` stays literal.

        See [notes.md](</tmp/Folder With Spaces/notes.md>).

        ----

        $$\boxed{\widetilde{c},\;\widetilde{Z},\;\widetilde{h}_{s}}\tag{14}$$

        ```text
        top
        ├── $notMath$
        └── bottom
        ```

        | Term | Value |
        | --- | ---: |
        | **Average** | $\bar{x}$ |

        \begin{align}
        a &= b + c \\
        d &= e
        \end{align}

        \begin{equation}
        x^2 = a
        \end{equation}
        """#
        editor.update(source, size: 16, serif: false, document: "equations.md")
        window.makeFirstResponder(nil)
        let view = try XCTUnwrap(editor.textView)
        let layout = try XCTUnwrap(view.layoutManager as? EditorSpellingLayout)
        let formatting = ShelterLiveFormatting()
        layout.shelterFormatting = formatting
        let range = NSRange(location: 0, length: (source as NSString).length)
        let font = NSFont.systemFont(ofSize: 16)
        let request = expectation(description: "Local MathML images")
        scroll.layoutSubtreeIfNeeded()
        let initialWidth = try XCTUnwrap(view.textContainer).containerSize.width
        formatting.update(view, region: range, font: font) { request.fulfill() }
        await fulfillment(of: [request], timeout: 8)
        window.setContentSize(NSSize(width: 780, height: 420))
        scroll.layoutSubtreeIfNeeded()
        XCTAssertNotEqual(try XCTUnwrap(view.textContainer).containerSize.width, initialWidth)
        let resized = expectation(description: "Local MathML images at the resized width")
        formatting.update(view, region: range, font: font) { resized.fulfill() }
        await fulfillment(of: [resized], timeout: 8)
        formatting.update(view, region: range, font: font) {}
        XCTAssertEqual(formatting.seats.count, 5)
        let link = (source as NSString).range(of: "notes.md")
        XCTAssertEqual(formatting.link(at: link.location), "/tmp/Folder With Spaces/notes.md")
        let rule = (source as NSString).range(of: "----")
        XCTAssertTrue(formatting.ruleStarts.contains(rule.location))
        let equation = (source as NSString).range(of: "$$\\boxed")
        let image = try XCTUnwrap(formatting.seats[equation.location]?.image)
        XCTAssertGreaterThan(image.size.width, 90)
        if let directory = ProcessInfo.processInfo.environment["REMILE_SHELTER_CAPTURES"] {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                to: URL(fileURLWithPath: directory).appendingPathComponent("boxed-tag.png"))
        }
        let seats = formatting.seats.keys.sorted()
        formatting.update(view, region: NSRange(location: 0, length: 15), font: font) {}
        XCTAssertEqual(seats, formatting.seats.keys.sorted())
        let literal = (source as NSString).range(of: "$literal$")
        XCTAssertFalse(formatting.isHidden(literal.location))
        XCTAssertNil(formatting.seats[literal.location])
        let fence = (source as NSString).range(of: "```text")
        let code = (source as NSString).range(of: "$notMath$")
        let table = (source as NSString).range(of: "| Term")
        XCTAssertTrue(formatting.isHidden(fence.location))
        XCTAssertTrue(formatting.codeBlocks.contains { NSLocationInRange(code.location, $0) })
        XCTAssertFalse(formatting.isHidden(code.location))
        XCTAssertNil(formatting.seats[code.location])
        XCTAssertNotNil(formatting.seats[table.location])
        XCTAssertTrue(formatting.isHidden(0))
        XCTAssertEqual(view.string, source)

        let first = try XCTUnwrap(formatting.seats.keys.min())
        XCTAssertTrue(window.makeFirstResponder(view))
        view.setSelectedRange(NSRange(location: first + 2, length: 0))
        formatting.update(view, region: range, font: font) {}
        XCTAssertNil(formatting.seats[first])
        XCTAssertEqual(view.string, source)

        view.string = "Shortened note"
        let bitmap = try XCTUnwrap(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds))
        scroll.cacheDisplay(in: scroll.bounds, to: bitmap)
        XCTAssertEqual(view.string, "Shortened note")
    }

    @MainActor func testFencedCodeRemainsCodeAtViewportBoundary() throws {
        let notes = "````text\r\n" + String(repeating: "line │ $x$\r\n", count: 4_000) + "`````\r\n"
        let source = notes as NSString
        let offset = source.range(of: "$x$", options: .backwards)
        let region = source.lineRange(for: offset)
        let editor = MarkdownEditorController()
        _ = editor.makeView()
        editor.update(notes, size: 16, serif: false, document: "long-note.md")
        let view = try XCTUnwrap(editor.textView)
        let formatting = ShelterLiveFormatting()
        let started = ContinuousClock.now
        formatting.update(view, region: region, font: NSFont.systemFont(ofSize: 16)) {}
        print("Long Shelter note viewport prepared in \(started.duration(to: .now))")
        XCTAssertFalse(formatting.isHidden(offset.location))
        XCTAssertEqual(formatting.codeBlocks.first?.location, 0)
        XCTAssertTrue(formatting.codeBlocks.contains { NSLocationInRange(offset.location, $0) })
        let first = formatting.codeBlocks
        formatting.update(view, region: NSRange(location: 0, length: 60), font: NSFont.systemFont(ofSize: 16)) {}
        XCTAssertEqual(first, formatting.codeBlocks)
        XCTAssertTrue(formatting.seats.isEmpty)
        XCTAssertEqual(view.string, notes)
    }

    @MainActor func testCapturesBothThemesAtFullAndCompactWidths() async throws {
        guard let directory = ProcessInfo.processInfo.environment["REMILE_SHELTER_CAPTURES"] else {
            throw XCTSkip("Set REMILE_SHELTER_CAPTURES to capture Shelter.")
        }
        _ = NSApplication.shared
        try await withVault { vault, _ in
            try FileManager.default.createDirectory(at: vault.folder, withIntermediateDirectories: true)
            let study = vault.folder.appendingPathComponent("Study")
            let methods = study.appendingPathComponent("Methods")
            try FileManager.default.createDirectory(at: methods, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: study.appendingPathComponent("Figures"), withIntermediateDirectories: false)
            let note = methods.appendingPathComponent("Filtering notes.md")
            let notes = """
            # Filtering notes

            Use a Gaussian filter before comparing the two grids.
            Keep the filter width $\\Delta$ fixed across resolutions.

            \\begin{align}
            f(x) &= ax + b \\\\
            f(0) &= b
            \\end{align}

            | Quantity | Symbol |
            | --- | --- |
            | Width | $\\Delta$ |

            ```text
            Sample grid
            ├── Coarse
            └── Fine
            ```
            """
            for name in ["Reading list.md", "Figure captions.md", "Open questions.md"] {
                try "".write(to: vault.folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            try notes.write(to: note, atomically: true, encoding: .utf8)
            vault.refresh()
            try await waitForIdle(vault)
            vault.open(try XCTUnwrap(vault.notes.first(where: { $0.url == note })))
            try await waitForIdle(vault)

            let model = HomeModel()
            model.showWorkspace(.shelter)
            for theme in WorkspaceVisualTheme.allCases {
                for (dark, width) in [(true, CGFloat(1_120)), (false, CGFloat(560)), (false, CGFloat(1_120)), (true, CGFloat(560))] {
                    let size = CGSize(width: width, height: 520)
                    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                                          styleMask: [.borderless], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    defer { window.close() }
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    let view = VStack(spacing: 0) {
                        WorkspaceNavigation(model: model)
                        ShelterWorkspace(vault: vault)
                    }
                    .environment(\.workspaceVisualTheme, theme)
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .labelStyle(SymbolLabelStyle())
                    let controller = NSHostingController(rootView: view)
                    controller.sizingOptions = []
                    window.contentViewController = controller
                    window.setContentSize(size)
                    controller.view.frame = CGRect(origin: .zero, size: size)
                    for _ in 0..<40 {
                        controller.view.layoutSubtreeIfNeeded()
                        if let editor = sourceEditor(in: controller.view),
                           editor.shelterFormatting?.seats.count == 3 { break }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    let visibleMath = sourceEditor(in: controller.view)?.shelterFormatting?.seats.count
                    XCTAssertEqual(visibleMath, 3, "\(theme.rawValue) \(dark ? "dark" : "light") at \(Int(width)) pt")
                    XCTAssertLessThanOrEqual(controller.sizeThatFits(in: size).width, width + 1)
                    let bitmap = try XCTUnwrap(controller.view.bitmapImageRepForCachingDisplay(in: controller.view.bounds))
                    controller.view.cacheDisplay(in: controller.view.bounds, to: bitmap)
                    let name = "shelter-\(theme.rawValue.lowercased())-\(dark ? "dark" : "light")-\(Int(width)).png"
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                        to: URL(fileURLWithPath: directory).appendingPathComponent(name))
                }
            }
        }
    }

    @MainActor private func sourceEditor(in view: NSView) -> EditorSpellingLayout? {
        if let source = view as? NSTextView, let layout = source.layoutManager as? EditorSpellingLayout { return layout }
        for child in view.subviews {
            if let layout = sourceEditor(in: child) { return layout }
        }
        return nil
    }

    @MainActor func testCapturesLongNoteAtTheRequestedEquation() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let source = environment["REMILE_SHELTER_DOCUMENT"],
              let output = environment["REMILE_SHELTER_CAPTURES"],
              let match = environment["REMILE_SHELTER_CAPTURE_MATCH"] else {
            throw XCTSkip("Set a Shelter document, capture directory and source match.")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: source))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8)) as NSString
        let range = text.range(of: match)
        XCTAssertNotEqual(range.location, NSNotFound)
        _ = NSApplication.shared
        try await withVault { vault, _ in
            let file = try ShelterVault.create(in: vault.folder, named: "Rendering check", data: data)
            vault.refresh()
            try await waitForIdle(vault)
            XCTAssertEqual(vault.reader.url, file)
            for (theme, dark, width) in [(WorkspaceVisualTheme.pop, false, 1_120.0), (.retro, true, 560.0)] {
                let size = CGSize(width: width, height: 560)
                let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let controller = NSHostingController(rootView: ShelterWorkspace(vault: vault)
                    .environment(\.workspaceVisualTheme, theme).environment(\.colorScheme, dark ? .dark : .light))
                controller.sizingOptions = []
                window.contentViewController = controller
                window.setContentSize(size)
                controller.view.frame = CGRect(origin: .zero, size: size)
                let started = ContinuousClock.now
                var equation: ShelterLiveFormatting.Seat?
                var layout: EditorSpellingLayout?
                for _ in 0..<180 {
                    controller.view.layoutSubtreeIfNeeded()
                    layout = sourceEditor(in: controller.view)
                    equation = layout?.shelterFormatting?.seats.values.first { NSLocationInRange(range.location, $0.range) }
                    if equation != nil { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                let seat = try XCTUnwrap(equation)
                let editor = try XCTUnwrap(layout?.textContainers.first?.textView)
                XCTAssertLessThanOrEqual(seat.size.width, editor.bounds.width)
                let check = try XCTUnwrap(layout?.shelterFormatting)
                let seatCount = check.seats.count
                print("Rendered \(seatCount) blocks by \(started.duration(to: .now)) at \(Int(width)) pt")
                let scrollStart = ContinuousClock.now
                let strideLength = max(1, text.length / 8)
                for offset in stride(from: strideLength, to: text.length, by: strideLength) {
                    editor.scrollRangeToVisible(NSRange(location: offset, length: 1))
                    controller.view.layoutSubtreeIfNeeded()
                    await Task.yield()
                }
                editor.scrollRangeToVisible(seat.range)
                controller.view.layoutSubtreeIfNeeded()
                print("Laid out seven scroll positions in \(scrollStart.duration(to: .now))")
                XCTAssertEqual(editor.string, text as String)
                let bitmap = try XCTUnwrap(controller.view.bitmapImageRepForCachingDisplay(in: controller.view.bounds))
                controller.view.cacheDisplay(in: controller.view.bounds, to: bitmap)
                let name = "long-note-\(theme.rawValue.lowercased())-\(Int(width)).png"
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                    to: URL(fileURLWithPath: output).appendingPathComponent(name))
            }
        }
    }

    @MainActor private func withVault(_ check: (ShelterVault, UserDefaults) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "remile.test.shelter." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"schema":1}"#.utf8).write(to: directory.appendingPathComponent("remile-storage.json"))
        defaults.set(directory.path, forKey: StorageLocation.preference)
        try await check(ShelterVault(defaults: defaults), defaults)
    }

    @MainActor private func waitForIdle(_ vault: ShelterVault, expectedError: String? = nil, mayFail: Bool = false) async throws {
        for _ in 0..<150 {
            if !vault.busy { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(vault.busy)
        if !mayFail { XCTAssertEqual(vault.error, expectedError) }
    }
}
