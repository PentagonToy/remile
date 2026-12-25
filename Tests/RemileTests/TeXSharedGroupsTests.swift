import XCTest
@testable import Remile

final class TeXSharedGroupsTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("remile-storage.json"))
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func store(_ machine: String, project: String = "ABC") throws -> TeXSharedGroups {
        try XCTUnwrap(TeXSharedGroups(root: folder.appendingPathComponent(machine), overleafID: project, storage: folder, machine: machine))
    }

    func testHandoffAcrossDifferentCheckoutsAndBack() throws {
        let a = try store("first"), b = try store("second", project: "abc")
        let parent = TeXCollections.Group(name: "Writing", expanded: false)
        let child = TeXCollections.Group(name: "Methods", parent: parent.id, paths: ["chapters/one.tex"])
        let first = try XCTUnwrap(a.refresh(local: [parent, child]))
        XCTAssertTrue(first.value[0].expanded)
        XCTAssertEqual(first.value[1], child)
        XCTAssertEqual(try b.refresh(local: [.init(name: "Old")]), first)
        XCTAssertNil(try store("third", project: "another").refresh(local: []))
        let second = try b.save([parent], expected: first)
        XCTAssertThrowsError(try a.save([child], expected: first))
        XCTAssertEqual(try a.refresh(local: []), second)
        let empty = try a.save([], expected: second)
        XCTAssertEqual(try b.refresh(local: [parent, child]), empty)
        XCTAssertEqual(empty.value, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("first").path))
    }

    @MainActor func testProjectSettingsFollowOverleafWithoutChangingSource() async throws {
        func open(_ machine: String) throws -> TeXProject {
            let root = folder.appendingPathComponent(machine)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for path in ["main.tex", "paper.tex", "library.bib"] {
                try Data("source".utf8).write(to: root.appendingPathComponent(path))
            }
            return try TeXProject(root, historyEnabled: false,
                sharedEditMarks: .init(root: folder, machine: machine, project: "ABC"))
        }
        defer {
            let defaults = UserDefaults.standard
            var mains = defaults.dictionary(forKey: "latex.mainDocuments") as? [String: String] ?? [:]
            for machine in ["first", "second"] {
                let root = folder.appendingPathComponent(machine)
                defaults.removeObject(forKey: ReferenceCitationPreferences.key(root.path))
                mains.removeValue(forKey: root.path)
                try? FileManager.default.removeItem(at: TeXCollections.location(root))
            }
            defaults.set(mains, forKey: "latex.mainDocuments")
        }
        let a = try open("first")
        a.chooseMain("paper.tex")
        let choice = ReferenceCitationPreferences.Choice(library: UUID(), bibliography: "library.bib")
        try a.chooseCitations(choice)
        a.updateCollections([.init(name: "Draft", paths: ["paper.tex"], expanded: false)])
        a.selected = "paper.tex"
        let view = a.sourceEditor.makeView()
        a.sourceEditor.update("source", size: 15, serif: false, document: "paper.tex")
        a.sourceEditor.textView?.setSelectedRange(NSRange(location: 3, length: 0))
        a.currentPreviewLocation = { .init(page: 2, x: 120, y: 180) }
        a.savePosition()
        _ = view
        let b = try open("second")
        await b.refreshGroups()
        XCTAssertEqual(b.main, "paper.tex")
        XCTAssertEqual(b.selected, "paper.tex")
        XCTAssertEqual(b.openFiles, ["main.tex", "paper.tex"])
        XCTAssertEqual(b.lastPreviewLocation, .init(page: 2, x: 120, y: 180))
        let secondView = b.sourceEditor.makeView()
        b.sourceEditor.update("source", size: 15, serif: false, document: "paper.tex")
        XCTAssertEqual(b.sourceEditor.textView?.selectedRange().location, 3)
        _ = secondView
        XCTAssertEqual(ReferenceCitationPreferences.read(b.root.path), choice)
        XCTAssertEqual(b.collections.first?.paths, ["paper.tex"])
        XCTAssertEqual(b.collections.first?.expanded, true)
        b.chooseMain("main.tex")
        b.updateCollections([])
        await a.refreshGroups()
        a.refreshProjectChoices()
        XCTAssertTrue(a.collections.isEmpty)
        XCTAssertEqual(a.main, "main.tex")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: b.root.path).sorted(), ["library.bib", "main.tex", "paper.tex"])
    }

    @MainActor func testChangedTextDoesNotRestoreStaleCaret() throws {
        let controller = MarkdownEditorController()
        let view = controller.makeView()
        controller.texTheme = .remile
        controller.resumeCaret = ("a.tex", 4, SourceDigest.sha256("before"))
        controller.update("edited", size: 15, serif: false, document: "a.tex")
        XCTAssertNotEqual(controller.textView?.selectedRange().location, 4)
        XCTAssertNil(controller.resumeCaret)
        _ = view
    }

    func testEquationTemplateRemovalReplicatesAcrossMachines() throws {
        typealias Store = TeXSharedStore<[TeXEquationTemplate]>
        let a = Store(storage: folder, machine: "a", key: "equations")
        let b = Store(storage: folder, machine: "b", key: "equations")
        let template = TeXEquationTemplate(name: "Energy", source: "E=mc^2")
        let published = try a.save([template], expected: nil)
        XCTAssertEqual(try b.refresh(local: nil)?.value, [template])
        _ = try b.save([], expected: published)
        XCTAssertEqual(try a.refresh(local: [template])?.value, [])
    }

    func testUnavailableStorageAndUnreadablePeerNeverReplaced() throws {
        let a = try store("first"), b = try store("second")
        let initial = try a.save([.init(name: "Keep")], expected: nil)
        let damaged = Data("truncated".utf8)
        try damaged.write(to: a.file)
        XCTAssertThrowsError(try b.refresh(local: [.init(name: "Old")]))
        XCTAssertThrowsError(try b.save([], expected: initial))
        XCTAssertEqual(try Data(contentsOf: a.file), damaged)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("remile-storage.json"))
        XCTAssertThrowsError(try a.save([], expected: nil))
    }

    func testCloudRelativePathsIgnoreHomeButKeepProjectsSeparate() throws {
        func key(_ user: String, _ path: String) -> String? {
            let home = URL(fileURLWithPath: "/Users/" + user)
            return TeXSharedGroups(root: home.appendingPathComponent(path), overleafID: nil, storage: folder, machine: user, home: home)?.key
        }
        let base = "Library/Mobile Documents/com~apple~CloudDocs/"
        let paper = try XCTUnwrap(key("a", base + "work/paper"))
        XCTAssertEqual(paper, key("b", base + "work/paper"))
        XCTAssertNotEqual(paper, key("b", base + "other/paper"))
        XCTAssertNil(key("a", "Downloads/paper"))
    }
}
