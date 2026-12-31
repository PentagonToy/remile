import CoreText
import PDFKit
import SQLite3
import XCTest
@testable import Remile

final class SearchIndexUpdateTests: XCTestCase {
    private actor ProgressLog {
        var values: [LibraryProgress] = []
        func append(_ value: LibraryProgress) { values.append(value) }
    }

    private func folder() throws -> URL {
        let temporary = ProcessInfo.processInfo.environment["TMPDIR"]
            .flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
            ?? FileManager.default.temporaryDirectory
        let root = temporary.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.resolvingSymlinksInPath()
    }

    private func pdf(_ url: URL, text: String) throws {
        try pdf(url, pages: [text])
    }

    private func pdf(_ url: URL, pages: [String]) throws {
        var bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &bounds, nil))
        for text in pages {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 72, y: 700)
            let line = NSAttributedString(string: text, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 16, nil)])
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
            context.endPDFPage()
        }
        context.closePDF()
    }

    private func refresh(_ index: LibraryIndex, folderID: String? = nil, force: Bool = false, retryFailures: Bool = false) async throws -> [LibraryProgress] {
        let log = ProgressLog()
        try await index.refresh(folderID: folderID, force: force, retryFailures: retryFailures) { await log.append($0) }
        return await log.values
    }

    private func pageIDs(_ database: URL) throws -> [String: Int64] {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(database.path, &handle, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(handle) }
        var rows: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(handle, "SELECT path,rowid FROM pages", -1, &rows, nil), SQLITE_OK)
        defer { sqlite3_finalize(rows) }
        var ids: [String: Int64] = [:]
        while sqlite3_step(rows) == SQLITE_ROW {
            ids[String(cString: sqlite3_column_text(rows, 0))] = sqlite3_column_int64(rows, 1)
        }
        return ids
    }

    func testSurfCandidatesPrioritiseFrontMatterBeforeLimitingHits() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let documents = root.appendingPathComponent("documents")
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let title = "Turbulence closure verification"
        let lateMentions = documents.appendingPathComponent("a.pdf")
        let paper = documents.appendingPathComponent("b.pdf")
        try pdf(lateMentions, pages: Array(repeating: "Background material", count: 3) + Array(repeating: title, count: 40))
        try pdf(paper, text: title)
        let index = LibraryIndex(location: root.appendingPathComponent("index.sqlite"))
        try await index.add(documents)
        _ = try await refresh(index)

        let record = ReferenceRecord(fields: ["title": title])
        let candidates = try await index.surfPDFCandidates(for: record)
        if ProcessInfo.processInfo.environment["REMILE_SURF_INDEX_BENCHMARK"] == "1" {
            let start = ContinuousClock.now
            for _ in 0..<250 { _ = try await index.surfPDFCandidates(for: record) }
            print("Surf local candidates, 250 warm lookups: \(start.duration(to: .now))")
        }
        XCTAssertEqual(candidates.map { $0.file }, [paper])
    }

    func testAddingPDFOnlyIndexesTheNewFileAndPreservesExistingPages() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let documents = root.appendingPathComponent("documents")
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let first = documents.appendingPathComponent("a.pdf"), second = documents.appendingPathComponent("b.pdf")
        try pdf(first, text: "Hydrogen combustion in the original paper.")
        try pdf(second, text: "Pressure measurements from the second paper.")
        let database = root.appendingPathComponent("index.sqlite"), index = LibraryIndex(location: database)
        try await index.add(documents)
        _ = try await refresh(index)
        let before = try await index.snapshot(), ids = try pageIDs(database)
        let firstBytes = try Data(contentsOf: first)

        let added = documents.appendingPathComponent("c.pdf")
        try pdf(added, text: "Ammonia combustion in the added paper.")
        let progress = try await refresh(index).filter { !$0.preparingSearch && $0.total > 0 }
        XCTAssertEqual(Set(progress.map(\.name)), [added.lastPathComponent])
        XCTAssertTrue(progress.allSatisfy { $0.total == 1 })
        XCTAssertEqual(progress.last?.completed, 1)
        let after = try await index.snapshot(), updatedIDs = try pageIDs(database)
        XCTAssertEqual(after.summary.documents, 3)
        XCTAssertEqual(after.generation, before.generation + 1, "Only the new document changes the index generation")
        XCTAssertEqual(updatedIDs[first.path], ids[first.path])
        XCTAssertEqual(updatedIDs[second.path], ids[second.path])
        XCTAssertEqual(try Data(contentsOf: first), firstBytes)
        let hits = try await index.rankedPage("ammonia").hits
        XCTAssertTrue(hits.contains { $0.path == added.path })

        let reopened = LibraryIndex(location: database)
        let unchanged = try await refresh(reopened)
        XCTAssertFalse(unchanged.contains { !$0.preparingSearch && $0.total > 0 })
        let restored = try await reopened.snapshot()
        XCTAssertEqual(restored.generation, after.generation)
        let preparation = await reopened.lastRankerPreparation
        let archive = database.deletingPathExtension().appendingPathExtension(SearchScope.includesBibliography ? "all-rank" : "body-rank")
        do {
            _ = try Data(contentsOf: archive, options: .mappedIfSafe)
            XCTAssertEqual(preparation, "disk", "Unchanged refresh after relaunch reuses the prepared search cache")
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            // macOS may lock access to a closed protected archive on an unattended runner.
            XCTAssertEqual(preparation, "rebuilt", "The protected cache can be rebuilt from indexed text")
        }
    }

    func testRemovingAFolderReclaimsIndexPagesAndKeepsOtherSources() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let discarded = root.appendingPathComponent("discarded"), retained = root.appendingPathComponent("retained")
        for directory in [discarded, retained] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let source = discarded.appendingPathComponent("removed.md")
        let kept = retained.appendingPathComponent("kept.md")
        try "Larger disposable index entry.".write(to: source, atomically: true, encoding: .utf8)
        try "Hydrogen diffusion in a retained source.".write(to: kept, atomically: true, encoding: .utf8)
        let database = root.appendingPathComponent("index.sqlite")
        let index = LibraryIndex(location: database)
        try await index.add(discarded)
        try await index.add(retained)
        _ = try await refresh(index)

        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(database.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        // Model a large FTS entry without producing or indexing a large source document.
        XCTAssertEqual(sqlite3_exec(handle, "UPDATE pages SET body=hex(zeroblob(4*1024*1024)) WHERE path LIKE '%/removed.md'", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(handle, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)

        let before = try XCTUnwrap(database.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertGreaterThan(before, 8 * 1024 * 1024)
        let summary = try await index.summary()
        let folder = try XCTUnwrap(summary.folders.first { $0.path == discarded.path })
        try await index.remove(folder)
        let updated = try await index.summary()
        XCTAssertFalse(updated.folders.contains(where: { $0.id == folder.id }))
        await index.reclaimIndexSpace()
        let after = try XCTUnwrap(URL(fileURLWithPath: database.path).resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertLessThan(after, before / 4)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        let hits = try await index.rankedPage("hydrogen").hits
        XCTAssertEqual(hits.map(\.path), [kept.path])
    }

    func testOCRSavesOriginalScansAndUpdatesSearch() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let sources = root.appendingPathComponent("documents")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        func scan(_ name: String, _ text: String, mixed: Bool = false, sideways: Bool = false) throws -> URL {
            let bitmap = try XCTUnwrap(CGContext(data: nil, width: 900, height: 600, bitsPerComponent: 8, bytesPerRow: 3600,
                                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let bounds = CGRect(x: 0, y: 0, width: 900, height: 600)
            bitmap.setFillColor(gray: 1, alpha: 1)
            bitmap.fill(bounds)
            let attributed = NSAttributedString(string: text, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 44, nil)])
            bitmap.textPosition = .init(x: 80, y: 340)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), bitmap)
            let image = try XCTUnwrap(bitmap.makeImage())
            let url = sources.appendingPathComponent(name + ".pdf")
            var box = sideways ? CGRect(x: 0, y: 0, width: 600, height: 900) : bounds
            let writer = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
            writer.beginPDFPage(nil)
            if sideways {
                writer.translateBy(x: 600, y: 0)
                writer.rotate(by: .pi / 2)
            }
            writer.draw(image, in: bounds)
            if mixed {
                writer.textPosition = .init(x: 400, y: 30)
                let number = NSAttributedString(string: "712", attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 24, nil)])
                CTLineDraw(CTLineCreateWithAttributedString(number), writer)
            }
            writer.endPDFPage()
            writer.closePDF()
            return url
        }

        let first = try scan("first", "VORTICITY RECORD")
        let second = try scan("second", "THERMAL RECORD")
        let mixed = try scan("mixed", "DIFFUSIVITY RECORD", mixed: true)
        let mixedBytes = try Data(contentsOf: mixed)
        let sideways = try scan("rotate", "ROTATED BODY", mixed: true, sideways: true)
        let rotated = try XCTUnwrap(PDFDocument(data: Data(contentsOf: sideways)))
        try FileManager.default.removeItem(at: sideways)
        let page = try XCTUnwrap(rotated.page(at: 0))
        page.rotation = 90
        page.setBounds(CGRect(x: 10, y: 10, width: 580, height: 870), for: .cropBox)
        let rotatedData = try XCTUnwrap(rotated.dataRepresentation())
        let output = try await PDFPageOCR.searchable(data: rotatedData, includeMixedForIndex: true)
        XCTAssertNil(output.data)
        let rotatedText = try XCTUnwrap(output.indexText[0])
        XCTAssertTrue(rotatedText.uppercased().contains("ROTATED BODY"))
        XCTAssertFalse(rotatedText.contains("712"))
        let excluded = try scan("excluded", "UNSAVED RECORD")
        let baseline = try Data(contentsOf: first)
        let excludedBytes = try Data(contentsOf: excluded)
        let index = LibraryIndex(location: root.appendingPathComponent("index.sqlite"), indexWorkers: 2)
        try await index.add(sources)
        _ = try await refresh(index)
        XCTAssertEqual(try Data(contentsOf: first), baseline)
        let before = try await index.summary()
        XCTAssertEqual(before.needsOCR, 4)

        let log = ProgressLog()
        let result = try await index.refresh(recogniseScans: true, excludingOCRPaths: [excluded.path]) { await log.append($0) }
        XCTAssertEqual(result.updated, 3)
        XCTAssertEqual(try Data(contentsOf: mixed), mixedBytes)
        let matched = try await index.rankedPage("diffusivity").hits
        XCTAssertEqual(matched.map(\.path), [mixed.path])
        XCTAssertEqual(result.skipped, 1)
        XCTAssertEqual(result.failed, 0)
        XCTAssertTrue(try Data(contentsOf: first).starts(with: baseline))
        XCTAssertEqual(try Data(contentsOf: excluded), excludedBytes)
        XCTAssertTrue(PDFDocument(url: first)?.string?.uppercased().contains("VORTICITY RECORD") == true)
        XCTAssertTrue(PDFDocument(url: second)?.string?.uppercased().contains("THERMAL RECORD") == true)
        let hits = try await index.rankedPage("vorticity").hits
        XCTAssertEqual(hits.map(\.path), [first.path])
        let updated = try await index.summary()
        XCTAssertEqual(updated.needsOCR, 1)
        XCTAssertEqual(updated.failed, 0)
        let progress = await log.values.filter(\.recognisingScans)
        XCTAssertEqual(progress.last?.completed, 4)
        XCTAssertEqual(progress.last?.total, 4)
    }

    func testWorkersKeepEveryDocumentPairedWithItsPath() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let documents = root.appendingPathComponent("documents")
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let names = ["hydrogen", "ammonia", "propane", "methane", "oxygen", "helium", "nitrogen"]
        for (number, name) in names.enumerated() {
            if number.isMultiple(of: 2) {
                try pdf(documents.appendingPathComponent(name + ".pdf"), text: "Measurements of \(name).")
            } else {
                try "# Measurements\n\nResults for \(name).".write(
                    to: documents.appendingPathComponent(name + ".md"), atomically: true, encoding: .utf8
                )
            }
        }
        let index = LibraryIndex(location: root.appendingPathComponent("index.sqlite"), indexWorkers: 2)
        try await index.add(documents)
        let progress = try await refresh(index).filter { $0.total == names.count }
        XCTAssertEqual(progress.first?.completed, 0)
        XCTAssertEqual(progress.last?.completed, names.count)
        XCTAssertEqual(progress.map(\.completed), progress.map(\.completed).sorted())
        let summary = try await index.summary()
        XCTAssertEqual(summary.documents, names.count)
        XCTAssertEqual(summary.failed, 0)
        for name in names {
            let hits = try await index.rankedPage(name).hits
            XCTAssertEqual(hits.map(\.name), [name])
        }
    }

    func testCancelledWorkerQueueCanRefreshAgain() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let documents = root.appendingPathComponent("documents")
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        for number in 0..<4 {
            try "Indexed note \(number).".write(to: documents.appendingPathComponent("\(number).md"), atomically: true, encoding: .utf8)
        }
        let index = LibraryIndex(location: root.appendingPathComponent("index.sqlite"), indexWorkers: 2)
        try await index.add(documents)
        let task = Task {
            try await index.refresh { progress in
                if progress.total == 4 && progress.completed == 0 {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        let cancelled = try await index.summary()
        XCTAssertEqual(cancelled.documents, 0)
        _ = try await refresh(index)
        let retried = try await index.summary()
        XCTAssertEqual(retried.documents, 4)
        XCTAssertEqual(retried.failed, 0)
    }

    func testChangesFailuresAndDeletionsAreStillUpdated() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let documents = root.appendingPathComponent("documents")
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let edited = documents.appendingPathComponent("edited.pdf"), broken = documents.appendingPathComponent("broken.pdf")
        let removed = documents.appendingPathComponent("removed.pdf")
        try pdf(edited, text: "Hydrogen baseline.")
        try pdf(removed, text: "Obsolete document.")
        try Data("Not a PDF".utf8).write(to: broken)
        let index = LibraryIndex(location: root.appendingPathComponent("index.sqlite"))
        try await index.add(documents)
        _ = try await refresh(index)
        try pdf(edited, text: "Ammonia replaces the previous hydrogen baseline.")
        try FileManager.default.removeItem(at: removed)
        let progress = try await refresh(index).filter { !$0.preparingSearch && $0.total > 0 }
        XCTAssertTrue(progress.allSatisfy { $0.total == 2 })
        let summary = try await index.summary()
        XCTAssertEqual(summary.documents, 2)
        XCTAssertEqual(summary.failed, 1)
        let obsolete = try await index.rankedPage("obsolete").hits
        XCTAssertFalse(obsolete.contains { $0.path == removed.path })
        let changed = try await index.rankedPage("ammonia").hits
        XCTAssertTrue(changed.contains { $0.path == edited.path })
    }

    func testAddingFolderDoesNotScanAnExistingUnavailableFolder() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first"), second = root.appendingPathComponent("second")
        for url in [first, second] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try pdf(first.appendingPathComponent("first.pdf"), text: "First combustion paper.")
        try pdf(second.appendingPathComponent("second.pdf"), text: "Second ammonia paper.")
        let index = LibraryIndex(location: root.appendingPathComponent("index.sqlite"))
        try await index.add(first)
        _ = try await refresh(index)
        try FileManager.default.removeItem(at: first)
        let added = try await index.add(second)
        _ = try await refresh(index, folderID: added)
        let summary = try await index.summary()
        XCTAssertEqual(summary.documents, 2, "Adding a folder preserves other folders' cached documents")
        let hits = try await index.rankedPage("ammonia").hits
        XCTAssertTrue(hits.contains { $0.path.hasPrefix(second.path + "/") })
    }

    func testExplicitRebuildReindexesUnchangedMetadataWithoutRefreshingOtherFolders() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("target"), other = root.appendingPathComponent("other")
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let files = [target, other].map { $0.appendingPathComponent("notes.md") }
        for file in files {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "# Alpha".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: timestamp], ofItemAtPath: file.path)
        }
        let index = LibraryIndex(location: root.appendingPathComponent("index.sqlite"))
        let id = try await index.add(target)
        try await index.add(other)
        _ = try await refresh(index)

        for file in files {
            let handle = try FileHandle(forWritingTo: file)
            try handle.write(contentsOf: Data("# Omega".utf8))
            try handle.close()
            try FileManager.default.setAttributes([.modificationDate: timestamp], ofItemAtPath: file.path)
        }
        _ = try await refresh(index)
        let skipped = try await index.search("omega")
        XCTAssertTrue(skipped.isEmpty, "Incremental refresh skips unchanged metadata")

        let before = try await index.snapshot()
        let progress = try await refresh(index, folderID: id, force: true)
        XCTAssertTrue(progress.contains { !$0.preparingSearch && $0.total == 1 })
        let after = try await index.snapshot()
        XCTAssertEqual(after.generation, before.generation + 1)
        let rebuilt = try await index.search("omega")
        XCTAssertEqual(rebuilt.map(\.path), [files[0].path])

        _ = try await refresh(index, folderID: id, force: true)
        let repeated = try await index.search("omega")
        XCTAssertEqual(repeated.map(\.path), [files[0].path])
    }

    func testSearchScopeAppliesBeforeRankingAndPagination() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first"), second = root.appendingPathComponent("second")
        for url in [first, second] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        let sections = (0..<208).map { "## Catalyst reaction \($0)\n\nCatalyst reaction evidence batch \($0)." }.joined(separator: "\n\n")
        try sections.write(to: first.appendingPathComponent("common.md"), atomically: true, encoding: .utf8)
        let target = second.appendingPathComponent("Café_%_Results.MD")
        let padding = String(repeating: "Velocity transport diffusion pressure concentration temperature. ", count: 40)
        try ("# Notes\n\n" + padding + "Catalyst reaction observations.\n\n## Follow-up\n\n" + padding + "Catalyst reaction repeated independently.")
            .write(to: target, atomically: true, encoding: .utf8)
        let pdfURL = second.appendingPathComponent("Café_%_Protocol.pdf")
        try pdf(pdfURL, text: "Catalyst reaction protocol with control.")

        let index = LibraryIndex(location: root.appendingPathComponent("index.sqlite"))
        try await index.add(first)
        let scopeID = try await index.add(second)
        _ = try await refresh(index)
        let all = try await index.rankedPage("catalyst reaction")
        XCTAssertTrue(all.hasMore)
        XCTAssertFalse(all.hits.contains { $0.path == target.path }, "The desired file is outside the unfiltered first page")

        let filter = LibrarySearchFilter(folderID: scopeID, fileName: "CAFE_%", kind: .markdown)
        let page1 = try await index.rankedPage("\"catalyst reaction\"", limit: 1, filter: filter)
        let page2 = try await index.rankedPage("\"catalyst reaction\"", offset: 1, limit: 1, filter: filter)
        XCTAssertEqual(page1.hits.map(\.path), [target.path])
        XCTAssertEqual(page2.hits.map(\.path), [target.path])
        XCTAssertNotEqual(page1.hits.first?.page, page2.hits.first?.page)
        XCTAssertTrue(page1.hasMore)
        XCTAssertFalse(page2.hasMore)

        let sqlHits = try await index.search("catalyst reaction", filter: .init(folderID: scopeID, kind: .pdf))
        XCTAssertEqual(sqlHits.map(\.path), [pdfURL.path])
        let missing = try await index.rankedPage("catalyst reaction", filter: .init(folderID: scopeID, fileName: "second"))
        XCTAssertTrue(missing.hits.isEmpty, "A directory name does not match the file name field")
        let loose = try await index.rankedPage("catalyst independently", filter: .init(folderID: scopeID))
        let strict = try await index.rankedPage("catalyst independently", expansions: ["protocol"], filter: .init(folderID: scopeID, requireAllWords: true))
        XCTAssertGreaterThan(loose.hits.count, 1)
        XCTAssertEqual(strict.hits.map(\.sectionTitle), ["Follow-up"])
    }

    func testSpellingSuggestionsRespectSearchScope() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first"), second = root.appendingPathComponent("second")
        for directory in [first, second] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try "# Experiment\n\nElectrochemistry electrodes.".write(
            to: second.appendingPathComponent("experiment.md"), atomically: true, encoding: .utf8
        )
        try pdf(first.appendingPathComponent("other.pdf"), text: "Catalyst measurements.")
        try "References\n[1] Spectroscopy methods 2020\n[2] Experimental methods 2021".write(
            to: second.appendingPathComponent("bibliography.md"), atomically: true, encoding: .utf8
        )
        let index = LibraryIndex(location: root.appendingPathComponent("index.sqlite"))
        let firstID = try await index.add(first)
        let secondID = try await index.add(second)
        _ = try await refresh(index)

        let matching = try await index.spellingSuggestions("electrochmeistry", filter: .init(folderID: secondID, fileName: "experiment", kind: .markdown))
        let wrongFolder = try await index.spellingSuggestions("electrochmeistry", filter: .init(folderID: firstID))
        let wrongKind = try await index.spellingSuggestions("electrochmeistry", filter: .init(kind: .pdf))
        let wrongFile = try await index.spellingSuggestions("electrochmeistry", filter: .init(fileName: "other"))
        XCTAssertEqual(matching, ["electrochemistry"])
        XCTAssertTrue(wrongFolder.isEmpty)
        XCTAssertTrue(wrongKind.isEmpty)
        XCTAssertTrue(wrongFile.isEmpty)

        let withoutBibliography = try await index.spellingSuggestions("spectrosocpy", includeBibliography: false)
        let withBibliography = try await index.spellingSuggestions("spectrosocpy", includeBibliography: true)
        XCTAssertTrue(withoutBibliography.isEmpty)
        XCTAssertEqual(withBibliography, ["spectroscopy"])
    }

    func testBoostCanReuseBaseRankingWithoutChangingHitsOrUsingAStaleIndex() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let documents = root.appendingPathComponent("documents")
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try "Catalyst reaction evidence and pressure measurements.".write(to: documents.appendingPathComponent("first.md"), atomically: true, encoding: .utf8)
        try "Catalyst reaction protocol with a control.".write(to: documents.appendingPathComponent("second.md"), atomically: true, encoding: .utf8)
        let index = LibraryIndex(location: root.appendingPathComponent("index.sqlite"))
        try await index.add(documents)
        _ = try await refresh(index)

        let query = "catalyst reaction", expansions = ["pressure measurements"]
        let original = try await index.rankedPage(query, limit: 1, retainingBase: true)
        let base = try XCTUnwrap(original.base)
        let reused = try await index.rankedPage(query, expansions: expansions, limit: 1, reuse: base)
        let fresh = try await index.rankedPage(query, expansions: expansions, limit: 1)
        XCTAssertEqual(reused.hits.map(\.id), fresh.hits.map(\.id))
        XCTAssertEqual(reused.hits.map(\.score), fresh.hits.map(\.score))
        XCTAssertEqual(reused.hasMore, fresh.hasMore)

        let filter = LibrarySearchFilter(fileName: "second")
        let filtered = try await index.rankedPage(query, expansions: expansions, filter: filter, reuse: base)
        XCTAssertEqual(filtered.hits.map { $0.name }, ["second"])

        try "A new catalyst reaction experiment with pressure measurements.".write(to: documents.appendingPathComponent("third.md"), atomically: true, encoding: .utf8)
        _ = try await refresh(index)
        let updated = try await index.rankedPage(query, expansions: expansions, reuse: base)
        let rebuilt = try await index.rankedPage(query, expansions: expansions)
        XCTAssertEqual(updated.hits.map(\.id), rebuilt.hits.map(\.id))
        XCTAssertEqual(updated.hits.map(\.score), rebuilt.hits.map(\.score))
        XCTAssertEqual(Set(updated.hits.map { $0.name }), ["first", "second", "third"])
    }

    func testStatusAndScopedRetryLeaveHealthyAndOtherFoldersUntouched() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first"), second = root.appendingPathComponent("second")
        for url in [first, second] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        let repair = first.appendingPathComponent("repair.pdf"), other = second.appendingPathComponent("other.pdf")
        for url in [repair, other] { try Data("Invalid PDF".utf8).write(to: url) }
        let healthy = first.appendingPathComponent("healthy.pdf"), blank = first.appendingPathComponent("blank.pdf")
        try pdf(healthy, text: "Original results.")
        try pdf(blank, text: "")
        let database = root.appendingPathComponent("index.sqlite"), index = LibraryIndex(location: database)
        let firstID = try await index.add(first), secondID = try await index.add(second)
        _ = try await refresh(index)
        let failed = try await index.indexedDocuments(coverage: .failed, filter: .init(folderID: firstID))
        XCTAssertEqual(failed.map(\.path), [repair.path])
        XCTAssertNotNil(failed.first?.error)
        let textless = try await index.indexedDocuments(coverage: .textless, filter: .init(folderID: firstID))
        XCTAssertEqual(textless.map(\.path), [blank.path])
        let all = try await index.indexedDocuments(coverage: .all, filter: .init(folderID: firstID), limit: 1)
        let next = try await index.indexedDocuments(coverage: .all, filter: .init(folderID: firstID), offset: 1, limit: 1)
        XCTAssertEqual(all.map(\.path), [repair.path])
        XCTAssertEqual(next.map(\.path), [blank.path])
        let affected = try await index.foldersWithCoverageIssues()
        XCTAssertEqual(affected, [firstID, secondID])

        let ids = try pageIDs(database)
        try pdf(repair, text: "Recovered catalyst evidence.")
        try pdf(other, text: "Recovered outside the requested folder.")
        try pdf(healthy, text: "Healthy replacement pending regular update.")
        let progress = try await refresh(index, folderID: firstID, retryFailures: true)
        XCTAssertEqual(Set(progress.filter { !$0.preparingSearch && $0.total > 0 }.map(\.name)), [repair.lastPathComponent])
        XCTAssertEqual(try pageIDs(database)[healthy.path], ids[healthy.path])
        let remaining = try await index.indexedDocuments(coverage: .failed)
        XCTAssertEqual(remaining.map(\.path), [other.path])
        let repaired = try await index.rankedPage("catalyst").hits
        XCTAssertEqual(repaired.map(\.path), [repair.path])
    }
}
