import Foundation
import XCTest
@testable import Remile

final class EditorSourceReadTests: XCTestCase {
    func testExcerptKeepsExactLineEndingsAndFullRevision() throws {
        let text = "Title\r\n📝 Methods\r\nSecond line\r\nResults"
        let reference = try EditorSourceRead.entry(text, buffered: true, path: "notes.md")
        let excerpt = EditorSourceRead.Excerpt(lines: 2, find: "Methods")
        let result = try EditorSourceRead.entry(text, buffered: true, path: "notes.md", excerpt: excerpt)
        XCTAssertEqual(result["source"] as? String, "📝 Methods\r\nSecond line")
        XCTAssertEqual(result["sha256"] as? String, reference["sha256"] as? String)
        XCTAssertEqual(result["startUTF16"] as? Int, 7)
        XCTAssertEqual(result["nextStartLine"] as? Int, 4)
        XCTAssertEqual((result["match"] as? [String: Int])?["startUTF16"], 10)
        let context = try EditorSourceRead.Excerpt(lines: 3, find: "Methods", before: 2).fields(in: text)
        XCTAssertEqual(context["source"] as? String, "Title\r\n📝 Methods\r\nSecond line")
        XCTAssertEqual(context["startLine"] as? Int, 1)
        XCTAssertEqual(context["nextStartLine"] as? Int, 4)
        XCTAssertEqual((context["match"] as? [String: Int])?["line"], 2)
        XCTAssertThrowsError(try EditorSourceRead.Excerpt(find: "missing").fields(in: text))
        let long = try EditorSourceRead.Excerpt().fields(in: String(repeating: "📝", count: 6_000) + "\nNext")
        XCTAssertEqual(long["lengthUTF16"] as? Int, 8_000)
        XCTAssertEqual(long["nextStartLine"] as? Int, 2)
        XCTAssertEqual(long["truncatedLine"] as? Bool, true)
        let longMatch = try EditorSourceRead.Excerpt(find: "target").fields(in: String(repeating: "📝", count: 6_000) + "target")
        XCTAssertTrue((longMatch["source"] as? String)?.hasSuffix("target") == true)
        XCTAssertEqual(longMatch["lengthUTF16"] as? Int, 8_000)
        let oversizedContext = try EditorSourceRead.Excerpt(find: "target", before: 1)
            .fields(in: String(repeating: "📝", count: 6_000) + "\ntarget")
        XCTAssertEqual(oversizedContext["source"] as? String, "target")
    }

