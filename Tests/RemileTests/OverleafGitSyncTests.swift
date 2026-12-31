import Foundation
import PDFKit
import XCTest
@testable import Remile

final class OverleafGitSyncTests: XCTestCase {
    func testConnectingGitKeepsTheWorkingCopyAndRecoveredDrafts() throws {
        try fixture { local, _, remote, connection in
            let manager = FileManager.default
            let metadata = local.appendingPathComponent(".git")
            try manager.removeItem(at: metadata)
            let source = local.appendingPathComponent("main.tex")
            let original = try Data(contentsOf: source)
            let recovered = metadata.appendingPathComponent("remile-draft-recovery/recovered.tex")
            try manager.createDirectory(at: recovered.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("Saved draft".utf8).write(to: recovered)
            let hiddenFile = local.appendingPathComponent(".personal")
            try Data("Local settings".utf8).write(to: hiddenFile)

            let clone = local.deletingLastPathComponent().appendingPathComponent("clone")
            XCTAssertEqual(try OverleafGit.clone(connection, root: clone, transport: remote.path), "main")
            try Data("An unsynced edit".utf8).write(to: source)
            XCTAssertThrowsError(try OverleafGit.verifyLocalSource(root: local, clone: clone))
            XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "An unsynced edit")
            XCTAssertFalse(manager.fileExists(atPath: metadata.appendingPathComponent("HEAD").path))

            try original.write(to: source)
            try OverleafGit.verifyLocalSource(root: local, clone: clone)
            XCTAssertThrowsError(try OverleafGit.installGitMetadata(root: local, clone: clone, remote: remote.path) {
                throw CocoaError(.fileWriteNoPermission)
            })
            XCTAssertFalse(OverleafGit.hasCheckout(local))
            XCTAssertEqual(try String(contentsOf: recovered, encoding: .utf8), "Saved draft")
            try manager.removeItem(at: clone)
            _ = try OverleafGit.clone(connection, root: clone, transport: remote.path)
            try OverleafGit.verifyLocalSource(root: local, clone: clone)
            var persisted = false
            try OverleafGit.installGitMetadata(root: local, clone: clone, remote: remote.path) { persisted = true }
            XCTAssertTrue(persisted)
            XCTAssertEqual(try Data(contentsOf: source), original)
            XCTAssertEqual(try String(contentsOf: recovered, encoding: .utf8), "Saved draft")
            XCTAssertEqual(try String(contentsOf: hiddenFile, encoding: .utf8), "Local settings")
            XCTAssertEqual(try OverleafGit.head(local), try git(["rev-parse", "main"], remote))
        }
    }

    @MainActor func testOpeningAnExistingProjectReusesItsCheckout() async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let profile = UUID()
        let account = OverleafLibrary.Account(id: profile, name: "Test")
        let connection = OverleafConnection(id: UUID(), profileID: profile, projectID: String(repeating: "a", count: 24),
                                             name: "Fixture", account: account.name, branch: "main")
        let root = OverleafLibrary.projectRoot(connection, directory: directory)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        _ = try git(["init", "--initial-branch=main"], root)
        let source = root.appendingPathComponent("main.tex")
        try Data("Local draft".utf8).write(to: source)
        try JSONEncoder().encode([account]).write(to: directory.appendingPathComponent("accounts.json"))
        try JSONEncoder().encode([connection]).write(to: directory.appendingPathComponent("projects.json"))
        let library = OverleafLibrary(directory: directory)

