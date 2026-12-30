import XCTest

@testable import Remile

final class CLIArgumentTests: XCTestCase {
    private let sourceSHA256 = String(repeating: "a", count: 64)
    private let target = UUID().uuidString
    private let overleafID = "0123456789abcdef01234567"

    private func accepts(
        _ command: String, _ options: [String] = [], file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertNoThrow(
            try EditorCLIArguments.validate(command: command, options: options), "\(command) \(options)", file: file,
            line: line)
    }

    private func rejects(_ command: String, _ options: [String], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(
            try EditorCLIArguments.validate(command: command, options: options), "\(command) \(options)", file: file,
            line: line)
    }

    func testOptionsAndLiteralQueriesShareOneParse() throws {
        let options = try EditorCLIArguments.parse(command: "writer-page", options:
            ["--header=--clear-footer", "--expected-sha256=" + sourceSHA256, "--json"])
        XCTAssertEqual(options.values["--header"], "--clear-footer")
        XCTAssertEqual(options.flags, ["--json"])
        let search = try EditorCLIArguments.parse(command: "library-search", options:
            ["--offset=2", "--", "--no-boost", "--help", "--json"])
        XCTAssertEqual(search.values["--offset"], "2")
        XCTAssertEqual(search.positionals, ["--no-boost", "--help", "--json"])
        XCTAssertTrue(search.flags.isEmpty)
        accepts("compile", ["--target=" + target, "--wait", "--json"])
        accepts("reference", ["detach", "--id=" + target, "--attachment=" + target, "--expected-revision=" + target, "--json"])
        accepts("reference", ["--json", "list"])
        accepts("shelter", ["--json", "list"])
        accepts("read", ["--json", "/tmp/document.tex"])
        rejects("reference", ["--json", "--json", "list"])
        rejects("compile", ["--wait=true"])
        rejects("compile", ["--json", "--json"])
        rejects("read", ["--file="])
    }

    func testShelterAndExtensionActionsUseOnlyTheirOwnOptions() {
        accepts("shelter", ["list", "--folder", ".", "--limit", "3"])
        accepts("shelter", ["read", "--file", "Drafts/A note.md", "--start-line", "15"])
        accepts("shelter", ["read", "--file", "Drafts/A note.md", "--find", "Methods"])
        accepts("shelter", ["move", "--file", "Drafts/A note.md", "--to", "."])
        accepts("shelter", ["edit", "--file", "A.md", "--find", "old", "--replace=", "--expected-sha256", sourceSHA256, "--dry-run"])
        rejects("shelter", ["read", "--file", "../A.md"])
        rejects("shelter", ["read", "--file", "A.md", "--lines", "0"])
        rejects("shelter", ["trash", "--folder", "."])
        rejects("shelter", ["open", "--file", "A.md"])
        accepts("extensions", ["set", "--id", "zotero", "--state", "off"])
        accepts("extensions", ["list", "--format", "text"])
        accepts("extensions", ["show", "--id", "copilot", "--format", "json"])
        accepts("extensions", ["set", "--id", "overleaf-live-sync", "--state", "on", "--acknowledge-live-sync"])
        accepts("extensions", ["open", "--id", "zotero", "--show"])
        accepts("extensions", ["connect", "--id", "obsidian", "--vault", "/tmp/vault"])
        rejects("extensions", ["connect", "--id", "obsidian", "--vault", "vault"])
        rejects("extensions", ["list", "--show"])
        rejects("extensions", ["show", "--id", "copilot", "--format", "csv"])
        rejects("extensions", ["set", "--id", "zotero", "--state", "on", "--acknowledge-live-sync"])
        rejects("extensions", ["set", "--id", "overleaf-live-sync", "--state", "off", "--acknowledge-live-sync"])
    }