    func testSavedSourceEditPreservesLineEndingsAndRejectsAnOldRevision() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("paper.tex")
        let before = "Heading\r\nDraft text\r\n"
        let after = "Heading\r\nRevised text\r\n"
        let marker = Data([0xEF, 0xBB, 0xBF])
        try (marker + Data(before.utf8)).write(to: url)
        let file = try EditorSourceRead.diskFile(root, file: "paper.tex")
        var edit = EditorBridge.Request(operation: "edit-path", source: "Revised", expectedSHA256: SourceDigest.sha256(before))
        edit.find = "Draft"
        edit.dryRun = true
        let preview = try EditorSourceMutation.editOnDisk(edit, file: file)
        XCTAssertEqual(preview["saved"] as? Bool, false)
        XCTAssertEqual(try Data(contentsOf: url), marker + Data(before.utf8))
        edit.dryRun = false
        let applied = try EditorSourceMutation.editOnDisk(edit, file: file)
        XCTAssertEqual(applied["saved"] as? Bool, true)
        XCTAssertEqual(applied["sha256"] as? String, SourceDigest.sha256(after))
        XCTAssertEqual(try Data(contentsOf: url), marker + Data(after.utf8))
        XCTAssertThrowsError(try EditorSourceMutation.editOnDisk(edit, file: file)) { error in
            XCTAssertEqual((error as? EditorSourceMutation.Failure)?.code, "source_conflict")
        }
    }

    func testProjectListsTreeAndPrefersUnsavedSources() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("sections")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try Data(#"\documentclass{article}"#.utf8).write(to: root.appendingPathComponent("main.tex"))
        try Data("Saved".utf8).write(to: nested.appendingPathComponent("methods.tex"))
        try Data([1, 2, 3]).write(to: nested.appendingPathComponent("figure.pdf"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("alias.tex"),
                                                   withDestinationURL: root.appendingPathComponent("main.tex"))
        let draft = "Unsaved 본문"
        let result = try EditorSourceRead.project(root: root, file: nil, buffers: ["sections/methods.tex": draft])
        XCTAssertEqual(result["root"] as? String, root.path)
        XCTAssertEqual(result["main"] as? String, "main.tex")
        XCTAssertEqual(result["files"] as? [String], ["main.tex", "sections/figure.pdf", "sections/methods.tex"])
        XCTAssertEqual(result["folders"] as? [String], ["sections"])
        let sources = try XCTUnwrap(result["sources"] as? [String: [String: String]])
        XCTAssertEqual(sources["main.tex"]?["origin"], "disk")
        XCTAssertEqual(sources["sections/methods.tex"], [
            "source": draft, "origin": "editor-buffer", "sha256": SourceDigest.sha256(draft),
        ])
        XCTAssertNil(sources["sections/figure.pdf"])
        let single = try EditorSourceRead.project(root: root, file: "sections/methods.tex")
        let excerpt = try EditorSourceRead.project(root: root, file: "sections/methods.tex",
                                                  buffers: ["sections/methods.tex": draft], excerpt: .init(lines: 1))
        XCTAssertNil(excerpt["files"])
        XCTAssertEqual((excerpt["sources"] as? [String: [String: Any]])?["sections/methods.tex"]?["source"] as? String, draft)
        XCTAssertEqual((single["sources"] as? [String: [String: String]])?.keys.sorted(), ["sections/methods.tex"])
        XCTAssertEqual(single["files"] as? [String], result["files"] as? [String])
        XCTAssertThrowsError(try EditorSourceRead.project(root: root, file: "alias.tex"))
    }

    func testMarkdownReadFromBookmark() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("notes.md")
        try Data("Saved\n".utf8).write(to: file)
        let store = root.appendingPathComponent("ids")
        let id = try LocalDocumentIDs.register(file, kind: .markdown, directory: store)
        let document = try LocalDocumentIDs.resolve(id, directory: store)
        let saved = try EditorSourceRead.local(id: id, url: document.url, kind: document.kind, file: nil)
        let draft = try EditorSourceRead.local(id: id, url: document.url, kind: document.kind, file: nil, markdown: "", dirty: true)
        XCTAssertEqual((saved["sources"] as? [String: [String: String]])?["notes.md"]?["source"], "Saved\n")
        XCTAssertEqual((draft["sources"] as? [String: [String: String]])?["notes.md"]?["source"], "")
        XCTAssertEqual(draft["dirty"] as? Bool, true)
    }

    func testSavedOverleafProjectDoesNotRequireRemoteAccess() throws {
        let directory = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = OverleafConnection(id: UUID(), projectID: "0123456789abcdef01234567",
                                         name: "Sample", account: "Fixture", branch: "main")
        let root = OverleafLibrary.projectRoot(project, directory: directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("Offline source".utf8).write(to: root.appendingPathComponent("main.tex"))
        try JSONEncoder().encode([project]).write(to: directory.appendingPathComponent("projects.json"))
        let result = try OverleafCommands.readSaved(id: OverleafProjectID.reference(project.projectID),
                                                    connectionID: nil, file: nil, directory: directory)
        XCTAssertEqual(result["remoteFreshness"] as? String, "not-checked")
        XCTAssertEqual(result["root"] as? String, root.path)
        XCTAssertEqual(result["files"] as? [String], ["main.tex"])
        XCTAssertEqual((result["sources"] as? [String: [String: String]])?["main.tex"]?["source"], "Offline source")
    }

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
