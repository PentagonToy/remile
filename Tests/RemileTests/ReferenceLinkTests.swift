import XCTest
import PDFKit
import SwiftUI
@testable import Remile

final class ReferenceLinkTests: XCTestCase {
    private var folder: URL!
    private var repository: ReferenceRepository!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("reference-links-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        repository = ReferenceRepository(root: folder.appendingPathComponent("Library"), keyRule: .surnameYearWord)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }
    private func pdf(_ width: Double = 200, text: String? = nil, figure: Bool = false) throws -> URL {
        let file = folder.appendingPathComponent(UUID().uuidString + ".pdf")
        var box = CGRect(x: 0, y: 0, width: width, height: 300)
        let context = try XCTUnwrap(CGContext(file as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        if let text {
            context.textPosition = CGPoint(x: 20, y: 200)
            let line = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 13)])
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
        }
        if figure { context.fill(CGRect(x: 10, y: 20, width: 60, height: 80)) }
        context.endPDFPage()
        context.closePDF()
        return file
    }
    func testRepackedPDFReplacesInPlaceAndReusesPendingBytes() throws {
        let repo = repository.recordingHistory(ReferenceRepository.History())
        let source = try pdf(text: "A paper with stable text")
        let variant = folder.appendingPathComponent("renamed.pdf")
        let bytes = try Data(contentsOf: source)
        try (bytes + Data("\n% exported again".utf8)).write(to: variant)
        let first = try XCTUnwrap(repo.importFiles([source]).first)
        let old = try XCTUnwrap(first.attachments.first)
        let result = try repo.importWithResult([variant], attachingTo: first.id, expected: first.revision)
        let second = try XCTUnwrap(result.records.first)
        XCTAssertEqual(second.attachments.map(\.name), ["renamed.pdf"])
        XCTAssertEqual(second.key, first.key)
        XCTAssertEqual(second.fields, first.fields)
        XCTAssertEqual(try repo.records(), [second])
        try repo.undo()
        XCTAssertEqual(try repo.records().first?.attachments, [old])
        try repo.undo(redo: true)
        let current = try XCTUnwrap(repo.records().first)
        let restored = try XCTUnwrap(repo.importFiles([source], attachingTo: current.id, expected: current.revision).first)
        XCTAssertEqual(restored.attachments, [old])
        let directory = repo.attachmentURL(old).deletingLastPathComponent()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 2)
        try repo.emptyTrash()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 1)
        XCTAssertEqual(try Data(contentsOf: repo.attachmentURL(old)), bytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: variant.path))
    }

    func testEmptyTrashRetriesFailedRemovalAndAcceptsMissingFiles() throws {
        let source = try pdf(text: "Discard this paper")
        let first = try XCTUnwrap(repository.importFiles([source]).first)
        let path = repository.attachmentURL(try XCTUnwrap(first.attachments.first))
        try repository.trash(first.id)
        let manager = FileManager.default
        try manager.removeItem(at: path)
        try manager.createDirectory(at: path, withIntermediateDirectories: false)
        XCTAssertThrowsError(try repository.emptyTrash())
        XCTAssertTrue(try repository.snapshot().hasPendingTrashCleanup)
        try manager.removeItem(at: path)
        try repository.emptyTrash()
        XCTAssertFalse(try repository.snapshot().hasPendingTrashCleanup)
        XCTAssertTrue(manager.fileExists(atPath: source.path))
    }

    func testSameTextDoesNotReplaceDifferentPagesOrAnnotations() throws {
        let url = try pdf(text: "Unchanged caption")
        let data = try Data(contentsOf: url)
        for type: PDFAnnotationSubtype in [.highlight, .text, .ink] {
            let document = try XCTUnwrap(PDFDocument(data: data))
            let page = try XCTUnwrap(document.page(at: 0))
            page.addAnnotation(PDFAnnotation(bounds: CGRect(x: 10, y: 30, width: 40, height: 15), forType: type, withProperties: nil))
            XCTAssertFalse(ReferencePDFContent.same(data, try XCTUnwrap(document.dataRepresentation())))
        }
        let figure = try pdf(text: "Unchanged caption", figure: true)
        XCTAssertFalse(ReferencePDFContent.same(data, try Data(contentsOf: figure)))
        let record = try XCTUnwrap(repository.importFiles([url]).first)
        let attached = try XCTUnwrap(repository.importFiles([figure], attachingTo: record.id, expected: record.revision).first)
        XCTAssertEqual(attached.attachments.count, 2)
        try repository.consolidatePDFCopies()
        XCTAssertEqual(try repository.records(), [attached])
    }

    func testExistingCopiesRespectSavedPassagesAndSharedFiles() throws {
        let url = try pdf(text: "Stable quotation")
        let original = try Data(contentsOf: url)
        let other = original + Data("\n% additional metadata".utf8)
        let first = try XCTUnwrap(repository.importFiles([url]).first)
        let file = try XCTUnwrap(first.attachments.first)
        let variant = try repository.addFetched(ReferenceRecord(fields: ["title": "Another reference"]), pdf: other, libraryID: first.library)
        let copy = try XCTUnwrap(variant.attachments.first)
        try repository.catalogueTransaction { catalogue in
            catalogue.records[0].attachments.append(copy)
            catalogue.records[1].attachments.append(file)
        }
        _ = try ReferencePassages.save(recordID: first.id, attachmentID: file.id, expectedSHA256: file.sha256, page: 1, range: NSRange(location: 0, length: 6), repository: repository)
        try repository.consolidatePDFCopies()
        let rows = try repository.records()
        XCTAssertTrue(rows[0].attachments.contains(file))
        XCTAssertEqual(rows[1].attachments, [file])
        try repository.emptyTrash()
        XCTAssertEqual(try Data(contentsOf: repository.attachmentURL(file)), original)
        XCTAssertEqual(try ReferencePassages.list(recordID: first.id, repository: repository).first?.text, "Stable")
        try repository.consolidatePDFCopies()
        XCTAssertEqual(try repository.records(), rows)
    }

    private func item(_ revision: String = "one") -> RemarkableCloudItem {
        RemarkableCloudItem(id: "11111111-1111-4111-8111-111111111111", title: "Marked paper", revision: revision, fileType: "pdf")
    }
    func testLinkAndReimportPreserveTargetAndUseCurrentCloudAttachment() throws {
        repository = repository.recordingHistory(ReferenceRepository.History())
        let original = try pdf()
        let target = try XCTUnwrap(repository.importFiles([original]).first)
        let id = try repository.importRemarkable(item(), file: pdf(220), fields: ["doi": "10.1000/test"])
        let source = try XCTUnwrap(repository.records().first { $0.id == id })
        try repository.linkRemarkable(source, to: target)
        XCTAssertEqual(try repository.records().first { $0.id == id }?.linkedReferences, [target.id])
        XCTAssertEqual(try repository.records().first { $0.id == target.id }, target)
        try repository.undo()
        XCTAssertNil(try repository.records().first { $0.id == id }?.linkedReferences)
        try repository.undo(redo: true)
        _ = try repository.importRemarkable(item("two"), file: pdf(240), fields: [:])
        let updated = try XCTUnwrap(repository.records().first { $0.id == id })
        XCTAssertEqual(updated.linkedReferences, [target.id])
        XCTAssertEqual(updated.remarkable?.revision, "two")
        XCTAssertNotEqual(updated.attachments, source.attachments)
        XCTAssertEqual(try repository.records().first { $0.id == target.id }, target)
        try repository.linkRemarkable(updated, to: target, disconnect: true)
        XCTAssertNil(try repository.records().first { $0.id == id }?.linkedReferences)
        XCTAssertThrowsError(try repository.linkRemarkable(updated, to: target))
    }
    func testZoteroImportOwnsItsKeysAndSharesPDFsWithMetadataOnlyLibraries() throws {
        let local = try XCTUnwrap(repository.add([ReferenceRecord(fields: ["title": "My edited title", "doi": "10.1000/shared"]) ]).first)
        let scope = ZoteroScope(library: ZoteroLibrary(path: "users/0", name: "My Library"))
        let item = try JSONDecoder().decode(ZoteroItem.self, from: Data(#"{"key":"ABCD1234","version":1,"data":{"itemType":"journalArticle","title":"Zotero title","DOI":"10.1000/shared","date":"2026","creators":[{"creatorType":"author","lastName":"Author","firstName":"Test"}]}}"#.utf8))
        let draft = try item.reference(in: scope.library)
        let file = try pdf()
        let library = try repository.importZotero(scope, entries: [ZoteroImportEntry(record: draft, files: [file])])
        let first = try XCTUnwrap(repository.records().first { $0.library == library })
        let attached = try XCTUnwrap(repository.records().first { $0.id == local.id })
        XCTAssertEqual(first.key, "ABCD1234")
        XCTAssertEqual(attached.title, local.title)
        XCTAssertEqual(attached.key, local.key)
        XCTAssertEqual(first.attachments, attached.attachments)
        var edited = first
        edited.key = "my_custom_key"; edited.fields["title"] = "My own Zotero copy"
        edited = try repository.update(edited, expected: first.revision, renameKey: true)
        _ = try repository.importZotero(scope, entries: [ZoteroImportEntry(record: draft, files: [file])])
        XCTAssertEqual(try repository.records().first { $0.id == edited.id }, edited)
        XCTAssertEqual(try repository.records().filter { $0.library == library }.count, 2)
        XCTAssertEqual(Set(try repository.records().flatMap(\.attachments).map(\.id)).count, 1)
        _ = try repository.regenerate(id: edited.id, expected: edited.revision, libraryID: library, rule: .surnameYear)
        XCTAssertEqual(try repository.records().first { $0.id == edited.id }?.key, "Author_2026")
    }
    func testRemarkableNoteKeyAndVerifiedPromotionPreserveManualAndLockedKeys() throws {
        var cloud = item()
        cloud.createdTime = "1700000000000"
        let id = try repository.importRemarkable(cloud, file: pdf(), fields: ["doi": "10.1000/test"])
        let initial = try XCTUnwrap(repository.records().first { $0.id == id })
        XCTAssertEqual(initial.key, "note_Markedpaper_20231114")
        let metadata = ReferenceRecord(type: "article", fields: ["title": "Verified paper", "doi": "10.1000/test", "author": "Author, Test", "year": "2026"])
        let next = try ReferenceRecognition.merged(initial, with: metadata)
        try repository.applyCleanup([.init(before: initial, after: next)])
        let promoted = try XCTUnwrap(repository.records().first { $0.id == id })
        XCTAssertEqual(promoted.key, "Author_2026_Marked")
        XCTAssertEqual(ReferenceKind.classify(promoted), .article)
        var manual = promoted; manual.key = "my_key"
        manual = try repository.update(manual, expected: promoted.revision, renameKey: true)
        var changed = manual; changed.fields["year"] = "2027"
        try repository.applyCleanup([.init(before: manual, after: changed)])
        XCTAssertEqual(try repository.records().first { $0.id == id }?.key, "my_key")
        XCTAssertEqual(RemarkableCitationKey.note(title: "Fluid_Dynamics_notes.pdf", created: Date(timeIntervalSince1970: 1700000000)), "note_Fluid_20231114")
    }
    func testNoteKeyCollisionsAndLockedPromotion() throws {
        let file = try pdf()
        let firstID = try repository.importRemarkable(item(), file: file, fields: ["doi": "10.1000/test"])
        let secondItem = RemarkableCloudItem(id: "22222222-2222-4222-8222-222222222222", title: "Marked paper", revision: "one", fileType: "notebook")
        let secondID = try repository.importRemarkable(secondItem, file: file, fields: [:])
        let first = try XCTUnwrap(repository.records().first { $0.id == firstID })
        let second = try XCTUnwrap(repository.records().first { $0.id == secondID })
        XCTAssertEqual(second.key, first.key + "_2")
        try repository.setKeyLock([first], locked: true)
        let locked = try XCTUnwrap(repository.records().first { $0.id == firstID })
        let metadata = ReferenceRecord(type: "article", fields: ["title": "Verified paper", "doi": "10.1000/test", "author": "Author, Test", "year": "2026"])
        let next = try ReferenceRecognition.merged(locked, with: metadata)
        try repository.applyCleanup([.init(before: locked, after: next)])
        let promoted = try XCTUnwrap(repository.records().first { $0.id == firstID })
        XCTAssertEqual(promoted.key, locked.key)
        XCTAssertEqual(promoted.citationKeyLocked, true)
        XCTAssertEqual(ReferenceKind.classify(promoted), .article)
    }
    func testAutomaticByteIdenticalSharingSurvivesDeletingOneLibrary() throws {
        let file = try pdf()
        let native = try XCTUnwrap(repository.importFiles([file]).first)
        _ = try repository.importRemarkable(item(), file: file, fields: [:])
        let cloud = try XCTUnwrap(repository.records().first { $0.remarkable != nil })
        XCTAssertEqual(native.attachments[0].id, cloud.attachments[0].id)
        try repository.trash(native.id, expected: native.revision)
        try repository.emptyTrash()
        XCTAssertNotNil(PDFDocument(url: repository.attachmentURL(cloud.attachments[0])))
        XCTAssertEqual(try repository.records().count, 1)
    }
    func testOpeningSharedAttachmentSeparatesWritesWithoutChangingOtherReference() throws {
        let file = try pdf()
        let first = try XCTUnwrap(repository.importFiles([file]).first)
        let library = try repository.addLibrary("Other")
        let second = try XCTUnwrap(repository.importFiles([file], libraryID: library.id).first)
        XCTAssertEqual(first.attachments, second.attachments)
        let original = try Data(contentsOf: repository.attachmentURL(first.attachments[0]))
        let opened = try repository.prepareAttachment(second.attachments[0], for: second)
        XCTAssertNotEqual(opened.id, first.attachments[0].id)
        XCTAssertEqual(try Data(contentsOf: repository.attachmentURL(opened)), original)
        XCTAssertEqual(try ReferenceEvidence.attachment(recordID: second.id, attachmentID: second.attachments[0].id, repository: repository).data, original)
        let replacement = try Data(contentsOf: pdf(250))
        try replacement.write(to: repository.attachmentURL(opened), options: .atomic)
        try repository.refreshAttachment(opened.id)
        XCTAssertEqual(try Data(contentsOf: repository.attachmentURL(first.attachments[0])), original)
        XCTAssertEqual(try repository.records().first { $0.id == first.id }, first)
        XCTAssertNotEqual(try repository.records().first { $0.id == second.id }?.attachments[0].sha256, first.attachments[0].sha256)
    }
    func testSearchEvidenceSavesThePassageOnTheMatchingAttachmentOnly() throws {
        let quote = "Filtered reaction rate"
        let file = try pdf(text: quote)
        let record = try ReferenceCollect.save(file, library: ReferenceLibrary.primaryID, repository: repository)
        let citation = AssistantCitation(location: .init(path: file.path, unit: 1, label: "Page 1"), text: quote)
        try ReferenceCollect.savePassage(citation, source: file, record: record, repository: repository)
        try ReferenceCollect.savePassage(citation, source: file, record: record, repository: repository)
        let passages = try ReferencePassages.list(recordID: record.id, repository: repository)
        XCTAssertEqual(passages.count, 1)
        XCTAssertEqual(passages.first?.text, quote)
        XCTAssertEqual(passages.first?.attachment, record.attachments.first?.id)

        try Data(contentsOf: pdf(text: "Changed source")).write(to: file)
        XCTAssertThrowsError(try ReferenceCollect.savePassage(citation, source: file, record: record, repository: repository))
        XCTAssertEqual(try ReferencePassages.list(recordID: record.id, repository: repository), passages)
    }

    func testPassageSaveAcceptsConcurrentMetadataButRequiresTheSameAttachment() throws {
        let quote = "Filtered reaction rate"
        let file = try pdf(text: quote)
        let record = try ReferenceCollect.save(file, library: ReferenceLibrary.primaryID, repository: repository)
        let attachment = try XCTUnwrap(record.attachments.first)
        let saved = try ReferencePassages.save(recordID: record.id, attachmentID: attachment.id,
                                               expectedSHA256: attachment.sha256, page: 1, repository: repository) { text in
            var completed = record
            completed.fields["author"] = "Example, Ada"
            completed.fields["year"] = "2026"
            completed.key = try XCTUnwrap(repository.citationKeyRule.provisionalReplacement(for: completed))
            _ = try repository.applyCleanup([.init(before: record, after: completed)])
            return (text as NSString).range(of: quote)
        }
        XCTAssertEqual(saved.text, quote)
        let updated = try XCTUnwrap(repository.records().first)
        XCTAssertNotEqual(updated.revision, record.revision)
        XCTAssertTrue(updated.key.hasPrefix("Example_2026"))
        XCTAssertThrowsError(try ReferencePassages.save(recordID: record.id, attachmentID: attachment.id,
                                                        expectedSHA256: attachment.sha256, page: 1, repository: repository) { text in
            _ = try repository.removeAttachments([attachment.id], from: record.id, expected: updated.revision)
            return (text as NSString).range(of: quote)
        })
    }

    @MainActor func testSavedPassageRevealsAnUnchangedAttachmentCopy() throws {
        let quote = "Fixture source"
        let file = try pdf(text: quote)
        let first = try XCTUnwrap(repository.importFiles([file]).first)
        let library = try repository.addLibrary("Other")
        let second = try XCTUnwrap(repository.importFiles([file], libraryID: library.id).first)
        let original = try XCTUnwrap(second.attachments.first)
        XCTAssertEqual(first.attachments, second.attachments)

        let document = try XCTUnwrap(PDFDocument(url: repository.attachmentURL(original)))
        let text = try XCTUnwrap(document.page(at: 0)?.string)
        let range = (text as NSString).range(of: quote)
        XCTAssertNotEqual(range.location, NSNotFound)
        let passage = try ReferencePassages.save(recordID: second.id, attachmentID: original.id,
                                                expectedSHA256: original.sha256, page: 1, range: range, repository: repository)
        let copy = try repository.prepareAttachment(original, for: second)
        XCTAssertNotEqual(copy.id, original.id)
        XCTAssertTrue(passage.matches(copy))

        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 400))
        view.document = try XCTUnwrap(PDFDocument(url: repository.attachmentURL(copy)))
        let reader = ReferencePDFReader()
        reader.view = view
        reader.source = copy
        reader.reveal(passage)
        XCTAssertEqual(view.currentSelection?.string, quote)

        view.clearSelection()
        var changed = copy
        changed.sha256 = String(repeating: "0", count: 64)
        reader.source = changed
        XCTAssertFalse(passage.matches(changed))
        reader.reveal(passage)
        XCTAssertNil(view.currentSelection)
    }

    func testSearchReusesTheExactPDFAndSavesAPassageOnlyOnce() throws {
        let quote = "Hydrogen diffusion increases in the mixture"
        let file = try pdf(500, text: quote)
        let first = try XCTUnwrap(repository.importFiles([file]).first)
        let library = try repository.addLibrary("Another library")
        let second = try XCTUnwrap(repository.importFiles([file], libraryID: library.id).first)
        let hash = try XCTUnwrap(first.attachments.first).sha256
        XCTAssertNil(try ReferenceCollect.existing(fingerprint: hash, preferred: nil, repository: repository))
        let found = try XCTUnwrap(ReferenceCollect.existing(fingerprint: hash, preferred: library.id, repository: repository))
        XCTAssertEqual(found.id, second.id)
        let location = AssistantLocation(path: file.path, unit: 1, label: "PDF page 1")
        let citation = AssistantCitation(location: location, text: quote)
        let saved = try ReferenceCollect.savePassage(citation, source: file, record: found, repository: repository)
        XCTAssertEqual(try ReferenceCollect.savePassage(citation, source: file, record: found, repository: repository).id, saved.id)
        XCTAssertEqual(try ReferencePassages.read(recordID: found.id, repository: repository).count, 1)
        XCTAssertEqual(try repository.records().count, 2)
        try repository.trash(second.id)
        XCTAssertEqual(try ReferenceCollect.existing(fingerprint: hash, preferred: library.id, repository: repository)?.id, first.id)
        XCTAssertNil(try ReferenceCollect.existing(fingerprint: String(repeating: "0", count: 64), preferred: nil, repository: repository))
    }

    func testBatchImportSharesIdenticalFilesButSkipsChangedManagedCopies() throws {
        let file = try pdf()
        let duplicate = folder.appendingPathComponent("Same PDF.pdf")
        try FileManager.default.copyItem(at: file, to: duplicate)
        let imported = try repository.importWithResult([file, duplicate])
        XCTAssertEqual(imported.added, 2)
        let shared = try XCTUnwrap(imported.records.first?.attachments.first)
        XCTAssertEqual(imported.records.last?.attachments, [shared])

        let changed = try Data(contentsOf: pdf(240))
        try changed.write(to: repository.attachmentURL(shared), options: .atomic)
        let other = try repository.addLibrary("Other")
        let replacement = try XCTUnwrap(repository.importFiles([file], libraryID: other.id).first?.attachments.first)
        XCTAssertNotEqual(replacement.id, shared.id)
        XCTAssertEqual(try Data(contentsOf: repository.attachmentURL(shared)), changed)
        XCTAssertEqual(try Data(contentsOf: repository.attachmentURL(replacement)), try Data(contentsOf: file))
    }

    func testMixedImportReservesCitationKeysAcrossPDFAndBibTeX() throws {
        let file = folder.appendingPathComponent("Filtering notes.pdf")
        try FileManager.default.moveItem(at: pdf(), to: file)
        let bib = folder.appendingPathComponent("notes.bib")
        try "@misc{note, title={Filtering notes}}".write(to: bib, atomically: true, encoding: .utf8)

        let result = try repository.importWithResult([bib, file, bib])
        XCTAssertEqual(result.records.map(\.citationKey), ["Reference_nd_Filtering", "Reference_nd_Filtering_2", "Reference_nd_Filtering_3"])
        XCTAssertEqual(try repository.records().count, 3)
    }

    func testEditingNotesSkipsSharingUntilAPaperIdentifierChanges() throws {
        let source = try XCTUnwrap(repository.importFiles([pdf()]).first)
        var identified = source
        identified.fields["doi"] = "10.1000/sharing"
        let withDOI = try repository.update(identified, expected: source.revision)
        let attachment = try XCTUnwrap(withDOI.attachments.first)
        let url = repository.attachmentURL(attachment)
        let bytes = try Data(contentsOf: url)
        try FileManager.default.removeItem(at: url)
        let target = try XCTUnwrap(repository.add([ReferenceRecord(fields: ["title": "Metadata", "doi": "10.1000/sharing"])]).first)
        XCTAssertTrue(target.attachments.isEmpty)

        try bytes.write(to: url, options: .atomic)
        var modified = target
        modified.fields["note"] = "My reading notes"
        let noted = try repository.update(modified, expected: target.revision)
        let stillPending = try XCTUnwrap(repository.records().first { $0.id == target.id })
        XCTAssertTrue(stillPending.attachments.isEmpty)
        XCTAssertEqual(stillPending.fields["note"], "My reading notes")

        var changedDOI = noted
        changedDOI.fields.removeValue(forKey: "doi")
        let withoutDOI = try repository.update(changedDOI, expected: noted.revision)
        changedDOI = withoutDOI
        changedDOI.fields["doi"] = "10.1000/sharing"
        try repository.update(changedDOI, expected: withoutDOI.revision)
        XCTAssertEqual(try repository.records().first { $0.id == target.id }?.attachments, [attachment])
    }

    func testSourceMatchingNeverTreatsDifferentDOIsAsExactMatches() {
        var source = ReferenceRecord(fields: ["doi": "https://doi.org/10.1000/test"])
        let target = ReferenceRecord(fields: ["doi": "10.1000/test"])
        XCTAssertEqual(ReferenceLinkMatch.reason(source, target), "Same DOI")
        source.fields["doi"] = "10.1000/other"
        XCTAssertNil(ReferenceLinkMatch.reason(source, target))
    }
    @MainActor func testAllReferencesExcludesTrashAndSearchesAcrossLibraries() async throws {
        let other = try repository.addLibrary("Other")
        _ = try repository.add([ReferenceRecord(fields: ["title": "Combustion one"])])
        _ = try repository.add([ReferenceRecord(fields: ["title": "Combustion two"])], libraryID: other.id)
        let discarded = try XCTUnwrap(repository.add([ReferenceRecord(fields: ["title": "Discarded"])]).first)
        try repository.trash(discarded.id, expected: discarded.revision)
        let model = ReferenceModel(repository: repository)
        model.load()
        for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.selectedLibrary, ReferenceLibrary.allID)
        model.notice = "Import complete"
        model.load()
        for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.notice, "Import complete")
        model.query = "Combustion"
        XCTAssertEqual(model.items.map(\.title), ["Combustion one", "Combustion two"])
        model.sort(by: .title)
        model.query = "Comb"
        XCTAssertEqual(model.items.map(\.title), ["Combustion two", "Combustion one"])
        model.selectLibrary(other.id)
        XCTAssertEqual(model.items.count, 1)
        model.selectLibrary(ReferenceLibrary.allID)
        model.query = "Discarded"
        XCTAssertTrue(model.items.isEmpty)
    }
    @MainActor func testImportFeedbackGuidesToAnAvailableLibraryAndReportsTheRetry() async throws {
        let destination = try repository.addLibrary("Papers")
        try repository.deleteLibrary(ReferenceLibrary.primaryID)
        let file = folder.appendingPathComponent("references.bib")
        try "@article{example, title={A test paper}, author={Ada Example}, year={2026}}".write(to: file, atomically: true, encoding: .utf8)
        let model = ReferenceModel(repository: repository)
        model.load()
        for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }

        func importFiles(_ urls: [URL]) async -> Bool {
            await withCheckedContinuation { continuation in
                model.importFiles(urls) { continuation.resume(returning: $0) }
            }
        }

        var blocked: Bool?
        model.importFiles([file]) { blocked = $0 }
        XCTAssertEqual(blocked, false)
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.importNotice?.kind, .destinationRequired)
        model.selectLibrary(ReferenceLibrary.allID)
        XCTAssertEqual(model.importNotice?.kind, .destinationRequired)
        model.selectLibrary(destination.id)
        XCTAssertNil(model.importNotice)

        let imported = await importFiles([file])
        XCTAssertTrue(imported)
        XCTAssertEqual(model.importNotice?.kind, .success)
        XCTAssertEqual(model.importNotice?.message, "1 reference added")
        XCTAssertEqual(model.items.first?.library, destination.id)

        let record = try XCTUnwrap(model.items.first)
        model.selectLibrary(ReferenceLibrary.allID)
        let attachment = try pdf()
        let attached = await withCheckedContinuation { continuation in
            model.importFiles([attachment], target: record) { continuation.resume(returning: $0) }
        }
        XCTAssertTrue(attached)
        XCTAssertEqual(model.items.first?.library, destination.id)
        XCTAssertEqual(model.items.first?.attachments.count, 1)

        model.selectLibrary(destination.id)
        let invalid = await importFiles([])
        XCTAssertFalse(invalid)
        XCTAssertNil(model.importNotice)
        XCTAssertEqual(model.error, "Choose up to 100 PDF or BibTeX files.")
    }
    func testMergingNativeDuplicatesRetainsTheRemarkableConnection() throws {
        let records = try repository.add([
            ReferenceRecord(fields: ["title": "First", "doi": "10.1000/shared"]),
            ReferenceRecord(fields: ["title": "Second", "doi": "10.1000/shared"])
        ])
        let id = try repository.importRemarkable(item(), file: pdf(), fields: [:])
        let source = try XCTUnwrap(repository.records().first { $0.id == id })
        try repository.linkRemarkable(source, to: records[1])
        try repository.merge(records, preferred: records[0].id, alignMetadata: true)
        XCTAssertEqual(try repository.records().first { $0.id == id }?.linkedReferences, [records[0].id])
    }
    func testStorageOptimisationRetainsSeparatePathsAndIndependentEdits() throws {
        let file = try pdf()
        let first = try XCTUnwrap(repository.importFiles([file]).first)
        let second = try XCTUnwrap(repository.importFiles([file]).first)
        let separate = try repository.prepareAttachment(second.attachments[0], for: second)
        let before = try repository.records()
        XCTAssertNotEqual(separate.id, first.attachments[0].id)
        XCTAssertEqual(try repository.optimisePDFs(), 1)
        XCTAssertEqual(try repository.optimisePDFs(), 0, "Unchanged files do not need another content read or clone")
        XCTAssertEqual(try repository.records(), before)
        let original = try Data(contentsOf: repository.attachmentURL(first.attachments[0]))
        try Data(contentsOf: pdf(280)).write(to: repository.attachmentURL(separate), options: .atomic)
        XCTAssertEqual(try Data(contentsOf: repository.attachmentURL(first.attachments[0])), original)
    }
    @MainActor func testConnectedBrowsersRenderInBothAppearances() async throws {
        guard let path = ProcessInfo.processInfo.environment["REMILE_LINK_CAPTURE"] else { return }
        _ = NSApplication.shared
        _ = try repository.add([ReferenceRecord(fields: ["title": "A paper in the main library"])])
        let other = try repository.addLibrary("Test library")
        _ = try repository.add([ReferenceRecord(fields: ["title": "A paper in another library"])], libraryID: other.id)
        _ = try repository.importRemarkable(item(), file: pdf(), fields: [:])
        _ = try repository.importZotero(ZoteroScope(library: ZoteroLibrary(path: "users/0", name: "My Zotero Library")), entries: [ZoteroImportEntry(record: ReferenceRecord(fields: ["title": "Imported Zotero paper"]), files: [])])
        let references = ReferenceModel(repository: repository)
        references.load()
        for _ in 0..<100 where references.busy { try await Task.sleep(for: .milliseconds(10)) }
        let zotero = ZoteroExtensionModel()
        let library = ZoteroLibrary(path: "users/0", name: "My Library")
        zotero.libraries = [library]
        zotero.collections[library.id] = [ZoteroCollection(key: "ABCD1234", name: "Research", parent: nil)]
        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            func capture<V: View>(_ view: V, _ suffix: String, size: NSSize) throws {
                let host = NSHostingView(rootView: view)
                host.appearance = NSAppearance(named: appearance)
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path).appendingPathComponent(name + "-" + suffix + ".png"))
            }
            let zoteroSize = CGSize(width: 880, height: 590)
            try capture(ZoteroConnection(model: zotero, references: references, availableSize: zoteroSize,
                                         showReference: {}, close: {}), "zotero", size: zoteroSize)
            try capture(ReferenceWorkspace(model: references, goHome: {}), "reference", size: NSSize(width: 1100, height: 680))
        }
    }
    @MainActor func testApprovedCredentialIsReusedOnlyUntilSessionIsCleared() {
        var calls = 0
        let session = RemarkableCredentialSession { interactive in calls += 1; return interactive ? "fixture" : nil }
        XCTAssertNil(session.read())
        XCTAssertEqual(session.read(interactive: true), "fixture")
        XCTAssertEqual(session.read(), "fixture")
        XCTAssertEqual(calls, 2)
        session.clear()
        XCTAssertNil(session.read())
        XCTAssertEqual(calls, 3)
    }
}
