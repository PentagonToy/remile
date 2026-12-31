import AppKit
import XCTest
@testable import Remile

final class OverleafCloudSyncTests: XCTestCase {
    func testCursorOffsetsRespectUTF16AndLineBoundaries() throws {
        let text = "a\r\n🧭b\n"
        XCTAssertEqual(OverleafPosition.offset(row: 1, column: 2, in: text), 5)
        XCTAssertEqual(OverleafPosition.offset(row: 2, column: 0, in: text), 7)
        XCTAssertNil(OverleafPosition.offset(row: 1, column: 1, in: text))
        XCTAssertNil(OverleafPosition.offset(row: 3, column: 0, in: text))
        XCTAssertNil(OverleafPosition.offset(row: 0, column: .max, in: text))
        XCTAssertEqual(OverleafPosition.offset(row: 0, column: 0, in: ""), 0)
        let value = OverleafPosition(document: "doc", row: 1, column: 2)
        XCTAssertEqual(value.payload, .object(["doc_id": .string("doc"), "row": .int(1), "column": .int(2)]))
        XCTAssertTrue(try OverleafLiveWire.event("clientTracking.updatePosition", [value.payload]).hasPrefix("5:::"))
    }

    @MainActor func testCursorsShareOneSessionWithoutEditingOrReplayingStalePositions() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let projectID = String(repeating: "1", count: 24), doc = String(repeating: "2", count: 24)
        let second = String(repeating: "3", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let root = OverleafLibrary.projectRoot(connection, directory: directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let text = "First\n🧭line\n"
        for path in ["main.tex", "notes.tex"] { try Data(text.utf8).write(to: root.appendingPathComponent(path)) }
        let library = OverleafLibrary(directory: directory)
        let project = try TeXProject(root, historyEnabled: false)
        project.compiling = true
        project.selected = "main.tex"
        let channel = TestChannel(projectID: projectID, documentID: doc, text: text, accepts: true)
        await channel.addDocument(second, named: "notes.tex", text: text)
        let editor = project.sourceEditor
        _ = editor.makeView()
        editor.texTheme = .remile
        editor.update(text, size: 15, serif: false, document: "main.tex")
        let view = try XCTUnwrap(editor.textView as? MarkdownSourceTextView)
        let sync = OverleafOnlineWorkspace(makeLiveChannel: { _ in channel })
        await sync.start(project: project, library: library, connection: connection)
        try await waitUntil { sync.connected }
        let local = NSRange(location: 9, length: 0)
        view.setSelectedRange(local)
        editor.selectionChanges.send()
        try await waitUntilAsync { await channel.positions.last == .init(document: doc, row: 1, column: 3) }
        await channel.presence("clientTracking.clientUpdated", [.object([
            "id": .string("A"), "name": .string("Ada Lane"), "doc_id": .string(doc), "row": .int(1), "column": .int(2)
        ])])
        await channel.presence("clientTracking.clientDisconnected", [.string("gone")])
        await channel.presence("remileParticipants", [
            .object(["client_id": .string("my-session")]), .object(["client_id": .string("gone")]),
            .object(["client_id": .string("A")]),
            .object(["client_id": .string("B"), "first_name": .string("Bo"), "last_name": .string("Lin"),
                     "cursorData": OverleafPosition(document: second, row: 0, column: 3).payload])
        ])
        try await waitUntil { project.collaborators.peers.count == 2 }
        XCTAssertEqual(project.collaborators.peers.map(\.initials), ["AL", "BL"])
        XCTAssertEqual(view.collaborators.map(\.offset), [8])
        XCTAssertEqual(view.selectedRange(), local)
        XCTAssertFalse(project.dirty)
        let writes = await channel.writes
        XCTAssertEqual(writes, 0)
        sync.setVisible(false)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        editor.selectionChanges.send()
        await channel.presence("clientTracking.refresh", [])
        try await Task.sleep(for: .milliseconds(300))
        let hidden = await channel.positions.last
        XCTAssertEqual(hidden?.column, 3)
        sync.setVisible(true)
        try await waitUntilAsync { await channel.positions.last?.column == 0 }
        try await channel.pushRemote("Prefix " + text)
        try await waitUntil { view.collaborators.first?.offset == 15 }
        project.jumpToCollaborator("B")
        XCTAssertEqual(project.selected, "notes.tex")
        XCTAssertEqual(project.sourceJump?.location.range, NSRange(location: 3, length: 0))
        editor.update(text, size: 15, serif: false, document: "notes.tex")
        XCTAssertEqual(view.collaborators.map(\.id), ["B"])
        project.compiling = false
        await channel.rename(second, to: "other.tex")
        try await waitUntil { project.collaborators.peers.last?.path == "other.tex" }
        await channel.presence("clientTracking.clientDisconnected", [.string("A")])
        try await waitUntil { project.collaborators.peers.count == 1 }
        await sync.stop()
        XCTAssertTrue(project.collaborators.peers.isEmpty)
        XCTAssertTrue(view.collaborators.isEmpty)
    }

    @MainActor func testCursorIgnoresOnlyRecentEchoesAcrossEdits() {
        let session = OverleafPresence()
        let editor = MarkdownEditorController()
        session.start(id: "self", editor: editor) {}
        defer { session.clear() }
        let now = Date()
        func update(_ text: String, _ column: Int, after delay: Double = 0) {
            let peer: OverleafLiveWire.JSON = .object(["id": .string("A"), "doc_id": .string("doc"),
                                                     "row": .int(0), "column": .int(column)])
            session.receive(.init(name: "clientTracking.clientUpdated", args: [peer]), paths: ["doc": "m"],
                            buffers: ["m": text], now: now.addingTimeInterval(delay)) { _ in text }
        }
        update("abc", 2)
        session.edited("m", before: "abc", after: "Xabc", now: now)
        session.edited("m", before: "Xabc", after: "Y\nXabc", now: now)
        update("Y\nXabc", 2, after: 1)
        XCTAssertEqual(session.peers.first?.offset, 5)
        update("Y\nXabc", 1, after: 1)
        XCTAssertEqual(session.peers.first?.offset, 1)
        session.edited("m", before: "Y\nXabc", after: "BY\nXabc", now: now)
        update("BY\nXabc", 1, after: 1)
        XCTAssertEqual(session.peers.first?.offset, 2)
        update("BY\nXabc", 1, after: 2.1)
        XCTAssertEqual(session.peers.first?.offset, 1)
    }

    @MainActor func testCursorFollowsLocalEditsAndIgnoresInvalidPositions() throws {
        let session = OverleafPresence()
        let editor = MarkdownEditorController()
        session.start(id: "self", editor: editor) {}
        defer { session.clear() }
        let base = "First\nLast"
        let local = "New\n" + base
        func update(_ column: Int, document: String = "doc") {
            let peer: OverleafLiveWire.JSON = .object([
                "id": .string("A"), "name": .string("  "), "doc_id": .string(document), "email": .string("private"),
                "row": .int(1), "column": .int(column)
            ])
            session.receive(.init(name: "clientTracking.clientUpdated", args: [peer]), paths: ["doc": "main.tex"],
                            buffers: ["main.tex": local]) { _ in base }
        }
        update(2)
        let first = try XCTUnwrap(session.peers.first)
        XCTAssertEqual(first.offset, 12)
        XCTAssertEqual(first.name, "Guest")
        session.edited("main.tex", before: local, after: base)
        XCTAssertEqual(session.peers.first?.offset, 8)
        update(-1)
        XCTAssertNil(session.peers.first?.offset)
        update(1, document: "../outside.tex")
        XCTAssertNil(session.peers.first?.path)
        XCTAssertNil(session.peers.first?.offset)
        XCTAssertEqual(session.peers.first?.colour, first.colour)
    }

    @MainActor func testLiveOpenImportsAndReusesAFreeProjectWithoutGit() async throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fixture = folder.appendingPathComponent("fixture")
        try manager.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let profile = UUID()
        let id = String(repeating: "a", count: 24)
        let account = OverleafLibrary.Account(id: profile, name: "Free account", plan: .free)
        let localID = UUID()
        let card = OverleafWebClient.Project(id: id, name: "Draft", downloadID: localID)
        try JSONEncoder().encode([account]).write(to: folder.appendingPathComponent("accounts.json"))
        try JSONEncoder().encode([profile: [card]]).write(to: folder.appendingPathComponent("project-catalogue.json"))
        let library = OverleafLibrary(directory: folder)
        let otherWindow = OverleafLibrary(directory: folder)
        let cachedRoot = folder.appendingPathComponent("Projects/" + localID.uuidString, isDirectory: true)
        XCTAssertFalse(otherWindow.showsInRecent(cachedRoot))
        XCTAssertTrue(otherWindow.showsInRecent(fixture.appendingPathComponent(localID.uuidString, isDirectory: true)))
        let text = "\\documentclass{article}\n"
        try Data(text.utf8).write(to: fixture.appendingPathComponent("main.tex"))

        let imported = await library.connectLive(projectID: id, profile: profile) { project, archive in
            XCTAssertEqual(project.profileID, profile)
            XCTAssertEqual(project.projectID, id)
            try TeXSourceSnapshot.export(root: fixture, buffers: [:], to: archive)
        }
        let project = try XCTUnwrap(imported, library.error ?? "")
        let root = library.root(project)
        XCTAssertEqual(project.id, localID)
        XCTAssertEqual(otherWindow.connection(for: root)?.name, card.name)
        XCTAssertTrue(otherWindow.showsInRecent(root))
        XCTAssertFalse(manager.fileExists(atPath: root.appendingPathComponent(".git").path))
        let file = root.appendingPathComponent("main.tex")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
        try Data("Local edit".utf8).write(to: file)
        let reopened = await library.connectLive(projectID: id, profile: profile) { _, _ in
            XCTFail("Already downloaded projects must open their existing working copy.")
        }
        XCTAssertEqual(reopened, project)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Local edit")
    }

