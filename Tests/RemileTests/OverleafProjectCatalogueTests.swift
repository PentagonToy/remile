import Foundation
import XCTest
@testable import Remile

final class OverleafProjectCatalogueTests: XCTestCase {
    @MainActor func testOpeningAProjectUsesTheNativeEditor() {
        XCTAssertEqual(OverleafLibrary.opening(hasDownload: false, online: true, allowsGit: true), .download)
        XCTAssertEqual(OverleafLibrary.opening(hasDownload: false, online: true, allowsGit: false), .unavailable)
        XCTAssertEqual(OverleafLibrary.opening(hasDownload: false, online: false, allowsGit: true), .offline)
        XCTAssertEqual(OverleafLibrary.opening(hasDownload: true, online: true, allowsGit: true), .local)
        XCTAssertEqual(OverleafLibrary.opening(hasDownload: true, online: false, allowsGit: false), .local)
    }

    func testRemovingLegacyCopiesKeepsOtherProjectsAndDoesNotFollowCacheLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sources = root.appendingPathComponent("LiveSources")
        let liveFiles = root.appendingPathComponent("LiveFiles")
        let external = root.appendingPathComponent("OtherFiles")
        let project = UUID(), other = UUID()
        let cachedFiles = liveFiles.appendingPathComponent(project.uuidString)
        let manager = FileManager.default
        for url in [sources, cachedFiles, external] { try manager.createDirectory(at: url, withIntermediateDirectories: true) }
        defer { try? manager.removeItem(at: root) }
        let baseline = OverleafSourceArchive.baseline(project, under: root)
        let otherBaseline = OverleafSourceArchive.baseline(other, under: root)
        let document = cachedFiles.appendingPathComponent("main.tex")
        let externalCopy = external.appendingPathComponent(project.uuidString)
        for url in [baseline, otherBaseline, document, externalCopy] { try Data("fixture".utf8).write(to: url) }