    func testSourceExcerptsAndAbsoluteCreationArguments() {
        accepts("read", ["/tmp/notes.md", "--find", "Summary", "--lines", "12"])
        accepts("read", ["/tmp/notes.md", "--find", "Summary", "--before", "3", "--lines", "12"])
        accepts("shelter", ["read", "--file", "Drafts/Notes.md", "--find", "Summary", "--before", "3"])
        rejects("read", ["/tmp/notes.md", "--before", "3"])
        rejects("read", ["/tmp/notes.md", "--find", "Summary", "--before", "3", "--lines", "3"])
        accepts("read", ["--target", target, "--start-line", "15"])
        accepts("overleaf", ["read", "--id", "overleaf:" + overleafID, "--file", "main.tex", "--find", "Summary", "--before", "2", "--lines", "12"])
        rejects("read", ["--find", "Summary", "--start-line", "10"])
        rejects("read", ["/tmp/main.tex", "--format", "text", "--lines", "2"])
        rejects("read", ["/tmp/main.tex", "--id", "overleaf:" + overleafID])
        rejects("overleaf", ["list", "--lines", "2"])
        accepts("create-file", ["/tmp/Notes.md", "--text", "Draft"])
        accepts("create-file", ["/tmp/Draft.docx", "--text", "Draft"])
        accepts("new-project", ["/tmp/Manuscript"])
        rejects("new-project", ["Manuscript"])
        rejects("create-file", ["/tmp/Notes.md", "--file", "main.tex"])
        rejects("create-file", ["/tmp/photo.png", "--text", "Draft"])
    }

    func testProjectAndShelterFileTreesAcceptExplicitBatchSelections() throws {
        let paths = ["--file", "sections/Methods.tex", "--file", "Figure 1.pdf"]
        let move = try EditorCLIArguments.parse(command: "move", options: paths + ["--into", ".", "--target", target, "--dry-run"])
        XCTAssertEqual(move.files, ["sections/Methods.tex", "Figure 1.pdf"])
        accepts("trash", paths + ["--target", target, "--dry-run"])
        accepts("mkdir", ["--folder", "sections/Archive", "--target", target])
        accepts("files", ["--folder", "sections", "--query", "methods", "--limit", "2", "--offset", "1"])
        accepts("add-files", ["/tmp/Figure 1.pdf", "/tmp/Source", "--into", "sections", "--target", target])
        accepts("files", ["--project", "/tmp/Manuscript", "--limit", "3"])
        accepts("create-file", ["--project", "/tmp/Manuscript", "--file", "sections/Methods.tex", "--text", "Draft"])
        accepts("mkdir", ["--project", "/tmp/Manuscript", "--folder", "sections"])
        accepts("add-files", ["/tmp/Figure 1.pdf", "--project", "/tmp/Manuscript", "--into", "sections", "--dry-run"])
        accepts("move", paths + ["--project", "/tmp/Manuscript", "--into", ".", "--dry-run"])
        accepts("trash", paths + ["--project", "/tmp/Manuscript", "--dry-run"])
        rejects("files", ["--project", "relative/manuscript"])
        rejects("files", ["--project", "/tmp/Manuscript", "--target", target])
        rejects("create-file", ["/tmp/local.tex", "--project", "/tmp/Manuscript"])
        accepts("shelter", ["move", "--file", "Drafts", "--file", "Notes.md", "--to", "Archive", "--dry-run"])
        accepts("shelter", ["trash", "--file", "Drafts", "--file", "Notes.md", "--dry-run"])
        rejects("move", paths + ["--to", "New.tex"])
        rejects("move", ["--file", "Figure.pdf", "--into", "../Elsewhere"])
        rejects("trash", ["--file", "../outside.tex"])
        rejects("shelter", ["read", "--file", "One.md", "--file", "Two.md"])
        rejects("shelter", ["trash", "--file", "One.md", "--file", "../outside.md"])
        rejects("add-files", ["Figure.pdf"])
    }

