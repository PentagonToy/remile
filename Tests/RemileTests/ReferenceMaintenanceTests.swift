import XCTest
import PDFKit
import SwiftUI
@testable import Remile

final class ReferenceMaintenanceTests: XCTestCase {
    @MainActor func testMetadataEditKeepsTheReferenceListViewport() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = ReferenceRepository(root: folder)
        let records = try repository.add((0..<80).map { index in
            ReferenceRecord(fields: ["title": "List fixture \(100 + index)", "year": "2021"])
        })
        let model = ReferenceModel(repository: repository)
        model.load()
        for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
        let record = records[40]
        model.select(record.id, extending: false, range: false)
        let host = NSHostingView(rootView: ReferenceWorkspace(model: model, goHome: {}))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1360, height: 680),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try await Task.sleep(for: .milliseconds(50))

        func scrollViews(in view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
        let table = try XCTUnwrap(scrollViews(in: host).first {
            ($0.documentView?.frame.height ?? 0) > $0.contentSize.height + 1000
        })
        let before = table.contentView.bounds.origin.y
        XCTAssertGreaterThan(before, 200)
        var edit = record
        edit.fields["year"] = "2024"
        model.save(edit, existing: true, selectAfterSave: false)
        for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(model.selection?.id, record.id)
        XCTAssertEqual(model.selection?.year, "2024")
        XCTAssertEqual(table.contentView.bounds.origin.y, before, accuracy: 3)
    }

    @MainActor func testMetadataSaveKeepsTheReferenceSelection() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = ReferenceRepository(root: folder)
        let records = try repository.add([
            ReferenceRecord(fields: ["title": "First paper", "year": "2021"]),
            ReferenceRecord(fields: ["title": "Second paper", "year": "2020"])
        ])
        let model = ReferenceModel(repository: repository)
        model.load()
        for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
        let initial = try XCTUnwrap(model.selected)
        model.select(initial, extending: true, range: false)
        XCTAssertNil(model.selected)

        var edited = records[1]
        edited.fields["year"] = "2024"
        model.save(edited, existing: true, selectAfterSave: false)
        for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.items.first(where: { $0.id == edited.id })?.year, "2024")
        XCTAssertNil(model.selected)
        XCTAssertTrue(model.selectedIDs.isEmpty)

        edited = try XCTUnwrap(model.items.first(where: { $0.id == edited.id }))
        model.select(edited.id, extending: false, range: false)
        edited.fields["year"] = "2001"
        model.save(edited, existing: true, selectAfterSave: false)
        for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.selection?.id, edited.id)
        XCTAssertEqual(model.selection?.year, "2001")
    }

    func testMetadataReviewRefreshesOnlyProvisionalKeysAndUpdatesRelations() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rule = ReferenceKeyRule.surnameYearTwoWords
        let repository = ReferenceRepository(root: folder, keyRule: rule)
        let fields = ["title": "Computational methods", "author": "Ferziger, Joel H.", "year": "2020", "doi": "10.1007/book"]
        let complete = ReferenceRecord(type: "book", fields: fields)
        let usedKey = try XCTUnwrap(repository.add([complete]).first)
        let added = try repository.add((0..<3).map { _ in ReferenceRecord(fields: ["title": "Old PDF"]) })
        var old = added[0]
        old.fields = fields
        old.type = "book"
        old = try repository.update(old, expected: old.revision)
        try repository.setKeyLock([added[1]], locked: true)
        var custom = added[2]
        custom.key = "Reference_nd_Custom"
        custom = try repository.update(custom, expected: custom.revision, renameKey: true)
        let child = try XCTUnwrap(repository.add([
            ReferenceRecord(fields: ["title": "Chapter", "crossref": old.key])
        ]).first)

        let change = try XCTUnwrap(ReferenceCleanup.onlineChange(old, local: old, fetched: complete,
                                                                 reviewExisting: true, keyRule: rule))
        XCTAssertEqual(change.fields, ["@key"])
        XCTAssertEqual(change.after.key, "Ferziger_2020_Computational_methods")
        let saved = try XCTUnwrap(repository.applyCleanup([change]).first)
        XCTAssertEqual(saved.key, usedKey.key + "_2")
        XCTAssertEqual(try repository.records().first { $0.id == child.id }?.fields["crossref"], saved.key)
        let lockAndCustom = try repository.records().filter { [added[1].id, custom.id].contains($0.id) }
        for var record in lockAndCustom {
            record.fields = fields
            XCTAssertNil(rule.provisionalReplacement(for: record))
        }
    }

    @MainActor func testTrashMenuOffersPermanentDeletion() throws {
        let workspace = ReferenceWorkspace(model: ReferenceModel(repository: repository), goHome: {})
        var record = ReferenceRecord(fields: ["title": "Discarded reference"])
        XCTAssertNil(workspace.referenceMenu(for: record)?.item(withTitle: "Delete Permanently…"))
        record.trashed = Date()
        let menu = try XCTUnwrap(workspace.referenceMenu(for: record))
        XCTAssertNotNil(menu.item(withTitle: "Restore"))
        XCTAssertNotNil(menu.item(withTitle: "Delete Permanently…")?.target)
    }

    func testPermanentlyDeletingSelectedTrashPreservesOtherReferencesAndSharedPDFs() throws {
        let shared = try pdfRecord()
        let duplicate = try repository.duplicate(shared.id)
        let unshared = try pdfRecord(name: "second", width: 250)
        let untouched = try XCTUnwrap(repository.add([ReferenceRecord(fields: ["title": "Other discarded reference"])]).first)
        for record in [duplicate, unshared, untouched] { try repository.trash(record.id) }

        let records = try repository.records()
        let selection = Dictionary(uniqueKeysWithValues: records.filter { $0.id == duplicate.id || $0.id == unshared.id }.map { ($0.id, $0.revision) })
        var invalid = selection
        invalid[shared.id] = records.first { $0.id == shared.id }?.revision
        XCTAssertThrowsError(try repository.deleteTrashedRecords(invalid))
        XCTAssertEqual(Set(try repository.records().map(\.id)), Set(records.map(\.id)))
        try repository.deleteTrashedRecords(selection)

        XCTAssertEqual(Set(try repository.records().map(\.id)), Set([shared.id, untouched.id]))
        let sharedPDF = try XCTUnwrap(shared.attachments.first)
        let unsharedPDF = try XCTUnwrap(unshared.attachments.first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: repository.attachmentURL(sharedPDF).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: repository.attachmentURL(unsharedPDF).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("second.pdf").path))
    }

    func testAbstractFormattingHidesPublisherHeadingAndIndentation() throws {
        let body = "Developing accurate models takes time.\n\nOur results are reproducible."
        let stored = "Abstract\n                  \n                    Developing accurate models takes time.\n \n    Our results are reproducible."
        let record = ReferenceRecord(fields: ["abstract": stored])
        XCTAssertEqual(ReferenceMetadata.rows(record).last?.value, body)
        XCTAssertEqual(record.fields["abstract"], stored)
        XCTAssertEqual(ReferenceText.abstract("Abstract reasoning helps."), "Abstract reasoning helps.")

        let data = Data(#"{"message":{"title":["A test paper"],"abstract":"<jats:title>Abstract</jats:title><jats:p>Developing accurate models takes time.</jats:p><jats:p>Our results are reproducible.</jats:p>"}}"#.utf8)
        let fetched = try XCTUnwrap(ReferencePaperLookup.parseCrossref(data, single: true).first)
        XCTAssertEqual(fetched.fields["abstract"], body)
    }

    @MainActor func testReferenceContextMenuKeepsKeyActionsAtRootAndBuildsFreshMenus() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspace = ReferenceWorkspace(model: ReferenceModel(repository: ReferenceRepository(root: root)), goHome: {})
        var record = ReferenceRecord(fields: ["title": "An example reference"])
        let menu = try XCTUnwrap(workspace.referenceMenu(for: record))
        XCTAssertNil(menu.item(withTitle: "Open PDF"))
        XCTAssertEqual(menu.items.last?.title, "Move to Trash")
        let regenerate = try XCTUnwrap(menu.item(withTitle: "Regenerate citation key"))
        XCTAssertNotNil(regenerate.target)
        XCTAssertNotNil(menu.item(withTitle: "Lock citation key"))
        let pdf = try XCTUnwrap(menu.item(withTitle: "PDF")?.submenu)
        XCTAssertNotNil(pdf.item(withTitle: "Find a paper…")?.target)

        record.citationKeyLocked = true
        let updated = try XCTUnwrap(workspace.referenceMenu(for: record))
        XCTAssertNotNil(updated.item(withTitle: "Unlock citation key"))
        XCTAssertNil(updated.item(withTitle: "Lock citation key"))
        XCTAssertNotNil(menu.item(withTitle: "Lock citation key"))
        XCTAssertTrue(menu.item(withTitle: "PDF")?.submenu === pdf)

        record.attachments = [.init(name: "Paper.pdf", sha256: "", bytes: 0)]
        let withPDF = try XCTUnwrap(workspace.referenceMenu(for: record))
        XCTAssertEqual(withPDF.items.first?.title, "Open PDF")
        XCTAssertNotNil(withPDF.item(withTitle: "Reveal in Finder")?.target)
        record.trashed = Date()
        let trash = try XCTUnwrap(workspace.referenceMenu(for: record))
        XCTAssertEqual(trash.items.first?.title, "Restore")
        XCTAssertNil(trash.item(withTitle: "Move to Trash"))
    }

    func testMetadataReviewCorrectsExistingFieldsForMatchingDOI() throws {
        var stored = ReferenceRecord(key: "curated-key", type: "book", fields: [
            "title": "Computational methods", "author": "Example, Ada",
            "editor": "Milovan Peric and Street, Robert L.", "publisher": "Example Press",
            "year": "2019", "doi": "https://doi.org/10.1234/Book", "note": "My note",
            "abstract": "My abstract"
        ])
        let fetched = ReferenceRecord(type: "book", fields: [
            "title": "Computational methods for example systems", "doi": "10.1234/book",
            "author": "Example, Ada and Perić, Milovan and Street, Robert L.", "year": "2020",
            "publisher": "Example Publishing", "abstract": "Provider abstract"
        ])
        let bulk = try ReferenceCleanup.onlineChange(stored, local: stored, fetched: fetched)
        XCTAssertNil(bulk)

        let change = try XCTUnwrap(ReferenceCleanup.onlineChange(stored, local: stored, fetched: fetched, reviewExisting: true))
        XCTAssertTrue(change.requiresReview)
        XCTAssertEqual(change.fields, ["author", "editor", "publisher", "title", "year"])
        XCTAssertEqual(change.after.authors, fetched.authors)
        XCTAssertNil(change.after.fields["editor"])
        XCTAssertEqual(change.after.key, stored.key)
        XCTAssertEqual(change.after.fields["note"], stored.fields["note"])
        XCTAssertEqual(change.after.fields["abstract"], stored.fields["abstract"])

        stored.fields["editor"] = stored.editors + " and Nguyen, Linh"
        let withEditor = try ReferenceCleanup.onlineChange(stored, local: stored, fetched: fetched, reviewExisting: true)
        XCTAssertEqual(withEditor?.after.editors, "Nguyen, Linh")
    }

    func testMetadataReviewPreservesExistingFieldsWithoutMatchingDOI() throws {
        var stored = ReferenceRecord(fields: [
            "title": "A study of computational methods", "author": "Example, Ada",
            "year": "2020", "journal": "Example Journal"
        ])
        var fetched = ReferenceRecord(fields: [
            "title": stored.title, "author": "Other, Alice", "year": "2019",
            "doi": "10.1234/example", "volume": "5"
        ])
        let change = try XCTUnwrap(ReferenceCleanup.onlineChange(stored, local: stored, fetched: fetched, reviewExisting: true))
        XCTAssertFalse(change.requiresReview)
        XCTAssertEqual(change.after.authors, stored.authors)
        XCTAssertEqual(change.after.year, stored.year)
        XCTAssertEqual(change.after.fields["volume"], "5")

        stored.fields["doi"] = "10.1234/other"
        XCTAssertThrowsError(try ReferenceCleanup.onlineChange(stored, local: stored, fetched: fetched, reviewExisting: true))

        fetched.fields["doi"] = stored.fields["doi"]
        fetched.fields["entrysubtype"] = "preprint"
        fetched.fields["journal"] = "Example Archive"
        XCTAssertNil(try ReferenceCleanup.onlineChange(stored, local: stored, fetched: fetched, reviewExisting: true))
    }

    private var folder: URL!
    private var repository: ReferenceRepository!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("maintenance-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        repository = ReferenceRepository(root: folder.appendingPathComponent("Library"))
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }
    private func pdfRecord(name: String = "paper", width: CGFloat = 200) throws -> ReferenceRecord {
        let url = folder.appendingPathComponent(name + ".pdf")
        var box = CGRect(x: 0, y: 0, width: width, height: 300)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil); context.endPDFPage(); context.closePDF()
        return try repository.addFetched(ReferenceRecord(fields: ["title": "A " + name, "doi": "10.1000/" + name]), pdf: Data(contentsOf: url), libraryID: ReferenceLibrary.primaryID)
    }
    func testThumbnailReloadsWhenAttachmentContentChangesAtSameURL() async throws {
        let record = try pdfRecord()
        let attachment = try XCTUnwrap(record.attachments.first)
        let url = repository.attachmentURL(attachment)
        let renderer = ReferenceThumbnailRenderer()
        let first = try await renderer.render(url: url, digest: attachment.sha256, page: 20)
        XCTAssertEqual(first.index, 0)
        XCTAssertEqual(first.count, 1)
        XCTAssertGreaterThan(first.image.width, 0)

        let replacement = folder.appendingPathComponent("replacement.pdf")
        var box = CGRect(x: 0, y: 0, width: 200, height: 300)
        let context = try XCTUnwrap(CGContext(replacement as CFURL, mediaBox: &box, nil))
        for _ in 0..<2 {
            context.beginPDFPage(nil)
            context.endPDFPage()
        }
        context.closePDF()
        try Data(contentsOf: replacement).write(to: url, options: .atomic)
        let updated = try await renderer.render(url: url, digest: "replacement", page: 20)
        XCTAssertEqual(updated.index, 1)
        XCTAssertEqual(updated.count, 2)
        let previous = try await renderer.render(url: url, digest: "replacement", page: 0)
        XCTAssertEqual(previous.index, 0)
        XCTAssertEqual(previous.count, 2)
        XCTAssertFalse(previous.image === first.image)
        let revisited = try await renderer.render(url: url, digest: "replacement", page: 1)
        XCTAssertTrue(revisited.image === updated.image)
        await renderer.clear()
        let reopened = try await renderer.render(url: url, digest: "replacement", page: 1)
        XCTAssertFalse(reopened.image === updated.image)
    }
    func testReferenceSearchPreservesFormattedNamesAndPhraseMatching() {
        let record = ReferenceRecord(key: "fixedkey", fields: [
            "title": "{Flame} mixing",
            "author": #"Garc{\'i}a, Ana and Doe, Jane"#,
            "abstract": "Ammonia and hydrogen combustion."
        ])
        XCTAssertTrue(record.matchesSearch(""))
        XCTAssertTrue(record.matchesSearch("FLAME"))
        XCTAssertTrue(record.matchesSearch("ammonia"))
        XCTAssertTrue(record.matchesSearch("García"))
        XCTAssertTrue(record.matchesSearch("fixedkey Flame"))
        XCTAssertFalse(record.matchesSearch("fixedkeyFlame"))
        XCTAssertFalse(record.matchesSearch("methane"))
        let formatted = ReferenceRecord(fields: ["title": "H$2$O", "author": "Smi{th}, Alex"])
        XCTAssertTrue(formatted.matchesSearch("h2o"))
        XCTAssertTrue(formatted.matchesSearch("smith"))
        XCTAssertTrue(ReferenceRecord().matchesSearch("untitled"))
    }

    @MainActor func testReloadWhileBusyStillVerifiesTheReaderAttachment() async throws {
        let record = try pdfRecord()
        let attachment = try XCTUnwrap(record.attachments.first)
        let url = repository.attachmentURL(attachment)
        let model = ReferenceModel(repository: repository)
        model.load()
        let deadline = ContinuousClock.now + .seconds(3)
        while model.busy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.busy)
        let loaded = try XCTUnwrap(model.selection)
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        let page = try XCTUnwrap(pdf.page(at: 0))
        page.rotation = 90
        try XCTUnwrap(pdf.dataRepresentation()).write(to: url, options: .atomic)

        model.load()
        model.readingAttachment = attachment.id
        model.load()
        let editDeadline = ContinuousClock.now + .seconds(3)
        while model.selection?.revision == loaded.revision, ContinuousClock.now < editDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(model.error)
        XCTAssertNil(model.readingAttachment)
        XCTAssertNotEqual(model.selection?.attachments.first?.sha256, attachment.sha256)
        XCTAssertEqual(model.selection?.id, loaded.id)
    }

    @MainActor func testReferenceSidebarTracksTrashedRecordsAndCollections() async throws {
        let library = try repository.addLibrary("Other library")
        let collection = try repository.addLibrary("Reading", parentID: library.id)
        let primary = try XCTUnwrap(repository.add([ReferenceRecord(fields: ["title": "Primary paper"])]).first)
        let papers = try repository.add([
            ReferenceRecord(fields: ["title": "Visible paper"]),
            ReferenceRecord(fields: ["title": "Trashed paper"]),
        ], libraryID: library.id)
        try repository.move(papers[0].id, to: collection.id)
        try repository.trash(papers[1].id)

        let model = ReferenceModel(repository: repository)
        func reload() async throws {
            model.load()
            let deadline = ContinuousClock.now + .seconds(3)
            while model.busy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(model.busy)
            XCTAssertNil(model.error)
        }
        try await reload()
        XCTAssertEqual(model.allRecords.map(\.id), [primary.id, papers[0].id])
        XCTAssertEqual(model.trashRecords.map(\.id), [papers[1].id])
        XCTAssertEqual(model.libraryCounts[library.id], 1)
        model.selectLibrary(collection.id)
        XCTAssertTrue(model.hasActiveLibraryRecords)
        XCTAssertEqual(model.items.map(\.id), [papers[0].id])
        model.query = "unmatched"
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertTrue(model.hasActiveLibraryRecords)
        model.query = ""

        try repository.deleteLibrary(collection.id)
        try await reload()
        XCTAssertEqual(model.allRecords.map(\.id), [primary.id])
        XCTAssertEqual(Set(model.trashRecords.map(\.id)), Set(papers.map(\.id)))
        XCTAssertNil(model.libraryCounts[library.id])
        XCTAssertTrue(model.contents(library.id).allSatisfy { $0.trashed != nil })

        try repository.restoreLibrary(collection.id)
        try await reload()
        XCTAssertEqual(model.allRecords.map(\.id), [primary.id, papers[0].id])
        XCTAssertEqual(model.trashRecords.map(\.id), [papers[1].id])
        XCTAssertEqual(model.libraryCounts[collection.id], 1)
    }

    func testCLIExportIncludesAllLibrariesAndHonoursExplicitScope() throws {
        _ = try repository.add([ReferenceRecord(fields: ["title": "First paper"])])
        let other = try repository.addLibrary("Other")
        _ = try repository.add([ReferenceRecord(fields: ["title": "Second paper"])], libraryID: other.id)
        XCTAssertEqual(try ReferenceCLI.response(["export"], repository: repository)["count"] as? Int, 2)
        XCTAssertEqual(try ReferenceCLI.response(["export", "--library", other.id.uuidString], repository: repository)["count"] as? Int, 1)
    }
    func testPDFInventoryIgnoresMetadataAndTracksRestoredOrChangedAttachments() throws {
        let original = try pdfRecord()
        let library = try repository.addLibrary("Other")
        let libraries = [ReferenceLibrary.primary, library]
        let before = ReferenceRepository.activePDFs(records: [original], libraries: libraries)
        XCTAssertEqual(before.count, 1)

        var edited = original
        edited.fields["year"] = "2026"
        edited.key = "newkey"
        XCTAssertEqual(ReferenceRepository.activePDFs(records: [edited], libraries: libraries), before)

        var linked = ReferenceRecord(libraryID: library.id)
        linked.attachments = edited.attachments
        XCTAssertEqual(ReferenceRepository.activePDFs(records: [edited, linked], libraries: libraries), before)

        edited.trashed = Date()
        var trashedLibrary = library
        trashedLibrary.trashed = Date()
        XCTAssertTrue(ReferenceRepository.activePDFs(records: [edited, linked], libraries: [.primary, trashedLibrary]).isEmpty)

        linked.attachments[0].sha256 = String(repeating: "a", count: 64)
        XCTAssertFalse(ReferenceRepository.activePDFs(records: [linked], libraries: libraries).isSubset(of: before))
    }
    func testDetachedPDFKeepsTrashCleanupAvailable() throws {
        let record = try pdfRecord()
        let attachment = try XCTUnwrap(record.attachments.first)
        let url = repository.attachmentURL(attachment)
        XCTAssertFalse(try repository.snapshot().hasPendingTrashCleanup)
        _ = try repository.removeAttachments([attachment.id], from: record.id, expected: record.revision)
        XCTAssertTrue(try repository.snapshot().hasPendingTrashCleanup)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        try repository.emptyTrash()
        XCTAssertFalse(try repository.snapshot().hasPendingTrashCleanup)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try repository.records().map(\.id), [record.id])
    }
    func testCLIImportReviewKeepsADecisionAcrossCatalogueReads() throws {
        let baseline = try pdfRecord()
        let pdf = repository.attachmentURL(try XCTUnwrap(baseline.attachments.first))
        let imported = try ReferenceCLI.response(
            ["import", "--library", ReferenceLibrary.primaryID.uuidString, "--source-file", pdf.path], repository: repository)
        let id = try XCTUnwrap((imported["references"] as? [[String: String]])?.first?["id"])
        let review = try ReferenceCLI.response(["import-review"], repository: repository)
        let item = try XCTUnwrap((review["references"] as? [[String: Any]])?.first)
        XCTAssertEqual(item["id"] as? String, id)
        XCTAssertEqual(item["duplicateIDs"] as? [String], [baseline.id.uuidString])
        let revision = try XCTUnwrap(item["revision"] as? String)
        XCTAssertThrowsError(try ReferenceCLI.response(
            ["keep-import", "--id", id, "--expected-revision", UUID().uuidString], repository: repository))
        _ = try ReferenceCLI.response(["keep-import", "--id", id, "--expected-revision", revision], repository: repository)
        XCTAssertEqual(try ReferenceCLI.response(["import-review"], repository: repository)["total"] as? Int, 0)
        XCTAssertEqual(try repository.records().count, 2)
    }

    func testCLIImportReturnsStoredRevisionAfterAutomaticPDFLinking() throws {
        let source = try pdfRecord()
        let bib = folder.appendingPathComponent("metadata.bib")
        try "@article{Local, title={My title}, doi={10.1000/paper}}".write(to: bib, atomically: true, encoding: .utf8)
        let reply = try ReferenceCLI.response(["import", "--library", ReferenceLibrary.primaryID.uuidString, "--source-file", bib.path], repository: repository)
        let rows = try XCTUnwrap(reply["references"] as? [[String: String]])
        let row = try XCTUnwrap(rows.first)
        let saved = try XCTUnwrap(repository.records().first { $0.id.uuidString == row["id"] })
        XCTAssertEqual(row["revision"], saved.revision.uuidString)
        XCTAssertEqual(saved.attachments, source.attachments)
    }
    func testExplicitNoteDisconnectSurvivesAutomaticMatching() throws {
        let original = try pdfRecord()
        let target = try repository.add([ReferenceRecord(fields: ["title": "Metadata only", "doi": "10.1000/paper"])])[0]
        let attached = try XCTUnwrap(repository.records().first { $0.id == target.id })
        _ = try repository.removeAttachments(Set(attached.attachments.map(\.id)), from: attached.id, expected: attached.revision)
        let item = RemarkableCloudItem(id: "11111111-1111-4111-8111-111111111111", title: "Notes", revision: "one", fileType: "pdf")
        let id = try repository.importRemarkable(item, file: repository.attachmentURL(original.attachments[0]), fields: ["doi": "10.1000/paper"])
        var source = try XCTUnwrap(repository.records().first { $0.id == id })
        XCTAssertTrue(source.linkedReferences?.contains(target.id) == true)
        let current = try XCTUnwrap(repository.records().first { $0.id == target.id })
        try repository.linkRemarkable(source, to: current)
        source = try XCTUnwrap(repository.records().first { $0.id == id })
        try repository.linkRemarkable(source, to: current, disconnect: true)
        try repository.sharePaperPDFs()
        source = try XCTUnwrap(repository.records().first { $0.id == id })
        XCTAssertFalse(source.linkedReferences?.contains(target.id) == true)
        try repository.linkRemarkable(source, to: current)
        XCTAssertTrue(try repository.records().first { $0.id == id }!.linkedReferences!.contains(target.id))
    }
    func testManualDetachSurvivesReloadMetadataEditsAndZoteroImport() throws {
        let source = try pdfRecord()
        let destination = try repository.addLibrary("Metadata")
        _ = try repository.add([ReferenceRecord(fields: ["title": "Local title", "doi": "10.1000/paper"])], libraryID: destination.id)
        let local = try XCTUnwrap(repository.records().first { $0.library == destination.id })
        _ = try repository.removeAttachments(Set(local.attachments.map(\.id)), from: local.id, expected: local.revision)
        try repository.sharePaperPDFs()
        var current = try XCTUnwrap(repository.records().first { $0.id == local.id })
        XCTAssertTrue(current.attachments.isEmpty)
        current.fields["year"] = "2026"
        _ = try repository.update(current, expected: current.revision)
        let scope = ZoteroScope(library: ZoteroLibrary(path: "users/0", name: "My Library"))
        _ = try repository.importZotero(scope, entries: [ZoteroImportEntry(record: source, files: [repository.attachmentURL(source.attachments[0])])])
        XCTAssertTrue(try repository.records().first { $0.id == local.id }!.attachments.isEmpty)
        try repository.sharePaperPDFs()
        XCTAssertTrue(try repository.records().first { $0.id == local.id }!.attachments.isEmpty)
    }
}