        try OverleafSourceArchive.removeLegacyCopies(project, under: root)
        XCTAssertFalse(manager.fileExists(atPath: baseline.path))
        XCTAssertFalse(manager.fileExists(atPath: cachedFiles.path))
        XCTAssertTrue(manager.fileExists(atPath: otherBaseline.path))
        try manager.removeItem(at: liveFiles)
        try manager.createSymbolicLink(at: liveFiles, withDestinationURL: external)
        XCTAssertThrowsError(try OverleafSourceArchive.removeLegacyCopies(project, under: root))
        XCTAssertTrue(manager.fileExists(atPath: externalCopy.path))
    }

    @MainActor func testLibraryGridUsesAvailableWidth() throws {
        let columns = OverleafLibraryWorkspace.cardColumns(width: 2200, minimum: 218, spacing: 12)
        XCTAssertEqual(columns.count, 9)
        guard case let .fixed(width) = try XCTUnwrap(columns.first).size else { return XCTFail("Expected fixed columns") }
        XCTAssertEqual(width * 9 + 12 * 8, 2200, accuracy: 0.01)
        XCTAssertEqual(OverleafLibraryWorkspace.cardColumns(width: 680, minimum: 218, spacing: 12).count, 3)
        XCTAssertEqual(OverleafLibraryWorkspace.cardColumns(width: 160, minimum: 270, spacing: 14).count, 1)
    }

    func testProjectSelectionExtendsRangesAndDragsOnlyVisibleSelectedCards() {
        var selection = OverleafLibraryWorkspace.ProjectSelection()
        let visible = ["A", "B", "C", "D", "E"]
        selection.select("A", among: visible)
        selection.select("C", among: visible, extending: true)
        XCTAssertEqual(selection.dragIDs(startingAt: "C", among: visible), ["A", "C"])
        XCTAssertEqual(selection.dragIDs(startingAt: "D", among: visible), ["D"])
        selection.select("E", among: visible, extending: true, range: true)
        XCTAssertEqual(selection.ids, ["A", "C", "D", "E"])
        selection.select("C", among: visible, extending: true)
        XCTAssertEqual(selection.ids, ["A", "D", "E"])
        selection.keepVisible(["B", "D", "E"])
        XCTAssertEqual(selection.anchor, "D")
        XCTAssertEqual(selection.ids, ["D", "E"])
        selection.selectAll(visible)
        XCTAssertEqual(selection.dragIDs(startingAt: "C", among: visible), visible)
    }

    func testProjectDragDistinguishesMovesFromAdds() throws {
        let account = UUID()
        let move = OverleafLibraryWorkspace.ProjectDrag(profile: account, projectIDs: ["one", "two", "three", "unknown", "one"], sourceTag: "A")
        let tags: [String: Set<String>] = ["one": ["A"], "two": ["A", "B"], "three": ["B"]]
        let payload = try JSONDecoder().decode(OverleafLibraryWorkspace.ProjectDrag.self, from: JSONEncoder().encode(move))
        XCTAssertEqual(payload.eligibleIDs(into: "B", on: account, projectTags: tags), ["one", "two"])
        XCTAssertTrue(payload.eligibleIDs(into: "A", on: account, projectTags: tags).isEmpty)
        XCTAssertTrue(payload.eligibleIDs(into: "B", on: UUID(), projectTags: tags).isEmpty)
        let add = OverleafLibraryWorkspace.ProjectDrag(profile: account, projectIDs: move.projectIDs, sourceTag: nil)
        XCTAssertEqual(add.eligibleIDs(into: "B", on: account, projectTags: tags), ["one"])
    }

    @MainActor func testBatchTagTransferReportsCompletedProjectsAndStopsAtAFailure() async throws {
        let projects = ["a", "b", "c"].map { String(repeating: $0, count: 24) }
        let source = String(repeating: "d", count: 24), destination = String(repeating: "e", count: 24)
        var calls: [String] = []
        var completed: [Int] = []
        do {
            try await OverleafReviewWrite.applyTagTransfers(projectIDs: projects, destination: destination, removing: source,
                                                            progress: { completed.append($0) }) { tag, change in
                calls.append(try change.route(tagID: tag).method)
                if calls.count == 3 { throw OverleafWebClient.Failure.permission }
            }
            XCTFail("The failed transfer should be reported")
        } catch {
            XCTAssertEqual(calls, ["POST", "DELETE", "POST"])
            XCTAssertEqual(completed, [1])
        }
    }

    @MainActor func testPaletteMapsOverleafColorsAndValidatesColorEditing() throws {
        typealias Palette = OverleafTagMark.PaletteColor
        XCTAssertEqual(Palette(overleaf: "#43a7f0"), .sky)
        XCTAssertEqual(Palette.gold.rawValue, "#E4CA3E")
        XCTAssertNil(Palette(overleaf: "#123456"))
        XCTAssertEqual(Set(Palette.allCases.map(\.rawValue)).count, 9)

        let tag = String(repeating: "a", count: 24)
        let change = OverleafReviewWrite.TagChange.color(name: "Research", value: .sky)
        let route = try change.route(tagID: tag)
        XCTAssertEqual(route.path, "/tag/\(tag)/edit")
        XCTAssertEqual(route.method, "POST")
        XCTAssertThrowsError(try change.route(tagID: "../tag"))
        XCTAssertFalse(OverleafReviewWrite.validTagName(String(repeating: "a", count: 51)))
    }

    @MainActor func testAccountPlanIsOptionalAndProjectAccessSurvivesReopening() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = OverleafLibrary(directory: directory)
        let unassigned = try XCTUnwrap(library.saveAccount(name: "University", token: ""))
        XCTAssertNil(unassigned.plan)
        let personal = try XCTUnwrap(library.saveAccount(name: "Personal", token: "", plan: .free))
        XCTAssertFalse(personal.allowsGit)
        library.setPlan(.free, premiumProjectAccess: true, for: personal.id)
        let reopened = OverleafLibrary(directory: directory)
        XCTAssertEqual(reopened.accounts.first { $0.id == unassigned.id }, unassigned)
        let updated = try XCTUnwrap(reopened.accounts.first { $0.id == personal.id })
        XCTAssertEqual(updated.plan, .free)
        XCTAssertTrue(updated.allowsGit)
    }

    @MainActor func testLibraryRestoresLastAccountAndFallsBackAfterDeletion() {
        let first = OverleafLibrary.Account(id: UUID(), name: "First")
        let second = OverleafLibrary.Account(id: UUID(), name: "Second")
        let accounts = [first, second]

        XCTAssertEqual(OverleafLibraryWorkspace.preferredAccount(second.id.uuidString, in: accounts), second)
        XCTAssertEqual(OverleafLibraryWorkspace.preferredAccount(second.id.uuidString, in: [first]), first)
        XCTAssertEqual(OverleafLibraryWorkspace.preferredAccount("", in: accounts), first)
        XCTAssertNil(OverleafLibraryWorkspace.preferredAccount(first.id.uuidString, in: []))
    }

    @MainActor func testTagOptionsAndFoldersIncludeEmptyTags() async throws {
        let projectID = String(repeating: "a", count: 24)
        let folderData = Data("""
            [{"_id":"active","name":"Active","project_ids":["\(projectID)"]},
             {"_id":"empty","name":"Empty","project_ids":[]}]
            """.utf8)
        let options = try OverleafWebClient.parseTagOptions(folderData, projectID: projectID)
        XCTAssertEqual(options.map(\.id), ["active", "empty"])
        XCTAssertEqual(options.map(\.included), [true, false])

        var folders: [OverleafWebClient.Tag] = []
        let projects = try await OverleafWebClient.projects(UUID(), onTags: { folders = $0 }) { path, _ in
            if path == "/tag" { return folderData }
            return Data(#"{"projects":[]}"#.utf8)
        }
        XCTAssertTrue(projects.isEmpty)
        XCTAssertEqual(folders.map(\.id), ["active", "empty"])
    }

    @MainActor func testTagWritesUseOnlyValidatedTagRoutes() throws {
        let tagID = String(repeating: "a", count: 24)
        let projectID = String(repeating: "b", count: 24)
        typealias Change = OverleafReviewWrite.TagChange
        let renamed = try Change.rename("Research").route(tagID: tagID)
        XCTAssertEqual(renamed.path, "/tag/\(tagID)/rename")
        XCTAssertEqual(renamed.method, "POST")

        let added = try Change.membership(projectID: projectID, included: true).route(tagID: tagID)
        XCTAssertEqual(added.path, "/tag/\(tagID)/project/\(projectID)")
        XCTAssertEqual(added.method, "POST")
        let removed = try Change.membership(projectID: projectID, included: false).route(tagID: tagID)
        XCTAssertEqual(removed.path, added.path)
        XCTAssertEqual(removed.method, "DELETE")

        XCTAssertThrowsError(try Change.rename("Research").route(tagID: "../project"))
        XCTAssertThrowsError(try Change.rename("").route(tagID: tagID))
        XCTAssertThrowsError(try Change.membership(projectID: "../tag", included: true).route(tagID: tagID))
    }

    @MainActor func testTagTransferAddsBeforeRemovingAndNeverRemovesAfterARejectedAdd() async throws {
        let project = String(repeating: "a", count: 24)
        let source = String(repeating: "b", count: 24)
        let destination = String(repeating: "c", count: 24)
        var methods: [String] = []
        let write: (String, OverleafReviewWrite.TagChange) async throws -> Void = { tag, change in
            methods.append(try change.route(tagID: tag).method)
        }

        try await OverleafReviewWrite.applyTagTransfer(projectID: project, destination: destination, removing: source, write: write)
        XCTAssertEqual(methods, ["POST", "DELETE"])
        methods = []
        try await OverleafReviewWrite.applyTagTransfer(projectID: project, destination: destination, removing: nil, write: write)
        XCTAssertEqual(methods, ["POST"])
        methods = []
        try await OverleafReviewWrite.applyTagTransfer(projectID: project, destination: source, removing: source, write: write)
        XCTAssertTrue(methods.isEmpty)
        do {
            try await OverleafReviewWrite.applyTagTransfer(projectID: project, destination: destination, removing: source) { tag, change in
                try await write(tag, change)
                throw OverleafWebClient.Failure.permission
            }
            XCTFail("The failed addition should be reported")
        } catch {
            XCTAssertEqual(methods, ["POST"])
        }
    }

    @MainActor func testDuplicateProjectRouteValidatesEveryIdentifier() throws {
        let project = String(repeating: "a", count: 24)
        let tag = String(repeating: "b", count: 24)
        XCTAssertEqual(try OverleafReviewWrite.duplicatePath(projectID: project, name: "Paper (Copy)", tags: [tag]), "/Project/\(project)/clone")
        XCTAssertThrowsError(try OverleafReviewWrite.duplicatePath(projectID: "../tag", name: "Paper", tags: []))
        XCTAssertThrowsError(try OverleafReviewWrite.duplicatePath(projectID: project, name: "", tags: []))
        XCTAssertThrowsError(try OverleafReviewWrite.duplicatePath(projectID: project, name: "Paper", tags: ["../tag"]))
    }

    @MainActor func testPickerPresentationUpdatesForSearchAccountAndConnectedProjects() {
        let first = UUID(), second = UUID()
        let tag = OverleafWebClient.Tag(id: "research", name: "Research", color: nil)
        let paper = OverleafWebClient.Project(id: "paper", name: "First paper", tags: [tag])
        let note = OverleafWebClient.Project(id: "note", name: "Unfiled note")
        let catalogue = [paper, note]
        let connection = OverleafConnection(id: UUID(), profileID: first, projectID: paper.id,
                                            name: paper.name, account: "First", branch: "main")
        let presentation = OverleafProjects.CataloguePresentation()

        let grouped = presentation.results(for: catalogue, profile: second, connected: [connection], query: "")
        XCTAssertEqual(grouped.groups.map(\.id), [.tag(tag.id), .untagged])
        let filtered = presentation.results(for: catalogue, profile: second, connected: [connection], query: "research")
        XCTAssertEqual(filtered.projects, [paper])
        XCTAssertTrue(filtered.groups.isEmpty)

        let remaining = presentation.results(for: catalogue, profile: first, connected: [connection], query: "")
        XCTAssertEqual(remaining.projects, [note])
        XCTAssertTrue(remaining.groups.isEmpty)
        let refreshed = presentation.results(for: catalogue, profile: first, connected: [], query: "")
        XCTAssertEqual(refreshed.projects, catalogue)
        let untagged = OverleafWebClient.Project(id: paper.id, name: paper.name)
        let updated = presentation.results(for: [untagged, note], profile: first, connected: [], query: "")
        XCTAssertTrue(updated.groups.isEmpty)
    }

    func testCatalogueFetchResumesOnlyWhenTheListNeedsLoading() {
        let profile = UUID()
        let initial = OverleafProjects.CatalogueLoad(profile: profile, revision: 0, online: true)
        let offline = OverleafProjects.CatalogueLoad(profile: profile, revision: 0, online: false)
        let refresh = OverleafProjects.CatalogueLoad(profile: profile, revision: 1, online: true)
        let otherAccount = OverleafProjects.CatalogueLoad(profile: UUID(), revision: 0, online: true)
        let noAccount = OverleafProjects.CatalogueLoad(profile: nil, revision: 0, online: true)

        XCTAssertFalse(noAccount.shouldFetch(after: nil))
        XCTAssertFalse(offline.shouldFetch(after: nil))
        XCTAssertTrue(initial.shouldFetch(after: nil))
        XCTAssertFalse(initial.shouldFetch(after: initial))
        XCTAssertTrue(refresh.shouldFetch(after: initial))
        XCTAssertTrue(otherAccount.shouldFetch(after: initial))
    }

    @MainActor func testCreatingAnotherWindowPreservesAnExistingReviewStage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let review = root.appendingPathComponent("Reviews/current-review")
        try FileManager.default.createDirectory(at: review, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = review.appendingPathComponent("main.tex")
        try "Review in progress".write(to: draft, atomically: true, encoding: .utf8)

        let secondWindow = OverleafLibrary(directory: root)

        XCTAssertEqual(secondWindow.directory, root)
        XCTAssertEqual(try String(contentsOf: draft, encoding: .utf8), "Review in progress")
    }

    @MainActor func testWorkOfflineBlocksOverleafEntryAndClosesTheLibrary() throws {
        let suite = "remile.overleaf-offline-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = NetworkAccessGate(defaults: defaults)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = OverleafLibrary(directory: root, connectionNoticeDefaults: defaults, networkAccess: gate)
        var enteredProject = false
        library.requestConnection { enteredProject = true }
        XCTAssertTrue(library.connectionNoticePresented)
        library.respondToConnectionNotice(agree: true)
        gate.setOffline(true)
        library.finishConnectionNotice()
        XCTAssertFalse(enteredProject)

        library.openLibrary()
        XCTAssertFalse(library.browsing)
        XCTAssertNotNil(library.error)

        gate.setOffline(false)
        library.openLibrary()
        XCTAssertTrue(library.browsing)
        gate.setOffline(true)
        XCTAssertFalse(library.browsing)
    }

    @MainActor func testCataloguePersistsMetadataWithoutDownloadingProjects() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = OverleafLibrary(directory: root)
        let account = try XCTUnwrap(library.saveAccount(name: "Fixture", token: ""))
        let tag = OverleafWebClient.Tag(id: "research", name: "Research", color: nil)
        let project = OverleafWebClient.Project(id: String(repeating: "a", count: 24), name: "Sample", tags: [tag])
        try library.rememberCatalogue([project], profile: account.id)
        let restored = OverleafLibrary(directory: root)
        XCTAssertEqual(restored.catalogue[account.id], [project])
        XCTAssertTrue(restored.projects.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Projects").path))
        var partial = project
        partial.tags = []
        partial.tagsLoaded = false
        try restored.rememberCatalogue([partial], profile: account.id)
        XCTAssertEqual(restored.catalogue[account.id]?.first?.tags, [tag])
        var legacy = project
        legacy.localName = "Local title"
        try JSONEncoder().encode([account.id: [legacy]]).write(to: root.appendingPathComponent("project-catalogue.json"))
        let withAlias = OverleafLibrary(directory: root)
        try withAlias.rememberCatalogue([.init(id: project.id, name: "Remote title")], profile: account.id)
        let refreshed = OverleafLibrary(directory: root)
        XCTAssertEqual(refreshed.catalogue[account.id]?.first?.name, "Remote title")
        XCTAssertEqual(refreshed.catalogue[account.id]?.first?.localName, "Local title")
        XCTAssertTrue(refreshed.projects.isEmpty)
    }

    @MainActor func testDownloadedProjectStaysAvailableInWorkOffline() throws {
        let suite = "remile.overleaf-offline-cache." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let gate = NetworkAccessGate(defaults: defaults)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        defaults.set(OverleafConnectionNotice.version, forKey: OverleafConnectionNotice.key)
        let project = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24),
                                         name: "Downloaded", account: "Fixture", branch: "main")
        let root = OverleafLibrary.projectRoot(project, directory: directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode([project]).write(to: directory.appendingPathComponent("projects.json"))
        let library = OverleafLibrary(directory: directory, connectionNoticeDefaults: defaults, networkAccess: gate)

        gate.setOffline(true)
        library.openLibrary()
        XCTAssertTrue(library.browsing)
        XCTAssertFalse(library.connectionNoticePresented)
        var opened = false
        library.requestConnection(allowOffline: library.hasLocalCopy(project)) { opened = true }
        XCTAssertTrue(opened)
        library.openLibrary(add: true)
        XCTAssertFalse(library.presented)
        gate.setOffline(false)
        gate.setOffline(true)
        XCTAssertTrue(library.browsing)
    }

    @MainActor func testProjectRenameUpdatesBothCachedNamesOnlyAfterOverleafConfirms() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let initial = OverleafLibrary(directory: root)
        let profile = try XCTUnwrap(initial.saveAccount(name: "Fixture", token: "")).id
        let projectID = String(repeating: "a", count: 24)
        let project = OverleafConnection(id: UUID(), profileID: profile, projectID: projectID,
                                         name: "Legacy name", account: "Fixture", branch: "main")
        try FileManager.default.createDirectory(at: OverleafLibrary.projectRoot(project, directory: root), withIntermediateDirectories: true)
        try JSONEncoder().encode([project]).write(to: root.appendingPathComponent("projects.json"))
        let remote = OverleafWebClient.Project(id: projectID, name: "Old title", localName: "Legacy name")
        try JSONEncoder().encode([profile: [remote]]).write(to: root.appendingPathComponent("project-catalogue.json"))
        let library = OverleafLibrary(directory: root)

        do {
            try await library.renameProject(projectID, profile: profile, to: "Denied") { _, _, _ in
                throw OverleafProjectRename.Failure.permission
            }
            XCTFail("The permission error should be reported")
        } catch OverleafProjectRename.Failure.permission {}
        XCTAssertEqual(library.projects.first?.name, "Legacy name")
        XCTAssertEqual(library.catalogue[profile]?.first, remote)
        XCTAssertEqual(library.projectNameRevision, 0)

        library.offlineMode = true
        do {
            try await library.renameProject(projectID, profile: profile, to: "Offline") { _, _, _ in
                XCTFail("Offline rename must not send a request")
            }
            XCTFail("Offline rename should fail")
        } catch {}
        library.offlineMode = false

        try await library.renameProject(projectID, profile: profile, to: "Legacy name") { id, account, name in
            XCTAssertEqual(id, projectID)
            XCTAssertEqual(account, profile)
            XCTAssertEqual(name, "Legacy name")
            XCTAssertEqual(library.catalogue[profile]?.first, remote)
        }
        try await library.renameProject(projectID, profile: profile, to: "New / title") { _, _, _ in
            XCTAssertEqual(library.projects.first?.name, "Legacy name")
        }
        let restored = OverleafLibrary(directory: root)
        XCTAssertEqual(restored.projects.first?.name, "New / title")
        XCTAssertEqual(restored.catalogue[profile]?.first?.name, "New / title")
        XCTAssertNil(restored.catalogue[profile]?.first?.localName)
        XCTAssertEqual(library.projectNameRevision, 2)
    }

    @MainActor func testRemoteTrashAndUndoKeepTheDownloadAndWaitForConfirmation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let projectID = String(repeating: "a", count: 24)
        let profile = UUID(), otherProfile = UUID()
        let connection = OverleafConnection(id: UUID(), profileID: profile, projectID: projectID,
                                            name: "Draft", account: "Fixture", branch: "main")
        let folder = OverleafLibrary.projectRoot(connection, directory: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = folder.appendingPathComponent("main.tex")
        let bytes = Data("Unsynced local draft".utf8)
        try bytes.write(to: source)
        try JSONEncoder().encode([connection]).write(to: root.appendingPathComponent("projects.json"))
        let accounts = [
            OverleafLibrary.Account(id: profile, name: "Fixture"),
            OverleafLibrary.Account(id: otherProfile, name: "Collaborator")
        ]
        try JSONEncoder().encode(accounts).write(to: root.appendingPathComponent("accounts.json"))

        let library = OverleafLibrary(directory: root)
        let cloud = OverleafWebClient.Project(id: projectID, name: "Draft", downloadID: connection.id)
        try library.rememberCatalogue([cloud], profile: profile)
        try library.rememberCatalogue([.init(id: projectID, name: cloud.name)], profile: otherProfile)
        let move = try OverleafReviewWrite.projectTrashRoute(projectID, trashed: true)
        let undo = try OverleafReviewWrite.projectTrashRoute(projectID, trashed: false)
        XCTAssertEqual(move.path, "/project/\(projectID)/trash")
        XCTAssertEqual(undo.path, move.path)
        XCTAssertEqual(move.method, "POST")
        XCTAssertEqual(undo.method, "DELETE")
        XCTAssertThrowsError(try OverleafReviewWrite.projectTrashRoute(projectID + "/delete", trashed: true))

        do {
            try await library.setProjectTrashed(projectID, profile: profile, trashed: true) { _, _, _ in
                throw OverleafWebClient.Failure.permission
            }
            XCTFail("An unconfirmed move should fail")
        } catch OverleafWebClient.Failure.permission {}
        XCTAssertNil(library.projectsForLibrary(profile).first?.trashed)
        XCTAssertFalse(library.busy)

        try await library.setProjectTrashed(projectID, profile: profile, trashed: true) { id, account, trashed in
            XCTAssertEqual(id, projectID)
            XCTAssertEqual(account, profile)
            XCTAssertTrue(trashed)
            XCTAssertNil(library.projectsForLibrary(profile).first?.trashed)
        }
        try library.rememberCatalogue([], profile: profile)
        let reopened = OverleafLibrary(directory: root)
        XCTAssertEqual(reopened.projects, [connection])
        XCTAssertEqual(reopened.projectsForLibrary(profile).first?.trashed, true)
        XCTAssertNil(reopened.projectsForLibrary(otherProfile).first?.trashed)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        let portable = SharedOverleafCatalogue.portableProjects(reopened.projectsForLibrary(profile))
        XCTAssertEqual(portable.first?.trashed, true)
        XCTAssertNil(portable.first?.downloadID)

        try await reopened.setProjectTrashed(projectID, profile: profile, trashed: false) { id, account, trashed in
            XCTAssertEqual(id, projectID)
            XCTAssertEqual(account, profile)
            XCTAssertFalse(trashed)
            XCTAssertEqual(reopened.projectsForLibrary(profile).first?.trashed, true)
        }
        XCTAssertEqual(reopened.projectsForLibrary(profile).first?.downloadID, connection.id)
        XCTAssertNil(reopened.projectsForLibrary(profile).first?.trashed)
        XCTAssertEqual(try Data(contentsOf: source), bytes)

        try await reopened.setProjectTrashed(projectID, profile: profile, trashed: true) { _, _, _ in }
        try reopened.rememberCatalogue([.init(id: projectID, name: "Restored in browser")], profile: profile)
        XCTAssertNil(reopened.projectsForLibrary(profile).first?.trashed)
        XCTAssertEqual(reopened.projectsForLibrary(profile).first?.downloadID, connection.id)
    }

    @MainActor func testInterruptedRemovalKeepsTheCloudCardAndItsLocalIdentity() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24),
                                            name: "Sample", account: "Fixture", branch: "main")
        let item = OverleafWebClient.Project(id: connection.projectID, name: connection.name, downloadID: connection.id)
        try JSONEncoder().encode([connection]).write(to: root.appendingPathComponent("projects.json"))
        try JSONEncoder().encode([connection.profileID: [item]]).write(to: root.appendingPathComponent("project-catalogue.json"))
        let restored = OverleafLibrary(directory: root)
        XCTAssertTrue(restored.projects.isEmpty)
        XCTAssertEqual(restored.catalogue[connection.profileID], [item])
        try restored.rememberCatalogue([.init(id: item.id, name: "Renamed")], profile: connection.profileID)
        XCTAssertEqual(restored.catalogue[connection.profileID]?.first?.downloadID, connection.id)
    }

    @MainActor func testBulkCleanupChecksEachCopyAndKeepsBlockedProjects() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = UUID()
        let projects = ["Open", "Pending", "Legacy"].enumerated().map { index, name in
            OverleafConnection(id: UUID(), profileID: profile, projectID: String(repeating: String(index), count: 24),
                               name: name, account: "Fixture", branch: "main")
        }
        for project in projects {
            let path = OverleafLibrary.projectRoot(project, directory: root)
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        }
        try JSONEncoder().encode(projects).write(to: root.appendingPathComponent("projects.json"))
        let library = OverleafLibrary(directory: root)
        library.pendingFiles.insert(projects[1].id)
        var checked: [UUID] = []
        let opened = library.root(projects[0])
        let failures = await library.freeSpace(projects + [projects[0]], isOpen: { $0 == opened }, didRemove: { _ in
            XCTFail("Blocked local copies must stay on disk")
        }) { checked.append($0.id) }
        XCTAssertEqual(checked, projects.map(\.id))
        XCTAssertEqual(failures[projects[0].id], "Close this project before freeing space.")
        XCTAssertEqual(failures[projects[1].id], "Finish syncing before freeing space.")
        XCTAssertEqual(failures[projects[2].id], "Sync is unverified. Review this copy before moving it to Trash.")
        XCTAssertEqual(library.projects, projects)
        XCTAssertFalse(library.busy)
        for project in projects { XCTAssertTrue(FileManager.default.fileExists(atPath: library.root(project).path)) }

        let legacy = projects[2]
        let legacyRoot = library.root(legacy)
        let draft = Data("Unsynced local draft".utf8)
        try draft.write(to: legacyRoot.appendingPathComponent("main.tex"))
        let baseline = OverleafSourceArchive.baseline(legacy.id, under: root)
        try FileManager.default.createDirectory(at: baseline.deletingLastPathComponent(), withIntermediateDirectories: true)
        try draft.write(to: baseline)
        let trash = root.appendingPathComponent("Fixture Trash")
        var removed: [URL] = []
        library.offlineMode = true
        let moved = await library.freeSpace([legacy], allowUnverified: [legacy.id], isOpen: { _ in false },
                                           didRemove: { removed.append($0) }, moveToTrash: { path in
            try FileManager.default.moveItem(at: path, to: trash)
            return trash
        }, checking: { _ in })
        XCTAssertTrue(moved.isEmpty)
        XCTAssertEqual(removed, [legacyRoot])
        XCTAssertEqual(library.projects, Array(projects.prefix(2)))
        XCTAssertEqual(library.projectsForLibrary(profile).first?.downloadID, legacy.id)
        XCTAssertEqual(try Data(contentsOf: trash.appendingPathComponent("main.tex")), draft)
        XCTAssertEqual(try Data(contentsOf: baseline), draft)
    }

    @MainActor func testUnchangedCatalogueKeepsSavedTagFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24),
                                             name: "Sample", account: "Fixture", branch: "main")
        try JSONEncoder().encode([connection]).write(to: root.appendingPathComponent("projects.json"))
        let library = OverleafLibrary(directory: root)
        let tag = OverleafWebClient.Tag(id: "research", name: "Research", color: nil)
        let project = OverleafWebClient.Project(id: connection.projectID, name: connection.name, tags: [tag], tagsLoaded: true)
        let file = root.appendingPathComponent("project-tags.json")
        library.rememberTags([project], profile: connection.profileID)
        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: earlier], ofItemAtPath: file.path)

        library.rememberTags([project], profile: connection.profileID)

        XCTAssertEqual(library.tags[connection.id], [tag])
        XCTAssertEqual(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, earlier)
    }

    @MainActor func testPrivateWebEndpointsFailClosed() async {
        do {
            _ = try await OverleafWebClient.request("/user/settings", profile: UUID())
            XCTFail("The catalogue exception must not allow unrelated browser endpoints")
        } catch { XCTAssertTrue(error.localizedDescription.contains("only reads the project list and review notes")) }
    }

    @MainActor func testCancelledCatalogueDoesNotPublishALateList() async throws {
        let task = Task {
            try await OverleafWebClient.projects(UUID(), onList: { _ in
                XCTFail("Cancelled request must not publish its results")
            }) { path, _ in
                XCTAssertEqual(path, "/user/projects")
                withUnsafeCurrentTask { $0?.cancel() }
                return Data(#"{"projects":[]}"#.utf8)
            }
        }
        do {
            _ = try await task.value
            XCTFail("The caller should receive cancellation")
        } catch is CancellationError {}
    }

    @MainActor func testSignInCatalogueValidationHonoursCancellation() async throws {
        let bytes = Data(#"{"projects":[]}"#.utf8)
        try await OverleafWebClient.validateProjectList(bytes)
        let task = Task { try await OverleafWebClient.validateProjectList(bytes) }
        task.cancel()
        do {
            try await task.value
            XCTFail("A closed sign-in must discard validation")
        } catch is CancellationError {}
    }
    @MainActor func testCatalogueReadsListAndOptionalTagsOnce() async throws {
        let profile = UUID()
        var calls: [String] = []
        let id = String(repeating: "a", count: 24)
        let payload = Data("{\"projects\":[{\"_id\":\"\(id)\",\"name\":\"Sample\"}]}".utf8)
        let projects = try await OverleafWebClient.projects(profile, onList: { listed in
            calls.append("list ready")
            XCTAssertEqual(listed.map(\.name), ["Sample"])
            XCTAssertEqual(listed.first?.tagsLoaded, false)
        }) { path, receivedProfile in
            calls.append(path)
            XCTAssertEqual(receivedProfile, profile)
            if path == "/tag" {
                return Data("[{\"_id\":\"tag-1\",\"name\":\"Research\",\"color\":\"#123456\",\"project_ids\":[\"\(id)\"]}]".utf8)
            }
            return payload
        }
        XCTAssertEqual(calls, ["/user/projects", "list ready", "/tag"])
        XCTAssertEqual(projects.map(\.name), ["Sample"])
        XCTAssertEqual(projects[0].tags.first?.color, "#123456")
    }
    @MainActor func testClosingPickerAfterListDoesNotStartTagRequest() async throws {
        let id = String(repeating: "c", count: 24)
        let task = Task {
            try await OverleafWebClient.projects(UUID(), onList: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }) { path, _ in
                XCTAssertEqual(path, "/user/projects")
                return Data("{\"projects\":[{\"_id\":\"\(id)\",\"name\":\"Sample\"}]}".utf8)
            }
        }
        do {
            _ = try await task.value
            XCTFail("A closed picker must cancel the remaining request")
        } catch is CancellationError { }
    }
    @MainActor func testTagFailureDoesNotHideProjects() async throws {
        let id = String(repeating: "b", count: 24)
        var calls: [String] = []
        let projects = try await OverleafWebClient.projects(UUID(), request: { path, _ in
            calls.append(path)
            if path == "/tag" { throw OverleafWebClient.Failure.unavailable }
            return Data("{\"projects\":[{\"_id\":\"\(id)\",\"name\":\"Still available\"}]}".utf8)
        })
        XCTAssertEqual(projects.map(\.name), ["Still available"])
        XCTAssertFalse(projects[0].tagsLoaded)
        XCTAssertEqual(calls, ["/user/projects", "/tag"])
    }
    @MainActor func testEmptyListDoesNotFetchTags() async throws {
        let projects = try await OverleafWebClient.projects(UUID(), onList: { XCTAssertTrue($0.isEmpty) }) { path, _ in
            XCTAssertEqual(path, "/user/projects")
            return Data(#"{"projects":[]}"#.utf8)
        }
        XCTAssertTrue(projects.isEmpty)
    }
    func testProjectTagGroupsKeepEveryMembershipAndUntaggedLast() {
        let alpha = OverleafWebClient.Tag(id: "alpha", name: "Alpha", color: "#123456")
        let beta = OverleafWebClient.Tag(id: "beta", name: "Beta", color: nil)
        let shared = OverleafWebClient.Project(id: "shared", name: "Shared", tags: [beta, alpha])
        let plain = OverleafWebClient.Project(id: "plain", name: "Plain")
        let groups = OverleafProjects.grouped([plain, shared])
        XCTAssertEqual(groups.map(\.id), [.tag("alpha"), .tag("beta"), .untagged])
        XCTAssertEqual(groups.map { $0.projects.map(\.id) }, [["shared"], ["shared"], ["plain"]])
        XCTAssertTrue(OverleafProjects.grouped([]).isEmpty)
    }
    func testTagSearchAndRefreshKeepOnlyKnownMetadata() {
        let tag = OverleafWebClient.Tag(id: "tag", name: "Research", color: "#123456")
        let old = OverleafWebClient.Project(id: "one", name: "Paper", tags: [tag])
        let missing = OverleafWebClient.Project(id: "one", name: "Renamed", tagsLoaded: false)
        let retained = OverleafProjects.retainingTags([missing], previous: [old])[0]
        XCTAssertEqual(retained.name, "Renamed")
        XCTAssertEqual(retained.tags, [tag])
        XCTAssertFalse(retained.tagsLoaded)
        XCTAssertTrue(OverleafProjects.matches(retained, query: "research"))
        XCTAssertFalse(OverleafProjects.matches(retained, query: "unrelated"))
        XCTAssertTrue(OverleafProjects.retainingTags([missing], previous: [])[0].tags.isEmpty, "Another account must not inherit tags")
        let explicitlyRemoved = OverleafWebClient.Project(id: "one", name: "Paper", tagsLoaded: true)
        XCTAssertTrue(OverleafProjects.retainingTags([explicitlyRemoved], previous: [old])[0].tags.isEmpty)
    }
    func testRepeatedTagRowsKeepTheFirstMembershipForEachProject() throws {
        let data = Data(#"""
        [
          {"_id":"one","name":"Zulu","color":"#123456","project_ids":["a","a"]},
          {"_id":"two","name":"Beta","project_ids":["a","b"]},
          {"_id":"one","name":"Alpha","project_ids":["a","b","b"]},
          {"_id":"three","name":"Beta","project_ids":["a","b"]}
        ]
        """#.utf8)
        let tags = try OverleafWebClient.parseTags(data)
        XCTAssertEqual(tags["a"]?.map(\.id), ["two", "three", "one"])
        XCTAssertEqual(tags["a"]?.map(\.name), ["Beta", "Beta", "Zulu"])
        XCTAssertEqual(tags["a"]?.last?.color, "#123456")
        XCTAssertEqual(tags["b"]?.map(\.name), ["Alpha", "Beta", "Beta"])
    }
    func testCatalogueReadExceptionIsExact() {
        XCTAssertTrue(OverleafWebClient.allowedReadPath("/user/projects"))
        XCTAssertTrue(OverleafWebClient.allowedReadPath("/tag"))
        XCTAssertFalse(OverleafWebClient.allowedReadPath("/user/projects", document: true))
        for path in ["/tag?all=true", "/user/settings", "/user/projects?all=true", "/user/projects/", "/user/projects/../settings", "/internal/events"] {
            XCTAssertFalse(OverleafWebClient.allowedReadPath(path))
        }
    }
    @MainActor func testOnlyReviewReadPathsAreAllowed() {
        let id = String(repeating: "a", count: 24)
        XCTAssertTrue(OverleafWebClient.reviewPath("/project/" + id + "/threads"))
        XCTAssertTrue(OverleafWebClient.reviewPath("/project/" + id + "/ranges"))
        XCTAssertTrue(OverleafWebClient.reviewPath("/project/" + id + "/changes/users"))
        XCTAssertTrue(OverleafWebClient.reviewPath("/Project/" + id + "/doc/" + id + "/download", document: true))
        for path in ["/user/projects", "/tag", "/project/" + id + "/compile", "/internal/events", "/project/" + id + "/threads?next=1"] {
            XCTAssertFalse(OverleafWebClient.reviewPath(path))
        }
    }
}