    func testSmallSourceEditAndCreationArguments() throws {
        let checked = ["--expected-sha256", sourceSHA256]
        let options = try EditorCLIArguments.validate(command: "edit", options:
            ["--file", "main.tex", "--find=--literal", "--replace", "", "--dry-run"] + checked)
        XCTAssertEqual(options["--find"], "--literal")
        XCTAssertEqual(options["--replace"], "")
        accepts("edit", ["--start", "0", "--replace", "Text", "--target", target] + checked)
        accepts("edit", ["/tmp/paper.tex", "--find", "Draft", "--source-file", "/tmp/replacement.txt"] + checked)
        accepts("shelter", ["edit", "--file", "Notes.md", "--find", "Draft", "--source-file", "/tmp/replacement.txt"] + checked)
        rejects("edit", ["/tmp/paper.tex", "--target", target, "--find", "Draft", "--replace", "Text"] + checked)
        rejects("edit", ["/tmp/paper.tex", "--find", "Draft", "--replace", "Text", "--source-file", "/tmp/replacement.txt"] + checked)
        rejects("edit", ["--find", "old", "--replace", "new"])
        rejects("edit", ["--find", "old", "--start", "0", "--replace", "new"] + checked)
        rejects("edit", ["--find=", "--replace", "new"] + checked)
        rejects("edit", ["--find", "old", "--length", "2", "--replace", "new"] + checked)
        accepts("create-file", ["--file", "paper/acronym.tex", "--text="])
        rejects("create-file", ["--file", "paper/../acronym.tex"])
        rejects("create-file", ["--file", "paper/acronym.pdf"])
        rejects("create-file", ["--file", "acronym.tex", "--text=", "--source-file", "/tmp/file.tex"])
    }

    func testSmallSourceEditUsesExactlyOneLiteralMatchOrUTF16Range() throws {
        let input = "🌊 AAA"
        var request = EditorBridge.Request(operation: "edit", source: "x", expectedSHA256: EditorBridge.digest(input))
        request.find = "AA"
        XCTAssertThrowsError(try EditorSourceMutation.prepare(request, current: input)) {
            XCTAssertEqual(($0 as? EditorSourceMutation.Failure)?.code, "ambiguous_match")
        }
        request.find = nil
        request.start = 1
        XCTAssertThrowsError(try EditorSourceMutation.prepare(request, current: input)) {
            XCTAssertEqual(($0 as? EditorSourceMutation.Failure)?.code, "invalid_range")
        }
        request.start = 3
        request.length = 2
        let edit = try EditorSourceMutation.prepare(request, current: input)
        XCTAssertEqual(edit.source, "🌊 xA")
        XCTAssertEqual(edit.range, NSRange(location: 3, length: 2))
    }

