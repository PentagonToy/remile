import AppKit
import SwiftUI
import XCTest
@testable import Remile

final class TeXUsageReviewTests: XCTestCase {
    func testRemovingReferencesClosesOnlyTheGapsTheyLeave() throws {
        let keep = "@book{first, title={Title}, note={Two\r\n\r\nparagraphs}}"
        let last = "  @article{last, title={Kept}}"
        let source = keep + "\r\n\r\n@article{a, title={A}}\r\n\r\n@article{b, title={B}}\r\n \r\n" + last
            + "\r\n\r\n\r\n% Keep this comment\r\n"
        let removals = try ReferenceBibTeX.entries(source).filter { ["a", "b"].contains($0.record.key) }.map {
            TeXUsageReview.Item(kind: .references, key: $0.record.key, file: "refs.bib", line: 1, range: $0.range, detail: "")
        }
        XCTAssertEqual(try TeXUsageReview.removing(removals, from: source),
                       keep + "\r\n\r\n" + last + "\r\n\r\n\r\n% Keep this comment\r\n")
    }

    func testCleanupTrimsOnlyGapsInActiveBibliographiesEvenWhenAllEntriesAreUsed() throws {
        for newline in ["\n", "\r\n"] {
            let first = "@article{first, title={A}, note={a\(newline)\(newline)\(newline)b}}"
            let last = "  @article{last, title={B}}"
            let gap = newline + "   " + newline + newline + newline
            let comment = "\(gap)% comment\(gap)@article{end, title={C}}"
            for unused in ["", "@book{old, title={D}}\(gap)"] {
                let bib = first + gap + unused + last + comment
                let build = try fixture(buffers: ["main.tex": #"\cite{first,last,end}"#, "refs.bib": bib, "other.bib": bib],
                                        aux: #"\bibdata{refs}\citation{first,last,end}"#,
                                        extra: ["main.bbl": #"\bibitem{first}\bibitem{last}\bibitem{end}"#])
                let cleanup = try TeXUsageReview.cleanup(.references, in: build)
                XCTAssertEqual(cleanup.removed, unused.isEmpty ? 0 : 1)
                XCTAssertEqual(cleanup.files, ["refs.bib": first + newline + newline + last + comment])
            }
        }
    }

    func testAddingAReferenceUsesOneBlankLineAfterTheExistingEntries() throws {
        let first = "@article{first, title={First}}"
        let second = ReferenceRecord(key: "second", fields: ["title": "Second"])
        let inserted = try ReferenceCitation.appending(second, to: first + "\r\n \r\n\r\n")
        XCTAssertEqual(inserted, first + "\r\n\r\n@article{second,\r\n  title = {Second}\r\n}\r\n")
    }

    func testUsesIncludedAuxFilesAndKeepsLinkedEntriesAndRawBibTeX() throws {
        let source = #"""
        % 😀 source comment
        @string{publisher = "Press"}
        @book{parent, title = "Container", publisher = publisher}
        @inbook{used, title = {In book}, crossref = {parent}}
        @article{listed, title = {Listed with nocite}}
        @comment{Example @article{discard, title = {Removed}}}
        @article{discard, title = {Removed}}
        """#
        let build = try fixture(
            buffers: ["main.tex": #"\include{chapter}"#, "chapter.tex": #"\cite{used}"#, "refs.bib": source],
            aux: #"\relax\@input{chapter.aux}\bibdata{refs}\citation{listed}"#,
            extra: ["chapter.aux": #"\citation{used}"#, "main.bbl": #"\bibitem[Author {with} braces]{used}\bibitem{listed}"#]
        )
        let cited = try TeXUsageReview.citedRecords(build)
        XCTAssertEqual(cited.records.map(\.key), ["used"])
        XCTAssertEqual(cited.sources["used"]?.entry, .init(file: "refs.bib", line: 3))
        XCTAssertEqual(cited.sources["used"]?.citation, .init(file: "chapter.tex", line: 0))
        let report = try TeXUsageReview.inspect(build)
        XCTAssertNil(report.referenceNote)
        let item = try XCTUnwrap(report.items.first)
        XCTAssertEqual(report.items.map(\.key), ["discard"])
        XCTAssertEqual(item.line, 7)
        let copy = try TeXUsageReview.removing([item], from: source)
        XCTAssertTrue(copy.contains("@comment{Example @article{discard"))
        XCTAssertTrue(copy.contains("@string{publisher"))
        XCTAssertEqual(try ReferenceBibTeX.parse(copy).map(\.key), ["parent", "used", "listed"])
    }

    func testSupportsBiberSourcesAndProtectsWildcardAndPartialBuilds() throws {
        let bib = "@article{used, title={Used}}\n@article{unused, title={Unused}}"
        let control = #"""
        <bcf:controlfile xmlns:bcf="https://example.invalid/bcf"><bcf:datasource>data/refs.bib</bcf:datasource>
        <bcf:citekey>used</bcf:citekey></bcf:controlfile>
        """#
        let extra = ["main.bcf": control, "main.bbl": #"\entry{used}{article}{}"#]
        let sources = ["main.tex": #"\addbibresource{data/refs.bib}"#, "data/refs.bib": bib]
        let biber = try fixture(buffers: sources, aux: #"\relax"#, extra: extra)
        XCTAssertEqual(try TeXUsageReview.inspect(biber).items.map(\.key), ["unused"])

        let wildcard = try fixture(buffers: sources, aux: #"\citation{*}"#, extra: extra)
        XCTAssertTrue(try TeXUsageReview.inspect(wildcard).items.isEmpty)
        let partial = try fixture(buffers: ["main.tex": #"\includeonly{chapter}"#], aux: #"\relax"#)
        XCTAssertThrowsError(try TeXUsageReview.inspect(partial))
    }

    func testAcronymsUsePackageRecordsAndKeepUncertainDefinitions() throws {
        let source = #"""
        \begin{acronym}
          \acro{used}{Used once}
          \acro{unused}[U]{Unused \textbf{label}}
          \acro{custom}{Used by a custom wrapper}
        \end{acronym}
        \mywrapper{custom}
        \newacronym{mapped}{M}{Glossaries acronym}
        \newacronym{spare}{S}{Glossaries unused}
        \DeclareAcronym{aused}{short=AU,long=Used acro}
        \DeclareAcronym{aspare}{short=AS,long=Unused acro}
        """#
        let aux = #"""
        \newacro{used}[used]{Used once}
        \acronymused{used}
        \providecommand\@gls@reference[3]{}
        \@gls@reference{main}{mapped}{page}
        \ACRO{usage}{aused=={1}}
        \ACRO{usage}{aspare=={0}}
        """#
        let build = try fixture(buffers: ["main.tex": source], aux: aux,
                                packages: ["acronym.sty", "glossaries.sty", "acro.sty"])
        let items = try TeXUsageReview.inspect(build).items
        XCTAssertEqual(items.map(\.key), ["unused", "custom", "spare", "aspare"])
        XCTAssertEqual(items.filter(\.needsReview).map(\.key), ["custom"])
        let cleaned = try TeXUsageReview.removing(items.filter { !$0.needsReview }, from: source)
        XCTAssertFalse(cleaned.contains("{unused}"))
        XCTAssertTrue(cleaned.contains("{custom}"))
        XCTAssertThrowsError(try TeXUsageReview.removing(items, from: source))
    }

    func testMultipleMainDocumentsKeepReferencesForManualReview() throws {
        let buffers = [
            "main.tex": #"\documentclass{article}\cite{used}"#,
            "other.tex": #"\documentclass{article}\cite{second}"#,
            "refs.bib": "@article{used, title={Used}}\n@article{second, title={Second}}",
        ]
        let build = try fixture(buffers: buffers, aux: #"\bibdata{refs}\citation{used}"#,
                                extra: ["main.bbl": #"\bibitem{used}"#])
        let item = try XCTUnwrap(TeXUsageReview.inspect(build).items.first)
        XCTAssertEqual(item.key, "second")
        XCTAssertTrue(item.needsReview)
        XCTAssertThrowsError(try TeXUsageReview.removing([item], from: buffers["refs.bib"] ?? ""))
    }

    @MainActor func testReviewedCleanupEditsBothBibliographiesInOneUndoStep() throws {
        _ = NSApplication.shared
        let first = "@article{used, title={Used}}\n@article{unused, title={Unused}}\n"
        let second = "@article{alsoUnused, title={Also unused}}\n"
        let main = #"\documentclass{article}\begin{document}\cite{used}\end{document}"#
        let originals = ["main.tex": main, "refs.bib": first, "archive.bib": second]
        let build = try fixture(buffers: originals, aux: #"\bibdata{refs,archive}\citation{used}"#,
                                extra: ["main.bbl": #"\bibitem{used}"#])
        for (file, source) in originals {
            try source.write(to: build.source.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        let project = try TeXProject(build.source, historyEnabled: false)
        let controller = MarkdownEditorController(), scroll = controller.makeView()
        controller.texTheme = .remile
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { controller.suspend(); window.close() }

        project.selected = "refs.bib"
        controller.update(first, size: 17, serif: false, document: "refs.bib")
        let view = try XCTUnwrap(controller.textView)
        let undo = try XCTUnwrap(view.undoManager)
        undo.groupsByEvent = false
        let cleanup = try TeXUsageReview.cleanup(.references, in: build)
        XCTAssertEqual(cleanup.removed, 2)
        XCTAssertEqual(cleanup.removals.map(\.key), ["alsoUnused", "unused"])
        XCTAssertEqual(project.buffers, originals)
        XCTAssertTrue(project.applyCleanup(cleanup.files, expected: originals, name: "Remove unused references", undo: undo))
        controller.update(try XCTUnwrap(project.buffers["refs.bib"]), size: 17, serif: false, document: "refs.bib")
        XCTAssertEqual(try ReferenceBibTeX.parse(view.string).map(\.key), ["used"])
        XCTAssertTrue(project.buffers["archive.bib"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true)
        XCTAssertEqual(try String(contentsOf: build.source.appendingPathComponent("refs.bib"), encoding: .utf8), first)
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(project.buffers, originals)
        undo.redo()
        XCTAssertTrue(project.save())
        for (file, cleaned) in cleanup.files {
            XCTAssertEqual(try String(contentsOf: build.source.appendingPathComponent(file), encoding: .utf8), cleaned)
        }
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: build.source.path)), Set(originals.keys))
    }

    func testInstalledTeXProducesReadableUsageRecords() throws {
        guard let directory = ProcessInfo.processInfo.environment["REMILE_UNUSED_TEX_INTEGRATION"] else {
            throw XCTSkip("Set REMILE_UNUSED_TEX_INTEGRATION to a TeX binary directory.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sources = root.appendingPathComponent("Project")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let bib = """
        @book{parent, title={Parent}, publisher={Press}, year={2026}}
        @article{used, title={Rendered}, author={Doe, Jane}, journal={Journal}, year={2026}}
        @article{unused, title={Unused}, author={Doe, Jane}, journal={Journal}, year={2026}}
        @article{direct, title={Cited}, author={Smith, Sam}, journal={Journal}, year={2025}}
        """
        for biblatex in [false, true] {
            let bibliography = biblatex ? #"\addbibresource{refs.bib}"# : ""
            let printReferences = biblatex ? #"\printbibliography"# : #"\bibliographystyle{plain}\bibliography{refs}"#
            let options = biblatex ? #"\usepackage[backend=biber]{biblatex}"# : ""
            let source = #"""
            \documentclass{article}
            \usepackage{acronym}
            \#(options)
            \#(bibliography)
            \newcommand{\projectcite}[1]{\cite{#1}}
            \newcommand{\projectacro}[1]{\ac{#1}}
            \begin{document}
            \begin{acronym}
            \acro{dhs}{Dynamic usage example}
            \acro{lhs}{Unused acronym}
            \end{acronym}
            \projectacro{dhs} and \projectcite{used}.
            See \cite[p.~3]{direct}.
            \#(printReferences)
            \end{document}
            """#
            let buffers = ["main.tex": source, "refs.bib": bib]
            // A stale project-side auxiliary record must not protect an unused entry.
            try #"\citation{unused}"#.write(to: sources.appendingPathComponent("main.aux"), atomically: true, encoding: .utf8)
            let output = root.appendingPathComponent(biblatex ? "Biber" : "BibTeX")
            let tools = output.appendingPathComponent("Tools")
            try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
            try Data("preserve".utf8).write(to: tools.appendingPathComponent("keep"))
            let compilation = try TeXCompileJob().run(root: sources, main: "main.tex", buffers: buffers,
                                                      configuration: .init(directory: directory, engine: .pdf),
                                                      output: output, scratch: true, usageReview: true)
            let biberLog = (try? String(contentsOf: output.appendingPathComponent("Build/main.blg"), encoding: .utf8)) ?? ""
            XCTAssertTrue(compilation.success, compilation.log + "\n" + biberLog)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tools.path), ["keep"])
            let build = TeXBuild(pdf: compilation.output, source: output.appendingPathComponent("Source"),
                                 executable: URL(fileURLWithPath: "/unused"), buffers: buffers, main: "main.tex")
            let report = try TeXUsageReview.inspect(build)
            XCTAssertNil(report.referenceNote, report.referenceNote ?? "")
            let cited = try TeXUsageReview.citedRecords(build)
            XCTAssertEqual(cited.sources["direct"]?.entry, .init(file: "refs.bib", line: 3))
            XCTAssertEqual(cited.sources["direct"]?.citation, .init(file: "main.tex", line: 12))
            XCTAssertEqual(Set(report.items.filter { $0.kind == .references }.map(\.key)), ["parent", "unused"])
            XCTAssertEqual(report.items.filter { $0.kind == .acronyms }.map(\.key), ["lhs"])
            XCTAssertFalse(try XCTUnwrap(report.items.first { $0.kind == .acronyms }).needsReview)
        }
    }

    func testInstalledGlossaryPackagesRecordUsedAndUnusedDefinitions() throws {
        guard let directory = ProcessInfo.processInfo.environment["REMILE_UNUSED_TEX_INTEGRATION"] else {
            throw XCTSkip("Set REMILE_UNUSED_TEX_INTEGRATION to a TeX binary directory.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sources = root.appendingPathComponent("Project")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let examples = [
            ("glossaries", #"\makenoidxglossaries\newacronym{dhs}{DHS}{Used}\newacronym{lhs}{LHS}{Unused}"#,
             #"\gls{dhs}. \printnoidxglossaries"#),
            ("acro", #"\DeclareAcronym{dhs}{short=DHS,long=Used}\DeclareAcronym{lhs}{short=LHS,long=Unused}"#,
             #"\ac{dhs}. \printacronyms"#)
        ]
        for (package, definitions, contents) in examples {
            // Each declaration occupies its own source line so it can be removed independently.
            let definitionLines = definitions.replacingOccurrences(of: "}\\", with: "}\n\\")
            let source = #"""
            \documentclass{article}
            \usepackage{\#(package)}
            \#(definitionLines)
            \begin{document}
            \#(contents)
            \end{document}
            """#
            let buffers = ["main.tex": source]
            let output = root.appendingPathComponent(package)
            let compilation = try TeXCompileJob().run(root: sources, main: "main.tex", buffers: buffers,
                                                      configuration: .init(directory: directory, engine: .pdf),
                                                      output: output, usageReview: true)
            XCTAssertTrue(compilation.success, compilation.log)
            let build = TeXBuild(pdf: compilation.output, source: output.appendingPathComponent("Source"),
                                 executable: URL(fileURLWithPath: "/unused"), buffers: buffers, main: "main.tex")
            let items = try TeXUsageReview.inspect(build).items
            XCTAssertEqual(items.map(\.key), ["lhs"], package)
            XCTAssertFalse(try XCTUnwrap(items.first).needsReview, package)
        }
    }

    @MainActor func testCleanupActionsRenderInWritingTools() throws {
        guard let folder = ProcessInfo.processInfo.environment["REMILE_UNUSED_REVIEW_CAPTURE"] else {
            throw XCTSkip("Set REMILE_UNUSED_REVIEW_CAPTURE to an output directory.")
        }
        _ = NSApplication.shared
        let source = #"\documentclass{article}\begin{document}Hello\end{document}"#
        let build = try fixture(buffers: ["main.tex": source], aux: #"\relax"#)
        try source.write(to: build.source.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        let project = try TeXProject(build.source, historyEnabled: false)
        let size = CGSize(width: 720, height: 480)
        for theme in WorkspaceVisualTheme.allCases {
            for dark in [false, true] {
                let overlay = theme.canvas.frame(width: size.width, height: size.height)
                    .remileModal(presented: true) { viewport in
                        EditorToolsPanel(project: project, tool: .unusedReferences, availableSize: viewport, dismiss: {})
                    }
                    .environment(\.workspaceVisualTheme, theme)
                    .environment(\.colorScheme, dark ? .dark : .light)
                let host = NSHostingView(rootView: overlay)
                host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                host.frame = CGRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                let name = "writing-tools-" + theme.rawValue.lowercased() + (dark ? "-dark.png" : "-light.png")
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
            }
        }
    }

    private func fixture(buffers: [String: String], aux: String, extra: [String: String] = [:],
                         packages: [String] = []) throws -> TeXBuild {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("Source")
        let output = root.appendingPathComponent("Build")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let inputs = buffers.keys.filter { !$0.hasSuffix(".bib") }.map { "INPUT " + $0 } +
            packages.map { "INPUT /texmf/" + $0 }
        let files = ["main.aux": aux, "main.fls": inputs.joined(separator: "\n"), "main.log": ""]
        for (file, text) in files.merging(extra, uniquingKeysWith: { _, override in override }) {
            try text.write(to: output.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        return TeXBuild(pdf: output.appendingPathComponent("main.pdf"), source: source,
                        executable: URL(fileURLWithPath: "/unused"), buffers: buffers, main: "main.tex")
    }
}