    @MainActor func testFirstPreviewWaitingForSyncCompilesWhenProjectReopens() async throws {
        let source = "\\documentclass{article}\n\\begin{document}\nFirst preview.\n\\end{document}\n"
        try XCTSkipUnless(TeXConfiguration.current.missingTools(buffers: ["main.tex": source]).isEmpty,
                          "A local TeX installation is required.")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let projectID = String(repeating: "1", count: 24), documentID = String(repeating: "2", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let root = OverleafLibrary.projectRoot(connection, directory: directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try source.write(to: root.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)

        let library = OverleafLibrary(directory: directory)
        let project = try TeXProject(root, historyEnabled: false, waitForOverleaf: true)
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let channel = TestChannel(projectID: projectID, documentID: documentID, text: source, accepts: true) {
            var iterator = gate.stream.makeAsyncIterator()
            _ = await iterator.next()
        }
        let workspace = OverleafOnlineWorkspace(makeLiveChannel: { _ in channel })
        await workspace.start(project: project, library: library, connection: connection)
        defer { UserDefaults.standard.removeObject(forKey: "overleaf.synced." + connection.id.uuidString) }
        do {
            try await waitUntil { !workspace.loadingLocalCopy && workspace.connecting }
            workspace.setVisible(false)
            gate.continuation.finish()
            try await waitUntil { workspace.connected && !workspace.connecting }
            XCTAssertFalse(project.compiling)
            XCTAssertNil(project.pdf)

            workspace.reopen()
            XCTAssertTrue(project.compiling, "Reopening should start the deferred first compile.")
            try await waitUntil { project.pdf != nil && !project.compiling }
            XCTAssertTrue(project.outputCurrent)

            workspace.setVisible(false)
            workspace.reopen()
            XCTAssertFalse(project.compiling)
            XCTAssertTrue(project.outputCurrent)
        } catch {
            gate.continuation.finish()
            await workspace.stop()
            throw error
        }
        await workspace.stop()
    }

    @MainActor func testNativeWorkspaceConfirmsAnEditWithoutGit() async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let projectID = String(repeating: "1", count: 24), documentID = String(repeating: "2", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let root = OverleafLibrary.projectRoot(connection, directory: directory)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let path = "main.tex"
        let file = root.appendingPathComponent(path)
        try Data("Original\n".utf8).write(to: file)
        let library = OverleafLibrary(directory: directory)
        let project = try TeXProject(root, historyEnabled: false)
        project.compiling = true
        let channel = TestChannel(projectID: projectID, documentID: documentID, text: "Original\n", accepts: true)
        let workspace = OverleafOnlineWorkspace(makeLiveChannel: { _ in channel })
        await workspace.start(project: project, library: library, connection: connection)
        try await waitUntil { workspace.connected && workspace.automationStatus["confirmed"] as? Bool == true }
        XCTAssertEqual(workspace.automationStatus["transport"] as? String, "websocket")
        XCTAssertFalse(workspace.canConnectGit)

        let attachment = root.appendingPathComponent("local-only.pdf")
        try Data("%PDF fixture".utf8).write(to: attachment)
        try await project.refreshFileTree()
        workspace.edited()
        XCTAssertTrue(workspace.hasLocalFileChanges)
        XCTAssertEqual(workspace.automationStatus["localFileChanges"] as? Bool, true)
        XCTAssertEqual(workspace.automationStatus["confirmed"] as? Bool, false)

        let edit = "Edited in remile\n"
        project.updateBuffer(path, to: edit)
        workspace.edited()
        try await waitUntil { workspace.pendingDocumentCount == 0 && !project.dirty }
        XCTAssertTrue(workspace.connected)
        XCTAssertEqual(workspace.automationStatus["confirmed"] as? Bool, false)
        let joinsBeforeCleanup = await channel.joins
        XCTAssertEqual(joinsBeforeCleanup, 1)

        try manager.removeItem(at: attachment)
        try await project.refreshFileTree()
        workspace.edited()
        XCTAssertFalse(workspace.hasLocalFileChanges)
        XCTAssertEqual(workspace.automationStatus["confirmed"] as? Bool, true)
        let saved = try await channel.join(documentID)
        XCTAssertEqual(saved.text, edit)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), edit)
        XCTAssertFalse(OverleafGit.hasCheckout(root))

        let local = "Work saved while switching\n"
        project.updateBuffer(path, to: local)
        workspace.setVisible(false)
        workspace.setLiveSync(false)
        try await waitUntil { !workspace.usesLiveSync && !workspace.connected }
        workspace.reopen()
        try await waitUntil { !workspace.loadingLocalCopy && !project.dirty }
        XCTAssertEqual(project.buffers[path], local)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), local)
        XCTAssertEqual(workspace.automationStatus["transport"] as? String, "none")
        project.stop()
        await workspace.stop()
        UserDefaults.standard.removeObject(forKey: "overleaf.synced." + connection.id.uuidString)
    }

    func testRecoveryCheckpointStoresOneCopyOfConfirmedText() throws {
        let body = String(repeating: "A source line\n", count: 2_000)
        let key = OverleafLive.Key(profile: UUID(), project: String(repeating: "1", count: 24),
                                   document: String(repeating: "2", count: 24))
        let base = OverleafLive.Snapshot(version: 3, text: body)
        let legacy = OverleafLive.Checkpoint(schemaVersion: 1, key: key, base: base, local: body, inFlight: nil)
        var state = try OverleafLive.State(key: key, base: base, local: body)
        let encoded = try JSONEncoder().encode(state.checkpoint())
        let oldBytes = try JSONEncoder().encode(legacy)
        XCTAssertLessThan(encoded.count * 10, oldBytes.count * 6)
        let previous = try JSONDecoder().decode(OverleafLive.Checkpoint.self, from: oldBytes)
        XCTAssertEqual(previous.local, body)
        try previous.validate()
        let current = try JSONDecoder().decode(OverleafLive.Checkpoint.self, from: encoded)
        XCTAssertEqual(current.local, body)
        try current.validate()

        let draft = body + "Final local line.\n"
        _ = try state.submission(for: draft)
        let pendingBytes = try JSONEncoder().encode(state.checkpoint(for: "main.tex"))
        let pending = try JSONDecoder().decode(OverleafLive.Checkpoint.self, from: pendingBytes)
        XCTAssertEqual(pending.local, draft)
        XCTAssertEqual(pending.inFlight?.after, draft)
        XCTAssertEqual(pending.path, "main.tex")
        try pending.validate()
    }

    @MainActor func testConfirmedWriteAndInterruptedWriteAreHandledWithoutReplay() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("main.tex")
        try "Original\n".write(to: file, atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        let library = OverleafLibrary(directory: root.appendingPathComponent("library"))
        let projectID = String(repeating: "1", count: 24), documentID = String(repeating: "2", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let accepted = TestChannel(projectID: projectID, documentID: documentID, text: "Original\n", accepts: true)
        let interrupted = TestChannel(projectID: projectID, documentID: documentID, text: "Confirmed\n", version: 3, accepts: false)
        let replacement = TestChannel(projectID: projectID, documentID: documentID, text: "Confirmed\n", version: 3, accepts: true)
        var choices = [accepted, interrupted, replacement].makeIterator()
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
                                     makeChannel: { choices.next()! }, authenticate: { _ in }, notify: {})
        await sync.start()
        XCTAssertTrue(sync.connected, sync.issue ?? "")
        XCTAssertTrue(library.liveOwned.contains(connection.id))
        try await accepted.pushRemote("Collaborator\n")
        try await waitUntil { project.buffers["main.tex"] == "Collaborator\n" }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Collaborator\n")
        project.updateBuffer("main.tex", to: "Confirmed\n")
        sync.edited()
        try await waitUntil { sync.pending == 0 }
        let acceptedCount = await accepted.writes
        XCTAssertEqual(acceptedCount, 1)
        await sync.stop()

        await sync.start()
        XCTAssertTrue(sync.connected)
        project.updateBuffer("main.tex", to: "Unconfirmed\n")
        sync.edited()
        try await waitUntil { sync.reconnecting }
        let interruptedCount = await interrupted.writes
        XCTAssertEqual(interruptedCount, 1)

        try await waitUntil { sync.safeToSwitch }
        XCTAssertNil(sync.issue)
        let replayCount = await replacement.writes
        XCTAssertEqual(replayCount, 0)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Confirmed\n")
        try assertRecovery(sync, path: file.lastPathComponent, text: "Unconfirmed\n")
        await sync.stop()
    }

    @MainActor func testConfirmationCanIncludeAnIndependentCollaboratorEdit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "main.tex"
        let base = "First section\n\nLast section\n"
        let local = "My first section\n\nLast section\n"
        let combined = "My first section\n\nTheir last section\n"
        try base.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        let library = OverleafLibrary(directory: root.appendingPathComponent("library"))
        let projectID = String(repeating: "1", count: 24), documentID = String(repeating: "2", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let channel = TestChannel(projectID: projectID, documentID: documentID, text: base, accepts: true,
                                  textAfterConcurrentEdit: combined)
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
                                     makeChannel: { channel }, authenticate: { _ in }, notify: {})
        await sync.start()
        project.updateBuffer(path, to: local)
        sync.edited()
        try await waitUntil { sync.safeToSwitch && project.buffers[path] == combined }
        let writes = await channel.writes
        XCTAssertEqual(writes, 1)
        XCTAssertNil(sync.recoveredDraftsDirectory)
        await sync.stop()
    }

    @MainActor func testReconnectionMergesIndependentSectionsOfOneFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "main.tex"
        let base = "Introduction before.\n\nMethods unchanged.\n\nConclusion before.\n"
        let local = "Introduction before.\n\nMethods unchanged.\n\nConclusion from remile.\n"
        let remote = "Introduction from Overleaf.\n\nMethods unchanged.\n\nConclusion before.\n"
        let expected = "Introduction from Overleaf.\n\nMethods unchanged.\n\nConclusion from remile.\n"
        try base.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        let library = OverleafLibrary(directory: root.appendingPathComponent("library"))
        let projectID = String(repeating: "1", count: 24), documentID = String(repeating: "2", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let interrupted = TestChannel(projectID: projectID, documentID: documentID, text: base, accepts: false)
        let resumed = TestChannel(projectID: projectID, documentID: documentID, text: remote, version: 2, accepts: true)
        var choices = [interrupted, resumed].makeIterator()
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
                                     makeChannel: { choices.next()! }, authenticate: { _ in }, notify: {})
        await sync.start()
        project.updateBuffer(path, to: local)
        sync.edited()
        try await waitUntil { sync.reconnecting }
        try await waitUntil { sync.safeToSwitch && project.buffers[path] == expected }
        let saved = try await resumed.join(documentID)
        let resumedWrites = await resumed.writes
        XCTAssertEqual(saved.text, expected)
        XCTAssertEqual(resumedWrites, 1)
        XCTAssertNil(sync.recoveredDraftsDirectory)
        await sync.stop()
    }

    @MainActor func testIncomingEditMergesAfterSavingAndContinuingToType() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = folder.appendingPathComponent("Source")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = "main.tex"
        let base = "Introduction before.\n\nMethods unchanged.\n\nConclusion before.\n"
        let local = "Introduction before.\n\nMethods unchanged.\n\nConclusion continued.\n"
        let remote = "Introduction from Overleaf.\n\nMethods unchanged.\n\nConclusion before.\n"
        let expected = "Introduction from Overleaf.\n\nMethods unchanged.\n\nConclusion continued.\n"
        try base.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        let library = OverleafLibrary(directory: folder.appendingPathComponent("Library"))
        let projectID = String(repeating: "1", count: 24), documentID = String(repeating: "2", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let channel = TestChannel(projectID: projectID, documentID: documentID, text: base, accepts: true)
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
                                     makeChannel: { channel }, authenticate: { _ in }, notify: {})
        await sync.start()
        project.updateBuffer(path, to: base.replacingOccurrences(of: "Conclusion before.", with: "Conclusion draft."))
        XCTAssertTrue(project.save())
        project.updateBuffer(path, to: local)
        let fileRevision = project.fileRevision
        project.compiling = true
        try await project.refreshFileTree()
        XCTAssertEqual(project.fileRevision, fileRevision)
        sync.edited()
        try await channel.pushRemote(remote)
        try await waitUntil { sync.safeToSwitch && project.buffers[path] == expected }
        let server = try await channel.join(documentID)
        XCTAssertEqual(server.text, expected)
        XCTAssertNil(sync.recoveredDraftsDirectory)
        project.compiling = false
        await sync.stop()
    }

    @MainActor func testMissingRemoteRevisionRecoversAutomatically() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "main.tex", base = "Introduction before.\n\nConclusion before.\n"
        let latest = "Introduction completed by Overleaf.\n\nConclusion before.\n"
        try base.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        let library = OverleafLibrary(directory: root.appendingPathComponent("library"))
        let projectID = String(repeating: "1", count: 24), documentID = String(repeating: "2", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let first = TestChannel(projectID: projectID, documentID: documentID, text: base, accepts: true)
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
                                     makeChannel: { first }, authenticate: { _ in }, notify: {})
        await sync.start()
        try await first.pushRemote("First Overleaf edit.\n\nConclusion before.\n", notify: false)
        try await first.pushRemote(latest)
        try await waitUntil { sync.safeToSwitch && project.buffers[path] == latest }
        let writes = await first.writes
        let joins = await first.joins
        XCTAssertEqual(writes, 0)
        XCTAssertEqual(joins, 2)
        XCTAssertFalse(sync.reconnecting)
        XCTAssertNil(sync.recoveredDraftsDirectory)
        await sync.stop()
    }

    @MainActor func testOverlappingPartUsesOverleafAndIndependentLocalPartStillSyncs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "main.tex"
        let base = "Original.\n\nMethods unchanged.\n\nConclusion before.\n"
        let local = "My draft.\n\nMethods unchanged.\n\nConclusion from remile.\n"
        let remote = "Collaborator’s draft.\n\nMethods unchanged.\n\nConclusion before.\n"
        let expected = "Collaborator’s draft.\n\nMethods unchanged.\n\nConclusion from remile.\n"
        let source = root.appendingPathComponent(path)
        try base.write(to: source, atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        project.keepsOverleafDrafts = true
        let library = OverleafLibrary(directory: root.appendingPathComponent("library"))
        let projectID = String(repeating: "1", count: 24), documentID = String(repeating: "2", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let channel = TestChannel(projectID: projectID, documentID: documentID, text: base, accepts: true)
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
                                     makeChannel: { channel }, authenticate: { _ in }, notify: {})
        await sync.start()
        XCTAssertTrue(sync.connected)
        project.updateBuffer(path, to: local)
        sync.edited()
        try await channel.pushRemote(remote)
        try await waitUntil { sync.safeToSwitch && project.buffers[path] == expected }
        let current = try await channel.join(documentID)
        let writes = await channel.writes
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(current.text, expected)
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), expected)
        XCTAssertNil(sync.issue)
        try assertRecovery(sync, path: path, text: local)
        await sync.stop()
    }

    @MainActor private func assertRecovery(_ sync: OverleafCloudSync, path: String, text: String) throws {
        let directory = try XCTUnwrap(sync.recoveredDraftsDirectory)
        let manager = FileManager.default
        let copies = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let name = (path as NSString).lastPathComponent
        let matchingCopy = try copies.contains { folder in
            let file = folder.appendingPathComponent(name)
            guard manager.fileExists(atPath: file.path) else { return false }
            return try Data(contentsOf: file) == Data(text.utf8)
        }
        XCTAssertTrue(matchingCopy, "Missing recovered contents for \(path)")
    }

    @MainActor func testFirstLocalEditSyncsAndIdleConnectionRecovers() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "main.tex"
        let base = "Original\n"
        let draft = "Local draft\n"
        try base.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        let library = OverleafLibrary(directory: root.appendingPathComponent("library"))
        let projectID = String(repeating: "1", count: 24), documentID = String(repeating: "2", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let initial = TestChannel(projectID: projectID, documentID: documentID, text: base, accepts: true)
        let resumed = TestChannel(projectID: projectID, documentID: documentID, text: draft, version: 2, accepts: true)
        var choices = [initial, resumed].makeIterator()
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
                                     makeChannel: { choices.next()! }, authenticate: { _ in }, notify: {})
        project.updateBuffer(path, to: draft)
        await sync.start()
        XCTAssertTrue(sync.connected, sync.issue ?? "")
        try await waitUntil { sync.pending == 0 }
        let initialWrites = await initial.writes
        XCTAssertEqual(initialWrites, 1)

        await initial.stop()
        try await waitUntil { sync.reconnecting }
        try await waitUntil { sync.connected }
        XCTAssertFalse(sync.reconnecting)
        let resumedWrites = await resumed.writes
        XCTAssertEqual(resumedWrites, 0)
        try await resumed.pushRemote("Collaborator after reconnect\n")
        try await waitUntil { project.buffers[path] == "Collaborator after reconnect\n" }
        await sync.stop()
        XCTAssertFalse(library.liveOwned.contains(connection.id))
    }

    @MainActor func testClosingSendsSavedEditAndWaitsForConfirmation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "main.tex"
        let base = "Original\n"
        let lastEdit = "Last edit before closing\n"
        try base.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        project.keepsOverleafDrafts = true
        let library = OverleafLibrary(directory: root.appendingPathComponent("library"))
        let projectID = String(repeating: "1", count: 24), documentID = String(repeating: "2", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let channel = TestChannel(projectID: projectID, documentID: documentID, text: base, accepts: true)
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
                                     makeChannel: { channel }, authenticate: { _ in }, notify: {})
        await sync.start()
        XCTAssertTrue(sync.connected, sync.issue ?? "")
        project.updateBuffer(path, to: lastEdit)
        XCTAssertTrue(project.confirmLeaving())
        XCTAssertFalse(project.dirty)
        XCTAssertEqual(sync.pending, 1)

        await sync.finishPendingEdits()

        let writes = await channel.writes
        let saved = try await channel.join(documentID)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(saved.text, lastEdit)
        XCTAssertEqual(sync.pending, 0)
        await sync.stop()
    }

    @MainActor func testOtherFileEditsAndUploadsWhileWritingThenReconnectWithoutReplay() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let working = root.appendingPathComponent("Working")
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "First section\n".write(to: working.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try "Second section\n".write(to: working.appendingPathComponent("other.tex"), atomically: true, encoding: .utf8)
        let project = try TeXProject(working, historyEnabled: false)
        let library = OverleafLibrary(directory: root.appendingPathComponent("Library"))
        let projectID = String(repeating: "1", count: 24), mainID = String(repeating: "2", count: 24)
        let otherID = String(repeating: "3", count: 24), figureID = String(repeating: "4", count: 24)
        let figure = Data("%PDF-1.4 fixture".utf8)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let first = TestChannel(projectID: projectID, documentID: mainID, text: "First section\n",
                                accepts: true, holdConfirmation: true)
        let reopened = TestChannel(projectID: projectID, documentID: mainID, text: "My first section revised\n", version: 3, accepts: true)
        await first.addDocument(otherID, named: "other.tex", text: "Second section\n")
        await reopened.addDocument(otherID, named: "other.tex", text: "Their second section\n", version: 2)
        await reopened.addAttachment(figureID, named: "figure.pdf")
        var channels = [first, reopened].makeIterator()
        var downloads = 0
        let (ready, release) = AsyncStream<Void>.makeStream()
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
                                     makeChannel: { channels.next()! }, authenticate: { _ in },
                                     loadAttachments: { paths, _ in
                                         XCTAssertEqual(paths, ["figure.pdf"])
                                         downloads += 1
                                         for await _ in ready { break }
                                         return ["figure.pdf": figure]
                                     }, notify: {})
        await sync.start()
        XCTAssertTrue(sync.connected, sync.issue ?? "")
        project.updateBuffer("main.tex", to: "My first section\n")
        sync.edited()
        try await waitUntilAsync { await first.writes == 1 }
        XCTAssertEqual(sync.pending, 1)

        try await first.pushRemote("Their second section\n", document: otherID)
        await first.addAttachment(figureID, named: "figure.pdf", notify: true)
        try await waitUntil { downloads == 1 && project.buffers["other.tex"] == "Their second section\n" }
        await first.confirm(mainID)
        try await waitUntil { sync.pending == 0 }
        XCTAssertFalse(project.treeFiles.contains("figure.pdf"))
        XCTAssertFalse(sync.safeToSwitch)
        project.updateBuffer("main.tex", to: "My first section revised\n")
        sync.edited()
        try await waitUntilAsync { await first.writes == 2 }
        release.yield(()); release.finish()
        try await waitUntil { project.treeFiles.contains("figure.pdf") }
        XCTAssertTrue(sync.connected, sync.issue ?? "")
        XCTAssertEqual(sync.pending, 1)
        XCTAssertEqual(try Data(contentsOf: working.appendingPathComponent("figure.pdf")), figure)

        await first.stop()
        try await waitUntil { sync.safeToSwitch }
        let replayed = await reopened.writes
        XCTAssertEqual(replayed, 0)
        XCTAssertEqual(downloads, 1)
        XCTAssertEqual(project.buffers["main.tex"], "My first section revised\n")
        XCTAssertEqual(project.buffers["other.tex"], "Their second section\n")
        XCTAssertNil(sync.recoveredDraftsDirectory)
        await sync.stop()
    }

    @MainActor func testRemoteRenameKeepsEditorAndUnconfirmedEditThenDeleteKeepsRecovery() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let working = root.appendingPathComponent("Working")
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "Main\n".write(to: working.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try "Section\n".write(to: working.appendingPathComponent("old.tex"), atomically: true, encoding: .utf8)
        let project = try TeXProject(working, historyEnabled: false)
        let library = OverleafLibrary(directory: root.appendingPathComponent("Library"))
        let projectID = String(repeating: "1", count: 24), mainID = String(repeating: "2", count: 24)
        let sectionID = String(repeating: "3", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let channel = TestChannel(projectID: projectID, documentID: mainID, text: "Main\n", accepts: true, holdConfirmation: true)
        await channel.addDocument(sectionID, named: "old.tex", text: "Section\n")
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
                                     makeChannel: { channel }, authenticate: { _ in }, notify: {})
        await sync.start()
        XCTAssertTrue(sync.connected, sync.issue ?? "")
        project.selected = "old.tex"
        project.updateBuffer("old.tex", to: "Edited section\n")
        sync.edited()
        try await waitUntilAsync { await channel.writes == 1 }
        await channel.rename(sectionID, to: "renamed.tex")
        try await waitUntil { project.selected == "renamed.tex" }
        XCTAssertTrue(sync.connected)
        XCTAssertEqual(sync.pending, 1)
        XCTAssertEqual(project.buffers["renamed.tex"], "Edited section\n")
        XCTAssertNil(project.buffers["old.tex"])
        await channel.remove(sectionID)
        try await waitUntil { project.buffers["renamed.tex"] == nil && sync.safeToSwitch }
        XCTAssertTrue(sync.connected)
        try assertRecovery(sync, path: "renamed.tex", text: "Edited section\n")
        await sync.stop()
    }

    @MainActor func testOversizedLocalSourceHoldsOnlyItsFileAndRebasesAfterShrinking() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let working = root.appendingPathComponent("Working")
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let base = "First section\nSecond section\n"
        let oversized = String(repeating: "a", count: OverleafSource.textLimit + 1)
        try base.write(to: working.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try "Other section\n".write(to: working.appendingPathComponent("other.tex"), atomically: true, encoding: .utf8)
        let project = try TeXProject(working, historyEnabled: false)
        project.keepsOverleafDrafts = true
        let library = OverleafLibrary(directory: root.appendingPathComponent("Library"))
        let projectID = String(repeating: "1", count: 24), mainID = String(repeating: "2", count: 24)
        let otherID = String(repeating: "3", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let channel = TestChannel(projectID: projectID, documentID: mainID, text: base, accepts: true)
        await channel.addDocument(otherID, named: "other.tex", text: "Other section\n")
        var notices = 0
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
                                     makeChannel: { channel }, authenticate: { _ in }, notify: { notices += 1 })
        await sync.start()
        XCTAssertTrue(sync.connected, sync.issue ?? "")

        project.updateBuffer("main.tex", to: oversized)
        project.updateBuffer("other.tex", to: "Shared edit in the other file\n")
        sync.edited()
        try await waitUntil { sync.heldSourcePaths == ["main.tex"] && sync.pending == 1 }
        let sharedOther = try await channel.join(otherID)
        XCTAssertEqual(sharedOther.text, "Shared edit in the other file\n")
        XCTAssertTrue(sync.connected, sync.issue ?? "")
        XCTAssertFalse(sync.safeToSwitch)
        XCTAssertEqual(project.buffers["main.tex"]?.utf8.count, oversized.utf8.count)
        XCTAssertEqual(try String(contentsOf: working.appendingPathComponent("main.tex"), encoding: .utf8), base)

        let beforeRemote = notices
        try await channel.pushRemote("First section from Overleaf\nSecond section\n")
        try await waitUntil { notices > beforeRemote }
        XCTAssertEqual(project.buffers["main.tex"]?.utf8.count, oversized.utf8.count)
        project.updateBuffer("main.tex", to: "First section\nSecond section edited here\n")
        sync.edited()
        try await waitUntil { sync.safeToSwitch }
        let sharedMain = try await channel.join(mainID)
        XCTAssertEqual(sharedMain.text, "First section from Overleaf\nSecond section edited here\n")
        XCTAssertTrue(sync.heldSourcePaths.isEmpty)
        XCTAssertFalse(try OverleafDraft.hasEntries(working))
        await sync.stop()
    }

    @MainActor func testHeldSourceSurvivesReopeningAndARemoteRename() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let working = root.appendingPathComponent("Working")
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let base = "Original title\nOriginal text\n"
        let oversized = String(repeating: "a", count: OverleafSource.textLimit + 1)
        try base.write(to: working.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        let library = OverleafLibrary(directory: root.appendingPathComponent("Library"))
        let projectID = String(repeating: "1", count: 24), mainID = String(repeating: "2", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let initial = try TeXProject(working, historyEnabled: false)
        initial.keepsOverleafDrafts = true
        let channel = TestChannel(projectID: projectID, documentID: mainID, text: base, accepts: true)
        let first = OverleafCloudSync(project: initial, library: library, connection: connection,
                                      makeChannel: { channel }, authenticate: { _ in }, notify: {})
        await first.start()
        initial.updateBuffer("main.tex", to: oversized)
        first.edited()
        try await waitUntil { first.heldSourcePaths == ["main.tex"] }
        await first.stop()

        XCTAssertNil(try OverleafDraft.restore(working, keepHeldLiveSource: true))
        let reopened = try TeXProject(working, historyEnabled: false)
        reopened.keepsOverleafDrafts = true
        let remote = TestChannel(projectID: projectID, documentID: mainID,
                                 text: "Title edited in Overleaf\nOriginal text\n", version: 2, accepts: true)
        let resumed = OverleafCloudSync(project: reopened, library: library, connection: connection,
                                        makeChannel: { remote }, authenticate: { _ in }, notify: {})
        await resumed.start()
        XCTAssertTrue(resumed.connected, resumed.issue ?? "")
        XCTAssertEqual(resumed.heldSourcePaths, ["main.tex"])
        await remote.rename(mainID, to: "renamed.tex")
        try await waitUntil { resumed.heldSourcePaths == ["renamed.tex"] }
        XCTAssertEqual(reopened.buffers["renamed.tex"]?.utf8.count, oversized.utf8.count)
        XCTAssertNil(reopened.buffers["main.tex"])
        reopened.updateBuffer("renamed.tex", to: "Original title\nText edited here\n")
        resumed.edited()
        try await waitUntil { resumed.safeToSwitch }
        let shared = try await remote.join(mainID)
        XCTAssertEqual(shared.text, "Title edited in Overleaf\nText edited here\n")
        XCTAssertTrue(resumed.heldSourcePaths.isEmpty)
        await resumed.stop()
    }

    @MainActor func testAcknowledgementReleasesWriterWhenTheLocalSourceIsNowTooLarge() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let working = root.appendingPathComponent("Working")
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let base = "First section\n"
        let sent = "First section edited here\n"
        try base.write(to: working.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try "Other section\n".write(to: working.appendingPathComponent("other.tex"), atomically: true, encoding: .utf8)
        let project = try TeXProject(working, historyEnabled: false)
        let library = OverleafLibrary(directory: root.appendingPathComponent("Library"))
        let projectID = String(repeating: "1", count: 24), mainID = String(repeating: "2", count: 24)
        let otherID = String(repeating: "3", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let channel = TestChannel(projectID: projectID, documentID: mainID, text: base, accepts: true, holdConfirmation: true)
        await channel.addDocument(otherID, named: "other.tex", text: "Other section\n")
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
                                     makeChannel: { channel }, authenticate: { _ in }, notify: {})
        await sync.start()
        project.updateBuffer("main.tex", to: sent)
        sync.edited()
        try await waitUntilAsync { await channel.writes == 1 }
        project.updateBuffer("main.tex", to: sent + String(repeating: "a", count: OverleafSource.textLimit))
        project.updateBuffer("other.tex", to: "Another file edited here\n")
        sync.edited()
        await channel.confirm(mainID)
        try await waitUntilAsync { await channel.writes == 2 }
        await channel.confirm(otherID)
        try await waitUntil { sync.heldSourcePaths == ["main.tex"] && sync.pending == 1 }
        XCTAssertTrue(sync.connected, sync.issue ?? "")

        project.updateBuffer("main.tex", to: sent + "Continued writing.\n")
        sync.edited()
        try await waitUntilAsync { await channel.writes == 3 }
        await channel.confirm(mainID)
        try await waitUntil { sync.safeToSwitch }
        let shared = try await channel.join(mainID)
        XCTAssertEqual(shared.text, sent + "Continued writing.\n")
        await sync.stop()
    }

    @MainActor func testInterruptedAttachmentDownloadRetriesWithoutStoppingSourceSync() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let working = root.appendingPathComponent("Working")
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = working.appendingPathComponent("main.tex")
        try "Main\n".write(to: source, atomically: true, encoding: .utf8)
        let project = try TeXProject(working, historyEnabled: false)
        let library = OverleafLibrary(directory: root.appendingPathComponent("Library"))
        let projectID = String(repeating: "1", count: 24), mainID = String(repeating: "2", count: 24)
        let firstFigureID = String(repeating: "3", count: 24), secondFigureID = String(repeating: "4", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let channel = TestChannel(projectID: projectID, documentID: mainID, text: "Main\n", accepts: true)
        let firstFigure = Data("%PDF first".utf8), secondFigure = Data("%PDF second".utf8)
        let (ready, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var requests: [Set<String>] = []
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
                                     makeChannel: { channel }, authenticate: { _ in }, loadAttachments: { paths, _ in
            requests.append(paths)
            if requests.count == 1 { throw URLError(.networkConnectionLost) }
            for await _ in ready { break }
            return ["first.pdf": firstFigure, "second.pdf": secondFigure]
        }, notify: {})
        await sync.start()
        XCTAssertTrue(sync.connected, sync.issue ?? "")
        await channel.addAttachment(firstFigureID, named: "first.pdf", notify: true)
        try await waitUntil { requests.count == 1 }
        await channel.addAttachment(secondFigureID, named: "second.pdf", notify: true)
        try await channel.pushRemote("Their edit\n")
        try await waitUntil { project.buffers["main.tex"] == "Their edit\n" }
        project.updateBuffer("main.tex", to: "Their edit\nMy edit\n")
        sync.edited()
        try await waitUntilAsync { await channel.writes == 1 && sync.pending == 0 }
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "Their edit\nMy edit\n")
        XCTAssertFalse(project.treeFiles.contains("first.pdf"))
        XCTAssertNil(sync.issue)
        try await waitUntil { requests.count == 2 }
        release.yield(()); release.finish()
        try await waitUntil { sync.safeToSwitch && !sync.syncingFiles }
        XCTAssertEqual(requests, [["first.pdf"], ["first.pdf", "second.pdf"]])
        XCTAssertEqual(try Data(contentsOf: working.appendingPathComponent("first.pdf")), firstFigure)
        XCTAssertEqual(try Data(contentsOf: working.appendingPathComponent("second.pdf")), secondFigure)
        await sync.stop()
    }

    @MainActor func testAttachmentTransferRetryExcludesServerLimitsAndPermissions() {
        XCTAssertTrue(OverleafLiveDownload.canRetryTransfer(URLError(.timedOut)))
        XCTAssertFalse(OverleafLiveDownload.canRetryTransfer(OverleafWebClient.Failure.rateLimited))
        XCTAssertFalse(OverleafLiveDownload.canRetryTransfer(OverleafWebClient.Failure.permission))
        XCTAssertFalse(OverleafLiveDownload.canRetryTransfer(CancellationError()))
    }

    @MainActor func testReopenedProjectHoldsReplacedAttachmentForReviewAndKeepsOtherFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let working = root.appendingPathComponent("Working")
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "Main\n".write(to: working.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        let figure = working.appendingPathComponent("figure.pdf")
        let localOnly = working.appendingPathComponent("local.csv")
        let localSource = working.appendingPathComponent("results.tex")
        let original = Data("%PDF original".utf8), edited = Data("%PDF local".utf8), replacement = Data("%PDF replacement".utf8)
        let library = OverleafLibrary(directory: root.appendingPathComponent("Library"))
        let projectID = String(repeating: "1", count: 24), mainID = String(repeating: "2", count: 24)
        let first = TestChannel(projectID: projectID, documentID: mainID, text: "Main\n", accepts: true)
        let second = TestChannel(projectID: projectID, documentID: mainID, text: "Main\n", accepts: true)
        await first.addAttachment(String(repeating: "3", count: 24), named: "figure.pdf")
        await second.addAttachment(String(repeating: "4", count: 24), named: "figure.pdf")
        await second.addDocument(String(repeating: "5", count: 24), named: "results.tex", text: "New results\n")
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let firstProject = try TeXProject(working, historyEnabled: false)
        let firstSync = OverleafCloudSync(project: firstProject, library: library, connection: connection,
                                          makeChannel: { first }, authenticate: { _ in },
                                          loadAttachments: { _, _ in ["figure.pdf": original] }, notify: {})
        await firstSync.start()
        XCTAssertTrue(firstSync.safeToSwitch, firstSync.issue ?? "")
        XCTAssertEqual(try Data(contentsOf: figure), original)
        await firstSync.stop()

        try edited.write(to: figure, options: .atomic)
        try Data("local,data".utf8).write(to: localOnly, options: .atomic)
        try Data("Local results\n".utf8).write(to: localSource, options: .atomic)
        let secondProject = try TeXProject(working, historyEnabled: false)
        let secondSync = OverleafCloudSync(project: secondProject, library: library, connection: connection,
                                           makeChannel: { second }, authenticate: { _ in },
                                           loadAttachments: { paths, _ in
                                               XCTAssertEqual(paths, ["figure.pdf"])
                                               return ["figure.pdf": replacement]
                                           }, notify: {})
        await secondSync.start()
        XCTAssertTrue(secondSync.safeToSwitch, secondSync.issue ?? "")
        XCTAssertEqual(try Data(contentsOf: figure), edited)
        XCTAssertEqual(secondSync.reviewableAttachmentPaths, ["figure.pdf"])
        let review = try await secondSync.reviewAttachment("figure.pdf")
        XCTAssertEqual(review.overleaf, replacement)
        try await secondSync.resolveAttachment(review, useLocal: false)
        XCTAssertEqual(try Data(contentsOf: figure), replacement)
        XCTAssertEqual(try Data(contentsOf: localOnly), Data("local,data".utf8))
        XCTAssertEqual(secondProject.buffers["results.tex"], "New results\n")
        try assertRecovery(secondSync, path: "figure.pdf", text: String(decoding: edited, as: UTF8.self))
        try assertRecovery(secondSync, path: "results.tex", text: "Local results\n")
        await secondSync.stop()
    }

    @MainActor func testAttachmentChangesKeepTheirStatusAcrossReconnectAndPreserveLocalBytes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let working = root.appendingPathComponent("Working")
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("Main\n".utf8).write(to: working.appendingPathComponent("main.tex"))
        let path = "figure.pdf", file = working.appendingPathComponent(path)
        let original = Data("%PDF web".utf8), edited = Data("%PDF mac".utf8), replacement = Data("%PDF new".utf8)
        let projectID = String(repeating: "1", count: 24), mainID = String(repeating: "2", count: 24), fileID = String(repeating: "3", count: 24)
        let library = OverleafLibrary(directory: root.appendingPathComponent("Library"))
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let first = TestChannel(projectID: projectID, documentID: mainID, text: "Main\n", accepts: true)
        await first.addAttachment(fileID, named: path)
        let firstProject = try TeXProject(working, historyEnabled: false)
        let firstSync = OverleafCloudSync(project: firstProject, library: library, connection: connection,
                                          makeChannel: { first }, authenticate: { _ in },
                                          loadAttachments: { _, _ in [path: original] }, notify: {})
        await firstSync.start()
        XCTAssertFalse(firstSync.hasLocalFileChanges)
        let modified = try XCTUnwrap(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        try edited.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        await firstSync.checkLocalAttachments()
        XCTAssertTrue(firstSync.hasLocalFileChanges)
        XCTAssertTrue(firstSync.safeToSwitch)
        await firstSync.stop()

        let second = TestChannel(projectID: projectID, documentID: mainID, text: "Main\n", accepts: true)
        await second.addAttachment(fileID, named: path)
        let secondProject = try TeXProject(working, historyEnabled: false)
        var remoteBytes = original, downloads = 0
        let secondSync = OverleafCloudSync(project: secondProject, library: library, connection: connection,
                                           makeChannel: { second }, authenticate: { _ in }, loadAttachments: { paths, _ in
            XCTAssertEqual(paths, [path])
            downloads += 1
            return [path: remoteBytes]
        }, notify: {})
        await secondSync.start()
        XCTAssertEqual(downloads, 0)
        XCTAssertTrue(secondSync.hasLocalFileChanges)
        XCTAssertEqual(try Data(contentsOf: file), edited)
        XCTAssertEqual(secondSync.localFileChangePaths, [path])

        await secondSync.reconnect()
        try await waitUntil { downloads == 1 && secondSync.safeToSwitch }
        XCTAssertEqual(secondSync.localFileChangePaths, [path])
        XCTAssertEqual(try Data(contentsOf: file), edited)
        XCTAssertNil(secondSync.recoveredDraftsDirectory)

        remoteBytes = edited
        await secondSync.reconnect()
        try await waitUntil { downloads == 2 && secondSync.safeToSwitch }
        XCTAssertFalse(secondSync.hasLocalFileChanges, "An upload without a socket event should clear the warning on manual sync.")
        XCTAssertEqual(try Data(contentsOf: file), edited)
        XCTAssertNil(secondSync.recoveredDraftsDirectory)

        try original.write(to: file)
        await secondSync.checkLocalAttachments()
        XCTAssertTrue(secondSync.hasLocalFileChanges)
        await second.addAttachment(fileID, named: path, notify: true)
        try await waitUntil { downloads == 3 && secondSync.safeToSwitch }
        XCTAssertTrue(secondSync.hasLocalFileChanges)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertNil(secondSync.recoveredDraftsDirectory)

        remoteBytes = replacement
        await second.addAttachment(fileID, named: path, notify: true)
        try await waitUntil { downloads == 4 && secondSync.safeToSwitch }
        XCTAssertTrue(secondSync.hasLocalFileChanges)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertNil(secondSync.recoveredDraftsDirectory)
        let review = try await secondSync.reviewAttachment(path)
        try await secondSync.resolveAttachment(review, useLocal: false)
        XCTAssertFalse(secondSync.hasLocalFileChanges)
        XCTAssertEqual(try Data(contentsOf: file), replacement)
        try assertRecovery(secondSync, path: path, text: String(decoding: original, as: UTF8.self))
        await secondSync.stop()
    }

    func testAttachmentScanStreamsWholeFilesAndRefreshesChangedFingerprints() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let names = ["first.pdf", "second.pdf", "third.pdf", "empty.pdf"]
        var bytes = Data(repeating: 0x41, count: 2 * 1024 * 1024 + 17)
        for name in names {
            try (name == "empty.pdf" ? Data() : bytes).write(to: root.appendingPathComponent(name))
        }
        let first = try await OverleafLiveAttachmentScan.scan(paths: names, root: root, cached: [:])
        XCTAssertEqual(first.count, names.count)
        XCTAssertEqual(first["empty.pdf"]?.digest, try OverleafLiveAttachmentScan.digest(Data()))
        let original = try OverleafLiveAttachmentScan.digest(bytes)
        XCTAssertEqual(first["first.pdf"]?.digest, original)

        bytes[bytes.count - 1] = 0x42
        try bytes.write(to: root.appendingPathComponent("first.pdf"), options: .atomic)
        let updated = try await OverleafLiveAttachmentScan.scan(paths: names, root: root, cached: first)
        XCTAssertEqual(updated["first.pdf"]?.digest, try OverleafLiveAttachmentScan.digest(bytes))
        XCTAssertEqual(updated["third.pdf"]?.digest, original)
    }

    @MainActor func testQueuedAttachmentReplacementAndDeletionConfirmAfterReconnect() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = scratch.appendingPathComponent("Working")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let path = "figure.pdf", file = root.appendingPathComponent(path)
        let original = Data("%PDF original".utf8), replacement = Data("%PDF replacement".utf8)
        let projectID = String(repeating: "1", count: 24), mainID = String(repeating: "2", count: 24)
        let oldID = String(repeating: "3", count: 24), newID = String(repeating: "4", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let library = OverleafLibrary(directory: scratch.appendingPathComponent("Library"))
        try Data("Main\n".utf8).write(to: root.appendingPathComponent("main.tex"))
        try replacement.write(to: file)
        let before = try OverleafLiveAttachmentScan.digest(original)
        let after = try OverleafLiveAttachmentScan.digest(replacement)
        try OverleafFileChanges.set(.init(before: before, after: after), at: path, root: root)

        let originalChannel = TestChannel(projectID: projectID, documentID: mainID, text: "Main\n", accepts: true)
        let replacedChannel = TestChannel(projectID: projectID, documentID: mainID, text: "Main\n", accepts: true)
        let deletedChannel = TestChannel(projectID: projectID, documentID: mainID, text: "Main\n", accepts: true)
        await originalChannel.addAttachment(oldID, named: path)
        await replacedChannel.addAttachment(newID, named: path)
        let project = try TeXProject(root, historyEnabled: false)
        var remoteBytes = original
        var joins = [originalChannel, replacedChannel, deletedChannel]
        var operations: [String] = []
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
            makeChannel: { joins.removeFirst() }, authenticate: { _ in },
            loadAttachments: { paths, _ in
                XCTAssertEqual(paths, [path])
                return [path: remoteBytes]
            },
            writeAttachment: { _, id, folder, name, bytes in
                XCTAssertEqual(folder, projectID)
                XCTAssertEqual(name, path)
                operations.append(id)
                if id == oldID {
                    XCTAssertEqual(bytes, replacement)
                    remoteBytes = replacement
                    throw URLError(.networkConnectionLost)
                }
                XCTAssertNil(bytes)
            }, notify: {})
        await sync.start()
        XCTAssertEqual(try Data(contentsOf: file), replacement)
        await sync.publishLocalFileChanges()
        XCTAssertEqual(operations, [oldID])
        XCTAssertNotNil(try OverleafFileChanges.read(root)[path])
        await sync.reconnect()
        XCTAssertEqual(operations, [oldID], "A lost reply must not send the replacement twice.")
        XCTAssertTrue(try OverleafFileChanges.read(root).isEmpty)
        XCTAssertFalse(sync.hasLocalFileChanges)

        try OverleafFileChanges.set(.init(before: after, after: nil), at: path, root: root)
        try FileManager.default.removeItem(at: file)
        try await project.refreshFileTree()
        sync.edited()
        await sync.publishLocalFileChanges()
        await sync.publishLocalFileChanges()
        XCTAssertEqual(operations, [oldID, newID])
        XCTAssertTrue(try OverleafFileChanges.read(root).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(sync.hasLocalFileChanges)
        await sync.stop()
    }

    @MainActor func testAttachmentChangedOnOverleafBeforeWriteIsHeld() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "figure.pdf", file = root.appendingPathComponent(path)
        let original = Data("%PDF original".utf8), replacement = Data("%PDF replacement".utf8)
        let projectID = String(repeating: "1", count: 24), mainID = String(repeating: "2", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let channel = TestChannel(projectID: projectID, documentID: mainID, text: "Main\n", accepts: true)
        await channel.addAttachment(String(repeating: "3", count: 24), named: path)
        let library = OverleafLibrary(directory: root.appendingPathComponent(".library"))
        try Data("Main\n".utf8).write(to: root.appendingPathComponent("main.tex"))
        try replacement.write(to: file)
        try OverleafFileChanges.set(.init(before: OverleafLiveAttachmentScan.digest(original),
                                          after: OverleafLiveAttachmentScan.digest(replacement)), at: path, root: root)
        let project = try TeXProject(root, historyEnabled: false)
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
            makeChannel: { channel }, authenticate: { _ in },
            loadAttachments: { _, _ in [path: Data("%PDF colleague".utf8)] },
            writeAttachment: { _, _, _, _, _ in XCTFail("Preserve the collaborator's file.") }, notify: {})
        await sync.start()
        await sync.publishLocalFileChanges()
        XCTAssertEqual(try Data(contentsOf: file), replacement)
        XCTAssertNotNil(try OverleafFileChanges.read(root)[path])
        XCTAssertTrue(sync.fileChangeIssue?.contains(path) == true)
        await sync.stop()
    }

    @MainActor func testAttachmentReviewRejectsStaleChoiceAndKeepsEitherCopy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "figure.pdf", file = root.appendingPathComponent(path)
        let local = Data("%PDF from Mac".utf8), incoming = Data("%PDF from Overleaf".utf8)
        let projectID = String(repeating: "1", count: 24), mainID = String(repeating: "2", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let channel = TestChannel(projectID: projectID, documentID: mainID, text: "Main\n", accepts: true)
        await channel.addAttachment(String(repeating: "3", count: 24), named: path)
        let library = OverleafLibrary(directory: root.appendingPathComponent(".library"))
        try Data("Main\n".utf8).write(to: root.appendingPathComponent("main.tex"))
        try local.write(to: file)
        let project = try TeXProject(root, historyEnabled: false)
        var remote = incoming
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
            makeChannel: { channel }, authenticate: { _ in },
            loadAttachments: { _, _ in [path: remote] },
            writeAttachment: { _, _, _, _, _ in XCTFail("Only the selected, queued copy may be sent by the sender.") }, notify: {})
        await sync.start()
        XCTAssertEqual(sync.reviewableAttachmentPaths, [path])
        let first = try await sync.reviewAttachment(path)
        XCTAssertEqual(first.local, local)
        XCTAssertEqual(first.overleaf, incoming)

        remote = Data("%PDF collaborator".utf8)
        do {
            try await sync.resolveAttachment(first, useLocal: true)
            XCTFail("The server copy changed after review.")
        } catch {
            XCTAssertTrue(try OverleafFileChanges.read(root).isEmpty)
        }

        let reviewed = try await sync.reviewAttachment(path)
        try await sync.resolveAttachment(reviewed, useLocal: true)
        let queued = try XCTUnwrap(try OverleafFileChanges.read(root)[path])
        XCTAssertEqual(queued.before, try OverleafLiveAttachmentScan.digest(remote))
        XCTAssertEqual(queued.after, try OverleafLiveAttachmentScan.digest(local))
        XCTAssertEqual(try Data(contentsOf: file), local)

        let next = try await sync.reviewAttachment(path)
        try await sync.resolveAttachment(next, useLocal: false)
        XCTAssertEqual(try Data(contentsOf: file), remote)
        XCTAssertTrue(try OverleafFileChanges.read(root).isEmpty)
        XCTAssertTrue(sync.reviewableAttachmentPaths.isEmpty)
        XCTAssertNotNil(sync.recoveredDraftsDirectory)
        await sync.stop()
    }

    @MainActor func testWebUploadStartsSyncingAnExistingLocalSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let working = root.appendingPathComponent("Working")
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("Main\n".utf8).write(to: working.appendingPathComponent("main.tex"))
        let path = "section.tex"
        let local = "Local draft\n", remote = "Shared section\n"
        try Data(local.utf8).write(to: working.appendingPathComponent(path))
        let project = try TeXProject(working, historyEnabled: false)
        let library = OverleafLibrary(directory: root.appendingPathComponent("Library"))
        let projectID = String(repeating: "1", count: 24), mainID = String(repeating: "2", count: 24)
        let sectionID = String(repeating: "3", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let channel = TestChannel(projectID: projectID, documentID: mainID, text: "Main\n", accepts: true)
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
                                     makeChannel: { channel }, authenticate: { _ in }, notify: {})
        await sync.start()
        XCTAssertTrue(sync.hasLocalFileChanges)

        await channel.addDocument(sectionID, named: path, text: remote, notify: true)
        try await waitUntil { !sync.hasLocalFileChanges && sync.confirmsSource(remote, document: sectionID, path: path) }
        XCTAssertEqual(project.buffers[path], remote)
        try assertRecovery(sync, path: path, text: local)

        let edit = "Edited shared section\n"
        project.updateBuffer(path, to: edit)
        sync.edited()
        try await waitUntil { sync.confirmsSource(edit, document: sectionID, path: path) }
        let saved = try await channel.join(sectionID)
        XCTAssertEqual(saved.text, edit)
        await sync.stop()
    }

    @MainActor func testUnicodeNormalisationRemainsAnEditAndExactAcknowledgementSkipsSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let working = root.appendingPathComponent("Working")
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let before = "Cafe\u{301}\n"
        let after = "Caf\u{e9}\n"
        let file = working.appendingPathComponent("main.tex")
        try before.write(to: file, atomically: true, encoding: .utf8)
        let project = try TeXProject(working, historyEnabled: false)
        let library = OverleafLibrary(directory: root.appendingPathComponent("Library"))
        let projectID = String(repeating: "1", count: 24), documentID = String(repeating: "2", count: 24)
        let connection = OverleafConnection(id: UUID(), projectID: projectID, name: "Fixture", account: "Test", branch: "main")
        let channel = TestChannel(projectID: projectID, documentID: documentID, text: before, accepts: true)
        let sync = OverleafCloudSync(project: project, library: library, connection: connection,
                                     makeChannel: { channel }, authenticate: { _ in }, notify: {})
        await sync.start()
        project.updateBuffer("main.tex", to: after)
        XCTAssertTrue(project.dirty)
        try OverleafDraft.write(path: "main.tex", base: before, text: after, root: working)
        XCTAssertTrue(try OverleafDraft.hasEntries(working))
        sync.edited()
        try await waitUntil { sync.safeToSwitch }
        XCTAssertEqual(try Data(contentsOf: file), Data(after.utf8))
        let joins = await channel.joins
        XCTAssertEqual(joins, 1)
        let remote = try await channel.join(documentID)
        XCTAssertEqual(Data(remote.text.utf8), Data(after.utf8))
        XCTAssertTrue(sync.confirmsSource(after, document: documentID, path: "main.tex"))
        XCTAssertFalse(sync.confirmsSource(before, document: documentID, path: "main.tex"))
        XCTAssertFalse(sync.confirmsSource(after, document: projectID, path: "main.tex"))
        XCTAssertThrowsError(try OverleafLiveText.applying([.object(["p": .int(0), "d": .string("e\u{301}\u{323}")])],
                                                         to: "e\u{323}\u{301}"))
        let mixed = try OverleafSourceText.merge(base: before + "Second\n", local: after + "Second\n", remote: before + "Third\n")
        XCTAssertEqual(Data(mixed.utf8), Data((after + "Third\n").utf8))
        await sync.stop()
    }

    @MainActor private func waitUntilAsync(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

private actor TestChannel: OverleafLiveChannel {
    nonisolated let events: AsyncStream<OverleafLiveSocket.Event>
    private let output: AsyncStream<OverleafLiveSocket.Event>.Continuation
    private let projectID: String
    private let documentID: String
    private let accepts: Bool
    private let textAfterConcurrentEdit: String?
    private let holdConfirmation: Bool
    private let beforeConnect: @Sendable () async -> Void
    private var documents: [String: (name: String, snapshot: OverleafLive.Snapshot)] = [:]
    private var attachments: [String: String] = [:]
    private(set) var writes = 0
    private(set) var joins = 0
    private(set) var positions: [OverleafPosition] = []
    func beginPresence() -> String? { "my-session" }
    func sharePosition(_ position: OverleafPosition) { positions.append(position) }
    func presence(_ name: String, _ args: [OverleafLiveWire.JSON]) {
        output.yield(.init(name: name, args: args))
    }

    init(projectID: String, documentID: String, text: String, version: Int = 1, accepts: Bool, textAfterConcurrentEdit: String? = nil,
         holdConfirmation: Bool = false, beforeConnect: @escaping @Sendable () async -> Void = {}) {
        self.projectID = projectID; self.documentID = documentID; self.accepts = accepts
        self.textAfterConcurrentEdit = textAfterConcurrentEdit
        self.holdConfirmation = holdConfirmation
        self.beforeConnect = beforeConnect
        documents[documentID] = ("main.tex", .init(version: version, text: text))
        let stream = AsyncStream<OverleafLiveSocket.Event>.makeStream()
        events = stream.stream; output = stream.continuation
    }
    private func entity(_ id: String, _ name: String) -> OverleafLiveWire.JSON {
        .object(["name": .string(name), "_id": .string(id)])
    }

    func connect() async -> OverleafLiveWire.JSON {
        await beforeConnect()
        return .object(["_id": .string(projectID), "rootFolder": .array([
            .object(["docs": .array(documents.map { entity($0.key, $0.value.name) }),
                     "fileRefs": .array(attachments.map { entity($0.key, $0.value) })])
        ])])
    }
    func addDocument(_ id: String, named name: String, text: String, version: Int = 1, notify: Bool = false) {
        documents[id] = (name, .init(version: version, text: text))
        if notify { output.yield(.init(name: "reciveNewDoc", args: [.string(projectID), entity(id, name)])) }
    }
    func addAttachment(_ id: String, named name: String, notify: Bool = false) {
        attachments[id] = name
        if notify { output.yield(.init(name: "reciveNewFile", args: [.string(projectID), entity(id, name)])) }
    }
    func rename(_ id: String, to name: String) {
        documents[id]?.name = name
        output.yield(.init(name: "reciveEntityRename", args: [.string(id), .string(name)]))
    }
    func remove(_ id: String) {
        documents[id] = nil
        output.yield(.init(name: "removeEntity", args: [.string(id)]))
    }
    func join(_ document: String) throws -> OverleafLive.Snapshot {
        joins += 1
        guard let entry = documents[document] else { throw OverleafLiveWire.Failure.protocolMismatch }
        return entry.snapshot
    }
    func leave(_ document: String) {}
    func submit(_ operation: OverleafLive.Submission) throws {
        writes += 1
        guard accepts else { output.finish(); return }
        guard var entry = documents[operation.key.document] else { throw OverleafLiveWire.Failure.protocolMismatch }
        entry.snapshot = .init(version: operation.baseVersion + (textAfterConcurrentEdit == nil ? 1 : 2),
                               text: textAfterConcurrentEdit ?? operation.after)
        documents[operation.key.document] = entry
        if !holdConfirmation { confirm(operation.key.document) }
    }
    func confirm(_ document: String) {
        guard let value = documents[document] else { return }
        output.yield(.init(name: "otUpdateApplied", args: [
            .object(["doc": .string(document), "v": .int(value.snapshot.version - 1)])
        ]))
    }
    func pushRemote(_ text: String, notify: Bool = true, document: String? = nil) throws {
        let id = document ?? documentID
        guard var entry = documents[id] else { throw OverleafLiveWire.Failure.protocolMismatch }
        let snapshot = entry.snapshot
        let key = OverleafLive.Key(profile: UUID(), project: projectID, document: id)
        let operation = OverleafLive.Submission(key: key, baseVersion: snapshot.version,
                                                edit: try .between(snapshot.text, text), after: text)
        if notify { output.yield(.init(name: "otUpdateApplied", args: [OverleafLiveWire.update(operation)])) }
        entry.snapshot = .init(version: snapshot.version + 1, text: text)
        documents[id] = entry
    }
    func stop() { output.finish() }
}