    func testRangesAndPaths() {
        // A malformed range must never become an unrestricted edit of the active document.
        accepts(
            "transform",
            ["--action", "indent", "--start", "0", "--length", "12", "--apply", "--expected-sha256", sourceSHA256])
        rejects("transform", ["--action", "indent", "--start", "oops", "--apply", "--expected-sha256", sourceSHA256])
        rejects("transform", ["--action", "indent", "--start", "0", "--length", "oops"])
        rejects("transform", ["--length", "12"])
        rejects("transform", ["--start", "-1"])
        rejects("transform", ["--start", String(Int.max), "--length", "1"])
        rejects("replace", ["--source-file", "/tmp/source", "--expected-sha256", "bad-hash"])
        rejects("replace", ["--source-file", "--expected-sha256", sourceSHA256])
        rejects("replace", ["--file", "one.tex", "--file", "two.tex"])
        rejects("save", ["--fiel", "main.tex"])
        rejects("compile", ["--scratch", "--scratch"])
        rejects("logs", ["--tail", "oops"])
        rejects("logs", ["--tail", "0"])
        rejects("pdf-read", ["--page", "0"])
        rejects("pdf-read", ["--page"])
        rejects("pdf-read", ["--page", "9999999999999999999999999"])
        rejects("pdf-read", ["--page", "1", "/tmp/one.pdf"])
        rejects("comments", ["relative.pdf"])
        rejects("open", [])
        rejects("open", ["/tmp/one", "/tmp/two"])
        rejects("build", ["/tmp/project", "--ouput", "/tmp/output"])
        rejects("library-search", ["--no-boost"])
        rejects("library-search", ["query", "--offset", "-1"])
        rejects("library-search", ["query", "--offset", "9999999999999999999999"])
        rejects("library-search", ["query", "--offset", "x"])
        accepts("library-search", ["query", "--offset", "200", "--no-boost"])
        accepts("library-search", ["query", "--offset", "7", "--limit", "3"])
        rejects("library-search", ["query", "--limit", "0"])
        rejects("library-search", ["query", "--limit", "201"])
        rejects("library-search", ["question", "--no-bost"])
        rejects("status", ["ignored"])
        rejects("unknown", [])
        accepts("pdf-read", ["/tmp/a file.pdf", "--page", "2", "--find", "a word"])
        accepts("read", ["--file", "contents/a file.tex"])
        accepts("replace", ["--source-file", "/tmp/source", "--expected-sha256", sourceSHA256])
        accepts("library-search", ["a question", "--no-boost"])
        accepts("library-search", ["--no-boost", "a", "question"])
        accepts("combine", ["/tmp/one.pdf", "--output", "/tmp/out.pdf", "/tmp/two.pdf"])
        accepts("build", ["/tmp/project", "--output", "/tmp/result", "--main", "main.tex", "--submission-check"])
        accepts("review", ["/tmp/project", "--format", "json"])
        accepts("review", ["--criteria"])
        accepts("compile", ["--submission-check", "--scratch"])
        accepts("submission-compare", ["--anonymous", "--target", target])
        accepts("submission-compare", ["--status"])
        rejects("submission-compare", ["--status", "--anonymous"])
        accepts("transform", ["--action", "indent", "--start", "0"])
        for command in ["help", "--help", "version", "--version", "doctor", "status", "diagnostics", "save", "history"]
        { accepts(command) }
    }

    func testRenderedExportSelection() throws {
        accepts("read", ["/tmp/project", "--format", "text", "--file", "sections/methods.tex"])
        accepts("export", ["--kind", "docx", "--pages", "2-4,7", "--output", "/tmp/pages.docx", "--target", target])
        accepts("export", ["/tmp/one.pdf", "--kind", "markdown", "--output", "/tmp/new.md"])
        rejects("read", ["--format", "text", "--file", "../outside.tex"])
        rejects("export", ["--kind", "pdf", "--pages", "2"])
        rejects("export", ["/tmp/one.pdf", "--kind", "docx", "--target", target])
        XCTAssertEqual(Array(try TeXRenderedExport.pages("7,2-4,3", count: 8)), [2, 3, 4, 7])
        for invalid in ["0", "7-2", "2,,3", "7-9"] {
            XCTAssertThrowsError(try TeXRenderedExport.pages(invalid, count: 8))
        }
    }

    func testExplicitTargetsAndRevisions() {
        accepts("documents")
        accepts("files", ["--target", target])
        accepts("move", ["--file", "figure.pdf", "--to", "Figures/figure.pdf", "--target", target])
        rejects("move", ["--file", "figure.pdf"])
        rejects("move", ["--file", "figure.pdf", "--to", "../figure.pdf"])
        rejects("move", ["--file", ".git/config", "--to", "config"])
        accepts("read", ["--target", target, "--file", "main.tex"])
        accepts("replace", ["--target", target, "--source-file", "/tmp/source", "--expected-sha256", sourceSHA256])
        rejects("read", ["--target", "invalid"])
        rejects("documents", ["--target", target])
        accepts("reference", ["import", "--library", target, "--source-file", "/tmp/input.bib"])
        accepts(
            "reference", ["update", "--id", target, "--expected-revision", target, "--source-file", "/tmp/input.bib"])
        rejects("reference", ["update", "--id", target, "--source-file", "/tmp/input.bib"])
        rejects("reference", ["trash", "--id", target])
        rejects("reference", ["import", "--library", target, "--source-file", "relative.bib"])
    }