        let opened = await library.connect(url: connection.webURL.absoluteString, name: "Remote title", profile: profile)
        XCTAssertEqual(opened, connection)
        XCTAssertEqual(library.projects, [connection])
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "Local draft")

        let unavailable = await library.connect(url: connection.webURL.absoluteString, name: "Fixture", profile: UUID())
        XCTAssertNil(unavailable)
        XCTAssertEqual(library.projects, [connection])
    }

    @MainActor func testOpeningRecoversWebSocketDraftsWithoutChangingTheWorkingCopy() async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let profile = UUID()
        let projectID = String(repeating: "a", count: 24)
        let connection = OverleafConnection(id: UUID(), profileID: profile, projectID: projectID,
                                             name: "Fixture", account: "Test", branch: "main")
        let root = OverleafLibrary.projectRoot(connection, directory: directory)
        let journal = directory.appendingPathComponent("CloudWebSocket/\(profile.uuidString)/\(projectID)")
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        try manager.createDirectory(at: journal, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("main.tex")
        try Data("Working copy".utf8).write(to: source)

        func checkpoint(_ digit: String, profile: UUID, path: String = "main.tex",
                        submission: String? = nil, local: String? = nil) throws -> URL {
            let document = String(repeating: digit, count: 24)
            let file = journal.appendingPathComponent(document + ".json")
            let key = OverleafSource.Key(profile: profile, project: projectID, document: document)
            let confirmed = "Confirmed"
            var entry: [String: Any] = [
                "schemaVersion": 2, "path": path,
                "key": ["profile": profile.uuidString, "project": projectID, "document": document],
                "base": ["version": 3, "text": confirmed]
            ]
            if let submission {
                let edit = try OverleafSource.Edit.between(confirmed, submission)
                entry["inFlight"] = [
                    "key": try JSONSerialization.jsonObject(with: JSONEncoder().encode(key)), "baseVersion": 3,
                    "edit": try JSONSerialization.jsonObject(with: JSONEncoder().encode(edit)), "after": submission
                ]
            }
            entry["local"] = local
            try JSONSerialization.data(withJSONObject: entry).write(to: file)
            return file
        }
        let pending = try checkpoint("b", profile: profile, submission: "Pending WebSocket edit")
        _ = try checkpoint("c", profile: profile)
        _ = try checkpoint("d", profile: UUID(), submission: "Wrong account")
        _ = try checkpoint("e", profile: profile, path: "sections/appendix.tex", submission: "Sent edit", local: "Later typing")

        let library = OverleafLibrary(directory: directory)
        library.offlineMode = true
        let project = try TeXProject(root, historyEnabled: false)
        let workspace = OverleafOnlineWorkspace()
        await workspace.start(project: project, library: library, connection: connection)
        await workspace.retry()
        let recovered = try XCTUnwrap(workspace.recoveredDraftsDirectory)
        let versions = try manager.contentsOfDirectory(at: recovered, includingPropertiesForKeys: nil)
        let files = try versions.flatMap { try manager.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
        XCTAssertEqual(files.count, 2)
        let draft = try XCTUnwrap(files.first(where: { $0.lastPathComponent == "main.tex" }))
        let appendix = try XCTUnwrap(files.first(where: { $0.lastPathComponent == "appendix.tex" }))
        XCTAssertEqual(try String(contentsOf: draft, encoding: .utf8), "Pending WebSocket edit")
        XCTAssertEqual(try String(contentsOf: appendix, encoding: .utf8), "Later typing")
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "Working copy")
        XCTAssertTrue(manager.fileExists(atPath: pending.path))
        XCTAssertFalse(OverleafGit.hasCheckout(root))
        project.stop()
        await workspace.stop()
    }

    @MainActor func testConnectingGitReusesTheOpenWorkspace() async throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }
        let remote = folder.appendingPathComponent("remote.git")
        let seed = folder.appendingPathComponent("seed")
        _ = try git(["init", "--bare", "--initial-branch=main", remote.path], folder)
        _ = try git(["clone", remote.path, seed.path], folder)
        let source = "Same open source\n"
        try Data(source.utf8).write(to: seed.appendingPathComponent("main.tex"))
        try Data(source.utf8).write(to: seed.appendingPathComponent("chapter.tex"))
        _ = try git(["add", "."], seed); _ = try git(["commit", "-m", "Seed"], seed); _ = try git(["push"], seed)
        let remoteHead = try git(["rev-parse", "main"], remote)

        let directory = folder.appendingPathComponent("Library")
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24),
                                             name: "Fixture", account: "Test", branch: "master")
        let root = OverleafLibrary.projectRoot(connection, directory: directory)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode([connection]).write(to: directory.appendingPathComponent("projects.json"))
        try Data(source.utf8).write(to: root.appendingPathComponent("main.tex"))
        try Data(source.utf8).write(to: root.appendingPathComponent("chapter.tex"))
        let library = OverleafLibrary(directory: directory)
        let project = try TeXProject(root, historyEnabled: false)
        project.compiling = true
        project.selected = "chapter.tex"
        let workspace = OverleafOnlineWorkspace(transport: remote.path)
        await workspace.start(project: project, library: library, connection: connection)
        await workspace.retry(allowKeychainApproval: true)
        await workspace.retry()

        XCTAssertTrue(workspace.connected, workspace.issue ?? workspace.gitConnectionIssue ?? "")
        XCTAssertEqual(library.projects.first?.id, connection.id)
        XCTAssertEqual(library.projects.first?.branch, "main")
        XCTAssertTrue(OverleafGit.hasCheckout(root))
        XCTAssertEqual(project.selected, "chapter.tex")
        XCTAssertEqual(project.buffers["main.tex"], source)
        XCTAssertFalse(project.overleafEditingLocked)
        XCTAssertEqual(try git(["rev-parse", "main"], remote), remoteHead)
        let transfers = try XCTUnwrap(workspace.automationStatus["lastGitTransfers"] as? [[String: Any]])
        XCTAssertEqual(transfers.compactMap { $0["phase"] as? String }, ["fetch"])
        project.stop()
        await workspace.stop()
        UserDefaults.standard.removeObject(forKey: "overleaf.synced." + connection.id.uuidString)
    }

    @MainActor func testSyncScheduleBacksOffAndCoalescesEdits() {
        XCTAssertEqual((0...6).map { OverleafOnlineWorkspace.idleDelay(unchangedChecks: $0) }, [30, 30, 60, 60, 60, 60, 60])
        let start = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(OverleafOnlineWorkspace.editDeadline(first: start, last: start, attempt: .distantPast), start.addingTimeInterval(1))
        XCTAssertEqual(OverleafOnlineWorkspace.editDeadline(first: start, last: start.addingTimeInterval(1), attempt: .distantPast), start.addingTimeInterval(2))
        XCTAssertEqual(OverleafOnlineWorkspace.editDeadline(first: start, last: start.addingTimeInterval(30), attempt: .distantPast), start.addingTimeInterval(8))
        XCTAssertEqual(OverleafOnlineWorkspace.editDeadline(first: start, last: start, attempt: start), start.addingTimeInterval(8))
    }
    @MainActor func testCollaborationWindowAndForegroundChecksStayBounded() {
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(OverleafOnlineWorkspace.remoteDelay(unchangedChecks: 9, activeUntil: now.addingTimeInterval(1), now: now), 8)
        XCTAssertEqual(OverleafOnlineWorkspace.remoteDelay(unchangedChecks: 1, activeUntil: now, now: now), 30)
        XCTAssertEqual(OverleafOnlineWorkspace.remoteDelay(unchangedChecks: 9, activeUntil: now, now: now), 60)
        XCTAssertEqual(OverleafOnlineWorkspace.foregroundDeadline(now: now, attempt: now.addingTimeInterval(-2)), now.addingTimeInterval(13))
        XCTAssertEqual(OverleafOnlineWorkspace.foregroundDeadline(now: now, attempt: now.addingTimeInterval(-30)), now)
    }
    func testBrowserOverwriteAfterConfirmedPushKeepsPublishedDraft() throws {
        try fixture { local, browser, remote, connection in
            let file = local.appendingPathComponent("main.tex")
            let browserFile = browser.appendingPathComponent("main.tex")
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            let published = "Alpha mac\nBeta two\n"
            try published.write(to: file, atomically: true, encoding: .utf8)
            let sent = try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertEqual(try git(["show", "main:main.tex"], remote), published.trimmingCharacters(in: .newlines))
            try OverleafGitSync.advanceLocalBase(sent.prepared)
            try OverleafSyncRecovery.finish(sent.prepared)
            _ = try git(["pull", "--ff-only"], browser)

            let disjoint = "Alpha mac\nBeta browser\n"
            try disjoint.write(to: browserFile, atomically: true, encoding: .utf8)
            _ = try git(["commit", "-am", "Browser edits another line"], browser)
            _ = try git(["push"], browser)
            let incoming = try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertNil(try OverleafDraft.recoveredCopies(local))
            try XCTUnwrap(incoming.prepared.files["main.tex"]).write(to: file)
            try OverleafGitSync.advanceLocalBase(incoming.prepared)
            try OverleafSyncRecovery.finish(incoming.prepared)

            let overwritten = "Alpha one\nBeta browsermac\n"
            try overwritten.write(to: browserFile, atomically: true, encoding: .utf8)
            _ = try git(["commit", "-am", "Browser finishes an edit from an older base"], browser)
            _ = try git(["push"], browser)
            var notices: [OverleafDraft.Recovery] = []
            let latest = try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path,
                                                        recovered: { notices.append($0) })
            XCTAssertEqual(latest.prepared.files["main.tex"], Data(overwritten.utf8))
            let archive = try XCTUnwrap(OverleafDraft.recoveredCopies(local))
            let copies = try FileManager.default.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil)
            XCTAssertEqual(copies.count, 1)
            let copy = try XCTUnwrap(copies.first).appendingPathComponent("main.tex")
            XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), published)
            XCTAssertEqual(notices.map(\.path), ["main.tex"])
            XCTAssertEqual(notices.map { $0.file.resolvingSymlinksInPath() }, [copy.resolvingSymlinksInPath()])
        }
    }

    func testConfirmedSyncDoesNotMoveAChangedLocalBranch() throws {
        try fixture { local, _, remote, connection in
            let file = local.appendingPathComponent("main.tex")
            try "Prepared writing\n".write(to: file, atomically: true, encoding: .utf8)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            var transfers: [OverleafGit.Transfer] = []
            let outcome = try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path,
                                                          record: { transfers.append($0) })
            XCTAssertEqual(transfers.map(\.phase.rawValue), ["fetch", "verify", "push", "confirm"])
            XCTAssertTrue(transfers.allSatisfy { $0.succeeded && $0.milliseconds >= 0 })
            XCTAssertEqual(try git(["rev-parse", "main"], remote), outcome.prepared.head)

            try "New local Git commit\n".write(to: file, atomically: true, encoding: .utf8)
            _ = try git(["add", "main.tex"], local)
            _ = try git(["commit", "-m", "External commit while confirming"], local)
            let localHead = try git(["rev-parse", "HEAD"], local)
            XCTAssertThrowsError(try OverleafGitSync.advanceLocalBase(outcome.prepared)) { XCTAssertTrue($0 is OverleafGitSync.ReviewRequired) }
            XCTAssertEqual(try git(["rev-parse", "HEAD"], local), localHead)
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "New local Git commit\n")
            XCTAssertTrue(FileManager.default.fileExists(atPath: outcome.prepared.recovery.path))
        }
    }

    func testTransportFailureReportsHTTPStatusWithoutServerOutput() {
        let failure = OverleafGit.transportFailure("fatal: unable to access 'https://private.example/': the requested url returned error: 403")
        XCTAssertEqual(failure.httpStatus, 403)
        XCTAssertEqual(failure.retryAfter, 120)
        XCTAssertFalse(failure.localizedDescription.contains("private.example"))
        XCTAssertEqual(OverleafGit.transportFailure("the requested url returned error: 429").retryAfter, 300)
        XCTAssertNil(OverleafGit.transportFailure("could not resolve host").httpStatus)
    }
    @MainActor func testOpeningOverleafPreservesLocalWorkAndNeverPublishesStaleCache() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let remote = folder.appendingPathComponent("remote.git"), local = folder.appendingPathComponent("local")
        _ = try git(["init", "--bare", "--initial-branch=main", remote.path], folder)
        _ = try git(["clone", remote.path, local.path], folder)
        let file = local.appendingPathComponent("main.tex")
        let old = "Old source\n"
        let latest = "Old source\nCollaborator added this section.\n"
        try old.write(to: file, atomically: true, encoding: .utf8)
        _ = try git(["add", "."], local); _ = try git(["commit", "-m", "Earlier version"], local)
        try latest.write(to: file, atomically: true, encoding: .utf8)
        _ = try git(["commit", "-am", "Latest Overleaf version"], local); _ = try git(["push"], local)
        let remoteHead = try git(["rev-parse", "main"], remote)
        try old.write(to: file, atomically: true, encoding: .utf8)
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24), name: "Fixture", account: "Test", branch: "main")
        let library = OverleafLibrary(directory: folder.appendingPathComponent("Library"))
        let recovery = library.directory.appendingPathComponent("GitSyncRecovery")
        XCTAssertThrowsError(try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path)) {
            XCTAssertTrue($0 is OverleafGitSync.OlderSnapshot)
        }
        XCTAssertEqual(try git(["rev-parse", "main"], remote), remoteHead)
        let project = try TeXProject(local, historyEnabled: false, waitForOverleaf: true)
        let workspace = OverleafOnlineWorkspace(transport: remote.path)
        library.offlineMode = true
        project.compiling = true
        await workspace.start(project: project, library: library, connection: connection)
        await workspace.retry()
        XCTAssertFalse(project.overleafEditingLocked)
        XCTAssertEqual(project.source.wrappedValue, old)
        library.offlineMode = false
        await workspace.retry()
        XCTAssertTrue(workspace.requiresGitReview)
        XCTAssertEqual(try git(["rev-parse", "main"], remote), remoteHead)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), old)

        project.source.wrappedValue = latest
        workspace.edited()
        await workspace.retry()
        XCTAssertTrue(workspace.connected, workspace.issue ?? "Expected a confirmed download")
        XCTAssertFalse(project.overleafEditingLocked)
        XCTAssertEqual(try git(["rev-parse", "main"], remote), remoteHead)
        let transfers = try XCTUnwrap(workspace.automationStatus["lastGitTransfers"] as? [[String: Any]])
        XCTAssertEqual(transfers.compactMap { $0["phase"] as? String }, ["fetch"])
        project.stop()
        await workspace.stop()
    }
    @MainActor func testReopeningPreviouslyVerifiedCheckoutPublishesSavedLocalWriting() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let remote = folder.appendingPathComponent("remote.git"), local = folder.appendingPathComponent("local")
        _ = try git(["init", "--bare", "--initial-branch=main", remote.path], folder)
        _ = try git(["clone", remote.path, local.path], folder)
        let file = local.appendingPathComponent("main.tex")
        try "First line.\nSecond line.\n".write(to: file, atomically: true, encoding: .utf8)
        _ = try git(["add", "."], local)
        _ = try git(["commit", "-m", "Initial"], local)
        _ = try git(["push", "origin", "main"], local)
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24), name: "Fixture", account: "Test", branch: "main")
        let library = OverleafLibrary(directory: folder.appendingPathComponent("Library"))
        let recovery = library.directory.appendingPathComponent("GitSyncRecovery")
        _ = try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path)
        XCTAssertNotNil(try OverleafGitSync.verifiedBase(connection, at: local))

        let writing = "First line with local writing.\nSecond line.\n"
        try writing.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertFalse(try OverleafDraft.hasEntries(local), "An ordinary save leaves no pending draft journal")
        let project = try TeXProject(local, historyEnabled: false, waitForOverleaf: true)
        project.compiling = true
        let workspace = OverleafOnlineWorkspace(transport: remote.path)
        library.offlineMode = false
        await workspace.start(project: project, library: library, connection: connection)
        await workspace.retry()
        XCTAssertTrue(workspace.connected, workspace.issue ?? "Expected the saved edit to sync")
        XCTAssertFalse(workspace.requiresGitReview)
        XCTAssertEqual(try git(["show", "main:main.tex"], remote), writing.trimmingCharacters(in: .newlines))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), writing)
        project.stop()
        await workspace.stop()

        try "Someone changed local Git history.\n".write(to: file, atomically: true, encoding: .utf8)
        _ = try git(["commit", "-am", "An unverified local commit"], local)
        XCTAssertNil(try OverleafGitSync.verifiedBase(connection, at: local))
    }

    func testRewrittenRemoteHistoryWithIdenticalFilesAcceptsNewLocalEdit() throws {
        try fixture { local, _, remote, connection in
            let original = try git(["rev-parse", "main"], remote)
            let tree = try git(["rev-parse", "main^{tree}"], remote)
            let rewritten = try git(["commit-tree", tree, "-m", "Recreated server root"], remote)
            XCTAssertNotEqual(rewritten, original)
            _ = try git(["update-ref", "refs/heads/main", rewritten, original], remote)
            let writing = "Alpha one\nBeta two\nA new local paragraph.\n"
            try writing.write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            let outcome = try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertTrue(outcome.remoteChanged)
            XCTAssertEqual(try git(["rev-parse", "main^"], remote), rewritten)
            XCTAssertEqual(try git(["show", "main:main.tex"], remote), writing.trimmingCharacters(in: .newlines))
            XCTAssertEqual(try git(["rev-parse", "HEAD"], local), original, "The editor still owns installation of the result")
            try OverleafGitSync.advanceLocalBase(outcome.prepared)
            XCTAssertNotNil(try OverleafGitSync.verifiedBase(connection, at: local))
            try OverleafSyncRecovery.finish(outcome.prepared)
        }
    }

    func testUnverifiedCacheKeepsChangesForReviewWithoutPushing() throws {
        try fixture { local, _, remote, connection in
            let remoteHead = try git(["rev-parse", "main"], remote)
            let file = local.appendingPathComponent("main.tex")
            try "Unverified local source\n".write(to: file, atomically: true, encoding: .utf8)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            XCTAssertThrowsError(try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path, allowPush: false)) {
                XCTAssertTrue($0 is OverleafGitSync.ReviewRequired)
            }
            XCTAssertEqual(try git(["rev-parse", "main"], remote), remoteHead)
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Unverified local source\n")
        }
    }

    func testDraftRecoverySeparatesConflictsAndContinuesRestoringOtherFiles() throws {
        try fixture { local, _, _, connection in
            let file = local.appendingPathComponent("main.tex")
            let other = local.appendingPathComponent("other.tex")
            try OverleafDraft.write(path: "main.tex", base: "Alpha one\nBeta two\n", text: "Alpha draft\nBeta two\n", root: local)
            try OverleafDraft.write(path: "other.tex", base: "Before\n", text: "After\n", root: local)
            try OverleafDraft.write(path: "missing.tex", base: "Before\n", text: "Keep me\n", root: local)
            try "Before\n".write(to: other, atomically: true, encoding: .utf8)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            XCTAssertThrowsError(try OverleafGit.checkLocalCopyForRemoval(connection, root: local, recovery: recovery))
            try "Alpha elsewhere\nBeta two\n".write(to: file, atomically: true, encoding: .utf8)
            let archive = try XCTUnwrap(OverleafDraft.restore(local))
            let folders = try FileManager.default.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil)
            let preserved = try folders.map { folder in
                try JSONDecoder().decode(OverleafDraft.self, from: Data(contentsOf: folder.appendingPathComponent("draft.json")))
            }
            XCTAssertEqual(Set(preserved.map(\.path)), ["main.tex", "missing.tex"])
            for (folder, draft) in zip(folders, preserved) {
                XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(draft.path), encoding: .utf8), draft.text)
            }
            XCTAssertFalse(try OverleafDraft.hasEntries(local))
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Alpha elsewhere\nBeta two\n")
            XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "After\n")
            XCTAssertEqual(try OverleafDraft.restore(local), archive)
            XCTAssertThrowsError(try OverleafGit.checkLocalCopyForRemoval(connection, root: local, recovery: recovery)) {
                XCTAssertTrue($0.localizedDescription.contains("recovered drafts"))
            }
        }
    }

    func testCompactDraftRoundTripsUnicodeAndRestoresLegacyJournal() throws {
        try fixture { root, _, _, _ in
            let prefix = String(repeating: "Same paragraph with café and 🌊.\n", count: 400)
            let suffix = String(repeating: "The rest of the draft.\n", count: 400)
            let base = prefix + "水 and café\n" + suffix
            let edited = prefix + "氷 and cafe\u{301}\n" + suffix
            let url = root.appendingPathComponent("main.tex")
            try base.write(to: url, atomically: true, encoding: .utf8)
            try OverleafDraft.write(path: "main.tex", base: base, text: edited, root: root)
            let journal = OverleafDraft.directory(root).appendingPathComponent(SourceDigest.sha256("main.tex") + ".json")
            let bytes = try Data(contentsOf: journal)
            XCTAssertLessThan(bytes.count, base.utf8.count + 1024)
            let draft = try JSONDecoder().decode(OverleafDraft.self, from: bytes)
            XCTAssertEqual(Data(draft.base.utf8), Data(base.utf8))
            XCTAssertEqual(Data(draft.text.utf8), Data(edited.utf8))

            let legacy = root.appendingPathComponent("legacy.tex")
            try "old".write(to: legacy, atomically: true, encoding: .utf8)
            let legacyJournal = OverleafDraft.directory(root).appendingPathComponent(SourceDigest.sha256("legacy.tex") + ".json")
            try Data(#"{"path":"legacy.tex","base":"old","text":"restored"}"#.utf8).write(to: legacyJournal)
            XCTAssertNil(try OverleafDraft.restore(root))
            XCTAssertEqual(try Data(contentsOf: url), Data(edited.utf8))
            XCTAssertEqual(try String(contentsOf: legacy, encoding: .utf8), "restored")
            XCTAssertFalse(try OverleafDraft.hasEntries(root))
        }
    }

    @MainActor func testConflictingDraftDoesNotLockTheOfflineWorkspace() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try git(["init", "--initial-branch=main"], root)
        try "Current source\n".write(to: root.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try OverleafDraft.write(path: "main.tex", base: "Old source\n", text: "My draft\n", root: root)
        let library = OverleafLibrary(directory: root.appendingPathComponent(".git/test-library"))
        library.offlineMode = true
        let project = try TeXProject(root, historyEnabled: false, waitForOverleaf: true)
        project.compiling = true
        let live = OverleafOnlineWorkspace()
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24), name: "Fixture", account: "Test", branch: "main")
        await live.start(project: project, library: library, connection: connection)
        await live.retry()
        XCTAssertFalse(project.overleafEditingLocked)
        XCTAssertFalse(live.loadingLocalCopy)
        XCTAssertNotNil(live.recoveredDraftsDirectory)
        XCTAssertEqual(project.source.wrappedValue, "Current source\n")
        await live.stop()
    }

    @MainActor func testLastKeystrokeSurvivesReopeningAndDepartingPublishes() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let remote = folder.appendingPathComponent("remote.git"), local = folder.appendingPathComponent("local")
        let file = local.appendingPathComponent("main.tex")
        _ = try git(["init", "--bare", "--initial-branch=main", remote.path], folder)
        _ = try git(["clone", remote.path, local.path], folder)
        try "First line\n".write(to: file, atomically: true, encoding: .utf8)
        _ = try git(["add", "."], local); _ = try git(["commit", "-m", "Initial"], local); _ = try git(["push"], local)
        let library = OverleafLibrary(directory: folder.appendingPathComponent("Library"))
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24), name: "Fixture", account: "Test", branch: "main")
        library.offlineMode = true
        let first = try TeXProject(local, historyEnabled: false, waitForOverleaf: true)
        first.compiling = true
        let previous = OverleafOnlineWorkspace(transport: remote.path)
        await previous.start(project: first, library: library, connection: connection)
        await previous.retry()
        first.source.wrappedValue = "First line\nLast word"
        XCTAssertTrue(try OverleafDraft.hasEntries(local))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "First line\n")
        // Stop without calling the normal closing or saving paths.
        await previous.stop()

        let reopened = try TeXProject(local, historyEnabled: false)
        XCTAssertEqual(reopened.source.wrappedValue, "First line\n")
        reopened.compiling = true
        let live = OverleafOnlineWorkspace(transport: remote.path)
        await live.start(project: reopened, library: library, connection: connection)
        await live.retry()
        XCTAssertEqual(reopened.source.wrappedValue, "First line\nLast word")
        XCTAssertFalse(try OverleafDraft.hasEntries(local))
        reopened.source.wrappedValue += " offline"
        XCTAssertTrue(reopened.save())
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "First line\nLast word offline")
        library.offlineMode = false
        await live.retry()
        XCTAssertEqual(try git(["show", "main:main.tex"], remote), "First line\nLast word offline")
        reopened.source.wrappedValue += " before quit"
        live.edited()
        await live.finishPendingEdits()
        XCTAssertEqual(try git(["show", "main:main.tex"], remote), "First line\nLast word offline before quit")
        reopened.source.wrappedValue = "First line\nLast word before leaving"
        live.edited()
        live.setVisible(false)
        await live.finishPendingEdits()
        XCTAssertEqual(try git(["show", "main:main.tex"], remote), "First line\nLast word before leaving")
        await live.stop()
    }

    func testConcurrentPushRebuildsAgainstNewRemoteAndKeepsLaterLocalWriting() throws {
        try fixture { local, other, remote, connection in
            try "Alpha local\nBeta two\n".write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            let pending = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            try "Alpha one\nBeta remote\n".write(to: other.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            _ = try git(["add", "."], other); _ = try git(["commit", "-m", "Concurrent remote edit"], other); _ = try git(["push"], other)
            let remoteBefore = try git(["rev-parse", "main"], remote)
            XCTAssertThrowsError(try OverleafGitSync.publish(pending)) { XCTAssertTrue($0 is OverleafGitSync.RemoteAdvanced) }
            XCTAssertEqual(try git(["rev-parse", "main"], remote), remoteBefore)
            XCTAssertTrue(FileManager.default.fileExists(atPath: pending.recovery.path))
            XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("main.tex"), encoding: .utf8), "Alpha local\nBeta two\n")
            let localNow = "Alpha local\nBeta two\nLater local writing\n"
            try localNow.write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            var phases: [OverleafGit.Transfer.Phase] = []
            let outcome = try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path,
                                                          record: { phases.append($0.phase) })
            XCTAssertEqual(phases, [.confirm, .verify, .push, .confirm])
            let expected = "Alpha local\nBeta remote\nLater local writing\n"
            XCTAssertEqual(outcome.prepared.files["main.tex"], Data(expected.utf8))
            XCTAssertEqual(try git(["show", "main:main.tex"], remote), expected.trimmingCharacters(in: .whitespacesAndNewlines))
            XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("main.tex"), encoding: .utf8), localNow, "Preparation never replaces the active editor files")
            XCTAssertEqual(try git(["rev-parse", "main^"], remote), remoteBefore, "Normal linear push retains the collaborator's commit")
            try OverleafSyncRecovery.finish(outcome.prepared)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: recovery.path).isEmpty)
        }
    }
    func testSameParagraphConcurrentEditsConvergeThroughGit() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["REMILE_OVERLEAF_COLLABORATION_CHECKS"] == "1", "Optional collaboration scenario")
        try fixture { local, other, remote, connection in
            let base = "The alpha model uses stable chemistry and gamma transport.\n"
            try base.write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            _ = try git(["add", "."], local); _ = try git(["commit", "-m", "Paragraph fixture"], local); _ = try git(["push"], local)
            _ = try git(["pull", "--ff-only"], other)
            let writing = base.replacingOccurrences(of: "alpha", with: "ALPHA").replacingOccurrences(of: "gamma", with: "GAMMA")
            try writing.write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            try base.replacingOccurrences(of: "chemistry", with: "CHEMISTRY").write(to: other.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            _ = try git(["add", "."], other); _ = try git(["commit", "-m", "Collaborator paragraph edit"], other); _ = try git(["push"], other)
            let outcome = try OverleafGitSync.synchronise(connection, root: local, recovery: local.deletingLastPathComponent().appendingPathComponent("Recovery"), transport: remote.path)
            let expected = writing.replacingOccurrences(of: "chemistry", with: "CHEMISTRY")
            XCTAssertEqual(outcome.prepared.files["main.tex"], Data(expected.utf8))
            XCTAssertEqual(try git(["show", "main:main.tex"], remote), expected.trimmingCharacters(in: .whitespacesAndNewlines))
            XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("main.tex"), encoding: .utf8), writing)
            try OverleafSyncRecovery.finish(outcome.prepared)
        }
    }
    func testContinuedTypingAndNewLastLineConvergeThroughGit() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["REMILE_OVERLEAF_COLLABORATION_CHECKS"] == "1", "Optional collaboration scenario")
        try fixture { local, other, remote, connection in
            let base = "A document\nI am typin"
            try base.write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            _ = try git(["add", "."], local); _ = try git(["commit", "-m", "Unfinished last line"], local); _ = try git(["push"], local)
            _ = try git(["pull", "--ff-only"], other)
            let writing = base + "\n% separate note\n"
            try writing.write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            let remoteText = base + "g another sentence.\n\n"
            try remoteText.write(to: other.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            _ = try git(["add", "."], other); _ = try git(["commit", "-m", "Continue last line"], other); _ = try git(["push"], other)
            let outcome = try OverleafGitSync.synchronise(connection, root: local, recovery: local.deletingLastPathComponent().appendingPathComponent("Recovery"), transport: remote.path)
            let expected = remoteText + "\n% separate note\n"
            XCTAssertEqual(outcome.prepared.files["main.tex"], Data(expected.utf8))
            XCTAssertEqual(try git(["show", "main:main.tex"], remote), expected.trimmingCharacters(in: .whitespacesAndNewlines))
            XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("main.tex"), encoding: .utf8), writing)
            try OverleafSyncRecovery.finish(outcome.prepared)
        }
    }
    func testRewrittenRemoteDoesNotSilentlyRepublishAnInstalledCommit() throws {
        try fixture { local, other, remote, connection in
            try "Alpha local\nBeta two\n".write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            let pending = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertTrue(try OverleafGitSync.publish(pending))
            _ = try git(["reset", "--mixed", pending.head], local)
            try "Alpha one\nBeta rewritten\n".write(to: other.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            _ = try git(["add", "."], other); _ = try git(["commit", "-m", "Rewritten temporary test history"], other)
            _ = try git(["push", "--force"], other)
            let remoteBefore = try git(["rev-parse", "main"], remote)
            XCTAssertThrowsError(try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path)) { XCTAssertTrue($0 is OverleafGitSync.ReviewRequired) }
            XCTAssertEqual(try git(["rev-parse", "main"], remote), remoteBefore)
            XCTAssertTrue(FileManager.default.fileExists(atPath: pending.recovery.path))
            _ = try git(["update-ref", "refs/heads/main", pending.review.remoteHead], remote)
            XCTAssertThrowsError(try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path)) { XCTAssertTrue($0 is OverleafGitSync.ReviewRequired) }
            XCTAssertEqual(try git(["rev-parse", "main"], remote), pending.review.remoteHead, "An exact server rollback must also remain a review")
        }
    }
    func testConcurrentOverlappingEditRecoversDraftAndKeepsIndependentLocalWriting() throws {
        try fixture { local, other, remote, connection in
            let file = local.appendingPathComponent("main.tex")
            let localText = "Alpha local\nBeta two\n\nLocal conclusion\n"
            try localText.write(to: file, atomically: true, encoding: .utf8)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            _ = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            try "Alpha remote\nBeta two\n".write(to: other.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            _ = try git(["commit", "-am", "Overlapping edit"], other); _ = try git(["push"], other)
            let remoteBefore = try git(["rev-parse", "main"], remote)
            let outcome = try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path)
            let expected = "Alpha remote\nBeta two\n\nLocal conclusion\n"
            XCTAssertEqual(outcome.prepared.files["main.tex"], Data(expected.utf8))
            XCTAssertEqual(try git(["show", "main:main.tex"], remote), expected.trimmingCharacters(in: .newlines))
            XCTAssertEqual(try git(["rev-parse", "main^"], remote), remoteBefore)
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), localText)
            let drafts = try XCTUnwrap(OverleafDraft.recoveredCopies(local))
            let entry = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: drafts, includingPropertiesForKeys: nil).first)
            XCTAssertEqual(try String(contentsOf: entry.appendingPathComponent("main.tex"), encoding: .utf8), localText)
        }
    }
    func testHistoryOnlyRemoteCommitAdvancesBaseWithoutKeepingAStage() throws {
        try fixture { local, other, remote, connection in
            _ = try git(["commit", "--allow-empty", "-m", "History label"], other)
            _ = try git(["push"], other)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            let prepared = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertTrue(prepared.review.changes.isEmpty)
            XCTAssertEqual(try git(["rev-parse", "HEAD"], local), try git(["rev-parse", "main"], remote))
            XCTAssertFalse(FileManager.default.fileExists(atPath: prepared.review.stage.path))
            let again = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertTrue(again.review.changes.isEmpty)
            XCTAssertEqual(again.review.fingerprint, "", "Unchanged checks do not hash every project file")
            XCTAssertFalse(FileManager.default.fileExists(atPath: again.review.stage.path))
        }
    }
    func testRejectedSourceIsNotAppliedTwiceAfterRestartOrMetadataFailure() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let change = OverleafReviewSnapshot.Change(id: "test", documentID: "doc1", changeID: "change1", insertion: false, text: "restored", anchor: .init(file: "main.tex", source: "body", version: nil, offset: 0, length: 0), timestamp: nil)
        let first = try OverleafReviewRejection.prepare(change, root: root, source: "body")
        XCTAssertEqual(first.restored, "restoredbody")
        let retry = try OverleafReviewRejection.prepare(change, root: root, source: first.restored)
        XCTAssertEqual(retry.restored, first.restored)
        XCTAssertThrowsError(try OverleafReviewRejection.prepare(change, root: root, source: "newer local work"))
        let ranges = Data(#"[{"id":"doc1","ranges":{"changes":[{"id":"change1","op":{"p":8,"d":"restored"}}]}}]"#.utf8)
        XCTAssertTrue(try OverleafReviewRejection.needsResolution(change, ranges: ranges))
        XCTAssertFalse(try OverleafReviewRejection.needsResolution(change, ranges: Data("[]".utf8)))
        let changed = Data(#"[{"id":"doc1","ranges":{"changes":[{"id":"change1","op":{"p":8,"d":"different"}}]}}]"#.utf8)
        XCTAssertThrowsError(try OverleafReviewRejection.needsResolution(change, ranges: changed))
        try OverleafReviewRejection.finish(change, root: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try OverleafReviewRejection.location(change, root: root).path))
    }
    func testAutomaticPreparationSkipsDisplayCopiesWithoutChangingManualReview() throws {
        try fixture { local, other, remote, connection in
            try "Remote body\n".write(to: other.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            _ = try git(["add", "."], other); _ = try git(["commit", "-m", "Remote edit"], other); _ = try git(["push"], other)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            let automatic = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertTrue(automatic.review.changes.allSatisfy { $0.local.isEmpty && $0.remote.isEmpty && $0.result.isEmpty })
            XCTAssertEqual(automatic.files["main.tex"], Data("Remote body\n".utf8))
            let manual = try OverleafGit.prepare(connection, root: local, reviewRoot: recovery, transport: remote.path)
            let change = try XCTUnwrap(manual.changes.first)
            XCTAssertEqual(change.local, "Alpha one\nBeta two\n")
            XCTAssertEqual(change.remote, "Remote body\n")
            XCTAssertEqual(change.result, "Remote body\n")
            XCTAssertEqual(manual.changes.map(\.path), automatic.review.changes.map(\.path))
            XCTAssertEqual(manual.fingerprint, automatic.review.fingerprint)
        }
    }
    func testGitCommandHonoursCancellationBeforeStarting() async {
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try OverleafGit.run(["--version"], at: FileManager.default.temporaryDirectory)
        }
        do { _ = try await task.value; XCTFail("Cancelled Git work must not start") }
        catch { XCTAssertTrue(error is CancellationError) }
    }
    func testMultiFilePreparationBenchmark() throws {
        guard ProcessInfo.processInfo.environment["REMILE_GIT_BENCHMARK"] == "1" else { throw XCTSkip("Opt-in local Git benchmark") }
        try fixture { local, other, remote, connection in
            let clock = ContinuousClock()
            let start = clock.now
            for _ in 0..<20 { _ = try git(["rev-parse", "HEAD"], local) }
            print("GIT_BENCH 20-local-commands \(start.duration(to: clock.now))")
            for index in 0..<20 { try "Remote document \(index)\n".write(to: other.appendingPathComponent("chapter\(index).tex"), atomically: true, encoding: .utf8) }
            _ = try git(["add", "."], other); _ = try git(["commit", "-m", "Twenty documents"], other); _ = try git(["push"], other)
            let prepareStart = clock.now
            let prepared = try OverleafGitSync.prepare(connection, root: local, recovery: local.deletingLastPathComponent().appendingPathComponent("Recovery"), transport: remote.path)
            print("GIT_BENCH 20-file-prepare \(prepareStart.duration(to: clock.now))")
            XCTAssertEqual(prepared.review.changes.count, 20)
            XCTAssertEqual(prepared.files.count, 21)
            for index in 0..<20 { XCTAssertEqual(prepared.files["chapter\(index).tex"], Data("Remote document \(index)\n".utf8)) }
        }
    }
    func testRecoverySharesImmutableAttachmentsWithCopyOnWrite() throws {
        try fixture { local, _, remote, connection in
            let bytes = Data(repeating: 73, count: 1024 * 1024)
            try bytes.write(to: local.appendingPathComponent("image.bin"))
            try bytes.write(to: local.appendingPathComponent("same-image.bin"))
            _ = try git(["add", "."], local); _ = try git(["commit", "-m", "Attachments"], local); _ = try git(["push"], local)
            try "Changed source\n".write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            _ = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            let resumed = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            let base = try XCTUnwrap(resumed.review.localFiles["image.bin"])
            let result = try XCTUnwrap(resumed.files["image.bin"])
            let duplicate = try XCTUnwrap(resumed.files["same-image.bin"])
            base.withUnsafeBytes { a in
                result.withUnsafeBytes { b in
                    duplicate.withUnsafeBytes { c in
                        XCTAssertEqual(a.baseAddress, b.baseAddress, "Unchanged attachments share one allocation")
                        XCTAssertEqual(a.baseAddress, c.baseAddress, "Repeated content at a different path is read once")
                    }
                }
            }
            XCTAssertEqual(result, bytes)
            XCTAssertEqual(resumed.files["main.tex"], Data("Changed source\n".utf8))
            var edited = result; edited[0] = 12
            XCTAssertEqual(base[0], 73, "Copy-on-write must isolate later modifications")
            XCTAssertEqual(resumed.files["same-image.bin"]?[0], 73)
        }
    }
    func testRecoveryReadsBinaryBlobsAcrossBatchBoundaries() throws {
        try fixture { local, _, remote, connection in
            var first = Data(repeating: 0, count: 16 * 1024 * 1024)
            first[0] = 10
            var second = Data(repeating: 10, count: 16 * 1024 * 1024)
            second[second.count - 1] = 0
            try first.write(to: local.appendingPathComponent("first.bin"))
            try second.write(to: local.appendingPathComponent("second.bin"))
            _ = try git(["add", "."], local); _ = try git(["commit", "-m", "Binary attachments"], local); _ = try git(["push"], local)
            try "Changed source\n".write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            _ = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            let resumed = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertTrue(resumed.resumed)
            XCTAssertEqual(resumed.files["first.bin"], first)
            XCTAssertEqual(resumed.files["second.bin"], second)
            XCTAssertEqual(resumed.files["main.tex"], Data("Changed source\n".utf8))
        }
    }
    func testRecoveryReuseBenchmark() throws {
        guard ProcessInfo.processInfo.environment["REMILE_GIT_BENCHMARK"] == "1" else { throw XCTSkip("Opt-in recovery benchmark") }
        try fixture { local, _, remote, connection in
            let bytes = Data(repeating: 73, count: 1024 * 1024)
            for index in 0..<24 { try bytes.write(to: local.appendingPathComponent("asset\(index).bin")) }
            _ = try git(["add", "."], local); _ = try git(["commit", "-m", "Repeated attachments"], local); _ = try git(["push"], local)
            try "Local edit\n".write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            _ = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            let clock = ContinuousClock(), start = ContinuousClock.now
            let resumed = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            print("GIT_BENCH resume-24-attachments \(start.duration(to: clock.now))")
            XCTAssertTrue(resumed.resumed)
            XCTAssertEqual(resumed.files.count, 25)
            for index in 0..<24 { XCTAssertEqual(resumed.files["asset\(index).bin"], bytes) }
        }
    }
    func testInterruptedPreparationResumesTheSameCopyAndKeepsNewTyping() throws {
        try fixture { local, other, remote, connection in
            try "Alpha local\nBeta two\n".write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            try "Alpha one\nBeta remote\n".write(to: other.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            _ = try git(["add", "."], other); _ = try git(["commit", "-m", "Remote"], other); _ = try git(["push"], other)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            let first = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            let current = "Alpha local\nBeta two\nTyped after interruption\n"
            try current.write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            for _ in 0..<3 {
                let resumed = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
                XCTAssertTrue(resumed.resumed); XCTAssertEqual(resumed.head, first.head); XCTAssertEqual(resumed.recovery, first.recovery)
                let merged = try OverleafGitSync.reconcile(base: resumed.review.localFiles, current: ["main.tex": Data(current.utf8)], result: resumed.files)
                XCTAssertEqual(merged["main.tex"], Data("Alpha local\nBeta remote\nTyped after interruption\n".utf8))
            }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: recovery.path).count, 2, "One stage and one small receipt")
            XCTAssertThrowsError(try OverleafGitSync.publish(first)) { XCTAssertTrue($0 is OverleafGit.SnapshotChanged) }
            let latest = try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertEqual(latest.prepared.files["main.tex"], Data("Alpha local\nBeta remote\nTyped after interruption\n".utf8))
        }
    }
    func testLostPushResponseAndInterruptedInstallDoNotPublishTwice() throws {
        try fixture { local, _, remote, connection in
            try "Only local writing\n".write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            let first = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertTrue(try OverleafGitSync.publish(first))
            let remoteHead = try git(["rev-parse", "main"], remote)
            let resumed = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertTrue(resumed.resumed)
            XCTAssertTrue(try OverleafGitSync.publish(resumed))
            XCTAssertEqual(try git(["rev-parse", "main"], remote), remoteHead)
            try XCTUnwrap(resumed.files["main.tex"]).write(to: local.appendingPathComponent("main.tex"))
            _ = try git(["reset", "--mixed", resumed.head], local)
            let afterInstall = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertTrue(afterInstall.resumed)
            XCTAssertTrue(try OverleafGitSync.publish(afterInstall))
            try OverleafSyncRecovery.finish(afterInstall)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: recovery.path).isEmpty)
            XCTAssertFalse(try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path).resumed)
        }
    }
    func testInterruptedSyncDoesNotOverwriteAChangedRemote() throws {
        try fixture { local, other, remote, connection in
            try "Local work\n".write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            let first = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            try "New remote work\n".write(to: other.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            _ = try git(["add", "."], other); _ = try git(["commit", "-m", "Changed while offline"], other); _ = try git(["push"], other)
            let remoteHead = try git(["rev-parse", "main"], remote)
            let resumed = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertThrowsError(try OverleafGitSync.publish(resumed))
            XCTAssertEqual(try git(["rev-parse", "main"], remote), remoteHead)
            XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("main.tex"), encoding: .utf8), "Local work\n")
            XCTAssertTrue(FileManager.default.fileExists(atPath: first.recovery.path))
        }
    }
    func testRetrySkipsUnpublishedSnapshotWhenLocalChangesWereUndone() throws {
        try fixture { local, _, remote, connection in
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            let folder = local.appendingPathComponent("Figures")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: folder.appendingPathComponent("temporary.pdf"))
            let first = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            try FileManager.default.removeItem(at: folder)

            let retry = try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertFalse(retry.prepared.resumed)
            XCTAssertEqual(try git(["rev-parse", "main"], remote), first.originalHead)
            XCTAssertEqual(try git(["ls-tree", "-r", "--name-only", "main"], remote), "main.tex")
        }
    }

    func testRetryRecognisesEquivalentPublicationAndKeepsLaterLocalUndo() throws {
        try fixture { local, other, remote, connection in
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            let folder = local.appendingPathComponent("Figures/Draft")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: folder.appendingPathComponent("temporary.pdf"))
            let first = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            try FileManager.default.removeItem(at: local.appendingPathComponent("Figures"))

            let otherFolder = other.appendingPathComponent("Figures/Draft")
            try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: otherFolder.appendingPathComponent("temporary.pdf"))
            _ = try git(["add", "Figures"], other)
            _ = try git(["commit", "-m", "Update on Overleaf."], other)
            XCTAssertNotEqual(try git(["rev-parse", "HEAD"], other), first.head)
            XCTAssertEqual(try git(["rev-parse", "HEAD^{tree}"], other), try git(["rev-parse", first.head + "^{tree}"], first.recovery))
            try "Collaborator chapter\n".write(to: other.appendingPathComponent("chapter.tex"), atomically: true, encoding: .utf8)
            _ = try git(["add", "chapter.tex"], other)
            _ = try git(["commit", "-m", "Collaborator chapter"], other)
            _ = try git(["push"], other)
            let remoteHead = try git(["rev-parse", "main"], remote)

            let retry = try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertTrue(retry.prepared.resumed)
            XCTAssertEqual(retry.prepared.head, remoteHead)
            let merged = try OverleafGitSync.reconcile(base: retry.prepared.review.localFiles,
                                                       current: OverleafSourceFiles.scan(local), result: retry.prepared.files)
            XCTAssertNil(merged["Figures/Draft/temporary.pdf"])
            let chapterBytes = try XCTUnwrap(merged["chapter.tex"])
            XCTAssertEqual(chapterBytes, Data("Collaborator chapter\n".utf8))

            try chapterBytes.write(to: local.appendingPathComponent("chapter.tex"))
            _ = try git(["reset", "--mixed", retry.prepared.head], local)
            try OverleafSyncRecovery.finish(retry.prepared)
            _ = try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertEqual(try git(["ls-tree", "-r", "--name-only", "main"], remote), "chapter.tex\nmain.tex")
        }
    }

    func testCompletedSyncsKeepOnlyThreeRecoveryReferences() throws {
        try fixture { local, _, remote, connection in
            _ = try git(["update-ref", "refs/heads/keep-this", "HEAD"], local)
            let legacy = "refs/remile/git-recovery/" + UUID().uuidString.lowercased()
            _ = try git(["update-ref", legacy, "HEAD"], local)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            for revision in 0..<6 {
                try "Revision \(revision)\n".write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
                let pending = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
                XCTAssertTrue(try OverleafGitSync.publish(pending))
                _ = try git(["reset", "--mixed", pending.head], local)
                try OverleafSyncRecovery.finish(pending)
                XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: recovery.path).isEmpty)
            }
            let refs = try git(["for-each-ref", "--format=%(refname)", "refs/remile/git-recovery/"], local).split(separator: "\n")
            XCTAssertEqual(refs.count, 4, "Three managed snapshots plus the unresolved legacy reference")
            XCTAssertFalse(try git(["rev-parse", legacy], local).isEmpty)
            XCTAssertFalse(try git(["rev-parse", "refs/heads/keep-this"], local).isEmpty)
        }
    }
    func testRestartAcknowledgesAPushWhenTheRemoteHasAdvancedAgain() throws {
        try fixture { local, other, remote, connection in
            let image = Data(repeating: 73, count: 1024 * 1024)
            try image.write(to: local.appendingPathComponent("image.bin"))
            _ = try git(["add", "."], local); _ = try git(["commit", "-m", "Attachment"], local); _ = try git(["push"], local)
            try "Local writing\nAnchor\n".write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            let first = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertTrue(try OverleafGitSync.publish(first))
            _ = try git(["pull", "--ff-only"], other)
            try "Local writing\nAnchor remote\n".write(to: other.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            try "New remote chapter\n".write(to: other.appendingPathComponent("chapter.tex"), atomically: true, encoding: .utf8)
            _ = try git(["add", "."], other); _ = try git(["commit", "-m", "Remote advanced"], other); _ = try git(["push"], other)
            let remoteHead = try git(["rev-parse", "main"], remote)
            let resumed = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertFalse(try OverleafGitSync.publish(resumed))
            // Simulate interruption after retaining the pending ref and before deleting the receipt.
            let pendingRef = OverleafSyncRecovery.pendingReference
            let localHead = try git(["rev-parse", pendingRef], local)
            _ = try git(["update-ref", OverleafSyncRecovery.reference(), localHead], local)
            _ = try git(["update-ref", "-d", pendingRef, localHead], local)
            let latest = try OverleafSyncRecovery.incorporatingConfirmedRemote(resumed, head: remoteHead)
            XCTAssertEqual(latest.head, remoteHead)
            XCTAssertEqual(latest.files["chapter.tex"], Data("New remote chapter\n".utf8))
            let oldImage = try XCTUnwrap(resumed.files["image.bin"]), newImage = try XCTUnwrap(latest.files["image.bin"])
            oldImage.withUnsafeBytes { old in newImage.withUnsafeBytes { new in XCTAssertEqual(old.baseAddress, new.baseAddress) } }
            XCTAssertThrowsError(try OverleafSyncRecovery.incorporatingConfirmedRemote(latest, head: first.originalHead))
            let afterRestart = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertEqual(afterRestart.head, remoteHead, "Receipt must retain the already confirmed descendant")
            XCTAssertEqual(afterRestart.files, latest.files)
            let writing = "Local writing revised\nAnchor\n"
            try writing.write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            let outcome = try OverleafGitSync.synchronise(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertEqual(outcome.prepared.head, remoteHead)
            let current = try OverleafSourceFiles.scan(local)
            let merged = try OverleafGitSync.reconcile(base: outcome.prepared.review.localFiles, current: current, result: outcome.prepared.files)
            XCTAssertEqual(merged["main.tex"], Data("Local writing revised\nAnchor remote\n".utf8))
            XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("main.tex"), encoding: .utf8), writing, "Transport never replaces active writing")
            for (path, bytes) in merged { try bytes.write(to: local.appendingPathComponent(path)) }
            _ = try git(["reset", "--mixed", outcome.prepared.head], local)
            let afterInstall = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            XCTAssertEqual(afterInstall.head, remoteHead)
            XCTAssertEqual(try OverleafGitSync.reconcile(base: afterInstall.review.localFiles, current: OverleafSourceFiles.scan(local), result: afterInstall.files), merged, "Restart after installation must not duplicate either writer’s edits")
            XCTAssertEqual(try git(["rev-parse", "main"], remote), remoteHead, "Acknowledgement must not republish or add server commits")
            try OverleafSyncRecovery.finish(outcome.prepared)
        }
    }
    func testRecoveryBudgetAndDamagedReceiptPreservePendingFiles() throws {
        try fixture { local, _, remote, connection in
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
            let pending = recovery.appendingPathComponent("existing-pending")
            FileManager.default.createFile(atPath: pending.path, contents: nil)
            let handle = try FileHandle(forWritingTo: pending)
            try handle.truncate(atOffset: UInt64(OverleafSyncRecovery.byteLimit)); try handle.close()
            XCTAssertThrowsError(try OverleafSyncRecovery.checkCapacity(root: local, recovery: recovery))
            XCTAssertTrue(FileManager.default.fileExists(atPath: pending.path))
            // Remove only this synthetic quota fixture so the damaged-receipt case can prepare normally.
            try FileManager.default.removeItem(at: pending)
            try "Saved locally\n".write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            let prepared = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
            let receipt = recovery.appendingPathComponent(connection.id.uuidString.lowercased() + ".json")
            try Data("unreadable".utf8).write(to: receipt)
            XCTAssertThrowsError(try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: prepared.recovery.path))
            XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("main.tex"), encoding: .utf8), "Saved locally\n")
        }
    }
    func testRepeatedInterruptionsBeforeReceiptDoNotAccumulateSnapshotReferences() throws {
        try fixture { local, _, remote, connection in
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            for revision in 0..<5 {
                try "Unfinished revision \(revision)\n".write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
                _ = try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path)
                // Simulate the earlier interruption point before a durable receipt had been written.
                try FileManager.default.removeItem(at: recovery.appendingPathComponent(connection.id.uuidString.lowercased() + ".json"))
            }
            let refs = try git(["for-each-ref", "--format=%(refname)", "refs/remile/"], local).split(separator: "\n")
            XCTAssertEqual(refs.map(String.init), ["refs/remile/git-pending"])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: recovery.path).count, 1)
        }
    }
    @MainActor func testLiveInstallRejectsTypingAfterValidationAndNoOpKeepsFileRevision() throws {
        try fixture { local, _, _, _ in
            let project = try TeXProject(local, historyEnabled: false)
            let current = try OverleafSourceFiles.scan(local, buffers: project.buffers)
            var incoming = current; incoming["main.tex"] = Data("Remote writing\n".utf8)
            let plan = try TeXProject.prepareLiveInstall(root: local, buffers: project.buffers, editRevision: project.editRevision,
                fileRevision: project.fileRevision, base: current, result: incoming, head: try git(["rev-parse", "HEAD"], local))
            project.isComposingSource = { true }
            XCTAssertThrowsError(try project.installLiveFiles(plan)) {
                XCTAssertEqual($0 as? OverleafSourceFiles.Failure, .stale)
            }
            XCTAssertEqual(project.source.wrappedValue, "Alpha one\nBeta two\n")
            project.isComposingSource = nil
            project.updateBuffer("main.tex", to: "Typing after validation\n")
            XCTAssertThrowsError(try project.installLiveFiles(plan))
            XCTAssertEqual(project.buffers["main.tex"], "Typing after validation\n")
            XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("main.tex"), encoding: .utf8), "Alpha one\nBeta two\n")
            let latest = try OverleafSourceFiles.scan(local, buffers: project.buffers)
            let noOp = try TeXProject.prepareLiveInstall(root: local, buffers: project.buffers, editRevision: project.editRevision,
                fileRevision: project.fileRevision, base: latest, result: latest, head: try git(["rev-parse", "HEAD"], local))
            let revision = project.fileRevision
            try project.installLiveFiles(noOp)
            XCTAssertEqual(project.fileRevision, revision)
            XCTAssertEqual(project.buffers["main.tex"], "Typing after validation\n")
        }
    }
    @MainActor func testFileTreeRefreshAndMovePreserveUnsavedSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let figures = root.appendingPathComponent("Figures")
        try FileManager.default.createDirectory(at: figures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("Original".utf8).write(to: root.appendingPathComponent("main.tex"))
        let project = try TeXProject(root, historyEnabled: false)
        project.updateBuffer("main.tex", to: "Unsaved edits")
        try Data("Asset".utf8).write(to: root.appendingPathComponent("figure.pdf"))
        let chapter = root.appendingPathComponent("chapter.tex")
        try Data(#"\section{Imported}"#.utf8).write(to: chapter)
        try await project.refreshFileTree()
        XCTAssertTrue(project.treeFiles.contains("figure.pdf"))
        XCTAssertEqual(project.buffers["chapter.tex"], #"\section{Imported}"#)
        XCTAssertTrue(project.move("figure.pdf", to: "Figures/figure.pdf"))
        XCTAssertEqual(project.treeFiles, ["Figures/figure.pdf", "chapter.tex", "main.tex"])
        try FileManager.default.removeItem(at: chapter)
        try await project.refreshFileTree()
        XCTAssertNil(project.buffers["chapter.tex"])
        let revision = project.fileRevision
        try await project.refreshFileTree()
        XCTAssertEqual(project.fileRevision, revision)
        XCTAssertEqual(project.selected, "main.tex")
        XCTAssertEqual(project.buffers["main.tex"], "Unsaved edits")
        XCTAssertTrue(project.dirty)
    }
    @MainActor func testLiveInstallRejectsExternalAttachmentChangesAfterValidation() throws {
        try fixture { local, _, _, _ in
            let file = local.appendingPathComponent("image.bin")
            try Data([1, 2]).write(to: file)
            let project = try TeXProject(local, historyEnabled: false)
            let current = try OverleafSourceFiles.scan(local, buffers: project.buffers)
            var incoming = current; incoming["image.bin"] = Data([3, 4])
            let plan = try TeXProject.prepareLiveInstall(root: local, buffers: project.buffers, editRevision: project.editRevision,
                fileRevision: project.fileRevision, base: current, result: incoming, head: try git(["rev-parse", "HEAD"], local))
            try Data([5, 6]).write(to: file)
            XCTAssertThrowsError(try project.installLiveFiles(plan))
            XCTAssertEqual(try Data(contentsOf: file), Data([5, 6]))
        }
    }
    @MainActor func testSyncWhileCompilingKeepsTypingAndExternalSourceChanges() throws {
        try fixture { local, _, _, _ in
            let file = local.appendingPathComponent("main.tex")
            let base = "Introduction\n\nRelated work\n\nConclusion\n"
            try base.write(to: file, atomically: true, encoding: .utf8)
            let project = try TeXProject(local, historyEnabled: false)
            let head = try git(["rev-parse", "HEAD"], local)
            let captured = ["main.tex": Data(base.utf8)]
            let incoming = ["main.tex": Data(base.replacingOccurrences(of: "Introduction", with: "Overleaf introduction").utf8)]
            project.compiling = true
            project.updateBuffer("main.tex", to: base.replacingOccurrences(of: "Conclusion", with: "Later conclusion"))
            @MainActor func plan() throws -> TeXProject.LiveFileInstall {
                try TeXProject.prepareLiveInstall(root: local, buffers: project.buffers, editRevision: project.editRevision,
                    fileRevision: project.fileRevision, base: captured, result: incoming, head: head, saved: project.savedBuffers)
            }
            let stale = try plan()
            try base.replacingOccurrences(of: "Related work", with: "External related work").write(to: file, atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try project.installLiveFiles(stale))
            let ready = try plan()
            try project.installLiveFiles(ready)
            let expected = "Overleaf introduction\n\nExternal related work\n\nLater conclusion\n"
            XCTAssertEqual(project.buffers["main.tex"], expected)
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), expected)
            XCTAssertFalse(ready.matchesRemote)
            XCTAssertTrue(project.compiling)
        }
    }
    @MainActor func testIncomingExactSourceMoveKeepsTheSelectedTabAndMainDocument() throws {
        try fixture { local, _, _, _ in
            let project = try TeXProject(local, historyEnabled: false)
            let identity = project.identity
            let current = try OverleafSourceFiles.scan(local, buffers: project.buffers)
            let incoming = ["folder/renamed.tex": current["main.tex"]!]
            let plan = try TeXProject.prepareLiveInstall(root: local, buffers: project.buffers, editRevision: project.editRevision,
                fileRevision: project.fileRevision, base: current, result: incoming, head: try git(["rev-parse", "HEAD"], local))
            try project.installLiveFiles(plan)
            XCTAssertEqual(project.identity, identity)
            XCTAssertEqual(project.main, "folder/renamed.tex")
            XCTAssertEqual(project.selected, "folder/renamed.tex")
            XCTAssertEqual(project.openFiles, ["folder/renamed.tex"])
            XCTAssertEqual(project.buffers["folder/renamed.tex"], "Alpha one\nBeta two\n")
            XCTAssertFalse(FileManager.default.fileExists(atPath: local.appendingPathComponent("main.tex").path))
        }
    }
    @MainActor func testConnectedAutosavePersistsContinuousTypingWithoutWaitingForNetwork() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("main.tex")
        try "Initial source\n".write(to: file, atomically: true, encoding: .utf8)
        let project = try TeXProject(root, historyEnabled: false)
        var savedWhileTyping = false
        // No Git workspace or network response is required for durable local work.
        for index in 0..<10 {
            project.updateBuffer("main.tex", to: "Typed revision \(index)\n")
            try await Task.sleep(for: .milliseconds(200))
            let saved = try String(contentsOf: file, encoding: .utf8)
            if saved.hasPrefix("Typed revision ") { savedWhileTyping = true }
        }
        XCTAssertTrue(savedWhileTyping, "Continuous input must not postpone local saving until typing stops")
        let saved = try String(contentsOf: file, encoding: .utf8)
        let reopened = try TeXProject(root, historyEnabled: false)
        XCTAssertEqual(reopened.buffers["main.tex"], saved, "Restart reads the last complete local save without a network")
    }
    func testReviewRejectionCanRestoreAnOlderTreeOnlyForItsExactSourceEdit() throws {
        try fixture { local, _, remote, connection in
            let main = local.appendingPathComponent("main.tex")
            let notes = local.appendingPathComponent("notes.tex")
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            let original = try String(contentsOf: main, encoding: .utf8)
            let suggestion = "New suggestion.\n"
            let latest = original + suggestion

            try "Earlier notes\n".write(to: notes, atomically: true, encoding: .utf8)
            _ = try git(["add", "notes.tex"], local)
            _ = try git(["commit", "-m", "Earlier notes"], local)
            try "Current notes\n".write(to: notes, atomically: true, encoding: .utf8)
            _ = try git(["commit", "-am", "Current notes"], local)
            try latest.write(to: main, atomically: true, encoding: .utf8)
            _ = try git(["commit", "-am", "Overleaf suggestion"], local)
            _ = try git(["push"], local)
            let remoteHead = try git(["rev-parse", "main"], remote)
            let change = OverleafReviewSnapshot.Change(
                id: "review", documentID: "doc1", changeID: "change1", insertion: true, text: suggestion,
                anchor: .init(file: "main.tex", source: latest, version: nil,
                              offset: original.utf16.count, length: suggestion.utf16.count), timestamp: nil
            )
            try change.rejectedSource().write(to: main, atomically: true, encoding: .utf8)
            try "Earlier notes\n".write(to: notes, atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try OverleafGitSync.synchronise(connection, root: local, recovery: recovery,
                                                                transport: remote.path, rejecting: change)) {
                XCTAssertTrue($0 is OverleafGitSync.OlderSnapshot)
            }
            XCTAssertEqual(try git(["rev-parse", "main"], remote), remoteHead)

            try "Current notes\n".write(to: notes, atomically: true, encoding: .utf8)
            let result = try OverleafGitSync.synchronise(connection, root: local, recovery: recovery,
                                                         transport: remote.path, rejecting: change)
            XCTAssertEqual(try git(["rev-parse", "main^"], remote), remoteHead)
            XCTAssertEqual(try git(["show", "main:main.tex"], remote), original.trimmingCharacters(in: .whitespacesAndNewlines))
            XCTAssertEqual(try git(["show", "main:notes.tex"], remote), "Current notes")
            XCTAssertEqual(try git(["rev-parse", "main"], remote), result.prepared.head)
        }
    }

    func testApplyingReviewedVersionChangesOnlyTheSelectedFileInEitherDirection() throws {
        try fixture { local, other, remote, connection in
            let reviews = local.deletingLastPathComponent().appendingPathComponent("Reviews")
            for checkout in [local, other] {
                let revision = checkout == local ? "Local" : "Overleaf"
                for path in ["main.tex", "notes.tex"] {
                    try "\(revision) \(path)\n".write(to: checkout.appendingPathComponent(path), atomically: true, encoding: .utf8)
                }
            }
            _ = try git(["add", "."], other)
            _ = try git(["commit", "-m", "Edit both files in Overleaf"], other)
            _ = try git(["push"], other)
            let originalRemote = try git(["rev-parse", "main"], remote)

            var review = try OverleafGit.prepare(connection, root: local, reviewRoot: reviews, transport: remote.path)
            try OverleafGit.applyVersion(.overleaf, path: "main.tex", in: review)
            XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("main.tex"), encoding: .utf8), "Overleaf main.tex\n")
            XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("notes.tex"), encoding: .utf8), "Local notes.tex\n")
            XCTAssertEqual(try git(["rev-parse", "main"], remote), originalRemote)
            let recovery = try git(["for-each-ref", "--format=%(refname)", "refs/remile/git-recovery/"], local)
            XCTAssertEqual(try git(["show", recovery + ":main.tex"], local), "Local main.tex")
            XCTAssertThrowsError(try OverleafGit.applyVersion(.local, path: "notes.tex", in: review))

            review = try OverleafGit.prepare(connection, root: local, reviewRoot: reviews, transport: remote.path)
            XCTAssertEqual(review.changes.map(\.path), ["notes.tex"])
            try OverleafGit.applyVersion(.local, path: "notes.tex", in: review)
            XCTAssertEqual(try git(["rev-parse", "main^"], remote), originalRemote)
            XCTAssertEqual(try git(["diff", "--name-only", "main^", "main"], remote), "notes.tex")
            XCTAssertEqual(try git(["show", "main:notes.tex"], remote), "Local notes.tex")
            XCTAssertEqual(try git(["show", "main:main.tex"], remote), "Overleaf main.tex")

            let matched = try OverleafGit.prepare(connection, root: local, reviewRoot: reviews, transport: remote.path)
            XCTAssertTrue(matched.changes.isEmpty)
            XCTAssertNotEqual(try git(["rev-parse", "HEAD"], local), matched.remoteHead)
            try OverleafGitSync.finishMatchingReview(matched, recovery: reviews)
            XCTAssertEqual(try git(["rev-parse", "HEAD"], local), matched.remoteHead)
            XCTAssertEqual(try git(["rev-parse", "main"], remote), matched.remoteHead)
            XCTAssertEqual(try git(["status", "--porcelain"], local), "")

            try FileManager.default.removeItem(at: local.appendingPathComponent("main.tex"))
            review = try OverleafGit.prepare(connection, root: local, reviewRoot: reviews, transport: remote.path)
            XCTAssertEqual(review.changes.first { $0.path == "main.tex" }?.localExists, false)
            try OverleafGit.applyVersion(.local, path: "main.tex", in: review)
            XCTAssertEqual(try git(["ls-tree", "--name-only", "main"], remote), "notes.tex")
            XCTAssertEqual(try git(["show", "main:notes.tex"], remote), "Local notes.tex")
        }
    }

    private func git(_ args: [String], _ root: URL) throws -> String {
        try OverleafGit.run(["-c", "protocol.file.allow=always"] + args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func fixture(_ work: (URL, URL, URL, OverleafConnection) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let remote = folder.appendingPathComponent("remote.git"), local = folder.appendingPathComponent("local"), other = folder.appendingPathComponent("other")
        _ = try git(["init", "--bare", "--initial-branch=main", remote.path], folder)
        _ = try git(["clone", remote.path, local.path], folder)
        try "Alpha one\nBeta two\n".write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        _ = try git(["add", "."], local); _ = try git(["commit", "-m", "Initial"], local); _ = try git(["push", "origin", "main"], local)
        _ = try git(["clone", remote.path, other.path], folder)
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24), name: "Fixture", account: "Test", branch: "main")
        try work(local, other, remote, connection)
    }
    func testConflictChoicesPreserveBothIndependentEdits() throws {
        try resolveConflictChoices(publish: false)
        try resolveConflictChoices(publish: true)
    }

    private func resolveConflictChoices(publish: Bool) throws {
        try fixture { local, other, remote, project in
            let shared = (1...24).map { "Line \($0)\n" }
            func manuscript(_ edits: [Int: String]) -> Data {
                var lines = shared
                for (n, text) in edits { lines[n] = text + "\n" }
                return Data(lines.joined().utf8)
            }
            let file = local.appendingPathComponent("main.tex")
            try manuscript([:]).write(to: file)
            _ = try git(["commit", "-am", "Common manuscript"], local)
            _ = try git(["push", "origin", "main"], local)
            _ = try git(["pull", "--ff-only"], other)
            let ours = manuscript([0: "Local title", 6: "Local A", 15: "Local B"])
            try ours.write(to: file)
            let theirs = manuscript([6: "Remote A", 15: "Remote B", 23: "Remote end"])
            try theirs.write(to: other.appendingPathComponent("main.tex"))
            _ = try git(["commit", "-am", "Remote edits"], other)
            _ = try git(["push", "origin", "main"], other)
            let review = try OverleafGit.prepare(project, root: local, reviewRoot: local.deletingLastPathComponent().appendingPathComponent("Reviews"), transport: remote.path)
            let plan = try XCTUnwrap(review.changes.first?.conflictPlan)
            XCTAssertEqual(plan.hunks.count, 2)
            XCTAssertThrowsError(try OverleafGit.finish(review, choices: [:], hunks: ["main.tex": [0: .local]], publish: false))
            XCTAssertEqual(try Data(contentsOf: file), ours)
            let picks: OverleafGit.HunkChoices = ["main.tex": [0: .local, 1: .overleaf]]
            XCTAssertThrowsError(try OverleafGit.finish(review, choices: ["main.tex": true], hunks: picks, publish: publish))
            try OverleafGit.finish(review, choices: [:], hunks: picks, publish: publish)
            let expected = manuscript([0: "Local title", 6: "Local A", 15: "Remote B", 23: "Remote end"])
            XCTAssertEqual(try Data(contentsOf: file), expected)
            XCTAssertEqual(try OverleafGit.run(["show", "main:main.tex"], at: remote).data, publish ? expected : theirs)
        }
    }

    func testConflictMarkersMustBeUnambiguous() throws {
        let merged = "α\r\n<<<<<<< HEAD\r\nB\r\n=======\r\n>>>>>>> abc\r\nZ\r\n"
        func plan(_ local: String, head: String = "abc") -> OverleafConflictPlan? {
            OverleafConflictPlan(merged: merged, local: local, remote: "α\r\nZ\r\n", head: head)
        }
        let text = "α\r\nB\r\nZ\r\n"
        let valid = try XCTUnwrap(plan(text))
        XCTAssertEqual(valid.resolved([0: .local]), text)
        XCTAssertEqual(valid.resolved([0: .overleaf]), "α\r\nZ\r\n")
        XCTAssertNil(valid.resolved([2: .local]))
        XCTAssertNil(plan(text, head: "other"))
        XCTAssertNil(plan("=======\n" + text))
        let last = "α\n<<<<<<< HEAD\nB\n=======\n>>>>>>> abc\n"
        XCTAssertNil(OverleafConflictPlan(merged: last, local: "α\nB", remote: "α\n", head: "abc"))
    }

    func testFreeSpaceRequiresAnExactRemoteCopyAndProtectsPendingWork() throws {
        try fixture { local, other, remote, project in
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            func verify() throws {
                try OverleafGit.verifyRemovableCopy(project, root: local, recovery: recovery, transport: remote.path)
            }
            try verify()
            let source = local.appendingPathComponent("main.tex")
            let original = try Data(contentsOf: source)
            try Data("Unpublished edit".utf8).write(to: source)
            XCTAssertThrowsError(try verify())
            try original.write(to: source)

            let ignored = local.appendingPathComponent("private.tex")
            try Data("private.tex\n".utf8).write(to: local.appendingPathComponent(".git/info/exclude"))
            try Data("Local-only data".utf8).write(to: ignored)
            XCTAssertThrowsError(try verify())
            try FileManager.default.removeItem(at: ignored)

            _ = try git(["update-index", "--assume-unchanged", "main.tex"], local)
            XCTAssertThrowsError(try verify())
            _ = try git(["update-index", "--no-assume-unchanged", "main.tex"], local)

            let stage = OverleafSyncRecovery.stage(project, recovery: recovery)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
            XCTAssertThrowsError(try verify())
            try FileManager.default.removeItem(at: stage)

            let head = try OverleafGit.head(local)
            let localOnly = try git(["commit-tree", "HEAD^{tree}", "-p", head, "-m", "Local history"], local)
            _ = try git(["update-ref", "refs/heads/local-only", localOnly], local)
            XCTAssertThrowsError(try verify())
            _ = try git(["update-ref", "-d", "refs/heads/local-only"], local)
            _ = try git(["update-ref", OverleafSyncRecovery.reference(), localOnly], local)
            try verify()

            _ = try git(["commit", "--allow-empty", "-m", "Remote update"], other)
            _ = try git(["push"], other)
            XCTAssertThrowsError(try verify())
            XCTAssertEqual(try Data(contentsOf: source), original)
        }
    }

    func testRemoteChangesMergeWithLocalWorkAndPreserveTypingDuringTransport() throws {
        try fixture { local, other, remote, connection in
            try "Alpha local\nBeta two\n".write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            try "Alpha one\nBeta remote\n".write(to: other.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            _ = try git(["add", "."], other); _ = try git(["commit", "-m", "Remote"], other); _ = try git(["push"], other)
            let prepared = try OverleafGitSync.prepare(connection, root: local, recovery: local.deletingLastPathComponent().appendingPathComponent("Recovery"), transport: remote.path)
            XCTAssertEqual(String(data: try XCTUnwrap(prepared.files["main.tex"]), encoding: .utf8), "Alpha local\nBeta remote\n")
            let current = ["main.tex": Data("Alpha local\nBeta two\nNew typing\n".utf8)]
            let merged = try OverleafGitSync.reconcile(base: prepared.review.localFiles, current: current, result: prepared.files)
            XCTAssertEqual(String(data: try XCTUnwrap(merged["main.tex"]), encoding: .utf8), "Alpha local\nBeta remote\nNew typing\n")
            try OverleafGitSync.publish(prepared)
            XCTAssertEqual(try git(["rev-parse", "main"], remote), prepared.head)
            XCTAssertEqual(try git(["rev-list", "--parents", "-n", "1", prepared.head], prepared.review.stage).split(separator: " ").count, 2, "Overleaf receives a single-parent commit")
            XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("main.tex"), encoding: .utf8), "Alpha local\nBeta two\n", "Transport never resets the live editor's files")
        }
    }
    func testOverlappingEditsRequireReviewAndKeepRecovery() throws {
        try fixture { local, other, remote, connection in
            try "My paragraph\n".write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            try "Their paragraph\n".write(to: other.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
            _ = try git(["add", "."], other); _ = try git(["commit", "-m", "Remote edit"], other); _ = try git(["push"], other)
            let recovery = local.deletingLastPathComponent().appendingPathComponent("Recovery")
            XCTAssertThrowsError(try OverleafGitSync.prepare(connection, root: local, recovery: recovery, transport: remote.path))
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: recovery.path).isEmpty)
            XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("main.tex"), encoding: .utf8), "My paragraph\n")
        }
    }
    func testIdenticalAndIndependentNewFilesAndDeletionConflicts() throws {
        let base = ["main.tex": Data("old".utf8), "image.png": Data([0, 1])]
        let current = base.merging(["notes.tex": Data("notes".utf8)]) { _, new in new }
        var result = base; result["main.tex"] = Data("new".utf8)
        let merged = try OverleafGitSync.reconcile(base: base, current: current, result: result)
        XCTAssertEqual(merged["notes.tex"], current["notes.tex"])
        XCTAssertEqual(merged["main.tex"], result["main.tex"])
        XCTAssertThrowsError(try OverleafGitSync.reconcile(base: base, current: ["main.tex": Data("edited".utf8)], result: [:]))
        XCTAssertThrowsError(try OverleafGitSync.reconcile(base: base, current: ["image.png": Data([4, 5])], result: ["image.png": Data([6, 7])]))
    }
    func testExactSourceMovesDuringTransportKeepTheOtherWritersEdits() throws {
        let original = Data("A unique source\n".utf8), edited = Data("A unique source updated\n".utf8)
        let base = ["old.tex": original], moved = ["folder/new.tex": original]
        let expected = ["folder/new.tex": edited]
        XCTAssertEqual(try OverleafGitSync.reconcile(base: base, current: moved, result: ["old.tex": edited]), expected)
        XCTAssertEqual(try OverleafGitSync.reconcile(base: base, current: ["old.tex": edited], result: moved), expected)
        XCTAssertEqual(try OverleafGitSync.reconcile(base: base, current: moved, result: expected), expected)
        XCTAssertEqual(try OverleafGitSync.reconcile(base: base, current: moved, result: moved), moved)
        XCTAssertThrowsError(try OverleafGitSync.reconcile(base: base, current: moved, result: [:]))
        XCTAssertThrowsError(try OverleafGitSync.reconcile(base: base, current: [:], result: moved))
        XCTAssertThrowsError(try OverleafGitSync.reconcile(base: base, current: moved, result: ["elsewhere.tex": original]))
        XCTAssertThrowsError(try OverleafGitSync.reconcile(base: base, current: moved, result: ["old.tex": edited, "folder/new.tex": edited]))
        XCTAssertThrowsError(try OverleafGitSync.reconcile(base: base, current: ["one.tex": original, "two.tex": original], result: ["old.tex": edited]))
        XCTAssertThrowsError(try OverleafGitSync.reconcile(base: ["old.bin": original], current: ["new.bin": original], result: ["old.bin": edited]))
    }
    @MainActor func testFileLifecycleAndOnlineReopenUseOverleaf() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["REMILE_OVERLEAF_COLLABORATION_CHECKS"] == "1", "Optional collaboration scenario")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let remote = folder.appendingPathComponent("remote.git"), local = folder.appendingPathComponent("local"), other = folder.appendingPathComponent("other")
        _ = try git(["init", "--bare", "--initial-branch=main", remote.path], folder)
        _ = try git(["clone", remote.path, local.path], folder)
        let main = "\\documentclass{article}\n\\begin{document}\nMain manuscript\n\\end{document}\n"
        let note = "Alpha one\nBeta two\n"
        try main.write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try note.write(to: local.appendingPathComponent("note.tex"), atomically: true, encoding: .utf8)
        _ = try git(["add", "."], local); _ = try git(["commit", "-m", "Initial"], local); _ = try git(["push", "origin", "main"], local)
        _ = try git(["clone", remote.path, other.path], folder)
        var project = try TeXProject(local, historyEnabled: false)
        let library = OverleafLibrary(directory: folder.appendingPathComponent("Library"))
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24), name: "Fixture", account: "Test", branch: "main")
        var workspace = OverleafOnlineWorkspace(transport: remote.path)
        await workspace.start(project: project, library: library, connection: connection); await workspace.retry()
        XCTAssertTrue(workspace.connected, workspace.issue ?? "Not connected")
        library.offlineMode = true; await workspace.networkChanged()
        let checks = workspace.automationStatus["gitChecks"] as? Int
        XCTAssertFalse(project.overleafEditingLocked)
        await workspace.flush()
        XCTAssertEqual(workspace.automationStatus["gitChecks"] as? Int, checks)
        await workspace.stop()
        _ = try git(["mv", "note.tex", "renamed.tex"], other)
        try "Remote new source\n".write(to: other.appendingPathComponent("remote.tex"), atomically: true, encoding: .utf8)
        _ = try git(["add", "."], other); _ = try git(["commit", "-m", "Rename and add while offline"], other); _ = try git(["push"], other)
        project = try TeXProject(local, historyEnabled: false)
        workspace = OverleafOnlineWorkspace(transport: remote.path)
        library.offlineMode = false
        await workspace.start(project: project, library: library, connection: connection); await workspace.retry()
        XCTAssertTrue(workspace.connected, workspace.issue ?? "Not connected after restart")
        XCTAssertFalse(workspace.requiresGitReview)
        XCTAssertNil(project.buffers["note.tex"])
        XCTAssertEqual(project.buffers["renamed.tex"], note)
        XCTAssertEqual(project.buffers["remote.tex"], "Remote new source\n")
        _ = try git(["pull", "--ff-only"], other)
        _ = try git(["rm", "remote.tex"], other)
        _ = try git(["commit", "-m", "Delete unchanged source"], other); _ = try git(["push"], other)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while project.compiling, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        project.newFile()
        XCTAssertNotNil(project.newItemDraft)
        XCTAssertTrue(project.finishNewItem("local.tex"))
        project.updateBuffer("local.tex", to: "Local new source\n"); workspace.edited()
        await workspace.retry()
        XCTAssertTrue(workspace.connected, workspace.issue ?? "Not connected after deletion")
        XCTAssertNil(project.buffers["remote.tex"])
        XCTAssertEqual(try git(["show", "main:local.tex"], remote), "Local new source")
        XCTAssertEqual(project.buffers["main.tex"], main)
        XCTAssertEqual(workspace.pendingDocumentCount, 0)
        await workspace.stop()
    }
    @MainActor func testOnlineWorkspaceReceivesAndPublishesWithoutReloadingTheEditor() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let remote = folder.appendingPathComponent("remote.git"), local = folder.appendingPathComponent("local"), other = folder.appendingPathComponent("other")
        _ = try git(["init", "--bare", "--initial-branch=main", remote.path], folder)
        _ = try git(["clone", remote.path, local.path], folder)
        let source = "\\documentclass{article}\n\\begin{document}\nFirst\n\\end{document}\n"
        try source.write(to: local.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        _ = try git(["add", "."], local); _ = try git(["commit", "-m", "Initial"], local); _ = try git(["push", "origin", "main"], local)
        _ = try git(["clone", remote.path, other.path], folder)
        let project = try TeXProject(local, historyEnabled: false)
        XCTAssertEqual(project.files, ["main.tex"])
        let identity = project.identity
        let library = OverleafLibrary(directory: folder.appendingPathComponent("Library"))
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24), name: "Fixture", account: "Test", branch: "main")
        let interval: TimeInterval = 2
        let workspace = OverleafOnlineWorkspace(transport: remote.path, collaborationInterval: interval)
        await workspace.start(project: project, library: library, connection: connection)
        await workspace.retry()
        XCTAssertTrue(workspace.connected, workspace.issue ?? "Not connected")
        XCTAssertEqual(workspace.automationStatus["mode"] as? String, "online")
        let idleCheck = try XCTUnwrap(workspace.automationStatus["nextCheckAt"] as? TimeInterval)
        XCTAssertGreaterThan(idleCheck - Date().timeIntervalSince1970, 25, "Opening an unchanged project must not start rapid polling")
        XCTAssertLessThanOrEqual(idleCheck - Date().timeIntervalSince1970, 30)
        project.updateBuffer("main.tex", to: source.replacingOccurrences(of: "First", with: "Local"))
        try (source + "% Remote collaborator\n").write(to: other.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        _ = try git(["add", "."], other); _ = try git(["commit", "-m", "Independent simultaneous edit"], other); _ = try git(["push"], other)
        workspace.edited()
        try await Task.sleep(for: .milliseconds(20))
        let sleepers = workspace.automationStatus["schedulerStarts"] as? Int
        for _ in 0..<100 { workspace.edited() }
        XCTAssertEqual(workspace.automationStatus["schedulerStarts"] as? Int, sleepers, "Typing should reuse a sleeper that already wakes before the next edit deadline")
        let uploadDeadline = ContinuousClock.now.advanced(by: .seconds(14))
        while workspace.pendingDocumentCount > 0, ContinuousClock.now < uploadDeadline {
            try await Task.sleep(for: .milliseconds(150))
        }
        XCTAssertEqual(workspace.pendingDocumentCount, 0, "Local edits must publish automatically before the idle remote check")
        XCTAssertTrue(workspace.connected, workspace.issue ?? "Not connected")
        XCTAssertFalse(workspace.requiresGitReview)
        XCTAssertEqual(project.buffers["main.tex"], source.replacingOccurrences(of: "First", with: "Local") + "% Remote collaborator\n")
        let collaborationCheck = try XCTUnwrap(workspace.automationStatus["nextCheckAt"] as? TimeInterval)
        XCTAssertLessThanOrEqual(collaborationCheck - Date().timeIntervalSince1970, interval, "Incoming work keeps collaboration responsive")
        let checks = workspace.automationStatus["gitChecks"] as? Int
        workspace.setVisible(false); workspace.setVisible(true); workspace.foregrounded()
        await workspace.flush()
        XCTAssertEqual(workspace.automationStatus["gitChecks"] as? Int, checks, "Quick window changes must not trigger repeated fetches")
        XCTAssertEqual(try git(["show", "main:main.tex"], remote), project.buffers["main.tex"]?.trimmingCharacters(in: .whitespacesAndNewlines))
        _ = try git(["pull", "--ff-only"], other)
        var updated = project.buffers["main.tex"]!.replacingOccurrences(of: "Local", with: "Remote")
        try updated.write(to: other.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        _ = try git(["add", "."], other); _ = try git(["commit", "-m", "Remote"], other); _ = try git(["push"], other)
        project.compiling = true
        workspace.compilingSource()
        let fetchDeadline = ContinuousClock.now.advanced(by: .seconds(14))
        while (project.buffers["main.tex"] != updated || workspace.syncingFiles), ContinuousClock.now < fetchDeadline {
            try await Task.sleep(for: .milliseconds(150))
        }
        project.compiling = false
        XCTAssertEqual(project.buffers["main.tex"], updated)
        let incomingTransfers = try XCTUnwrap(workspace.automationStatus["lastGitTransfers"] as? [[String: Any]])
        XCTAssertEqual(incomingTransfers.compactMap { $0["phase"] as? String }, ["fetch"])
        XCTAssertEqual(project.identity, identity)
        XCTAssertEqual(workspace.pendingDocumentCount, 0)
        _ = try git(["pull", "--ff-only"], other)
        project.updateBuffer("main.tex", to: updated.replacingOccurrences(of: "Remote", with: "Local conflict"))
        updated = updated.replacingOccurrences(of: "Remote", with: "Remote conflict")
        try updated.write(to: other.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        _ = try git(["add", "."], other); _ = try git(["commit", "-m", "Overlapping writing"], other); _ = try git(["push"], other)
        workspace.edited(); await workspace.retry()
        XCTAssertTrue(workspace.connected, workspace.issue ?? "Not connected after reconciling overlap")
        XCTAssertFalse(workspace.requiresGitReview)
        XCTAssertNotNil(workspace.recoveredDraftsDirectory)
        XCTAssertEqual(project.buffers["main.tex"], updated)
        XCTAssertEqual(workspace.pendingDocumentCount, 0)
        let preview = PDFDocument()
        project.pdf = preview
        library.offlineMode = true
        await workspace.networkChanged()
        let checksBeforeLocalSave = workspace.automationStatus["gitChecks"] as? Int
        XCTAssertFalse(project.overleafEditingLocked)
        XCTAssertTrue(project.pdf === preview)
        project.selected = "main.tex"
        let offlineDraft = updated + "% Saved without network\n"
        project.source.wrappedValue = offlineDraft
        XCTAssertEqual(project.buffers["main.tex"], offlineDraft)
        workspace.edited()
        try await Task.sleep(for: .milliseconds(1300))
        XCTAssertFalse(project.dirty)
        XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("main.tex"), encoding: .utf8), project.buffers["main.tex"])
        XCTAssertEqual(workspace.automationStatus["localSaved"] as? Bool, true)
        XCTAssertEqual(workspace.automationStatus["gitChecks"] as? Int, checksBeforeLocalSave)
        let unavailable = folder.appendingPathComponent("unavailable.git")
        try FileManager.default.moveItem(at: remote, to: unavailable)
        library.offlineMode = false
        await workspace.retry(); await workspace.retry()
        let failedCheck = try XCTUnwrap(workspace.automationStatus["nextCheckAt"] as? TimeInterval)
        XCTAssertGreaterThan(failedCheck - Date().timeIntervalSince1970, 25)
        let failedTransfers = try XCTUnwrap(workspace.automationStatus["lastGitTransfers"] as? [[String: Any]])
        XCTAssertEqual(failedTransfers.count, 1)
        XCTAssertEqual(failedTransfers.first?["phase"] as? String, "fetch")
        XCTAssertEqual(failedTransfers.first?["succeeded"] as? Bool, false)
        await workspace.retry()
        XCTAssertFalse(workspace.connected)
        XCTAssertTrue(workspace.hasUnconfirmedEdits)
        XCTAssertTrue(workspace.connectionRetriesExhausted)
        XCTAssertFalse(project.overleafEditingLocked)
        XCTAssertTrue(project.pdf === preview)
        library.offlineMode = true
        await workspace.networkChanged()
        try FileManager.default.moveItem(at: unavailable, to: remote)
        library.offlineMode = false
        await workspace.networkChanged()
        let recoveryCheck = try XCTUnwrap(workspace.automationStatus["nextCheckAt"] as? TimeInterval)
        XCTAssertLessThanOrEqual(recoveryCheck - Date().timeIntervalSince1970, 15, "Restored connectivity should release a transport backoff")
        await workspace.retry()
        XCTAssertTrue(workspace.connected)
        XCTAssertFalse(workspace.hasUnconfirmedEdits)
        XCTAssertTrue(project.pdf === preview)
        let published = try git(["show", "main:main.tex"], remote)
        XCTAssertEqual(published, offlineDraft.trimmingCharacters(in: .whitespacesAndNewlines))
        await workspace.stop()
        project.updateBuffer("main.tex", to: updated + "% Offline draft\n")
        await workspace.flush()
        XCTAssertEqual(try git(["show", "main:main.tex"], remote), published)
    }

}