    func testLocalDocumentIDArguments() {
        let id = "local:" + target
        rejects("open", ["/tmp/project"])
        rejects("open", ["--id", id])
        accepts("open", ["/tmp/project", "--show"])
        accepts("open", ["--id", id, "--show"])
        accepts("resolve", ["--id", id])
        accepts("read", ["--id", id])
        accepts("read", ["--id", id, "--file", "contents/methods.tex", "--target", target])
        accepts("read", ["--id", "overleaf:" + overleafID, "--connection", target])
        rejects("read", ["--id", id, "--connection", target])
        rejects("read", ["--id", id, "--file", "../main.tex"])
        rejects("read", ["--id", target])
        rejects("read", ["--connection", target])
        rejects("open", ["/tmp/project", "--id", id])
        rejects("open", ["--id", target])
        rejects("resolve", ["--id", "overleaf:" + overleafID])
        rejects("read", ["--target", id])
    }

    func testLocalDocumentIDsFollowSavedFilesAndProjectFolders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("ids", isDirectory: true)
        let project = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let main = project.appendingPathComponent("main.tex")
        try Data("TeX".utf8).write(to: main)
        let projectID = try LocalDocumentIDs.register(main, kind: .latex, directory: store)
        XCTAssertEqual(try LocalDocumentIDs.register(project, kind: .latex, directory: store), projectID)
        XCTAssertEqual(try LocalDocumentIDs.resolve(projectID, directory: store).kind, .latex)

        let document = root.appendingPathComponent("notes.md")
        try Data("Markdown".utf8).write(to: document)
        let id = try LocalDocumentIDs.register(document, kind: .markdown, directory: store)
        try Data("Updated Markdown".utf8).write(to: document, options: .atomic)
        XCTAssertEqual(try LocalDocumentIDs.resolve(id, directory: store).url.path, document.resolvingSymlinksInPath().path)
        XCTAssertEqual(try LocalDocumentIDs.register(document, kind: .markdown, directory: store), id)
        let moved = root.appendingPathComponent("renamed.md")
        try FileManager.default.moveItem(at: document, to: moved)
        XCTAssertEqual(try LocalDocumentIDs.resolve(id, directory: store).url.path, moved.resolvingSymlinksInPath().path)
        XCTAssertEqual(try LocalDocumentIDs.register(moved, kind: .markdown, directory: store), id)
        try FileManager.default.removeItem(at: moved)
        XCTAssertThrowsError(try LocalDocumentIDs.resolve(id, directory: store))
    }

    func testAmbiguousTargets() {
        for command in ["review", "pdf-read", "comments"] {
            accepts(command, ["--target", target])
            rejects(command, ["/tmp/project", "--target", target])
        }
    }

    func testWriterViewAndCollect() {
        accepts("writer-view", ["--zoom", "1.25", "--rulers", "on", "--target", target])
        accepts("writer-view", ["--fit"])
        rejects("writer-view", ["--zoom", "nan"])
        rejects("writer-view", ["--zoom", "0"])
        rejects("writer-view", ["--zoom", "1", "--fit"])
        rejects("writer-view", ["--rulers", "maybe"])
        accepts("reference", ["collect", "--library", target, "--source-file", "/tmp/fixture.pdf"])
        rejects("reference", ["collect", "--source-file", "/tmp/fixture.pdf"])
    }

    func testWriterPageAndObjects() {
        accepts("writer-page", ["--header", "A letter", "--top-line", "on", "--expected-sha256", sourceSHA256])
        accepts("writer-page", ["--clear-footer", "--expected-sha256", sourceSHA256])
        rejects("writer-page", ["--page-numbers", "on"])
        rejects("writer-page", ["--header", "Text", "--clear-header", "--expected-sha256", sourceSHA256])
        accepts("writer-object", ["--id", target, "--wrap", "on", "--lock", "off", "--expected-sha256", sourceSHA256])
        rejects("writer-object", ["--id", target, "--wrap", "on"])
        rejects("writer-object", ["--id", "bad"])
    }

    func testWriterColumns() {
        accepts("writer-page", ["--columns", "2", "--expected-sha256", sourceSHA256])
        rejects("writer-page", ["--columns", "3", "--expected-sha256", sourceSHA256])
        rejects("writer-page", ["--columns", "2"])
    }

    func testOverleafReferences() {
        accepts("overleaf", ["list", "--query", "sample"])
        accepts("overleaf", ["show", "--id", "overleaf:" + overleafID])
        accepts("overleaf", ["open", "--id", overleafID, "--connection", target])
        accepts("overleaf", ["open", "--id", overleafID, "--show"])
        rejects("overleaf", ["show", "--id", overleafID, "--show"])
        accepts("overleaf", ["read", "--id", overleafID, "--target", target, "--file", "main.tex"])
        accepts("overleaf", ["review", "--id", overleafID, "--format", "markdown", "--output", "/tmp/review.md"])
        accepts("overleaf", ["review", "--id", overleafID, "--format", "bundle", "--output", "/tmp/review.zip"])
        rejects("overleaf", ["review", "--id", overleafID, "--format", "bundle"])
        rejects("overleaf", ["review", "--id", overleafID, "--format", "html"])
        rejects("overleaf", ["review", "--id", overleafID, "--output", "relative.json"])
        rejects("overleaf", ["show"])
        rejects("overleaf", ["show", "--id", "../projects"])
        rejects("overleaf", ["list", "--id", overleafID])
        rejects("overleaf", ["read", "--id", overleafID])
        rejects("overleaf", ["open", "--id", overleafID, "--connection", "bad"])
        rejects("overleaf", ["delete", "--id", overleafID])
        accepts("overleaf", ["file-conflicts", "--id", overleafID, "--file", "figures/plot.pdf"])
        rejects("overleaf", ["file-conflicts", "--id", overleafID, "--file", "../plot.pdf"])
        accepts("overleaf", ["resolve-files", "--id", overleafID, "--source-file", "/tmp/choices.json"])
        rejects("overleaf", ["resolve-files", "--id", overleafID, "--source-file", "choices.json"])
        accepts("reference", ["import-review", "--library", target])
        accepts("reference", ["suggest", "--library", target, "--limit", "50"])
        rejects("reference", ["suggest", "--library", target, "--limit", "51"])
        accepts("reference", ["import-review", "--limit", "200"])
        accepts("reference", ["keep-import", "--id", target, "--expected-revision", target])
        accepts("reference", ["merge-import", "--id", target, "--expected-revision", target,
                              "--into", target, "--expected-base-revision", target])
        rejects("reference", ["merge-import", "--id", target, "--expected-revision", target, "--into", target])
        rejects("overleaf", ["read", "--id", overleafID, "--target", "bad", "--file", "main.tex"])
        XCTAssertTrue(OverleafProjectID.parse("overleaf:0123456789ABCDEF01234567") == overleafID)
        XCTAssertTrue(OverleafProjectID.parse("overleaf:" + overleafID + "\n") == nil)
        XCTAssertTrue(OverleafProjectID.parse("overleaf:0123456789abcdef0123456g") == nil)
        XCTAssertTrue(OverleafProjectID.parse(OverleafProjectID.reference(overleafID)) == overleafID)
    }

    func testPDFRegions() {
        accepts("pdf-regions", ["/tmp/paper.pdf", "--page", "4"])
        accepts(
            "pdf-regions",
            [
                "/tmp/paper.pdf", "--tables", "--region", "table-1", "--output", "/tmp/table.tsv", "--expected-sha256",
                sourceSHA256,
            ])
        rejects("pdf-regions", [])
        rejects("pdf-regions", ["relative.pdf"])
        rejects("pdf-regions", ["/tmp/paper.pdf", "--page", "0"])
        rejects("pdf-regions", ["/tmp/paper.pdf", "--target", target])
    }

    func testRecognitionAndDraftSaving() {
        accepts("reference", ["recognise", "--id", UUID().uuidString, "--expected-revision", UUID().uuidString])
        rejects("reference", ["recognise", "--id", UUID().uuidString])
        accepts("save", ["--output", "/tmp/new-project"])
    }
}
